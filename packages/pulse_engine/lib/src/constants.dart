// Pure-Dart mirror of the constants and enums of src/include/pulse_engine.h
// (ABI v3). No dart:ffi here: this file is shared by the native (FFI), web
// (js_interop) and fake engines and must compile on every platform.
//
// KEEP IN SYNC WITH THE HEADER (values must match the C enums exactly).
// v3 rule: v2 numeric values are unchanged, everything new is appended.

/// `#define` constants of the header.
abstract final class PeConst {
  static const int abiVersion = 3; // PE_ABI_VERSION
  static const int numParts = 16; // PE_NUM_PARTS (sound parts)

  /// Virtual accent parts (no sound): `pe_set_step` (on only),
  /// `pe_set_motion(…, PartParam.level, …)`, `pe_set_part_param(level)`.
  static const int accentPartDrum = 16; // PE_ACCENT_PART_DRUM
  static const int accentPartSynth = 17; // PE_ACCENT_PART_SYNTH
  static const int numPartSlots = 18; // PE_NUM_PART_SLOTS

  static const int maxSteps = 128; // PE_MAX_STEPS (8 bars x 16)
  static const int stepsPerBar = 16; // PE_STEPS_PER_BAR
  static const int maxBars = 8; // PE_MAX_BARS
  static const int notesPerStep = 4; // PE_NOTES_PER_STEP
  static const int maxPoly = 4; // PE_MAX_POLY
  static const int maxSamples = 128; // PE_MAX_SAMPLES (user slots)
  /// PE_FX_SLOTS: default (v3) number of FX slots = default of
  /// [GlobalParam.fxSlotCount]. Not the maximum any more: see [fxSlotsMax].
  static const int fxSlots = 3; // PE_FX_SLOTS

  /// PE_FX_SLOTS_MAX: FX slot indices 0..7 (dynamic FX slots, ABI 3 additive).
  static const int fxSlotsMax = 8; // PE_FX_SLOTS_MAX

  /// PE_WATCH_FX_BASE: watch pseudo-part of FX slot s = fxWatchBase + s,
  /// param = [FxParam] value (0..4) or [fxWatchRunning].
  static const int fxWatchBase = 32; // PE_WATCH_FX_BASE

  /// PE_WATCH_FX_RUNNING: watch param = 1 if the slot ran in the last block.
  static const int fxWatchRunning = 5; // PE_WATCH_FX_RUNNING
  static const int ppqn = 96; // PE_PPQN (timed events / tick readout)
  static const int maxTimedEvents = 4096; // PE_MAX_TIMED_EVENTS per buffer
  static const int maxChokeGroups = 8; // PE_MAX_CHOKE_GROUPS
  static const int romSlotBase = 1024; // PE_ROM_SLOT_BASE
  static const int maxRomWaves = 512; // PE_MAX_ROM_WAVES
  static const double maxGateSteps = 128; // PE_MAX_GATE_STEPS
  static const int outEventFifo = 8192; // output event FIFO capacity

  /// `PE_OSC_CAT_DRUM_ROM`: category value of the one-shot ROM drum
  /// oscillator. Deliberately NOT an [OscCategory] member (so existing
  /// exhaustive switches keep compiling); [OscCategory.fromValue] maps it to
  /// [OscCategory.perc] (a drum category). Test raw categories with
  /// `TableEntry.isDrumRom`.
  static const int oscCatDrumRom = 11;

  /// Highest valid table index accepted by the Dart side before the real
  /// table size is known (the engine clamps).
  static const int maxTableIndex = 1023;
}

/// `pe_result`.
enum PeResult {
  ok(0),
  invalidArg(-1),
  device(-2),
  queueFull(-3),
  state(-4),
  noMemory(-5);

  const PeResult(this.value);
  final int value;

  /// Maps a raw return code; unknown codes map to `null`.
  static PeResult? fromValue(int value) {
    for (final r in values) {
      if (r.value == value) return r;
    }
    return null;
  }
}

/// `pe_table`: name tables that live in the engine.
enum PeTable {
  osc(0),
  filter(1),
  mod(2),
  ifx(3),
  mfx(4),
  groove(5),
  arp(6),

  /// Built-in ROM waves (v3); category = [RomCategory] value.
  rom(7);

  const PeTable(this.value);
  final int value;

  /// PE_TABLE_COUNT.
  static const int count = 8;
}

/// `pe_osc_category` (category of a [PeTable.osc] entry).
///
/// v3 appends `PE_OSC_CAT_DRUM_ROM = 11`, which is mapped to [perc] here
/// (see [PeConst.oscCatDrumRom]).
enum OscCategory {
  kick(0),
  snare(1),
  hat(2),
  clap(3),
  tom(4),
  perc(5),
  cymbal(6),
  synth(7),
  noise(8),
  sample(9),
  audioIn(10);

  const OscCategory(this.value);
  final int value;

  bool get isDrum => value <= OscCategory.cymbal.value;

  static OscCategory fromValue(int value) {
    if (value == PeConst.oscCatDrumRom) return perc;
    return (value >= 0 && value < values.length) ? values[value] : synth;
  }

  /// True for raw category values of drum oscillators (incl. Drum ROM).
  static bool isDrumValue(int value) =>
      value == PeConst.oscCatDrumRom ||
      (value >= 0 && value <= OscCategory.cymbal.value);
}

/// Category of a [PeTable.filter] entry (`pe_table_category`).
enum FilterCategory {
  off(0),
  lowPass(1),
  highPass(2),
  bandPass(3);

  const FilterCategory(this.value);
  final int value;

  static FilterCategory fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : off;
}

/// `pe_rom_category` (category of a [PeTable.rom] entry).
enum RomCategory {
  kick(0),
  snare(1),
  rim(2),
  clap(3),
  hat(4),
  ride(5),
  crash(6),
  tom(7),
  perc(8),
  synthPerc(9),
  reverse(10),
  scratch(11),
  tonal(16),
  chord(17);

  const RomCategory(this.value);
  final int value;

  bool get isDrum => value <= RomCategory.scratch.value;

  static RomCategory? fromValue(int value) {
    for (final c in values) {
      if (c.value == value) return c;
    }
    return null;
  }
}

/// `pe_edit_unit`: how an OSC EDIT / FX parameter value (0..1) is displayed.
enum EditUnit {
  norm(0),
  bipolar(1),
  semitones24(2),
  harmonic(3),
  chord(4),
  voicing(5),
  octaves4(6);

  const EditUnit(this.value);
  final int value;

  static EditUnit fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : norm;
}

/// `pe_part_param`, with the documented ranges and defaults.
///
/// [motion]: the parameter can be recorded in a motion sequence
/// (`pe_set_motion`). [table]: the value is an index into that engine table.
/// [discrete]: on/off or enum-like values (rounded before sending).
/// [triggerHold]: motion on this param is always latched per step by the
/// engine (switches/selectors), regardless of `PE_P_MOTION_SEQ`.
enum PartParam {
  oscType(0, 0, PeConst.maxTableIndex + 0.0, 0, table: PeTable.osc),
  level(1, 0, 1, 0.8, motion: true),
  pan(2, -1, 1, 0, motion: true),
  pitch(3, -24, 24, 0, motion: true),
  glide(4, 0, 1, 0),
  oscEdit(5, 0, 1, 0.5, motion: true),
  filterType(
    6,
    0,
    PeConst.maxTableIndex + 0.0,
    0,
    table: PeTable.filter,
    motion: true,
    triggerHold: true,
  ),
  cutoff(7, 0, 1, 1, motion: true),
  resonance(8, 0, 1, 0.1, motion: true),
  egInt(9, -1, 1, 0, motion: true),
  modType(
    10,
    0,
    PeConst.maxTableIndex + 0.0,
    0,
    table: PeTable.mod,
    motion: true,
    triggerHold: true,
  ),

  /// v3: bipolar (-1..1); v2 data is 0..1.
  modDepth(11, -1, 1, 0, motion: true),
  modSpeed(12, 0, 1, 0.3, motion: true),
  attack(13, 0, 1, 0, motion: true),
  decay(14, 0, 1, 0.5, motion: true),
  ampEg(15, 0, 1, 1, discrete: true, motion: true, triggerHold: true),
  mfxSend(16, 0, 1, 0, motion: true, discrete: true, triggerHold: true),
  ifxOn(17, 0, 1, 0, motion: true, discrete: true, triggerHold: true),
  ifxType(18, 0, PeConst.maxTableIndex + 0.0, 0, table: PeTable.ifx),
  ifxEdit(19, 0, 1, 0.5, motion: true),
  mute(20, 0, 1, 0, discrete: true),
  voiceAssign(21, 0, 3, 0, discrete: true),
  motionSeq(22, 0, 2, 0, discrete: true),
  sampleSlot(23, -1, PeConst.maxSamples - 1.0, -1, discrete: true),
  sampleGain(24, 0, 12, 0),

  // ---- v3 (appended) ----

  /// WAVE sub-select of the oscillator model (0..pe_osc_wave_count-1).
  oscWave(25, 0, PeConst.maxTableIndex + 0.0, 0, discrete: true),

  /// Second OSC EDIT parameter (meaning from `pe_osc_edit_name(osc, 2)`).
  oscEdit2(26, 0, 1, 0.5, motion: true),

  /// Filter drive.
  drive(27, 0, 1, 0, motion: true),

  /// [ModDest] value; -1 = mod table default (v2).
  modDest(28, -1, 5, -1, discrete: true, motion: true, triggerHold: true),

  /// -1 table default (v2), 0 free, 1 tempo sync.
  modSync(29, -1, 1, -1, discrete: true, motion: true, triggerHold: true),

  /// Cents.
  fineTune(30, -50, 50, 0),

  /// Roll on/off; a trigger-hold motion lane gives per-step rolls.
  roll(31, 0, 1, 0, discrete: true, motion: true, triggerHold: true),

  /// Pattern swing applies to this part.
  swingSw(32, 0, 1, 1, discrete: true),

  /// [AccentGroup] value.
  accentGroup(33, 0, 2, 0, discrete: true),

  /// FX slot 0..7 this part feeds (send on/off = [mfxSend]); a slot >=
  /// [GlobalParam.fxSlotCount] does not exist (the part plays dry).
  fxSelect(34, 0, 7, 0, discrete: true, motion: true, triggerHold: true),

  /// 0 none, 1..8; same-sample triggers: higher part index wins.
  chokeGroup(35, 0, 8, 0, discrete: true),

  /// [OutBus] value.
  outBus(36, 0, 1, 0, discrete: true),

  /// 0 time (v2: 0..500 ms), 1 tempo-relative.
  glideMode(37, 0, 1, 0, discrete: true),

  /// [PartKind] value (transpose / master tune / bend skip drums).
  partKind(38, 0, 2, 0, discrete: true),

  /// Ribbon/slider centre note (the model keeps it equal to
  /// `Part.lastNote`).
  baseNote(39, 0, 127, 60, discrete: true),

  // ---- v3.1 (appended) ----

  /// Own part length in steps (polymeter): 0 = follow the pattern
  /// (LENGTH / LAST STEP), 1..128 = the part loops its first n steps.
  partLength(40, 0, 128, 0, discrete: true);

  const PartParam(
    this.value,
    this.min,
    this.max,
    this.defaultValue, {
    this.motion = false,
    this.table,
    this.discrete = false,
    this.triggerHold = false,
  });

  final int value;
  final double min;
  final double max;
  final double defaultValue;
  final bool motion;
  final PeTable? table;
  final bool discrete;

  /// Motion on this param is latched per step (forced trigger hold).
  final bool triggerHold;

  /// True for table indices and other integer-valued params.
  bool get isInteger => table != null || discrete;

  /// PE_P_COUNT.
  static const int count = 41;

  /// The motion-capable parameters, in id order.
  static final List<PartParam> motionParams = List<PartParam>.unmodifiable(
    values.where((p) => p.motion),
  );

  /// Continuous motion-capable parameters (knobs; not switches/selectors).
  static final List<PartParam> knobMotionParams = List<PartParam>.unmodifiable(
    values.where((p) => p.motion && !p.isInteger),
  );

  /// Params accepted on the virtual accent parts 16/17.
  static const List<PartParam> accentPartParams = <PartParam>[PartParam.level];

  double clamp(double v) {
    final c = v.isNaN ? defaultValue : v.clamp(min, max).toDouble();
    return isInteger ? c.roundToDouble() : c;
  }

  static PartParam? fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : null;

  static PartParam? byName(String name) {
    for (final p in values) {
      if (p.name == name) return p;
    }
    return null;
  }
}

/// Whether a global parameter belongs to the pattern (goes to the current
/// edit target, saved with the pattern) or acts on the engine directly.
enum ParamScope { pattern, performance }

/// `pe_global_param`, with the documented ranges and defaults.
enum GlobalParam {
  bpm(0, 20, 300, 120, ParamScope.pattern),
  swing(1, -0.75, 0.75, 0, ParamScope.pattern),
  length(2, 1, 128, 16, ParamScope.pattern, discrete: true),
  beat(3, 0, 3, 0, ParamScope.pattern, discrete: true),
  patternLevel(4, 0, 1, 0.8, ParamScope.pattern),
  grooveType(
    5,
    0,
    PeConst.maxTableIndex + 0.0,
    0,
    ParamScope.pattern,
    table: PeTable.groove,
  ),
  grooveDepth(6, 0, 1, 0.5, ParamScope.pattern),

  /// Alias of FX slot 0's type.
  mfxType(
    7,
    0,
    PeConst.maxTableIndex + 0.0,
    0,
    ParamScope.pattern,
    table: PeTable.mfx,
  ),

  /// Alias of FX slot 0's on (performance).
  mfxOn(8, 0, 1, 0, ParamScope.performance, discrete: true),

  /// Alias of FX slot 0's P1 (performance-scoped like v2).
  mfxX(9, 0, 1, 0.5, ParamScope.performance),

  /// Alias of FX slot 0's P2.
  mfxY(10, 0, 1, 0.5, ParamScope.performance),
  masterLevel(11, 0, 1, 0.8, ParamScope.performance),

  /// 0 off, 1 on, 2 on (aux bus only, v3).
  metronome(12, 0, 2, 0, ParamScope.performance, discrete: true),
  metronomeLevel(13, 0, 1, 0.5, ParamScope.performance),
  audioInThru(14, 0, 1, 0, ParamScope.performance, discrete: true),
  inputGain(15, 0, 4, 1, ParamScope.performance),
  arpOn(16, 0, 1, 0, ParamScope.performance, discrete: true),
  arpType(
    17,
    0,
    PeConst.maxTableIndex + 0.0,
    0,
    ParamScope.performance,
    table: PeTable.arp,
  ),
  arpRate(18, 0, 1, 0.5, ParamScope.performance),
  arpGate(19, 0, 1, 0.5, ParamScope.performance),

  // ---- v3 (appended): pattern-scoped ----

  /// 1..16: step s plays iff s < LENGTH && s % 16 < LAST_STEP.
  lastStep(20, 1, 16, 16, ParamScope.pattern, discrete: true),

  /// Hits per rolled step (2..4).
  rollType(21, 2, 4, 2, ParamScope.pattern, discrete: true),

  /// [FxChain] value. Legacy alias: writing it sets [FxParam.input] of
  /// slots 1/2 in the same buffer (see `FxChain.inputs`).
  fxChain(22, 0, 3, 0, ParamScope.pattern, discrete: true),

  /// 12-bit pitch-class mask (bit n = semitone n above the centre note).
  arpScaleMask(23, 0, 4095, 4095, ParamScope.pattern, discrete: true),

  /// Slider span in octaves.
  arpSpan(24, 1, 4, 2, ParamScope.pattern, discrete: true),

  // ---- v3 (appended): performance-scoped ----

  /// Semitones, parts of kind synth.
  transpose(25, -24, 24, 0, ParamScope.performance, discrete: true),

  /// Cents, parts of kind != drum.
  masterTune(26, -50, 50, 0, ParamScope.performance),
  tubeOn(27, 0, 1, 0, ParamScope.performance, discrete: true),
  tubeGain(28, 0, 1, 0.3, ParamScope.performance),

  // ---- dynamic FX slots (appended, ABI 3): pattern-scoped ----

  /// Number of existing FX slots 1..[PeConst.fxSlotsMax] (default 3).
  fxSlotCount(29, 1, 8, 3, ParamScope.pattern, discrete: true),

  // ---- v3.1 (appended): performance-scoped ----

  /// FILL: steps with the FILL condition play, !FILL steps rest.
  fill(30, 0, 1, 0, ParamScope.performance, discrete: true);

  const GlobalParam(
    this.value,
    this.min,
    this.max,
    this.defaultValue,
    this.scope, {
    this.table,
    this.discrete = false,
  });

  final int value;
  final double min;
  final double max;
  final double defaultValue;
  final ParamScope scope;
  final PeTable? table;
  final bool discrete;

  bool get isPatternScoped => scope == ParamScope.pattern;
  bool get isInteger => table != null || discrete;

  /// PE_G_COUNT.
  static const int count = 31;

  double clamp(double v) {
    final c = v.isNaN ? defaultValue : v.clamp(min, max).toDouble();
    return isInteger ? c.roundToDouble() : c;
  }

  static GlobalParam? fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : null;

  static GlobalParam? byName(String name) {
    for (final g in values) {
      if (g.name == name) return g;
    }
    return null;
  }
}

/// PE_G_BEAT: the note value of one sequencer step.
enum Beat {
  sixteenth(0, 0.25, '1/16'),
  thirtySecond(1, 0.125, '1/32'),
  eighthTriplet(2, 1 / 3, '1/8T'),
  sixteenthTriplet(3, 1 / 6, '1/16T');

  const Beat(this.value, this.quarterNotesPerStep, this.label);
  final int value;

  /// Duration of one step in quarter notes (beats).
  final double quarterNotesPerStep;
  final String label;

  /// Triplet beats (12 steps per bar musically; swing ignored in classic mode).
  bool get isTriplet => this == eighthTriplet || this == sixteenthTriplet;

  /// Default last step after a beat change (16, or 12 for triplets).
  int get defaultLastStep => isTriplet ? 12 : 16;

  /// Duration of one step at [bpm], in seconds.
  double stepSeconds(double bpm) => 60.0 / bpm * quarterNotesPerStep;

  /// Timed-event ticks ([PeConst.ppqn] per quarter note) per step.
  double get ticksPerStep => PeConst.ppqn * quarterNotesPerStep;

  static Beat fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : sixteenth;
}

/// PE_P_VOICE_ASSIGN.
enum VoiceAssign {
  mono1(0, 'Mono 1'),
  mono2(1, 'Mono 2'),
  poly1(2, 'Poly 1'),
  poly2(3, 'Poly 2');

  const VoiceAssign(this.value, this.label);
  final int value;
  final String label;

  static VoiceAssign fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : mono1;
}

/// PE_P_MOTION_SEQ.
enum MotionSeqMode {
  off(0, 'Off'),
  smooth(1, 'Smooth'),
  triggerHold(2, 'Trigger Hold');

  const MotionSeqMode(this.value, this.label);
  final int value;
  final String label;

  static MotionSeqMode fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : off;
}

/// PE_P_PART_KIND (v3).
enum PartKind {
  /// v2 behaviour: transpose skips it, master tune applies.
  generic(0, 'Generic'),
  drum(1, 'Drum'),
  synth(2, 'Synth');

  const PartKind(this.value, this.label);
  final int value;
  final String label;

  static PartKind fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : generic;
}

/// PE_P_ACCENT_GROUP (v3).
enum AccentGroup {
  none(0, 'Off'),
  drum(1, 'Drum'),
  synth(2, 'Synth');

  const AccentGroup(this.value, this.label);
  final int value;
  final String label;

  /// Engine part slot of the accent track (null for [none]).
  int? get accentPart => switch (this) {
    AccentGroup.none => null,
    AccentGroup.drum => PeConst.accentPartDrum,
    AccentGroup.synth => PeConst.accentPartSynth,
  };

  static AccentGroup fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : none;
}

/// PE_P_MOD_DEST (v3).
enum ModDest {
  tableDefault(-1, 'Default'),
  pitch(0, 'Pitch'),
  amp(1, 'Amp'),
  pan(2, 'Pan'),
  edit1(3, 'Edit 1'),
  edit2(4, 'Edit 2'),
  cutoff(5, 'Cutoff');

  const ModDest(this.value, this.label);
  final int value;
  final String label;

  static ModDest fromValue(int value) {
    for (final d in values) {
      if (d.value == value) return d;
    }
    return tableDefault;
  }
}

/// PE_P_OUT_BUS (v3).
enum OutBus {
  /// Main L/R through FX and tube.
  main(0, 'Main'),

  /// Aux (dry; PAN pans between aux L/R).
  aux(1, 'Aux');

  const OutBus(this.value, this.label);
  final int value;
  final String label;

  static OutBus fromValue(int value) => value == 1 ? aux : main;
}

/// PE_G_FX_CHAIN (v3).
enum FxChain {
  parallel(0, '‖'),
  a2b(1, '1→2'),
  b2c(2, '2→3'),
  abc(3, '1→2→3');

  const FxChain(this.value, this.label);
  final int value;
  final String label;

  static FxChain fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : parallel;

  /// [FxParam.input] of slots 1 and 2 this legacy mode stands for (slot 0
  /// and slots 3..7: -1). Same mapping as the engine alias.
  (int, int) get inputs => (
    (this == a2b || this == abc) ? 0 : -1,
    (this == b2c || this == abc) ? 1 : -1,
  );

  /// The legacy mode equal to slot inputs [inputs] (index = slot), or null
  /// when the routing is not representable by a v3 chain mode.
  static FxChain? fromInputs(List<int> inputs) {
    int at(int i) => i < inputs.length ? inputs[i] : -1;
    if (at(0) != -1) return null;
    for (var s = 3; s < inputs.length; s++) {
      if (inputs[s] != -1) return null;
    }
    for (final c in values) {
      final (a, b) = c.inputs;
      if (a == at(1) && b == at(2)) return c;
    }
    return null;
  }
}

/// `pe_fx_param` (v3): parameters of an FX slot (`pe_set_fx_param`).
enum FxParam {
  /// MFX table index (pattern data).
  type(0),

  /// 0..1 (pattern data, motion).
  p1(1),

  /// 0..1 (pattern data, motion).
  p2(2),

  /// 0/1 (performance).
  on(3),

  /// Routing (pattern data, dynamic FX slots): -1 = parts only, k = also
  /// slot k's output (k < slot; cycles impossible).
  input(4);

  const FxParam(this.value);
  final int value;

  bool get isPatternData => this != on;

  static FxParam? fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : null;
}

/// `pe_event_type` (v3): types of timed events (`pe_add_timed_event`).
/// Arguments: `(tick, type, part, param, value, value2)`.
enum TimedEventType {
  /// part 0..15, param = note, value = velocity.
  noteOn(0),

  /// part 0..15, param = note (-1 all).
  noteOff(1),

  /// part 0..17, param = [PartParam] id, value.
  partParam(2),

  /// param = [GlobalParam] id, value.
  globalParam(3),

  /// part 0..15, value = 0/1.
  mute(4),

  /// part 0..15, param = bit0 touching | bit1 retrigger, value = position,
  /// value2 = slider.
  ribbon(5),

  /// part = slot 0..7, param = [FxParam] id, value.
  fxParam(6),

  /// part 0..15, value = 0/1.
  rollHold(7),

  /// part 0..15, value = semitones.
  pitchBend(8);

  const TimedEventType(this.value);
  final int value;

  /// PE_EV_COUNT.
  static const int count = 9;

  static TimedEventType? fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : null;
}

/// `pe_get_transport_state` (v3).
enum TransportState {
  stopped(0),
  playing(1),
  paused(2);

  const TransportState(this.value);
  final int value;

  static TransportState fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : stopped;
}

/// `pe_out_event.type` (v3): events reported by `pe_poll_events`.
enum OutEventType {
  noteOn(0),
  noteOff(1),
  arpNoteOn(2),
  arpNoteOff(3),
  loopStart(4),
  bpmScanDone(5);

  const OutEventType(this.value);
  final int value;

  static OutEventType? fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : null;
}

/// `pe_get_bpm_scan_state` (v3).
enum BpmScanState {
  idle(0),
  scanning(1),
  done(2),
  failed(3);

  const BpmScanState(this.value);
  final int value;

  static BpmScanState fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : idle;
}

/// `pe_edit_target`.
enum EditTarget {
  active(0),
  pending(1);

  const EditTarget(this.value);
  final int value;
}

/// `pe_commit_mode`.
enum CommitMode {
  now(0),
  atLoopEnd(1);

  const CommitMode(this.value);
  final int value;
}

/// `pe_capture_source`.
enum CaptureSource {
  input(0),
  resample(1);

  const CaptureSource(this.value);
  final int value;
}

/// `pe_get_capture_state`.
enum CaptureState {
  idle(0),
  recording(1),
  done(2);

  const CaptureState(this.value);
  final int value;

  static CaptureState fromValue(int value) =>
      (value >= 0 && value < values.length) ? values[value] : idle;
}


/// Step condition (v3.1, `pe_set_step` flags bits 8..11). A:B plays the step
/// in loop A of every B loops (the part's own loops for polymeter parts).
enum StepCondition {
  none(0, '—'),
  c1of2(1, '1:2'),
  c2of2(2, '2:2'),
  c1of3(3, '1:3'),
  c2of3(4, '2:3'),
  c3of3(5, '3:3'),
  c1of4(6, '1:4'),
  c2of4(7, '2:4'),
  c3of4(8, '3:4'),
  c4of4(9, '4:4'),
  first(10, '1ST'),
  notFirst(11, '!1ST'),
  fill(12, 'FILL'),
  notFill(13, '!FILL');

  const StepCondition(this.value, this.label);
  final int value;
  final String label;

  static StepCondition fromValue(int v) {
    for (final c in values) {
      if (c.value == v) return c;
    }
    return none;
  }

  /// Parses a label ('1:2', 'FILL', '!1ST', …; case-insensitive).
  static StepCondition? tryParse(String s) {
    final t = s.trim().toUpperCase();
    for (final c in values) {
      if (c.label == t || c.name.toUpperCase() == t) return c;
    }
    if (t.isEmpty || t == 'NONE') return none;
    return null;
  }
}

/// Packs the v3.1 step flags into `pe_set_step`'s `on` argument (also the
/// blob step record bytes 2 + 3). [chance] 1..100 %, [micro] −8..7 (1/16
/// step, late > 0). Plain "on" (100 %, no condition, on the grid) is 1.
int packStepFlags({int chance = 100, StepCondition condition = StepCondition.none, int micro = 0}) {
  final c = chance.clamp(1, 100);
  final m = micro.clamp(-8, 7);
  return (c >= 100 ? 1 : c + 1) | (condition.value << 8) | ((m & 0xf) << 12);
}

/// Inverse of [packStepFlags]: (chance, condition, micro).
(int, StepCondition, int) unpackStepFlags(int flags) {
  final b = flags & 0xff;
  final chance = b <= 1 || b > 100 ? 100 : b - 1;
  final cond = StepCondition.fromValue((flags >> 8) & 0xf);
  final m = (flags >> 12) & 0xf;
  return (chance, cond, m >= 8 ? m - 16 : m);
}
