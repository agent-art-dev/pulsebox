// Song/mix tools (docs/MCP.md): set_fx_slots,
// arrange_song / list_songs / get_song, render_song, render_stems, mix_check,
// load_sample. Song folders follow the workspace layout:
// songs/<song>/{song.json, mix.wav, stems/NN_<part>.wav, stems/manifest.json}.

import fs from 'node:fs';
import path from 'node:path';
import * as z from 'zod/v4';
import type { McpServer } from '@modelcontextprotocol/server';
import { STUDIO_KEY, type PulseContext } from '../context.js';
import { FX_SLOTS_MAX, MAX_SAMPLES, NUM_PARTS, OSC_CATEGORIES, PATTERN_COUNT, SONG_COUNT, PART_PARAM_BY_NAME } from '../domain/constants.js';
import {
  addedFxSlot, clampFxInput, loopTicks, loopSecondsAt, partParam, patternAt, playableSteps, setPartParam, songBlocks, makeSong, makePosition, ticksPerStep,
  type Pattern, type Project, type Song, type SongEvent, type SongPosition, type Json,
} from '../domain/model.js';
import { PITCH_CLASS_NAMES, parseNote, noteName } from '../domain/music.js';
import { resolveOrThrow, resolveTable, type EngineTables } from '../domain/tables.js';
import { resolvePart, isDrum } from '../domain/describe.js';
import { toEngineValue, formatParam } from '../domain/params.js';
import { renderPattern, renderSong, resolvePatternTables, songTimeline, positionBpm, type SongRenderResult } from '../engine/render.js';
import { rangeStats, lowBandBlocksDb } from '../audio/analysis.js';
import { encodeWav, type WavFormat } from '../audio/wav.js';
import { slugify } from '../backends/workspace.js';
import { ToolInputError } from './errors.js';
import { S, loose, Annot, reg } from './toolkit.js';

const PartRef = z.union([z.number().int().min(0).max(15), z.string().min(1)]).describe('Part index 0..15 or a part name/role ("kick", "bass", "lead"…)');
const PatternIdx = z.number().int().min(0).max(PATTERN_COUNT - 1).optional().describe('Pattern slot 0..255 (default: current pattern)');
const SongRef = z.union([z.number().int().min(0).max(SONG_COUNT - 1), z.string().min(1)]).describe('Song slot 0..63, "S01".."S64", or the song name');
const ParamVal = z.union([z.number(), z.string()]);
const Format = z.enum(['float32', 'pcm24', 'pcm16']).optional().describe('WAV sample format (default float32)');
const r1 = (x: number) => Math.round(x * 10) / 10;
const r2 = (x: number) => Math.round(x * 100) / 100;
const patternLabel = (i: number) => `${String.fromCharCode(65 + Math.floor(i / 64))}${String((i % 64) + 1).padStart(2, '0')}`;
const songLabel = (i: number) => `S${String(i + 1).padStart(2, '0')}`;

// ---- roles ------------------------------------------------------------------------

export const ROLES = ['kick', 'snare', 'clap', 'hats', 'perc', 'cymbal', 'bass', 'lead', 'pad', 'chord', 'pluck', 'vocal', 'fx', 'other'] as const;
export type Role = (typeof ROLES)[number];
const ROLE_RULES: [RegExp, Role][] = [
  [/kick|\bbd\b|bassdrum|gabb?a|tekk ?kick/i, 'kick'], [/snare|\bsd\b/i, 'snare'], [/clap|\bcp\b/i, 'clap'],
  [/hat|\bhh\b|\bchh\b|\bohh\b/i, 'hats'], [/cymbal|crash|ride/i, 'cymbal'],
  [/perc|tom|rim|shaker|conga|bongo|cowbell|clave|tamb|agogo|timbale|wood ?block|triangle ding/i, 'perc'],
  [/vox|vocal|voice|choir|formant|talk/i, 'vocal'], [/bass|\bsub\b|reese|808/i, 'bass'], [/pad|string|warm|glass pad|granular/i, 'pad'],
  [/chord|keys|stab|piano|organ|e-?piano|\bep\b/i, 'chord'], [/pluck|arp|bell|mallet/i, 'pluck'],
  [/lead|zaag|hook|melody|hoover|saw lead|supersaw|acid/i, 'lead'], [/\bfx\b|sfx|noise|riser|sweep|impact|laser|zap|crackle/i, 'fx'],
];
const CAT_ROLE: Record<number, Role> = { 0: 'kick', 1: 'snare', 2: 'hats', 3: 'clap', 4: 'perc', 5: 'perc', 6: 'cymbal', 8: 'fx' };

/** Stem role from the part name, then the oscillator name, then its category. */
export function inferRole(part: Pattern['parts'][number], tables: EngineTables): Role {
  for (const [re, role] of ROLE_RULES) if (re.test(part.name)) return role;
  const osc = tables.osc[Math.round(partParam(part, 'oscType'))];
  if (osc) {
    for (const [re, role] of ROLE_RULES) if (re.test(osc.name)) return role;
    if (CAT_ROLE[osc.category]) return CAT_ROLE[osc.category];
    if (osc.category === 7) return 'lead';
  }
  return 'other';
}
const KEY_ROLES: Role[] = ['bass', 'lead', 'vocal'];

// ---- song helpers -----------------------------------------------------------------------

interface BlockSpec {
  pattern: number; repeats: number; mute?: (number | string)[]; solo?: (number | string)[]; transpose?: number; bpm?: number; label?: string;
  filter?: { part: number | string; from: number | string; to: number | string };
}
interface SongMeta {
  version: 1; song: string; name: string; index: number; createdAt: string; updatedAt: string;
  blocks: (BlockSpec & { index: number; startPosition: number; startBar: number; bars: number; startSec: number; seconds: number; patternName: string; mutedParts: number[] })[];
  bars: number; seconds: number; positions: number; events: number;
}

function readSongMeta(ctx: PulseContext, slug: string): SongMeta | null {
  try { return JSON.parse(fs.readFileSync(path.join(ctx.ws.songDir(slug), 'song.json'), 'utf8')) as SongMeta; } catch { return null; }
}

function allSongMetas(ctx: PulseContext): SongMeta[] {
  try {
    return fs.readdirSync(ctx.ws.songsDir).map((d) => readSongMeta(ctx, d)).filter((m): m is SongMeta => !!m && typeof m.index === 'number');
  } catch { return []; }
}

async function findSong(ctx: PulseContext, ref: number | string | undefined, pr: Project): Promise<{ index: number; song: Song; slug: string; meta: SongMeta | null }> {
  const be = ctx.backend();
  const used = (i: number) => !!pr.songs[i]?.positions.length;
  let index = -1;
  if (ref === undefined) index = used(pr.currentSongIndex) ? pr.currentSongIndex : pr.songs.findIndex((_, i) => used(i));
  else if (typeof ref === 'number') index = ref;
  else {
    const s = ref.trim();
    const m = /^s(\d{1,2})$/i.exec(s);
    if (m) index = Number(m[1]) - 1;
    else {
      const slug = slugify(s);
      const meta = allSongMetas(ctx).find((x) => x.song === slug || x.name.toLowerCase() === s.toLowerCase());
      index = meta ? meta.index : pr.songs.findIndex((x) => !!x && (x.name.toLowerCase() === s.toLowerCase() || slugify(x.name) === slug));
    }
  }
  if (index < 0 || index >= SONG_COUNT) throw new ToolInputError(`song ${ref === undefined ? '(none)' : `"${ref}"`} not found`, 'call list_songs, or create one with arrange_song');
  const song = (await be.getSong(index)) ?? pr.songs[index];
  if (!song || !song.positions.length) throw new ToolInputError(`song slot ${index} (${songLabel(index)}) is empty`, 'create it with arrange_song');
  const meta = allSongMetas(ctx).find((x) => x.index === index && x.positions === song.positions.length) ?? null;
  return { index, song, slug: meta?.song ?? slugify(song.name), meta };
}

/** Song blocks with timing and labels (song.json labels when it matches). */
function songSections(pr: Project, song: Song, meta: SongMeta | null) {
  const starts = songTimeline(song, (k) => patternAt(pr, song.positions[k].pattern));
  let bar = 0;
  const blocks = songBlocks(song);
  const metaOk = meta && meta.blocks.length === blocks.length && meta.blocks.every((b, i) => b.pattern === blocks[i].position.pattern && b.repeats === blocks[i].repeats);
  return blocks.map((b, i) => {
    const p = patternAt(pr, b.position.pattern);
    const bars = p.lengthBars * b.repeats;
    const label = (metaOk ? meta!.blocks[i].label : undefined) ?? (p.name.toLowerCase() || patternLabel(b.position.pattern));
    const out = { index: i, name: label, pattern: b.position.pattern, patternName: p.name, start: b.start, repeats: b.repeats, startBar: bar, bars, startSec: r2(starts[b.start]), seconds: r2(starts[b.start + b.repeats] - starts[b.start]), transpose: b.position.noteOffset, bpm: positionBpm(song, b.start, p), mutes: b.position.mutes };
    bar += bars;
    return out;
  });
}

function songSummary(song: Song): string {
  return songBlocks(song).map((b) => `${patternLabel(b.position.pattern)}${b.repeats > 1 ? ` x${b.repeats}` : ''}${b.position.noteOffset ? `(${b.position.noteOffset > 0 ? '+' : ''}${b.position.noteOffset})` : ''}`).join(', ');
}

const fmtWav = (f?: string): WavFormat => (f === 'pcm16' || f === 'pcm24' ? f : 'float32');

// ---- registration ---------------------------------------------------------------------------

export function registerStudioTools(server: McpServer, ctx: PulseContext) {
  const needEngine = async () => {
    const t = await ctx.tables();
    if (t.source === 'fallback') throw new ToolInputError(`the engine is not available: ${ctx.engine().reason}`, 'rebuild the wasm (ABI 3) and run npm run build');
    return t.tables;
  };

  // set_fx_slots ---------------------------------------------------------------------------
  reg(server, 'set_fx_slots', {
    title: 'FX slots (count, types, routing, part targets)',
    description: [
      'Configures the pattern\'s FX slots (1..8; slot 1 = the master FX / touch pad, new patterns have 3: Delay (off, touch), Reverb Hall, BPM Delay).',
      'count: number of slots (removing a slot switches the parts that fed it to "FX off"). slots: per slot {slot:1..8, type:"reverb hall", p1:0..1, p2:0..1, on:true, input:"parts"|k} where input k (< slot) chains slot k\'s output into this slot (a slot that feeds another is not mixed directly).',
      'parts: per part {part, target: 1..8 | "off"} = which slot the part feeds (MFX send + FX select). Example: {count:4, slots:[{slot:4, type:"plate reverb", p1:0.6, p2:0.35}, {slot:3, input:2}], parts:[{part:"snare", target:4}, {part:"lead", target:2}]}. list_sounds category mfx shows the types and what P1/P2 do.',
    ].join('\n'),
    input: S({
      pattern: PatternIdx,
      count: z.number().int().min(1).max(FX_SLOTS_MAX).optional(),
      slots: z.array(S({
        slot: z.number().int().min(1).max(FX_SLOTS_MAX), type: z.string().optional(), p1: z.number().min(0).max(1).optional(), p2: z.number().min(0).max(1).optional(),
        on: z.boolean().optional(), input: z.union([z.literal('parts'), z.number().int().min(1).max(FX_SLOTS_MAX - 1)]).optional(),
      })).optional(),
      parts: z.array(S({ part: PartRef, target: z.union([z.number().int().min(1).max(FX_SLOTS_MAX), z.literal('off')]) })).optional(),
    }),
    output: loose({ pattern: z.number(), slots: z.array(loose({ slot: z.number(), type: z.string() })) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    const { tables } = await ctx.tables();
    const be = ctx.backend();
    const index = a.pattern ?? (await be.getState()).patternIndex ?? 0;
    const p = resolvePatternTables(await be.getPattern(index), tables);
    const notes: string[] = [];
    if (a.count !== undefined) {
      while (p.fx.length < a.count) {
        const f = addedFxSlot();
        const e = resolveTable(tables, 'mfx', f.typeName);
        p.fx.push(e === null ? f : { ...f, type: e, typeName: tables.mfx[e].name });
      }
      if (p.fx.length > a.count) {
        const n = a.count;
        p.fx = p.fx.slice(0, n).map((f, s) => ({ ...f, input: f.input >= n ? -1 : f.input }));
        p.parts.forEach((pt, i) => {
          if (Math.round(partParam(pt, 'fxSelect')) >= n) {
            if (partParam(pt, 'mfxSend') >= 0.5) notes.push(`part ${i} ${pt.name} fed a removed slot: now FX off`);
            setPartParam(pt, 'mfxSend', 0); setPartParam(pt, 'fxSelect', 0);
          }
          const lane = pt.motion.fxSelect;
          if (lane) pt.motion.fxSelect = lane.map((v) => (v !== null && v >= n ? null : v));
        });
      }
    }
    for (const s of a.slots ?? []) {
      const i = s.slot - 1;
      if (i >= p.fx.length) throw new ToolInputError(`slot ${s.slot} does not exist (pattern has ${p.fx.length} slots)`, `pass count:${s.slot} (max ${FX_SLOTS_MAX}) in the same call`);
      const f = { ...p.fx[i] };
      if (s.type !== undefined) { const e = resolveOrThrow(tables, 'mfx', s.type); f.type = e.index; f.typeName = e.name; }
      if (s.p1 !== undefined) f.p1 = s.p1;
      if (s.p2 !== undefined) f.p2 = s.p2;
      if (s.on !== undefined) f.on = s.on;
      if (s.input !== undefined) {
        const k = s.input === 'parts' ? -1 : s.input - 1;
        if (clampFxInput(i, k) !== k) throw new ToolInputError(`slot ${s.slot} can only take the output of a LOWER slot (1..${s.slot - 1}) or "parts"`, 'chains go upwards: slot 1 -> 2 -> 3');
        f.input = k;
      }
      p.fx[i] = f;
    }
    for (const t of a.parts ?? []) {
      const i = resolvePart(p, t.part);
      const pt = p.parts[i];
      if (t.target === 'off') setPartParam(pt, 'mfxSend', 0);
      else {
        if (t.target > p.fx.length) throw new ToolInputError(`slot ${t.target} does not exist (pattern has ${p.fx.length} slots)`, 'raise count first');
        setPartParam(pt, 'mfxSend', 1); setPartParam(pt, 'fxSelect', t.target - 1);
      }
    }
    await be.putPattern(index, p, { undoLabel: 'Agent: FX slots', commit: 'loopEnd' });
    const consumed = new Set(p.fx.map((f) => f.input).filter((k) => k >= 0));
    const slots = p.fx.map((f, s) => ({
      slot: s + 1, type: tables.mfx[f.type]?.name ?? f.typeName, p1: r2(f.p1), p2: r2(f.p2), on: f.on, input: f.input < 0 ? 'parts' : f.input + 1,
      mixed: !consumed.has(s), parts: p.parts.map((pt, i) => (partParam(pt, 'mfxSend') >= 0.5 && Math.round(partParam(pt, 'fxSelect')) === s ? `${i}:${pt.name}` : null)).filter(Boolean),
    }));
    const text = [`Pattern #${index} FX slots (${p.fx.length}):`, ...slots.map((s) => `FX${s.slot} ${s.type} P1 ${s.p1} P2 ${s.p2} ${s.on ? 'ON' : 'off (touch)'} in=${s.input}${s.mixed ? '' : ' (feeds another slot)'} ← ${s.parts.join(', ') || 'no parts'}`), ...notes].join('\n');
    return { text, data: { pattern: index, slots, notes } };
  });

  // arrange_song ---------------------------------------------------------------------------
  reg(server, 'arrange_song', {
    title: 'Arrange a song from blocks',
    description: [
      'Creates or replaces a song (the app\'s song playlist: blocks of pattern x repeats) and writes songs/<song>/song.json in the workspace.',
      'blocks: [{pattern, repeats, mute?: parts[], solo?: parts[], transpose?: -24..24 (synth parts), bpm?, label?: "intro", filter?: {part: part|"master", from, to}}]. filter = cutoff sweep over the whole block ("200Hz" -> "18kHz", or 0..1), written as song param events (also plays in the app); "master" sweeps every audible part (parts without a filter get LPF 24dB for the block).',
      'Example: {name:"Zaag Runner", blocks:[{pattern:0, repeats:4, label:"intro", solo:["kick","hats"], filter:{part:"master", from:"300Hz", to:"18kHz"}}, {pattern:1, repeats:8, label:"drop"}, {pattern:0, repeats:2, label:"outro", mute:["bass"]}]}.',
      'song (slot 0..63 or name) selects the slot; default = the song with this name, else the first empty slot. Then render_song / render_stems / mix_check.',
    ].join('\n'),
    input: S({
      name: z.string().min(1).max(48).describe('Song name (the app shows 16 chars; the folder is songs/<slug>)'),
      song: SongRef.optional(),
      blocks: z.array(S({
        pattern: z.number().int().min(0).max(PATTERN_COUNT - 1), repeats: z.number().int().min(1).max(64).optional().describe('Loops of the pattern (default 1)'),
        mute: z.array(PartRef).optional(), solo: z.array(PartRef).optional(), transpose: z.number().int().min(-24).max(24).optional(),
        bpm: z.number().min(20).max(300).optional(), label: z.string().max(32).optional(),
        filter: S({ part: z.union([PartRef, z.literal('master')]), from: ParamVal, to: ParamVal }).optional(),
      })).min(1).max(256),
      bpm: z.number().min(20).max(300).optional().describe('Song tempo; with tempoLock every block plays at it'),
      tempoLock: z.boolean().optional(),
      select: z.boolean().optional().describe('Make it the current song (default true)'),
    }),
    output: loose({ song: z.number(), slug: z.string(), blocks: z.array(loose({ pattern: z.number(), repeats: z.number() })) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    const be = ctx.backend();
    const pr = await be.getProject();
    const { tables } = await ctx.tables();
    const slug = slugify(a.name);
    let index: number;
    if (a.song !== undefined) {
      if (typeof a.song === 'number') index = a.song;
      else {
        const m = /^s(\d{1,2})$/i.exec(a.song.trim());
        index = m ? Number(m[1]) - 1 : pr.songs.findIndex((s) => !!s && s.name.toLowerCase() === a.song!.toString().toLowerCase());
        if (index < 0) index = pr.songs.findIndex((s) => !s || !s.positions.length);
      }
    } else {
      const meta = readSongMeta(ctx, slug);
      index = meta && meta.index >= 0 ? meta.index : pr.songs.findIndex((s) => !!s && s.name.toLowerCase() === a.name.slice(0, 16).toLowerCase());
      if (index < 0) index = pr.songs.findIndex((s) => !s || !s.positions.length);
    }
    if (index < 0 || index >= SONG_COUNT) throw new ToolInputError('no free song slot', 'pass song: <slot 0..63> to replace one');
    const warnings: string[] = [];
    const positions: SongPosition[] = [];
    const events: SongEvent[] = [];
    const lpf = resolveTable(tables, 'filter', 'lpf 24|lpf 24db|lpf#lowPass');
    const blocksOut: SongMeta['blocks'] = [];
    let bar = 0, sec = 0;
    for (const [bi, b] of a.blocks.entries()) {
      if (pr.patterns[b.pattern] === null) warnings.push(`block ${bi + 1}: pattern #${b.pattern} (${patternLabel(b.pattern)}) is empty (INIT)`);
      const p = resolvePatternTables(patternAt(pr, b.pattern), tables);
      const repeats = b.repeats ?? 1;
      const muteIdx = new Set<number>((b.mute ?? []).map((r) => resolvePart(p, r)));
      const soloIdx = (b.solo ?? []).map((r) => resolvePart(p, r));
      if (soloIdx.length) for (let i = 0; i < NUM_PARTS; i++) if (!soloIdx.includes(i)) muteIdx.add(i);
      const stored = p.parts.map((pt) => partParam(pt, 'mute') >= 0.5);
      let mask: number | null = null;
      if (b.mute?.length || b.solo?.length) {
        mask = 0;
        for (let i = 0; i < NUM_PARTS; i++) if (muteIdx.has(i) || (stored[i] && !soloIdx.includes(i))) mask |= 1 << i;
      }
      const start = positions.length;
      for (let r = 0; r < repeats; r++) positions.push(makePosition({ pattern: b.pattern, noteOffset: b.transpose ?? 0, bpm: b.bpm ?? null, mutes: mask, repeat: r > 0 }));
      if (positions.length > 256) throw new ToolInputError(`song too long: ${positions.length} positions (max 256 loops)`);
      if (b.filter) {
        const targets = b.filter.part === 'master'
          ? p.parts.map((pt, i) => i).filter((i) => p.parts[i].steps.some(Boolean) && !(mask !== null ? (mask >> i) & 1 : stored[i]))
          : [resolvePart(p, b.filter.part)];
        const from = toEngineValue('cutoff', b.filter.from), to = toEngineValue('cutoff', b.filter.to);
        const steps = playableSteps(p);
        const tps = ticksPerStep(p);
        const totalSteps = steps.length * repeats;
        const budget = Math.max(1, Math.ceil((totalSteps * targets.length) / 6000));
        for (const i of targets) {
          const pt = p.parts[i];
          const fname = tables.filter[Math.round(partParam(pt, 'filterType'))]?.name ?? '';
          const needFilter = /^off$/i.test(fname) || Math.round(partParam(pt, 'filterType')) === 0;
          if (pt.motion.cutoff) warnings.push(`block ${bi + 1}: part ${i} ${pt.name} has cutoff motion, which overrides the sweep on its motion steps`);
          if (b.filter.part !== 'master' && needFilter) warnings.push(`block ${bi + 1}: part ${i} ${pt.name} has no filter; the sweep adds LPF 24dB for this block`);
          for (let r = 0; r < repeats; r++) {
            if (needFilter && lpf !== null) events.push([start + r, 0, 'param', i, PART_PARAM_BY_NAME.filterType.id, lpf]);
            steps.forEach((_, k) => {
              const g = r * steps.length + k;
              if (k % budget !== 0 && g !== totalSteps - 1) return;
              const t = totalSteps > 1 ? g / (totalSteps - 1) : 1;
              events.push([start + r, Math.round(k * tps), 'param', i, PART_PARAM_BY_NAME.cutoff.id, Math.round((from + (to - from) * t) * 10000) / 10000]);
            });
          }
        }
      }
      const bpm = a.tempoLock && a.bpm ? a.bpm : b.bpm ?? p.bpm;
      const seconds = repeats * loopSecondsAt(p, bpm);
      blocksOut.push({
        index: bi, pattern: b.pattern, repeats, ...(b.mute ? { mute: b.mute } : {}), ...(b.solo ? { solo: b.solo } : {}), ...(b.transpose ? { transpose: b.transpose } : {}),
        ...(b.bpm ? { bpm: b.bpm } : {}), ...(b.label ? { label: b.label } : {}), ...(b.filter ? { filter: b.filter } : {}),
        startPosition: start, startBar: bar, bars: p.lengthBars * repeats, startSec: r2(sec), seconds: r2(seconds), patternName: p.name,
        mutedParts: mask === null ? [] : Array.from({ length: NUM_PARTS }, (_, i) => i).filter((i) => (mask! >> i) & 1),
      });
      bar += p.lengthBars * repeats;
      sec += seconds;
    }
    if (events.length > 20000) throw new ToolInputError(`too many song events (${events.length} > 20000)`, 'use fewer filter sweeps or shorter blocks');
    const first = patternAt(pr, a.blocks[0].pattern);
    const song = makeSong({ name: a.name.slice(0, 16), bpm: a.bpm ?? first.bpm, tempoLock: !!a.tempoLock, positions, events });
    await be.putSong(index, song, { undoLabel: 'Agent: arrange song', select: a.select ?? true });
    const now = new Date().toISOString();
    const old = readSongMeta(ctx, slug);
    const meta: SongMeta = { version: 1, song: slug, name: a.name, index, createdAt: old?.createdAt ?? now, updatedAt: now, blocks: blocksOut, bars: bar, seconds: r2(sec), positions: positions.length, events: events.length };
    ctx.ws.writeAtomic(path.join(ctx.ws.songDir(slug), 'song.json'), JSON.stringify(meta, null, 1));
    const text = [
      `Song ${songLabel(index)} "${song.name}" → songs/${slug}/song.json: ${blocksOut.length} blocks, ${positions.length} loops, ${bar} bars, ~${r1(sec)} s${events.length ? `, ${events.length} sweep events` : ''}.`,
      ...blocksOut.map((b) => `  ${b.index + 1}. ${b.label ?? b.patternName} = #${b.pattern} ${patternLabel(b.pattern)} "${b.patternName}" x${b.repeats} (bar ${b.startBar + 1}, ${b.bars} bars, ${b.seconds} s)${b.transpose ? ` transpose ${b.transpose}` : ''}${b.mutedParts.length ? ` muted ${b.mutedParts.join(',')}` : ''}${b.filter ? ` filter ${b.filter.part} ${b.filter.from}->${b.filter.to}` : ''}`),
      ...(warnings.length ? ['Warnings: ' + warnings.join(' | ')] : []),
      'Next: render_song (mix + per-section analysis), render_stems, mix_check.',
    ].join('\n');
    return { text, data: { song: index, label: songLabel(index), name: song.name, slug, file: `songs/${slug}/song.json`, blocks: blocksOut, bars: bar, seconds: r2(sec), positions: positions.length, events: events.length, warnings } };
  });

  // list_songs / get_song ---------------------------------------------------------------------
  reg(server, 'list_songs', {
    title: 'List songs',
    description: 'Lists the used song slots (0..63): name, blocks summary ("A01 x4, A02 x8"), loops, approximate length, and the workspace folder songs/<slug> if it was made with arrange_song.',
    input: S({}),
    output: loose({ current: z.number(), songs: z.array(loose({ index: z.number(), name: z.string() })) }),
    annotations: Annot({ ro: true, idem: true }),
  }, async () => {
    const pr = await ctx.backend().getProject();
    const metas = allSongMetas(ctx);
    const songs = pr.songs.map((s, i) => ({ s, i })).filter(({ s }) => s && s.positions.length).map(({ s, i }) => {
      const t = songTimeline(s!, (k) => patternAt(pr, s!.positions[k].pattern));
      const meta = metas.find((m) => m.index === i);
      return { index: i, label: songLabel(i), name: s!.name, summary: songSummary(s!), blocks: songBlocks(s!).length, positions: s!.positions.length, seconds: r2(t[t.length - 1]), folder: meta ? `songs/${meta.song}` : null };
    });
    const text = songs.length ? [`${songs.length} song(s); current ${songLabel(pr.currentSongIndex)}`, ...songs.map((x) => `${x.label} (#${x.index}) "${x.name}": ${x.summary} — ${x.positions} loops, ${x.seconds} s${x.folder ? ` → ${x.folder}` : ''}`)].join('\n') : 'No songs yet. Use arrange_song.';
    return { text, data: { current: pr.currentSongIndex, songs } };
  });

  reg(server, 'get_song', {
    title: 'Read a song',
    description: 'Shows a song\'s blocks (pattern, repeats, transpose, tempo, muted parts, labels from song.json), start bars/seconds and event count. song = slot 0..63, "S01" or name; default = the current song.',
    input: S({ song: SongRef.optional() }),
    output: loose({ song: z.number(), name: z.string(), blocks: z.array(loose({ pattern: z.number() })) }),
    annotations: Annot({ ro: true, idem: true }),
  }, async (a) => {
    const pr = await ctx.backend().getProject();
    const { index, song, slug, meta } = await findSong(ctx, a.song, pr);
    const secs = songSections(pr, song, meta);
    const blocks = secs.map((b) => ({ ...b, mutedParts: b.mutes === null ? [] : Array.from({ length: NUM_PARTS }, (_, i) => i).filter((i) => (b.mutes! >> i) & 1) }));
    const end = blocks.length ? blocks[blocks.length - 1].startSec + blocks[blocks.length - 1].seconds : 0;
    const text = [`${songLabel(index)} "${song.name}" (folder songs/${slug}): ${songSummary(song)} — ${song.positions.length} loops, ${r2(end)} s, ${song.events.length} events${song.tempoLock ? `, tempo lock ${song.bpm} BPM` : ''}`,
      ...blocks.map((b) => `  ${b.index + 1}. ${b.name}: #${b.pattern} ${patternLabel(b.pattern)} "${b.patternName}" x${b.repeats} — bar ${b.startBar + 1} (${b.bars} bars) @${b.startSec}s ${b.bpm} BPM${b.transpose ? ` transpose ${b.transpose}` : ''}${b.mutedParts.length ? ` muted ${b.mutedParts.join(',')}` : ''}`)].join('\n');
    return { text, data: { song: index, label: songLabel(index), name: song.name, slug, blocks, events: song.events.length, seconds: r2(end), tempoLock: song.tempoLock, bpm: song.bpm } };
  });

  // shared song render -------------------------------------------------------------------------
  async function songRender(ref: number | string | undefined, tail: number, extra: { solo?: number[]; sendsOff?: boolean; totalFrames?: number } = {}) {
    const tables = await needEngine();
    const pr = await ctx.backend().getProject();
    const f = await findSong(ctx, ref, pr);
    const pats = f.song.positions.map((p) => patternAt(pr, p.pattern));
    const samples = ctx.loadSamples(pr, pats, tables);
    const r = renderSong(pr, f.song, tables, { tailSeconds: tail, settings: pr.settings, samples, ...extra });
    return { ...f, pr, tables, r, samples };
  }

  function sectionReport(pr: Project, song: Song, meta: SongMeta | null, r: SongRenderResult) {
    const secs = songSections(pr, song, meta);
    return secs.map((s) => {
      const a = r.positionFrames[s.start], b = r.positionFrames[s.start + s.repeats] ?? r.endFrame;
      const st = rangeStats(r.audio, r.sampleRate, a, b);
      return { name: s.name, index: s.index, pattern: s.pattern, startBar: s.startBar, bars: s.bars, startSec: r2(a / r.sampleRate), seconds: r2((b - a) / r.sampleRate), lufs: st.lufs, peakDbfs: st.peakDbfs, lowPct: st.lowPct, midPct: st.midPct, highPct: st.highPct, silent: st.silent };
    });
  }

  function songWarnings(sections: ReturnType<typeof sectionReport>, overall: ReturnType<typeof rangeStats>, clipped: number, silentParts: number[]) {
    const w: string[] = [];
    const audible = sections.filter((s) => !s.silent);
    const loudest = audible.reduce((m, s) => Math.max(m, s.lufs), -200);
    const drops = audible.filter((s) => s.lufs >= loudest - 1).map((s) => s.name);
    for (const s of sections) {
      if (s.silent) w.push(`section "${s.name}" is silent`);
      else if (loudest - s.lufs > 12) w.push(`section "${s.name}" is ${r1(loudest - s.lufs)} LU quieter than the drop (${drops.join(', ')}) — raise its parts or unmute something, unless it is meant as a break`);
    }
    if (clipped > 0 || overall.peakDbfs > -0.3) w.push(`clipping / limiter: peak ${overall.peakDbfs} dBFS${clipped ? `, ${clipped} samples at full scale` : ''} — lower pattern level or part levels`);
    else if (overall.peakDbfs > -1) w.push(`peak ${overall.peakDbfs} dBFS: the master limiter is working; leave ~1 dB headroom for mastering`);
    if (overall.lufs < -24 && !overall.silent) w.push(`quiet mix (${overall.lufs} LUFS)`);
    for (const s of sections) if (!s.silent && s.lowPct > 80) w.push(`section "${s.name}": low end dominates (${s.lowPct}% < 250 Hz)`);
    if (silentParts.length) w.push(`part(s) ${silentParts.join(', ')} use a sample oscillator without a loaded sample (or audio in): silent headless — use load_sample`);
    return w;
  }

  const countClipped = (a: Float32Array) => { let c = 0; for (let i = 0; i < a.length; i++) if (Math.abs(a[i]) >= 0.999) c++; return c; };

  // render_song ----------------------------------------------------------------------------------
  reg(server, 'render_song', {
    title: 'Render a whole song',
    description: 'Renders the whole song in ONE continuous engine pass (pattern changes at block boundaries, voices and FX tails carry over, per-block mutes/transpose/sweeps applied, then tailSeconds of release) to songs/<song>/mix.wav, and analyses it: overall LUFS/peak/spectrum and per section (block): LUFS, peak, low/mid/high balance, plus warnings (sections > 12 LU quieter than the drop, clipping, silent sections/parts). Example: {song:"Zaag Runner", tailSeconds:3}.',
    input: S({ song: SongRef.optional(), tailSeconds: z.number().min(0).max(20).optional().describe('Release tail after the last loop (default 2)'), format: Format }),
    output: loose({ song: z.number(), file: z.string(), seconds: z.number(), overall: loose({ lufs: z.number(), peakDbfs: z.number() }), sections: z.array(loose({ name: z.string(), lufs: z.number() })), warnings: z.array(z.string()) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    const t0 = Date.now();
    const { index, song, slug, meta, pr, r } = await songRender(a.song, a.tailSeconds ?? 2);
    const file = path.join(ctx.ws.songDir(slug), 'mix.wav');
    ctx.ws.writeAtomic(file, encodeWav(r.audio, 2, r.sampleRate, fmtWav(a.format)));
    const overall = rangeStats(r.audio, r.sampleRate);
    const sections = sectionReport(pr, song, meta, r);
    const clipped = countClipped(r.audio);
    const warnings = songWarnings(sections, overall, clipped, r.silentParts);
    const seconds = r2(r.frames / r.sampleRate);
    const text = [
      `Rendered ${songLabel(index)} "${song.name}" → songs/${slug}/mix.wav (${seconds} s, ${r.frames} samples, tail from ${r2(r.endFrame / r.sampleRate)} s) in ${Date.now() - t0} ms.`,
      `Overall: ${overall.lufs} LUFS, peak ${overall.peakDbfs} dBFS, low/mid/high ${overall.lowPct}/${overall.midPct}/${overall.highPct}%.`,
      ...sections.map((s) => `  ${s.name} (bar ${s.startBar + 1}, ${s.seconds} s): ${s.silent ? 'SILENT' : `${s.lufs} LUFS, peak ${s.peakDbfs}, low/mid/high ${s.lowPct}/${s.midPct}/${s.highPct}%`}`),
      warnings.length ? `Warnings: ${warnings.join(' | ')}` : 'No warnings.',
    ].join('\n');
    return { text, data: { song: index, slug, file: `songs/${slug}/mix.wav`, sampleRate: r.sampleRate, lengthSamples: r.frames, seconds, endSec: r2(r.endFrame / r.sampleRate), overall: { ...overall, clippedSamples: clipped }, sections, warnings, silentParts: r.silentParts } };
  });

  // render_stems ----------------------------------------------------------------------------------
  reg(server, 'render_stems', {
    title: 'Render song stems',
    description: 'Renders one stem per used part (insert FX included, master-FX sends routed dry) plus the master-FX return as its own stem (role "fx-return", name "MFX" = mix minus all dry parts), all sample-aligned and as long as mix.wav, into songs/<song>/stems/NN_<part>.wav with stems/manifest.json (workspace contract: role, LUFS, peak, fxSend; sections, bpm, key, bars, lengthSamples). Also rewrites mix.wav. The sum of all stems equals the mix before the master limiter (reported as residual).',
    input: S({ song: SongRef.optional(), tailSeconds: z.number().min(0).max(20).optional(), format: Format, parts: z.array(PartRef).optional().describe('Only these parts (default: every part that plays)') }),
    output: loose({ song: z.number(), manifest: z.string(), stems: z.array(loose({ file: z.string(), role: z.string() })) }),
    annotations: Annot({ idem: true }),
  }, async (a) => {
    const t0 = Date.now();
    const tail = a.tailSeconds ?? 2;
    const base = await songRender(a.song, tail);
    const { index, song, slug, meta, pr, tables, r: mix } = base;
    const fmt = fmtWav(a.format);
    const dir = ctx.ws.songDir(slug);
    const T = mix.frames;
    ctx.ws.writeAtomic(path.join(dir, 'mix.wav'), encodeWav(mix.audio, 2, mix.sampleRate, fmt));
    // parts that play: steps in some position's pattern and not muted there
    const playing = new Set<number>();
    mix.patterns.forEach((p) => p.parts.forEach((pt, i) => { if (pt.steps.some(Boolean) && partParam(pt, 'mute') < 0.5) playing.add(i); }));
    let parts = [...playing].sort((x, y) => x - y);
    if (a.parts?.length) {
      const want = a.parts.map((r) => resolvePart(mix.patterns[0], r));
      parts = parts.filter((i) => want.includes(i));
    }
    const rep = mix.patterns[mix.patterns.length > 1 ? Math.floor(mix.patterns.length / 2) : 0];
    const dry = renderSong(pr, song, tables, { tailSeconds: tail, settings: pr.settings, samples: base.samples, sendsOff: true, totalFrames: T });
    try { fs.rmSync(path.join(dir, 'stems'), { recursive: true, force: true }); } catch { /* fresh */ }
    const stems: { file: string; part: number | null; name: string; role: string; lufs: number; peakDbfs: number; fxSend: boolean }[] = [];
    const sum = new Float32Array(T * 2);
    for (const i of parts) {
      const st = renderSong(pr, song, tables, { tailSeconds: tail, settings: pr.settings, samples: base.samples, sendsOff: true, solo: [i], totalFrames: T });
      const part = mix.patterns.find((p) => p.parts[i].steps.some(Boolean))?.parts[i] ?? rep.parts[i];
      const name = part.name;
      const file = `stems/${String(i).padStart(2, '0')}_${slugify(name)}.wav`;
      ctx.ws.writeAtomic(path.join(dir, file), encodeWav(st.audio, 2, st.sampleRate, fmt));
      for (let k = 0; k < sum.length; k++) sum[k] += st.audio[k];
      const stats = rangeStats(st.audio, st.sampleRate);
      const fxSend = mix.patterns.some((p) => {
        const pt = p.parts[i];
        if (partParam(pt, 'mfxSend') < 0.5 && !pt.motion.mfxSend) return false;
        const f = p.fx[Math.round(partParam(pt, 'fxSelect'))];
        return !!f && (f.on || f.motion.on.some((v) => v === true) || (pt.motion.fxSelect ?? []).some((v) => v !== null));
      });
      stems.push({ file, part: i, name, role: inferRole(part, tables), lufs: stats.silent ? -200 : stats.lufs, peakDbfs: stats.peakDbfs, fxSend });
    }
    const anySend = stems.some((s) => s.fxSend);
    const ret = new Float32Array(T * 2);
    let retPeak = 0;
    for (let k = 0; k < ret.length; k++) { ret[k] = mix.audio[k] - dry.audio[k]; retPeak = Math.max(retPeak, Math.abs(ret[k])); }
    // the return stem exists when some part sends to an FX slot that changes the sound (an OFF slot 1 passes dry)
    if (anySend && !a.parts?.length && retPeak > 3e-5) {
      const file = `stems/${String(NUM_PARTS).padStart(2, '0')}_mfx.wav`;
      ctx.ws.writeAtomic(path.join(dir, file), encodeWav(ret, 2, mix.sampleRate, fmt));
      for (let k = 0; k < sum.length; k++) sum[k] += ret[k];
      const stats = rangeStats(ret, mix.sampleRate);
      stems.push({ file, part: null, name: 'MFX', role: 'fx-return', lufs: stats.silent ? -200 : stats.lufs, peakDbfs: stats.peakDbfs, fxSend: false });
    }
    // verification: sum of stems vs mix
    let errSq = 0, mixSq = 0, maxErr = 0;
    for (let k = 0; k < sum.length; k++) { const d = sum[k] - mix.audio[k]; errSq += d * d; mixSq += mix.audio[k] * mix.audio[k]; if (Math.abs(d) > maxErr) maxErr = Math.abs(d); }
    const residualDb = mixSq > 0 ? r1(10 * Math.log10((errSq + 1e-30) / mixSq)) : 0;
    const secs = sectionReport(pr, song, meta, mix);
    const first = mix.patterns[0];
    const scale = first.scale === 'minor' || first.scale === 'major' ? first.scale : first.scale.replace(/([A-Z])/g, ' $1').toLowerCase();
    const manifest = {
      version: 1, song: slug, sampleRate: mix.sampleRate, bpm: r2(positionBpm(song, 0, first)), key: `${PITCH_CLASS_NAMES[first.key]} ${scale}`,
      bars: secs.reduce((n, s) => n + s.bars, 0), lengthSamples: T,
      sections: secs.map((s) => ({ name: s.name, startBar: s.startBar, bars: s.bars })),
      stems,
    };
    ctx.ws.writeAtomic(path.join(dir, 'stems', 'manifest.json'), JSON.stringify(manifest, null, 1));
    const text = [
      `Stems of ${songLabel(index)} "${song.name}" → songs/${slug}/stems/ (${stems.length} files, ${T} samples each, ${fmt}) in ${Date.now() - t0} ms.`,
      ...stems.map((s) => `  ${s.file}: ${s.name} [${s.role}] ${s.lufs <= -199 ? 'silent' : `${s.lufs} LUFS`}, peak ${s.peakDbfs} dBFS${s.fxSend ? ' (sends to FX: its wet part is in MFX)' : ''}`),
      `Sum of stems vs mix: residual ${residualDb} dB (max diff ${maxErr.toExponential(2)}).`,
    ].join('\n');
    return { text, data: { song: index, slug, manifest: `songs/${slug}/stems/manifest.json`, mix: `songs/${slug}/mix.wav`, lengthSamples: T, stems, verify: { residualDb, maxAbsDiff: maxErr }, sections: manifest.sections, bpm: manifest.bpm, key: manifest.key } };
  });

  // mix_check ---------------------------------------------------------------------------------------
  reg(server, 'mix_check', {
    title: 'Mix check (per-part loudness, masking)',
    description: 'Renders the full mix and every playing part solo (pattern: `pattern` x loops; or a whole `song`) and reports each part\'s solo LUFS/peak relative to the mix, then flags: key parts (bass/lead/vocal, e.g. a zaag lead) more than ~15 LU below the loudest key element (usually the kick), kick/bass low-frequency overlap (simultaneous energy < 150 Hz), clipping, and empty/inaudible parts — with concrete suggestions ("raise part 10 level +6 dB or longer decay"). Default: the current pattern.',
    input: S({ pattern: PatternIdx, song: SongRef.optional(), loops: z.number().int().min(1).max(8).optional(), thresholdLu: z.number().min(3).max(40).optional().describe('Key-part gap that triggers a warning (default 15)') }),
    output: loose({ target: z.string(), parts: z.array(loose({ part: z.number(), lufs: z.number() })), warnings: z.array(z.string()), suggestions: z.array(z.string()) }),
    annotations: Annot({ ro: true, idem: true }),
  }, async (a) => {
    const tables = await needEngine();
    const be = ctx.backend();
    const pr = await be.getProject();
    const thr = a.thresholdLu ?? 15;
    let mixAudio: Float32Array, sr: number, target: string;
    let soloOf: (i: number) => Float32Array;
    /** per part: the pattern where it plays (null = has steps but is muted everywhere) */
    let partSource: Map<number, { part: Pattern['parts'][number]; muted: boolean }>;
    if (a.song !== undefined && a.pattern === undefined) {
      const base = await songRender(a.song, 1);
      mixAudio = base.r.audio; sr = base.r.sampleRate; target = `song ${songLabel(base.index)} "${base.song.name}"`;
      partSource = new Map();
      for (const p of base.r.patterns) p.parts.forEach((pt, i) => {
        if (!pt.steps.some(Boolean)) return;
        const muted = partParam(pt, 'mute') >= 0.5;
        const cur = partSource.get(i);
        if (!cur || (cur.muted && !muted)) partSource.set(i, { part: pt, muted });
      });
      soloOf = (i) => renderSong(base.pr, base.song, tables, { tailSeconds: 1, settings: pr.settings, samples: base.samples, solo: [i], totalFrames: base.r.frames }).audio;
    } else {
      const index = a.pattern ?? (await be.getState()).patternIndex ?? 0;
      const p = resolvePatternTables(await be.getPattern(index), tables);
      const samples = ctx.loadSamples(pr, [p], tables);
      const loops = a.loops ?? 2;
      const mix = renderPattern(p, tables, { loops, tailSeconds: 0.5, settings: pr.settings, samples });
      mixAudio = mix.audio; sr = mix.sampleRate; target = `pattern #${index} "${p.name}"`;
      partSource = new Map(p.parts.map((pt, i) => [i, { part: pt, muted: partParam(pt, 'mute') >= 0.5 }] as const).filter(([, x]) => x.part.steps.some(Boolean)));
      soloOf = (i) => renderPattern(p, tables, { loops, tailSeconds: 0.5, settings: pr.settings, samples, solo: [i] }).audio;
    }
    const partsPlaying = [...partSource.keys()].sort((x, y) => x - y);
    const partOf = (i: number) => partSource.get(i)!.part;
    const mixStats = rangeStats(mixAudio, sr);
    const warnings: string[] = [];
    const suggestions: string[] = [];
    const parts = partsPlaying.map((i) => {
      const pt = partOf(i);
      const muted = partSource.get(i)!.muted;
      const audio = muted ? new Float32Array(mixAudio.length) : soloOf(i);
      const st = rangeStats(audio, sr);
      return { part: i, name: pt.name, role: inferRole(pt, tables), muted, audio, lufs: st.silent ? -200 : st.lufs, peakDbfs: st.peakDbfs, relLu: st.silent ? null : r1(st.lufs - mixStats.lufs), lowPct: st.lowPct, subPct: st.subPct, level: r2(partParam(pt, 'level')) };
    });
    // key elements: the kick (or the loudest part) is the reference
    const audible = parts.filter((p) => p.lufs > -70);
    const kick = audible.filter((p) => p.role === 'kick').sort((x, y) => y.lufs - x.lufs)[0];
    const refPart = kick ?? audible.sort((x, y) => y.lufs - x.lufs)[0];
    for (const p of parts) {
      if (p.muted) { warnings.push(`part ${p.part} ${p.name} has steps but is muted${a.song !== undefined && a.pattern === undefined ? ' in every block' : ''}`); continue; }
      if (p.lufs <= -70) {
        warnings.push(`part ${p.part} ${p.name} is inaudible (solo ${p.lufs <= -199 ? 'silent' : `${p.lufs} LUFS`})`);
        const osc = tables.osc[Math.round(partParam(partOf(p.part), 'oscType'))];
        suggestions.push(osc?.category === 9 ? `part ${p.part}: load a sample with load_sample` : `part ${p.part}: raise its level (now ${p.level}), check cutoff/decay, or remove its steps`);
        continue;
      }
      if (refPart && p !== refPart && KEY_ROLES.includes(p.role) && refPart.lufs - p.lufs > thr) {
        const gap = r1(refPart.lufs - p.lufs);
        const want = Math.ceil(gap - thr + 3);
        const headroom = p.level > 0 ? 20 * Math.log10(1 / p.level) : 0;
        warnings.push(`${p.role} part ${p.part} ${p.name} is ${gap} LU below ${refPart.name} (${refPart.role}) — likely buried`);
        const gain = Math.min(want, Math.floor(headroom * 10) / 10);
        const pt = partOf(p.part);
        const longer = formatParam('decay', Math.min(1, partParam(pt, 'decay') + 0.2), isDrum(pt, tables));
        const bits: string[] = [];
        if (gain >= 1) bits.push(`raise part ${p.part} ${p.name} level +${gain} dB (level ${p.level} -> ${r2(Math.min(1, p.level * Math.pow(10, gain / 20)))})`);
        const rest = r1(want - Math.max(0, gain >= 1 ? gain : 0));
        if (rest > 0.5) bits.push(`${bits.length ? 'and ' : ''}${gain >= 1 ? '' : `part ${p.part} ${p.name} is at level ${p.level}: `}lower ${refPart.name} by ${Math.ceil(rest)} dB, or make part ${p.part} denser/longer (decay "${formatParam('decay', partParam(pt, 'decay'), isDrum(pt, tables))}" -> "${longer}", drive, sampleGain)`);
        suggestions.push(bits.join(' '));
      }
      if (p.peakDbfs > -0.5) warnings.push(`part ${p.part} ${p.name} peaks at ${p.peakDbfs} dBFS solo (soft-limited)`);
    }
    // kick / bass low-frequency overlap
    const bass = audible.filter((p) => p.role === 'bass').sort((x, y) => y.lufs - x.lufs)[0];
    let overlapPct: number | null = null;
    if (kick && bass) {
      const kb = lowBandBlocksDb(kick.audio, sr), bb = lowBandBlocksDb(bass.audio, sr);
      const kMax = Math.max(...kb), bMax = Math.max(...bb);
      let both = 0, any = 0;
      for (let i = 0; i < Math.min(kb.length, bb.length); i++) {
        const k = kb[i] > kMax - 12, b = bb[i] > bMax - 18;
        if (k) any++;
        if (k && b) both++;
      }
      overlapPct = any ? Math.round((100 * both) / any) : 0;
      if (overlapPct > 25) {
        warnings.push(`kick/bass overlap: in ${overlapPct}% of the kick's low-end moments the bass also has strong energy < 150 Hz`);
        suggestions.push(`separate kick (part ${kick.part}) and bass (part ${bass.part}): move bass notes off the kick steps, shorten the bass decay, duck it (FX slot "Pump" on the bass), or raise the bass cutoff / pitch it up an octave`);
      }
    }
    const clipped = (() => { let c = 0; for (let i = 0; i < mixAudio.length; i++) if (Math.abs(mixAudio[i]) >= 0.999) c++; return c; })();
    if (clipped > 0 || mixStats.peakDbfs > -0.3) { warnings.push(`mix clips / hits the limiter (peak ${mixStats.peakDbfs} dBFS, ${clipped} samples at full scale)`); suggestions.push('lower the pattern level (update_pattern level) or the loudest parts by 2-3 dB'); }
    const table = parts.map(({ audio: _a, ...rest }) => { void _a; return rest; });
    const text = [
      `Mix check of ${target}: mix ${mixStats.lufs} LUFS, peak ${mixStats.peakDbfs} dBFS. Reference: ${refPart ? `${refPart.name} (${refPart.role}) ${refPart.lufs} LUFS` : 'none'}.`,
      ...table.map((p) => `  [${p.part}] ${p.name} (${p.role}): ${p.muted ? 'MUTED' : p.lufs <= -199 ? 'silent' : `${p.lufs} LUFS solo (${p.relLu! >= 0 ? '+' : ''}${p.relLu} LU vs mix), peak ${p.peakDbfs}, low ${p.lowPct}%`} level ${p.level}`),
      overlapPct !== null ? `Kick/bass low-end overlap: ${overlapPct}%.` : '',
      warnings.length ? `Warnings: ${warnings.join(' | ')}` : 'No warnings.',
      suggestions.length ? `Suggestions: ${suggestions.join(' | ')}` : '',
    ].filter(Boolean).join('\n');
    return { text, data: { target, mix: { lufs: mixStats.lufs, peakDbfs: mixStats.peakDbfs, clippedSamples: clipped }, reference: refPart ? { part: refPart.part, name: refPart.name, lufs: refPart.lufs } : null, parts: table, kickBassOverlapPct: overlapPct, warnings, suggestions } };
  });

  // load_sample -----------------------------------------------------------------------------------------
  reg(server, 'load_sample', {
    title: 'Load an audio file into a part',
    description: 'Loads an audio file from the workspace (wav/aiff natively; flac/mp3/ogg/m4a when ffmpeg is installed), e.g. "sources/my-vocal.wav", into a sample slot and sets the part\'s oscillator to "User Sample" on that slot, so headless renders (render_audio, render_song, stems) play it. The reference is stored in the project (samples[].audioKey = "studio:<path>"), so export/import keep it; the app shows it as a sample whose audio must be imported there. Options: slot (0..127, default: the slot already holding this file, else the first free), rootNote (note that plays the file at its original pitch, default C4), start/end (seconds), loop, gain (sample gain dB 0..12), name. Example: {file:"sources/vox.wav", part:"fx", rootNote:"C4"}; then write_steps {part:"fx", grid:"C4 . . . ."}.',
    input: S({
      file: z.string().min(1), part: PartRef, pattern: PatternIdx, slot: z.number().int().min(0).max(MAX_SAMPLES - 1).optional(), name: z.string().max(24).optional(),
      rootNote: z.union([z.string(), z.number().int().min(0).max(127)]).optional(), start: z.number().min(0).optional(), end: z.number().min(0).optional(), loop: z.boolean().optional(),
      gain: z.number().min(0).max(12).optional(),
    }),
    output: loose({ slot: z.number(), part: z.number(), file: z.string(), seconds: z.number() }),
    annotations: Annot({}),
  }, async (a) => {
    const be = ctx.backend();
    if (be.mode === 'live') throw new ToolInputError('load_sample works on the headless project (the app keeps its own sample store)', 'import the file in the app\'s sampler, or disconnect the app to prepare a headless project');
    const { tables, source } = await ctx.tables();
    const rel = ctx.ws.relative(ctx.ws.resolve(a.file));
    if (!fs.existsSync(ctx.ws.resolve(rel))) throw new ToolInputError(`file not found: ${a.file} (workspace ${ctx.ws.root})`, 'paths are relative to the workspace, e.g. "sources/<id>.wav"');
    const audio = ctx.decodeWorkspaceAudio(rel);
    const frames = Math.floor(audio.data.length / audio.channels);
    if (audio.channels > 2) throw new ToolInputError(`${a.file} has ${audio.channels} channels; only mono/stereo samples are supported`);
    const pr = await be.getProject();
    const key = STUDIO_KEY + rel;
    const metas = pr.samples.filter((s): s is Record<string, Json> => !!s && typeof s === 'object' && !Array.isArray(s));
    let slot = a.slot ?? (metas.find((m) => m.audioKey === key)?.slot as number | undefined);
    if (slot === undefined) {
      const usedSlots = new Set(metas.map((m) => Number(m.slot)));
      slot = Array.from({ length: MAX_SAMPLES }, (_, i) => i).find((i) => !usedSlots.has(i));
      if (slot === undefined) throw new ToolInputError('all 128 sample slots are used', 'pass slot to replace one');
    }
    const s0 = Math.min(frames - 1, Math.round((a.start ?? 0) * audio.sampleRate));
    const s1 = Math.max(s0 + 1, Math.min(frames, a.end !== undefined ? Math.round(a.end * audio.sampleRate) : frames));
    const root = a.rootNote === undefined ? 60 : parseNote(a.rootNote);
    const meta = { slot, name: (a.name ?? path.basename(rel).replace(/\.[^.]+$/, '')).slice(0, 24), audioKey: key, frames, channels: audio.channels, sampleRate: audio.sampleRate, start: s0, end: s1, loopStart: a.loop ? s0 : -1, rootNote: root };
    ctx.headless.putSampleMeta(meta);
    const index = a.pattern ?? (await be.getState()).patternIndex ?? 0;
    const p = source === 'fallback' ? await be.getPattern(index) : resolvePatternTables(await be.getPattern(index), tables);
    const pi = resolvePart(p, a.part);
    const part = p.parts[pi];
    const osc = resolveTable(tables, 'osc', 'user sample#sample', { category: 9 });
    if (osc !== null) { setPartParam(part, 'oscType', osc); part.tableNames.oscType = tables.osc[osc].name; }
    else part.tableNames.oscType = 'user sample#sample';
    setPartParam(part, 'sampleSlot', slot);
    if (a.gain !== undefined) setPartParam(part, 'sampleGain', a.gain);
    if (a.name) part.name = a.name.slice(0, 12);
    await be.putPattern(index, p, { undoLabel: 'Agent: load sample' });
    const seconds = r2((s1 - s0) / audio.sampleRate);
    return {
      text: `Loaded ${rel} (${audio.channels === 1 ? 'mono' : 'stereo'}, ${audio.sampleRate} Hz, ${seconds} s) into sample slot ${slot} → part ${pi} ${part.name} (oscillator "${tables.osc[osc ?? -1]?.name ?? 'User Sample'}", root ${noteName(root)}${a.loop ? ', looped' : ''}). Steps at ${noteName(root)} play it at its original pitch.`,
      data: { slot, part: pi, pattern: index, file: rel, audioKey: key, frames, channels: audio.channels, sampleRate: audio.sampleRate, seconds, rootNote: root, category: OSC_CATEGORIES[9] },
    };
  });
}

void loopTicks;
