import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../flows.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Pattern settings: name, BPM, swing, length, beat, level, key, scale,
/// chord set, groove, MFX type, chain, arp type.
class PatternSettingsPage extends StatelessWidget {
  const PatternSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    final t = gb.transport;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[pc, t]),
      builder: (context, _) {
        final p = pc.pattern;
        final tables = gb.session.tables;
        return PulsePageScaffold(
          title: 'Pattern ${Project.patternLabel(pc.currentIndex)} settings',
          children: <Widget>[
            ListTile(
              key: const ValueKey<String>('ps-name'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Name'),
              subtitle: Text(p.name),
              trailing: const Icon(Icons.edit_rounded),
              onTap: () => unawaited(renamePatternFlow(context)),
            ),
            const PageSection('Timing'),
            SliderRow(
              label: 'Tempo',
              value: p.bpm,
              min: 20,
              max: 300,
              format: (v) => '${v.toStringAsFixed(1)} BPM',
              onChangeStart: (_) => t.beginBpmGesture(),
              onChanged: (v) => t.setBpm((v * 10).roundToDouble() / 10),
              onChangeEnd: (_) => t.endBpmGesture(),
            ),
            SliderRow(
              label: 'Swing',
              value: p.swing,
              min: -0.75,
              max: 0.75,
              format: ParamFormat.bipolarPercent,
              onChangeStart: gestureStart(gb, #swing),
              onChanged: pc.setSwing,
              onChangeEnd: gestureEnd(gb, #swing),
            ),
            if (!pc.swingActive)
              const Text(
                'Swing is ignored for triplet beats (classic mode).',
                style: TextStyle(fontSize: 12),
              ),
            const FieldLabel('LENGTH (BARS)'),
            ChoiceRow<int>(
              key: const ValueKey<String>('ps-bars-a'),
              values: const <int>[1, 2, 3, 4],
              selected: p.lengthBars,
              labelOf: (v) => '$v',
              semanticPrefix: 'Length bars',
              onSelected: pc.setLengthBars,
            ),
            const SizedBox(height: 4),
            ChoiceRow<int>(
              key: const ValueKey<String>('ps-bars-b'),
              values: const <int>[5, 6, 7, 8],
              selected: p.lengthBars,
              labelOf: (v) => '$v',
              semanticPrefix: 'Length bars',
              onSelected: pc.setLengthBars,
            ),
            const SizedBox(height: 8),
            ValueStepper(
              key: const ValueKey<String>('ps-last-step'),
              label: 'LAST STEP (STEPS PER BAR)',
              value: '${p.lastStep} · ${p.lengthBars * p.lastStep} steps',
              height: 48,
              onPrevious: p.lastStep > 1 ? () => pc.setLastStep(p.lastStep - 1) : null,
              onNext: p.lastStep < 16 ? () => pc.setLastStep(p.lastStep + 1) : null,
            ),
            const FieldLabel('ROLL TYPE (HITS PER STEP)'),
            ChoiceRow<int>(
              key: const ValueKey<String>('ps-roll-type'),
              values: const <int>[2, 3, 4],
              selected: p.rollType,
              labelOf: (v) => '$v',
              semanticPrefix: 'Roll type',
              onSelected: pc.setRollType,
            ),
            const FieldLabel('BEAT'),
            ChoiceRow<Beat>(
              values: Beat.values,
              selected: p.beat,
              labelOf: (b) => b.label,
              semanticPrefix: 'Beat',
              onSelected: pc.setBeat,
            ),
            const PageSection('Level & groove'),
            SliderRow(
              label: 'Pattern level',
              value: p.level,
              format: ParamFormat.percent,
              onChangeStart: gestureStart(gb, #patternLevel),
              onChanged: pc.setLevel,
              onChangeEnd: gestureEnd(gb, #patternLevel),
            ),
            _Picker(
              label: 'Groove type',
              value: tables.nameOf(PeTable.groove, p.grooveType),
              onTap: () async {
                final i = await showTablePicker(
                  context,
                  title: 'Groove type',
                  entries: tables.groove,
                  current: p.grooveType,
                );
                if (i != null) pc.setGrooveType(i);
              },
            ),
            SliderRow(
              label: 'Groove depth',
              value: p.grooveDepth,
              format: ParamFormat.percent,
              onChanged: pc.setGrooveDepth,
            ),
            const PageSection('Key & scale'),
            const FieldLabel('KEY'),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: <Widget>[
                for (var k = 0; k < 12; k++)
                  ChoiceChip(
                    label: Text(pitchClassNames[k]),
                    selected: p.key == k,
                    onSelected: (_) => pc.setKey(k),
                  ),
              ],
            ),
            _Picker(
              label: 'Scale',
              value: p.scale.label,
              onTap: () async {
                final s = await showChoiceDialog<Scale>(
                  context,
                  title: 'Scale',
                  values: Scale.values,
                  selected: p.scale,
                  labelOf: (s) => s.label,
                );
                if (s != null) pc.setScale(s);
              },
            ),
            const FieldLabel('CHORD SET'),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: <Widget>[
                for (final c in ChordSet.values)
                  ChoiceChip(
                    label: Text(c.label),
                    selected: p.chordSet == c.index,
                    onSelected: (_) => pc.setChordSet(c.index),
                  ),
              ],
            ),
            const PageSection('Effects & arpeggiator'),
            _Picker(
              label: 'Master FX type',
              value: tables.nameOf(PeTable.mfx, p.mfxType),
              onTap: () async {
                final i = await showTablePicker(
                  context,
                  title: 'Master FX type',
                  entries: tables.mfx,
                  current: p.mfxType,
                );
                if (i != null) pc.setMfxType(i);
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('MFX hold'),
              subtitle: const Text('Keep the master effect on after release'),
              value: p.mfxHold,
              onChanged: pc.setMfxHold,
            ),
            _Picker(
              label: 'Arp type',
              value: tables.nameOf(PeTable.arp, p.arpType),
              onTap: () async {
                final i = await showTablePicker(
                  context,
                  title: 'Arp type',
                  entries: tables.arp,
                  current: p.arpType,
                );
                if (i != null) pc.setArpType(i);
              },
            ),
            _Picker(
              label: 'Arp scale (ribbon slider)',
              value: p.arpScale.label,
              onTap: () async {
                final a = await showChoiceDialog<ArpScale>(
                  context,
                  title: 'Arp scale',
                  values: ArpScale.values,
                  selected: p.arpScale,
                  labelOf: (a) => a.label,
                );
                if (a != null) pc.setArpScale(a);
              },
            ),
            ValueStepper(
              key: const ValueKey<String>('ps-arp-span'),
              label: 'ARP SPAN',
              value: '${p.arpSpan} OCT',
              height: 48,
              onPrevious: p.arpSpan > 1 ? () => pc.setArpSpan(p.arpSpan - 1) : null,
              onNext: p.arpSpan < 4 ? () => pc.setArpSpan(p.arpSpan + 1) : null,
            ),
            const PageSection('Chain'),
            const ChainEditor(),
          ],
        );
      },
    );
  }
}

class _Picker extends StatelessWidget {
  const _Picker({required this.label, required this.value, required this.onTap});

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: Text(value.isEmpty ? '—' : value),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
  );
}

/// CHAIN REPEAT / CHAIN TO of the current pattern.
class ChainEditor extends StatelessWidget {
  const ChainEditor({super.key});

  @override
  Widget build(BuildContext context) {
    final pc = SessionScope.of(context).patterns;
    return ListenableBuilder(
      listenable: pc,
      builder: (context, _) {
        final p = pc.pattern;
        final to = p.chainTo;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ListTile(
              key: const ValueKey<String>('chain-to'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Chain to'),
              subtitle: Text(
                to == null ? 'Off (loop forever)' : '${pad3(to + 1)} ${pc.nameOf(to)}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final i = await showPatternPicker(
                  context,
                  title: 'Chain to',
                  selected: to,
                  allowNone: true,
                );
                if (i == null) return;
                pc.setChainTo(i == kNoPattern ? null : i);
              },
            ),
            ValueStepper(
              label: 'CHAIN REPEAT',
              value: '${p.chainRepeat}×',
              height: 48,
              onPrevious: p.chainRepeat > 1
                  ? () => pc.setChainRepeat(p.chainRepeat - 1)
                  : null,
              onNext: p.chainRepeat < 64
                  ? () => pc.setChainRepeat(p.chainRepeat + 1)
                  : null,
            ),
          ],
        );
      },
    );
  }
}
