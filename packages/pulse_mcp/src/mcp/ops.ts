// Pattern editing operations used by the tools (pure functions on Pattern,
// unit-tested separately).

import { MAX_STEPS, NUM_PARTS, PART_PARAM_BY_NAME, type PartParamName } from '../domain/constants.js';
import { lengthSteps, makeStep, withTie, partParam, setPartParam, type Pattern, type Step, type MfxMotion } from '../domain/model.js';
import { parseGrid, cellsToSteps, type GridCell } from '../domain/grid.js';
import { layoutProgression } from '../domain/chords.js';
import { generateCurve, type CurveShape } from '../domain/motion.js';
import { parseNote, scaleByName } from '../domain/music.js';
import { toEngineValue, type ParamInput } from '../domain/params.js';
import { ToolInputError } from './errors.js';

export interface WriteGridArgs {
  part: number; grid: string; startBar: number; bars?: number; notes?: (string | number | (string | number)[])[];
  gate?: number; velocity?: number; merge?: boolean; extendLength?: boolean; isDrum: boolean;
}

const toNotes = (n: string | number | (string | number)[]) => (Array.isArray(n) ? n.map((x) => parseNote(x)) : String(n).split('+').map((x) => parseNote(/^\d+$/.test(x) ? Number(x) : x)));

/** Writes a grid into a part. Returns a short description of what was written. */
export function writeGrid(p: Pattern, a: WriteGridArgs): { start: number; end: number; hits: number; notes: string[] } {
  const part = p.parts[a.part];
  const cells = parseGrid(a.grid);
  const start = (a.startBar - 1) * 16;
  let region: number;
  if (a.bars) region = a.bars * 16;
  else region = Math.max(lengthSteps(p) - start, Math.ceil(cells.length / 16) * 16);
  if (region <= 0) region = Math.ceil(cells.length / 16) * 16;
  if (start + region > MAX_STEPS) {
    throw new ToolInputError(`grid would end at step ${start + region} but patterns have at most ${MAX_STEPS} steps (${MAX_STEPS / 16} bars)`, 'shorten the grid or start at an earlier bar');
  }
  const tiled: GridCell[] = Array.from({ length: region }, (_, i) => cells[i % cells.length]);
  const defaultNotes = [part.lastNote];
  const steps = cellsToSteps(tiled, {
    defaultNotes, noteSequence: a.notes?.map(toNotes), gate: a.gate, velocity: a.velocity,
  });
  let hits = 0;
  const used = new Set<number>();
  for (let i = 0; i < region; i++) {
    const st = steps[i];
    if (!st) { if (!a.merge) part.steps[start + i] = null; continue; }
    if (tiled[i].kind === 'hit') hits++;
    part.steps[start + i] = st;
    st.notes.forEach((n) => used.add(n));
  }
  // a tie at the region end must not dangle into a step we did not write
  const last = part.steps[start + region - 1];
  if (last?.tie && !part.steps[(start + region) % MAX_STEPS]) part.steps[start + region - 1] = withTie(last, false);
  if (start + region > lengthSteps(p) && a.extendLength !== false) p.lengthBars = Math.ceil((start + region) / 16);
  finishPartEdit(p, a.part, a.isDrum);
  return { start, end: start + region - 1, hits, notes: [...used].sort((x, y) => x - y).map(String) };
}

export interface StepItem { step: number; notes?: (string | number)[]; velocity?: number; gate?: number; tie?: boolean; on?: boolean }

export function writeStepList(p: Pattern, partIdx: number, items: StepItem[], isDrum: boolean, merge = true) {
  const part = p.parts[partIdx];
  if (!merge) part.steps = new Array(MAX_STEPS).fill(null);
  let maxStep = 0;
  for (const it of items) {
    if (!Number.isInteger(it.step) || it.step < 0 || it.step >= MAX_STEPS) throw new ToolInputError(`step ${it.step} out of range 0..${MAX_STEPS - 1} (0-based; bar 2 starts at step 16)`);
    if (it.on === false) { part.steps[it.step] = null; continue; }
    const notes = it.notes && it.notes.length ? it.notes.map((n) => parseNote(n)) : [part.lastNote];
    if (notes.length > 4) throw new ToolInputError(`step ${it.step}: at most 4 notes per step (engine limit)`);
    part.steps[it.step] = makeStep(notes, it.velocity ?? 0.8, it.gate ?? 0.5, it.tie ?? false);
    maxStep = Math.max(maxStep, it.step);
  }
  if (maxStep >= lengthSteps(p)) p.lengthBars = Math.ceil((maxStep + 1) / 16);
  finishPartEdit(p, partIdx, isDrum);
}

/** lastNote follows the written notes; chords on a mono synth part switch it to poly1. */
export function finishPartEdit(p: Pattern, partIdx: number, isDrum: boolean): string[] {
  const part = p.parts[partIdx];
  const notes: string[] = [];
  const on = part.steps.filter(Boolean) as Step[];
  if (on.length && !isDrum) part.lastNote = on[on.length - 1].notes[0] ?? part.lastNote;
  if (!isDrum && on.some((s) => s.notes.length > 1) && partParam(part, 'voiceAssign') < 2) {
    setPartParam(part, 'voiceAssign', 2);
    notes.push(`part ${partIdx} switched to voice "poly1" so chords sound`);
  }
  return notes;
}

export interface ChordArgs {
  part: number; progression: string; baseNote: number; rhythm?: string; velocity?: number; gate?: number;
  startBar: number; bars?: number; voiceLead?: boolean; bassPart?: number; bassBaseNote?: number; bassRhythm?: string; isDrumBass?: boolean;
}

export function writeChords(p: Pattern, a: ChordArgs) {
  const start = (a.startBar - 1) * 16;
  const total = (a.bars ? a.bars * 16 : Math.max(16, lengthSteps(p) - start));
  if (start + total > MAX_STEPS) throw new ToolInputError(`chords would extend beyond ${MAX_STEPS} steps`);
  const spans = layoutProgression(a.progression, { key: p.key, scale: scaleByName(p.scale), totalSteps: total, startStep: start, baseNote: a.baseNote, voiceLead: a.voiceLead });
  const writeSpans = (partIdx: number, notesOf: (i: number) => number[], rhythm: string | undefined) => {
    const part = p.parts[partIdx];
    for (let s = start; s < start + total; s++) part.steps[s] = null;
    const cells = rhythm && rhythm.trim().toLowerCase() !== 'sustain' ? parseGrid(rhythm) : null;
    spans.forEach((sp, si) => {
      const notes = notesOf(si);
      if (!cells) {
        for (let k = 0; k < sp.lengthSteps; k++) {
          const last = k === sp.lengthSteps - 1;
          part.steps[sp.startStep + k] = makeStep(notes, a.velocity ?? 0.8, last ? a.gate ?? 0.9 : 0.9, !last);
        }
        return;
      }
      let prev: Step | null = null;
      for (let k = 0; k < sp.lengthSteps; k++) {
        const abs = sp.startStep + k;
        const c = cells[(abs - start) % cells.length];
        if (c.kind === 'hit') {
          prev = makeStep(notes, a.velocity !== undefined && c.velocity === 0.8 ? a.velocity : c.velocity ?? 0.8, a.gate ?? 0.5, false);
          part.steps[abs] = prev;
        } else if (c.kind === 'tie' && prev && k > 0) {
          part.steps[abs - 1] = withTie(part.steps[abs - 1]!, true);
          prev = makeStep(notes, prev.velocity, a.gate ?? 0.9, false);
          part.steps[abs] = prev;
        } else prev = null;
      }
    });
    if (start + total > lengthSteps(p)) p.lengthBars = Math.ceil((start + total) / 16);
  };
  writeSpans(a.part, (i) => spans[i].notes, a.rhythm);
  const notes = finishPartEdit(p, a.part, false);
  if (a.bassPart !== undefined) {
    const bb = a.bassBaseNote ?? 36;
    writeSpans(a.bassPart, (i) => {
      const c = spans[i].chord;
      const pc = c.bass ?? c.root;
      return [bb + ((pc - (bb % 12) + 12) % 12)];
    }, a.bassRhythm ?? a.rhythm);
    finishPartEdit(p, a.bassPart, !!a.isDrumBass);
  }
  return { spans: spans.map((s) => ({ chord: s.chord.symbol, startStep: s.startStep, lengthSteps: s.lengthSteps, notes: s.notes })), notes };
}

export interface MotionArgs {
  /** part index, 'mfx' (= FX slot 0) or an FX slot index via fxSlot */
  target: number | 'mfx'; fxSlot?: number; param: string; points?: { step: number; value: ParamInput }[];
  curve?: { from: ParamInput; to: ParamInput; shape: CurveShape; start?: number; end?: number; cycles?: number; seed?: number };
  mode?: 'smooth' | 'hold'; replace?: boolean; isDrum: boolean;
}

export function writeMotion(p: Pattern, a: MotionArgs): { lane: string; points: { step: number; value: number }[]; notes: string[] } {
  const notes: string[] = [];
  const L = lengthSteps(p);
  let conv: (v: ParamInput) => number;
  let laneName: string;
  if (a.target === 'mfx') {
    const k = a.param.toLowerCase().replace(/^mfx_?/, '');
    if (!['x', 'y', 'on'].includes(k)) throw new ToolInputError(`MFX motion param must be "x", "y" or "on", got "${a.param}"`);
    laneName = a.fxSlot ? `fx${a.fxSlot + 1}.${k}` : `mfx.${k}`;
    conv = (v) => {
      if (k === 'on') return v === true || v === 'on' || (typeof v === 'number' && v >= 0.5) ? 1 : 0;
      const n = typeof v === 'string' ? (v.endsWith('%') ? Number(v.slice(0, -1)) / 100 : Number(v)) : Number(v);
      if (!Number.isFinite(n)) throw new ToolInputError(`MFX ${k} values are 0..1, got "${v}"`);
      return Math.min(1, Math.max(0, n));
    };
  } else {
    const def = PART_PARAM_BY_NAME[a.param];
    if (!def?.motion) throw new ToolInputError(`"${a.param}" is not motion-capable. Motion params: level, pan, pitch, oscEdit, oscEdit2, cutoff, resonance, egInt, drive, filterType, modType, modDepth, modSpeed, attack, decay, ampEg, mfxSend, fxSelect, ifxOn, ifxEdit, roll`);
    laneName = a.param;
    conv = (v) => toEngineValue(a.param as PartParamName, v, a.isDrum);
  }
  let pts: { step: number; value: number }[] = [];
  if (a.points) pts = a.points.map((x) => ({ step: x.step, value: conv(x.value) }));
  if (a.curve) {
    const c = a.curve;
    pts = pts.concat(generateCurve({ from: conv(c.from), to: conv(c.to), shape: c.shape, start: c.start ?? 0, end: c.end ?? L - 1, cycles: c.cycles, seed: c.seed }));
  }
  if (!pts.length) throw new ToolInputError('give "points" or a "curve"');
  for (const x of pts) if (!Number.isInteger(x.step) || x.step < 0 || x.step >= MAX_STEPS) throw new ToolInputError(`motion step ${x.step} out of range 0..${MAX_STEPS - 1}`);
  if (a.target === 'mfx') {
    const k = laneName.split('.')[1] as 'x' | 'y' | 'on';
    const slot = a.fxSlot ?? 0;
    if (slot >= p.fx.length) throw new ToolInputError(`FX slot ${slot + 1} does not exist (pattern has ${p.fx.length})`, 'add slots with set_fx_slots');
    const m: MfxMotion = p.fx[slot].motion;
    if (a.replace !== false) for (let s = 0; s < MAX_STEPS; s++) { if (k === 'on') m.on[s] = null; else m[k][s] = null; }
    for (const x of pts) { if (k === 'on') m.on[x.step] = x.value >= 0.5; else m[k][x.step] = x.value; }
    if (slot === 0 && k !== 'on' && !m.on.some((v) => v !== null) && !p.fx[0].on) {
      m.on[0] = true;
      notes.push('MFX was not switched on in this pattern: added "on" at step 0 (the master effect only sounds while on)');
    }
  } else {
    const part = p.parts[a.target];
    const lane = a.replace === false && part.motion[laneName as PartParamName] ? [...part.motion[laneName as PartParamName]!] : new Array(MAX_STEPS).fill(null);
    for (const x of pts) lane[x.step] = x.value;
    part.motion[laneName as PartParamName] = lane;
    const want = a.mode === 'hold' ? 2 : a.mode === 'smooth' ? 1 : partParam(part, 'motionSeq') || 1;
    if (partParam(part, 'motionSeq') !== want) { setPartParam(part, 'motionSeq', want); notes.push(`motion sequence of part ${a.target} set to ${want === 2 ? 'trigger hold' : 'smooth'}`); }
  }
  return { lane: laneName, points: pts.map((x) => ({ step: x.step, value: Math.round(x.value * 10000) / 10000 })), notes };
}

/** Constant master-FX state via MFX motion at step 0 (pattern data, plays back everywhere). */
export function setMfxConstant(p: Pattern, on: boolean | undefined, x?: number, y?: number) {
  const m = p.fx[0].motion;
  if (on === false) {
    for (let s = 0; s < MAX_STEPS; s++) { m.on[s] = null; m.x[s] = null; m.y[s] = null; }
    return;
  }
  if (on === true || x !== undefined || y !== undefined) {
    m.on[0] = true;
    if (x !== undefined) m.x[0] = Math.min(1, Math.max(0, x));
    else if (m.x[0] === null) m.x[0] = 0.5;
    if (y !== undefined) m.y[0] = Math.min(1, Math.max(0, y));
    else if (m.y[0] === null) m.y[0] = 0.5;
  }
}

export const allParts = () => Array.from({ length: NUM_PARTS }, (_, i) => i);
