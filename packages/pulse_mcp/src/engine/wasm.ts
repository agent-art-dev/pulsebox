// Node wrapper around the Pulsebox WebAssembly engine (C ABI v3).
// Instantiation mirrors app/web/pulse/pulse_worklet.js (reactor model, WASI
// stubs, _initialize). The module is compiled once and instantiated per
// render (a fresh engine = deterministic output).

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { ABI_VERSION, TABLE_IDS, TABLE_KEYS, TABLE_ROM, ROM_SLOT_BASE, PeResult, type TableKey } from '../domain/constants.js';
import { tablesFromNames, type EngineTables } from '../domain/tables.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));

/** PULSEBOX_WASM, else <package>/wasm/pulse_engine.wasm (copied at build time). */
export function wasmPath(): string {
  return process.env.PULSEBOX_WASM || path.resolve(HERE, '../../wasm/pulse_engine.wasm');
}

type Fn = (...a: number[]) => number;
export interface PeExports {
  memory: WebAssembly.Memory;
  malloc: (n: number) => number;
  free: (p: number) => void;
  _initialize?: () => void;
  [name: string]: unknown;
}

const WASI_EBADF = 8;
const WASI_ENOSYS = 52;

function makeWasiImports(module: WebAssembly.Module, getMemory: () => WebAssembly.Memory) {
  const view = () => new DataView(getMemory().buffer);
  const known: Record<string, (...a: number[]) => number> = {
    fd_write(_fd, iovs, iovsLen, nwrittenPtr) {
      const dv = view();
      let total = 0;
      for (let i = 0; i < iovsLen; i++) total += dv.getUint32(iovs + i * 8 + 4, true);
      dv.setUint32(nwrittenPtr, total, true);
      return 0;
    },
    fd_close: () => 0,
    fd_seek: () => WASI_ENOSYS,
    fd_fdstat_get: () => WASI_EBADF,
    fd_prestat_get: () => WASI_EBADF,
    proc_exit(code) { throw new Error(`wasm proc_exit(${code})`); },
    clock_time_get(_id, _prec, ptr) { view().setBigUint64(ptr, 0n, true); return 0; },
    random_get(ptr, len) { const b = new Uint8Array(getMemory().buffer, ptr, len); for (let i = 0; i < len; i++) b[i] = (i * 151 + 7) & 255; return 0; },
    environ_sizes_get(c, s) { const dv = view(); dv.setUint32(c, 0, true); dv.setUint32(s, 0, true); return 0; },
    environ_get: () => 0,
    args_sizes_get(c, s) { const dv = view(); dv.setUint32(c, 0, true); dv.setUint32(s, 0, true); return 0; },
    args_get: () => 0,
  };
  const wasi: Record<string, (...a: number[]) => number> = {};
  for (const imp of WebAssembly.Module.imports(module)) {
    if (imp.module === 'wasi_snapshot_preview1' && imp.kind === 'function') wasi[imp.name] = known[imp.name] ?? (() => WASI_ENOSYS);
  }
  return { wasi_snapshot_preview1: wasi };
}

export class EngineUnavailableError extends Error {}

let cached: { path: string; mtime: number; module: WebAssembly.Module; abi: number } | null = null;

/** Compiles (cached) the module and reports its ABI version. */
export function loadModule(): { module: WebAssembly.Module; abi: number; path: string; mtime: number } {
  const p = wasmPath();
  if (!fs.existsSync(p)) throw new EngineUnavailableError(`engine wasm not found at ${p} (run "npm run build" or set PULSEBOX_WASM)`);
  const mtime = fs.statSync(p).mtimeMs;
  if (cached && cached.path === p && cached.mtime === mtime) return cached;
  const module = new WebAssembly.Module(fs.readFileSync(p));
  const ex = instantiate(module);
  const abi = (ex.pe_abi_version as Fn)();
  cached = { path: p, mtime, module, abi };
  return cached;
}

function instantiate(module: WebAssembly.Module): PeExports {
  let memory: WebAssembly.Memory | null = null;
  const inst = new WebAssembly.Instance(module, makeWasiImports(module, () => memory!));
  const ex = inst.exports as unknown as PeExports;
  memory = ex.memory;
  ex._initialize?.();
  return ex;
}

export interface EngineInfo { available: boolean; abi: number | null; path: string; reason?: string }

export function engineInfo(): EngineInfo {
  try {
    const m = loadModule();
    if (m.abi !== ABI_VERSION) return { available: false, abi: m.abi, path: m.path, reason: `engine wasm reports ABI ${m.abi}, this server needs ABI ${ABI_VERSION}` };
    return { available: true, abi: m.abi, path: m.path };
  } catch (e) {
    return { available: false, abi: null, path: wasmPath(), reason: (e as Error).message };
  }
}

const CHUNK = 1024;

/** One engine instance (fresh wasm instance + pe_create). Call destroy(). */
export class Engine {
  readonly ex: PeExports;
  readonly e: number;
  private buf: number;
  private evBuf: number;
  readonly sampleRate: number;
  commandsSinceDrain = 0;

  constructor(sampleRate = 48000) {
    const m = loadModule();
    if (m.abi !== ABI_VERSION) throw new EngineUnavailableError(`engine wasm at ${m.path} reports ABI ${m.abi}; ABI ${ABI_VERSION} required (rebuild with packages/pulse_engine/web_build/build_wasm.sh, then npm run build)`);
    this.ex = instantiate(m.module);
    this.sampleRate = sampleRate;
    this.e = this.fn('pe_create')(sampleRate);
    if (!this.e) throw new EngineUnavailableError('pe_create failed');
    this.buf = this.ex.malloc(CHUNK * 2 * 4);
    this.evBuf = this.ex.malloc(EV_CAP * 24);
  }

  fn(name: string): Fn {
    const f = this.ex[name];
    if (typeof f !== 'function') throw new EngineUnavailableError(`engine export ${name} missing`);
    return f as Fn;
  }

  /** Calls a command; on a full queue drains it (renders 1 silent frame before playback) and retries. */
  cmd(name: string, ...args: number[]): number {
    let r = this.fn(name)(this.e, ...args);
    if (r === PeResult.QUEUE_FULL) {
      this.drain();
      r = this.fn(name)(this.e, ...args);
    }
    if (++this.commandsSinceDrain >= 2000) this.drain();
    return r;
  }

  /** Drains the command queue (pe_render drains first). Only call while stopped. */
  drain(): void {
    this.fn('pe_render')(this.e, 0, this.buf, 1);
    this.commandsSinceDrain = 0;
  }

  readTables(): EngineTables {
    return readTablesFrom(this.ex);
  }

  /** Renders `frames` stereo frames into a new interleaved Float32Array. */
  render(frames: number, onChunk?: (done: number) => void): Float32Array {
    const out = new Float32Array(frames * 2);
    const render = this.fn('pe_render');
    for (let done = 0; done < frames; done += CHUNK) {
      const n = Math.min(CHUNK, frames - done);
      const r = render(this.e, 0, this.buf, n);
      if (r < 0) throw new Error(`pe_render failed (${r})`);
      out.set(new Float32Array(this.ex.memory.buffer, this.buf, n * 2), done * 2);
      onChunk?.(done + n);
    }
    this.commandsSinceDrain = 0;
    return out;
  }

  /** Pops all pending output events (pe_poll_events; 24-byte records). */
  pollEvents(): OutEvent[] {
    const out: OutEvent[] = [];
    const poll = this.fn('pe_poll_events');
    for (;;) {
      const n = poll(this.e, this.evBuf, EV_CAP);
      if (n <= 0) break;
      const dv = new DataView(this.ex.memory.buffer, this.evBuf, n * 24);
      for (let i = 0; i < n; i++) {
        const o = i * 24;
        out.push({ frame: Number(dv.getBigInt64(o, true)), tick: dv.getInt32(o + 8, true), type: dv.getUint8(o + 12), part: dv.getUint8(o + 13), note: dv.getUint8(o + 14), velocity: dv.getUint8(o + 15), step: dv.getInt16(o + 16, true), reserved: dv.getInt16(o + 18, true) });
      }
      if (n < EV_CAP) break;
    }
    return out;
  }

  /**
   * Loads interleaved float audio into a sample slot (user 0..127 or ROM
   * 1024+i): pe_sample_alloc + copy + commit + set_points.
   */
  loadSample(slot: number, data: Float32Array, channels: number, sampleRate: number, points: { start?: number; end?: number; loopStart?: number; rootNote?: number } = {}): void {
    const frames = Math.floor(data.length / channels);
    if (frames <= 0) return;
    const ptr = this.fn('pe_sample_alloc')(this.e, slot, frames, channels, sampleRate);
    if (!ptr) throw new Error(`pe_sample_alloc failed for slot ${slot} (${frames} frames)`);
    new Float32Array(this.ex.memory.buffer, ptr, frames * channels).set(data.subarray(0, frames * channels));
    const r = this.fn('pe_sample_commit')(this.e, slot);
    if (r < 0) throw new Error(`pe_sample_commit failed (${r})`);
    const start = Math.max(0, Math.min(frames - 1, points.start ?? 0));
    const end = Math.max(start + 1, Math.min(frames, points.end ?? frames));
    this.cmd('pe_sample_set_points', slot, start, end, points.loopStart ?? -1, points.rootNote ?? 60);
  }

  /** Loads the built-in ROM waves (rendered once per process) into slots 1024+i. */
  loadRom(): void {
    for (const w of romWaves(this.sampleRate)) this.loadSample(ROM_SLOT_BASE + w.index, w.data, w.channels, this.sampleRate, { loopStart: w.loopStart, rootNote: w.rootNote });
  }

  /** Renders `frames` frames into `out` (interleaved stereo) at frame offset `at`. */
  renderInto(out: Float32Array, at: number, frames: number): void {
    const render = this.fn('pe_render');
    for (let done = 0; done < frames; done += CHUNK) {
      const n = Math.min(CHUNK, frames - done);
      const r = render(this.e, 0, this.buf, n);
      if (r < 0) throw new Error(`pe_render failed (${r})`);
      out.set(new Float32Array(this.ex.memory.buffer, this.buf, n * 2), (at + done) * 2);
    }
    this.commandsSinceDrain = 0;
  }

  /** Frames rendered since pe_create (output event timeline). */
  framesRendered(): number {
    return Number(this.fn('pe_get_frames_rendered')(this.e));
  }

  destroy(): void {
    this.fn('pe_destroy')(this.e);
    this.ex.free(this.buf);
    this.ex.free(this.evBuf);
  }
}

export interface OutEvent { frame: number; tick: number; type: number; part: number; note: number; velocity: number; step: number; reserved: number }
const EV_CAP = 512;

interface RomWave { index: number; data: Float32Array; channels: number; loopStart: number; rootNote: number }
const romCache = new Map<string, RomWave[]>();
/** All ROM waves rendered with pe_rom_render (stateless) at `sr`, cached per module + rate. */
export function romWaves(sr: number): RomWave[] {
  const m = loadModule();
  const key = `${m.path}:${m.mtime}:${sr}`;
  const hit = romCache.get(key);
  if (hit) return hit;
  const ex = instantiate(m.module);
  const n = (ex.pe_table_count as Fn)(TABLE_ROM);
  const info = ex.malloc(16);
  const waves: RomWave[] = [];
  for (let i = 0; i < n; i++) {
    const max = (ex.pe_rom_max_frames as Fn)(i, sr);
    if (max <= 0) continue;
    const out = ex.malloc(max * 2 * 4);
    const frames = (ex.pe_rom_render as Fn)(i, sr, out, max, info);
    if (frames > 0) {
      const inf = new Int32Array(ex.memory.buffer, info, 4);
      const ch = Math.max(1, Math.min(2, inf[1]));
      waves.push({ index: i, data: new Float32Array(ex.memory.buffer, out, frames * ch).slice(), channels: ch, loopStart: inf[2], rootNote: inf[3] });
    }
    ex.free(out);
  }
  romCache.clear();
  romCache.set(key, waves);
  return waves;
}

function readCString(mem: WebAssembly.Memory, ptr: number): string {
  if (!ptr) return '';
  const b = new Uint8Array(mem.buffer);
  let end = ptr;
  while (b[end] !== 0 && end < b.length) end++;
  return new TextDecoder().decode(b.subarray(ptr, end));
}

function readTablesFrom(ex: PeExports): EngineTables {
  const count = ex.pe_table_count as Fn, name = ex.pe_table_name as Fn, cat = ex.pe_table_category as Fn;
  const names: Partial<Record<TableKey, { name: string; category: number }[]>> = {};
  for (const k of TABLE_KEYS) {
    const t = TABLE_IDS[k];
    const n = count(t);
    names[k] = Array.from({ length: Math.max(0, n) }, (_, i) => ({ name: readCString(ex.memory, name(t, i)), category: cat(t, i) }));
  }
  return tablesFromNames(names);
}

let tablesCache: { key: string; tables: EngineTables } | null = null;
/** Tables of the engine module (cached per module file). Throws if unavailable. */
export function engineTables(): EngineTables {
  const m = loadModule();
  if (m.abi !== ABI_VERSION) throw new EngineUnavailableError(`engine ABI ${m.abi}`);
  const key = `${m.path}:${cached?.mtime}`;
  if (tablesCache?.key === key) return tablesCache.tables;
  const tables = readTablesFrom(instantiate(m.module));
  tablesCache = { key, tables };
  return tables;
}
