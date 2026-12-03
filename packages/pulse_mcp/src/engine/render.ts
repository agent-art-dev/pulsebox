// Pushes patterns to the engine exactly like the app (GroovePattern.pushTo /
// SongArranger.pushPosition, schema v3: clear, pattern-scoped globals, all 41
// params of all 16 parts, ON steps, motion, accent tracks, FX slots) and
// renders offline: single patterns (loops + tail) and whole songs in ONE
// continuous engine pass (position k+1 pushed to PENDING while k plays and
// committed at the loop end, as ExportController.buildSongJob does).

import {
  GLOBAL_BY_NAME, GLOBAL_PARAMS, MAX_STEPS, PART_PARAMS, TABLE_PART_PARAMS, FX_PARAM, EV, OUT_EV, ACCENT_PART_DRUM, ACCENT_PART_SYNTH,
  OSC_CAT_SAMPLE, OSC_CAT_AUDIO_IN, beatByName, isDrumCategory, arpScaleMask, packStepFlags, STEP_CONDITIONS, type TableKey,
} from '../domain/constants.js';
import {
  engineGate, lengthSteps, loopSecondsAt, loopTicks, mfxHasDataAt, accentEngineLevel, clampFxInput, legacyChainValue, partParam, patternAt,
  makeAccentTrack, type Pattern, type Part, type Project, type Song, type SongEvent, type Json,
} from '../domain/model.js';
import { resolveRef, type EngineTables } from '../domain/tables.js';
import { Engine } from './wasm.js';

type JsonObj = { [k: string]: Json };

/** As the app's TableResolver.resolvePattern: indices from stored names. Returns a copy. */
export function resolvePatternTables(p: Pattern, tables: EngineTables): Pattern {
  const parts = p.parts.map((part) => {
    const params = [...part.params];
    const tableNames = { ...part.tableNames };
    for (const d of TABLE_PART_PARAMS) {
      const [i, n] = resolveRef(tables, d.table, Math.round(params[d.id]), tableNames[d.name] ?? '');
      params[d.id] = i;
      if (n) tableNames[d.name] = n;
    }
    return { ...part, params, tableNames };
  });
  const fx = p.fx.map((f) => {
    const [i, n] = resolveRef(tables, 'mfx', f.type, f.typeName);
    return { ...f, type: i, typeName: n || f.typeName };
  });
  const out: Pattern = { ...p, parts, fx, tableNames: { ...p.tableNames } };
  for (const [key, field] of [['groove', 'grooveType'], ['arp', 'arpType']] as [TableKey, 'grooveType' | 'arpType'][]) {
    const [i, n] = resolveRef(tables, key, out[field], out.tableNames[key] ?? '');
    out[field] = i;
    if (n) out.tableNames[key] = n;
  }
  return out;
}

export function globalValue(p: Pattern, name: string): number {
  switch (name) {
    case 'bpm': return p.bpm;
    case 'swing': return p.swing;
    case 'length': return lengthSteps(p);
    case 'beat': return beatByName(p.beat).value;
    case 'patternLevel': return p.level;
    case 'grooveType': return p.grooveType;
    case 'grooveDepth': return p.grooveDepth;
    case 'mfxType': return p.fx[0].type;
    case 'lastStep': return p.lastStep;
    case 'rollType': return p.rollType;
    case 'fxChain': return Math.max(0, legacyChainValue(p.fx.map((f) => f.input)));
    case 'fxSlotCount': return p.fx.length;
    case 'arpScaleMask': return arpScaleMask(p.arpScale);
    case 'arpSpan': return p.arpSpan;
    default: return GLOBAL_BY_NAME[name].def;
  }
}

export function pushPart(eng: Engine, part: Part, i: number, mute?: boolean) {
  for (const d of PART_PARAMS) {
    const v = d.name === 'mute' && mute !== undefined ? (mute ? 1 : 0) : d.name === 'baseNote' ? part.lastNote : part.params[d.id];
    eng.cmd('pe_set_part_param', i, d.id, v);
  }
  part.steps.forEach((s, k) => {
    if (!s) return;
    const n = [...s.notes, -1, -1, -1, -1];
    const flags = packStepFlags(s.chance ?? 100, s.cond ? Math.max(0, (STEP_CONDITIONS as readonly string[]).indexOf(s.cond)) : 0, s.micro ?? 0);
    eng.cmd('pe_set_step', i, k, flags, n[0], n[1], n[2], n[3], s.velocity, engineGate(s));
  });
  for (const [name, lane] of Object.entries(part.motion)) {
    const id = PART_PARAMS.find((d) => d.name === name)!.id;
    lane!.forEach((v, k) => { if (v !== null) eng.cmd('pe_set_motion', i, id, k, v); });
  }
}

export interface PushOverrides { mutes?: boolean[]; bpm?: number }

/** GroovePattern.pushTo: the whole pattern into the current edit target. */
export function pushPattern(eng: Engine, p: Pattern, ov: PushOverrides = {}) {
  eng.cmd('pe_clear_pattern');
  for (const g of GLOBAL_PARAMS) {
    if (!g.pattern || g.name === 'mfxType') continue; // slot 0 type goes via pe_set_fx_param
    eng.cmd('pe_set_global_param', g.id, g.name === 'bpm' && ov.bpm !== undefined ? Math.min(300, Math.max(20, ov.bpm)) : globalValue(p, g.name));
  }
  p.parts.forEach((part, i) => pushPart(eng, part, i, ov.mutes?.[i]));
  for (const [track, slot] of [[p.accentDrum, ACCENT_PART_DRUM], [p.accentSynth, ACCENT_PART_SYNTH]] as const) {
    eng.cmd('pe_set_part_param', slot, PART_PARAMS.find((d) => d.name === 'level')!.id, accentEngineLevel(track));
    if (!track.steps.includes(true)) continue;
    track.steps.forEach((on, s) => { if (on) eng.cmd('pe_set_step', slot, s, 1, -1, -1, -1, -1, 1, 0.5); });
    track.levelMotion.forEach((v, s) => { if (v !== null) eng.cmd('pe_set_motion', slot, 1, s, v); });
  }
  p.fx.forEach((f, s) => {
    eng.cmd('pe_set_fx_param', s, FX_PARAM.type, f.type);
    eng.cmd('pe_set_fx_param', s, FX_PARAM.p1, f.p1);
    eng.cmd('pe_set_fx_param', s, FX_PARAM.p2, f.p2);
    eng.cmd('pe_set_fx_param', s, FX_PARAM.input, clampFxInput(s, f.input));
    for (let st = 0; st < MAX_STEPS; st++) {
      if (!mfxHasDataAt(f.motion, st)) continue;
      const on = f.motion.on[st];
      eng.cmd('pe_set_fx_motion', s, st, on === null ? -1 : on ? 1 : 0, f.motion.x[st] ?? NaN, f.motion.y[st] ?? NaN);
    }
  });
}

/** Song event -> timed event (SongEvent.pushTo). */
export function pushSongEvent(eng: Engine, e: SongEvent) {
  const [, tick, type, ...a] = e;
  const arg = (i: number, d = 0) => (i < a.length ? a[i] : d);
  switch (type) {
    case 'pad': case 'note':
      if (arg(2) > 0) eng.cmd('pe_add_timed_event', tick, EV.noteOn, Math.round(arg(0)), Math.round(arg(1)), arg(2), 0);
      else eng.cmd('pe_add_timed_event', tick, EV.noteOff, Math.round(arg(0)), Math.round(arg(1)), 0, 0);
      break;
    case 'ribbon': eng.cmd('pe_add_timed_event', tick, EV.ribbon, Math.round(arg(0)), arg(1) !== 0 ? 1 : 0, arg(2), arg(3)); break;
    case 'param': eng.cmd('pe_add_timed_event', tick, EV.partParam, Math.round(arg(0)), Math.round(arg(1)), arg(2), 0); break;
    case 'fxParam': eng.cmd('pe_add_timed_event', tick, EV.fxParam, Math.round(arg(0)), Math.round(arg(1)), arg(2), 0); break;
    case 'mute': eng.cmd('pe_add_timed_event', tick, EV.mute, Math.round(arg(0)), 0, arg(1) !== 0 ? 1 : 0, 0); break;
    case 'tempo': eng.cmd('pe_add_timed_event', tick, EV.globalParam, 0, GLOBAL_BY_NAME.bpm.id, Math.min(300, Math.max(20, arg(0, 120))), 0); break;
    case 'rollHold': eng.cmd('pe_add_timed_event', tick, EV.rollHold, Math.round(arg(0)), 0, arg(1) !== 0 ? 1 : 0, 0); break;
    case 'bend': eng.cmd('pe_add_timed_event', tick, EV.pitchBend, Math.round(arg(0)), 0, Math.min(12, Math.max(-12, arg(1))), 0); break;
  }
}

/** Tick-0 events of a song position: transpose and FX ON states (SongArranger.pushEvents). */
function pushPositionEvents(eng: Engine, p: Pattern, noteOffset: number, events: SongEvent[]) {
  eng.cmd('pe_add_timed_event', 0, EV.globalParam, 0, GLOBAL_BY_NAME.transpose.id, Math.min(24, Math.max(-24, noteOffset)), 0);
  p.fx.forEach((f, s) => {
    if (s === 0 && !f.on) return;
    eng.cmd('pe_add_timed_event', 0, EV.fxParam, s, FX_PARAM.on, f.on ? 1 : 0, 0);
  });
  const ticks = loopTicks(p);
  for (const e of events) if (e[1] < ticks) pushSongEvent(eng, e);
}

// ---- render setup ------------------------------------------------------------------------

/** Decoded user sample for a slot (headless renders load it into the engine). */
export interface LoadedSample { slot: number; data: Float32Array; channels: number; sampleRate: number; start?: number; end?: number; loopStart?: number; rootNote?: number }

export interface RenderEnv {
  sampleRate?: number;
  /** GlobalSettings JSON: masterLevel, masterTune, tubeOn, tubeGain */
  settings?: JsonObj;
  masterLevel?: number;
  samples?: LoadedSample[];
}

export interface PartFilter {
  /** parts to mute for this render only (solo/mute auditions, stems) */
  mute?: number[];
  solo?: number[];
  /** route every part dry (MFX send off): stems without the master-FX return */
  sendsOff?: boolean;
}

const MUTE_ID = PART_PARAMS.find((d) => d.name === 'mute')!.id;
const SEND_ID = PART_PARAMS.find((d) => d.name === 'mfxSend')!.id;
const OSC_ID = PART_PARAMS.find((d) => d.name === 'oscType')!.id;

/** Applies render-only mute/solo/dry overrides to a (resolved) pattern copy. */
export function applyPartFilter(p: Pattern, f: PartFilter): Pattern {
  if (!f.solo?.length && !f.mute?.length && !f.sendsOff) return p;
  const parts = p.parts.map((part, i) => {
    const muted = (f.solo?.length && !f.solo.includes(i)) || f.mute?.includes(i);
    if (!muted && !f.sendsOff) return part;
    const params = [...part.params];
    if (muted) params[MUTE_ID] = 1;
    let motion = part.motion;
    if (f.sendsOff) { params[SEND_ID] = 0; const { mfxSend: _m, ...rest } = part.motion; void _m; motion = rest; }
    return { ...part, params, motion };
  });
  return { ...p, parts };
}

const usesRom = (p: Pattern, tables: EngineTables) => p.parts.some((pt) => {
  const e = tables.osc[Math.round(pt.params[OSC_ID])];
  return !!e && (e.category === 11 || /\bROM\b/i.test(e.name)) && pt.steps.some(Boolean);
});

function makeEngine(env: RenderEnv, patterns: Pattern[], tables: EngineTables): Engine {
  const sr = env.sampleRate ?? 48000;
  const eng = new Engine(sr);
  const s = env.settings ?? {};
  const n = (k: string, d: number) => (typeof s[k] === 'number' ? (s[k] as number) : d);
  eng.cmd('pe_set_edit_target', 0);
  eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.masterLevel.id, env.masterLevel ?? n('masterLevel', 0.8));
  eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.metronome.id, 0);
  eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.masterTune.id, n('masterTune', 0));
  eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.tubeOn.id, s.tubeOn === true ? 1 : 0);
  eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.tubeGain.id, n('tubeGain', 0.3));
  if (patterns.some((p) => usesRom(p, tables))) eng.loadRom();
  for (const smp of env.samples ?? []) eng.loadSample(smp.slot, smp.data, smp.channels, smp.sampleRate, smp);
  eng.drain();
  return eng;
}

/** Used parts with a sample oscillator whose slot is not loaded, or an audio-in oscillator (silent headless). */
export function silentParts(p: Pattern, tables: EngineTables, loadedSlots: Set<number>): number[] {
  return p.parts
    .map((part, i) => ({ i, cat: tables.osc[Math.round(part.params[OSC_ID])]?.category ?? 0, used: part.steps.some((s) => s), slot: Math.round(partParam(part, 'sampleSlot')) }))
    .filter((x) => x.used && ((x.cat === OSC_CAT_SAMPLE && !loadedSlots.has(x.slot)) || x.cat === OSC_CAT_AUDIO_IN))
    .map((x) => x.i);
}

// ---- pattern render ------------------------------------------------------------------------

export interface RenderOptions extends RenderEnv, PartFilter {
  loops: number;
  tailSeconds: number;
  /** live MFX touch-pad state (FX slot 0, performance): on + X/Y; pattern FX motion overrides */
  mfx?: { on: boolean; x?: number; y?: number };
}

export interface RenderResult {
  audio: Float32Array; // interleaved stereo
  sampleRate: number;
  frames: number;
  loopFrames: number;
  stepFrames: number;
  barFrames: number;
  /** used parts that are silent headless (sample slot not loaded / audio in) */
  silentSampleParts: number[];
  resolved: Pattern;
}

/** Renders `loops` loops of the pattern (+ tail) offline on a fresh engine. */
export function renderPattern(pattern: Pattern, tables: EngineTables, o: RenderOptions): RenderResult {
  const sr = o.sampleRate ?? 48000;
  const resolved = resolvePatternTables(pattern, tables);
  const p = applyPartFilter(resolved, o);
  const eng = makeEngine(o, [p], tables);
  try {
    pushPattern(eng, p);
    p.fx.forEach((f, s) => { if (s > 0) eng.cmd('pe_set_fx_param', s, FX_PARAM.on, f.on ? 1 : 0); });
    if (o.mfx) {
      eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.mfxX.id, o.mfx.x ?? 0.5);
      eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.mfxY.id, o.mfx.y ?? 0.5);
      eng.cmd('pe_set_global_param', GLOBAL_BY_NAME.mfxOn.id, o.mfx.on ? 1 : 0);
    } else if (p.fx[0].on) eng.cmd('pe_set_fx_param', 0, FX_PARAM.on, 1);
    eng.drain();
    eng.cmd('pe_play');
    const loopFrames = Math.round(loopSecondsAt(p, p.bpm) * sr);
    const playFrames = loopFrames * o.loops;
    const tailFrames = Math.round(o.tailSeconds * sr);
    const audio = new Float32Array((playFrames + tailFrames) * 2);
    eng.renderInto(audio, 0, playFrames);
    eng.cmd('pe_stop');
    if (tailFrames > 0) eng.renderInto(audio, playFrames, tailFrames);
    const stepFrames = loopFrames / (p.lengthBars * p.lastStep);
    const loaded = new Set((o.samples ?? []).map((s) => s.slot));
    return { audio, sampleRate: sr, frames: audio.length / 2, loopFrames, stepFrames, barFrames: stepFrames * p.lastStep, silentSampleParts: silentParts(p, tables, loaded), resolved };
  } finally {
    eng.destroy();
  }
}

// ---- song render ------------------------------------------------------------------------------

export interface SongRenderOptions extends RenderEnv, PartFilter {
  tailSeconds: number;
  /** exact output length (frames); stems use the mix's length */
  totalFrames?: number;
}

export interface SongRenderResult {
  audio: Float32Array;
  sampleRate: number;
  frames: number;
  /** start frame of every position + the end frame (= start of the tail) */
  positionFrames: number[];
  endFrame: number;
  /** resolved pattern per position (for analysis / stems) */
  patterns: Pattern[];
  silentParts: number[];
}

/** Base tempo of a position (SongArranger.baseBpm, no global lock). */
export const positionBpm = (song: Song, k: number, p: Pattern) => (song.tempoLock ? song.bpm : song.positions[k].bpm ?? p.bpm);

/** Estimated seconds of each position (no tempo events) and the total. */
export function songTimeline(song: Song, patternOf: (k: number) => Pattern) {
  const starts = [0];
  for (let k = 0; k < song.positions.length; k++) {
    const p = patternOf(k);
    starts.push(starts[k] + loopSecondsAt(p, positionBpm(song, k, p)));
  }
  return starts;
}

/**
 * Renders a whole song in one engine pass: position 0 is pushed to ACTIVE and
 * played; when position k starts (LOOP_START event) position k+1 is pushed to
 * PENDING and committed at the loop end. After the last position the last
 * pattern without steps follows, so voices and FX tails ring for tailSeconds.
 */
export function renderSong(project: Project, song: Song, tables: EngineTables, o: SongRenderOptions): SongRenderResult {
  const sr = o.sampleRate ?? 48000;
  if (!song.positions.length) throw new Error('song has no positions');
  const cache = new Map<number, Pattern>();
  const resolvedAt = (idx: number) => {
    let p = cache.get(idx);
    if (!p) { p = resolvePatternTables(patternAt(project, idx), tables); cache.set(idx, p); }
    return p;
  };
  const n = song.positions.length;
  const prepared = song.positions.map((pos, k) => {
    const base = resolvedAt(pos.pattern);
    // position mute mask (else the pattern's stored mutes), then the render filter on top
    const mutes = base.parts.map((pt, i) => (pos.mutes !== null ? ((pos.mutes >> i) & 1) === 1 : partParam(pt, 'mute') >= 0.5));
    const p = applyPartFilter({ ...base, parts: base.parts.map((pt, i) => ({ ...pt, params: pt.params.map((v, id) => (id === MUTE_ID ? (mutes[i] ? 1 : 0) : v)) })) }, o);
    return { p, bpm: positionBpm(song, k, base), events: song.events.filter((e) => e[0] === k) };
  });
  const tailPattern: Pattern = {
    ...prepared[n - 1].p,
    parts: prepared[n - 1].p.parts.map((pt) => ({ ...pt, steps: new Array(MAX_STEPS).fill(null) })),
    accentDrum: makeAccentTrack(), accentSynth: makeAccentTrack(),
  };
  const push = (k: number) => {
    if (k < n) {
      const x = prepared[k];
      pushPattern(eng, x.p, { bpm: x.bpm });
      eng.cmd('pe_clear_timed_events');
      pushPositionEvents(eng, x.p, song.positions[k].noteOffset, x.events);
    } else {
      pushPattern(eng, tailPattern, { bpm: prepared[n - 1].bpm });
      eng.cmd('pe_clear_timed_events');
      pushPositionEvents(eng, tailPattern, song.positions[n - 1].noteOffset, []);
    }
  };
  const eng = makeEngine(o, prepared.map((x) => x.p), tables);
  try {
    push(0);
    eng.drain();
    eng.pollEvents();
    const base = eng.framesRendered();
    eng.cmd('pe_play');
    const starts = songTimeline(song, (k) => prepared[k].p).map((s, k) => (k < n ? s : s));
    const tailFrames = Math.round(o.tailSeconds * sr);
    const est = Math.round(starts[n] * sr) + tailFrames + sr;
    let cap = Math.max(o.totalFrames ?? 0, est);
    let audio = new Float32Array(cap * 2);
    const positionFrames: number[] = [];
    let total = o.totalFrames ?? -1;
    let done = 0;
    const CH = 1024;
    while (total < 0 || done < total) {
      const want = total < 0 ? CH : Math.min(CH, total - done);
      if (done + want > cap) {
        cap = Math.max(cap * 2, done + want);
        const grown = new Float32Array(cap * 2);
        grown.set(audio);
        audio = grown;
      }
      eng.renderInto(audio, done, want);
      done += want;
      for (const ev of eng.pollEvents()) {
        if (ev.type !== OUT_EV.loopStart) continue;
        const k = positionFrames.length;
        positionFrames.push(ev.frame - base);
        if (k < n) {
          eng.cmd('pe_set_edit_target', 1);
          push(k + 1);
          eng.cmd('pe_set_edit_target', 0);
          eng.cmd('pe_commit_pending', 1);
        } else if (total < 0) {
          total = positionFrames[n] + tailFrames;
        }
      }
      if (total < 0 && done > est * 4 + sr * 60) throw new Error('song render did not reach the song end (engine loop events missing)');
    }
    const endFrame = positionFrames[n] ?? Math.round(starts[n] * sr);
    const loaded = new Set((o.samples ?? []).map((s) => s.slot));
    const silent = [...new Set(prepared.flatMap((x) => silentParts(x.p, tables, loaded)))].sort((a, b) => a - b);
    return {
      audio: audio.subarray(0, total * 2), sampleRate: sr, frames: total, positionFrames: positionFrames.slice(0, n + 1), endFrame,
      patterns: prepared.map((x) => x.p), silentParts: silent,
    };
  } finally {
    eng.destroy();
  }
}

export const isDrumPart = (part: Part, tables: EngineTables) => {
  const e = tables.osc[Math.round(part.params[OSC_ID])];
  return e ? isDrumCategory(e.category) : /kick|snare|hat|clap|tom|rim|perc|cymbal|shaker|crash|ride/i.test(part.tableNames.oscType ?? '');
};
