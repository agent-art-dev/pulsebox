// Live backend: Pulse Control Protocol (PCP) WebSocket server.
//   ws://127.0.0.1:47800/pcp, JSON-RPC 2.0. Server = this process, client =
//   the Pulsebox app ("Agent Link"). See docs/MCP.md.
// Security: loopback bind, Origin check (localhost/127.0.0.1 or none),
// optional pairing token (PULSEBOX_LINK_TOKEN), 8 MB max message, one active
// app (a newer hello replaces the older connection), 5 s request timeout.

import { WebSocketServer, WebSocket } from 'ws';
import type { IncomingMessage } from 'node:http';
import { patternFromVersionedJson, patternToJson, projectFromJson, makePattern, songFromJson, songToJson, type Pattern, type Project, type Song } from '../domain/model.js';
import { tablesFromNames, type EngineTables } from '../domain/tables.js';
import { BackendError, type Backend, type PutOptions, type SessionState } from './backend.js';
import { log } from '../log.js';

export const PCP_DEFAULT_PORT = 47800;
export const PCP_PATH = '/pcp';
const MAX_PAYLOAD = 8 * 1024 * 1024;

export interface PcpOptions { port?: number; host?: string; token?: string; timeoutMs?: number; serverVersion?: string }

export interface AppInfo { app: string; version?: string; schemaVersion: number; platform?: string; connectedAt: string }

export function isAllowedOrigin(origin: string | undefined): boolean {
  if (!origin) return true; // native clients send none
  try {
    const u = new URL(origin);
    return (u.protocol === 'http:' || u.protocol === 'https:') && (u.hostname === 'localhost' || u.hostname === '127.0.0.1' || u.hostname === '[::1]');
  } catch { return false; }
}

interface Pending { resolve: (v: unknown) => void; reject: (e: Error) => void; timer: NodeJS.Timeout; method: string }

export class PcpServer {
  private wss: WebSocketServer | null = null;
  private active: WebSocket | null = null;
  private pending = new Map<number, Pending>();
  private nextId = 1;
  app: AppInfo | null = null;
  lastState: { playing: boolean; patternIndex: number; step: number; at: number } | null = null;
  lastProjectChange: { patternIndex: number; at: number } | null = null;
  listening = false;
  listenError: string | null = null;
  readonly port: number;
  readonly host: string;
  private token?: string;
  readonly timeoutMs: number;

  constructor(private o: PcpOptions = {}) {
    this.port = o.port ?? PCP_DEFAULT_PORT;
    this.host = o.host ?? '127.0.0.1';
    this.token = o.token;
    this.timeoutMs = o.timeoutMs ?? 5000;
  }

  get url() { return `ws://${this.host}:${this.port}${PCP_PATH}`; }
  get connected() { return !!this.active && this.active.readyState === WebSocket.OPEN && !!this.app; }

  start(): Promise<void> {
    return new Promise((resolve) => {
      const wss = new WebSocketServer({
        host: this.host, port: this.port, path: PCP_PATH, maxPayload: MAX_PAYLOAD,
        verifyClient: (info: { origin: string; req: IncomingMessage }, cb: (ok: boolean, code?: number, msg?: string) => void) => {
          const origin = info.req.headers.origin;
          if (!isAllowedOrigin(origin)) { log.warn(`PCP: rejected origin ${origin}`); cb(false, 403, 'origin not allowed'); return; }
          cb(true);
        },
      });
      wss.on('listening', () => { this.listening = true; log.info(`PCP live link listening on ${this.url}`); resolve(); });
      wss.on('error', (e: NodeJS.ErrnoException) => {
        this.listenError = e.code === 'EADDRINUSE' ? `port ${this.port} already in use (another pulsebox-mcp instance owns the live link)` : e.message;
        log.warn(`PCP: ${this.listenError}; live mode disabled`);
        resolve();
      });
      wss.on('connection', (ws) => this.onConnection(ws));
      this.wss = wss;
    });
  }

  private onConnection(ws: WebSocket) {
    let helloDone = false;
    const helloTimer = setTimeout(() => { if (!helloDone) ws.close(4001, 'hello expected'); }, this.timeoutMs);
    ws.on('message', (data) => {
      let msg: any;
      try { msg = JSON.parse(String(data)); } catch { this.send(ws, { jsonrpc: '2.0', id: null, error: { code: -32700, message: 'parse error' } }); return; }
      if (!helloDone) {
        if (msg.method !== 'hello' || msg.id === undefined) {
          this.send(ws, { jsonrpc: '2.0', id: msg.id ?? null, error: { code: -32600, message: 'first message must be a hello request' } });
          ws.close(4001, 'hello expected');
          return;
        }
        const p = msg.params ?? {};
        const fail = (code: number, message: string) => { this.send(ws, { jsonrpc: '2.0', id: msg.id, error: { code, message } }); ws.close(4003, message); };
        if (p.app !== 'pulsebox') return fail(-32602, 'hello.app must be "pulsebox"');
        if (p.schemaVersion !== 2 && p.schemaVersion !== 3) return fail(-32602, `schemaVersion ${p.schemaVersion} not supported (need 3, or 2)`);
        if (this.token && p.token !== this.token) return fail(-32001, 'invalid or missing pairing token (PULSEBOX_LINK_TOKEN)');
        helloDone = true;
        clearTimeout(helloTimer);
        if (this.active && this.active !== ws) {
          log.info('PCP: new app connection replaces the previous one');
          const old = this.active;
          this.active = null;
          this.failAll(new BackendError('app connection replaced'));
          old.close(4000, 'replaced by a newer connection');
        }
        this.active = ws;
        this.app = { app: p.app, version: p.version, schemaVersion: p.schemaVersion, platform: p.platform, connectedAt: new Date().toISOString() };
        this.lastState = null;
        this.send(ws, { jsonrpc: '2.0', id: msg.id, result: { server: 'pulsebox-mcp', version: this.o.serverVersion ?? '0', ok: true } });
        log.info(`PCP: app connected (${p.platform ?? 'unknown platform'}, v${p.version ?? '?'})`);
        return;
      }
      if (ws !== this.active) return;
      if (msg.id !== undefined && msg.id !== null && (msg.result !== undefined || msg.error !== undefined)) {
        const pend = this.pending.get(msg.id);
        if (!pend) return;
        this.pending.delete(msg.id);
        clearTimeout(pend.timer);
        if (msg.error) pend.reject(new BackendError(`app error for ${pend.method}: ${msg.error.message ?? 'unknown'} (code ${msg.error.code})`));
        else pend.resolve(msg.result);
        return;
      }
      if (msg.method === 'state.changed') {
        const p = msg.params ?? {};
        this.lastState = { playing: !!p.playing, patternIndex: p.patternIndex ?? 0, step: p.step ?? -1, at: Date.now() };
      } else if (msg.method === 'project.changed') {
        this.lastProjectChange = { patternIndex: msg.params?.patternIndex ?? -1, at: Date.now() };
      } else if (msg.id !== undefined) {
        this.send(ws, { jsonrpc: '2.0', id: msg.id, error: { code: -32601, message: `unknown method ${msg.method}` } });
      }
    });
    ws.on('close', () => {
      clearTimeout(helloTimer);
      if (ws === this.active) {
        this.active = null;
        this.app = null;
        this.failAll(new BackendError('app disconnected'));
        log.info('PCP: app disconnected');
      }
    });
    ws.on('error', (e) => log.warn(`PCP socket error: ${e.message}`));
  }

  private send(ws: WebSocket, obj: unknown) {
    if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
  }

  private failAll(e: Error) {
    for (const [id, p] of this.pending) { clearTimeout(p.timer); p.reject(e); this.pending.delete(id); }
  }

  request<T = unknown>(method: string, params?: unknown): Promise<T> {
    if (!this.connected) return Promise.reject(new BackendError('no Pulsebox app connected', 'enable Settings -> Agent Link in the app'));
    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new BackendError(`app did not answer ${method} within ${this.timeoutMs / 1000} s`, 'check that the app is in the foreground and not busy; retry'));
      }, this.timeoutMs);
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject, timer, method });
      this.send(this.active!, { jsonrpc: '2.0', id, method, ...(params === undefined ? {} : { params }) });
    });
  }

  async close(): Promise<void> {
    this.failAll(new BackendError('server closing'));
    for (const c of this.wss?.clients ?? []) c.terminate();
    await new Promise<void>((r) => (this.wss ? this.wss.close(() => r()) : r()));
    this.listening = false;
  }
}

export class LiveBackend implements Backend {
  readonly mode = 'live' as const;
  constructor(private pcp: PcpServer) {}

  async getProject(): Promise<Project> {
    return projectFromJson(await this.pcp.request('project.get'));
  }
  private get schema(): number { return this.pcp.app?.schemaVersion ?? 3; }
  async getPattern(index: number): Promise<Pattern> {
    return patternFromVersionedJson((await this.pcp.request('pattern.get', { index })) as any, this.schema);
  }
  async isEmptySlot(index: number): Promise<boolean> {
    const pr = await this.getProject();
    return pr.patterns[index] === null;
  }
  async putPattern(index: number, pattern: Pattern, o: PutOptions = {}): Promise<void> {
    await this.pcp.request('pattern.put', { index, pattern: patternToJson(pattern), select: o.select ?? false, commit: o.commit ?? 'loopEnd', undoLabel: o.undoLabel ?? 'Agent edit', schemaVersion: 3 });
  }
  async clearSlot(index: number): Promise<void> {
    await this.putPattern(index, makePattern(), { undoLabel: 'Agent: init pattern' });
  }
  async selectPattern(index: number): Promise<void> {
    await this.pcp.request('pattern.select', { index, commit: 'loopEnd' });
  }
  async getState(): Promise<SessionState> {
    return (await this.pcp.request('session.getState')) as SessionState;
  }
  async tables(): Promise<EngineTables | null> {
    const t = (await this.pcp.request('tables.get')) as any;
    if (!t || !Array.isArray(t.osc)) return null;
    return tablesFromNames(t);
  }
  async getSong(index: number): Promise<Song | null> {
    if (this.schema < 3) return null;
    const r = (await this.pcp.request('song.get', { index })) as { song?: unknown } | null;
    return r && r.song && typeof r.song === 'object' ? songFromJson(r.song as any) : null;
  }
  async putSong(index: number, song: Song, o: { undoLabel?: string; select?: boolean } = {}): Promise<void> {
    if (this.schema < 3) throw new BackendError('the connected app speaks schema v2 and has no songs', 'update the Pulsebox app');
    await this.pcp.request('song.put', { index, song: songToJson(song), undoLabel: o.undoLabel ?? 'Agent: arrange song' });
    if (o.select) await this.pcp.request('song.select', { index, play: false });
  }
  play() { return this.pcp.request('transport.play'); }
  stop() { return this.pcp.request('transport.stop'); }
  playNotes(part: number, notes: number[], velocity: number, durationMs: number) { return this.pcp.request('notes.play', { part, notes, velocity, durationMs }); }
  selectPart(part: number) { return this.pcp.request('part.select', { part }); }
}
