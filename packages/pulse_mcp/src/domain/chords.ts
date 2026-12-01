// Chord progression parser for write_chords.
//
//   "Am7 | F | C | G"        one bar per segment
//   "Am7 F C G"              no bar lines: one chord per bar
//   "Am7 Em7 | F G"          two chords in a bar: the bar is split evenly
//   "C/E", "Bbmaj7", "Dsus4" slash chords and common qualities (see music.ts)
//   "%" or "-"               repeat the previous chord
//   "i VI III VII"           roman numerals relative to the pattern key/scale
//                            (uppercase = major, lowercase = minor, 7 / ° / b / #)

import { parseChordSymbol, voiceChord, scaleNoteAt, NoteParseError, type ParsedChord, type ScaleDef } from './music.js';

export interface ChordSpan { chord: ParsedChord; startStep: number; lengthSteps: number; notes: number[] }

const ROMAN = ['i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii'];

function parseRoman(tok: string, key: number, scale: ScaleDef): ParsedChord | null {
  const m = /^([b#♭♯]?)(vii|vi|v|iv|iii|ii|i|VII|VI|V|IV|III|II|I)(°|o|dim|\+|aug)?(maj7|7)?$/.exec(tok);
  if (!m) return null;
  const deg = ROMAN.indexOf(m[2].toLowerCase());
  const heptatonic = scale.intervals.length === 7 ? scale : { name: 'major', label: '', intervals: [0, 2, 4, 5, 7, 9, 11] };
  let root = scaleNoteAt(heptatonic, key, deg) % 12;
  if (m[1] === 'b' || m[1] === '♭') root = (root + 11) % 12;
  if (m[1] === '#' || m[1] === '♯') root = (root + 1) % 12;
  const upper = m[2] === m[2].toUpperCase();
  let intervals: number[];
  if (m[3] === '°' || m[3] === 'o' || m[3] === 'dim') intervals = m[4] === '7' ? [0, 3, 6, 9] : [0, 3, 6];
  else if (m[3] === '+' || m[3] === 'aug') intervals = [0, 4, 8];
  else intervals = upper ? [0, 4, 7] : [0, 3, 7];
  if (m[4] === '7' && !(m[3] === '°' || m[3] === 'o' || m[3] === 'dim')) intervals = [...intervals, upper ? 10 : 10];
  if (m[4] === 'maj7') intervals = [...intervals, 11];
  return { symbol: tok, root, intervals };
}

export function parseProgression(prog: string, opts: { key: number; scale: ScaleDef; stepsPerBar?: number }): { chords: ParsedChord; bar: number; frac: [number, number] }[] {
  const spb = opts.stepsPerBar ?? 16;
  void spb;
  const hasBars = prog.includes('|');
  const segments = hasBars ? prog.split('|').map((s) => s.trim()).filter((s, i, a) => s.length || (i > 0 && i < a.length - 1)) : prog.trim().split(/\s+/);
  const out: { chords: ParsedChord; bar: number; frac: [number, number] }[] = [];
  let prev: ParsedChord | null = null;
  segments.forEach((seg, bar) => {
    const toks = hasBars ? seg.split(/\s+/).filter(Boolean) : [seg];
    if (!toks.length) throw new NoteParseError(`empty bar ${bar + 1} in progression "${prog}" (use % to repeat the previous chord)`);
    toks.forEach((t, i) => {
      let c: ParsedChord;
      if (t === '%' || t === '-' || t === '/') {
        if (!prev) throw new NoteParseError(`"${t}" repeats the previous chord, but there is none yet`);
        c = prev;
      } else {
        c = parseRoman(t, opts.key, opts.scale) ?? parseChordSymbol(t);
      }
      out.push({ chords: c, bar, frac: [i / toks.length, (i + 1) / toks.length] });
      prev = c;
    });
  });
  return out;
}

/**
 * Lays a progression over `totalSteps` steps (16 per bar), tiling it when it
 * is shorter than the pattern, voicing chords around `baseNote` with simple
 * voice leading.
 */
export function layoutProgression(prog: string, o: { key: number; scale: ScaleDef; totalSteps: number; startStep?: number; baseNote: number; voiceLead?: boolean }): ChordSpan[] {
  const items = parseProgression(prog, o);
  const bars = Math.max(1, Math.max(...items.map((i) => i.bar)) + 1);
  const spans: ChordSpan[] = [];
  let prevNotes: number[] | undefined;
  const start = o.startStep ?? 0;
  for (let rep = 0; ; rep++) {
    let added = false;
    for (const it of items) {
      const barStart = start + (rep * bars + it.bar) * 16;
      const s = barStart + Math.round(it.frac[0] * 16);
      const e = barStart + Math.round(it.frac[1] * 16);
      if (s >= start + o.totalSteps) continue;
      const notes = voiceChord(it.chords, o.baseNote, o.voiceLead === false ? undefined : prevNotes);
      prevNotes = notes;
      spans.push({ chord: it.chords, startStep: s, lengthSteps: Math.min(e, start + o.totalSteps) - s, notes });
      added = true;
    }
    if (!added || (rep + 1) * bars * 16 >= o.totalSteps) break;
  }
  return spans;
}
