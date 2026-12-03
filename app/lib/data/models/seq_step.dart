import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'json_utils.dart';

/// One sequencer step of one part: up to 4 notes (chord), velocity and gate.
///
/// Schema v3: [gate] is measured in **steps** (0.02…128). Values below 1
/// end inside the step; a gate that reaches the start of the next note of
/// the part (≥ 1 when the next step is set) plays legato (no retrigger of
/// oscillator/EG/mod). `gate == 1.0` is exactly the v2 "tie" (legato into
/// the next step); [tie] is kept as a derived alias (`gate >= 1`).
///
/// (Named `SeqStep` rather than `Step` to avoid clashing with Material's
/// `Step` widget.)
@immutable
final class SeqStep {
  /// [tie] true raises [gate] to at least 1.0 (v2 compatibility).
  const SeqStep({
    this.on = false,
    this.notes = const <int>[],
    double velocity = 0.8,
    double gate = 0.5,
    bool tie = false,
    this.chance = 100,
    this.condition = StepCondition.none,
    this.micro = 0,
  }) : velocity = velocity,
       gate = tie && gate < 1.0 ? 1.0 : gate;

  /// A step that is on with [notes] (sorted, unique, max 4, clamped).
  factory SeqStep.withNotes(
    List<int> notes, {
    double velocity = 0.8,
    double gate = 0.5,
    bool tie = false,
  }) => SeqStep(
    on: true,
    notes: normalizeNotes(notes),
    velocity: velocity.clamp(0.0, 1.0).toDouble(),
    gate: clampGate(gate),
    tie: tie,
  );

  static const SeqStep off = SeqStep();
  static const double minGate = 0.02;

  /// Longest gate (steps) = the whole 8-bar pattern.
  static const double maxGate = 128;

  /// Gate written when a tie is removed from a step whose gate was >= 1.
  static const double untieGate = 0.75;

  static double clampGate(double g) =>
      (g.isNaN ? 0.5 : g).clamp(minGate, maxGate).toDouble();

  final bool on;

  /// MIDI notes 0..127, ascending, max [PeConst.notesPerStep]. Drum parts
  /// ignore notes (empty is fine).
  final List<int> notes;

  /// 0..1.
  final double velocity;

  /// Gate length in steps (0.02..128).
  final double gate;

  /// Chance the step plays, 1..100 % (v3.1).
  final int chance;

  /// Condition (A:B loops, 1ST, FILL …) the step plays under (v3.1).
  final StepCondition condition;

  /// Micro timing in 1/16 step, −8..7 (late > 0, v3.1).
  final int micro;

  /// Whether chance, condition or micro timing differ from a plain step.
  bool get hasTrigFlags =>
      chance < 100 || condition != StepCondition.none || micro != 0;

  /// v2 alias: legato into the next step (`gate >= 1`).
  bool get tie => gate >= 1.0;

  /// The gate value sent to the engine (steps; v3 ABI).
  double get engineGate => clampGate(gate);

  /// Number of steps this note covers, rounded up (at least 1).
  int get coveredSteps => gate <= 1 ? 1 : gate.ceil();

  bool get isChord => notes.length > 1;

  /// Sorted, de-duplicated, clamped, max 4.
  static List<int> normalizeNotes(Iterable<int> notes) {
    final set = <int>{
      for (final n in notes)
        if (n >= 0 && n <= 127) n,
    }.toList()..sort();
    return List<int>.unmodifiable(
      set.length > PeConst.notesPerStep
          ? set.sublist(0, PeConst.notesPerStep)
          : set,
    );
  }

  /// [tie] true sets the gate to at least 1 step; false shortens a gate of
  /// >= 1 step to [untieGate].
  SeqStep copyWith({
    bool? on,
    List<int>? notes,
    double? velocity,
    double? gate,
    bool? tie,
    int? chance,
    StepCondition? condition,
    int? micro,
  }) {
    var g = clampGate(gate ?? this.gate);
    if (tie == true && g < 1.0) g = 1.0;
    if (tie == false && g >= 1.0) g = untieGate;
    return SeqStep(
      on: on ?? this.on,
      notes: notes == null ? this.notes : normalizeNotes(notes),
      velocity: (velocity ?? this.velocity).clamp(0.0, 1.0).toDouble(),
      gate: g,
      chance: (chance ?? this.chance).clamp(1, 100).toInt(),
      condition: condition ?? this.condition,
      micro: (micro ?? this.micro).clamp(-8, 7).toInt(),
    );
  }

  /// Adds [note] (if room) or removes it when already present.
  SeqStep toggleNote(int note) {
    if (notes.contains(note)) {
      return copyWith(notes: <int>[for (final n in notes) if (n != note) n]);
    }
    if (notes.length >= PeConst.notesPerStep) return this;
    return copyWith(notes: <int>[...notes, note]);
  }

  /// Copy with all notes shifted by [semitones] (notes leaving 0..127 are
  /// dropped; a note-less synth step stays on with no notes).
  SeqStep transposed(int semitones) => semitones == 0
      ? this
      : copyWith(notes: <int>[for (final n in notes) n + semitones]);

  /// Sends this step to [sink] for [part]/[step].
  void sendTo(EngineCommands sink, int part, int step) {
    if (!on) {
      sink.setStep(part, step, on: false);
    } else {
      sink.setStep(
        part,
        step,
        on: true,
        notes: notes,
        velocity: velocity,
        gate: engineGate,
        chance: chance,
        condition: condition,
        micro: micro,
      );
    }
  }

  /// Compact JSON (only used for steps that are on): `{n, v, g}`; `g` in
  /// steps.
  /// v3.1 adds `p` (chance %), `c` (condition label) and `m` (micro
  /// timing, 1/16 step) – only when they differ from the defaults.
  Map<String, Object?> toJson() => <String, Object?>{
    'n': notes,
    'v': round4(velocity),
    'g': round4(gate),
    if (chance < 100) 'p': chance,
    if (condition != StepCondition.none) 'c': condition.label,
    if (micro != 0) 'm': micro,
  };

  /// Reads v3 JSON. Lenient: a v2 `t: true` raises the gate to 1.
  factory SeqStep.fromJson(Map<String, Object?> json) => SeqStep(
    on: true,
    notes: normalizeNotes(<int>[
      for (final n in asJsonList(json['n']))
        if (asInt(n) != null) asInt(n)!,
    ]),
    velocity: readDouble(json, 'v', 0.8, min: 0, max: 1),
    gate: readDouble(json, 'g', 0.5, min: minGate, max: maxGate),
    tie: readBool(json, 't', false),
    chance: (asInt(json['p']) ?? 100).clamp(1, 100).toInt(),
    condition: json['c'] is String
        ? (StepCondition.tryParse(json['c']! as String) ?? StepCondition.none)
        : StepCondition.none,
    micro: (asInt(json['m']) ?? 0).clamp(-8, 7).toInt(),
  );

  @override
  bool operator ==(Object other) =>
      other is SeqStep &&
      other.on == on &&
      listEquals(other.notes, notes) &&
      other.velocity == velocity &&
      other.gate == gate &&
      other.chance == chance &&
      other.condition == condition &&
      other.micro == micro;

  @override
  int get hashCode => Object.hash(
    on,
    Object.hashAll(notes),
    velocity,
    gate,
    chance,
    condition,
    micro,
  );

  @override
  String toString() =>
      'SeqStep(on: $on, notes: $notes, vel: $velocity, gate: $gate'
      '${hasTrigFlags ? ', chance: $chance, cond: ${condition.label}, micro: $micro' : ''})';
}
