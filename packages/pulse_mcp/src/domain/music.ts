// Music theory shared with the app (app/lib/data/models/music_theory.dart):
//  - Note names: MIDI 60 = "C4" (middle C), sharps when printing.
//  - Scales: same enum names, labels and intervals as the Dart `Scale` enum.
//  - Chord sets: same as the Dart `ChordSet` enum.
// Additions (not in the app): flat/sharp parsing, chord-symbol parsing.

export const PITCH_CLASS_NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];

/** 60 -> "C4" (identical to the app's noteName). */
export function noteName(midi: number): string {
  if (!Number.isInteger(midi) || midi < 0 || midi > 127) return '--';
  return `${PITCH_CLASS_NAMES[midi % 12]}${Math.floor(midi / 12) - 1}`;
}

const LETTER: Record<string, number> = { c: 0, d: 2, e: 4, f: 5, g: 7, a: 9, b: 11 };

/** Parses a pitch class ("C", "c#", "Db", "F♯", "Bb") -> 0..11, or null. */
export function parsePitchClass(s: string): number | null {
  const m = /^\s*([A-Ga-g])([#♯b♭s]*)\s*$/.exec(s);
  if (!m) return null;
  return (((LETTER[m[1].toLowerCase()] + accidental(m[2])) % 12) + 12) % 12;
}

function accidental(acc: string): number {
  let n = 0;
  for (const ch of acc) n += ch === '#' || ch === '♯' || ch === 's' ? 1 : -1;
  return n;
}

export class NoteParseError extends Error {}

/**
 * Parses a note: "C4" (=60), "C#3", "Db3", "Bb-1", "e5", or a MIDI number
 * (number or numeric string, 0..127).
 */
export function parseNote(input: string | number): number {
  if (typeof input === 'number') {
    if (Number.isInteger(input) && input >= 0 && input <= 127) return input;
    throw new NoteParseError(`MIDI note ${input} out of range 0..127`);
  }
  const s = input.trim();
  if (/^\d+$/.test(s)) return parseNote(Number(s));
  const m = /^([A-Ga-g])([#♯b♭]{0,2})(-?\d+)$/.exec(s);
  if (!m) {
    throw new NoteParseError(
      `cannot parse note "${input}" — use a name with octave like "C4" (middle C = MIDI 60), "F#2", "Eb3", or a MIDI number`,
    );
  }
  const midi = (Number(m[3]) + 1) * 12 + LETTER[m[1].toLowerCase()] + accidental(m[2]);
  if (midi < 0 || midi > 127) throw new NoteParseError(`note "${input}" (MIDI ${midi}) out of range 0..127`);
  return midi;
}

export interface ScaleDef { name: string; label: string; intervals: number[] }

/** Same order, names and intervals as the Dart `Scale` enum. */
export const SCALES: ScaleDef[] = [
  { name: 'chromatic', label: 'Chromatic', intervals: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11] },
  { name: 'major', label: 'Major (Ionian)', intervals: [0, 2, 4, 5, 7, 9, 11] },
  { name: 'dorian', label: 'Dorian', intervals: [0, 2, 3, 5, 7, 9, 10] },
  { name: 'phrygian', label: 'Phrygian', intervals: [0, 1, 3, 5, 7, 8, 10] },
  { name: 'lydian', label: 'Lydian', intervals: [0, 2, 4, 6, 7, 9, 11] },
  { name: 'mixolydian', label: 'Mixolydian', intervals: [0, 2, 4, 5, 7, 9, 10] },
  { name: 'minor', label: 'Minor (Aeolian)', intervals: [0, 2, 3, 5, 7, 8, 10] },
  { name: 'locrian', label: 'Locrian', intervals: [0, 1, 3, 5, 6, 8, 10] },
  { name: 'harmonicMinor', label: 'Harmonic Minor', intervals: [0, 2, 3, 5, 7, 8, 11] },
  { name: 'melodicMinor', label: 'Melodic Minor', intervals: [0, 2, 3, 5, 7, 9, 11] },
  { name: 'majorPentatonic', label: 'Major Pentatonic', intervals: [0, 2, 4, 7, 9] },
  { name: 'minorPentatonic', label: 'Minor Pentatonic', intervals: [0, 3, 5, 7, 10] },
  { name: 'blues', label: 'Blues', intervals: [0, 3, 5, 6, 7, 10] },
  { name: 'wholeTone', label: 'Whole Tone', intervals: [0, 2, 4, 6, 8, 10] },
  { name: 'diminished', label: 'Diminished', intervals: [0, 2, 3, 5, 6, 8, 9, 11] },
  { name: 'hungarianMinor', label: 'Hungarian Minor', intervals: [0, 2, 3, 6, 7, 8, 11] },
  { name: 'phrygianDominant', label: 'Phrygian Dominant', intervals: [0, 1, 4, 5, 7, 8, 10] },
  { name: 'japanese', label: 'Japanese (In)', intervals: [0, 1, 5, 7, 8] },
];
export const SCALE_NAMES = SCALES.map((s) => s.name) as [string, ...string[]];

const SCALE_ALIASES: Record<string, string> = {
  ionian: 'major', aeolian: 'minor', naturalminor: 'minor', maj: 'major', min: 'minor', m: 'minor',
  harmonic: 'harmonicMinor', melodic: 'melodicMinor', pentatonic: 'minorPentatonic', minpent: 'minorPentatonic',
  majpent: 'majorPentatonic', minorpent: 'minorPentatonic', majorpent: 'majorPentatonic', whole: 'wholeTone',
  in: 'japanese', hijaz: 'phrygianDominant', spanish: 'phrygianDominant',
};

/** Finds a scale by enum name, label or alias (case/space-insensitive). */
export function findScale(name: string): ScaleDef | null {
  const k = name.toLowerCase().replace(/[^a-z]/g, '');
  const alias = SCALE_ALIASES[k];
  return (
    SCALES.find((s) => s.name.toLowerCase() === (alias ?? k).toLowerCase()) ??
    SCALES.find((s) => s.label.toLowerCase().replace(/[^a-z]/g, '').startsWith(k)) ??
    null
  );
}

export function scaleByName(name: string): ScaleDef {
  return SCALES.find((s) => s.name === name) ?? SCALES[6];
}

export function inScale(scale: ScaleDef, key: number, midi: number): boolean {
  return scale.intervals.includes((((midi - key) % 12) + 12) % 12);
}

/** Dart Scale.noteAt. */
export function scaleNoteAt(scale: ScaleDef, root: number, degree: number): number {
  const n = scale.intervals.length;
  const octave = degree >= 0 ? Math.floor(degree / n) : -Math.floor((-degree + n - 1) / n);
  const idx = degree - octave * n;
  return root + 12 * octave + scale.intervals[idx];
}

/** Nearest scale note (ties resolve downwards), as Dart Scale.snap. */
export function snapToScale(scale: ScaleDef, key: number, midi: number): number {
  for (let d = 0; d <= 6; d++) {
    if (inScale(scale, key, midi - d)) return midi - d;
    if (inScale(scale, key, midi + d)) return midi + d;
  }
  return midi;
}

/** Key + scale parsing: "A minor", "F# dorian", "Eb", "Cm", "C#m". */
export function parseKey(s: string): { key: number; scale?: string } | null {
  const m = /^\s*([A-Ga-g][#♯b♭]?)\s*(.*)$/.exec(s);
  if (!m) return null;
  const key = parsePitchClass(m[1]);
  if (key === null) return null;
  const rest = m[2].trim();
  if (!rest) return { key };
  const sc = findScale(rest);
  return sc ? { key, scale: sc.name } : null;
}

export interface ChordSetDef { name: string; label: string; degrees: number[]; semitones?: number[] }
/** Same order as the Dart `ChordSet` enum (JSON "chordSet" is the index). */
export const CHORD_SETS: ChordSetDef[] = [
  { name: 'triad', label: 'Triad', degrees: [0, 2, 4] },
  { name: 'seventh', label: '7th', degrees: [0, 2, 4, 6] },
  { name: 'sus4', label: 'Sus4', degrees: [0, 3, 4] },
  { name: 'sus2', label: 'Sus2', degrees: [0, 1, 4] },
  { name: 'power', label: 'Power', degrees: [0], semitones: [0, 7, 12] },
  { name: 'add9', label: 'Add9', degrees: [0, 2, 4, 8] },
  { name: 'sixth', label: '6th', degrees: [0, 2, 4, 5] },
  { name: 'spread', label: 'Spread', degrees: [0, 4, 9] },
];

// ---- chord symbols ----------------------------------------------------------

/** Chord quality suffix -> semitone intervals from the root (max 4 kept later). */
const QUALITIES: [RegExp, number[], string][] = [
  [/^(maj13|M13|Δ13)$/, [0, 4, 11, 14], 'maj13'],
  [/^(maj9|M9|Δ9)$/, [0, 4, 11, 14], 'maj9'],
  [/^(maj7|M7|Δ7|Δ|ma7)$/, [0, 4, 7, 11], 'maj7'],
  [/^(m7b5|ø|ø7|min7b5|-7b5)$/, [0, 3, 6, 10], 'm7b5'],
  [/^(dim7|°7|o7)$/, [0, 3, 6, 9], 'dim7'],
  [/^(dim|°|o)$/, [0, 3, 6], 'dim'],
  [/^(aug|\+|\+5)$/, [0, 4, 8], 'aug'],
  [/^(m\(?maj7\)?|mM7|mΔ7|minmaj7)$/, [0, 3, 7, 11], 'mMaj7'],
  [/^(m11|min11|-11)$/, [0, 3, 10, 17], 'm11'],
  [/^(m9|min9|-9)$/, [0, 3, 10, 14], 'm9'],
  [/^(m7|min7|-7|mi7)$/, [0, 3, 7, 10], 'm7'],
  [/^(m6|min6|-6)$/, [0, 3, 7, 9], 'm6'],
  [/^(madd9|m\(add9\)|minadd9)$/, [0, 3, 7, 14], 'madd9'],
  [/^(m|min|-|mi)$/, [0, 3, 7], 'm'],
  [/^(13)$/, [0, 4, 10, 21], '13'],
  [/^(11)$/, [0, 7, 10, 17], '11'],
  [/^(9)$/, [0, 4, 10, 14], '9'],
  [/^(7sus4|7sus)$/, [0, 5, 7, 10], '7sus4'],
  [/^(7)$/, [0, 4, 7, 10], '7'],
  [/^(6\/9|69)$/, [0, 4, 9, 14], '6/9'],
  [/^(6)$/, [0, 4, 7, 9], '6'],
  [/^(add9|add2|\(add9\))$/, [0, 4, 7, 14], 'add9'],
  [/^(sus2)$/, [0, 2, 7], 'sus2'],
  [/^(sus4|sus)$/, [0, 5, 7], 'sus4'],
  [/^(5)$/, [0, 7, 12], '5'],
  [/^(maj|M|)$/, [0, 4, 7], ''],
];

export interface ParsedChord { symbol: string; root: number; intervals: number[]; bass?: number }

/** Parses "Am7", "F#m7b5", "Bbmaj7", "C/E", "Dsus4", "G7". Root = pitch class. */
export function parseChordSymbol(sym: string): ParsedChord {
  const s = sym.trim();
  const m = /^([A-Ga-g])([#♯b♭]?)([^/]*)(?:\/([A-Ga-g][#♯b♭]?))?$/.exec(s);
  if (!m) throw new NoteParseError(`cannot parse chord "${sym}" — examples: "Am7", "F", "C/E", "Bbmaj7", "Dsus4", "G7", "F#m7b5"`);
  const root = parsePitchClass(m[1] + m[2])!;
  const q = QUALITIES.find(([re]) => re.test(m[3].trim()));
  if (!q) {
    throw new NoteParseError(
      `unknown chord quality "${m[3]}" in "${sym}" — supported: maj, m, 7, maj7, m7, m7b5, dim, dim7, aug, sus2, sus4, 7sus4, 6, m6, 9, m9, maj9, add9, madd9, 11, m11, 13, 5`,
    );
  }
  const bass = m[4] ? parsePitchClass(m[4])! : undefined;
  return { symbol: s, root, intervals: q[1], bass };
}

/**
 * Voices a chord as MIDI notes (max 4, engine limit): root placed in the
 * octave starting at `baseNote` (e.g. 48 = C3), slash bass below.
 * With `voiceLead` (previous chord notes), each chord is inverted to minimise
 * movement.
 */
export function voiceChord(c: ParsedChord, baseNote: number, prev?: number[]): number[] {
  let rootMidi = baseNote + ((c.root - (baseNote % 12) + 12) % 12);
  let notes = c.intervals.map((i) => rootMidi + i);
  if (notes.length > 4) notes = notes.slice(0, 4);
  if (prev && prev.length) {
    // try inversions / octave shifts, pick minimal total distance to prev
    const prevCenter = prev.reduce((a, b) => a + b, 0) / prev.length;
    let best = notes;
    let bestCost = Infinity;
    for (let inv = 0; inv < notes.length; inv++) {
      for (const shift of [-12, 0, 12]) {
        const cand = notes.map((n, i) => (i < inv ? n + 12 : n) + shift).sort((a, b) => a - b);
        const center = cand.reduce((a, b) => a + b, 0) / cand.length;
        const cost = Math.abs(center - prevCenter) + 0.01 * (cand[cand.length - 1] - cand[0]);
        if (cost < bestCost && cand[0] >= baseNote - 7 && cand[cand.length - 1] <= baseNote + 24) {
          bestCost = cost;
          best = cand;
        }
      }
    }
    notes = best;
    rootMidi = notes[0];
  }
  if (c.bass !== undefined) {
    const low = Math.min(...notes);
    let b = low - ((low - c.bass) % 12 + 12) % 12;
    if (b === low) b -= 12;
    notes = [b, ...notes].slice(0, 4);
  }
  return [...new Set(notes.filter((n) => n >= 0 && n <= 127))].sort((a, b) => a - b).slice(0, 4);
}
