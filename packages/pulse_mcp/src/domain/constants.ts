// Mirror of packages/pulse_engine/src/include/pulse_engine.h (ABI v3, incl.
// dynamic FX slots) and of the Dart enums in
// packages/pulse_engine/lib/src/constants.dart.
// Parameter *names* are the Dart enum names, which are also the JSON keys of
// the project schema v3 (part "p" map, "tables" map, "motion" map).

export const ABI_VERSION = 3;
export const NUM_PARTS = 16;
export const ACCENT_PART_DRUM = 16;
export const ACCENT_PART_SYNTH = 17;
export const MAX_STEPS = 128;
export const STEPS_PER_BAR = 16;
export const MAX_BARS = 8;
export const NOTES_PER_STEP = 4;
export const MAX_SAMPLES = 128;
export const PATTERN_COUNT = 256;
export const SONG_COUNT = 64;
export const PATTERN_SET_GROUPS = 8;
export const SCHEMA_VERSION = 3;
export const MAX_TABLE_INDEX = 1023;
export const FX_SLOTS_DEFAULT = 3;
export const FX_SLOTS_MAX = 8;
export const PPQN = 96;
export const ROM_SLOT_BASE = 1024;
export const MAX_GATE = 128;

export const PeResult = { OK: 0, INVALID_ARG: -1, DEVICE: -2, QUEUE_FULL: -3, STATE: -4, NO_MEMORY: -5 } as const;

export type TableKey = 'osc' | 'filter' | 'mod' | 'ifx' | 'mfx' | 'groove' | 'arp';
export const TABLE_IDS: Record<TableKey, number> = { osc: 0, filter: 1, mod: 2, ifx: 3, mfx: 4, groove: 5, arp: 6 };
export const TABLE_KEYS: TableKey[] = ['osc', 'filter', 'mod', 'ifx', 'mfx', 'groove', 'arp'];
export const TABLE_ROM = 7;

/** pe_osc_category, names = Dart OscCategory enum names (+ v3 drumRom = 11). */
export const OSC_CATEGORIES = ['kick', 'snare', 'hat', 'clap', 'tom', 'perc', 'cymbal', 'synth', 'noise', 'sample', 'audioIn', 'drumRom'] as const;
export type OscCategory = (typeof OSC_CATEGORIES)[number];
export const OSC_CAT_SAMPLE = 9;
export const OSC_CAT_AUDIO_IN = 10;
export const OSC_CAT_DRUM_ROM = 11;
/** Drum categories incl. the v3 Drum ROM model (OscCategory.isDrumValue). */
export const isDrumCategory = (c: number) => c === OSC_CAT_DRUM_ROM || (c >= 0 && c <= 6);
/** Filter categories, names = Dart FilterCategory enum names. */
export const FILTER_CATEGORIES = ['off', 'lowPass', 'highPass', 'bandPass'] as const;

export interface PartParamDef {
  name: PartParamName;
  id: number;
  min: number;
  max: number;
  def: number;
  motion?: boolean;
  table?: TableKey;
  discrete?: boolean;
  /** motion is latched per step (forced trigger hold) */
  triggerHold?: boolean;
}

export type PartParamName =
  | 'oscType' | 'level' | 'pan' | 'pitch' | 'glide' | 'oscEdit' | 'filterType' | 'cutoff' | 'resonance'
  | 'egInt' | 'modType' | 'modDepth' | 'modSpeed' | 'attack' | 'decay' | 'ampEg' | 'mfxSend' | 'ifxOn'
  | 'ifxType' | 'ifxEdit' | 'mute' | 'voiceAssign' | 'motionSeq' | 'sampleSlot' | 'sampleGain'
  | 'oscWave' | 'oscEdit2' | 'drive' | 'modDest' | 'modSync' | 'fineTune' | 'roll' | 'swingSw' | 'accentGroup'
  | 'fxSelect' | 'chokeGroup' | 'outBus' | 'glideMode' | 'partKind' | 'baseNote' | 'partLength';

const P = (name: PartParamName, id: number, min: number, max: number, def: number, o: Partial<PartParamDef> = {}): PartParamDef =>
  ({ name, id, min, max, def, ...o });

/** pe_part_param in id order (index === id). */
export const PART_PARAMS: PartParamDef[] = [
  P('oscType', 0, 0, MAX_TABLE_INDEX, 0, { table: 'osc' }),
  P('level', 1, 0, 1, 0.8, { motion: true }),
  P('pan', 2, -1, 1, 0, { motion: true }),
  P('pitch', 3, -24, 24, 0, { motion: true }),
  P('glide', 4, 0, 1, 0),
  P('oscEdit', 5, 0, 1, 0.5, { motion: true }),
  P('filterType', 6, 0, MAX_TABLE_INDEX, 0, { table: 'filter', motion: true, triggerHold: true }),
  P('cutoff', 7, 0, 1, 1, { motion: true }),
  P('resonance', 8, 0, 1, 0.1, { motion: true }),
  P('egInt', 9, -1, 1, 0, { motion: true }),
  P('modType', 10, 0, MAX_TABLE_INDEX, 0, { table: 'mod', motion: true, triggerHold: true }),
  P('modDepth', 11, -1, 1, 0, { motion: true }),
  P('modSpeed', 12, 0, 1, 0.3, { motion: true }),
  P('attack', 13, 0, 1, 0, { motion: true }),
  P('decay', 14, 0, 1, 0.5, { motion: true }),
  P('ampEg', 15, 0, 1, 1, { discrete: true, motion: true, triggerHold: true }),
  P('mfxSend', 16, 0, 1, 0, { motion: true, discrete: true, triggerHold: true }),
  P('ifxOn', 17, 0, 1, 0, { motion: true, discrete: true, triggerHold: true }),
  P('ifxType', 18, 0, MAX_TABLE_INDEX, 0, { table: 'ifx' }),
  P('ifxEdit', 19, 0, 1, 0.5, { motion: true }),
  P('mute', 20, 0, 1, 0, { discrete: true }),
  P('voiceAssign', 21, 0, 3, 0, { discrete: true }),
  P('motionSeq', 22, 0, 2, 0, { discrete: true }),
  P('sampleSlot', 23, -1, MAX_SAMPLES - 1, -1, { discrete: true }),
  P('sampleGain', 24, 0, 12, 0),
  // ---- v3 (appended)
  P('oscWave', 25, 0, MAX_TABLE_INDEX, 0, { discrete: true }),
  P('oscEdit2', 26, 0, 1, 0.5, { motion: true }),
  P('drive', 27, 0, 1, 0, { motion: true }),
  P('modDest', 28, -1, 5, -1, { discrete: true, motion: true, triggerHold: true }),
  P('modSync', 29, -1, 1, -1, { discrete: true, motion: true, triggerHold: true }),
  P('fineTune', 30, -50, 50, 0),
  P('roll', 31, 0, 1, 0, { discrete: true, motion: true, triggerHold: true }),
  P('swingSw', 32, 0, 1, 1, { discrete: true }),
  P('accentGroup', 33, 0, 2, 0, { discrete: true }),
  P('fxSelect', 34, 0, FX_SLOTS_MAX - 1, 0, { discrete: true, motion: true, triggerHold: true }),
  P('chokeGroup', 35, 0, 8, 0, { discrete: true }),
  P('outBus', 36, 0, 1, 0, { discrete: true }),
  P('glideMode', 37, 0, 1, 0, { discrete: true }),
  P('partKind', 38, 0, 2, 0, { discrete: true }),
  P('baseNote', 39, 0, 127, 60, { discrete: true }),
  // ---- v3.1 (appended): own part length in steps (polymeter), 0 = follow the pattern
  P('partLength', 40, 0, 128, 0, { discrete: true }),
];
export const PART_PARAM_COUNT = 41;
export const PART_PARAM_BY_NAME: Record<string, PartParamDef> = Object.fromEntries(PART_PARAMS.map((p) => [p.name, p]));
export const MOTION_PARAMS = PART_PARAMS.filter((p) => p.motion);
export const TABLE_PART_PARAMS = PART_PARAMS.filter((p) => p.table) as (PartParamDef & { table: TableKey })[];
/** Params written by name in the part JSON "p" map (kind/baseNote have their own keys). */
export const inParamMap = (d: PartParamDef) => d.name !== 'partKind' && d.name !== 'baseNote';

export function clampPartParam(def: PartParamDef, v: number): number {
  const c = Number.isNaN(v) ? def.def : Math.min(def.max, Math.max(def.min, v));
  return def.table || def.discrete ? Math.round(c) : c;
}

export interface GlobalParamDef { name: string; id: number; min: number; max: number; def: number; pattern: boolean; table?: TableKey; discrete?: boolean }
const G = (name: string, id: number, min: number, max: number, def: number, pattern: boolean, o: Partial<GlobalParamDef> = {}): GlobalParamDef =>
  ({ name, id, min, max, def, pattern, ...o });
export const GLOBAL_PARAMS: GlobalParamDef[] = [
  G('bpm', 0, 20, 300, 120, true),
  G('swing', 1, -0.75, 0.75, 0, true),
  G('length', 2, 1, MAX_STEPS, 16, true, { discrete: true }),
  G('beat', 3, 0, 3, 0, true, { discrete: true }),
  G('patternLevel', 4, 0, 1, 0.8, true),
  G('grooveType', 5, 0, MAX_TABLE_INDEX, 0, true, { table: 'groove' }),
  G('grooveDepth', 6, 0, 1, 0.5, true),
  G('mfxType', 7, 0, MAX_TABLE_INDEX, 0, true, { table: 'mfx' }),
  G('mfxOn', 8, 0, 1, 0, false, { discrete: true }),
  G('mfxX', 9, 0, 1, 0.5, false),
  G('mfxY', 10, 0, 1, 0.5, false),
  G('masterLevel', 11, 0, 1, 0.8, false),
  G('metronome', 12, 0, 2, 0, false, { discrete: true }),
  G('metronomeLevel', 13, 0, 1, 0.5, false),
  G('audioInThru', 14, 0, 1, 0, false, { discrete: true }),
  G('inputGain', 15, 0, 4, 1, false),
  G('arpOn', 16, 0, 1, 0, false, { discrete: true }),
  G('arpType', 17, 0, MAX_TABLE_INDEX, 0, false, { table: 'arp' }),
  G('arpRate', 18, 0, 1, 0.5, false),
  G('arpGate', 19, 0, 1, 0.5, false),
  // ---- v3
  G('lastStep', 20, 1, 16, 16, true, { discrete: true }),
  G('rollType', 21, 2, 4, 2, true, { discrete: true }),
  G('fxChain', 22, 0, 3, 0, true, { discrete: true }),
  G('arpScaleMask', 23, 0, 4095, 4095, true, { discrete: true }),
  G('arpSpan', 24, 1, 4, 2, true, { discrete: true }),
  G('transpose', 25, -24, 24, 0, false, { discrete: true }),
  G('masterTune', 26, -50, 50, 0, false),
  G('tubeOn', 27, 0, 1, 0, false, { discrete: true }),
  G('tubeGain', 28, 0, 1, 0.3, false),
  G('fxSlotCount', 29, 1, FX_SLOTS_MAX, FX_SLOTS_DEFAULT, true, { discrete: true }),
  // ---- v3.1 (appended, performance): FILL condition switch
  G('fill', 30, 0, 1, 0, false, { discrete: true }),
];
export const GLOBAL_BY_NAME: Record<string, GlobalParamDef> = Object.fromEntries(GLOBAL_PARAMS.map((g) => [g.name, g]));

/** pe_fx_param */
export const FX_PARAM = { type: 0, p1: 1, p2: 2, on: 3, input: 4 } as const;

/** pe_event_type (timed events) */
export const EV = { noteOn: 0, noteOff: 1, partParam: 2, globalParam: 3, mute: 4, ribbon: 5, fxParam: 6, rollHold: 7, pitchBend: 8 } as const;
/** pe_out_event_type */
export const OUT_EV = { noteOn: 0, noteOff: 1, arpNoteOn: 2, arpNoteOff: 3, loopStart: 4, bpmScanDone: 5 } as const;

/** PE_G_BEAT; names = Dart Beat enum names (JSON "beat"). */
export const BEATS = [
  { name: 'sixteenth', value: 0, qnPerStep: 0.25, label: '1/16' },
  { name: 'thirtySecond', value: 1, qnPerStep: 0.125, label: '1/32' },
  { name: 'eighthTriplet', value: 2, qnPerStep: 1 / 3, label: '1/8T' },
  { name: 'sixteenthTriplet', value: 3, qnPerStep: 1 / 6, label: '1/16T' },
] as const;
export type BeatName = (typeof BEATS)[number]['name'];
export const BEAT_NAMES = BEATS.map((b) => b.name) as [BeatName, ...BeatName[]];
export const beatByName = (n: string) => BEATS.find((b) => b.name === n) ?? BEATS[0];

export const VOICE_ASSIGN = ['mono1', 'mono2', 'poly1', 'poly2'] as const;
export const MOTION_SEQ_MODES = ['off', 'smooth', 'triggerHold'] as const;
/** PartKind enum names (JSON part "kind"). */
export const PART_KINDS = ['generic', 'drum', 'synth'] as const;
export type PartKindName = (typeof PART_KINDS)[number];
/** FxChain enum names (legacy JSON "fxChain"), value = index; inputs of slots 1/2. */
export const FX_CHAINS = [
  { name: 'parallel', inputs: [-1, -1] }, { name: 'a2b', inputs: [0, -1] }, { name: 'b2c', inputs: [-1, 1] }, { name: 'abc', inputs: [0, 1] },
] as const;

/** ArpScale enum (app music_theory.dart): name -> intervals; mask = sum of 1<<interval. */
export const ARP_SCALES: [string, number[]][] = [
  ['chromatic', [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]], ['ionian', [0, 2, 4, 5, 7, 9, 11]], ['dorian', [0, 2, 3, 5, 7, 9, 10]],
  ['phrygian', [0, 1, 3, 5, 7, 8, 10]], ['lydian', [0, 2, 4, 6, 7, 9, 11]], ['mixolydian', [0, 2, 4, 5, 7, 9, 10]],
  ['aeolian', [0, 2, 3, 5, 7, 8, 10]], ['locrian', [0, 1, 3, 5, 6, 8, 10]], ['majorBlues', [0, 2, 3, 4, 7, 9]],
  ['minorBlues', [0, 3, 5, 6, 7, 10]], ['diminished', [0, 2, 3, 5, 6, 8, 9, 11]], ['combinationDim', [0, 1, 3, 4, 6, 7, 9, 10]],
  ['majorPenta', [0, 2, 4, 7, 9]], ['minorPenta', [0, 3, 5, 7, 10]], ['ragaBhairav', [0, 1, 4, 5, 7, 8, 11]],
  ['ragaGamanasrama', [0, 1, 4, 6, 7, 9, 11]], ['ragaTodi', [0, 1, 3, 6, 7, 8, 11]], ['spanish', [0, 1, 3, 4, 5, 6, 8, 10]],
  ['gypsy', [0, 2, 3, 6, 7, 8, 11]], ['arabian', [0, 2, 4, 5, 6, 8, 10]], ['egyptian', [0, 2, 5, 7, 10]], ['hawaiian', [0, 2, 3, 7, 9]],
  ['pelog', [0, 1, 3, 7, 8]], ['miyakobushi', [0, 1, 5, 7, 8]], ['ryukyu', [0, 4, 5, 7, 11]], ['wholeTone', [0, 2, 4, 6, 8, 10]],
  ['major3rd', [0, 4, 8]], ['minor3rd', [0, 3, 6, 9]], ['fourths', [0, 5, 10]], ['fifths', [0, 7]], ['octaves', [0]],
];
export const ARP_SCALE_NAMES = ARP_SCALES.map(([n]) => n);
export const arpScaleMask = (name: string) => (ARP_SCALES.find(([n]) => n === name)?.[1] ?? ARP_SCALES[0][1]).reduce((m, i) => m | (1 << i), 0);

/** v3.1 step conditions (pe_set_step flags bits 8..11), index = engine value. */
export const STEP_CONDITIONS = ['', '1:2', '2:2', '1:3', '2:3', '3:3', '1:4', '2:4', '3:4', '4:4', '1ST', '!1ST', 'FILL', '!FILL'] as const;
/** Packs chance (1..100 %), condition index and micro timing (-8..7 sixteenths) into pe_set_step's `on`. */
export function packStepFlags(chance = 100, cond = 0, micro = 0): number {
  const c = Math.min(100, Math.max(1, Math.round(chance)));
  const m = Math.min(7, Math.max(-8, Math.round(micro)));
  return (c >= 100 ? 1 : c + 1) | ((cond & 0xf) << 8) | ((m & 0xf) << 12);
}
