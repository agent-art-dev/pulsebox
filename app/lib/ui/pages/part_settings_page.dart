import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../flows.dart';
import '../panels/part_strip.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';

import 'menu.dart';

/// Part settings: name, voice assign, motion seq mode, sample slot + gain,
/// glide, and all sound parameters as sliders (accessible alternative).
class PartSettingsPage extends StatelessWidget {
  const PartSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[ed, gb.sampler]),
      builder: (context, _) {
        final part = ed.part;
        final slot = part.sampleSlot;
        final meta = slot < 0 ? null : gb.sampler.sample(slot);
        String fmt(PartParam p, double v) => ParamFormat.partParam(
          p,
          v,
          isDrum: ed.isDrum,
          tables: gb.session.tables,
        );
        return PulsePageScaffold(
          title: 'Part ${ed.partIndex + 1} settings',
          children: <Widget>[
            const PartStepper(),
            ListTile(
              key: const ValueKey<String>('part-name'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Name'),
              subtitle: Text(part.name),
              trailing: const Icon(Icons.edit_rounded),
              onTap: () => unawaited(renamePartFlow(context)),
            ),
            const PageSection('Voice'),
            const FieldLabel('VOICE ASSIGN'),
            ChoiceRow<VoiceAssign>(
              values: VoiceAssign.values,
              selected: part.voiceAssign,
              labelOf: (v) => v.label.toUpperCase(),
              semanticPrefix: 'Voice assign',
              onSelected: ed.setVoiceAssign,
            ),
            const SizedBox(height: 4),
            const Text(
              'Mono 1 = retrigger, Mono 2 = legato, Poly 1 = 4 voices, '
              'Poly 2 = 4 voices without retrigger steal.',
              style: TextStyle(fontSize: 12),
            ),
            const FieldLabel('MOTION SEQ'),
            ChoiceRow<MotionSeqMode>(
              values: MotionSeqMode.values,
              selected: part.motionSeqMode,
              labelOf: (m) => m.label.toUpperCase(),
              semanticPrefix: 'Motion sequence',
              onSelected: ed.setMotionSeqMode,
            ),
            SliderRow(
              label: 'Glide',
              value: part[PartParam.glide],
              format: (v) => fmt(PartParam.glide, v),
              onChanged: (v) => ed.setParam(PartParam.glide, v),
            ),
            const PageSection('Part structure'),
            const FieldLabel('PART KIND'),
            PartParamChoice(
              param: PartParam.partKind,
              values: <int>[for (final k in PartKind.values) k.value],
              labelOf: (v) => PartKind.fromValue(v).label.toUpperCase(),
              onSelected: (v) => ed.setPartKind(PartKind.fromValue(v)),
            ),
            const FieldLabel('ACCENT TRACK'),
            PartParamChoice(
              param: PartParam.accentGroup,
              values: <int>[for (final g in AccentGroup.values) g.value],
              labelOf: (v) => AccentGroup.fromValue(v).label.toUpperCase(),
              onSelected: (v) => ed.setAccentGroup(AccentGroup.fromValue(v)),
            ),
            const FieldLabel('FX'),
            const FxSelectRow(),
            const SizedBox(height: 8),
            ValueStepper(
              key: const ValueKey<String>('part-choke'),
              label: 'CHOKE GROUP',
              value: part.chokeGroup == 0 ? 'OFF' : '${part.chokeGroup}',
              height: 48,
              onPrevious: part.chokeGroup > 0
                  ? () => ed.setChokeGroup(part.chokeGroup - 1)
                  : null,
              onNext: part.chokeGroup < 8
                  ? () => ed.setChokeGroup(part.chokeGroup + 1)
                  : null,
            ),
            const Text(
              'Parts in the same choke group cut each other off (the later '
              'part wins), like an open/closed hat pair.',
              style: TextStyle(fontSize: 12),
            ),
            SwitchListTile(
              key: const ValueKey<String>('part-swing-sw'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Swing'),
              subtitle: const Text('Pattern swing applies to this part'),
              value: part.swingSw,
              onChanged: (v) => ed.setSwingSw(v),
            ),
            SwitchListTile(
              key: const ValueKey<String>('part-roll'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Roll'),
              subtitle: const Text('Every step rolls (per-step rolls: ROLL lane)'),
              value: part.roll,
              onChanged: (v) => ed.setRoll(v),
            ),
            const FieldLabel('OUTPUT'),
            PartParamChoice(
              param: PartParam.outBus,
              values: <int>[for (final b in OutBus.values) b.value],
              labelOf: (v) => v == 0 ? 'MAIN (FX + TUBE)' : 'AUX (DRY)',
              onSelected: (v) => ed.setOutBus(OutBus.fromValue(v)),
            ),
            const FieldLabel('GLIDE MODE'),
            PartParamChoice(
              param: PartParam.glideMode,
              values: const <int>[0, 1],
              labelOf: (v) => v == 0 ? 'TIME' : 'TEMPO',
              onSelected: ed.setGlideMode,
            ),
            const PageSection('Sample'),
            ListTile(
              key: const ValueKey<String>('part-sample'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Sample slot'),
              subtitle: Text(
                slot < 0
                    ? 'None'
                    : '${pad3(slot + 1)} ${meta?.name ?? '(empty slot)'}'
                          '${ed.isSampleOsc ? '' : ' – oscillator is not a sample type'}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final list = List<SampleMeta>.of(gb.sampler.samples)
                  ..sort((a, b) => a.slot.compareTo(b.slot));
                if (list.isEmpty) {
                  gb.session.message.value =
                      'No samples yet – record or import one in the Sampler';
                  return;
                }
                final m = await showChoiceDialog<SampleMeta>(
                  context,
                  title: 'Assign sample',
                  values: list,
                  selected: meta,
                  labelOf: (m) => '${pad3(m.slot + 1)}  ${m.name}',
                );
                if (m != null) ed.assignSample(m.slot);
              },
            ),
            SliderRow(
              label: 'Sample gain',
              value: part.sampleGain,
              max: 12,
              format: (v) => fmt(PartParam.sampleGain, v),
              onChanged: (v) => ed.setParam(PartParam.sampleGain, v),
            ),
            const PageSection('Sound parameters'),
            for (final p in PartParam.values)
              if (p.table == null && !p.discrete && p != PartParam.glide &&
                  p != PartParam.sampleGain)
                SliderRow(
                  label: ParamFormat.partParamName(p, isDrum: ed.isDrum),
                  value: part[p],
                  min: p.min,
                  max: p.max,
                  format: (v) => fmt(p, v),
                  onChangeStart: (_) => ed.beginKnob(p),
                  onChanged: (v) => ed.setParam(p, v),
                  onChangeEnd: (_) => ed.endKnob(),
                ),
          ],
        );
      },
    );
  }
}
