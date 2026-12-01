// Step-grid notation (write_steps / get_pattern).
//
// CHARACTER MODE (drums, rhythms): one character per step
//   X = loud (vel 1.0)   x = normal (0.8)   o = soft (0.45)
//   . = off              - = tie: the previous note keeps sounding through this step
//   | and whitespace are ignored (use them to separate bars/beats)
//   e.g. "x...x...x...x..." (four on the floor), "X-.o|x..." (multi-bar ok)
//
// TOKEN MODE (melodies, chords): whitespace-separated tokens, one per step
//   C3  F#2  Eb4  60       a note (name with octave, MIDI 60 = C4) or MIDI number
//   C3+Eb3+G3              a chord (max 4 notes)
//   suffix ^ = loud, _ = soft, @0.65 = explicit velocity   e.g. "A1^", "C3+E3_", "G2@0.7"
//   x X o                  a hit using the default note(s)
//   . (off)   - (tie)   | (bar line, ignored)
//   e.g. "A1 . A2 . C2 - - . | E2 . . D2 C2 . A1 ."
//
// Token mode is selected automatically when the string contains a note name
// or a number token; otherwise character mode.

import { parseNote, noteName, NoteParseError } from './music.js';
import { makeStep, withTie, type Step } from './model.js';

export const VEL = { loud: 1.0, normal: 0.8, soft: 0.45 };

export interface GridCell {
  /** 'hit' starts a note, 'tie' continues the previous one, 'off' is a rest. */
  kind: 'hit' | 'tie' | 'off';
  velocity?: number;
  /** explicit notes (token mode); undefined = use defaults */
  notes?: number[];
}

export class GridParseError extends Error {}

const NOTE_TOKEN = /^(?:[A-Ga-g][#♯b♭]{0,2}-?\d+|\d{1,3})(?:\+(?:[A-Ga-g][#♯b♭]{0,2}-?\d+|\d{1,3}))*(?:\^|_|@(?:0(?:\.\d+)?|1(?:\.0+)?))?$/;

export function isTokenGrid(grid: string): boolean {
  return grid.trim().split(/[\s|]+/).filter(Boolean).some((t) => NOTE_TOKEN.test(t) && !/^[xXo.\-]+$/.test(t));
}

export function parseGrid(grid: string): GridCell[] {
  if (isTokenGrid(grid)) return parseTokens(grid);
  const cells: GridCell[] = [];
  for (const ch of grid) {
    if (ch === '|' || /\s/.test(ch) || ch === '_' ) continue;
    switch (ch) {
      case 'X': cells.push({ kind: 'hit', velocity: VEL.loud }); break;
      case 'x': cells.push({ kind: 'hit', velocity: VEL.normal }); break;
      case 'o': case 'O': cells.push({ kind: 'hit', velocity: VEL.soft }); break;
      case '.': case '0': cells.push({ kind: 'off' }); break;
      case '-': case '=': case '~': cells.push({ kind: 'tie' }); break;
      default:
        throw new GridParseError(
          `unexpected character "${ch}" in grid "${grid}". Use X (loud), x (normal), o (soft), . (off), - (tie), | (bar separator). ` +
          `For notes use tokens separated by spaces, e.g. "C3 . Eb3 - G3 .".`,
        );
    }
  }
  if (!cells.length) throw new GridParseError('empty grid');
  return cells;
}

function parseTokens(grid: string): GridCell[] {
  const cells: GridCell[] = [];
  for (const tok of grid.trim().split(/\s+/)) {
    if (!tok || tok === '|') continue;
    const t = tok.replace(/^\||\|$/g, '');
    if (!t) continue;
    if (/^[xXo.\-]+$/.test(t)) { cells.push(...parseGrid(t)); continue; }
    let body = t;
    let velocity = VEL.normal;
    const at = /@([\d.]+)$/.exec(body);
    if (at) { velocity = Math.min(1, Math.max(0, Number(at[1]))); body = body.slice(0, at.index); }
    else if (body.endsWith('^')) { velocity = VEL.loud; body = body.slice(0, -1); }
    else if (body.endsWith('_')) { velocity = VEL.soft; body = body.slice(0, -1); }
    try {
      const notes = body.split('+').map((n) => parseNote(n));
      if (notes.length > 4) throw new GridParseError(`chord "${tok}" has ${notes.length} notes; the engine plays at most 4 per step`);
      cells.push({ kind: 'hit', velocity, notes });
    } catch (e) {
      if (e instanceof NoteParseError) throw new GridParseError(`bad token "${tok}": ${e.message}`);
      throw e;
    }
  }
  if (!cells.length) throw new GridParseError('empty grid');
  return cells;
}

export interface ApplyGridOptions {
  /** default notes for hits without explicit notes (char mode) */
  defaultNotes: number[];
  /** sequence of notes/chords consumed by successive hits (cycles) */
  noteSequence?: number[][];
  gate?: number;
  /** velocity multiplier/override */
  velocity?: number;
}

/**
 * Converts cells to steps (null = off). Ties extend the previous hit: the
 * previous step gets tie=true and the tie step repeats its notes.
 */
export function cellsToSteps(cells: GridCell[], o: ApplyGridOptions): (Step | null)[] {
  const out: (Step | null)[] = [];
  let seqIdx = 0;
  let last: Step | null = null;
  for (let i = 0; i < cells.length; i++) {
    const c = cells[i];
    if (c.kind === 'off') { out.push(null); last = null; continue; }
    if (c.kind === 'tie') {
      if (!last) { out.push(null); continue; } // tie after a rest: treat as rest
      const prevIdx = out.length - 1;
      out[prevIdx] = withTie(out[prevIdx]!, true);
      const st = makeStep(last.notes, last.velocity, o.gate ?? 0.9, false);
      out.push(st);
      last = st;
      continue;
    }
    let notes = c.notes;
    if (!notes) {
      if (o.noteSequence && o.noteSequence.length) notes = o.noteSequence[seqIdx++ % o.noteSequence.length];
      else notes = o.defaultNotes;
    }
    const vel = o.velocity !== undefined && c.velocity === VEL.normal ? o.velocity : c.velocity ?? VEL.normal;
    const st = makeStep(notes, vel, o.gate ?? 0.5, false);
    out.push(st);
    last = st;
  }
  return out;
}

/** Character-mode rendering of steps (drums). */
export function stepsToCharGrid(steps: (Step | null)[], barSep = true): string {
  let s = '';
  for (let i = 0; i < steps.length; i++) {
    if (barSep && i > 0 && i % 16 === 0) s += '|';
    const st = steps[i];
    const prev = i > 0 ? steps[i - 1] : null;
    if (!st) s += '.';
    else if (prev?.tie && sameNotes(prev, st)) s += '-';
    else s += st.velocity >= 0.95 ? 'X' : st.velocity < 0.6 ? 'o' : 'x';
  }
  return s;
}

/** Token-mode rendering (melodic parts): round-trips through parseGrid. */
export function stepsToTokenGrid(steps: (Step | null)[], defaultNote = 60): string {
  const toks: string[] = [];
  for (let i = 0; i < steps.length; i++) {
    if (i > 0 && i % 16 === 0) toks.push('|');
    const st = steps[i];
    const prev = i > 0 ? steps[i - 1] : null;
    if (!st) { toks.push('.'); continue; }
    if (prev?.tie && sameNotes(prev, st)) { toks.push('-'); continue; }
    const notes = st.notes.length ? st.notes : [defaultNote];
    const v = st.velocity >= 0.95 ? '^' : st.velocity < 0.6 ? '_' : Math.abs(st.velocity - 0.8) < 0.03 ? '' : `@${Math.round(st.velocity * 100) / 100}`;
    toks.push(notes.map(noteName).join('+') + v);
  }
  return toks.join(' ');
}

function sameNotes(a: Step, b: Step) {
  return a.notes.length === b.notes.length && a.notes.every((n, i) => n === b.notes[i]);
}
