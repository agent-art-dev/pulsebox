// Process-wide state shared by every MCP server instance (the SDK builds one
// McpServer per HTTP request / stdio connection; they all use this context).

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { Workspace } from './backends/workspace.js';
import { HeadlessBackend } from './backends/headless.js';
import { LiveBackend, PcpServer } from './backends/live.js';
import type { Backend } from './backends/backend.js';
import { engineInfo, engineTables } from './engine/wasm.js';
import { FALLBACK_TABLES, type EngineTables } from './domain/tables.js';
import { decodeAudioFile, type DecodedAudio } from './audio/wav.js';
import { OSC_CAT_SAMPLE, PART_PARAM_BY_NAME } from './domain/constants.js';
import type { Pattern, Project, Json } from './domain/model.js';
import type { LoadedSample } from './engine/render.js';
import { log } from './log.js';

export const SERVER_NAME = 'pulsebox';
export const SERVER_VERSION = '0.1.0';

export interface RenderEntry { id: string; file: string; patternIndex: number; patternName: string; createdAt: string; seconds: number; bytes: number }

export interface ContextOptions { workspace?: string; linkPort?: number; linkToken?: string; enableLink?: boolean; linkTimeoutMs?: number }

export class PulseContext {
  readonly ws: Workspace;
  readonly headless: HeadlessBackend;
  readonly pcp: PcpServer | null;
  readonly live: LiveBackend | null;
  readonly renders = new Map<string, RenderEntry>();
  private appTablesCache: { at: string; tables: EngineTables } | null = null;

  constructor(o: ContextOptions = {}) {
    this.ws = new Workspace(o.workspace);
    this.headless = new HeadlessBackend(this.ws);
    const enable = o.enableLink ?? process.env.PULSEBOX_LINK !== '0';
    this.pcp = enable
      ? new PcpServer({ port: o.linkPort ?? (Number(process.env.PULSEBOX_LINK_PORT) || undefined), token: o.linkToken ?? (process.env.PULSEBOX_LINK_TOKEN || undefined), timeoutMs: o.linkTimeoutMs ?? (Number(process.env.PULSEBOX_LINK_TIMEOUT_MS) || undefined), serverVersion: SERVER_VERSION })
      : null;
    this.live = this.pcp ? new LiveBackend(this.pcp) : null;
    this.scanRenders();
  }

  async start() { await this.pcp?.start(); }
  async close() { await this.pcp?.close(); }

  /** Live when an app is connected, else headless (decided per call). */
  backend(): Backend {
    return this.pcp?.connected && this.live ? this.live : this.headless;
  }

  get mode(): 'live' | 'headless' { return this.backend().mode; }

  /**
   * Tables used for name resolution: the engine's (identical to the app's,
   * same wasm), else the connected app's, else the built-in fallback.
   */
  async tables(): Promise<{ tables: EngineTables; source: 'engine' | 'app' | 'fallback' }> {
    try { return { tables: engineTables(), source: 'engine' }; } catch { /* below */ }
    if (this.pcp?.connected && this.live) {
      const key = this.pcp.app?.connectedAt ?? '';
      if (this.appTablesCache?.at === key) return { tables: this.appTablesCache.tables, source: 'app' };
      try {
        const t = await this.live.tables();
        if (t) { this.appTablesCache = { at: key, tables: t }; return { tables: t, source: 'app' }; }
      } catch (e) { log.warn(`tables.get failed: ${(e as Error).message}`); }
    }
    return { tables: FALLBACK_TABLES, source: 'fallback' };
  }

  engine() { return engineInfo(); }

  private audioCache = new Map<string, { mtime: number; audio: DecodedAudio }>();

  /** Decodes a workspace audio file (cached by path + mtime). */
  decodeWorkspaceAudio(rel: string): DecodedAudio {
    const abs = this.ws.resolve(rel);
    const mtime = fs.statSync(abs).mtimeMs;
    const hit = this.audioCache.get(abs);
    if (hit && hit.mtime === mtime) return hit.audio;
    const audio = decodeAudioFile(abs);
    if (this.audioCache.size > 32) this.audioCache.clear();
    this.audioCache.set(abs, { mtime, audio });
    return audio;
  }

  /**
   * User samples the given patterns need, decoded from the workspace: project
   * SampleMeta entries with audioKey "studio:<relative path>" (written by
   * load_sample) whose slot is used by a part with a sample oscillator.
   * Entries whose file is missing are skipped (the part stays silent).
   */
  loadSamples(pr: Project, patterns: Pattern[], tables: EngineTables | null = null): LoadedSample[] {
    const oscId = PART_PARAM_BY_NAME.oscType.id, slotId = PART_PARAM_BY_NAME.sampleSlot.id;
    const used = new Set<number>();
    for (const p of patterns) for (const pt of p.parts) {
      const slot = Math.round(pt.params[slotId]);
      if (slot < 0) continue;
      const cat = tables?.osc[Math.round(pt.params[oscId])]?.category;
      if (cat === undefined || cat === OSC_CAT_SAMPLE) used.add(slot);
    }
    const out: LoadedSample[] = [];
    for (const raw of pr.samples) {
      if (!raw || typeof raw !== 'object' || Array.isArray(raw)) continue;
      const m = raw as Record<string, Json>;
      const slot = Number(m.slot);
      const key = typeof m.audioKey === 'string' ? m.audioKey : '';
      if (!used.has(slot) || !key.startsWith(STUDIO_KEY)) continue;
      try {
        const a = this.decodeWorkspaceAudio(key.slice(STUDIO_KEY.length));
        const frames = Math.floor(a.data.length / a.channels);
        const num = (k: string, d: number) => (typeof m[k] === 'number' ? (m[k] as number) : d);
        out.push({ slot, data: a.data, channels: a.channels, sampleRate: a.sampleRate, start: num('start', 0), end: Math.min(frames, num('end', frames)), loopStart: num('loopStart', -1), rootNote: num('rootNote', 60) });
      } catch (e) { log.warn(`sample slot ${slot} (${key}): ${(e as Error).message}`); }
    }
    return out;
  }

  private scanRenders() {
    try {
      for (const f of fs.readdirSync(this.ws.rendersDir)) {
        if (!f.endsWith('.wav')) continue;
        const id = f.slice(0, -4);
        const st = fs.statSync(path.join(this.ws.rendersDir, f));
        this.renders.set(id, { id, file: path.join(this.ws.rendersDir, f), patternIndex: -1, patternName: '', createdAt: st.mtime.toISOString(), seconds: 0, bytes: st.size });
      }
    } catch { /* empty */ }
  }

  newRenderId(patternIndex: number, name?: string): string {
    const safe = (name ?? '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 32);
    const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..*/, '').replace('T', '-');
    return `p${patternIndex}-${safe ? safe + '-' : ''}${stamp}-${crypto.randomBytes(2).toString('hex')}`;
  }
}

/** SampleMeta.audioKey prefix of samples that live in the workspace. */
export const STUDIO_KEY = 'studio:';

/** Render ids are restricted to a safe charset (used in file names and URIs). */
export const RENDER_ID_RE = /^[a-z0-9][a-z0-9-]{0,120}$/;
