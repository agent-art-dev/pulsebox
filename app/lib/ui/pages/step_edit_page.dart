import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/part_strip.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';
import 'step_edit_sheet.dart';

/// Step edit: the 64 steps of the selected part; the chosen step is edited
/// below (notes, velocity, gate, tie). Also copy bar / shift steps.
class StepEditPage extends StatefulWidget {
  const StepEditPage({super.key});

  @override
  State<StepEditPage> createState() => _StepEditPageState();
}

class _StepEditPageState extends State<StepEditPage> {
  int _step = 0;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final seq = gb.sequencer;
    return PulsePageScaffold(
      title: 'Step edit',
      children: <Widget>[
        const PartStepper(),
        const SizedBox(height: 12),
        ListenableBuilder(
          listenable: seq,
          builder: (context, _) => Column(
            children: <Widget>[
              for (var bar = 0; bar < PeConst.maxBars; bar++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: 28,
                        child: Text(
                          '${bar + 1}',
                          style: TextStyle(color: Pc.textMuted),
                        ),
                      ),
                      for (var i = 0; i < 16; i++)
                        Expanded(
                          child: _StepCell(
                            key: ValueKey<String>('cell-${bar * 16 + i}'),
                            step: bar * 16 + i,
                            data: seq.stepAt(bar * 16 + i),
                            selected: _step == bar * 16 + i,
                            inLength: seq.isPlayable(bar * 16 + i),
                            color: Pc.part(seq.partIndex),
                            onTap: () => setState(() => _step = bar * 16 + i),
                            onLongPress: () => seq.toggleStep(bar * 16 + i),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        Text(
          'Tap a step to edit it, long-press to toggle it.',
          style: TextStyle(color: Pc.textMuted, fontSize: 12),
        ),
        const PageSection('Step'),
        StepEditor(key: ValueKey<int>(_step), step: _step, inSheet: false),
        const PageSection('Bars'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (var from = 0; from < PeConst.maxBars; from++)
              OutlinedButton(
                onPressed: () async {
                  final to = await showDialog<int>(
                    context: context,
                    builder: (context) => SimpleDialog(
                      title: Text('Copy bar ${from + 1} to…'),
                      children: <Widget>[
                        for (var t = 0; t < PeConst.maxBars; t++)
                          if (t != from)
                            SimpleDialogOption(
                              onPressed: () => Navigator.of(context).pop(t),
                              child: Text('Bar ${t + 1}'),
                            ),
                      ],
                    ),
                  );
                  if (to != null) seq.copyBar(from, to);
                },
                child: Text('Copy bar ${from + 1}…'),
              ),
            OutlinedButton.icon(
              onPressed: () => seq.shiftSteps(-1),
              icon: const Icon(Icons.chevron_left),
              label: const Text('Shift left'),
            ),
            OutlinedButton.icon(
              onPressed: () => seq.shiftSteps(1),
              icon: const Icon(Icons.chevron_right),
              label: const Text('Shift right'),
            ),
          ],
        ),
        const PageSection('Utilities'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton(
              key: const ValueKey<String>('util-repeat'),
              onPressed: () async {
                final n = await showChoiceDialog<int>(
                  context,
                  title: 'Repeat the first … steps',
                  values: const <int>[1, 2, 3, 4, 6, 8, 12, 16, 32, 64],
                  labelOf: (v) => '$v',
                );
                if (n != null) seq.repeatSteps(n);
              },
              child: const Text('Repeat…'),
            ),
            OutlinedButton(
              key: const ValueKey<String>('util-random'),
              onPressed: seq.randomizePositions,
              child: const Text('Random'),
            ),
            OutlinedButton(
              onPressed: () => seq.shiftNotes(-12),
              child: const Text('Notes −12'),
            ),
            OutlinedButton(
              onPressed: () => seq.shiftNotes(-1),
              child: const Text('Notes −1'),
            ),
            OutlinedButton(
              onPressed: () => seq.shiftNotes(1),
              child: const Text('Notes +1'),
            ),
            OutlinedButton(
              onPressed: () => seq.shiftNotes(12),
              child: const Text('Notes +12'),
            ),
          ],
        ),
        const PageSection('Accents'),
        ListenableBuilder(
          listenable: seq,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (final g in const <AccentGroup>[AccentGroup.drum, AccentGroup.synth])
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SliderRow(
                        key: ValueKey<String>('accent-level-${g.name}'),
                        label: '${g.label} accent',
                        value: seq.accentTrack(g).level,
                        format: ParamFormat.percent,
                        onChanged: (v) => seq.setAccentLevel(g, v),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Clear ${g.label.toLowerCase()} accents',
                      onPressed: () => seq.clearAccents(g),
                      icon: const Icon(Icons.clear_all_rounded),
                    ),
                  ],
                ),
              Text(
                'Accent steps are set in the Steps tile (ACC lanes) or per '
                'step above. A part follows a track via its ACCENT setting '
                '(Part settings).',
                style: TextStyle(color: Pc.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StepCell extends StatelessWidget {
  const _StepCell({
    super.key,
    required this.step,
    required this.data,
    required this.selected,
    required this.inLength,
    required this.color,
    required this.onTap,
    required this.onLongPress,
  });

  final int step;
  final SeqStep data;
  final bool selected;
  final bool inLength;
  final Color color;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: 'Step ${step + 1}${data.on ? ', ${ParamFormat.notes(data.notes)}' : ', off'}',
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Opacity(
          opacity: inLength ? 1 : 0.35,
          child: Container(
            height: 44,
            margin: const EdgeInsets.all(1.5),
            decoration: BoxDecoration(
              color: data.on
                  ? color.withValues(alpha: 0.4 + 0.6 * data.velocity)
                  : Pc.panelRaised,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: selected ? Pc.text : Pc.panelEdge,
                width: selected ? 2 : 1,
              ),
            ),
            alignment: Alignment.center,
            child: data.on && data.isChord
                ? const Icon(Icons.queue_music_rounded, size: 12, color: Colors.black)
                : (data.tie
                      ? const Icon(Icons.link_rounded, size: 12, color: Colors.black)
                      : null),
          ),
        ),
      ),
    );
  }
}
