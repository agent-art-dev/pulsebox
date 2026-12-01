// Compact, agent-readable pattern rendering (get_pattern), part references,
// and musical analysis (analyze_pattern).

import { PART_PARAM_BY_NAME, BEATS, MAX_STEPS, isDrumCategory, type PartParamName } from './constants.js';
import { lengthSteps, mfxMotionEmpty, partParam, type Part, type Pattern, type MfxMotion } from './model.js';
import { noteName, PITCH_CLASS_NAMES, scaleByName, inScale, CHORD_SETS } from './music.js';
import { stepsToCharGrid, stepsToTokenGrid } from './grid.js';
import { formatParam } from './params.js';
import type { EngineTables } from './tables.js';

export class PartRefError extends Error {}

const ROLE_ALIASES: Record<string, string[]> = {
  kick: ['kick', 'bd', 'bassdrum'], snare: ['snare', 'sd'], clap: ['clap', 'cp'], 'c.hat': ['hat', 'hh', 'hihat', 'closedhat', 'chh', 'ch', 'chat'],
  'o.hat': ['openhat', 'ohh', 'oh', 'ohat'], tom: ['tom'], perc: ['perc', 'percussion', 'cowbell'], cymbal: ['cymbal', 'crash', 'ride'],
  rim: ['rim', 'rimshot'], shaker: ['shaker'], bass: ['bass', 'bassline', 'sub'], lead: ['lead', 'melody'], pad: ['pad'],
  chord: ['chord', 'chords', 'keys', 'stab', 'stabs'], pluck: ['pluck', 'arp'], fx: ['fx', 'sfx', 'noise', 'riser'],
};
const DEFAULT_ROLE_INDEX: Record<string, number> = { kick: 0, snare: 1, clap: 2, 'c.hat': 3, 'o.hat': 4, tom: 5, perc: 6, cymbal: 7, rim: 8, shaker: 9, bass: 10, lead: 11, pad: 12, chord: 13, pluck: 14, fx: 15 };

/** Resolves a part reference: index 0..15, "#3", or a part name / role ("kick", "bass", "hats"). */
export function resolvePart(p: Pattern, ref: number | string): number {
  if (typeof ref === 'number') {
    if (Number.isInteger(ref) && ref >= 0 && ref < 16) return ref;
    throw new PartRefError(`part index ${ref} out of range 0..15`);
  }
  const s = ref.trim();
  if (/^#?\d+$/.test(s)) return resolvePart(p, Number(s.replace('#', '')));
  const k = s.toLowerCase().replace(/[^a-z0-9.]/g, '');
  const kc = k.replace(/\./g, '');
  let i = p.parts.findIndex((pt) => pt.name.toLowerCase().replace(/[^a-z0-9]/g, '') === kc);
  if (i >= 0) return i;
  const kk = kc.replace(/s$/, '');
  for (const [role, aliases] of Object.entries(ROLE_ALIASES)) {
    if (aliases.includes(kc) || aliases.includes(kk)) {
      i = p.parts.findIndex((pt) => pt.name.toLowerCase() === role);
      return i >= 0 ? i : DEFAULT_ROLE_INDEX[role];
    }
  }
  i = p.parts.findIndex((pt) => pt.name.toLowerCase().replace(/[^a-z0-9]/g, '').startsWith(kc) && kc.length >= 2);
  if (i >= 0) return i;
  throw new PartRefError(`unknown part "${ref}". Use 0..15 or a part name: ${p.parts.map((pt, j) => `${j}=${pt.name}`).join(', ')}`);
}

const tblName = (part: Part, tables: EngineTables, param: PartParamName) => {
  const d = PART_PARAM_BY_NAME[param];
  return tables[d.table!][Math.round(part.params[d.id])]?.name ?? part.tableNames[param] ?? '?';
};

export function isDrum(part: Part, tables: EngineTables): boolean {
  const e = tables.osc[Math.round(partParam(part, 'oscType'))];
  return e ? isDrumCategory(e.category) : false;
}

export function soundSummary(part: Part, tables: EngineTables): string {
  const osc = tblName(part, tables, 'oscType');
  const drum = isDrum(part, tables);
  const bits = [osc];
  const filter = tblName(part, tables, 'filterType');
  if (filter && !/^off$/i.test(filter)) bits.push(`${filter} ${formatParam('cutoff', partParam(part, 'cutoff'))} res ${partParam(part, 'resonance').toFixed(2)}${partParam(part, 'egInt') ? ` eg ${partParam(part, 'egInt').toFixed(2)}` : ''}`);
  const mod = tblName(part, tables, 'modType');
  if (mod && !/^off$/i.test(mod) && partParam(part, 'modDepth') !== 0) bits.push(`${mod} d${partParam(part, 'modDepth').toFixed(2)}`);
  if (partParam(part, 'ifxOn') >= 0.5) bits.push(`IFX ${tblName(part, tables, 'ifxType')} ${partParam(part, 'ifxEdit').toFixed(2)}`);
  bits.push(`lvl ${formatParam('level', partParam(part, 'level'))}`);
  if (Math.abs(partParam(part, 'pan')) > 0.005) bits.push(`pan ${formatParam('pan', partParam(part, 'pan'))}`);
  if (partParam(part, 'pitch')) bits.push(`pitch ${formatParam('pitch', partParam(part, 'pitch'))}`);
  if (partParam(part, 'attack') > 0.01) bits.push(`atk ${formatParam('attack', partParam(part, 'attack'))}`);
  bits.push(`dec ${formatParam('decay', partParam(part, 'decay'), drum)}`);
  if (!drum) bits.push(formatParam('voiceAssign', partParam(part, 'voiceAssign')));
  if (partParam(part, 'mfxSend') >= 0.5) bits.push(`→FX${Math.round(partParam(part, 'fxSelect')) + 1}`);
  if (partParam(part, 'sampleSlot') >= 0 && (tables.osc[Math.round(partParam(part, 'oscType'))]?.category === 9)) bits.push(`sample slot ${Math.round(partParam(part, 'sampleSlot'))}`);
  if (partParam(part, 'mute') >= 0.5) bits.push('MUTED');
  return bits.join(' · ');
}

export function patternHeader(p: Pattern, index: number, tables: EngineTables): string {
  const beat = BEATS.find((b) => b.name === p.beat)?.label ?? p.beat;
  const mfx = tables.mfx[p.fx[0].type]?.name ?? p.fx[0].typeName;
  const groove = tables.groove[p.grooveType]?.name ?? p.tableNames.groove;
  const mfxState = p.fx[0].on ? 'on' : mfxMotionEmpty(p.fx[0].motion) ? 'off unless touched' : describeMfxMotion(p.fx[0].motion);
  const others = p.fx.slice(1).map((f, i) => `FX${i + 2} ${tables.mfx[f.type]?.name ?? f.typeName}${f.on ? '' : ' (off)'}${f.input >= 0 ? ` ←FX${f.input + 1}` : ''}`);
  return `#${index} "${p.name}" · ${Math.round(p.bpm * 100) / 100} BPM · ${p.lengthBars} bar${p.lengthBars > 1 ? 's' : ''} (${lengthSteps(p)} steps of ${beat}${p.lastStep !== 16 ? `, last step ${p.lastStep}` : ''}) · swing ${p.swing} · key ${PITCH_CLASS_NAMES[p.key]} ${p.scale} · groove ${groove}${p.grooveType ? ` ${p.grooveDepth}` : ''} · level ${p.level} · FX1/MFX ${mfx} (${mfxState})${others.length ? ` · ${others.join(' · ')}` : ''}`;
}

function describeMfxMotion(m: MfxMotion): string {
  const pts: string[] = [];
  for (let s = 0; s < MAX_STEPS; s++) {
    const on = m.on[s], x = m.x[s], y = m.y[s];
    if (on === null && x === null && y === null) continue;
    pts.push(`${s}:${on === null ? '' : on ? 'on' : 'off'}${x !== null ? ` x${x.toFixed(2)}` : ''}${y !== null ? ` y${y.toFixed(2)}` : ''}`);
  }
  return pts.length > 6 ? `motion ${pts.slice(0, 6).join(', ')} … (${pts.length} pts)` : `motion ${pts.join(', ')}`;
}

export function partGrid(part: Part, p: Pattern, tables: EngineTables): string {
  const steps = part.steps.slice(0, lengthSteps(p));
  return isDrum(part, tables) ? stepsToCharGrid(steps) : stepsToTokenGrid(steps, part.lastNote);
}

export function motionSummary(part: Part, maxPts = 8): string[] {
  const out: string[] = [];
  for (const [k, lane] of Object.entries(part.motion)) {
    const pts = lane!.map((v, i) => (v === null ? null : `${i}:${Math.round(v * 100) / 100}`)).filter(Boolean) as string[];
    out.push(`${k} ${pts.length > maxPts ? pts.slice(0, maxPts).join(' ') + ` … (${pts.length} pts)` : pts.join(' ')}`);
  }
  return out;
}

export function renderPatternText(p: Pattern, index: number, tables: EngineTables, opts: { parts?: number[]; showAll?: boolean } = {}): string {
  const lines = [patternHeader(p, index, tables)];
  lines.push('Grid: drums X=loud x=normal o=soft .=off -=tie |=bar; melodic tokens = notes (MIDI 60 = C4), ^ loud, _ soft.');
  const show = p.parts.map((_, i) => i).filter((i) => (opts.parts ? opts.parts.includes(i) : opts.showAll || p.parts[i].steps.some(Boolean) || Object.keys(p.parts[i].motion).length));
  const empty: string[] = [];
  p.parts.forEach((pt, i) => { if (!show.includes(i)) empty.push(`${i}=${pt.name}`); });
  for (const i of show) {
    const part = p.parts[i];
    lines.push(`[${i}] ${part.name} — ${soundSummary(part, tables)}`);
    lines.push(`    ${partGrid(part, p, tables)}`);
    const ms = motionSummary(part);
    if (ms.length) lines.push(`    motion (${formatParam('motionSeq', partParam(part, 'motionSeq'))}): ${ms.join(' | ')}`);
  }
  if (empty.length) lines.push(`Unused parts (no steps): ${empty.join(', ')}`);
  return lines.join('\n');
}

// ---- analyze_pattern ---------------------------------------------------------------

export interface PartAnalysis {
  part: number; name: string; drum: boolean; hits: number; densityPct: number; notesUsed: string[];
  range?: { low: string; high: string; semitones: number }; outOfScale: { step: number; note: string }[]; chordSteps: number;
  issues: string[];
}

export function analyzePatternMusic(p: Pattern, tables: EngineTables) {
  const L = lengthSteps(p);
  const scale = scaleByName(p.scale);
  const parts: PartAnalysis[] = [];
  const issues: string[] = [];
  p.parts.forEach((part, i) => {
    const steps = part.steps.slice(0, L);
    const hits = steps.filter((s, k) => s && !(k > 0 && steps[k - 1]?.tie)).length;
    if (!hits) return;
    const drum = isDrum(part, tables);
    const a: PartAnalysis = { part: i, name: part.name, drum, hits, densityPct: Math.round((100 * hits) / L), notesUsed: [], outOfScale: [], chordSteps: 0, issues: [] };
    if (!drum) {
      const all = steps.flatMap((s) => s?.notes ?? []);
      a.notesUsed = [...new Set(all)].sort((x, y) => x - y).map(noteName);
      if (all.length) {
        const lo = Math.min(...all), hi = Math.max(...all);
        a.range = { low: noteName(lo), high: noteName(hi), semitones: hi - lo };
        if (/bass/i.test(part.name) && hi > 60) a.issues.push(`bass reaches ${noteName(hi)} — basslines usually sit below C4`);
        if (lo < 24) a.issues.push(`very low notes (${noteName(lo)}) — may be inaudible on small speakers`);
      }
      steps.forEach((s, k) => {
        if (!s) return;
        if (s.notes.length > 1) a.chordSteps++;
        for (const n of s.notes) if (!inScale(scale, p.key, n)) a.outOfScale.push({ step: k, note: noteName(n) });
      });
      const va = Math.round(partParam(part, 'voiceAssign'));
      if (a.chordSteps && va < 2) a.issues.push(`${a.chordSteps} chord steps but voice assign is mono — only one note will sound (set voice "poly1")`);
      if (a.outOfScale.length) a.issues.push(`${a.outOfScale.length} note(s) outside ${PITCH_CLASS_NAMES[p.key]} ${p.scale}`);
    }
    if (partParam(part, 'mute') >= 0.5) a.issues.push('part is muted');
    if (partParam(part, 'level') < 0.05) a.issues.push('level is ~0 (inaudible)');
    const osc = tables.osc[Math.round(partParam(part, 'oscType'))];
    if (osc && osc.category === 10) a.issues.push('audio-in oscillator: silent in headless renders');
    if (osc && osc.category === 9 && partParam(part, 'sampleSlot') < 0) a.issues.push('sample oscillator without a sample slot (use load_sample)');
    if (a.densityPct > 90 && drum) a.issues.push('very dense (every step) — consider accents or rests');
    parts.push(a);
  });
  // collisions: semitone clashes between melodic parts on the same step; kick + bass masking
  const clashes: string[] = [];
  for (let k = 0; k < L; k++) {
    const sounding: { part: number; note: number }[] = [];
    p.parts.forEach((part, i) => { const s = part.steps[k]; if (s && !isDrum(part, tables)) s.notes.forEach((n) => sounding.push({ part: i, note: n })); });
    for (let a = 0; a < sounding.length; a++) for (let b = a + 1; b < sounding.length; b++) {
      if (sounding[a].part === sounding[b].part) continue;
      const iv = Math.abs(sounding[a].note - sounding[b].note) % 12;
      if (iv === 1 || iv === 11) clashes.push(`step ${k}: ${p.parts[sounding[a].part].name} ${noteName(sounding[a].note)} vs ${p.parts[sounding[b].part].name} ${noteName(sounding[b].note)} (minor 2nd)`);
    }
  }
  if (clashes.length) issues.push(`${clashes.length} semitone clash(es) between parts: ${clashes.slice(0, 5).join('; ')}${clashes.length > 5 ? ' …' : ''}`);
  const kickIdx = p.parts.findIndex((pt) => /kick/i.test(pt.name) && pt.steps.some(Boolean));
  const bassIdx = p.parts.findIndex((pt) => /bass/i.test(pt.name) && pt.steps.some(Boolean));
  let kickBass = 0;
  if (kickIdx >= 0 && bassIdx >= 0) for (let k = 0; k < L; k++) if (p.parts[kickIdx].steps[k] && p.parts[bassIdx].steps[k]) kickBass++;
  if (kickBass > 2) issues.push(`kick and bass hit together on ${kickBass} steps — fine for some styles; for clarity move bass to off-beats or shorten kick decay`);
  const used = parts.length;
  if (!used) issues.push('pattern is empty');
  const totalHits = parts.reduce((s, a) => s + a.hits, 0);
  return {
    key: `${PITCH_CLASS_NAMES[p.key]} ${p.scale}`, chordSet: CHORD_SETS[p.chordSet]?.name, lengthSteps: L, partsUsed: used,
    hitsPerBar: Math.round((totalHits / p.lengthBars) * 10) / 10, parts, issues,
  };
}
