import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'default_kit.dart';
import 'json_utils.dart';
import 'migration_fx_slots.dart';
import 'music_theory.dart';
import 'part.dart';

/// FX motion: per step an optional on/off, P1 (X) and P2 (Y) value.
///
/// Used for every FX slot ([FxSlot.motion]); for slot 0 it is the v2
/// master-FX motion ([GroovePattern.mfxMotion]).
@immutable
final class MfxMotion {
  MfxMotion({List<bool?>? on, List<double?>? x, List<double?>? y})
    : on = _lane<bool>(on),
      x = _lane<double>(x),
      y = _lane<double>(y);

  static final MfxMotion empty = MfxMotion();

  static List<T?> _lane<T>(List<T?>? src) => List<T?>.unmodifiable(<T?>[
    for (var i = 0; i < PeConst.maxSteps; i++)
      (src != null && i < src.length) ? src[i] : null,
  ]);

  final List<bool?> on;

  /// P1 lane (0..1).
  final List<double?> x;

  /// P2 lane (0..1).
  final List<double?> y;

  bool get isEmpty =>
      on.every((v) => v == null) &&
      x.every((v) => v == null) &&
      y.every((v) => v == null);

  bool hasDataAt(int step) => on[step] != null || x[step] != null || y[step] != null;

  /// Copy with step [step] set (null values clear that lane at the step).
  MfxMotion withPoint(int step, {bool? on, double? x, double? y}) {
    final o = List<bool?>.of(this.on)..[step] = on;
    final xs = List<double?>.of(this.x)
      ..[step] = x?.clamp(0.0, 1.0).toDouble();
    final ys = List<double?>.of(this.y)
      ..[step] = y?.clamp(0.0, 1.0).toDouble();
    return MfxMotion(on: o, x: xs, y: ys);
  }

  /// v2: pushes as master-FX motion (= FX slot 0).
  void pushTo(EngineCommands sink) => pushToSlot(sink, 0);

  /// Pushes this motion to FX [slot] (`pe_set_fx_motion`).
  void pushToSlot(EngineCommands sink, int slot) {
    for (var s = 0; s < PeConst.maxSteps; s++) {
      if (hasDataAt(s)) {
        sink.setFxMotion(slot, s, on: on[s], p1: x[s], p2: y[s]);
      }
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    for (var s = 0; s < PeConst.maxSteps; s++)
      if (hasDataAt(s))
        '$s': <Object?>[
          on[s] == null ? null : (on[s]! ? 1 : 0),
          x[s] == null ? null : round4(x[s]!),
          y[s] == null ? null : round4(y[s]!),
        ],
  };

  factory MfxMotion.fromJson(Map<String, Object?> json) {
    final o = List<bool?>.filled(PeConst.maxSteps, null);
    final xs = List<double?>.filled(PeConst.maxSteps, null);
    final ys = List<double?>.filled(PeConst.maxSteps, null);
    for (final e in json.entries) {
      final i = int.tryParse(e.key);
      if (i == null || i < 0 || i >= PeConst.maxSteps) continue;
      final v = asJsonList(e.value);
      if (v.isNotEmpty && asInt(v[0]) != null) o[i] = asInt(v[0]) != 0;
      if (v.length > 1) xs[i] = asFiniteDouble(v[1])?.clamp(0.0, 1.0).toDouble();
      if (v.length > 2) ys[i] = asFiniteDouble(v[2])?.clamp(0.0, 1.0).toDouble();
    }
    return MfxMotion(on: o, x: xs, y: ys);
  }
}

/// One FX slot of a pattern (1..[PeConst.fxSlotsMax] per pattern; v3
/// patterns have 3).
///
/// [type] is an index into the MFX table, [typeName] its name (or a `|`
/// query, resolved like part tables). [on] is a performance state in the
/// engine (`PE_FX_ON`); the session sends it when the pattern becomes
/// active. Slot 0 is the legacy master FX: the touch pad turns it on while
/// touched (unless [on] or MFX HOLD keeps it on).
///
/// [input] (dynamic FX slots): -1 = the slot's input is the parts that
/// select it; k = additionally slot k's output (k < this slot's index, so no
/// cycles). A slot that is another slot's input is not mixed directly. The
/// index is the position in [GroovePattern.fx]; reordering remaps inputs.
@immutable
final class FxSlot {
  FxSlot({
    int type = 0,
    this.typeName = '',
    double p1 = 0.5,
    double p2 = 0.5,
    this.on = true,
    MfxMotion? motion,
    int input = -1,
  }) : input = input < -1 ? -1 : (input >= PeConst.fxSlotsMax ? -1 : input),
       type = type < 0 ? 0 : type,
       p1 = p1.clamp(0.0, 1.0).toDouble(),
       p2 = p2.clamp(0.0, 1.0).toDouble(),
       motion = motion ?? MfxMotion.empty;

  final int type;
  final String typeName;
  final double p1;
  final double p2;
  final bool on;
  final MfxMotion motion;

  /// -1 = parts only, k = also slot k's output (see class doc).
  final int input;

  /// Whether this slot takes another slot's output.
  bool get isChained => input >= 0;

  FxSlot copyWith({
    int? type,
    String? typeName,
    double? p1,
    double? p2,
    bool? on,
    MfxMotion? motion,
    int? input,
  }) => FxSlot(
    type: type ?? this.type,
    typeName: typeName ?? this.typeName,
    p1: p1 ?? this.p1,
    p2: p2 ?? this.p2,
    on: on ?? this.on,
    motion: motion ?? this.motion,
    input: input ?? this.input,
  );

  /// Pattern data of this slot (type, P1, P2, input, motion) – not [on].
  void pushTo(EngineCommands sink, int slot) {
    sink
      ..setFxParam(slot, FxParam.type, type.toDouble())
      ..setFxParam(slot, FxParam.p1, p1)
      ..setFxParam(slot, FxParam.p2, p2)
      ..setFxParam(
        slot,
        FxParam.input,
        MigrationFxSlots.clampInput(slot, input).toDouble(),
      );
    motion.pushToSlot(sink, slot);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type,
    'name': typeName,
    'p1': round4(p1),
    'p2': round4(p2),
    'on': on,
    if (input != -1) 'input': input,
    if (!motion.isEmpty) 'motion': motion.toJson(),
  };

  factory FxSlot.fromJson(Map<String, Object?> json, {required FxSlot fallback}) =>
      FxSlot(
        type: readInt(json, 'type', fallback.type, min: 0),
        typeName: readString(json, 'name', fallback.typeName),
        p1: readDouble(json, 'p1', fallback.p1, min: 0, max: 1),
        p2: readDouble(json, 'p2', fallback.p2, min: 0, max: 1),
        on: readBool(json, 'on', fallback.on),
        motion: json['motion'] == null
            ? null
            : MfxMotion.fromJson(asJsonMap(json['motion'])),
        input: readInt(json, 'input', fallback.input, min: -1, max: PeConst.fxSlotsMax - 2),
      );

  /// A new slot added with "+ Slot" (UX v5 §4): Reverb Hall, ON, fed by
  /// parts (no part selects it yet).
  static FxSlot added() => FxSlot(typeName: 'reverb hall|hall|reverb', p1: 0.5, p2: 0.3);

  @override
  String toString() => 'FxSlot($typeName #$type, $p1/$p2, on: $on, in: $input)';
}

/// An accent track (v3): accented steps of all parts in the track's
/// [AccentGroup], plus the accent strength. Pushed to the virtual accent
/// part ([PeConst.accentPartDrum] / [PeConst.accentPartSynth]).
@immutable
final class AccentTrack {
  AccentTrack({
    List<bool>? steps,
    double level = defaultLevel,
    List<double?>? levelMotion,
  }) : steps = List<bool>.unmodifiable(<bool>[
         for (var i = 0; i < PeConst.maxSteps; i++)
           steps != null && i < steps.length && steps[i],
       ]),
       level = level.clamp(0.0, 1.0).toDouble(),
       levelMotion = List<double?>.unmodifiable(<double?>[
         for (var i = 0; i < PeConst.maxSteps; i++)
           (levelMotion != null && i < levelMotion.length)
               ? levelMotion[i]?.clamp(0.0, 1.0).toDouble()
               : null,
       ]);

  /// Accent strength of new patterns.
  static const double defaultLevel = 0.5;

  static final AccentTrack empty = AccentTrack();

  /// Exactly [PeConst.maxSteps] flags.
  final List<bool> steps;

  /// Accent strength 0..1 (accented steps +level·6 dB, others −level·6 dB in
  /// the engine's gain law).
  final double level;

  /// Trigger-hold motion of [level] per step (null = no point).
  final List<double?> levelMotion;

  bool get isEmpty => !steps.contains(true);
  bool get hasMotion => levelMotion.any((v) => v != null);

  AccentTrack withStep(int step, bool on) {
    final next = List<bool>.of(steps)..[step] = on;
    return AccentTrack(steps: next, level: level, levelMotion: levelMotion);
  }

  AccentTrack withSteps(List<bool> steps) =>
      AccentTrack(steps: steps, level: level, levelMotion: levelMotion);

  AccentTrack withLevel(double level) =>
      AccentTrack(steps: steps, level: level, levelMotion: levelMotion);

  AccentTrack withLevelMotionPoint(int step, double? value) {
    final next = List<double?>.of(levelMotion)..[step] = value;
    return AccentTrack(steps: steps, level: level, levelMotion: next);
  }

  AccentTrack withLevelMotionCleared() => AccentTrack(steps: steps, level: level);

  /// Level sent to the engine: 0 while the track has no accented step, so
  /// an empty track never changes the sound (v2 render equivalence,
  /// whatever the engine's gain law does for non-accented steps).
  double get engineLevel => isEmpty ? 0 : level;

  /// Pushes level, steps and level motion to accent part [part].
  void pushTo(EngineCommands sink, int part) {
    sink.setPartParam(part, PartParam.level, engineLevel);
    if (isEmpty) return;
    for (var s = 0; s < steps.length; s++) {
      if (steps[s]) sink.setStep(part, s, on: true);
    }
    for (var s = 0; s < levelMotion.length; s++) {
      final v = levelMotion[s];
      if (v != null) sink.setMotion(part, PartParam.level, s, v);
    }
  }

  /// `{steps: [indices], level, levelMotion?: {"step": value}}`.
  Map<String, Object?> toJson() => <String, Object?>{
    'steps': <int>[
      for (var i = 0; i < steps.length; i++)
        if (steps[i]) i,
    ],
    'level': round4(level),
    if (hasMotion)
      'levelMotion': <String, Object?>{
        for (var i = 0; i < levelMotion.length; i++)
          if (levelMotion[i] != null) '$i': round4(levelMotion[i]!),
      },
  };

  factory AccentTrack.fromJson(Map<String, Object?> json) {
    final steps = List<bool>.filled(PeConst.maxSteps, false);
    for (final v in asJsonList(json['steps'])) {
      final i = asInt(v);
      if (i != null && i >= 0 && i < PeConst.maxSteps) steps[i] = true;
    }
    final motion = List<double?>.filled(PeConst.maxSteps, null);
    for (final e in asJsonMap(json['levelMotion']).entries) {
      final i = int.tryParse(e.key);
      final v = asFiniteDouble(e.value);
      if (i != null && i >= 0 && i < PeConst.maxSteps && v != null) {
        motion[i] = v;
      }
    }
    return AccentTrack(
      steps: steps,
      level: readDouble(json, 'level', defaultLevel, min: 0, max: 1),
      levelMotion: motion,
    );
  }
}

/// Keys of [GroovePattern.tableNames].
abstract final class PatternTable {
  /// FX slot 0's type name (v2: master FX).
  static const String mfx = 'mfx';
  static const String groove = 'groove';
  static const String arp = 'arp';
}

/// Engine overrides applied when a pattern is pushed (solo, song position
/// mute state, tempo lock / song tempo).
@immutable
final class PushOverrides {
  const PushOverrides({this.mutes, this.bpm});

  static const PushOverrides none = PushOverrides();

  /// Effective mute per part (16 entries) instead of the stored mutes.
  final List<bool>? mutes;

  /// Tempo instead of the pattern's.
  final double? bpm;

  bool get isEmpty => mutes == null && bpm == null;
}

/// One pattern: global settings, 16 parts (sound + 128 steps + motion),
/// two accent tracks and 1..8 FX slots (3 by default / in v3 data).
///
/// Immutable; derive modified copies with `copyWith` / `with*`.
@immutable
final class GroovePattern {
  GroovePattern({
    this.name = 'INIT',
    double bpm = 120,
    double swing = 0,
    int lengthBars = 1,
    this.beat = Beat.sixteenth,
    double level = 0.8,
    int key = 0,
    this.scale = Scale.minor,
    int chordSet = 0,
    int grooveType = 0,
    double grooveDepth = 0.5,
    int? mfxType,
    this.mfxHold = false,
    int chainRepeat = 1,
    int? chainTo,
    int arpType = 0,
    int? activeParts,
    List<Part>? parts,
    MfxMotion? mfxMotion,
    Map<String, String>? tableNames,
    int lastStep = 16,
    int rollType = 2,
    AccentTrack? accentDrum,
    AccentTrack? accentSynth,
    List<FxSlot>? fx,
    FxChain? fxChain,
    this.arpScale = ArpScale.chromatic,
    int arpSpan = 2,
  }) : activeParts = activeParts?.clamp(1, PeConst.numParts).toInt(),
       bpm = GlobalParam.bpm.clamp(bpm),
       swing = GlobalParam.swing.clamp(swing),
       lengthBars = lengthBars.clamp(1, PeConst.maxBars).toInt(),
       level = level.clamp(0.0, 1.0).toDouble(),
       key = ((key % 12) + 12) % 12,
       chordSet = chordSet.clamp(0, ChordSet.values.length - 1).toInt(),
       grooveType = grooveType < 0 ? 0 : grooveType,
       grooveDepth = grooveDepth.clamp(0.0, 1.0).toDouble(),
       chainRepeat = chainRepeat.clamp(1, 64).toInt(),
       chainTo = chainTo,
       arpType = arpType < 0 ? 0 : arpType,
       parts = List<Part>.unmodifiable(<Part>[
         for (var i = 0; i < PeConst.numParts; i++)
           (parts != null && i < parts.length) ? parts[i] : DefaultKit.parts[i],
       ]),
       _tableNames = Map<String, String>.unmodifiable(<String, String>{
         for (final e in (tableNames ?? _defaultTableNames).entries)
           if (e.key != PatternTable.mfx) e.key: e.value,
       }),
       lastStep = lastStep.clamp(1, PeConst.stepsPerBar).toInt(),
       rollType = rollType.clamp(2, 4).toInt(),
       accentDrum = accentDrum ?? AccentTrack.empty,
       accentSynth = accentSynth ?? AccentTrack.empty,
       arpSpan = arpSpan.clamp(1, 4).toInt(),
       fx = _buildFx(fx, mfxType, mfxMotion, tableNames?[PatternTable.mfx], fxChain);

  /// INIT pattern with the default kit.
  factory GroovePattern.init({String name = 'INIT'}) => GroovePattern(name: name);

  static const Map<String, String> _defaultTableNames = <String, String>{
    PatternTable.mfx: 'delay',
    PatternTable.groove: 'off',
    PatternTable.arp: 'up|gate',
  };

  /// FX slots of a new pattern (queries, resolved against the MFX table).
  static final List<FxSlot> defaultFx = List<FxSlot>.unmodifiable(<FxSlot>[
    FxSlot(typeName: 'delay', on: false),
    FxSlot(typeName: 'reverb hall|hall|reverb', p1: 0.5, p2: 0.3),
    FxSlot(typeName: 'bpm delay|delay', p1: 0.5, p2: 0.4),
  ]);

  /// [fx]: 1..[PeConst.fxSlotsMax] slots (null/empty = [defaultFx]); invalid
  /// inputs are reset to -1. [fxChain] (legacy, v3 API) overrides the
  /// inputs of slots 1/2 like the engine alias.
  static List<FxSlot> _buildFx(
    List<FxSlot>? fx,
    int? mfxType,
    MfxMotion? mfxMotion,
    String? mfxName,
    FxChain? fxChain,
  ) {
    final src = (fx == null || fx.isEmpty) ? defaultFx : fx;
    final n = src.length.clamp(1, PeConst.fxSlotsMax).toInt();
    final slots = <FxSlot>[
      for (var i = 0; i < n; i++)
        src[i].input == MigrationFxSlots.clampInput(i, src[i].input)
            ? src[i]
            : src[i].copyWith(input: -1),
    ];
    if (fxChain != null) {
      final (a, b) = fxChain.inputs;
      if (slots.length > 1) slots[1] = slots[1].copyWith(input: a);
      if (slots.length > 2) slots[2] = slots[2].copyWith(input: b);
    }
    if (mfxType != null || mfxMotion != null || mfxName != null) {
      slots[0] = slots[0].copyWith(
        type: mfxType,
        motion: mfxMotion,
        typeName: mfxName,
      );
    }
    return List<FxSlot>.unmodifiable(slots);
  }

  final String name;

  /// 20..300.
  final double bpm;

  /// -0.75..0.75.
  final double swing;

  /// 1..8 bars (LENGTH = bars * 16 steps).
  final int lengthBars;
  final Beat beat;

  /// PATTERN LEVEL 0..1.
  final double level;

  /// KEY pitch class 0..11 (0 = C).
  final int key;
  final Scale scale;

  /// Index into [ChordSet.values].
  final int chordSet;

  /// Index into the groove table.
  final int grooveType;
  final double grooveDepth;

  /// Touch pad keeps the effect on after release.
  final bool mfxHold;

  /// How often this pattern plays before [chainTo] (1..64).
  final int chainRepeat;

  /// Pattern index (0..255) that follows after [chainRepeat] loops; null =
  /// loop forever.
  final int? chainTo;

  /// Index into the arp table.
  final int arpType;

  /// Number of parts the user has added to this pattern (1..16), or null
  /// when never set (older files). The UI shows parts `0 ..< partCount`;
  /// the engine always gets all 16 parts. Optional JSON field
  /// `activeParts`.
  final int? activeParts;

  /// Steps per bar that play (1..16; odd meters). Hidden steps keep their
  /// data. 12 for triplet beats.
  final int lastStep;

  /// Hits per rolled step (2..4).
  final int rollType;

  /// Accent track of parts with [AccentGroup.drum].
  final AccentTrack accentDrum;

  /// Accent track of parts with [AccentGroup.synth].
  final AccentTrack accentSynth;

  /// 1..[PeConst.fxSlotsMax] FX slots (index = engine slot).
  final List<FxSlot> fx;

  /// Number of FX slots ([GlobalParam.fxSlotCount]).
  int get fxSlotCount => fx.length;

  /// Slot inputs (index = slot).
  List<int> get fxInputs => <int>[for (final f in fx) f.input];

  /// Legacy view (v3 API): the chain mode equal to the slot routing, or
  /// [FxChain.parallel] when it has none (see [MigrationFxSlots]).
  FxChain get fxChain => MigrationFxSlots.legacyChain(fxInputs);

  /// Slots whose output is another slot's input (not mixed directly).
  Set<int> get consumedFxSlots => <int>{
    for (final f in fx)
      if (f.input >= 0) f.input,
  };

  /// Parts (0..15) feeding slot [slot] (send on, FX select = slot).
  List<int> partsFeeding(int slot) => <int>[
    for (var p = 0; p < parts.length; p++)
      if (parts[p].mfxSend && parts[p].fxSelect == slot) p,
  ];

  /// Slider scale of the ribbon arpeggiator.
  final ArpScale arpScale;

  /// Slider span in octaves (1..4).
  final int arpSpan;

  final Map<String, String> _tableNames;

  /// Parts up to and including the last one with steps or motion.
  int get usedPartCount {
    for (var i = parts.length - 1; i >= 0; i--) {
      if (parts[i].hasSequence || parts[i].hasMotion) return i + 1;
    }
    return 0;
  }

  /// Parts shown in the UI: [activeParts] (default: [usedPartCount]), never
  /// hiding a part that has content, at least 1.
  int get partCount {
    final a = activeParts ?? 0;
    final u = usedPartCount;
    return (a > u ? a : u).clamp(1, PeConst.numParts).toInt();
  }

  /// Exactly [PeConst.numParts] parts.
  final List<Part> parts;

  /// v2 alias: FX slot 0's type (MFX table index).
  int get mfxType => fx[0].type;

  /// v2 alias: FX slot 0's motion.
  MfxMotion get mfxMotion => fx[0].motion;

  /// Names (or queries) for mfx (= FX slot 0) / groove / arp, see
  /// [PatternTable].
  Map<String, String> get tableNames => <String, String>{
    ..._tableNames,
    PatternTable.mfx: fx[0].typeName,
  };

  AccentTrack accent(AccentGroup group) =>
      group == AccentGroup.synth ? accentSynth : accentDrum;

  int get lengthSteps => lengthBars * PeConst.stepsPerBar;
  ChordSet get chordSetValue => ChordSet.fromIndex(chordSet);

  /// Whether step [s] plays (inside the length and before the last step of
  /// its bar).
  bool isPlayable(int s) =>
      s >= 0 && s < lengthSteps && s % PeConst.stepsPerBar < lastStep;

  /// Number of steps one loop plays (`bars × lastStep`).
  int get playedSteps => lengthBars * lastStep;

  /// The playable step indices in play order.
  List<int> get playableSteps => <int>[
    for (var s = 0; s < lengthSteps; s++)
      if (s % PeConst.stepsPerBar < lastStep) s,
  ];

  /// Duration of one loop in seconds (swing/groove do not change it).
  double get loopSeconds => playedSteps * beat.stepSeconds(bpm);

  /// Duration of one loop at [bpm] (tempo override).
  double loopSecondsAt(double bpm) =>
      playedSteps * beat.stepSeconds(GlobalParam.bpm.clamp(bpm));

  /// Ticks ([PeConst.ppqn]) of one loop.
  int get loopTicks => (playedSteps * beat.ticksPerStep).round();

  bool get hasMotion =>
      fx.any((f) => !f.motion.isEmpty) ||
      parts.any((p) => p.hasMotion) ||
      accentDrum.hasMotion ||
      accentSynth.hasMotion;

  static const Object _keep = Object();

  /// [mfxType] / [mfxMotion] change FX slot 0 (v2 API).
  GroovePattern copyWith({
    String? name,
    double? bpm,
    double? swing,
    int? lengthBars,
    Beat? beat,
    double? level,
    int? key,
    Scale? scale,
    int? chordSet,
    int? grooveType,
    double? grooveDepth,
    int? mfxType,
    bool? mfxHold,
    int? chainRepeat,
    Object? chainTo = _keep,
    int? arpType,
    Object? activeParts = _keep,
    List<Part>? parts,
    MfxMotion? mfxMotion,
    Map<String, String>? tableNames,
    int? lastStep,
    int? rollType,
    AccentTrack? accentDrum,
    AccentTrack? accentSynth,
    List<FxSlot>? fx,
    FxChain? fxChain,
    ArpScale? arpScale,
    int? arpSpan,
  }) {
    var slots = fx ?? this.fx;
    final mfxName = tableNames?[PatternTable.mfx];
    if (mfxType != null || mfxMotion != null || mfxName != null) {
      slots = <FxSlot>[
        slots[0].copyWith(type: mfxType, motion: mfxMotion, typeName: mfxName),
        ...slots.skip(1),
      ];
    }
    return GroovePattern(
      name: name ?? this.name,
      bpm: bpm ?? this.bpm,
      swing: swing ?? this.swing,
      lengthBars: lengthBars ?? this.lengthBars,
      beat: beat ?? this.beat,
      level: level ?? this.level,
      key: key ?? this.key,
      scale: scale ?? this.scale,
      chordSet: chordSet ?? this.chordSet,
      grooveType: grooveType ?? this.grooveType,
      grooveDepth: grooveDepth ?? this.grooveDepth,
      mfxHold: mfxHold ?? this.mfxHold,
      chainRepeat: chainRepeat ?? this.chainRepeat,
      chainTo: identical(chainTo, _keep) ? this.chainTo : chainTo as int?,
      arpType: arpType ?? this.arpType,
      activeParts: identical(activeParts, _keep)
          ? this.activeParts
          : activeParts as int?,
      parts: parts ?? this.parts,
      tableNames: tableNames == null
          ? _tableNames
          : <String, String>{..._tableNames, ...tableNames},
      lastStep: lastStep ?? this.lastStep,
      rollType: rollType ?? this.rollType,
      accentDrum: accentDrum ?? this.accentDrum,
      accentSynth: accentSynth ?? this.accentSynth,
      fx: slots,
      fxChain: fxChain,
      arpScale: arpScale ?? this.arpScale,
      arpSpan: arpSpan ?? this.arpSpan,
    );
  }

  GroovePattern withPart(int index, Part part) {
    final next = List<Part>.of(parts);
    next[index] = part;
    return copyWith(parts: next);
  }

  GroovePattern updatePart(int index, Part Function(Part) update) =>
      withPart(index, update(parts[index]));

  GroovePattern withFx(int slot, FxSlot value) {
    final next = List<FxSlot>.of(fx)..[slot] = value;
    return copyWith(fx: next);
  }

  GroovePattern updateFx(int slot, FxSlot Function(FxSlot) update) =>
      withFx(slot, update(fx[slot]));

  // ---- dynamic FX slots (UX v5 §4) ----

  /// Copy with [slot] appended (no-op at [PeConst.fxSlotsMax] slots).
  GroovePattern withFxSlotAdded([FxSlot? slot]) {
    if (fx.length >= PeConst.fxSlotsMax) return this;
    return copyWith(fx: <FxSlot>[...fx, slot ?? FxSlot.added()]);
  }

  /// Copy without slot [index] (no-op for the last remaining slot). Parts
  /// that fed it are switched to "FX: off" (send off); parts / inputs /
  /// FX-select motion pointing to higher slots are shifted down; slots that
  /// took its output take parts only; FX-select motion points to it are
  /// deleted.
  GroovePattern withFxSlotRemoved(int index) {
    if (fx.length <= 1 || index < 0 || index >= fx.length) return this;
    int? map(int s) => s == index ? null : (s > index ? s - 1 : s);
    final next = <FxSlot>[
      for (var s = 0; s < fx.length; s++)
        if (s != index)
          fx[s].copyWith(input: fx[s].input < 0 ? -1 : (map(fx[s].input) ?? -1)),
    ];
    return copyWith(fx: next, parts: _remapFxTargets(map));
  }

  /// Copy with slot [from] moved to position [to] (drag reorder). Inputs,
  /// part targets and FX-select motion follow their slot; a chain link that
  /// would point to a later (or the same) slot after the move is dropped
  /// (that slot then takes parts only) – cycles are impossible.
  GroovePattern withFxSlotMoved(int from, int to) {
    final n = fx.length;
    if (from < 0 || from >= n || to < 0 || to >= n || from == to) return this;
    final order = <int>[for (var s = 0; s < n; s++) s]
      ..removeAt(from)
      ..insert(to, from);
    // order[newIndex] = oldIndex; pos[oldIndex] = newIndex
    final pos = List<int>.filled(n, 0);
    for (var k = 0; k < n; k++) {
      pos[order[k]] = k;
    }
    final next = <FxSlot>[
      for (var k = 0; k < n; k++)
        () {
          final f = fx[order[k]];
          if (f.input < 0) return f;
          final in2 = pos[f.input];
          return f.copyWith(input: in2 < k ? in2 : -1);
        }(),
    ];
    return copyWith(fx: next, parts: _remapFxTargets((s) => s < n ? pos[s] : s));
  }

  /// Parts with FX SELECT (base value and motion lane) mapped by [map]; a
  /// null result means "the slot is gone": base -> send off, motion point
  /// deleted.
  List<Part> _remapFxTargets(int? Function(int) map) => <Part>[
    for (final p in parts)
      () {
        var q = p;
        final m = map(p.fxSelect);
        q = m == null
            ? q.withParam(PartParam.mfxSend, 0).withParam(PartParam.fxSelect, 0)
            : (m == p.fxSelect ? q : q.withParam(PartParam.fxSelect, m.toDouble()));
        final lane = p.motion[PartParam.fxSelect];
        if (lane != null) {
          for (var st = 0; st < lane.length; st++) {
            final v = lane[st];
            if (v == null) continue;
            final mv = map(v.round());
            if (mv != v.round()) {
              q = q.withMotionPoint(PartParam.fxSelect, st, mv?.toDouble());
            }
          }
        }
        return q;
      }(),
  ];

  GroovePattern withAccent(AccentGroup group, AccentTrack track) =>
      switch (group) {
        AccentGroup.drum => copyWith(accentDrum: track),
        AccentGroup.synth => copyWith(accentSynth: track),
        AccentGroup.none => this,
      };

  /// Copy with table [key] ([PatternTable]) set to [index] / [name].
  GroovePattern withTable(String key, int index, String name) {
    return switch (key) {
      PatternTable.mfx => withFx(0, fx[0].copyWith(type: index, typeName: name)),
      PatternTable.groove => copyWith(
        grooveType: index,
        tableNames: <String, String>{PatternTable.groove: name},
      ),
      PatternTable.arp => copyWith(
        arpType: index,
        tableNames: <String, String>{PatternTable.arp: name},
      ),
      _ => this,
    };
  }

  /// Engine value of a pattern-scoped global param.
  double globalValue(GlobalParam g) => switch (g) {
    GlobalParam.bpm => bpm,
    GlobalParam.swing => swing,
    GlobalParam.length => lengthSteps.toDouble(),
    GlobalParam.beat => beat.value.toDouble(),
    GlobalParam.patternLevel => level,
    GlobalParam.grooveType => grooveType.toDouble(),
    GlobalParam.grooveDepth => grooveDepth,
    GlobalParam.mfxType => mfxType.toDouble(),
    GlobalParam.lastStep => lastStep.toDouble(),
    GlobalParam.rollType => rollType.toDouble(),
    GlobalParam.fxChain => fxChain.value.toDouble(),
    GlobalParam.fxSlotCount => fxSlotCount.toDouble(),
    GlobalParam.arpScaleMask => arpScale.mask.toDouble(),
    GlobalParam.arpSpan => arpSpan.toDouble(),
    _ => g.defaultValue,
  };

  /// Pushes the whole pattern to [sink]'s current edit target:
  /// `pe_clear_pattern`, globals, all parts, accent tracks, FX slots
  /// (type/P1/P2/motion; `on` is performance state, see
  /// [FxSlot.on]). [overrides] replace the stored mutes / tempo.
  void pushTo(EngineCommands sink, {PushOverrides overrides = PushOverrides.none}) {
    sink.clearPattern();
    for (final g in GlobalParam.values) {
      // FX slot 0's type is sent as pe_set_fx_param below (alias).
      if (!g.isPatternScoped || g == GlobalParam.mfxType) continue;
      final v = (g == GlobalParam.bpm && overrides.bpm != null)
          ? GlobalParam.bpm.clamp(overrides.bpm!)
          : globalValue(g);
      sink.setGlobalParam(g, v);
    }
    final mutes = overrides.mutes;
    for (var i = 0; i < parts.length; i++) {
      parts[i].pushTo(
        sink,
        i,
        mute: (mutes != null && i < mutes.length) ? mutes[i] : null,
      );
    }
    accentDrum.pushTo(sink, PeConst.accentPartDrum);
    accentSynth.pushTo(sink, PeConst.accentPartSynth);
    // After the globals: the explicit inputs override the fxChain alias.
    for (var s = 0; s < fx.length; s++) {
      fx[s].pushTo(sink, s);
    }
  }

  // ---- JSON ----

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'bpm': round4(bpm),
    'swing': round4(swing),
    'lengthBars': lengthBars,
    'lastStep': lastStep,
    'beat': beat.name,
    'level': round4(level),
    'key': key,
    'scale': scale.name,
    'chordSet': chordSet,
    'grooveType': grooveType,
    'grooveDepth': round4(grooveDepth),
    'mfxHold': mfxHold,
    'chainRepeat': chainRepeat,
    'chainTo': chainTo,
    'arpType': arpType,
    'arpScale': arpScale.name,
    'arpSpan': arpSpan,
    'rollType': rollType,
    if (activeParts != null) 'activeParts': activeParts,
    'tables': _tableNames,
    'fxChain': fxChain.name, // legacy view for older readers
    'fxRouting': MigrationFxSlots.marker,
    'fx': <Object?>[for (final f in fx) f.toJson()],
    'accent': <String, Object?>{
      'drum': accentDrum.toJson(),
      'synth': accentSynth.toJson(),
    },
    'parts': <Object?>[for (final p in parts) p.toJson()],
  };

  /// Reads a v3 pattern. Lenient: v2-only fields (`mfxType`, `mfxMotion`,
  /// `tables.mfx`) are read into FX slot 0 when `fx` is missing. Exact v2
  /// semantics (gate/tie, render equivalence) need `MigrationV2.patternJson`
  /// first.
  factory GroovePattern.fromJson(Map<String, Object?> json) {
    final names = <String, String>{
      for (final e in asJsonMap(json['tables']).entries)
        if (e.value is String) e.key: e.value! as String,
    };
    final partsJson = asJsonList(json['parts']);
    final fxJson = asJsonList(json['fx']);
    // Dynamic FX slots: migrated data ("fxRouting": "slots") has 1..8 slots
    // with per-slot inputs; v3 data has 3 slots + the global chain mode,
    // converted to the equivalent inputs (render-identical, MigrationFxSlots).
    final migrated = MigrationFxSlots.isMigrated(json);
    final legacyChain = migrated
        ? null
        : readEnum(json, 'fxChain', FxChain.values, FxChain.parallel);
    List<FxSlot>? fx;
    if (fxJson.isNotEmpty) {
      final n = migrated
          ? fxJson.length.clamp(1, PeConst.fxSlotsMax).toInt()
          : PeConst.fxSlots;
      fx = <FxSlot>[
        for (var i = 0; i < n; i++)
          i < fxJson.length
              ? FxSlot.fromJson(
                  asJsonMap(fxJson[i]),
                  fallback: i < defaultFx.length ? defaultFx[i] : FxSlot.added(),
                )
              : defaultFx[i],
      ];
    }
    final accent = asJsonMap(json['accent']);
    return GroovePattern(
      name: readString(json, 'name', 'INIT'),
      bpm: readDouble(json, 'bpm', 120),
      swing: readDouble(json, 'swing', 0),
      lengthBars: readInt(json, 'lengthBars', 1),
      lastStep: readInt(json, 'lastStep', 16, min: 1, max: 16),
      beat: readEnum(json, 'beat', Beat.values, Beat.sixteenth),
      level: readDouble(json, 'level', 0.8),
      key: readInt(json, 'key', 0),
      scale: readEnum(json, 'scale', Scale.values, Scale.minor),
      chordSet: readInt(json, 'chordSet', 0),
      grooveType: readInt(json, 'grooveType', 0),
      grooveDepth: readDouble(json, 'grooveDepth', 0.5),
      mfxType: fx == null ? readNullableInt(json, 'mfxType', min: 0) : null,
      mfxHold: readBool(json, 'mfxHold', false),
      chainRepeat: readInt(json, 'chainRepeat', 1),
      chainTo: readNullableInt(json, 'chainTo', min: 0, max: 255),
      arpType: readInt(json, 'arpType', 0),
      arpScale: readEnum(json, 'arpScale', ArpScale.values, ArpScale.chromatic),
      arpSpan: readInt(json, 'arpSpan', 2, min: 1, max: 4),
      rollType: readInt(json, 'rollType', 2, min: 2, max: 4),
      activeParts: readNullableInt(
        json,
        'activeParts',
        min: 1,
        max: PeConst.numParts,
      ),
      tableNames: names.isEmpty
          ? null
          : <String, String>{
              ..._defaultTableNames,
              ...names,
              if (fx != null) PatternTable.mfx: fx[0].typeName,
            },
      fxChain: legacyChain,
      fx: fx,
      accentDrum: accent['drum'] == null
          ? null
          : AccentTrack.fromJson(asJsonMap(accent['drum'])),
      accentSynth: accent['synth'] == null
          ? null
          : AccentTrack.fromJson(asJsonMap(accent['synth'])),
      parts: <Part>[
        for (var i = 0; i < PeConst.numParts; i++)
          i < partsJson.length
              ? Part.fromJson(asJsonMap(partsJson[i]))
              // Stored data: the pre-v3.1 kit (render equivalence).
              : DefaultKit.v2Parts[i],
      ],
      mfxMotion: (fx == null && json['mfxMotion'] != null)
          ? MfxMotion.fromJson(asJsonMap(json['mfxMotion']))
          : null,
    );
  }

  @override
  String toString() => 'GroovePattern($name, $bpm bpm, $lengthBars bars)';
}
