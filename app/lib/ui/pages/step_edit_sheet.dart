import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';

/// Opens the step editor for [step] of the selected part.
Future<void> showStepEditSheet(BuildContext context, int step) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(
      groovebox: gb,
      child: StepEditor(step: step),
    ),
  );
}

/// Per-step editor: notes (up to 4) on a mini keyboard, velocity, gate, tie.
class StepEditor extends StatefulWidget {
  const StepEditor({super.key, required this.step, this.inSheet = true});

  final int step;
  final bool inSheet;

  @override
  State<StepEditor> createState() => _StepEditorState();
}

class _StepEditorState extends State<StepEditor> {
  late int _step = widget.step;
  int? _baseOctave;

  @override
  void didUpdateWidget(StepEditor old) {
    super.didUpdateWidget(old);
    if (old.step != widget.step) _step = widget.step;
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final seq = gb.sequencer;
    return ListenableBuilder(
      listenable: seq,
      builder: (context, _) {
        final s = seq.stepAt(_step);
        final ref = s.on && s.notes.isNotEmpty ? s.notes.first : seq.part.lastNote;
        final base = (_baseOctave ?? (ref ~/ 12)) * 12;
        final inLength = seq.isPlayable(_step);
        return Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            widget.inSheet ? 0 : 8,
            16,
            16 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  IconButton(
                    tooltip: 'Previous step',
                    onPressed: _step > 0 ? () => setState(() => _step--) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Expanded(
                    child: Text(
                      'STEP ${_step + 1} · PART ${seq.partIndex + 1} ${seq.part.name}'
                      '${inLength ? '' : ' (not played)'}',
                      style: PulseText.caption,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next step',
                    onPressed: _step < PeConst.maxSteps - 1
                        ? () => setState(() => _step++)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: LampButton(
                      key: const ValueKey<String>('step-on'),
                      label: s.on ? 'STEP ON' : 'STEP OFF',
                      lit: s.on,
                      onPressed: () => seq.toggleStep(_step),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: Container(
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Pc.lcdBackground,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        s.on && s.notes.isNotEmpty
                            ? ParamFormat.notes(s.notes)
                            : '— — —',
                        style: PulseText.lcd,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  IconButton(
                    tooltip: 'Keyboard octave down',
                    onPressed: base >= 12
                        ? () => setState(() => _baseOctave = base ~/ 12 - 1)
                        : null,
                    icon: const Icon(Icons.keyboard_arrow_left_rounded),
                  ),
                  Expanded(
                    child: SizedBox(
                      height: 96,
                      child: _MiniKeyboard(
                        base: base,
                        octaves: 2,
                        selected: s.on ? s.notes : const <int>[],
                        color: Pc.part(seq.partIndex),
                        onNote: (n) => seq.toggleNote(_step, n),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Keyboard octave up',
                    onPressed: base <= 96
                        ? () => setState(() => _baseOctave = base ~/ 12 + 1)
                        : null,
                    icon: const Icon(Icons.keyboard_arrow_right_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Tap keys to add/remove notes (max ${PeConst.notesPerStep}).',
                style: TextStyle(color: Pc.textMuted, fontSize: 12),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  for (final d in const <int>[-12, -1, 1, 12])
                    OutlinedButton(
                      onPressed: s.on ? () => seq.transposeStep(_step, d) : null,
                      child: Text(
                        d.abs() == 12
                            ? (d > 0 ? 'OCT +' : 'OCT −')
                            : (d > 0 ? '+1' : '−1'),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SliderRow(
                label: 'Velocity',
                value: s.velocity,
                format: ParamFormat.percent,
                onChanged: (v) => seq.setVelocity(_step, v),
              ),
              SliderRow(
                key: const ValueKey<String>('step-gate'),
                label: 'Gate (steps)',
                value: gateToSlider(s.gate),
                format: (v) => formatGate(sliderToGate(v)),
                onChanged: (v) => seq.setGate(_step, sliderToGate(v)),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final g in const <double>[0.25, 0.5, 0.75, 1, 2, 4, 8, 16, 32, 64, 128])
                    ChoiceChip(
                      key: ValueKey<String>('gate-$g'),
                      label: Text(formatGate(g)),
                      selected: (s.gate - g).abs() < 0.001,
                      onSelected: (_) => seq.setGate(_step, g),
                    ),
                ],
              ),
              // ---- v3.1: when / whether the step plays
              const SizedBox(height: 4),
              Text('TRIG', style: PulseText.muted.copyWith(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1)),
              SliderRow(
                key: const ValueKey<String>('step-chance'),
                label: 'Chance',
                value: s.chance.toDouble(),
                min: 1,
                max: 100,
                divisions: 99,
                format: (v) => '${v.round()} %',
                onChanged: s.on ? (v) => seq.setChance(_step, v.round()) : (_) {},
              ),
              SliderRow(
                key: const ValueKey<String>('step-micro'),
                label: 'Micro timing',
                value: s.micro.toDouble(),
                min: -8,
                max: 7,
                divisions: 15,
                format: (v) => v == 0
                    ? 'on grid'
                    : '${v > 0 ? '+' : '−'}${v.abs().round()}/16 ${v > 0 ? 'late' : 'early'}',
                onChanged: s.on ? (v) => seq.setMicro(_step, v.round()) : (_) {},
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final c in StepCondition.values)
                    ChoiceChip(
                      key: ValueKey<String>('cond-${c.name}'),
                      label: Text(c == StepCondition.none ? 'Always' : c.label),
                      tooltip: _condHelp(c),
                      selected: s.condition == c,
                      onSelected: s.on ? (_) => seq.setCondition(_step, c) : null,
                    ),
                ],
              ),
              SwitchListTile(
                key: const ValueKey<String>('step-tie'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Tie (legato into the next note)'),
                value: s.tie,
                onChanged: (v) => seq.setTie(_step, v),
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: LampButton(
                      key: const ValueKey<String>('step-acc-drum'),
                      label: 'ACC DRUM',
                      lit: seq.isAccent(AccentGroup.drum, _step),
                      color: Pc.lcdText,
                      onPressed: () => seq.toggleAccent(AccentGroup.drum, _step),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: LampButton(
                      key: const ValueKey<String>('step-acc-synth'),
                      label: 'ACC SYNTH',
                      lit: seq.isAccent(AccentGroup.synth, _step),
                      color: Pc.lcdText,
                      onPressed: () => seq.toggleAccent(AccentGroup.synth, _step),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: LampButton(
                      key: const ValueKey<String>('step-roll'),
                      label: 'ROLL',
                      lit: seq.isRoll(_step),
                      color: Pc.info,
                      onPressed: () => seq.toggleRollStep(_step),
                    ),
                  ),
                ],
              ),
              if (s.on)
                TextButton.icon(
                  onPressed: () => seq.setNotes(_step, const <int>[]),
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Clear step'),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _MiniKeyboard extends StatelessWidget {
  const _MiniKeyboard({
    required this.base,
    required this.octaves,
    required this.selected,
    required this.color,
    required this.onNote,
  });

  final int base;
  final int octaves;
  final List<int> selected;
  final Color color;
  final ValueChanged<int> onNote;

  @override
  Widget build(BuildContext context) {
    final whites = <int>[
      for (var n = base; n < base + 12 * octaves + 1; n++)
        if (!isBlackKey(n)) n,
    ];
    return LayoutBuilder(
      builder: (context, c) {
        final ww = c.maxWidth / whites.length;
        final children = <Widget>[];
        for (var i = 0; i < whites.length; i++) {
          final n = whites[i];
          children.add(
            Positioned(
              left: i * ww,
              top: 0,
              bottom: 0,
              width: ww,
              child: _Key(
                note: n,
                black: false,
                on: selected.contains(n),
                color: color,
                onTap: () => onNote(n),
              ),
            ),
          );
        }
        for (var i = 0; i < whites.length; i++) {
          final n = whites[i] + 1;
          if (!isBlackKey(n) || n >= base + 12 * octaves) continue;
          children.add(
            Positioned(
              left: (i + 1) * ww - ww * 0.32,
              top: 0,
              width: ww * 0.64,
              height: c.maxHeight * 0.6,
              child: _Key(
                note: n,
                black: true,
                on: selected.contains(n),
                color: color,
                onTap: () => onNote(n),
              ),
            ),
          );
        }
        return Stack(children: children);
      },
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({
    required this.note,
    required this.black,
    required this.on,
    required this.color,
    required this.onTap,
  });

  final int note;
  final bool black;
  final bool on;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = on
        ? color
        : (black ? const Color(0xFF15171A) : const Color(0xFFD9DCE0));
    return Semantics(
      button: true,
      toggled: on,
      label: noteName(note),
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 0.5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(4)),
            border: Border.all(color: Colors.black, width: 0.8),
          ),
          alignment: Alignment.bottomCenter,
          padding: const EdgeInsets.only(bottom: 3),
          child: !black && note % 12 == 0
              ? Text(
                  noteName(note),
                  style: TextStyle(
                    fontSize: 9,
                    color: Pc.onColor(bg),
                    fontWeight: FontWeight.w700,
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

/// Gate slider position (0..1, logarithmic) ↔ gate in steps (0.02..128).
double sliderToGate(double t) {
  const lo = SeqStep.minGate;
  const hi = SeqStep.maxGate;
  final g = lo * math.pow(hi / lo, t.clamp(0.0, 1.0));
  // Snap to whole steps above one step.
  return g >= 1 ? g.roundToDouble() : (g * 100).roundToDouble() / 100;
}

String _condHelp(StepCondition c) => switch (c) {
  StepCondition.none => 'Plays every loop',
  StepCondition.first => 'Only in the first loop after start',
  StepCondition.notFirst => 'In every loop except the first',
  StepCondition.fill => 'Only while FILL is on',
  StepCondition.notFill => 'Rests while FILL is on',
  _ => 'Plays in loop ${c.label.split(':').first} of every ${c.label.split(':').last}',
};

double gateToSlider(double gate) {
  const lo = SeqStep.minGate;
  const hi = SeqStep.maxGate;
  final g = gate.clamp(lo, hi);
  return (math.log(g / lo) / math.log(hi / lo)).clamp(0.0, 1.0).toDouble();
}

String formatGate(double g) => g >= 1
    ? '${g.round()} st'
    : '${(g * 100).round()}%';
