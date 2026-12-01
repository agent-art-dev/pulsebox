// MCP tools (docs/MCP.md "Tools"). Each tool: title, description with
// examples, zod input + output schema, structuredContent, annotations.

import fs from 'node:fs';
import path from 'node:path';
import * as z from 'zod/v4';
import type { McpServer } from '@modelcontextprotocol/server';
import type { PulseContext } from '../context.js';
import { PATTERN_COUNT, PART_PARAM_BY_NAME, BEAT_NAMES, OSC_CATEGORIES, FILTER_CATEGORIES, VOICE_ASSIGN, MAX_STEPS, MAX_BARS, type PartParamName, type TableKey } from '../domain/constants.js';
import {
  clonePattern, lengthSteps, loopSeconds, makePattern, defaultKitParts, partParam, setPartParam, patternToJson,
  patternFileJson, projectToJson, projectFromJson, patternFromFileJson, type Pattern,
} from '../domain/model.js';
import { SCALES, CHORD_SETS, findScale, parseKey, parseNote, PITCH_CLASS_NAMES, noteName } from '../domain/music.js';
import { resolveOrThrow, mfxXYMeaning, ifxEditMeaning, type EngineTables } from '../domain/tables.js';
import { toEngineValue, formatParam, resolveParamName, ParamValueError, UNIT_HELP } from '../domain/params.js';
import { resolvePart, renderPatternText, isDrum, soundSummary, partGrid, analyzePatternMusic } from '../domain/describe.js';
import { CURVE_SHAPES } from '../domain/motion.js';
import { resolvePatternTables, renderPattern } from '../engine/render.js';
import { analyze, summarize } from '../audio/analysis.js';
import { encodeWav } from '../audio/wav.js';
import { ToolInputError } from './errors.js';
import { S, loose, Annot, reg } from './toolkit.js';
import { registerStudioTools } from './studio_tools.js';
import { writeGrid, writeStepList, writeChords, writeMotion, setMfxConstant, finishPartEdit } from './ops.js';
import { BackendError } from '../backends/backend.js';

// ---- shared schemas ---------------------------------------------------------------
const PatternIdx = z.number().int().min(0).max(PATTERN_COUNT - 1).optional().describe('Pattern slot 0..255 (0-based; A01 = 0, B01 = 64). Default: the current pattern.');
const PartRef = z.union([z.number().int().min(0).max(15), z.string().min(1)]).describe('Part index 0..15 or a part name/role: "kick", "snare", "clap", "hats", "open hat", "bass", "lead", "pad", "chord", "pluck", "fx"…');
const NoteIn = z.union([z.string(), z.number().int().min(0).max(127)]);
const ParamVal = z.union([z.number(), z.string(), z.boolean()]);
const PatternBrief = loose({ index: z.number(), name: z.string(), bpm: z.number(), bars: z.number() });

// ---- helpers ----------------------------------------------------------------------------

async function currentIndex(ctx: PulseContext): Promise<number> {
  return (await ctx.backend().getState()).patternIndex ?? 0;
}

async function loadPattern(ctx: PulseContext, idx: number | undefined) {
  const { tables, source } = await ctx.tables();
  const index = idx ?? (await currentIndex(ctx));
  const raw = await ctx.backend().getPattern(index);
  // resolve stored names/queries to the engine's tables like the app does; with
  // the built-in fallback tables keep the stored names untouched
  const pattern = source === 'fallback' ? raw : resolvePatternTables(raw, tables);
  return { index, pattern, tables, source };
}

async function editPattern(ctx: PulseContext, idx: number | undefined, label: string, mutate: (p: Pattern, tables: EngineTables) => void | string[] | Promise<void | string[]>) {
  const l = await loadPattern(ctx, idx);
  const notes = (await mutate(l.pattern, l.tables)) ?? [];
  await ctx.backend().putPattern(l.index, l.pattern, { undoLabel: `Agent: ${label}`, commit: 'loopEnd' });
  return { ...l, notes };
}

const brief = (p: Pattern, index: number) => ({ index, name: p.name, bpm: p.bpm, bars: p.lengthBars });

function applyKey(p: Pattern, key?: string, scale?: string) {
  if (key !== undefined) {
    const k = parseKey(key);
    if (!k) throw new ToolInputError(`cannot parse key "${key}"`, 'examples: "A minor", "F# dorian", "Eb", "C major"');
    p.key = k.key;
    if (k.scale) p.scale = k.scale;
  }
  if (scale !== undefined) {
    const s = findScale(scale);
    if (!s) throw new ToolInputError(`unknown scale "${scale}"`, `valid: ${SCALES.map((x) => x.name).join(', ')}`);
    p.scale = s.name;
  }
}

interface PatternFields {
  name?: string; bpm?: number; bars?: number; beat?: string; swing?: number; key?: string; scale?: string; groove?: string; grooveDepth?: number;
  mfx?: string; mfxOn?: boolean; mfxX?: number; mfxY?: number; level?: number; chordSet?: string | number; chainTo?: number | null; chainRepeat?: number;
}
function applyPatternFields(p: Pattern, f: PatternFields, tables: EngineTables) {
  if (f.name !== undefined) p.name = f.name.slice(0, 32);
  if (f.bpm !== undefined) p.bpm = Math.min(300, Math.max(20, f.bpm));
  if (f.bars !== undefined) p.lengthBars = f.bars;
  if (f.beat !== undefined) p.beat = f.beat as Pattern['beat'];
  if (f.swing !== undefined) p.swing = Math.min(0.75, Math.max(-0.75, f.swing));
  applyKey(p, f.key, f.scale);
  if (f.groove !== undefined) { const e = resolveOrThrow(tables, 'groove', f.groove); p.grooveType = e.index; p.tableNames.groove = e.name; }
  if (f.grooveDepth !== undefined) p.grooveDepth = f.grooveDepth;
  if (f.mfx !== undefined) { const e = resolveOrThrow(tables, 'mfx', f.mfx); p.fx[0] = { ...p.fx[0], type: e.index, typeName: e.name }; }
  if (f.level !== undefined) p.level = f.level;
  if (f.chordSet !== undefined) {
    const i = typeof f.chordSet === 'number' ? f.chordSet : CHORD_SETS.findIndex((c) => c.name.toLowerCase() === String(f.chordSet).toLowerCase() || c.label.toLowerCase() === String(f.chordSet).toLowerCase());
    if (i < 0 || i >= CHORD_SETS.length) throw new ToolInputError(`unknown chord set "${f.chordSet}"`, `valid: ${CHORD_SETS.map((c) => c.name).join(', ')}`);
    p.chordSet = i;
  }
  if (f.chainTo !== undefined) p.chainTo = f.chainTo;
  if (f.chainRepeat !== undefined) p.chainRepeat = f.chainRepeat;
  if (f.mfxOn !== undefined || f.mfxX !== undefined || f.mfxY !== undefined) setMfxConstant(p, f.mfxOn ?? (f.mfxX !== undefined || f.mfxY !== undefined ? true : undefined), f.mfxX, f.mfxY);
}

const patternFieldShape = {
  name: z.string().max(32).optional().describe('Pattern name (shown in the app, max ~16 chars look best)'),
  bpm: z.number().min(20).max(300).optional().describe('Tempo 20..300'),
  bars: z.number().int().min(1).max(MAX_BARS).optional().describe('Pattern length in bars (1..8, 16 steps each)'),
  beat: z.enum(BEAT_NAMES).optional().describe('Step length: sixteenth (default), thirtySecond, eighthTriplet, sixteenthTriplet'),
  swing: z.number().min(-0.75).max(0.75).optional().describe('Swing: fraction of a step the odd 16ths are delayed (0.1..0.3 = subtle..heavy)'),
  key: z.string().optional().describe('Key, optionally with scale: "A minor", "F# dorian", "Eb"'),
  scale: z.string().optional().describe('Scale name (minor, major, dorian, phrygian, minorPentatonic, blues, …)'),
  groove: z.string().optional().describe('Groove template name, fuzzy ("house push", "hip-hop", "off")'),
  grooveDepth: z.number().min(0).max(1).optional(),
  mfx: z.string().optional().describe('Effect of FX slot 1 (the master FX / touch pad), fuzzy ("reverb hall", "ping pong", "tape delay"). More slots: set_fx_slots'),
  mfxOn: z.boolean().optional().describe('Keep the master effect switched on for the whole pattern (stored as MFX motion at step 0). false clears MFX motion.'),
  mfxX: z.number().min(0).max(1).optional().describe('Touch-pad X of the master effect (see list_sounds for its meaning, e.g. delay time / reverb decay)'),
  mfxY: z.number().min(0).max(1).optional().describe('Touch-pad Y (e.g. feedback / wet level)'),
};

function slotFree(ctx: PulseContext) {
  return async () => {
    const pr = await ctx.backend().getProject();
    const i = pr.patterns.findIndex((p, k) => p === null && k > 0);
    if (i < 0) throw new ToolInputError('no empty pattern slot left', 'pass an explicit index with overwrite: true');
    return i;
  };
}

function setSound(p: Pattern, idx: number, tables: EngineTables, a: { sound?: string; filter?: string; modulation?: string; insertFx?: string; name?: string; params?: Record<string, number | string | boolean> }) {
  const part = p.parts[idx];
  const resolved: Record<string, string> = {};
  const setTable = (param: PartParamName, table: TableKey, q: string, category?: number) => {
    const e = resolveOrThrow(tables, table, q, category);
    setPartParam(part, param, e.index);
    part.tableNames[param] = e.name;
    resolved[param] = e.name;
  };
  if (a.sound) setTable('oscType', 'osc', a.sound);
  if (a.filter) setTable('filterType', 'filter', a.filter);
  if (a.modulation) setTable('modType', 'mod', a.modulation);
  if (a.insertFx) {
    if (/^(off|none)$/i.test(a.insertFx.trim())) setPartParam(part, 'ifxOn', 0);
    else { setTable('ifxType', 'ifx', a.insertFx); if (!(a.params && ('ifxOn' in a.params))) setPartParam(part, 'ifxOn', 1); }
  }
  if (a.name) part.name = a.name.slice(0, 12);
  const drum = isDrum(part, tables);
  const set: Record<string, string> = {};
  for (const [k, v] of Object.entries(a.params ?? {})) {
    const pn = resolveParamName(k);
    if (!pn) throw new ParamValueError(`unknown parameter "${k}". Valid: ${Object.keys(UNIT_HELP).join(', ')}, ampEg, mfxSend, ifxOn, mute, voiceAssign, motionSeq`);
    if (PART_PARAM_BY_NAME[pn].table) throw new ParamValueError(`set "${pn}" via sound/filter/modulation/insertFx by name`);
    setPartParam(part, pn, toEngineValue(pn, v, drum));
    set[pn] = formatParam(pn, partParam(part, pn), drum);
  }
  return { resolved, set, drum };
}

// ---- registration ------------------------------------------------------------------------

export function registerTools(server: McpServer, ctx: PulseContext) {
  // pulsebox_status ------------------------------------------------------------------------
  reg(server, 'pulsebox_status', {
    title: 'Pulsebox status',
    description: 'Shows where edits go and what is playing: mode ("live" = the Pulsebox app is connected via Agent Link and receives every edit; "headless" = edits go to <workspace>/project.pulse and you listen via render_audio), the current pattern, transport, workspace path and engine availability. Call this first.',
    input: S({}),
    output: loose({ mode: z.enum(['live', 'headless']), appConnected: z.boolean(), currentPattern: z.number(), workspace: z.string() }),
    annotations: Annot({ ro: true, idem: true }),
  }, async () => {
    const be = ctx.backend();
    const st = await be.getState();
    const pr = await be.getProject();
    const pat = pr.patterns[st.patternIndex] ?? makePattern();
    const eng = ctx.engine();
    const { source } = await ctx.tables();
    const data = {
      mode: be.mode, appConnected: !!ctx.pcp?.connected, app: ctx.pcp?.app ?? null,
      link: { url: ctx.pcp?.url ?? null, listening: !!ctx.pcp?.listening, error: ctx.pcp?.listenError ?? null, lastState: ctx.pcp?.lastState ?? null, lastUserEdit: ctx.pcp?.lastProjectChange ?? null },
      currentPattern: st.patternIndex, currentPatternName: pat.name, playing: st.playing, step: st.step,
      workspace: ctx.ws.root, projectFile: ctx.ws.projectFile,
      engine: { available: eng.available, abi: eng.abi, reason: eng.reason ?? null }, tables: source,
    };
    const lines = [
      `Mode: ${be.mode.toUpperCase()}${be.mode === 'live' ? ` — app connected (${ctx.pcp?.app?.platform ?? '?'}); edits are applied in the app (undoable) and audible live` : ' — no app connected; edits go to the project file, use render_audio to hear them'}`,
      `Current pattern: #${st.patternIndex} "${pat.name}" (${pat.bpm} BPM, ${pat.lengthBars} bar${pat.lengthBars > 1 ? 's' : ''})${st.playing ? `, playing step ${st.step}` : ', stopped'}`,
      `Workspace: ${ctx.ws.root}`,
      `Engine: ${eng.available ? `wasm ABI ${eng.abi} (render_audio available)` : `UNAVAILABLE — ${eng.reason}`}; name tables from ${source}`,
      `Live link: ${ctx.pcp ? (ctx.pcp.listening ? ctx.pcp.url : `not listening (${ctx.pcp.listenError})`) : 'disabled (PULSEBOX_LINK=0)'}`,
    ];
    if (ctx.pcp?.lastProjectChange) lines.push(`Note: the user edited pattern #${ctx.pcp.lastProjectChange.patternIndex} in the app at ${new Date(ctx.pcp.lastProjectChange.at).toISOString()} — re-read it before editing.`);
    return { text: lines.join('\n'), data };
  });

  // list_sounds ------------------------------------------------------------------------------
  reg(server, 'list_sounds', {
    title: 'List sounds, effects, scales',
    description: 'Lists everything you can choose by name: oscillators (with category kick/snare/hat/…/synth/noise), filters (low/high/band-pass), modulation types, insert effects (with what "ifxEdit" does), master effects (with what touch-pad X/Y do), grooves, arpeggiator patterns, scales and chord sets. Names are matched fuzzily elsewhere ("kick punch", "lpf 24", "reverb hall"). Use `category` to list just one table, `filter` to search, e.g. {category:"osc", filter:"kick"}.',
    input: S({
      category: z.enum(['osc', 'filter', 'mod', 'ifx', 'mfx', 'groove', 'arp', 'scales', 'chordSets']).optional(),
      filter: z.string().optional().describe('substring filter (case-insensitive), e.g. "kick", "delay"'),
    }),
    output: loose({ source: z.string() }),
    annotations: Annot({ ro: true, idem: true }),
  }, async ({ category, filter }) => {
    const { tables, source } = await ctx.tables();
    const f = (s: string) => !filter || s.toLowerCase().includes(filter.toLowerCase());
    const want = (k: string) => !category || category === k;
    const data: Record<string, unknown> = { source };
    const lines: string[] = [`Name tables (source: ${source}).`];
    if (want('osc')) {
      const items = tables.osc.filter((e) => f(e.name) || f(OSC_CATEGORIES[e.category] ?? '')).map((e) => ({ name: e.name, category: OSC_CATEGORIES[e.category] ?? String(e.category) }));
      data.osc = items;
      const by: Record<string, string[]> = {};
      for (const i of items) (by[i.category] ??= []).push(i.name);
      lines.push('OSCILLATORS (sound): ' + Object.entries(by).map(([c, n]) => `${c}: ${n.join(', ')}`).join(' | '));
      lines.push('  (drum models: decay scales the natural length, oscEdit = tone/tune; synth models: oscEdit = timbre, e.g. pulse width / detune / FM index; "sample"/"audioIn" are silent headless)');
    }
    if (want('filter')) {
      data.filter = tables.filter.filter((e) => f(e.name)).map((e) => ({ name: e.name, category: FILTER_CATEGORIES[e.category] ?? String(e.category) }));
      lines.push('FILTERS: ' + tables.filter.filter((e) => f(e.name)).map((e) => e.name).join(', '));
    }
    if (want('mod')) { data.mod = tables.mod.filter((e) => f(e.name)).map((e) => e.name); lines.push('MODULATION (modDepth/modSpeed): ' + (data.mod as string[]).join(', ')); }
    if (want('ifx')) {
      data.ifx = tables.ifx.filter((e) => f(e.name)).map((e) => ({ name: e.name, edit: ifxEditMeaning(e.name) }));
      lines.push('INSERT FX (per part, ifxEdit = amount): ' + (data.ifx as { name: string; edit: string }[]).map((e) => `${e.name} (${e.edit})`).join(', '));
    }
    if (want('mfx')) {
      data.mfx = tables.mfx.filter((e) => f(e.name)).map((e) => ({ name: e.name, ...mfxXYMeaning(e.name) }));
      lines.push('MASTER FX (parts with mfxSend on; X/Y touch pad): ' + (data.mfx as { name: string; x: string; y: string }[]).map((e) => `${e.name} [X ${e.x}; Y ${e.y}]`).join(', '));
    }
    if (want('groove')) { data.groove = tables.groove.filter((e) => f(e.name)).map((e) => e.name); lines.push('GROOVES: ' + (data.groove as string[]).join(', ')); }
    if (want('arp')) { data.arp = tables.arp.filter((e) => f(e.name)).map((e) => e.name); lines.push('ARP PATTERNS: ' + (data.arp as string[]).join(', ')); }
    if (want('scales')) { data.scales = SCALES.filter((s) => f(s.name) || f(s.label)).map((s) => ({ name: s.name, label: s.label, intervals: s.intervals })); lines.push('SCALES: ' + SCALES.map((s) => s.name).join(', ')); }
    if (want('chordSets')) { data.chordSets = CHORD_SETS.map((c) => ({ name: c.name, label: c.label })); lines.push('CHORD SETS (app chord pads): ' + CHORD_SETS.map((c) => c.name).join(', ')); }
    if (!category) lines.push(`VOICE ASSIGN: ${VOICE_ASSIGN.join(', ')} (mono2 = legato/glide, poly1/poly2 = 4 voices for chords)`);
    return { text: lines.join('\n'), data };
  });

  // list_patterns ------------------------------------------------------------------------------
  reg(server, 'list_patterns', {
    title: 'List patterns',
    description: 'Lists the used pattern slots (0..255): index, name, BPM, bars and which parts have steps. Empty slots are omitted unless includeEmpty is true.',
    input: S({ includeEmpty: z.boolean().optional() }),
    output: loose({ current: z.number(), patterns: z.array(loose({ index: z.number(), name: z.string() })) }),
    annotations: Annot({ ro: true, idem: true }),
  }, async ({ includeEmpty }) => {
    const be = ctx.backend();
    const pr = await be.getProject();
    const st = await be.getState();
    const list = pr.patterns.map((p, i) => ({ p, i })).filter(({ p }) => p || includeEmpty).map(({ p, i }) => {
      const q = p ?? makePattern();
      return { index: i, name: q.name, bpm: q.bpm, bars: q.lengthBars, empty: !p, usedParts: q.parts.map((pt, k) => (pt.steps.some(Boolean) ? `${k}:${pt.name}` : null)).filter(Boolean) };
    });
    const text = [`${list.length} pattern(s); current #${st.patternIndex}`, ...list.map((x) => `#${x.index} "${x.name}" ${x.bpm} BPM ${x.bars} bar(s)${x.empty ? ' (empty)' : ''} — ${x.usedParts.join(', ') || 'no steps'}`)].join('\n');
    return { text, data: { current: st.patternIndex, patterns: list } };
  });

  // get_pattern ----------------------------------------------------------------------------------
  reg(server, 'get_pattern', {
    title: 'Read a pattern',
    description: 'Compact, agent-readable view of a pattern: header (tempo, length, key, groove, FX slots), then for each used part its sound summary in plain units and a step grid. Drum grids: "X...x...|..." (X loud, x normal, o soft, - tie, | bar). Melodic parts: one token per step ("A1 . C2^ - . E2_"), notes as names (MIDI 60 = C4). The same notation is accepted by write_steps. Options: parts (only these), showAll (include empty parts), raw (also the full schema-v3 JSON).',
    input: S({ pattern: PatternIdx, parts: z.array(PartRef).optional(), showAll: z.boolean().optional(), raw: z.boolean().optional() }),
    output: loose({ index: z.number(), name: z.string(), bpm: z.number(), bars: z.number(), parts: z.array(loose({ part: z.number(), name: z.string() })) }),
    annotations: Annot({ ro: true, idem: true }),
  }, async ({ pattern, parts, showAll, raw }) => {
    const { index, pattern: p, tables } = await loadPattern(ctx, pattern);
    const sel = parts?.map((r) => resolvePart(p, r));
    const text = renderPatternText(p, index, tables, { parts: sel, showAll });
    const data: Record<string, unknown> = {
      ...brief(p, index), lengthSteps: lengthSteps(p), beat: p.beat, swing: p.swing, key: PITCH_CLASS_NAMES[p.key], scale: p.scale,
      mfx: tables.mfx[p.fx[0].type]?.name ?? null, fxSlots: p.fx.map((f, i) => ({ slot: i, type: tables.mfx[f.type]?.name ?? f.typeName, on: f.on, input: f.input })), lastStep: p.lastStep, groove: tables.groove[p.grooveType]?.name ?? null, loopSeconds: Math.round(loopSeconds(p) * 1000) / 1000,
      parts: p.parts.map((pt, i) => ({ part: i, name: pt.name, used: pt.steps.some(Boolean), sound: soundSummary(pt, tables), grid: partGrid(pt, p, tables), drum: isDrum(pt, tables) }))
        .filter((x) => (sel ? sel.includes(x.part) : showAll || x.used)),
    };
    if (raw) data.raw = patternToJson(p);
    return { text: raw ? `${text}\n\nRAW JSON:\n${JSON.stringify(patternToJson(p))}` : text, data };
  });

  // create_pattern --------------------------------------------------------------------------------
  reg(server, 'create_pattern', {
    title: 'Create a pattern',
    description: 'Creates a new pattern (default kit sounds, no steps) in the first free slot (or `index`) and selects it. Kit parts: 0 KICK, 1 SNARE, 2 CLAP, 3 C.HAT, 4 O.HAT, 5 TOM, 6 PERC, 7 CYMBAL, 8 RIM, 9 SHAKER, 10 BASS, 11 LEAD, 12 PAD, 13 CHORD, 14 PLUCK, 15 FX. Example: {name:"Deep House", bpm:122, bars:2, key:"A minor", swing:0.1, mfx:"reverb hall", mfxOn:true, mfxX:0.3, mfxY:0.25}. `copySoundsFrom` copies all part sounds (not steps) from another pattern.',
    input: S({
      index: z.number().int().min(0).max(PATTERN_COUNT - 1).optional().describe('Slot; default = first empty slot'),
      overwrite: z.boolean().optional().describe('Required to replace a non-empty slot'),
      copySoundsFrom: z.number().int().min(0).max(PATTERN_COUNT - 1).optional(),
      select: z.boolean().optional().describe('Make it the current pattern (default true)'),
      ...patternFieldShape,
      name: z.string().max(32).describe('Pattern name'),
    }),
    output: loose({ index: z.number(), name: z.string(), bpm: z.number(), bars: z.number() }),
    annotations: Annot({}),
  }, async (a) => {
    const be = ctx.backend();
    const { tables } = await ctx.tables();
    const index = a.index ?? (await slotFree(ctx)());
    if (!(await be.isEmptySlot(index)) && !a.overwrite) throw new ToolInputError(`slot ${index} is not empty`, 'pass overwrite: true, or omit index to use the first free slot');
    const p = makePattern({ name: a.name });
    if (a.copySoundsFrom !== undefined) {
      const src = await be.getPattern(a.copySoundsFrom);
      p.parts = clonePattern(src).parts.map((pt) => ({ ...pt, steps: new Array(MAX_STEPS).fill(null), motion: {} }));
    }
    const resolved = resolvePatternTables(p, tables);
    applyPatternFields(resolved, a, tables);
    await be.putPattern(index, resolved, { select: a.select ?? true, commit: 'loopEnd', undoLabel: 'Agent: create pattern' });
    if (a.select ?? true) await be.selectPattern(index);
    return { text: `Created pattern #${index}:\n${renderPatternText(resolved, index, tables)}`, data: brief(resolved, index) };
  });

  // update_pattern ----------------------------------------------------------------------------------
  reg(server, 'update_pattern', {
    title: 'Change pattern settings',
    description: 'Changes pattern-level settings: name, bpm, bars (1..4), beat, swing, key/scale, chordSet, groove + depth, pattern level, master effect (mfx, mfxOn/mfxX/mfxY as a constant setting stored in the pattern), chain. Only given fields change. Example: {bpm:128, swing:0.15, mfx:"ping-pong delay", mfxOn:true, mfxX:0.6, mfxY:0.35}.',
    input: S({
      pattern: PatternIdx, ...patternFieldShape,
      level: z.number().min(0).max(1).optional().describe('Pattern level 0..1 (default 0.8)'),
      chordSet: z.union([z.string(), z.number().int()]).optional().describe('App chord-pad set: triad, seventh, sus4, sus2, power, add9, sixth, spread'),
      chainTo: z.number().int().min(0).max(PATTERN_COUNT - 1).nullable().optional().describe('Pattern that follows after chainRepeat loops (null = loop forever)'),
      chainRepeat: z.number().int().min(1).max(64).optional(),
    }),
    output: PatternBrief,
    annotations: Annot({ idem: true }),
  }, async ({ pattern, ...f }) => {
    const r = await editPattern(ctx, pattern, 'pattern settings', (p, t) => applyPatternFields(p, f, t));
    return { text: `Updated #${r.index}:\n${renderPatternText(r.pattern, r.index, r.tables)}`, data: brief(r.pattern, r.index) };
  });

  // set_part_sound ------------------------------------------------------------------------------------
  reg(server, 'set_part_sound', {
    title: 'Set a part\'s sound',
    description: 'Chooses a part\'s oscillator/filter/modulation/insert effect BY NAME (fuzzy: "kick punch", "hat closed", "supersaw", "lpf 24", "lfo tri > cutoff", "distortion"; unknown names return suggestions) and sets parameters in plain units. params examples: {cutoff:"800Hz", resonance:0.4, egInt:0.5, decay:"300ms", attack:"5ms", level:"-6dB", pan:"L20", pitch:"+12st", glide:"60ms", voiceAssign:"mono2", mfxSend:true, ifxEdit:0.6, modDepth:0.3, modSpeed:"2Hz", oscEdit:0.3}. Drum decay: "x0.5".."x4" (multiple of natural length). Example: {part:"bass", sound:"saw", filter:"lpf 24", params:{cutoff:"400Hz", resonance:0.5, egInt:0.6, decay:"250ms", voiceAssign:"mono2"}}.',
    input: S({
      pattern: PatternIdx, part: PartRef,
      sound: z.string().optional().describe('Oscillator name (list_sounds category osc)'),
      filter: z.string().optional().describe('Filter type ("off", "lpf 12", "lpf 24", "hpf", "bpf"…)'),
      modulation: z.string().optional().describe('Modulation type ("off", "lfo tri > cutoff", "eg > pitch down"…)'),
      insertFx: z.string().optional().describe('Insert effect name or "off" (switches ifxOn)'),
      name: z.string().max(12).optional().describe('Rename the part'),
      params: z.record(z.string(), ParamVal).optional().describe('Parameters in plain units (see description)'),
    }),
    output: loose({ part: z.number(), sound: z.string() }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    let res!: ReturnType<typeof setSound>;
    let idx = 0;
    const r = await editPattern(ctx, a.pattern, 'set sound', (p, t) => { idx = resolvePart(p, a.part); res = setSound(p, idx, t, a); });
    const part = r.pattern.parts[idx];
    const summary = soundSummary(part, r.tables);
    return { text: `Part ${idx} ${part.name}: ${summary}${Object.keys(res.resolved).length ? `\nResolved: ${Object.entries(res.resolved).map(([k, v]) => `${k} → "${v}"`).join(', ')}` : ''}`, data: { part: idx, name: part.name, sound: summary, resolved: res.resolved, params: res.set } };
  });

  // write_steps --------------------------------------------------------------------------------------
  reg(server, 'write_steps', {
    title: 'Write steps (grid or list)',
    description: [
      'Writes a part\'s steps. Two ways:',
      '1) grid: one char per step: X loud, x normal, o soft, . off, - tie (hold previous note), | and spaces ignored. Shorter grids are repeated over the bars, e.g. {part:"kick", grid:"x...x...x...x..."} fills every bar. Multi-bar: "x...x...x...x...|x...x...x..x.x..". With `notes`, successive hits take successive notes: {part:"bass", grid:"x.x.x..x", notes:["A1","A1","C2","E2"]}. Melodic token grids: {part:"lead", grid:"A3 . C4 - E4^ . D4 C4_ | A3 - - - . . . ."} (tokens: note, chord "C3+Eb3+G3", ^ loud, _ soft, @0.6 velocity, . off, - tie).',
      '2) steps: [{step:0, notes:["C3","Eb3"], velocity:0.9, gate:0.5, tie:false}] with 0-based steps 0..127 (bar 2 starts at 16); gate is in steps (>= 1 holds the note, e.g. gate:4 = 4 steps); {step:5, on:false} clears.',
      'bar (1..8, default 1) = where the grid starts; bars = how many bars to fill (default: to the pattern end, the pattern grows if the grid is longer). Grid mode replaces the covered range unless merge:true. Notes: names with octave, MIDI 60 = C4 ("C4"), sharps/flats ok ("F#2", "Bb1") or MIDI numbers. Drums ignore notes.',
    ].join('\n'),
    input: S({
      pattern: PatternIdx, part: PartRef,
      grid: z.string().optional(),
      steps: z.array(S({ step: z.number().int().min(0).max(MAX_STEPS - 1), notes: z.array(NoteIn).max(4).optional(), velocity: z.number().min(0).max(1).optional(), gate: z.number().min(0).max(MAX_STEPS).optional().describe('Gate in steps: < 1 ends inside the step, >= 1 holds the note that many steps (legato into the next note)'), tie: z.boolean().optional(), on: z.boolean().optional() })).optional(),
      notes: z.array(z.union([NoteIn, z.array(NoteIn)])).optional().describe('Note (or chord) sequence for grid hits, cycling: ["A1","C2"] or [["C3","E3","G3"], …]'),
      note: NoteIn.optional().describe('Single default note for all grid hits'),
      bar: z.number().int().min(1).max(MAX_BARS).optional(), bars: z.number().int().min(1).max(MAX_BARS).optional(),
      gate: z.number().min(0.02).max(MAX_STEPS).optional().describe('Gate of each hit in steps (default 0.5; >= 1 = held/legato)'),
      velocity: z.number().min(0).max(1).optional().describe('Velocity for normal "x" hits (default 0.8)'),
      merge: z.boolean().optional().describe('Grid: keep existing steps where the grid has "."; list: keep other steps (default true for lists)'),
    }),
    output: loose({ part: z.number(), grid: z.string() }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    if (!a.grid && !a.steps) throw new ToolInputError('give either "grid" or "steps"');
    let idx = 0;
    let info: Record<string, unknown> = {};
    const r = await editPattern(ctx, a.pattern, 'write steps', (p, t) => {
      idx = resolvePart(p, a.part);
      const drum = isDrum(p.parts[idx], t);
      if (a.grid) {
        const notes = a.notes ?? (a.note !== undefined ? [a.note] : undefined);
        info = writeGrid(p, { part: idx, grid: a.grid, startBar: a.bar ?? 1, bars: a.bars, notes, gate: a.gate, velocity: a.velocity, merge: a.merge, isDrum: drum });
      }
      if (a.steps) writeStepList(p, idx, a.steps, drum, a.merge ?? true);
      return finishPartEdit(p, idx, drum);
    });
    const part = r.pattern.parts[idx];
    const grid = partGrid(part, r.pattern, r.tables);
    return {
      text: `Part ${idx} ${part.name} (${lengthSteps(r.pattern)} steps):\n${grid}${r.notes.length ? `\nNote: ${r.notes.join('; ')}` : ''}`,
      data: { part: idx, name: part.name, grid, hits: part.steps.slice(0, lengthSteps(r.pattern)).filter(Boolean).length, lengthBars: r.pattern.lengthBars, ...info },
    };
  });

  // write_chords ---------------------------------------------------------------------------------------
  reg(server, 'write_chords', {
    title: 'Write a chord progression',
    description: 'Turns a chord progression into steps of a poly part. "Am7 | F | C | G" = one chord per bar; "Am7 Em7 | F G" splits bars; without | each chord gets one bar; "%" repeats; slash chords "C/E"; roman numerals relative to the pattern key ("i VI III VII"). Shorter progressions repeat over the pattern. rhythm: "sustain" (default, held chords) or a grid applied per bar, e.g. "x..x..x...x..x.." (stabs) or "x-x-x-x-". Chords are voiced from baseNote (default "C3") with voice leading (max 4 notes). bassPart writes the chord roots (or slash bass) as a bassline from bassBaseNote ("C2"). Example: {progression:"Am7 | Fmaj7 | C | G", part:"chord", rhythm:"..x...x...x...x.", bassPart:"bass", bassRhythm:"x..x..x.x..x..x."}.',
    input: S({
      pattern: PatternIdx, part: PartRef.optional().describe('Default: the CHORD part (13)'),
      progression: z.string().min(1),
      rhythm: z.string().optional(), baseNote: NoteIn.optional(), velocity: z.number().min(0).max(1).optional(), gate: z.number().min(0.02).max(MAX_STEPS).optional(),
      bar: z.number().int().min(1).max(MAX_BARS).optional(), bars: z.number().int().min(1).max(MAX_BARS).optional(), voiceLead: z.boolean().optional(),
      bassPart: PartRef.optional(), bassBaseNote: NoteIn.optional(), bassRhythm: z.string().optional(),
    }),
    output: loose({ part: z.number(), chords: z.array(loose({ chord: z.string(), startStep: z.number() })) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    let idx = 13;
    let bassIdx: number | undefined;
    let out!: ReturnType<typeof writeChords>;
    const r = await editPattern(ctx, a.pattern, 'write chords', (p, t) => {
      idx = a.part !== undefined ? resolvePart(p, a.part) : resolvePart(p, 'chord');
      if (isDrum(p.parts[idx], t)) throw new ToolInputError(`part ${idx} (${p.parts[idx].name}) is a drum sound`, 'pick a synth part (e.g. "chord", "pad") or change its sound first');
      bassIdx = a.bassPart !== undefined ? resolvePart(p, a.bassPart) : undefined;
      out = writeChords(p, {
        part: idx, progression: a.progression, baseNote: parseNote(a.baseNote ?? 'C3'), rhythm: a.rhythm, velocity: a.velocity, gate: a.gate,
        startBar: a.bar ?? 1, bars: a.bars, voiceLead: a.voiceLead, bassPart: bassIdx, bassBaseNote: a.bassBaseNote !== undefined ? parseNote(a.bassBaseNote) : undefined, bassRhythm: a.bassRhythm,
        isDrumBass: bassIdx !== undefined ? isDrum(p.parts[bassIdx], t) : false,
      });
      return out.notes;
    });
    const chords = out.spans.map((s) => ({ ...s, notes: s.notes.map(noteName) }));
    const lines = [`Chords on part ${idx} ${r.pattern.parts[idx].name}: ${chords.map((c) => `${c.chord}@${c.startStep}=${c.notes.join('+')}`).join('  ')}`, partGrid(r.pattern.parts[idx], r.pattern, r.tables)];
    if (bassIdx !== undefined) lines.push(`Bass on part ${bassIdx}: ${partGrid(r.pattern.parts[bassIdx], r.pattern, r.tables)}`);
    if (r.notes.length) lines.push(`Note: ${r.notes.join('; ')}`);
    return { text: lines.join('\n'), data: { part: idx, chords, bassPart: bassIdx ?? null, lengthBars: r.pattern.lengthBars } };
  });

  // write_motion -------------------------------------------------------------------------------------------
  reg(server, 'write_motion', {
    title: 'Write a motion sequence',
    description: 'Automates a parameter per step (the app\'s motion sequence). target = a part (param: cutoff, resonance, egInt, level, pan, pitch, oscEdit, modDepth, modSpeed, attack, decay, mfxSend, ifxOn, ifxEdit) or "mfx" (param: x, y, on — master-effect touch pad). Either points [{step, value}] or a curve {from, to, shape: linear|exp|log|sine|triangle|square|random, start, end, cycles}. Values in plain units like set_part_sound ("300Hz", "-6dB", 0.4). mode: smooth (interpolated, default) or hold (latched per step). Replaces the lane unless replace:false. Examples: {target:"bass", param:"cutoff", curve:{from:"200Hz", to:"3kHz", shape:"exp", start:0, end:31}}; {target:"mfx", param:"y", points:[{step:0,value:0},{step:28,value:0.8}]}.',
    input: S({
      pattern: PatternIdx,
      target: z.union([PartRef, z.literal('mfx')]).describe('A part, or "mfx" = FX slot 1 (use fxSlot for slots 2..8)'),
      fxSlot: z.number().int().min(1).max(8).optional().describe('With target "mfx": FX slot 1..8 (default 1)'),
      param: z.string(),
      points: z.array(S({ step: z.number().int().min(0).max(MAX_STEPS - 1), value: ParamVal })).optional(),
      curve: S({ from: ParamVal, to: ParamVal, shape: z.enum(CURVE_SHAPES as [string, ...string[]]), start: z.number().int().min(0).max(MAX_STEPS - 1).optional(), end: z.number().int().min(0).max(MAX_STEPS - 1).optional(), cycles: z.number().min(0.25).max(32).optional(), seed: z.number().int().optional() }).optional(),
      mode: z.enum(['smooth', 'hold']).optional(),
      replace: z.boolean().optional(),
    }),
    output: loose({ lane: z.string(), points: z.array(loose({ step: z.number(), value: z.number() })) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    let out!: ReturnType<typeof writeMotion>;
    let target: number | 'mfx' = 'mfx';
    const r = await editPattern(ctx, a.pattern, 'write motion', (p, t) => {
      target = a.target === 'mfx' ? 'mfx' : resolvePart(p, a.target);
      const param = target === 'mfx' ? a.param : resolveParamName(a.param);
      if (!param) throw new ToolInputError(`unknown parameter "${a.param}"`);
      out = writeMotion(p, { target, fxSlot: a.fxSlot ? a.fxSlot - 1 : undefined, param, points: a.points, curve: a.curve as any, mode: a.mode, replace: a.replace, isDrum: target === 'mfx' ? false : isDrum(p.parts[target], t) });
      return out.notes;
    });
    const where = target === 'mfx' ? `FX slot ${a.fxSlot ?? 1}` : `part ${target} ${r.pattern.parts[target].name}`;
    const shown = out.points.length > 16 ? out.points.filter((_, i) => i % Math.ceil(out.points.length / 16) === 0) : out.points;
    return {
      text: `Motion ${out.lane} on ${where}: ${out.points.length} points (${shown.map((x) => `${x.step}:${x.value.toFixed(3)}`).join(' ')})${r.notes.length ? `\nNote: ${r.notes.join('; ')}` : ''}`,
      data: { target: target === 'mfx' ? 'mfx' : target, lane: out.lane, points: out.points },
    };
  });

  // copy_pattern -------------------------------------------------------------------------------------------
  reg(server, 'copy_pattern', {
    title: 'Copy a pattern',
    description: 'Copies a pattern to another slot ("Save as…"), e.g. to make a variation: {from:0, to:1, name:"Drop B"}. Refuses to overwrite a used slot unless overwrite:true.',
    input: S({ from: z.number().int().min(0).max(PATTERN_COUNT - 1), to: z.number().int().min(0).max(PATTERN_COUNT - 1), name: z.string().max(32).optional(), overwrite: z.boolean().optional(), select: z.boolean().optional() }),
    output: PatternBrief,
    annotations: Annot({}),
  }, async (a) => {
    const be = ctx.backend();
    if (!(await be.isEmptySlot(a.to)) && !a.overwrite) throw new ToolInputError(`slot ${a.to} is not empty`, 'pass overwrite: true');
    const p = await be.getPattern(a.from);
    if (a.name) p.name = a.name;
    await be.putPattern(a.to, p, { select: a.select, undoLabel: 'Agent: copy pattern' });
    if (a.select) await be.selectPattern(a.to);
    return { text: `Copied #${a.from} → #${a.to} "${p.name}"`, data: brief(p, a.to) };
  });

  // clear_part --------------------------------------------------------------------------------------------
  reg(server, 'clear_part', {
    title: 'Clear a part',
    description: 'Clears a part\'s steps ("steps"), its motion ("motion"), both ("all", default), or resets its sound to the default kit ("sound"). Optional bar (1..8) clears only that bar\'s steps.',
    input: S({ pattern: PatternIdx, part: PartRef, what: z.enum(['steps', 'motion', 'all', 'sound']).optional(), bar: z.number().int().min(1).max(MAX_BARS).optional() }),
    output: loose({ part: z.number(), cleared: z.string() }),
    annotations: Annot({ destructive: true, idem: true }),
  }, async (a) => {
    let idx = 0;
    const what = a.what ?? 'all';
    const r = await editPattern(ctx, a.pattern, `clear ${what}`, (p, t) => {
      idx = resolvePart(p, a.part);
      const part = p.parts[idx];
      if (what === 'steps' || what === 'all') {
        const [s, e] = a.bar ? [(a.bar - 1) * 16, a.bar * 16] : [0, MAX_STEPS];
        for (let k = s; k < e; k++) part.steps[k] = null;
      }
      if (what === 'motion' || what === 'all') { part.motion = {}; setPartParam(part, 'motionSeq', 0); }
      if (what === 'sound') {
        const def = resolvePatternTables(makePattern({ parts: defaultKitParts() }), t).parts[idx];
        p.parts[idx] = { ...def, steps: part.steps, motion: part.motion };
      }
    });
    return { text: `Cleared ${what} of part ${idx} ${r.pattern.parts[idx].name}${a.bar ? ` (bar ${a.bar})` : ''}.`, data: { part: idx, cleared: what } };
  });

  // delete_pattern / init_pattern -----------------------------------------------------------------------------
  reg(server, 'delete_pattern', {
    title: 'Delete a pattern',
    description: 'Empties a pattern slot (it becomes an unused INIT slot). In live mode this is one undo step in the app.',
    input: S({ index: z.number().int().min(0).max(PATTERN_COUNT - 1) }),
    output: loose({ index: z.number(), deleted: z.boolean() }),
    annotations: Annot({ destructive: true, idem: true }),
  }, async ({ index }) => {
    await ctx.backend().clearSlot(index);
    return { text: `Pattern #${index} deleted (slot is empty).`, data: { index, deleted: true } };
  });

  reg(server, 'init_pattern', {
    title: 'Reset a pattern to INIT',
    description: 'Resets a pattern to the INIT state (default kit sounds, no steps, 120 BPM, 1 bar) but keeps the slot in use, optionally with a new name.',
    input: S({ index: z.number().int().min(0).max(PATTERN_COUNT - 1), name: z.string().max(32).optional() }),
    output: PatternBrief,
    annotations: Annot({ destructive: true, idem: true }),
  }, async ({ index, name }) => {
    const { tables, source } = await ctx.tables();
    let p = makePattern({ name: name ?? 'INIT' });
    if (source !== 'fallback') p = resolvePatternTables(p, tables);
    await ctx.backend().putPattern(index, p, { undoLabel: 'Agent: init pattern' });
    return { text: `Pattern #${index} reset to INIT "${p.name}".`, data: brief(p, index) };
  });

  // play / stop / play_notes -----------------------------------------------------------------------------------
  const needLive = (what: string) => {
    if (ctx.backend().mode !== 'live' || !ctx.live) throw new BackendError(`${what} needs the Pulsebox app (live mode); no app is connected`, 'use render_audio to render and analyse the pattern headless, or call link_app for how to connect the app');
    return ctx.live;
  };
  reg(server, 'play', {
    title: 'Play (live)',
    description: 'Starts playback in the connected Pulsebox app (optionally switching to `pattern` first, at loop end). Headless mode returns an error — use render_audio instead.',
    input: S({ pattern: PatternIdx }),
    output: loose({ playing: z.boolean() }),
    annotations: Annot({ idem: true, open: true }),
  }, async ({ pattern }) => {
    const live = needLive('play');
    if (pattern !== undefined) await live.selectPattern(pattern);
    await live.play();
    return { text: `Playing${pattern !== undefined ? ` pattern #${pattern}` : ''} in the app.`, data: { playing: true, pattern: pattern ?? null } };
  });
  reg(server, 'stop', {
    title: 'Stop (live)',
    description: 'Stops playback in the connected Pulsebox app. Headless mode returns an error.',
    input: S({}),
    output: loose({ playing: z.boolean() }),
    annotations: Annot({ idem: true, open: true }),
  }, async () => {
    await needLive('stop').stop();
    return { text: 'Stopped.', data: { playing: false } };
  });
  reg(server, 'play_notes', {
    title: 'Audition notes (live)',
    description: 'Plays notes on a part in the connected app to audition a sound, e.g. {part:"pad", notes:["A3","C4","E4"], velocity:0.8, durationMs:1500}. Headless mode returns an error (render a pattern instead).',
    input: S({ part: PartRef, notes: z.array(NoteIn).min(1).max(4), velocity: z.number().min(0).max(1).optional(), durationMs: z.number().int().min(10).max(10000).optional() }),
    output: loose({ part: z.number(), notes: z.array(z.number()) }),
    annotations: Annot({ ro: true, open: true }),
  }, async (a) => {
    const live = needLive('play_notes');
    const p = await ctx.backend().getPattern(await currentIndex(ctx));
    const part = resolvePart(p, a.part);
    const notes = a.notes.map((n) => parseNote(n));
    await live.playNotes(part, notes, a.velocity ?? 0.8, a.durationMs ?? 800);
    return { text: `Played ${notes.map(noteName).join('+')} on part ${part}.`, data: { part, notes } };
  });

  // render_audio -------------------------------------------------------------------------------------------------
  reg(server, 'render_audio', {
    title: 'Render & analyse audio',
    description: 'Renders the pattern offline with the real Pulsebox engine (same WebAssembly as the app) to a WAV in <workspace>/renders and ANALYSES it so you can "hear": loudness (LUFS), peak/true peak, clipping, RMS per bar, spectral balance low(<250 Hz)/mid/high(>4 kHz) + centroid, onset count/steps, stereo width/correlation — plus hints. Returns a resource link pulsebox://renders/{id}.wav. Options: loops (default 2), tailSeconds (release tail, default 1), solo/mute parts for this render only, mfx {on,x,y} = touch-pad state held during the render (pattern MFX motion overrides it). Typical loop: write → render_audio → read hints → adjust levels/filters → render again. Limits: ≤ 64 bars and ≤ 10 min.',
    input: S({
      pattern: PatternIdx,
      loops: z.number().int().min(1).max(32).optional(),
      tailSeconds: z.number().min(0).max(10).optional(),
      solo: z.array(PartRef).optional(), mute: z.array(PartRef).optional(),
      mfx: S({ on: z.boolean(), x: z.number().min(0).max(1).optional(), y: z.number().min(0).max(1).optional() }).optional(),
      format: z.enum(['pcm16', 'float32']).optional(),
      name: z.string().max(40).optional().describe('Label used in the file name'),
    }),
    output: loose({ id: z.string(), uri: z.string(), file: z.string(), analysis: loose({ loudnessLufs: z.number(), peakDbfs: z.number() }) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    const { index, pattern: p, tables, source } = await loadPattern(ctx, a.pattern);
    if (source === 'fallback') throw new ToolInputError(`the engine is not available: ${ctx.engine().reason}`, 'rebuild the wasm (ABI 3) and run npm run build');
    const loops = a.loops ?? 2;
    if (p.lengthBars * loops > 64) throw new ToolInputError(`render too long: ${p.lengthBars * loops} bars (max 64)`, 'use fewer loops, or arrange_song + render_song for whole tracks');
    if (loopSeconds(p) * loops + (a.tailSeconds ?? 1) > 600) throw new ToolInputError('render longer than 10 minutes');
    const pr = await ctx.backend().getProject();
    const solo = a.solo?.map((r) => resolvePart(p, r));
    const mute = a.mute?.map((r) => resolvePart(p, r));
    const t0 = Date.now();
    const r = renderPattern(p, tables, { loops, tailSeconds: a.tailSeconds ?? 1, mfx: a.mfx, solo, mute, settings: pr.settings, samples: ctx.loadSamples(pr, [p], tables) });
    const ms = Date.now() - t0;
    const an = analyze(r.audio, { sampleRate: r.sampleRate, barFrames: r.barFrames, stepFrames: r.stepFrames, loopFrames: r.loopFrames * loops });
    // onsets folded onto one loop for comparison with the grid
    const stepsInLoop = an.onsets.steps ? [...new Set(an.onsets.steps.map((s) => s % lengthSteps(p)))].sort((x, y) => x - y) : [];
    const id = ctx.newRenderId(index, a.name ?? p.name);
    const file = path.join(ctx.ws.rendersDir, `${id}.wav`);
    const wav = encodeWav(r.audio, 2, r.sampleRate, a.format ?? 'pcm16');
    ctx.ws.writeAtomic(file, wav);
    const seconds = Math.round((r.frames / r.sampleRate) * 100) / 100;
    ctx.renders.set(id, { id, file, patternIndex: index, patternName: p.name, createdAt: new Date().toISOString(), seconds, bytes: wav.length });
    const uri = `pulsebox://renders/${id}.wav`;
    const warn = r.silentSampleParts.length ? `\nWarning: part(s) ${r.silentSampleParts.join(', ')} use a sample oscillator without a loaded sample (or audio in) — silent headless; use load_sample to put a workspace audio file into the part.` : '';
    const text = `Rendered #${index} "${p.name}": ${loops} loop(s), ${seconds} s in ${ms} ms → ${ctx.ws.relative(file)} (${uri})\n${summarize(an)}\nOnset steps (folded to one loop): ${stepsInLoop.join(' ') || '-'}${warn}`;
    return {
      text,
      data: { id, uri, file, seconds, sampleRate: r.sampleRate, loops, renderMs: ms, analysis: { ...an, onsets: { ...an.onsets, times: an.onsets.times.slice(0, 256) }, onsetStepsInLoop: stepsInLoop }, silentSampleParts: r.silentSampleParts },
      extra: [{ type: 'resource_link', uri, name: `${id}.wav`, mimeType: 'audio/wav', description: `Render of pattern #${index} "${p.name}" (${seconds} s)` }],
    };
  });

  // analyze_pattern ---------------------------------------------------------------------------------------------------
  reg(server, 'analyze_pattern', {
    title: 'Analyse a pattern musically',
    description: 'Musical (symbolic) analysis without rendering: density per part, note range, notes outside the pattern key/scale, chords on mono parts, semitone clashes between parts, kick/bass collisions, muted/inaudible/silent parts.',
    input: S({ pattern: PatternIdx }),
    output: loose({ key: z.string(), parts: z.array(loose({ part: z.number(), name: z.string() })), issues: z.array(z.string()) }),
    annotations: Annot({ ro: true, idem: true }),
  }, async ({ pattern }) => {
    const { index, pattern: p, tables } = await loadPattern(ctx, pattern);
    const an = analyzePatternMusic(p, tables);
    const lines = [`#${index} "${p.name}" — key ${an.key}, ${an.partsUsed} parts used, ${an.hitsPerBar} hits/bar`];
    for (const pa of an.parts) {
      lines.push(`[${pa.part}] ${pa.name}: ${pa.hits} hits (${pa.densityPct}% of steps)${pa.range ? `, range ${pa.range.low}..${pa.range.high}` : ''}${pa.chordSteps ? `, ${pa.chordSteps} chord steps` : ''}${pa.outOfScale.length ? `, out of scale: ${pa.outOfScale.slice(0, 6).map((o) => `${o.note}@${o.step}`).join(' ')}` : ''}${pa.issues.length ? ` — ${pa.issues.join('; ')}` : ''}`);
    }
    if (an.issues.length) lines.push('Issues: ' + an.issues.join(' | '));
    else lines.push('No issues found.');
    return { text: lines.join('\n'), data: an as unknown as Record<string, unknown> };
  });

  // export / import ------------------------------------------------------------------------------------------------------
  reg(server, 'export_project', {
    title: 'Export .pulse file',
    description: 'Writes the project (or a single pattern with `pattern`) as a .pulse JSON file (schema v3, loads in the app via Import) inside the workspace, e.g. {file:"projects/my_song.pulse"} or {file:"exports/drop.pulse", pattern:3}. Paths are relative to the workspace.',
    input: S({ file: z.string().min(1), pattern: z.number().int().min(0).max(PATTERN_COUNT - 1).optional(), overwrite: z.boolean().optional() }),
    output: loose({ file: z.string(), bytes: z.number() }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    const abs = ctx.ws.resolve(a.file, { ext: ['.pulse', '.json'] });
    if (fs.existsSync(abs) && !a.overwrite) throw new ToolInputError(`${a.file} exists`, 'pass overwrite: true');
    const json = a.pattern !== undefined ? patternFileJson(await ctx.backend().getPattern(a.pattern)) : projectToJson(await ctx.backend().getProject());
    const s = JSON.stringify(json, null, 1);
    ctx.ws.writeAtomic(abs, s);
    return { text: `Exported ${a.pattern !== undefined ? `pattern #${a.pattern}` : 'project'} to ${abs}`, data: { file: abs, bytes: Buffer.byteLength(s), type: a.pattern !== undefined ? 'pattern' : 'project' } };
  });

  reg(server, 'import_project', {
    title: 'Import .pulse file',
    description: 'Reads a .pulse file from the workspace. With `into` (slot), a pattern file — or the current pattern of a project file — replaces that pattern (works live and headless). Without `into`, a project file REPLACES the whole headless project (not available in live mode; the app imports projects itself).',
    input: S({ file: z.string().min(1), into: z.number().int().min(0).max(PATTERN_COUNT - 1).optional() }),
    output: loose({ imported: z.string() }),
    annotations: Annot({ destructive: true }),
  }, async (a) => {
    const abs = ctx.ws.resolve(a.file, { ext: ['.pulse', '.json'] });
    if (!fs.existsSync(abs)) throw new ToolInputError(`file not found: ${a.file} (workspace ${ctx.ws.root})`);
    const raw = JSON.parse(fs.readFileSync(abs, 'utf8'));
    if (a.into !== undefined) {
      const p = patternFromFileJson(raw);
      await ctx.backend().putPattern(a.into, p, { undoLabel: 'Agent: import pattern' });
      return { text: `Imported pattern "${p.name}" into #${a.into}.`, data: { imported: 'pattern', index: a.into, name: p.name } };
    }
    if (ctx.backend().mode === 'live') throw new ToolInputError('replacing the whole project is not possible in live mode', 'pass `into` to import a single pattern, or import the project in the app');
    const pr = projectFromJson(raw);
    ctx.headless.replaceProject(pr);
    const used = pr.patterns.filter(Boolean).length;
    return { text: `Imported project with ${used} pattern(s) from ${a.file}.`, data: { imported: 'project', patterns: used } };
  });

  // link_app --------------------------------------------------------------------------------------------------------------
  reg(server, 'link_app', {
    title: 'Live link with the app',
    description: 'Explains how to connect the Pulsebox app (Agent Link) so edits are heard live, and shows the link status.',
    input: S({}),
    output: loose({ connected: z.boolean(), url: z.string().nullable() }),
    annotations: Annot({ ro: true, idem: true }),
  }, async () => {
    const p = ctx.pcp;
    const lines = [
      p?.connected ? `CONNECTED: ${p.app?.app} ${p.app?.version ?? ''} on ${p.app?.platform ?? '?'} since ${p.app?.connectedAt}` : 'Not connected.',
      `Link endpoint: ${p ? p.url : 'disabled (PULSEBOX_LINK=0)'}${p && !p.listening ? ` — NOT listening: ${p.listenError}` : ''}`,
      'To connect: open Pulsebox (web or desktop) on this computer → Settings → "Agent Link" → on. The app connects to the endpoint above; this server then switches to live mode automatically.',
      p && (process.env.PULSEBOX_LINK_TOKEN ? 'A pairing token is required: enter the value of PULSEBOX_LINK_TOKEN in the app.' : 'No pairing token configured (set PULSEBOX_LINK_TOKEN to require one).'),
      'Live mode: every edit becomes one undo step in the app; play/stop/play_notes control the app; renders and analysis still run headless on the app\'s pattern.',
    ].filter(Boolean) as string[];
    return { text: lines.join('\n'), data: { connected: !!p?.connected, url: p?.url ?? null, listening: !!p?.listening, app: p?.app ?? null, tokenRequired: !!process.env.PULSEBOX_LINK_TOKEN } };
  });

  registerStudioTools(server, ctx);
}
