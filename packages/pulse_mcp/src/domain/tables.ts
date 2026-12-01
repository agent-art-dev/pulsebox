// Engine name tables + fuzzy name resolution.
//
// Names come from the engine at runtime (pe_table_* or the app's tables.get);
// nothing here hardcodes the engine's table contents except FALLBACK_TABLES
// (a copy of the Dart EngineTables.fallback, used only when no v2 engine is
// available so the non-audio tools keep working).
//
// Resolution order for a query (case-insensitive, punctuation ignored):
//  1-4. the app's algorithm (EngineTables.tryResolve): exact, contains,
//       all-words, name-contained-in-query; `alt1|alt2#category` syntax.
//  5. token match: best entry by number of shared tokens (prefix match).
//  6. Levenshtein fallback on the compact form (distance <= 1/3 of length).
// On failure, `suggest()` returns "did you mean" candidates.

import { FILTER_CATEGORIES, OSC_CATEGORIES, TABLE_KEYS, type TableKey } from './constants.js';

export interface TableEntry { index: number; name: string; category: number }
export type EngineTables = Record<TableKey, TableEntry[]>;

export function tablesFromNames(names: Partial<Record<TableKey, (string | { name: string; category?: number })[]>>): EngineTables {
  const out = {} as EngineTables;
  for (const k of TABLE_KEYS) {
    out[k] = (names[k] ?? []).map((e, i) => (typeof e === 'string' ? { index: i, name: e, category: 0 } : { index: i, name: e.name, category: e.category ?? 0 }));
  }
  return out;
}

const normalize = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
const compact = (s: string) => normalize(s).replace(/ /g, '');

function appMatch(entries: TableEntry[], alt: string): number | null {
  const c = alt.replace(/ /g, '');
  const words = alt.split(' ');
  for (const e of entries) if (compact(e.name) === c) return e.index;
  for (const e of entries) if (compact(e.name).includes(c)) return e.index;
  for (const e of entries) { const n = compact(e.name); if (words.every((w) => n.includes(w))) return e.index; }
  for (const e of entries) { const n = compact(e.name); if (n.length >= 3 && c.includes(n)) return e.index; }
  return null;
}

export function levenshtein(a: string, b: string): number {
  if (a === b) return 0;
  if (!a.length) return b.length;
  if (!b.length) return a.length;
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    for (let j = 1; j <= b.length; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[b.length];
}

/** Token score: count of query tokens that prefix-match (or are within edit distance 1 of) an entry token. */
const tokens = (s: string) => normalize(s).replace(/([a-z])(\d)/g, '$1 $2').replace(/(\d)([a-z])/g, '$1 $2').split(' ').filter(Boolean);
function tokenScore(entry: string, alt: string): number {
  const et = tokens(entry);
  let score = 0;
  for (const q of tokens(alt)) {
    if (!q) continue;
    if (et.some((t) => t.startsWith(q) || q.startsWith(t) && t.length >= 2)) score += 1;
    else if (q.length >= 4 && et.some((t) => levenshtein(t, q) <= 1)) score += 0.75;
  }
  return score;
}

function fuzzyMatch(entries: TableEntry[], alt: string): number | null {
  const qTokens = tokens(alt).length;
  let best: TableEntry | null = null;
  let bestScore = 0;
  for (const e of entries) {
    const s = tokenScore(e.name, alt);
    if (s > bestScore) { bestScore = s; best = e; }
  }
  if (best && bestScore >= Math.max(1, qTokens * 0.5)) return best.index;
  const c = alt.replace(/ /g, '');
  let lev: TableEntry | null = null;
  let bestD = Infinity;
  for (const e of entries) {
    const d = levenshtein(compact(e.name), c);
    if (d < bestD) { bestD = d; lev = e; }
  }
  if (lev && bestD <= Math.max(1, Math.floor(c.length / 3))) return lev.index;
  return null;
}

function categoryId(table: TableKey, name: string): number | null {
  const n = name.trim().toLowerCase();
  if (table === 'osc') { const i = OSC_CATEGORIES.findIndex((c) => c.toLowerCase() === n); return i < 0 ? null : i; }
  if (table === 'filter') { const i = FILTER_CATEGORIES.findIndex((c) => c.toLowerCase() === n); return i < 0 ? null : i; }
  return null;
}

/**
 * Resolves a query (`"kick punch"`, `"lpf 24"`, `"kick deep|kick#kick"`) to a
 * table index, or null. `strictApp` = only the app's algorithm (used when
 * re-resolving stored names exactly like the app does).
 */
export function resolveTable(tables: EngineTables, table: TableKey, query: string, opts: { strictApp?: boolean; category?: number } = {}): number | null {
  const list = tables[table];
  if (!list.length || !query.trim()) return null;
  const hash = query.lastIndexOf('#');
  const names = hash < 0 ? query : query.slice(0, hash);
  const category = opts.category ?? (hash < 0 ? null : categoryId(table, query.slice(hash + 1)));
  const alts = names.split('|').map(normalize).filter(Boolean);
  const preferred = category === null || category === undefined ? list : list.filter((e) => e.category === category);
  for (const alt of alts) {
    const f = appMatch(preferred, alt) ?? (category == null ? null : appMatch(list, alt));
    if (f !== null) return f;
  }
  if (!opts.strictApp) {
    for (const alt of alts) {
      const f = fuzzyMatch(preferred, alt) ?? (category == null ? null : fuzzyMatch(list, alt));
      if (f !== null) return f;
    }
  }
  if (category != null && preferred.length) return preferred[0].index;
  return null;
}

/** "Did you mean" candidates, best first. */
export function suggest(tables: EngineTables, table: TableKey, query: string, n = 5): string[] {
  const alt = normalize(query.split('#')[0].split('|')[0]);
  const c = alt.replace(/ /g, '');
  return tables[table]
    .map((e) => ({ e, s: tokenScore(e.name, alt) * 10 - levenshtein(compact(e.name), c) / Math.max(1, c.length) }))
    .sort((a, b) => b.s - a.s)
    .slice(0, n)
    .map((x) => x.e.name);
}

export class NameResolutionError extends Error {
  constructor(public table: TableKey, public query: string, public suggestions: string[]) {
    super(`no ${TABLE_LABEL[table]} matches "${query}". Did you mean: ${suggestions.map((s) => `"${s}"`).join(', ')}? (call list_sounds for the full list)`);
  }
}

export const TABLE_LABEL: Record<TableKey, string> = {
  osc: 'oscillator', filter: 'filter', mod: 'modulation', ifx: 'insert effect', mfx: 'master effect', groove: 'groove', arp: 'arpeggiator pattern',
};

export function resolveOrThrow(tables: EngineTables, table: TableKey, query: string, category?: number): TableEntry {
  const i = resolveTable(tables, table, query, { category });
  if (i === null) throw new NameResolutionError(table, query, suggest(tables, table, query));
  return tables[table][i];
}

/** As the app's TableResolver.resolveRef: (index, real name) for a stored pair. */
export function resolveRef(tables: EngineTables, table: TableKey, index: number, name: string): [number, string] {
  const list = tables[table];
  if (!list.length) return [index, name];
  if (name && list[index]?.name === name) return [index, name];
  const found = name ? resolveTable(tables, table, name, { strictApp: true }) : null;
  const i = found ?? Math.min(list.length - 1, Math.max(0, index));
  return [i, list[i].name];
}

/** Copy of the Dart EngineTables.fallback (used only without a v2 engine). */
export const FALLBACK_TABLES: EngineTables = (() => {
  const osc: [string, number][] = [
    ['Kick Deep', 0], ['Kick Punch', 0], ['Kick 808', 0], ['Kick Hard', 0], ['Snare Tight', 1], ['Snare Fat', 1],
    ['Snare Noise', 1], ['Rim', 1], ['Hat Closed', 2], ['Hat Open', 2], ['Hat Metal', 2], ['Clap', 3], ['Clap Room', 3],
    ['Tom Low', 4], ['Tom Mid', 4], ['Tom High', 4], ['Cowbell', 5], ['Shaker', 5], ['Conga', 5], ['Clave', 5],
    ['Crash', 6], ['Ride', 6], ['Saw', 7], ['Square', 7], ['Pulse', 7], ['Triangle', 7], ['Sine', 7], ['Supersaw', 7],
    ['Sync', 7], ['Ring', 7], ['FM', 7], ['Noise White', 8], ['Noise Pink', 8], ['User Sample', 9], ['Audio In', 10],
  ];
  const filter: [string, number][] = [['Off', 0], ['LPF 12', 1], ['LPF 24', 1], ['LPF Drive', 1], ['HPF 12', 2], ['HPF 24', 2], ['BPF', 3], ['BPF Wide', 3]];
  return tablesFromNames({
    osc: osc.map(([name, category]) => ({ name, category })),
    filter: filter.map(([name, category]) => ({ name, category })),
    mod: ['Off', 'LFO Tri Pitch', 'LFO Tri Cutoff', 'LFO Saw Cutoff', 'LFO Square Cutoff', 'LFO S&H Cutoff', 'LFO Tri Amp', 'LFO Tri Pan', 'LFO Sync Cutoff', 'LFO Sync Amp', 'EG Pitch', 'EG Cutoff'],
    ifx: ['Distortion', 'Bitcrusher', 'Compressor', 'EQ Boost', 'Chorus', 'Flanger', 'Phaser', 'Ring Mod', 'Auto Pan', 'Tremolo'],
    mfx: ['Delay', 'Tape Delay', 'Ping Pong Delay', 'Reverb Room', 'Reverb Hall', 'LPF Sweep', 'HPF Sweep', 'LoFi', 'Chorus', 'Flanger', 'Phaser', 'Looper', 'Roll', 'Pitch Shift Delay', 'Compressor'],
    groove: ['Off', 'Shuffle', 'Push', 'Lazy', 'Swing 16', 'Humanize'],
    arp: ['Gate', 'Up', 'Down', 'Up Down', 'Random', 'Octave Up', 'Chord', 'Trance'],
  });
})();

// ---- descriptive hints (matched by keywords, never by exact name) ------------

const MFX_XY: [RegExp, string, string][] = [
  [/tape/i, 'delay time (free, ~60 ms..1.2 s)', 'feedback (high = self-oscillating, saturating)'],
  [/pitch.*delay|delay.*pitch/i, 'pitch shift of each echo (-12..+12 st)', 'feedback'],
  [/delay|echo/i, 'delay time (tempo-synced 1/32..1/2 note)', 'feedback'],
  [/shimmer/i, 'decay time', 'wet level'],
  [/hall/i, 'decay time (long)', 'wet level'],
  [/room|plate|reverb/i, 'decay time', 'wet level'],
  [/lpf|low ?pass/i, 'cutoff (20 Hz..20 kHz)', 'resonance'],
  [/hpf|high ?pass/i, 'cutoff', 'resonance'],
  [/bpf|band/i, 'centre frequency', 'resonance (Q)'],
  [/lo-?fi|crush|decim/i, 'sample rate (low = crunchy)', 'bit depth (high Y = fewer bits)'],
  [/chorus|flang/i, 'LFO rate', 'chorus (low) .. flanger with feedback (high)'],
  [/phaser/i, 'LFO rate', 'depth + feedback'],
  [/roll|loop|stutter/i, 'slice length (1/4..1/64)', 'mix / repeat fade'],
  [/pump|duck|side/i, 'duck release (fraction of a beat)', 'duck depth'],
  [/freeze|grain/i, 'grain size', 'mix'],
  [/comp/i, 'threshold', 'ratio / makeup'],
];
export function mfxXYMeaning(name: string): { x: string; y: string } {
  const m = MFX_XY.find(([re]) => re.test(name));
  return m ? { x: m[1], y: m[2] } : { x: 'effect-specific', y: 'effect-specific' };
}

const IFX_EDIT: [RegExp, string][] = [
  [/dist|drive|fuzz/i, 'drive amount'], [/crush|bit/i, 'bit reduction'], [/decim/i, 'sample-rate reduction'],
  [/comp|punch/i, 'compression amount'], [/tilt|eq/i, 'tone tilt (dark .. bright)'], [/cut|dj/i, 'low cut (< 0.5) / high cut (> 0.5)'],
  [/chorus|flang|phaser/i, 'depth / rate'], [/ring/i, 'modulator frequency'], [/trem|pan/i, 'rate (tempo-synced)'],
  [/stutter/i, 'slice length'], [/vowel|talk/i, 'vowel (a-e-i-o-u)'],
];
export const ifxEditMeaning = (name: string) => IFX_EDIT.find(([re]) => re.test(name))?.[1] ?? 'effect amount';
