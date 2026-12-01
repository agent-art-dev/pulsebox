import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'json_utils.dart';
import 'seq_step.dart';

/// One motion-sequence lane: a value per step (null = no point).
typedef MotionLane = List<double?>;

/// One of the 16 parts of a pattern: sound parameters, 128 steps and motion
/// sequences.
///
/// Sound parameters are stored in engine units (see `pulse_engine.h`) in
/// [params], indexed by [PartParam.value], so they can be pushed 1:1.
/// Table parameters ([PartParam.oscType], [PartParam.filterType],
/// [PartParam.modType], [PartParam.ifxType]) store the table *index* in
/// [params] and the entry *name* in [tableNames]; after the engine tables are
/// known the session re-resolves indices from names (so files survive engine
/// table changes). A table name may be a *query* (`'kick 909|kick#kick'`,
/// see `TableResolver`) – factory content uses that. [waveName] does the same
/// for [PartParam.oscWave] (wave list of the selected oscillator model).
///
/// v3: [kind] mirrors [PartParam.partKind]; [PartParam.baseNote] always
/// equals [lastNote].
@immutable
final class Part {
  factory Part({
    String name = 'PART',
    List<double>? params,
    Map<PartParam, String>? tableNames,
    List<SeqStep>? steps,
    Map<PartParam, MotionLane>? motion,
    int lastNote = 60,
    String waveName = '',
  }) {
    final ln = lastNote.clamp(0, 127).toInt();
    return Part._(
      name,
      _normParams(params, ln),
      _normTables(tableNames),
      _normSteps(steps),
      _normMotion(motion),
      ln,
      waveName,
    );
  }

  /// Trusted constructor: every argument is already normalized (used by
  /// [copyWith] to keep unchanged fields – and their identity – as they are).
  Part._(
    this.name,
    this.params,
    this.tableNames,
    this.steps,
    this.motion,
    this.lastNote,
    this.waveName,
  );

  static List<double> _normParams(List<double>? params, int lastNote) =>
      List<double>.unmodifiable(<double>[
        for (final p in PartParam.values)
          p == PartParam.baseNote
              ? lastNote.toDouble()
              : p.clamp(
                  (params != null && p.value < params.length)
                      ? params[p.value]
                      : p.defaultValue,
                ),
      ]);

  static Map<PartParam, String> _normTables(Map<PartParam, String>? t) =>
      Map<PartParam, String>.unmodifiable(<PartParam, String>{
        for (final e in (t ?? const <PartParam, String>{}).entries)
          if (e.key.table != null) e.key: e.value,
      });

  static List<SeqStep> _normSteps(List<SeqStep>? steps) =>
      List<SeqStep>.unmodifiable(<SeqStep>[
        for (var i = 0; i < PeConst.maxSteps; i++)
          (steps != null && i < steps.length) ? steps[i] : SeqStep.off,
      ]);

  static Map<PartParam, MotionLane> _normMotion(
    Map<PartParam, MotionLane>? motion,
  ) => Map<PartParam, MotionLane>.unmodifiable(<PartParam, MotionLane>{
    for (final e in (motion ?? const <PartParam, MotionLane>{}).entries)
      if (e.key.motion && e.value.any((v) => v != null))
        e.key: List<double?>.unmodifiable(<double?>[
          for (var i = 0; i < PeConst.maxSteps; i++)
            (i < e.value.length && e.value[i] != null)
                ? e.key.clamp(e.value[i]!)
                : null,
        ]),
  });

  /// Builds a part from named parameter values (unspecified = default).
  factory Part.from({
    String name = 'PART',
    Map<PartParam, double> values = const <PartParam, double>{},
    Map<PartParam, String> tableNames = const <PartParam, String>{},
    List<SeqStep>? steps,
    Map<PartParam, MotionLane>? motion,
    int lastNote = 60,
    String waveName = '',
  }) => Part(
    name: name,
    params: <double>[
      for (final p in PartParam.values) values[p] ?? p.defaultValue,
    ],
    tableNames: tableNames,
    steps: steps,
    motion: motion,
    lastNote: lastNote,
    waveName: waveName,
  );

  /// Display name (max ~8 chars look best on pads).
  final String name;

  /// Exactly [PartParam.count] values, engine units.
  final List<double> params;

  /// Names (or queries) of the table entries for the table params.
  final Map<PartParam, String> tableNames;

  /// Name (or `|` query) of the selected WAVE of the oscillator model
  /// ('' = keep the stored [PartParam.oscWave] index).
  final String waveName;

  /// Exactly [PeConst.maxSteps] steps.
  final List<SeqStep> steps;

  /// Motion lanes of motion-capable params that have at least one point.
  final Map<PartParam, MotionLane> motion;

  /// Last note played/entered on this part (default note for new steps and
  /// ribbon/slider centre note = [PartParam.baseNote]).
  final int lastNote;

  // ---- typed getters ----

  double operator [](PartParam p) => params[p.value];

  int get oscType => this[PartParam.oscType].round();
  int get filterType => this[PartParam.filterType].round();
  int get modType => this[PartParam.modType].round();
  int get ifxType => this[PartParam.ifxType].round();
  double get level => this[PartParam.level];
  double get pan => this[PartParam.pan];
  double get pitch => this[PartParam.pitch];
  double get cutoff => this[PartParam.cutoff];
  bool get muted => this[PartParam.mute] >= 0.5;
  bool get ampEg => this[PartParam.ampEg] >= 0.5;
  bool get mfxSend => this[PartParam.mfxSend] >= 0.5;
  bool get ifxOn => this[PartParam.ifxOn] >= 0.5;
  VoiceAssign get voiceAssign =>
      VoiceAssign.fromValue(this[PartParam.voiceAssign].round());
  MotionSeqMode get motionSeqMode =>
      MotionSeqMode.fromValue(this[PartParam.motionSeq].round());
  int get sampleSlot => this[PartParam.sampleSlot].round();
  double get sampleGain => this[PartParam.sampleGain];

  // v3
  int get oscWave => this[PartParam.oscWave].round();
  double get oscEdit2 => this[PartParam.oscEdit2];
  double get drive => this[PartParam.drive];
  ModDest get modDest => ModDest.fromValue(this[PartParam.modDest].round());
  int get modSync => this[PartParam.modSync].round();
  double get fineTune => this[PartParam.fineTune];
  bool get roll => this[PartParam.roll] >= 0.5;
  bool get swingSw => this[PartParam.swingSw] >= 0.5;
  AccentGroup get accentGroup =>
      AccentGroup.fromValue(this[PartParam.accentGroup].round());
  int get fxSelect => this[PartParam.fxSelect].round();
  int get chokeGroup => this[PartParam.chokeGroup].round();
  OutBus get outBus => OutBus.fromValue(this[PartParam.outBus].round());
  int get glideMode => this[PartParam.glideMode].round();
  PartKind get kind => PartKind.fromValue(this[PartParam.partKind].round());
  int get baseNote => lastNote;

  String tableName(PartParam p) => tableNames[p] ?? '';

  bool get hasMotion => motion.isNotEmpty;
  bool get hasSequence => steps.any((s) => s.on);

  /// Steps with a roll motion point >= 0.5 (per-step roll lane).
  bool rollAt(int step) {
    final lane = motion[PartParam.roll];
    final v = lane == null ? null : lane[step];
    return v != null ? v >= 0.5 : roll;
  }

  // ---- modifiers ----

  /// Copy with the given fields replaced. Unchanged fields keep their
  /// identity (slices compare steps / motion by identity).
  Part copyWith({
    String? name,
    List<double>? params,
    Map<PartParam, String>? tableNames,
    List<SeqStep>? steps,
    Map<PartParam, MotionLane>? motion,
    int? lastNote,
    String? waveName,
  }) {
    final ln = lastNote == null ? this.lastNote : lastNote.clamp(0, 127).toInt();
    return Part._(
      name ?? this.name,
      (params == null && ln == this.lastNote)
          ? this.params
          : _normParams(params ?? this.params, ln),
      tableNames == null ? this.tableNames : _normTables(tableNames),
      steps == null ? this.steps : _normSteps(steps),
      motion == null ? this.motion : _normMotion(motion),
      ln,
      waveName ?? this.waveName,
    );
  }

  /// Copy with [param] set to [value] (clamped). For table params prefer
  /// [withTable] so the name stays in sync. [PartParam.baseNote] sets
  /// [lastNote].
  Part withParam(PartParam param, double value) {
    if (param == PartParam.baseNote) {
      return copyWith(lastNote: param.clamp(value).round());
    }
    final next = List<double>.of(params);
    next[param.value] = param.clamp(value);
    return copyWith(params: next);
  }

  /// Copy with table param [param] set to [index] / [name].
  Part withTable(PartParam param, int index, String name) {
    assert(param.table != null);
    final names = Map<PartParam, String>.of(tableNames)..[param] = name;
    return withParam(param, index.toDouble()).copyWith(tableNames: names);
  }

  /// Copy with WAVE [index] / [name].
  Part withWave(int index, String name) =>
      withParam(PartParam.oscWave, index.toDouble()).copyWith(waveName: name);

  Part withKind(PartKind kind) =>
      withParam(PartParam.partKind, kind.value.toDouble());

  Part withStep(int step, SeqStep value) {
    final next = List<SeqStep>.of(steps);
    next[step] = value;
    return copyWith(steps: next);
  }

  Part withSequenceCleared() =>
      copyWith(steps: List<SeqStep>.filled(PeConst.maxSteps, SeqStep.off));

  /// Copy with motion point [step] of [param] set ([value] null clears).
  Part withMotionPoint(PartParam param, int step, double? value) {
    final lane = List<double?>.of(
      motion[param] ?? List<double?>.filled(PeConst.maxSteps, null),
    );
    lane[step] = value;
    final next = Map<PartParam, MotionLane>.of(motion)..[param] = lane;
    return copyWith(motion: next);
  }

  /// Copy without the motion lane of [param] (all lanes when null).
  Part withMotionCleared([PartParam? param]) {
    if (param == null) return copyWith(motion: const <PartParam, MotionLane>{});
    final next = Map<PartParam, MotionLane>.of(motion)..remove(param);
    return copyWith(motion: next);
  }

  /// Copy of the sound only (params, tables, wave) of [other]; keeps this
  /// part's name, steps, motion and last note (classic "Copy Sound").
  Part withSoundOf(Part other) => copyWith(
    params: <double>[
      for (final p in PartParam.values)
        p == PartParam.mute ? this[p] : other[p],
    ],
    tableNames: other.tableNames,
    waveName: other.waveName,
  );

  // ---- engine ----

  /// Pushes all parameters, steps and motion of this part to [sink] (which
  /// should have been cleared: only "on" steps and defined motion points are
  /// sent). [mute] overrides the stored mute (solo / song mute state).
  void pushTo(EngineCommands sink, int part, {bool? mute}) {
    for (final p in PartParam.values) {
      final v = (p == PartParam.mute && mute != null)
          ? (mute ? 1.0 : 0.0)
          : params[p.value];
      sink.setPartParam(part, p, v);
    }
    for (var s = 0; s < steps.length; s++) {
      if (steps[s].on) steps[s].sendTo(sink, part, s);
    }
    for (final e in motion.entries) {
      for (var s = 0; s < e.value.length; s++) {
        final v = e.value[s];
        if (v != null) sink.setMotion(part, e.key, s, v);
      }
    }
  }

  // ---- JSON ----

  /// Params written by name in `p` (kind and base note have their own keys).
  static bool _inParamMap(PartParam p) =>
      p != PartParam.partKind && p != PartParam.baseNote;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    if (kind != PartKind.generic) 'kind': kind.name,
    'p': <String, Object?>{
      for (final p in PartParam.values)
        if (_inParamMap(p) && params[p.value] != p.defaultValue)
          p.name: round4(params[p.value]),
    },
    if (tableNames.isNotEmpty)
      'tables': <String, Object?>{
        for (final e in tableNames.entries) e.key.name: e.value,
      },
    if (waveName.isNotEmpty) 'wave': waveName,
    if (hasSequence)
      'steps': <String, Object?>{
        for (var i = 0; i < steps.length; i++)
          if (steps[i].on) '$i': steps[i].toJson(),
      },
    if (hasMotion)
      'motion': <String, Object?>{
        for (final e in motion.entries)
          e.key.name: <String, Object?>{
            for (var i = 0; i < e.value.length; i++)
              if (e.value[i] != null) '$i': round4(e.value[i]!),
          },
      },
    if (lastNote != 60) 'lastNote': lastNote,
  };

  factory Part.fromJson(Map<String, Object?> json) {
    final values = <PartParam, double>{};
    final p = asJsonMap(json['p']);
    for (final e in p.entries) {
      final param = PartParam.byName(e.key);
      final v = asFiniteDouble(e.value);
      if (param != null && v != null) values[param] = v;
    }
    final kind = readEnum(json, 'kind', PartKind.values, PartKind.generic);
    values[PartParam.partKind] = kind.value.toDouble();
    final names = <PartParam, String>{};
    for (final e in asJsonMap(json['tables']).entries) {
      final param = PartParam.byName(e.key);
      if (param != null && param.table != null && e.value is String) {
        names[param] = e.value! as String;
      }
    }
    final steps = List<SeqStep>.filled(PeConst.maxSteps, SeqStep.off);
    for (final e in asJsonMap(json['steps']).entries) {
      final i = int.tryParse(e.key);
      if (i != null && i >= 0 && i < PeConst.maxSteps) {
        steps[i] = SeqStep.fromJson(asJsonMap(e.value));
      }
    }
    final motion = <PartParam, MotionLane>{};
    for (final e in asJsonMap(json['motion']).entries) {
      final param = PartParam.byName(e.key);
      if (param == null || !param.motion) continue;
      final lane = List<double?>.filled(PeConst.maxSteps, null);
      for (final pt in asJsonMap(e.value).entries) {
        final i = int.tryParse(pt.key);
        final v = asFiniteDouble(pt.value);
        if (i != null && i >= 0 && i < PeConst.maxSteps && v != null) {
          lane[i] = v;
        }
      }
      motion[param] = lane;
    }
    return Part.from(
      name: readString(json, 'name', 'PART'),
      values: values,
      tableNames: names,
      steps: steps,
      motion: motion,
      lastNote: readInt(json, 'lastNote', 60, min: 0, max: 127),
      waveName: readString(json, 'wave', ''),
    );
  }

  @override
  String toString() => 'Part($name)';
}
