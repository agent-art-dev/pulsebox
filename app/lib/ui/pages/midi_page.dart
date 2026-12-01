import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';
import 'menu.dart';

/// MIDI per part: channel (off / 1–16), drum note, CC map (CC → knob),
/// receive filter (program change = pattern select, CC, SysEx, notes),
/// pitch-bend range.
class MidiPage extends StatelessWidget {
  const MidiPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sc = gb.settings;
    return PulsePageScaffold(
      title: 'MIDI',
      actions: <Widget>[
        TextButton(
          key: const ValueKey<String>('midi-reset'),
          onPressed: () async {
            final ok = await confirm(
              context,
              title: 'Reset the MIDI map?',
              message: 'Channels, drum notes, CC assignments and filters go '
                  'back to the defaults.',
              action: 'Reset',
            );
            if (ok) sc.resetMidiMap();
          },
          child: const Text('RESET'),
        ),
      ],
      children: <Widget>[
        if (!gb.midi.isSupported)
          Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'MIDI runs in the web version (Chrome/Edge with Web MIDI). The '
              'map is stored and used there.',
              style: TextStyle(color: Pc.textMuted, fontSize: 13),
            ),
          ),
        const PageSection('Receive filter'),
        Select<(MidiFilter, int)>(
          listenable: sc,
          select: () => (sc.midiMap.filter, sc.midiMap.bendRange),
          builder: (context, s, _) {
            final (f, bend) = s;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SwitchListTile(
                  key: const ValueKey<String>('midi-filter-pc'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Program change'),
                  subtitle: const Text(
                    'PC 0–127 selects patterns (bank LSB 0 = A01–B64, 1 = C01–D64)',
                  ),
                  value: f.programChange,
                  onChanged: (v) => sc.setMidiFilter(f.copyWith(programChange: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Control change'),
                  value: f.controlChange,
                  onChanged: (v) => sc.setMidiFilter(f.copyWith(controlChange: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Notes'),
                  value: f.notes,
                  onChanged: (v) => sc.setMidiFilter(f.copyWith(notes: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('System exclusive'),
                  value: f.sysex,
                  onChanged: (v) => sc.setMidiFilter(f.copyWith(sysex: v)),
                ),
                ValueStepper(
                  key: const ValueKey<String>('midi-bend'),
                  label: 'PITCH BEND RANGE',
                  value: '±$bend',
                  height: 48,
                  onPrevious: bend > 0 ? () => sc.setBendRange(bend - 1) : null,
                  onNext: bend < 24 ? () => sc.setBendRange(bend + 1) : null,
                ),
              ],
            );
          },
        ),
        const PageSection('Parts: channel & drum note'),
        for (var p = 0; p < PeConst.numParts; p++) _PartMidiRow(part: p),
        const PageSection('CC map'),
        Text(
          'Incoming CCs control the knob of the part on that channel. One CC '
          'per parameter.',
          style: TextStyle(color: Pc.textMuted, fontSize: 12),
        ),
        const SizedBox(height: 6),
        for (final param in PartParam.knobMotionParams) _CcRow(param: param),
        const SizedBox(height: 24),
      ],
    );
  }
}

class _PartMidiRow extends StatelessWidget {
  const _PartMidiRow({required this.part});

  final int part;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sc = gb.settings;
    return Select<(int, int, String)>(
      listenable: Listenable.merge(<Listenable>[sc, gb.patterns]),
      debugLabel: 'midi-part',
      select: () => (
        sc.midiMap.partChannels[part],
        sc.midiMap.drumNotes[part],
        gb.patterns.pattern.parts[part].name,
      ),
      builder: (context, s, _) {
        final (ch, note, name) = s;
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 84,
                child: Text(
                  '${pad2(part + 1)} $name',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Pc.part(part),
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
              Expanded(
                child: ValueStepper(
                  key: ValueKey<String>('midi-ch-$part'),
                  label: 'CHANNEL',
                  value: ch == 0 ? 'OFF' : '$ch',
                  height: 44,
                  onPrevious: ch > 0 ? () => sc.setPartChannel(part, ch - 1) : null,
                  onNext: ch < 16 ? () => sc.setPartChannel(part, ch + 1) : null,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: ValueStepper(
                  key: ValueKey<String>('midi-note-$part'),
                  label: 'DRUM NOTE',
                  value: '${noteName(note)} ($note)',
                  height: 44,
                  onPrevious: note > 0 ? () => sc.setDrumNote(part, note - 1) : null,
                  onNext: note < 127 ? () => sc.setDrumNote(part, note + 1) : null,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CcRow extends StatelessWidget {
  const _CcRow({required this.param});

  final PartParam param;

  @override
  Widget build(BuildContext context) {
    final sc = SessionScope.of(context).settings;
    return Select<int?>(
      listenable: sc,
      select: () => sc.midiMap.ccFor(param),
      builder: (context, cc, _) => ListTile(
        key: ValueKey<String>('midi-cc-${param.name}'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(ParamFormat.partParamName(param)),
        trailing: Text(
          cc == null ? '—' : 'CC $cc',
          style: PulseText.lcd.copyWith(fontSize: 13),
        ),
        onTap: () => unawaited(() async {
          final picked = await showChoiceDialog<int>(
            context,
            title: 'CC for ${ParamFormat.partParamName(param)}',
            values: <int>[-1, for (var i = 0; i < 120; i++) i],
            selected: cc ?? -1,
            labelOf: (i) => i < 0 ? 'None' : 'CC $i',
          );
          if (picked == null) return;
          if (picked < 0) {
            if (cc != null) sc.setCc(cc, null);
          } else {
            sc.setCc(picked, param);
          }
        }()),
      ),
    );
  }
}
