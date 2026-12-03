import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';
import 'session_controller.dart';

/// Step sequencing of the selected part: bar selection, step toggling,
/// step edit (notes / velocity / gate in steps / tie), accent tracks, roll
/// lane and step utilities (repeat, random, shift, copy bar).
///
/// Steps are addressed absolutely (0..127); the 16 pads in Sequencer mode
/// show bar [selectedBar] (`step = selectedBar * 16 + pad`).
class SequencerController extends SessionController {
  SequencerController(super.session) {
    session.addTickListener(_onTick);
  }

  int _bar = 0;
  bool _follow = false;

  /// When true, [selectedBar] follows the playhead while playing.
  bool get followPlayhead => _follow;
  set followPlayhead(bool v) {
    if (_follow == v) return;
    _follow = v;
    notifyListeners();
  }

  void _onTick(TickInfo info) {
    if (_follow && info.step >= 0) selectBar(info.step ~/ PeConst.stepsPerBar);
  }

  @override
  void dispose() {
    session.removeTickListener(_onTick);
    super.dispose();
  }

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.selectedPart,
    ...session.slices.allPartSteps,
    ...session.slices.allPartMotion,
    session.slices.patternSettings,
    session.slices.accent(AccentGroup.drum),
    session.slices.accent(AccentGroup.synth),
  ];

  @override
  Object? selectKey() {
    final sel = slices.selectedPart.value;
    final s = slices.patternSettings.value;
    return (
      sel,
      slices.stepsVersion(sel),
      slices.partMotion(sel).value[PartParam.roll],
      s.index,
      s.lengthBars,
      s.lastStep,
      slices.accent(AccentGroup.drum).value,
      slices.accent(AccentGroup.synth).value,
    );
  }

  /// Steps per bar that play (LAST STEP).
  int get lastStep => session.pattern.lastStep;

  /// Whether [step] plays (inside the length and before the last step).
  bool isPlayable(int step) => session.pattern.isPlayable(step);

  int get partIndex => session.selectedPart;
  Part get part => session.part;
  List<SeqStep> get steps => part.steps;
  int get lengthBars => session.pattern.lengthBars;
  int get lengthSteps => session.pattern.lengthSteps;

  /// Bar shown on the 16 step pads (0..lengthBars-1).
  int get selectedBar => _bar.clamp(0, lengthBars - 1).toInt();

  void selectBar(int bar) {
    final b = bar.clamp(0, PeConst.maxBars - 1).toInt();
    if (b == _bar) return;
    _bar = b;
    notifyListeners();
  }

  /// Absolute step of [pad] (0..15) in the selected bar.
  int stepOfPad(int pad) => selectedBar * PeConst.stepsPerBar + pad;

  SeqStep stepAt(int step) => steps[step];
  bool isOn(int step) => steps[step].on;

  /// Default notes for a newly enabled step: the part's last note (drums:
  /// C4, they ignore notes).
  List<int> get defaultNotes => <int>[part.lastNote];

  /// Toggles [step] of the selected part (or [part]).
  void toggleStep(int step, {int? part, double velocity = 0.8}) {
    final p = part ?? partIndex;
    final cur = session.pattern.parts[p].steps[step];
    final next = cur.on
        ? SeqStep.off
        : SeqStep.withNotes(
            <int>[session.pattern.parts[p].lastNote],
            velocity: velocity,
          );
    setStep(step, next, part: p, undoLabel: cur.on ? 'Step off' : 'Step on');
  }

  /// Toggles the step under [pad] in the selected bar.
  void togglePad(int pad) => toggleStep(stepOfPad(pad));

  /// Writes [value] to [step] (model + engine).
  void setStep(
    int step,
    SeqStep value, {
    int? part,
    String? undoLabel = 'Edit step',
    Object? coalesce,
  }) {
    final p = part ?? partIndex;
    session.updatePart(
      p,
      (x) {
        var n = x.withStep(step, value);
        if (value.on && value.notes.isNotEmpty) {
          n = n.copyWith(lastNote: value.notes.first);
        }
        return n;
      },
      undoLabel: undoLabel,
      coalesce: coalesce,
    );
    value.sendTo(session.commands, p, step);
  }

  void _edit(int step, SeqStep Function(SeqStep) f, String label, Object key) {
    final cur = steps[step];
    final base = cur.on ? cur : SeqStep.withNotes(defaultNotes);
    setStep(step, f(base), undoLabel: label, coalesce: (key, partIndex, step));
  }

  /// Replaces the notes (max 4, empty turns the step off for synths).
  void setNotes(int step, List<int> notes) {
    if (notes.isEmpty) {
      setStep(step, SeqStep.off, undoLabel: 'Edit notes');
      return;
    }
    _edit(step, (s) => s.copyWith(notes: notes), 'Edit notes', #notes);
  }

  /// Adds/removes [note] in the step's chord.
  void toggleNote(int step, int note) =>
      _edit(step, (s) => s.toggleNote(note), 'Edit notes', #notes);

  /// Transposes all notes of [step] by [semitones].
  void transposeStep(int step, int semitones) => _edit(
    step,
    (s) => s.copyWith(notes: <int>[for (final n in s.notes) n + semitones]),
    'Transpose step',
    #transpose,
  );

  void setVelocity(int step, double v) =>
      _edit(step, (s) => s.copyWith(velocity: v), 'Velocity', #velocity);

  /// Gate in steps (0.02..128): < 1 ends inside the step, >= 1 holds over
  /// that many played steps (legato into a following note).
  void setGate(int step, double v) =>
      _edit(step, (s) => s.copyWith(gate: v), 'Gate', #gate);

  void setTie(int step, bool tie) =>
      _edit(step, (s) => s.copyWith(tie: tie), 'Tie', #tie);

  // ---- v3.1: chance, condition, micro timing, part length ----

  /// Chance 1..100 % that [step] plays.
  void setChance(int step, int percent) =>
      _edit(step, (s) => s.copyWith(chance: percent), 'Chance', #chance);

  /// Condition [step] plays under (A:B loops, 1ST, FILL …).
  void setCondition(int step, StepCondition c) =>
      _edit(step, (s) => s.copyWith(condition: c), 'Condition', #condition);

  /// Micro timing of [step] in 1/16 step (−8..7, late > 0).
  void setMicro(int step, int sixteenths) =>
      _edit(step, (s) => s.copyWith(micro: sixteenths), 'Micro timing', #micro);

  /// Own length of [part] (default: the selected part) in steps; 0 = follow
  /// the pattern (polymeter when different).
  int partLength({int? part}) =>
      session.pattern.parts[part ?? partIndex][PartParam.partLength].round();

  void setPartLength(int steps, {int? part}) {
    final p = part ?? partIndex;
    final v = steps.clamp(0, PeConst.maxSteps).toDouble();
    session.updatePart(
      p,
      (x) => x.withParam(PartParam.partLength, v),
      undoLabel: 'Part length',
    );
    session.commands.setPartParam(p, PartParam.partLength, v);
  }

  /// Steps of [part] that play: its own length, else the pattern's.
  bool isInPartLength(int step, {int? part}) {
    final len = partLength(part: part);
    return len <= 0 ? isPlayable(step) : step < len;
  }

  // ---- accents (v3) ----

  /// Accent track of [group] in the current pattern.
  AccentTrack accentTrack(AccentGroup group) => session.pattern.accent(group);

  bool isAccent(AccentGroup group, int step) =>
      group != AccentGroup.none && accentTrack(group).steps[step];

  /// Toggles the accent of [step] in [group]'s track.
  void toggleAccent(AccentGroup group, int step) =>
      setAccent(group, step, !isAccent(group, step));

  void setAccent(AccentGroup group, int step, bool on) {
    final part = group.accentPart;
    if (part == null) return;
    final before = accentTrack(group);
    final track = before.withStep(step, on);
    session.updateCurrentPattern(
      (p) => p.withAccent(group, track),
      undoLabel: on ? 'Accent on' : 'Accent off',
    );
    final c = session.commands;
    if (before.isEmpty != track.isEmpty) {
      // First accent / last accent removed: (re)send the whole track.
      c.setPartParam(part, PartParam.level, track.engineLevel);
      for (var s = 0; s < PeConst.maxSteps; s++) {
        c.setStep(part, s, on: track.steps[s]);
      }
      for (var s = 0; s < PeConst.maxSteps; s++) {
        final v = track.levelMotion[s];
        if (v != null) c.setMotion(part, PartParam.level, s, v);
      }
    } else {
      c.setStep(part, step, on: on);
    }
  }

  /// Accent strength 0..1 of [group] (engine: 0 while the track is empty).
  void setAccentLevel(AccentGroup group, double level) {
    final part = group.accentPart;
    if (part == null) return;
    final track = accentTrack(group).withLevel(level);
    session.updateCurrentPattern(
      (p) => p.withAccent(group, track),
      undoLabel: 'Accent level',
      coalesce: (#accentLevel, group),
    );
    session.commands.setPartParam(part, PartParam.level, track.engineLevel);
  }

  /// Clears all accents of [group].
  void clearAccents(AccentGroup group) {
    final part = group.accentPart;
    if (part == null) return;
    final track = AccentTrack(level: accentTrack(group).level);
    session.updateCurrentPattern(
      (p) => p.withAccent(group, track),
      undoLabel: 'Clear accents',
    );
    final c = session.commands
      ..setPartParam(part, PartParam.level, 0)
      ..clearMotion(part);
    for (var s = 0; s < PeConst.maxSteps; s++) {
      c.setStep(part, s, on: false);
    }
  }

  // ---- roll lane (v3) ----

  /// Whether [step] of [part] (default: selected) rolls (roll lane, else
  /// the part's ROLL switch).
  bool isRoll(int step, {int? part}) =>
      session.pattern.parts[part ?? partIndex].rollAt(step);

  /// Sets a per-step roll point (trigger-hold motion lane of
  /// [PartParam.roll]); null clears the point.
  void setRollStep(int step, bool? on, {int? part}) {
    final p = part ?? partIndex;
    final v = on == null ? null : (on ? 1.0 : 0.0);
    session.updatePart(
      p,
      (x) => x.withMotionPoint(PartParam.roll, step, v),
      undoLabel: 'Roll step',
    );
    session.commands.setMotion(p, PartParam.roll, step, v);
  }

  void toggleRollStep(int step, {int? part}) =>
      setRollStep(step, !isRoll(step, part: part), part: part);

  // ---- utilities (v3) ----

  /// Repeat: copies the first [n] steps of the selected part over the rest
  /// of the pattern length.
  void repeatSteps(int n, {int? part}) {
    final p = part ?? partIndex;
    final len = lengthSteps;
    final count = n.clamp(1, len).toInt();
    final src = session.pattern.parts[p].steps;
    final next = List<SeqStep>.of(src);
    for (var i = count; i < len; i++) {
      next[i] = src[i % count];
    }
    session.updatePart(p, (x) => x.copyWith(steps: next), undoLabel: 'Repeat');
    _sendSteps(p, next, 0, len);
  }

  /// Random: shuffles the positions of the selected part's notes among the
  /// playable steps (the multiset of steps is kept). [seed] for tests.
  void randomizePositions({int? part, int? seed}) {
    final p = part ?? partIndex;
    final playable = session.pattern.playableSteps;
    final src = session.pattern.parts[p].steps;
    final values = <SeqStep>[for (final i in playable) src[i]];
    values.shuffle(math.Random(seed));
    final next = List<SeqStep>.of(src);
    for (var k = 0; k < playable.length; k++) {
      next[playable[k]] = values[k];
    }
    session.updatePart(p, (x) => x.copyWith(steps: next), undoLabel: 'Random');
    _sendSteps(p, next, 0, lengthSteps);
  }

  /// Shift Note: transposes all notes of the selected part (±24).
  void shiftNotes(int semitones, {int? part}) {
    final p = part ?? partIndex;
    final d = semitones.clamp(-24, 24).toInt();
    final next = <SeqStep>[
      for (final st in session.pattern.parts[p].steps)
        st.on ? st.transposed(d) : st,
    ];
    session.updatePart(p, (x) => x.copyWith(steps: next), undoLabel: 'Shift notes');
    _sendSteps(p, next, 0, PeConst.maxSteps);
  }

  void _sendSteps(int part, List<SeqStep> steps, int from, int to) {
    for (var i = from; i < to; i++) {
      steps[i].sendTo(session.commands, part, i);
    }
  }

  /// Copies bar [from] to bar [to] for the selected part.
  void copyBar(int from, int to) {
    final p = partIndex;
    final src = steps;
    final next = List<SeqStep>.of(src);
    for (var i = 0; i < PeConst.stepsPerBar; i++) {
      next[to * 16 + i] = src[from * 16 + i];
    }
    session.updatePart(p, (x) => x.copyWith(steps: next), undoLabel: 'Copy bar');
    for (var i = 0; i < PeConst.stepsPerBar; i++) {
      next[to * 16 + i].sendTo(session.commands, p, to * 16 + i);
    }
  }

  /// Shifts the selected part's steps within the pattern length by [delta]
  /// steps (wrapping).
  void shiftSteps(int delta) {
    final p = partIndex;
    final len = lengthSteps;
    final src = steps;
    final next = List<SeqStep>.of(src);
    for (var i = 0; i < len; i++) {
      next[((i + delta) % len + len) % len] = src[i];
    }
    session.updatePart(p, (x) => x.copyWith(steps: next), undoLabel: 'Shift steps');
    for (var i = 0; i < len; i++) {
      next[i].sendTo(session.commands, p, i);
    }
  }

  /// Bar of the playhead (for follow mode / bar LEDs), -1 when stopped.
  ValueListenable<int> get playhead => session.readouts.playhead;
}
