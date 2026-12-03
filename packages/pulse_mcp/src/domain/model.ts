// THE project model (schema v3, dynamic FX slots). Single module that knows
// the JSON layout, ported 1:1 from the Dart app
// (app/lib/data/models/{project,pattern,part,seq_step,song,default_kit,
// migration_v2,migration_fx_slots}.dart) so files written here load in the app
// and vice versa. Everything else in the server works on these typed objects.
//
// Reading: schema 3 directly; schema 2 is migrated first exactly like the app
// (MigrationV2: mfx -> fx[0], tie -> gate 1.0, part kind from the oscillator
// name, accent groups). Writing: always schema 3 with "fxRouting":"slots".
// Unknown keys are kept in `extra` and written back.

import {
  MAX_STEPS, MAX_BARS, NUM_PARTS, NOTES_PER_STEP, PART_PARAMS, PART_PARAM_BY_NAME, PATTERN_COUNT, SCHEMA_VERSION, SONG_COUNT,
  PATTERN_SET_GROUPS, FX_SLOTS_DEFAULT, FX_SLOTS_MAX, MAX_GATE, PART_KINDS, FX_CHAINS, ARP_SCALE_NAMES,
  BEAT_NAMES, STEP_CONDITIONS, beatByName, clampPartParam, inParamMap, type BeatName, type PartParamName, type PartParamDef, type PartKindName,
} from './constants.js';
import { SCALE_NAMES, CHORD_SETS } from './music.js';

export type Json = null | boolean | number | string | Json[] | { [k: string]: Json };
type JsonObj = { [k: string]: Json };

export const round4 = (v: number) => Math.round(v * 10000) / 10000;
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const isObj = (v: unknown): v is JsonObj => typeof v === 'object' && v !== null && !Array.isArray(v);
const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const readNum = (o: JsonObj, k: string, d: number, lo?: number, hi?: number) => {
  let v = num(o[k]) ?? d;
  if (lo !== undefined && v < lo) v = lo;
  if (hi !== undefined && v > hi) v = hi;
  return v;
};
const readInt = (o: JsonObj, k: string, d: number, lo?: number, hi?: number) => {
  const raw = num(o[k]);
  let v = raw === null ? d : Math.round(raw);
  if (lo !== undefined && v < lo) v = lo;
  if (hi !== undefined && v > hi) v = hi;
  return v;
};
const readStr = (o: JsonObj, k: string, d: string) => (typeof o[k] === 'string' ? (o[k] as string) : d);
const readBool = (o: JsonObj, k: string, d: boolean) => (typeof o[k] === 'boolean' ? (o[k] as boolean) : d);
function extraKeys(o: JsonObj, known: string[]): JsonObj | undefined {
  const e: JsonObj = {};
  for (const k of Object.keys(o)) if (!known.includes(k)) e[k] = o[k];
  return Object.keys(e).length ? e : undefined;
}

// ---- Step -------------------------------------------------------------------

export const MIN_GATE = 0.02;
/** Gate written when a tie is removed from a step whose gate was >= 1 (SeqStep.untieGate). */
export const UNTIE_GATE = 0.75;

/**
 * A step that is ON (off steps are `null` in Part.steps). Schema v3: `gate`
 * is measured in steps (0.02..128); `gate >= 1` plays legato into the next
 * note (exactly 1.0 = the v2 "tie"). `tie` is the derived alias `gate >= 1`.
 */
export interface Step {
  /** MIDI 0..127 ascending unique, max 4. Drums ignore notes. */
  notes: number[];
  velocity: number; // 0..1
  gate: number; // steps 0.02..128
  tie: boolean; // = gate >= 1
  /** v3.1: chance 1..100 % (default 100). */
  chance?: number;
  /** v3.1: condition label ('1:2', '1ST', 'FILL', … ; '' / undefined = always). */
  cond?: string;
  /** v3.1: micro timing in 1/16 step, -8..7 (late > 0). */
  micro?: number;
}

export function normalizeNotes(notes: Iterable<number>): number[] {
  const set = [...new Set([...notes].filter((n) => Number.isInteger(n) && n >= 0 && n <= 127))].sort((a, b) => a - b);
  return set.slice(0, NOTES_PER_STEP);
}

export const clampGate = (g: number) => clamp(Number.isNaN(g) ? 0.5 : g, MIN_GATE, MAX_GATE);

/** tie=true raises the gate to at least 1 step (v2 compatibility). */
export function makeStep(notes: number[], velocity = 0.8, gate = 0.5, tie = false): Step {
  let g = clampGate(gate);
  if (tie && g < 1) g = 1;
  return { notes: normalizeNotes(notes), velocity: clamp(velocity, 0, 1), gate: g, tie: g >= 1 };
}

/** Copy with the tie flag set (gate >= 1) or removed (gate >= 1 -> 0.75). */
export function withTie(s: Step, tie: boolean): Step {
  let g = s.gate;
  if (tie && g < 1) g = 1;
  if (!tie && g >= 1) g = UNTIE_GATE;
  return { ...s, gate: g, tie: g >= 1 };
}

/** Gate value sent to the engine (steps, v3 ABI). */
export const engineGate = (s: Step) => clampGate(s.gate);

function stepToJson(s: Step): JsonObj {
  const o: JsonObj = { n: s.notes, v: round4(s.velocity), g: round4(s.gate) };
  if (s.chance !== undefined && s.chance < 100) o.p = Math.round(s.chance);
  if (s.cond) o.c = s.cond;
  if (s.micro) o.m = Math.round(s.micro);
  return o;
}
function stepFromJson(o: JsonObj): Step {
  const n = Array.isArray(o.n) ? (o.n.map(num).filter((x) => x !== null).map((x) => Math.round(x!)) as number[]) : [];
  const st = makeStep(n, readNum(o, 'v', 0.8, 0, 1), readNum(o, 'g', 0.5, MIN_GATE, MAX_GATE), readBool(o, 't', false));
  const p = readNum(o, 'p', 100, 1, 100);
  if (p < 100) st.chance = Math.round(p);
  if (typeof o.c === 'string' && (STEP_CONDITIONS as readonly string[]).includes(o.c.toUpperCase()) && o.c) st.cond = o.c.toUpperCase();
  const m = readNum(o, 'm', 0, -8, 7);
  if (m) st.micro = Math.round(m);
  return st;
}

// ---- Part -------------------------------------------------------------------

export type MotionLane = (number | null)[];

export interface Part {
  name: string;
  /** 41 values (v3.1) in engine units, index = pe_part_param id (baseNote = lastNote). */
  params: number[];
  /** Names (or resolver queries) for oscType/filterType/modType/ifxType. */
  tableNames: Partial<Record<PartParamName, string>>;
  /** Name (or `|` query) of the selected WAVE ('' = keep the oscWave index). */
  waveName: string;
  /** 128 entries; null = step off. */
  steps: (Step | null)[];
  /** Motion lanes (128 entries, null = no point) of motion-capable params. */
  motion: Partial<Record<PartParamName, MotionLane>>;
  lastNote: number;
  extra?: JsonObj;
}

export function makePart(init: {
  name?: string; values?: Partial<Record<PartParamName, number>>; tableNames?: Partial<Record<PartParamName, string>>;
  steps?: (Step | null)[]; motion?: Partial<Record<PartParamName, MotionLane>>; lastNote?: number; waveName?: string;
} = {}): Part {
  return normalizePart({
    name: init.name ?? 'PART',
    params: PART_PARAMS.map((p) => init.values?.[p.name] ?? p.def),
    tableNames: init.tableNames ?? {},
    waveName: init.waveName ?? '',
    steps: init.steps ?? [],
    motion: init.motion ?? {},
    lastNote: init.lastNote ?? 60,
  });
}

/** Applies the same clamping/normalisation as the Dart Part constructor. */
export function normalizePart(p: Part): Part {
  const tableNames: Partial<Record<PartParamName, string>> = {};
  for (const [k, v] of Object.entries(p.tableNames)) if (PART_PARAM_BY_NAME[k]?.table && typeof v === 'string') tableNames[k as PartParamName] = v;
  const motion: Partial<Record<PartParamName, MotionLane>> = {};
  for (const [k, lane] of Object.entries(p.motion)) {
    const def = PART_PARAM_BY_NAME[k];
    if (!def?.motion || !lane || !lane.some((v) => v !== null && v !== undefined)) continue;
    motion[k as PartParamName] = Array.from({ length: MAX_STEPS }, (_, i) => {
      const v = lane[i];
      return v === null || v === undefined || !Number.isFinite(v) ? null : clampPartParam(def, v);
    });
  }
  const lastNote = clamp(Math.round(p.lastNote), 0, 127);
  return {
    name: p.name,
    params: PART_PARAMS.map((d) => (d.name === 'baseNote' ? lastNote : clampPartParam(d, p.params[d.id] ?? d.def))),
    tableNames,
    waveName: p.waveName ?? '',
    steps: Array.from({ length: MAX_STEPS }, (_, i) => p.steps[i] ?? null),
    motion,
    lastNote,
    ...(p.extra ? { extra: p.extra } : {}),
  };
}

export const partParam = (p: Part, name: PartParamName) => p.params[PART_PARAM_BY_NAME[name].id];
export function setPartParam(p: Part, name: PartParamName, v: number): void {
  const d = PART_PARAM_BY_NAME[name];
  if (name === 'baseNote') { p.lastNote = clampPartParam(d, v); p.params[d.id] = p.lastNote; return; }
  p.params[d.id] = clampPartParam(d, v);
}
export const hasSequence = (p: Part) => p.steps.some((s) => s !== null);
export const hasMotion = (p: Part) => Object.keys(p.motion).length > 0;
export const partKindName = (p: Part): PartKindName => PART_KINDS[Math.round(partParam(p, 'partKind'))] ?? 'generic';

const PART_KEYS = ['name', 'kind', 'p', 'tables', 'wave', 'steps', 'motion', 'lastNote'];

export function partToJson(p: Part): JsonObj {
  const pj: JsonObj = {};
  for (const d of PART_PARAMS) if (inParamMap(d) && p.params[d.id] !== d.def) pj[d.name] = round4(p.params[d.id]);
  const o: JsonObj = { name: p.name };
  const kind = partKindName(p);
  if (kind !== 'generic') o.kind = kind;
  o.p = pj;
  const tn = Object.entries(p.tableNames);
  if (tn.length) o.tables = Object.fromEntries(tn) as JsonObj;
  if (p.waveName) o.wave = p.waveName;
  if (hasSequence(p)) {
    const st: JsonObj = {};
    p.steps.forEach((s, i) => { if (s) st[String(i)] = stepToJson(s); });
    o.steps = st;
  }
  if (hasMotion(p)) {
    const m: JsonObj = {};
    for (const [k, lane] of Object.entries(p.motion)) {
      const pts: JsonObj = {};
      lane!.forEach((v, i) => { if (v !== null) pts[String(i)] = round4(v); });
      m[k] = pts;
    }
    o.motion = m;
  }
  if (p.lastNote !== 60) o.lastNote = p.lastNote;
  if (p.extra) Object.assign(o, p.extra);
  return o;
}

/** Reads a v3 part object (v2 parts must go through migrateV2Part first). */
export function partFromJson(o: JsonObj): Part {
  const values: Partial<Record<PartParamName, number>> = {};
  if (isObj(o.p)) for (const [k, v] of Object.entries(o.p)) { const d = PART_PARAM_BY_NAME[k]; if (d && inParamMap(d) && num(v) !== null) values[k as PartParamName] = v as number; }
  const kind = PART_KINDS.indexOf(o.kind as PartKindName);
  values.partKind = kind < 0 ? 0 : kind;
  const tableNames: Partial<Record<PartParamName, string>> = {};
  if (isObj(o.tables)) for (const [k, v] of Object.entries(o.tables)) if (PART_PARAM_BY_NAME[k]?.table && typeof v === 'string') tableNames[k as PartParamName] = v;
  const steps: (Step | null)[] = new Array(MAX_STEPS).fill(null);
  if (isObj(o.steps)) {
    for (const [k, v] of Object.entries(o.steps)) {
      const i = Number(k);
      if (Number.isInteger(i) && i >= 0 && i < MAX_STEPS && isObj(v)) steps[i] = stepFromJson(v);
    }
  }
  const motion: Partial<Record<PartParamName, MotionLane>> = {};
  if (isObj(o.motion)) {
    for (const [k, pts] of Object.entries(o.motion)) {
      if (!PART_PARAM_BY_NAME[k]?.motion || !isObj(pts)) continue;
      const lane: MotionLane = new Array(MAX_STEPS).fill(null);
      for (const [si, v] of Object.entries(pts)) {
        const i = Number(si);
        if (Number.isInteger(i) && i >= 0 && i < MAX_STEPS && num(v) !== null) lane[i] = v as number;
      }
      motion[k as PartParamName] = lane;
    }
  }
  const part = makePart({ name: readStr(o, 'name', 'PART'), values, tableNames, steps, motion, lastNote: readInt(o, 'lastNote', 60, 0, 127), waveName: readStr(o, 'wave', '') });
  const extra = extraKeys(o, PART_KEYS);
  if (extra) part.extra = extra;
  return part;
}

// ---- Default kit (app/lib/data/models/default_kit.dart) -----------------------

const VA = { mono1: 0, mono2: 1, poly1: 2, poly2: 3 };
const KIND = { generic: 0, drum: 1, synth: 2 };
function drum(name: string, osc: string, values: Partial<Record<PartParamName, number>> = {}, send = false): Part {
  return makePart({
    name, values: { voiceAssign: VA.mono1, decay: 0.5, partKind: KIND.drum, accentGroup: 1, ...(send ? { mfxSend: 1 } : {}), ...values },
    tableNames: { oscType: osc, filterType: 'off#off', modType: 'off' }, lastNote: 60,
  });
}
function synth(name: string, osc: string, filter: string, voice: number, values: Partial<Record<PartParamName, number>>, lastNote = 48): Part {
  return makePart({ name, values: { voiceAssign: voice, partKind: KIND.synth, accentGroup: 2, ...values }, tableNames: { oscType: osc, filterType: filter, modType: 'off' }, lastNote });
}

/** Part indices of the default kit (same as Dart DefaultKit). */
export const KIT = {
  kick: 0, snare: 1, clap: 2, closedHat: 3, openHat: 4, tom: 5, perc: 6, cymbal: 7,
  rim: 8, shaker: 9, bass: 10, lead: 11, pad: 12, chord: 13, pluck: 14, fx: 15,
} as const;

function kit(drumSends: boolean): Part[] {
  const s = drumSends;
  return [
    drum('KICK', 'kick deep|kick 1|kick#kick', { level: 0.95 }),
    drum('SNARE', 'snare tight|snare 1|snare#snare', { level: 0.75 }, s),
    drum('CLAP', 'clap#clap', { level: 0.7 }, s),
    drum('C.HAT', 'hat closed|closed hat|closed|chh#hat', { level: 0.55, pan: -0.1, decay: 0.35, chokeGroup: 1 }, s),
    drum('O.HAT', 'hat open|open hat|open|ohh#hat', { level: 0.5, pan: 0.1, chokeGroup: 1 }, s),
    drum('TOM', 'tom low|low tom|tom#tom', { level: 0.7 }, s),
    drum('PERC', 'cowbell|conga|perc#perc', { level: 0.55, pan: 0.25 }, s),
    drum('CYMBAL', 'crash|ride|cymbal#cymbal', { level: 0.45 }, s),
    drum('RIM', 'rim|clave|stick#perc', { level: 0.6, pan: -0.25 }, s),
    drum('SHAKER', 'shaker|maracas|perc#perc', { level: 0.45, pan: 0.3 }, s),
    synth('BASS', 'saw#synth', 'lpf 24|lp 24|lpf|low#lowPass', VA.mono2,
      { level: 0.75, cutoff: 0.35, resonance: 0.4, egInt: 0.5, decay: 0.35, glide: 0.1 }, 36),
    synth('LEAD', 'square|pulse#synth', 'lpf 12|lp 12|lpf|low#lowPass', VA.mono1,
      { level: 0.5, cutoff: 0.6, resonance: 0.25, egInt: 0.3, decay: 0.4, mfxSend: 1 }, 60),
    synth('PAD', 'supersaw|super saw|saw#synth', 'lpf 12|lp 12|lpf|low#lowPass', VA.poly1,
      { level: 0.45, cutoff: 0.55, attack: 0.5, decay: 0.8, mfxSend: 1 }, 60),
    synth('CHORD', 'saw|pulse#synth', 'lpf 24|lp 24|lpf|low#lowPass', VA.poly1,
      { level: 0.5, cutoff: 0.5, resonance: 0.2, egInt: 0.35, decay: 0.45, mfxSend: 1 }, 60),
    synth('PLUCK', 'triangle|sine#synth', 'lpf 12|lp 12|lpf|low#lowPass', VA.poly2,
      { level: 0.55, cutoff: 0.7, decay: 0.3, mfxSend: 1 }, 72),
    synth('FX', 'noise white|noise#noise', 'bpf|band#bandPass', VA.mono1,
      { level: 0.35, cutoff: 0.5, resonance: 0.5, attack: 0.4, decay: 0.7, mfxSend: 1 }, 60),
  ];
}

/** The 16 default parts of new patterns (v3.1: drums except KICK feed FX 1). */
export const defaultKitParts = (): Part[] => kit(true);
/** The pre-v3.1 kit: only for parts missing from stored/migrated data. */
export const v2KitParts = (): Part[] => kit(false);

// ---- FX motion / slots / accent tracks ------------------------------------------

export interface MfxMotion { on: (boolean | null)[]; x: MotionLane; y: MotionLane }
export const emptyMfxMotion = (): MfxMotion => ({ on: new Array(MAX_STEPS).fill(null), x: new Array(MAX_STEPS).fill(null), y: new Array(MAX_STEPS).fill(null) });
export const mfxHasDataAt = (m: MfxMotion, s: number) => m.on[s] !== null || m.x[s] !== null || m.y[s] !== null;
export const mfxMotionEmpty = (m: MfxMotion) => !m.on.some((v) => v !== null) && !m.x.some((v) => v !== null) && !m.y.some((v) => v !== null);

function mfxToJson(m: MfxMotion): JsonObj {
  const o: JsonObj = {};
  for (let s = 0; s < MAX_STEPS; s++) {
    if (!mfxHasDataAt(m, s)) continue;
    o[String(s)] = [m.on[s] === null ? null : m.on[s] ? 1 : 0, m.x[s] === null ? null : round4(m.x[s]!), m.y[s] === null ? null : round4(m.y[s]!)];
  }
  return o;
}
function mfxFromJson(o: JsonObj): MfxMotion {
  const m = emptyMfxMotion();
  for (const [k, v] of Object.entries(o)) {
    const i = Number(k);
    if (!Number.isInteger(i) || i < 0 || i >= MAX_STEPS || !Array.isArray(v)) continue;
    if (v.length > 0 && num(v[0]) !== null) m.on[i] = Math.round(v[0] as number) !== 0;
    if (v.length > 1 && num(v[1]) !== null) m.x[i] = clamp(v[1] as number, 0, 1);
    if (v.length > 2 && num(v[2]) !== null) m.y[i] = clamp(v[2] as number, 0, 1);
  }
  return m;
}

/** One FX slot (FxSlot.dart). `input`: -1 = parts only, k < slot = also slot k's output. */
export interface FxSlot { type: number; typeName: string; p1: number; p2: number; on: boolean; motion: MfxMotion; input: number }

export function makeFxSlot(o: Partial<FxSlot> = {}): FxSlot {
  return {
    type: Math.max(0, Math.round(o.type ?? 0)), typeName: o.typeName ?? '', p1: clamp(o.p1 ?? 0.5, 0, 1), p2: clamp(o.p2 ?? 0.5, 0, 1),
    on: o.on ?? true, motion: o.motion ?? emptyMfxMotion(), input: o.input === undefined || o.input < -1 || o.input >= FX_SLOTS_MAX ? -1 : Math.round(o.input),
  };
}
/** Valid input for `slot` (engine rule: -1 or 0..slot-1). */
export const clampFxInput = (slot: number, input: number) => (input < -1 || input >= slot ? -1 : input);
export const defaultFxSlots = (): FxSlot[] => [
  makeFxSlot({ typeName: 'delay', on: false }),
  makeFxSlot({ typeName: 'reverb hall|hall|reverb', p1: 0.5, p2: 0.3 }),
  makeFxSlot({ typeName: 'bpm delay|delay', p1: 0.5, p2: 0.4 }),
];
/** "+ Slot" default (FxSlot.added): Reverb Hall, ON. */
export const addedFxSlot = () => makeFxSlot({ typeName: 'reverb hall|hall|reverb', p1: 0.5, p2: 0.3 });

function fxSlotToJson(f: FxSlot): JsonObj {
  const o: JsonObj = { type: f.type, name: f.typeName, p1: round4(f.p1), p2: round4(f.p2), on: f.on };
  if (f.input !== -1) o.input = f.input;
  if (!mfxMotionEmpty(f.motion)) o.motion = mfxToJson(f.motion);
  return o;
}
function fxSlotFromJson(o: JsonObj, fb: FxSlot): FxSlot {
  return makeFxSlot({
    type: readInt(o, 'type', fb.type, 0), typeName: readStr(o, 'name', fb.typeName), p1: readNum(o, 'p1', fb.p1, 0, 1), p2: readNum(o, 'p2', fb.p2, 0, 1),
    on: readBool(o, 'on', fb.on), motion: isObj(o.motion) ? mfxFromJson(o.motion) : emptyMfxMotion(), input: readInt(o, 'input', fb.input, -1, FX_SLOTS_MAX - 2),
  });
}

/** The legacy chain mode equal to slot inputs, or 'parallel' (MigrationFxSlots.legacyChain). */
export function legacyChainName(inputs: number[]): string {
  const at = (i: number) => (i < inputs.length ? inputs[i] : -1);
  if (at(0) !== -1) return 'parallel';
  for (let s = 3; s < inputs.length; s++) if (inputs[s] !== -1) return 'parallel';
  return FX_CHAINS.find((c) => c.inputs[0] === at(1) && c.inputs[1] === at(2))?.name ?? 'parallel';
}
export const legacyChainValue = (inputs: number[]) => FX_CHAINS.findIndex((c) => c.name === legacyChainName(inputs));

export interface AccentTrack { steps: boolean[]; level: number; levelMotion: MotionLane }
export const makeAccentTrack = (o: Partial<AccentTrack> = {}): AccentTrack => ({
  steps: Array.from({ length: MAX_STEPS }, (_, i) => !!o.steps?.[i]), level: clamp(o.level ?? 0.5, 0, 1),
  levelMotion: Array.from({ length: MAX_STEPS }, (_, i) => { const v = o.levelMotion?.[i]; return v === null || v === undefined ? null : clamp(v, 0, 1); }),
});
const accentEmpty = (a: AccentTrack) => !a.steps.includes(true);
function accentToJson(a: AccentTrack): JsonObj {
  const o: JsonObj = { steps: a.steps.map((on, i) => (on ? i : -1)).filter((i) => i >= 0), level: round4(a.level) };
  if (a.levelMotion.some((v) => v !== null)) {
    const m: JsonObj = {};
    a.levelMotion.forEach((v, i) => { if (v !== null) m[String(i)] = round4(v); });
    o.levelMotion = m;
  }
  return o;
}
function accentFromJson(o: JsonObj): AccentTrack {
  const steps = new Array(MAX_STEPS).fill(false);
  if (Array.isArray(o.steps)) for (const v of o.steps) { const i = num(v); if (i !== null && i >= 0 && i < MAX_STEPS) steps[Math.round(i)] = true; }
  const lm: MotionLane = new Array(MAX_STEPS).fill(null);
  if (isObj(o.levelMotion)) for (const [k, v] of Object.entries(o.levelMotion)) { const i = Number(k); if (Number.isInteger(i) && i >= 0 && i < MAX_STEPS && num(v) !== null) lm[i] = v as number; }
  return makeAccentTrack({ steps, level: readNum(o, 'level', 0.5, 0, 1), levelMotion: lm });
}
/** Level sent to the engine: 0 while the track has no accented step. */
export const accentEngineLevel = (a: AccentTrack) => (accentEmpty(a) ? 0 : a.level);

// ---- Pattern ------------------------------------------------------------------

export interface Pattern {
  name: string;
  bpm: number; // 20..300
  swing: number; // -0.75..0.75
  lengthBars: number; // 1..8
  lastStep: number; // 1..16
  beat: BeatName;
  level: number; // pattern level 0..1
  key: number; // pitch class 0..11
  scale: string; // Scale enum name
  chordSet: number; // index into CHORD_SETS
  grooveType: number;
  grooveDepth: number;
  mfxHold: boolean;
  chainRepeat: number;
  chainTo: number | null;
  arpType: number;
  arpScale: string;
  arpSpan: number;
  rollType: number;
  activeParts: number | null;
  /** names (or queries) for 'groove' | 'arp' (FX slot types live in fx[i].typeName). */
  tableNames: Record<string, string>;
  /** 1..8 FX slots (index = engine slot; slot 0 = the v2 master FX). */
  fx: FxSlot[];
  accentDrum: AccentTrack;
  accentSynth: AccentTrack;
  parts: Part[];
  extra?: JsonObj;
}

export const DEFAULT_PATTERN_TABLES = { groove: 'off', arp: 'up|gate' };

export function makePattern(init: Partial<Pattern> = {}): Pattern {
  return normalizePattern({
    name: 'INIT', bpm: 120, swing: 0, lengthBars: 1, lastStep: 16, beat: 'sixteenth', level: 0.8, key: 0, scale: 'minor',
    chordSet: 0, grooveType: 0, grooveDepth: 0.5, mfxHold: false, chainRepeat: 1, chainTo: null,
    arpType: 0, arpScale: 'chromatic', arpSpan: 2, rollType: 2, activeParts: null, tableNames: { ...DEFAULT_PATTERN_TABLES },
    fx: defaultFxSlots(), accentDrum: makeAccentTrack(), accentSynth: makeAccentTrack(), parts: [], ...init,
  });
}

/** Same clamping as the Dart GroovePattern constructor. */
export function normalizePattern(p: Pattern, fillKit: () => Part[] = defaultKitParts): Pattern {
  const kitParts = p.parts.length < NUM_PARTS ? fillKit() : [];
  const src = p.fx?.length ? p.fx : defaultFxSlots();
  const fx = src.slice(0, FX_SLOTS_MAX).map((f, i) => (f.input === clampFxInput(i, f.input) ? f : { ...f, input: -1 }));
  const { mfx: _drop, ...tables } = p.tableNames ?? {};
  void _drop;
  return {
    ...p,
    bpm: clamp(p.bpm, 20, 300),
    swing: clamp(p.swing, -0.75, 0.75),
    lengthBars: clamp(Math.round(p.lengthBars), 1, MAX_BARS),
    lastStep: clamp(Math.round(p.lastStep ?? 16), 1, 16),
    beat: (BEAT_NAMES as string[]).includes(p.beat) ? p.beat : 'sixteenth',
    level: clamp(p.level, 0, 1),
    key: (((Math.round(p.key) % 12) + 12) % 12),
    scale: (SCALE_NAMES as string[]).includes(p.scale) ? p.scale : 'minor',
    chordSet: clamp(Math.round(p.chordSet), 0, CHORD_SETS.length - 1),
    grooveType: Math.max(0, Math.round(p.grooveType)),
    grooveDepth: clamp(p.grooveDepth, 0, 1),
    chainRepeat: clamp(Math.round(p.chainRepeat), 1, 64),
    chainTo: p.chainTo === null || p.chainTo === undefined ? null : clamp(Math.round(p.chainTo), 0, PATTERN_COUNT - 1),
    arpType: Math.max(0, Math.round(p.arpType)),
    arpScale: ARP_SCALE_NAMES.includes(p.arpScale) ? p.arpScale : 'chromatic',
    arpSpan: clamp(Math.round(p.arpSpan ?? 2), 1, 4),
    rollType: clamp(Math.round(p.rollType ?? 2), 2, 4),
    activeParts: p.activeParts === null || p.activeParts === undefined ? null : clamp(Math.round(p.activeParts), 1, NUM_PARTS),
    tableNames: tables,
    fx,
    accentDrum: p.accentDrum ?? makeAccentTrack(),
    accentSynth: p.accentSynth ?? makeAccentTrack(),
    parts: Array.from({ length: NUM_PARTS }, (_, i) => p.parts[i] ?? kitParts[i]),
  };
}

export const lengthSteps = (p: Pattern) => p.lengthBars * 16;
/** Steps one loop plays (bars x lastStep). */
export const playedSteps = (p: Pattern) => p.lengthBars * p.lastStep;
export const isPlayable = (p: Pattern, s: number) => s >= 0 && s < lengthSteps(p) && s % 16 < p.lastStep;
export const stepSeconds = (p: Pattern) => (60 / p.bpm) * beatByName(p.beat).qnPerStep;
export const loopSeconds = (p: Pattern) => playedSteps(p) * stepSeconds(p);
export const loopSecondsAt = (p: Pattern, bpm: number) => playedSteps(p) * (60 / clamp(bpm, 20, 300)) * beatByName(p.beat).qnPerStep;
/** Timed-event ticks (PPQN 96) per step / per loop. */
export const ticksPerStep = (p: Pattern) => 96 * beatByName(p.beat).qnPerStep;
export const loopTicks = (p: Pattern) => Math.round(playedSteps(p) * ticksPerStep(p));
/** The playable step indices in play order. */
export const playableSteps = (p: Pattern) => Array.from({ length: lengthSteps(p) }, (_, s) => s).filter((s) => s % 16 < p.lastStep);

const PATTERN_KEYS = ['name', 'bpm', 'swing', 'lengthBars', 'lastStep', 'beat', 'level', 'key', 'scale', 'chordSet', 'grooveType',
  'grooveDepth', 'mfxHold', 'chainRepeat', 'chainTo', 'arpType', 'arpScale', 'arpSpan', 'rollType', 'activeParts', 'tables',
  'fxChain', 'fxRouting', 'fx', 'accent', 'parts', 'mfxType', 'mfxMotion'];

export function patternToJson(p: Pattern): JsonObj {
  const o: JsonObj = {
    name: p.name, bpm: round4(p.bpm), swing: round4(p.swing), lengthBars: p.lengthBars, lastStep: p.lastStep, beat: p.beat,
    level: round4(p.level), key: p.key, scale: p.scale, chordSet: p.chordSet, grooveType: p.grooveType,
    grooveDepth: round4(p.grooveDepth), mfxHold: p.mfxHold, chainRepeat: p.chainRepeat, chainTo: p.chainTo, arpType: p.arpType,
    arpScale: p.arpScale, arpSpan: p.arpSpan, rollType: p.rollType,
  };
  if (p.activeParts !== null) o.activeParts = p.activeParts;
  o.tables = { ...p.tableNames };
  o.fxChain = legacyChainName(p.fx.map((f) => f.input));
  o.fxRouting = 'slots';
  o.fx = p.fx.map(fxSlotToJson);
  o.accent = { drum: accentToJson(p.accentDrum), synth: accentToJson(p.accentSynth) };
  o.parts = p.parts.map(partToJson);
  if (p.extra) Object.assign(o, p.extra);
  return o;
}

/** Reads a v3 pattern (lenient like GroovePattern.fromJson; v2 data goes through migrateV2Pattern first). */
export function patternFromJson(o: JsonObj): Pattern {
  const names: Record<string, string> = {};
  if (isObj(o.tables)) for (const [k, v] of Object.entries(o.tables)) if (typeof v === 'string') names[k] = v;
  const partsJson = Array.isArray(o.parts) ? o.parts : [];
  const fxJson = Array.isArray(o.fx) ? o.fx : [];
  const migrated = o.fxRouting === 'slots';
  const defFx = defaultFxSlots();
  let fx: FxSlot[] | null = null;
  if (fxJson.length) {
    const n = migrated ? clamp(fxJson.length, 1, FX_SLOTS_MAX) : FX_SLOTS_DEFAULT;
    fx = Array.from({ length: n }, (_, i) => (i < fxJson.length ? fxSlotFromJson(isObj(fxJson[i]) ? (fxJson[i] as JsonObj) : {}, defFx[i] ?? addedFxSlot()) : defFx[i]));
    fx = fx.map((f, i) => (f.input === clampFxInput(i, f.input) ? f : { ...f, input: -1 }));
  }
  if (!migrated) {
    // v3 data before dynamic slots: inputs of slots 1/2 from the global chain mode
    const chain = FX_CHAINS.find((c) => c.name === o.fxChain) ?? (typeof o.fxChain === 'number' ? FX_CHAINS[o.fxChain] : undefined) ?? FX_CHAINS[0];
    fx ??= defaultFxSlots();
    if (fx.length > 1) fx[1] = { ...fx[1], input: chain.inputs[0] };
    if (fx.length > 2) fx[2] = { ...fx[2], input: chain.inputs[1] };
  }
  if (!fxJson.length) {
    fx ??= defaultFxSlots();
    // lenient: v2-only fields go into FX slot 0
    const mt = num(o.mfxType);
    fx[0] = { ...fx[0], type: mt === null ? fx[0].type : Math.max(0, Math.round(mt)), typeName: names.mfx ?? fx[0].typeName, motion: isObj(o.mfxMotion) ? mfxFromJson(o.mfxMotion) : fx[0].motion };
  }
  delete names.mfx;
  const accent = isObj(o.accent) ? o.accent : {};
  const kit = v2KitParts();
  const chain = num(o.chainTo);
  const act = num(o.activeParts);
  const p = normalizePattern({
    name: readStr(o, 'name', 'INIT'),
    bpm: readNum(o, 'bpm', 120),
    swing: readNum(o, 'swing', 0),
    lengthBars: readInt(o, 'lengthBars', 1),
    lastStep: readInt(o, 'lastStep', 16, 1, 16),
    beat: (BEAT_NAMES as string[]).includes(o.beat as string) ? (o.beat as BeatName) : 'sixteenth',
    level: readNum(o, 'level', 0.8),
    key: readInt(o, 'key', 0),
    scale: (SCALE_NAMES as string[]).includes(o.scale as string) ? (o.scale as string) : 'minor',
    chordSet: readInt(o, 'chordSet', 0),
    grooveType: readInt(o, 'grooveType', 0),
    grooveDepth: readNum(o, 'grooveDepth', 0.5),
    mfxHold: readBool(o, 'mfxHold', false),
    chainRepeat: readInt(o, 'chainRepeat', 1),
    chainTo: chain === null ? null : clamp(Math.round(chain), 0, 255),
    arpType: readInt(o, 'arpType', 0),
    arpScale: ARP_SCALE_NAMES.includes(o.arpScale as string) ? (o.arpScale as string) : 'chromatic',
    arpSpan: readInt(o, 'arpSpan', 2, 1, 4),
    rollType: readInt(o, 'rollType', 2, 2, 4),
    activeParts: act === null ? null : clamp(Math.round(act), 1, NUM_PARTS),
    tableNames: Object.keys(names).length ? { ...DEFAULT_PATTERN_TABLES, ...names } : { ...DEFAULT_PATTERN_TABLES },
    fx: fx!,
    accentDrum: isObj(accent.drum) ? accentFromJson(accent.drum) : makeAccentTrack(),
    accentSynth: isObj(accent.synth) ? accentFromJson(accent.synth) : makeAccentTrack(),
    parts: Array.from({ length: NUM_PARTS }, (_, i) => (i < partsJson.length ? partFromJson(isObj(partsJson[i]) ? (partsJson[i] as JsonObj) : {}) : kit[i])),
  });
  const extra = extraKeys(o, PATTERN_KEYS);
  if (extra) p.extra = extra;
  return p;
}

export const clonePattern = (p: Pattern): Pattern => patternFromJson(JSON.parse(JSON.stringify(patternToJson(p))));

/** Parts (0..15) feeding FX slot `slot` (send on, FX select = slot). */
export const partsFeeding = (p: Pattern, slot: number) => p.parts.map((pt, i) => (partParam(pt, 'mfxSend') >= 0.5 && Math.round(partParam(pt, 'fxSelect')) === slot ? i : -1)).filter((i) => i >= 0);

// ---- v2 -> v3 migration (MigrationV2) ------------------------------------------------

const DRUM_WORDS = ['kick', 'bd', 'snare', 'sd', 'rim', 'clap', 'hat', 'hh', 'chh', 'ohh', 'tom', 'perc', 'cowbell', 'conga', 'bongo', 'clave',
  'shaker', 'maracas', 'tamb', 'cymbal', 'crash', 'ride', 'block', 'stick', 'drum', 'zap'];
const DRUM_CATS = ['#kick', '#snare', '#hat', '#clap', '#tom', '#perc', '#cymbal'];

/** Part kind from a stored oscillator name or query (MigrationV2.kindFromOscName). */
export function kindFromOscName(name: string): PartKindName {
  const n = name.toLowerCase();
  if (!n.trim()) return 'generic';
  if (n.includes('#audioin') || n.includes('audio in') || n.includes('input')) return 'generic';
  if (DRUM_CATS.some((c) => n.includes(c))) return 'drum';
  if (n.includes('#synth') || n.includes('#noise') || n.includes('#sample')) return 'synth';
  for (const w of n.split(/[^a-z0-9]+/)) {
    if (!w) continue;
    if (DRUM_WORDS.some((d) => w === d || w.startsWith(d))) return 'drum';
  }
  return 'synth';
}

export function migrateV2Step(v2: JsonObj): JsonObj {
  const { t: _t, ...out } = v2;
  void _t;
  const tie = readBool(v2, 't', false);
  const g = readNum(v2, 'g', 0.5, 0.02, 1);
  out.g = tie ? 1.0 : g > 0.99 ? 0.99 : g;
  return out;
}

export function migrateV2Part(v2: JsonObj): JsonObj {
  const out: JsonObj = { ...v2 };
  const osc = isObj(v2.tables) ? v2.tables.oscType : undefined;
  const kind: PartKindName = typeof out.kind === 'string' && (PART_KINDS as readonly string[]).includes(out.kind) ? (out.kind as PartKindName) : kindFromOscName(typeof osc === 'string' ? osc : '');
  if (kind !== 'generic') out.kind = kind; else delete out.kind;
  const p: JsonObj = isObj(v2.p) ? { ...v2.p } : {};
  if (!('accentGroup' in p)) {
    const g = kind === 'drum' ? 1 : kind === 'synth' ? 2 : 0;
    if (g) p.accentGroup = g;
  }
  out.p = p;
  if (isObj(v2.steps) && Object.keys(v2.steps).length) {
    const st: JsonObj = {};
    for (const [k, v] of Object.entries(v2.steps)) st[k] = migrateV2Step(isObj(v) ? v : {});
    out.steps = st;
  }
  return out;
}

export function migrateV2Pattern(v2: JsonObj): JsonObj {
  const out: JsonObj = { ...v2 };
  const tables: JsonObj = isObj(v2.tables) ? { ...v2.tables } : {};
  const mfxName = tables.mfx;
  delete tables.mfx;
  if (v2.fx === undefined || v2.fx === null) {
    out.fx = [
      { type: readInt(v2, 'mfxType', 0, 0), name: typeof mfxName === 'string' ? mfxName : 'delay', p1: 0.5, p2: 0.5, on: false, ...(isObj(v2.mfxMotion) ? { motion: v2.mfxMotion } : {}) },
      { type: 0, name: 'reverb hall|hall|reverb', p1: 0.5, p2: 0.3, on: true },
      { type: 0, name: 'bpm delay|delay', p1: 0.5, p2: 0.4, on: true },
    ];
  }
  delete out.mfxType;
  delete out.mfxMotion;
  out.tables = tables;
  out.fxChain = out.fxChain ?? 'parallel';
  out.lastStep = out.lastStep ?? 16;
  out.rollType = out.rollType ?? 2;
  out.parts = (Array.isArray(v2.parts) ? v2.parts : []).map((pt) => migrateV2Part(isObj(pt) ? pt : {}));
  return out;
}

export function migrateV2Project(v2: JsonObj): JsonObj {
  const settings: JsonObj = isObj(v2.settings) ? { ...v2.settings } : {};
  const channel = readInt(settings, 'midiChannel', 1, 1, 16);
  settings.tubeOn = false;
  settings.midi = { partChannels: new Array(NUM_PARTS).fill(channel) };
  return {
    ...v2, schemaVersion: 3,
    patterns: (Array.isArray(v2.patterns) ? v2.patterns : []).map((p) => (isObj(p) ? migrateV2Pattern(p) : null)),
    settings, songs: [], currentSongIndex: 0,
  };
}

// ---- Song (song.dart) -----------------------------------------------------------------

export interface SongPosition {
  pattern: number; // 0..255
  noteOffset: number; // -24..24 (synth-kind parts)
  bpm: number | null;
  /** 16-bit mute mask (bit n = part n muted), null = the pattern's stored mutes */
  mutes: number | null;
  /** true = repetition of the previous position (same block) */
  repeat: boolean;
}

/** `[pos, tick, "type", ...args]` (SongEvent.toJson). */
export type SongEvent = [number, number, string, ...number[]];
export const SONG_EVENT_TYPES = ['pad', 'note', 'ribbon', 'param', 'fxParam', 'mute', 'tempo', 'rollHold', 'bend'];

export interface Song {
  name: string; // max 16 chars
  bpm: number;
  tempoLock: boolean;
  muteHold: boolean;
  nextSong: number | null;
  positions: SongPosition[];
  events: SongEvent[];
}

export const SONG_MAX_POSITIONS = 256;
export const SONG_MAX_EVENTS = 20000;
export const SONG_MAX_NAME = 16;

export const makePosition = (o: Partial<SongPosition> & { pattern: number }): SongPosition => ({
  pattern: clamp(Math.round(o.pattern), 0, 255), noteOffset: clamp(Math.round(o.noteOffset ?? 0), -24, 24),
  bpm: o.bpm === null || o.bpm === undefined ? null : clamp(o.bpm, 20, 300), mutes: o.mutes === null || o.mutes === undefined ? null : clamp(Math.round(o.mutes), 0, 0xffff),
  repeat: !!o.repeat,
});
export const samePlayback = (a: SongPosition, b: SongPosition) => a.pattern === b.pattern && a.noteOffset === b.noteOffset && a.bpm === b.bpm && a.mutes === b.mutes;

export function makeSong(o: Partial<Song> = {}): Song {
  const src = (o.positions ?? []).slice(0, SONG_MAX_POSITIONS).map((p) => makePosition(p));
  const positions = src.map((p, i) => (p.repeat && !(i > 0 && samePlayback(p, src[i - 1])) ? { ...p, repeat: false } : p));
  const events = (o.events ?? []).filter((e) => e[0] < positions.length).sort((a, b) => a[0] - b[0] || a[1] - b[1]).slice(0, SONG_MAX_EVENTS);
  return {
    name: (o.name ?? 'SONG').slice(0, SONG_MAX_NAME), bpm: clamp(o.bpm ?? 120, 20, 300), tempoLock: !!o.tempoLock, muteHold: !!o.muteHold,
    nextSong: o.nextSong === null || o.nextSong === undefined || o.nextSong < 0 || o.nextSong >= SONG_COUNT ? null : o.nextSong, positions, events,
  };
}
export const songIsDefault = (s: Song) => !s.positions.length && !s.events.length && s.name === 'SONG' && s.bpm === 120 && !s.tempoLock && !s.muteHold && s.nextSong === null;

export interface SongBlock { index: number; start: number; repeats: number; position: SongPosition }
export function songBlocks(s: Song): SongBlock[] {
  const out: SongBlock[] = [];
  let i = 0;
  while (i < s.positions.length) {
    let n = 1;
    while (i + n < s.positions.length && s.positions[i + n].repeat) n++;
    out.push({ index: out.length, start: i, repeats: n, position: s.positions[i] });
    i += n;
  }
  return out;
}

export function songToJson(s: Song): JsonObj {
  const o: JsonObj = {
    name: s.name, bpm: round4(s.bpm), tempoLock: s.tempoLock, muteHold: s.muteHold, nextSong: s.nextSong, blocks: true,
    positions: s.positions.map((p) => {
      const j: JsonObj = { pattern: p.pattern };
      if (p.noteOffset !== 0) j.noteOffset = p.noteOffset;
      if (p.bpm !== null) j.bpm = round4(p.bpm);
      if (p.mutes !== null) j.mutes = p.mutes;
      if (p.repeat) j.repeat = true;
      return j;
    }),
  };
  if (s.events.length) o.events = s.events.map((e) => e.map((v, i) => (i >= 3 && typeof v === 'number' && !Number.isInteger(v) ? round4(v) : v)) as Json[]);
  return o;
}

export function songFromJson(o: JsonObj): Song {
  const read = (Array.isArray(o.positions) ? o.positions : []).map((p) => {
    const j = isObj(p) ? p : {};
    return makePosition({
      pattern: readInt(j, 'pattern', 0, 0, 255), noteOffset: readInt(j, 'noteOffset', 0, -24, 24), bpm: num(j.bpm) === null ? null : readNum(j, 'bpm', 120, 20, 300),
      mutes: num(j.mutes) === null ? null : readInt(j, 'mutes', 0, 0, 0xffff), repeat: readBool(j, 'repeat', false),
    });
  });
  // songs written before blocks group equal neighbours (Song.groupRepeats)
  const positions = o.blocks === true ? read : read.map((p, i) => ({ ...p, repeat: i > 0 && samePlayback(p, read[i - 1]) }));
  const events: SongEvent[] = [];
  for (const e of Array.isArray(o.events) ? o.events : []) {
    if (!Array.isArray(e) || e.length < 3) continue;
    const pos = num(e[0]), tick = num(e[1]);
    if (pos === null || tick === null || pos < 0 || tick < 0 || typeof e[2] !== 'string' || !SONG_EVENT_TYPES.includes(e[2])) continue;
    events.push([Math.round(pos), Math.round(tick), e[2], ...(e.slice(3).filter((a) => num(a) !== null) as number[])]);
  }
  const nx = num(o.nextSong);
  return makeSong({
    name: readStr(o, 'name', 'SONG'), bpm: readNum(o, 'bpm', 120, 20, 300), tempoLock: readBool(o, 'tempoLock', false), muteHold: readBool(o, 'muteHold', false),
    nextSong: nx === null ? null : Math.round(nx), positions, events,
  });
}

// ---- Project ------------------------------------------------------------------

export const DEFAULT_SETTINGS: JsonObj = {
  metronomeMode: 'rec1', metronomeLevel: 0.5, midiChannel: 1, clockMode: 'auto', midiNoteOut: true,
  touchScaleRange: 2, audioInThru: false, inputGain: 1, masterLevel: 0.8, recordQuantize: true,
};

export interface Project {
  /** 256 slots; null = empty INIT slot. */
  patterns: (Pattern | null)[];
  currentPatternIndex: number;
  /** 8 groups x 16 pads (pattern index or null). */
  patternSets: (number | null)[][];
  /** GlobalSettings JSON (kept as-is; masterLevel/masterTune/tube are used for rendering). */
  settings: JsonObj;
  /** SampleMeta JSON list (audioKey "studio:<path>" = workspace file, see load_sample). */
  samples: Json[];
  recordings: Json[];
  /** 64 slots; null = empty (default) song. */
  songs: (Song | null)[];
  currentSongIndex: number;
  extra?: JsonObj;
}

export class ProjectFormatError extends Error {}

export function makeProject(patterns: (Pattern | null)[] = []): Project {
  return {
    patterns: Array.from({ length: PATTERN_COUNT }, (_, i) => patterns[i] ?? null),
    currentPatternIndex: 0,
    patternSets: Array.from({ length: PATTERN_SET_GROUPS }, () => new Array(16).fill(null)),
    settings: { ...DEFAULT_SETTINGS },
    samples: [],
    recordings: [],
    songs: new Array(SONG_COUNT).fill(null),
    currentSongIndex: 0,
  };
}

/** The pattern at `i`, materialising an INIT pattern for empty slots. */
export const patternAt = (pr: Project, i: number): Pattern => pr.patterns[i] ?? makePattern();

const PROJECT_KEYS = ['app', 'type', 'schemaVersion', 'currentPatternIndex', 'patterns', 'patternSets', 'settings', 'samples', 'recordings', 'currentSongIndex', 'songs'];

export function projectToJson(pr: Project): JsonObj {
  const o: JsonObj = {
    app: 'pulsebox', type: 'project', schemaVersion: SCHEMA_VERSION, currentPatternIndex: pr.currentPatternIndex,
    patterns: pr.patterns.map((p) => (p ? patternToJson(p) : null)),
    patternSets: pr.patternSets as Json[], settings: pr.settings, samples: pr.samples, recordings: pr.recordings,
    currentSongIndex: pr.currentSongIndex,
    songs: pr.songs.map((s) => (s && !songIsDefault(s) ? songToJson(s) : null)),
  };
  if (pr.extra) Object.assign(o, pr.extra);
  return o;
}

export function projectFromJson(raw: unknown): Project {
  if (!isObj(raw)) throw new ProjectFormatError('not a JSON object');
  const v = raw.schemaVersion;
  if (typeof v !== 'number' || !Number.isInteger(v)) throw new ProjectFormatError('missing schemaVersion');
  if (v > SCHEMA_VERSION) throw new ProjectFormatError(`schemaVersion ${v} is newer than supported (${SCHEMA_VERSION})`);
  if (v < 2) throw new ProjectFormatError('schemaVersion 1 files must be opened (and re-saved) in the Pulsebox app first');
  if (raw.type === 'pattern') throw new ProjectFormatError('this is a single-pattern file (type "pattern"), not a project');
  const j = v === 2 ? migrateV2Project(raw) : raw;
  const pats = Array.isArray(j.patterns) ? j.patterns : [];
  if (!pats.length) throw new ProjectFormatError('no patterns');
  const pr = makeProject(pats.slice(0, PATTERN_COUNT).map((p) => (isObj(p) ? patternFromJson(p) : null)));
  pr.currentPatternIndex = readInt(j, 'currentPatternIndex', 0, 0, PATTERN_COUNT - 1);
  const sets = Array.isArray(j.patternSets) ? j.patternSets : [];
  pr.patternSets = Array.from({ length: PATTERN_SET_GROUPS }, (_, g) => Array.from({ length: 16 }, (_, i) => {
    const row = Array.isArray(sets[g]) ? (sets[g] as Json[]) : [];
    const x = num(row[i]);
    return x === null || x < 0 || x >= PATTERN_COUNT ? null : Math.round(x);
  }));
  pr.settings = isObj(j.settings) ? { ...DEFAULT_SETTINGS, ...j.settings } : { ...DEFAULT_SETTINGS };
  pr.samples = Array.isArray(j.samples) ? j.samples : [];
  pr.recordings = Array.isArray(j.recordings) ? j.recordings : [];
  const songs = Array.isArray(j.songs) ? j.songs : [];
  pr.songs = Array.from({ length: SONG_COUNT }, (_, i) => (isObj(songs[i]) ? songFromJson(songs[i] as JsonObj) : null));
  pr.currentSongIndex = readInt(j, 'currentSongIndex', 0, 0, SONG_COUNT - 1);
  const extra = extraKeys(raw, PROJECT_KEYS);
  if (extra) pr.extra = extra;
  return pr;
}

/** `.pulse` file for a single pattern. */
export const patternFileJson = (p: Pattern): JsonObj => ({ app: 'pulsebox', type: 'pattern', schemaVersion: SCHEMA_VERSION, pattern: patternToJson(p) });

/** Reads a pattern object of schema `version` (2 = migrated first). */
export const patternFromVersionedJson = (o: JsonObj, version: number): Pattern => patternFromJson(version < 3 ? migrateV2Pattern(o) : o);

export function patternFromFileJson(raw: unknown): Pattern {
  if (!isObj(raw)) throw new ProjectFormatError('not a JSON object');
  const v = raw.schemaVersion;
  if (typeof v !== 'number') throw new ProjectFormatError('missing schemaVersion');
  if (v > SCHEMA_VERSION) throw new ProjectFormatError(`schemaVersion ${v} is too new`);
  if (raw.type === 'pattern' && isObj(raw.pattern)) {
    if (v < 2) throw new ProjectFormatError('schemaVersion 1 pattern files must be opened in the app first');
    return patternFromVersionedJson(raw.pattern, v);
  }
  if (Array.isArray(raw.patterns)) {
    const pr = projectFromJson(raw);
    return patternAt(pr, pr.currentPatternIndex);
  }
  throw new ProjectFormatError('not a pattern file');
}

export type { PartParamDef };
