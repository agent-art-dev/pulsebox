import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/agent_link.dart';
import '../panels/transport_panel.dart';
import '../prefs/theme_prefs.dart';
import '../top_bar.dart' show AppearancePanel;
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Global settings: metronome / count-in, recording, MIDI, touch scale,
/// audio in, master level, Agent Link, factory reset.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sc = gb.settings;
    return ListenableBuilder(
      listenable: sc,
      builder: (context, _) {
        final s = sc.settings;
        return PulsePageScaffold(
          title: 'Settings',
          children: <Widget>[
            if (ThemeScope.maybeOf(context) case final theme?)
              AppearancePanel(
                key: const ValueKey<String>('settings-appearance'),
                controller: theme,
                padding: const EdgeInsets.only(top: 8, bottom: 8),
              ),
            const PageSection('Metronome & count-in'),
            const FieldLabel('METRONOME'),
            ChoiceRow<MetronomeMode>(
              values: MetronomeMode.values,
              selected: s.metronomeMode,
              labelOf: (m) => m.label.toUpperCase(),
              semanticPrefix: 'Metronome',
              onSelected: sc.setMetronomeMode,
            ),
            const SizedBox(height: 4),
            Text(
              switch (s.metronomeMode) {
                MetronomeMode.off => 'No click.',
                MetronomeMode.on => 'Clicks whenever the sequencer plays.',
                MetronomeMode.rec0 => 'Clicks while recording, no count-in.',
                MetronomeMode.rec1 => 'Clicks while recording, 1 bar count-in.',
                MetronomeMode.rec2 => 'Clicks while recording, 2 bars count-in.',
              },
              style: TextStyle(color: Pc.textMuted, fontSize: 12),
            ),
            SliderRow(
              label: 'Click level',
              value: s.metronomeLevel,
              format: ParamFormat.percent,
              onChanged: sc.setMetronomeLevel,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Quantize recording'),
              subtitle: const Text('Snap recorded notes to the BEAT grid'),
              value: s.recordQuantize,
              onChanged: sc.setRecordQuantize,
            ),
            const PageSection('Output'),
            SliderRow(
              label: 'Master level',
              value: s.masterLevel,
              format: ParamFormat.percent,
              onChangeStart: gestureStart(gb, #masterLevel),
              onChanged: sc.setMasterLevel,
              onChangeEnd: gestureEnd(gb, #masterLevel),
            ),
            SwitchListTile(
              key: const ValueKey<String>('settings-tube'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Tube drive'),
              subtitle: const Text('Main output only; independent of the master level'),
              value: s.tubeOn,
              onChanged: sc.setTubeOn,
            ),
            SliderRow(
              label: 'Tube gain',
              value: s.tubeGain,
              format: ParamFormat.percent,
              onChangeStart: gestureStart(gb, #tubeGain),
              onChanged: sc.setTubeGain,
              onChangeEnd: gestureEnd(gb, #tubeGain),
            ),
            SliderRow(
              label: 'Master tune',
              value: s.masterTune,
              min: -50,
              max: 50,
              format: (v) => '${v > 0 ? '+' : ''}${v.round()} ct',
              onChangeStart: gestureStart(gb, #masterTune),
              onChanged: sc.setMasterTune,
              onChangeEnd: gestureEnd(gb, #masterTune),
            ),
            const PageSection('Tempo'),
            SwitchListTile(
              key: const ValueKey<String>('settings-tempo-lock'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Tempo lock'),
              subtitle: const Text('Keep the tempo when patterns change'),
              value: s.tempoLock,
              onChanged: sc.setTempoLock,
            ),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Auto BPM: detect the tempo from the audio input',
                    style: TextStyle(color: Pc.textMuted, fontSize: 13),
                  ),
                ),
                SizedBox(width: 8),
                SizedBox(width: 150, child: AutoBpmButton()),
              ],
            ),
            const PageSection('Behaviour'),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Classic mode'),
              subtitle: const Text('No swing for triplets; beat change resets the last step'),
              value: s.classicMode,
              onChanged: sc.setClassicMode,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Swap ribbon and slider (arp control reverse)'),
              value: s.arpControlSwapped,
              onChanged: sc.setArpControlSwapped,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Metronome on the aux output'),
              value: s.metronomeOnAux,
              onChanged: sc.setMetronomeOnAux,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Write protect'),
              subtitle: const Text('Blocks imports that would overwrite data'),
              value: s.writeProtect,
              onChanged: sc.setWriteProtect,
            ),
            const PageSection('Display & performance'),
            const _DisplaySettings(),
            const PageSection('Touch scale'),
            const FieldLabel('RANGE (OCTAVES)'),
            ChoiceRow<int>(
              values: const <int>[1, 2, 3, 4],
              selected: s.touchScaleRange,
              labelOf: (v) => '$v',
              semanticPrefix: 'Touch scale range',
              onSelected: sc.setTouchScaleRange,
            ),
            const PageSection('Audio input'),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Input thru'),
              value: s.audioInThru,
              onChanged: sc.setAudioInThru,
            ),
            SliderRow(
              label: 'Input gain',
              value: s.inputGain,
              max: 4,
              format: (v) => '${(v * 100).round()}%',
              onChanged: sc.setInputGain,
            ),
            const PageSection('MIDI'),
            const _MidiSection(),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey<String>('open-midi-map'),
                onPressed: () => unawaited(openPage(context, PulsePage.midi)),
                icon: const Icon(Icons.cable_rounded),
                label: const Text('MIDI map per part…'),
              ),
            ),
            const PageSection('Agent Link (MCP)'),
            const AgentLinkSettings(),
            const PageSection('Reset'),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey<String>('factory-reset'),
                style: FilledButton.styleFrom(
                  backgroundColor: Pc.record,
                  foregroundColor: Pc.onColor(Pc.record),
                ),
                onPressed: () async {
                  final ok = await confirm(
                    context,
                    title: 'Factory reset?',
                    message: 'All patterns, pattern sets, samples, recordings '
                        'and settings are replaced by the factory content. '
                        'This cannot be undone.',
                    action: 'Reset everything',
                    destructive: true,
                  );
                  if (ok) await sc.factoryReset();
                },
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Factory reset…'),
              ),
            ),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}

class _DisplaySettings extends StatelessWidget {
  const _DisplaySettings();

  @override
  Widget build(BuildContext context) {
    final ui = UiScope.of(context);
    return Column(
      children: <Widget>[
        ValueListenableBuilder<bool>(
          valueListenable: ui.lowPower,
          builder: (context, on, _) => SwitchListTile(
            key: const ValueKey<String>('settings-low-power'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Low power'),
            subtitle: const Text('Meters ≤ 15 fps, no motion animation on knobs'),
            value: on,
            onChanged: (v) => ui.lowPower.value = v,
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ui.perfOverlay,
          builder: (context, on, _) => SwitchListTile(
            key: const ValueKey<String>('settings-perf-overlay'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Performance overlay'),
            subtitle: const Text('Frame times, rebuilds, commands, saves'),
            value: on,
            onChanged: (v) => ui.perfOverlay.value = v,
          ),
        ),
      ],
    );
  }
}

class _MidiSection extends StatelessWidget {
  const _MidiSection();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final midi = gb.midi;
    final sc = gb.settings;
    final s = sc.settings;
    if (!midi.isSupported) {
      return Text(
        'MIDI is available in the web version (Chrome/Edge with Web MIDI). '
        'Native MIDI is on the roadmap.',
        style: TextStyle(color: Pc.textMuted, fontSize: 13),
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[midi, midi.access]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!midi.access.value)
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey<String>('enable-midi'),
                onPressed: () => unawaited(midi.requestAccess()),
                icon: const Icon(Icons.cable_rounded),
                label: const Text('Enable MIDI'),
              ),
            )
          else ...<Widget>[
            Row(
              children: <Widget>[
                ValueListenableBuilder<MidiMessage?>(
                  valueListenable: midi.lastMessage,
                  builder: (context, m, _) => _ActivityLed(trigger: m),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'In: ${midi.inputs.isEmpty ? 'none' : midi.inputs.map((p) => p.name).join(', ')}\n'
                    'Out: ${midi.outputs.isEmpty ? 'none' : midi.outputs.map((p) => p.name).join(', ')}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
            ValueListenableBuilder<double?>(
              valueListenable: midi.externalBpm,
              builder: (context, bpm, _) => bpm == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('Following external clock: ${bpm.toStringAsFixed(1)} BPM'),
                    ),
            ),
          ],
          const SizedBox(height: 8),
          ValueStepper(
            label: 'MIDI CHANNEL',
            value: '${s.midiChannel}',
            height: 48,
            onPrevious: s.midiChannel > 1
                ? () => sc.setMidiChannel(s.midiChannel - 1)
                : null,
            onNext: s.midiChannel < 16
                ? () => sc.setMidiChannel(s.midiChannel + 1)
                : null,
          ),
          const FieldLabel('CLOCK MODE'),
          ChoiceRow<ClockMode>(
            values: ClockMode.values,
            selected: s.clockMode,
            labelOf: (m) => m.label.toUpperCase(),
            semanticPrefix: 'Clock mode',
            onSelected: sc.setClockMode,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Send pad notes to MIDI out'),
            value: s.midiNoteOut,
            onChanged: sc.setMidiNoteOut,
          ),
        ],
      ),
    );
  }
}

/// Flashes briefly whenever [trigger] changes.
class _ActivityLed extends StatefulWidget {
  const _ActivityLed({required this.trigger});

  final Object? trigger;

  @override
  State<_ActivityLed> createState() => _ActivityLedState();
}

class _ActivityLedState extends State<_ActivityLed>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
  );

  @override
  void didUpdateWidget(_ActivityLed old) {
    super.didUpdateWidget(old);
    if (!identical(old.trigger, widget.trigger)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, _) => Led(
      level: _c.isAnimating ? 1 - _c.value : 0,
      color: Pc.play,
      size: 12,
    ),
  );
}
