// test_util.mjs — shared helpers for the Node tests of the web build:
// AudioWorkletGlobalScope mocks, wasm loading (with the worklet's own WASI
// stubs), the demo program (same as native_test/tools/render_demo.cpp), WAV I/O.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

export const HERE = path.dirname(fileURLToPath(import.meta.url));
export const REPO = path.resolve(HERE, '../../..');
export const WEB_DIR = path.join(REPO, 'app/web/pulse');
// PULSE_WASM overrides the module under test (e.g. an experimental build).
export const WASM_PATH = process.env.PULSE_WASM || path.join(WEB_DIR, 'pulse_engine.wasm');
export const WORKLET_PATH = path.join(WEB_DIR, 'pulse_worklet.js');
export const BRIDGE_PATH = path.join(WEB_DIR, 'pulse_bridge.js');
export const OUT_DIR = path.join(HERE, 'out');

// ---- tiny test harness -------------------------------------------------------
let failures = 0;
let checks = 0;
export function check(cond, msg) {
  checks++;
  if (!cond) {
    failures++;
    console.error('  FAIL: ' + msg);
  }
}
export function finish(name) {
  if (failures) {
    console.error(`${name}: ${failures} of ${checks} checks FAILED`);
    process.exit(1);
  }
  console.log(`${name}: all ${checks} checks passed`);
}

// ---- AudioWorkletGlobalScope mock -------------------------------------------
/** A MessagePort stand-in with synchronous delivery to `peer.onmessage`. */
export class MockPort {
  constructor() {
    this.onmessage = null;
    this.peer = null;
    this.sent = [];
  }
  postMessage(data, transfer) {
    // Same semantics as a real port (incl. transferables being detached).
    const copy = transfer ? structuredClone(data, { transfer }) : structuredClone(data);
    this.sent.push(copy);
    if (this.peer && this.peer.onmessage) this.peer.onmessage({ data: copy });
  }
}

/**
 * Evaluates pulse_worklet.js in this realm with AudioWorkletGlobalScope
 * globals mocked. Returns the registered processor class and the worklet's
 * WASI stub factory (so engine tests use exactly the same imports).
 */
export function loadWorklet(sampleRate = 48000) {
  let registered = null;
  globalThis.sampleRate = sampleRate;
  globalThis.currentTime = 0;
  globalThis.AudioWorkletProcessor = class AudioWorkletProcessor {
    constructor() { this.port = new MockPort(); }
  };
  globalThis.registerProcessor = (name, cls) => { registered = { name, cls }; };
  // Wrap in a function scope so const/let declarations don't leak across loads.
  const src = fs.readFileSync(WORKLET_PATH, 'utf8');
  const exportsObj = vm.runInThisContext(
    `(function(){${src}\n;return { makeWasiImports, COMMANDS, callCommand };})()`, { filename: WORKLET_PATH });
  return { ...registered, ...exportsObj };
}

export function loadModule() {
  return new WebAssembly.Module(fs.readFileSync(WASM_PATH));
}

/** Instantiates the engine module like the worklet does. */
export function instantiate(module, makeWasiImports) {
  let memory = null;
  const inst = new WebAssembly.Instance(module, makeWasiImports(module, () => memory));
  memory = inst.exports.memory;
  if (inst.exports._initialize) inst.exports._initialize();
  return inst.exports;
}

// ---- C ABI constants (src/include/pulse_engine.h, ABI v2) --------------------
export const P = {
  OSC_TYPE: 0, LEVEL: 1, PAN: 2, PITCH: 3, GLIDE: 4, OSC_EDIT: 5, FILTER_TYPE: 6, CUTOFF: 7, RESONANCE: 8,
  EG_INT: 9, MOD_TYPE: 10, MOD_DEPTH: 11, MOD_SPEED: 12, ATTACK: 13, DECAY: 14, AMP_EG: 15, MFX_SEND: 16,
  IFX_ON: 17, IFX_TYPE: 18, IFX_EDIT: 19, MUTE: 20, VOICE_ASSIGN: 21, MOTION_SEQ: 22, SAMPLE_SLOT: 23,
  SAMPLE_GAIN: 24,
};
export const G = {
  BPM: 0, SWING: 1, LENGTH: 2, BEAT: 3, PATTERN_LEVEL: 4, GROOVE_TYPE: 5, GROOVE_DEPTH: 6, MFX_TYPE: 7,
  MFX_ON: 8, MFX_X: 9, MFX_Y: 10, MASTER_LEVEL: 11, METRONOME: 12, METRONOME_LEVEL: 13, AUDIO_IN_THRU: 14,
  INPUT_GAIN: 15, ARP_ON: 16, ARP_TYPE: 17, ARP_RATE: 18, ARP_GATE: 19,
};
export const MOTION_PARAMS = [1, 2, 3, 5, 7, 8, 9, 11, 12, 13, 14, 16, 17, 19];
export const NATIVE_OUT = path.join(HERE, '../native_test/out');

// ---- Demo program -------------------------------------------------------------
/**
 * The v2 demo is recorded by native_test/tools/render_demo.cpp as JSON
 * (out/demo_v2_script.json): [name, ...args] calls plus ["@render", frames]
 * and ["@sample", slot, frames] (deterministic generated sample, genSample()).
 * Returns segments {cmds, frames}; "@sample" entries stay in cmds (in order)
 * with the generated data attached as the 4th element.
 */
export function demoScript(file = path.join(NATIVE_OUT, 'demo_v2_script.json')) {
  const calls = JSON.parse(fs.readFileSync(file, 'utf8'));
  const segs = [];
  let cmds = [];
  for (const c of calls) {
    if (c[0] === '@render') {
      segs.push({ cmds, frames: c[1] });
      cmds = [];
    } else if (c[0] === '@sample') {
      cmds.push(['@sample', c[1], c[2], genSample(c[2])]);
    } else {
      cmds.push(c.map((v) => (v === 'NaN' ? NaN : v)));
    }
  }
  return segs;
}

/** Same formula as Rec::sample() in render_demo.cpp (mono, 48 kHz). */
export function genSample(frames, sr = 48000) {
  const d = new Float32Array(frames);
  for (let k = 0; k < frames; k++) {
    const t = k / sr;
    const env = Math.exp(-t * 6.0) * (1.0 - Math.exp(-t * 400.0));
    d[k] = 0.6 * env * Math.sin(2 * Math.PI * (220.0 * t + 300.0 * t * t)) + 0.2 * env * Math.sin(2 * Math.PI * 660.0 * t);
  }
  return d;
}

/** Loads a mono sample into an engine through the raw exports (alloc/copy/commit). */
export function loadSampleRaw(ex, engine, slot, data, sr = 48000) {
  const ptr = ex.pe_sample_alloc(engine, slot, data.length, 1, sr);
  new Float32Array(ex.memory.buffer, ptr, data.length).set(data);
  return ex.pe_sample_commit(engine, slot);
}

/** Calls a command on raw wasm exports (no coercion; test-side helper). */
export function callExport(ex, engine, c) {
  if (c[0] === '@sample') return loadSampleRaw(ex, engine, c[1], c[3]);
  const [name, ...args] = c;
  return ex[name](engine, ...args);
}

/** Reads a C string from wasm memory. */
export function cString(ex, ptr) {
  const b = new Uint8Array(ex.memory.buffer);
  let end = ptr;
  while (b[end]) end++;
  return new TextDecoder().decode(b.subarray(ptr, end));
}

export function tableNames(ex, t) {
  const out = [];
  for (let i = 0; i < ex.pe_table_count(t); i++) out.push(cString(ex, ex.pe_table_name(t, i)));
  return out;
}

/** Worst-case program (mirror of native_test/bench_cpu.cpp program()). */
export function benchProgram(ex, e) {
  let synth = 0;
  for (let i = 0; i < ex.pe_table_count(0); i++) if (ex.pe_table_category(0, i) === 7) { synth = i; break; }
  const reverb = tableNames(ex, 4).findIndex((n) => n.includes('Reverb'));
  const nIfx = ex.pe_table_count(3);
  for (let p = 0; p < 16; p++) {
    for (let s = 0; s < 16; s++) {
      const root = 36 + (s * 7 + p * 5) % 36;
      const vel = 0.6 + 0.4 * (s % 2);
      if (p < 8) ex.pe_set_step(e, p, s, 1, root, -1, -1, -1, vel, 0.5);
      else ex.pe_set_step(e, p, s, 1, root, root + 4, root + 7, root + 11, vel, p >= 12 ? 1.0 : 0.6);
    }
    if (p >= 8) {
      ex.pe_set_part_param(e, p, P.OSC_TYPE, synth + (p % 12));
      ex.pe_set_part_param(e, p, P.VOICE_ASSIGN, 2);
      ex.pe_set_part_param(e, p, P.FILTER_TYPE, 1 + p % 4);
    }
    ex.pe_set_part_param(e, p, P.MFX_SEND, p % 2 ? 1 : 0);
    ex.pe_set_part_param(e, p, P.CUTOFF, 0.6);
    ex.pe_set_part_param(e, p, P.RESONANCE, 0.7);
    ex.pe_set_part_param(e, p, P.EG_INT, 0.4);
    ex.pe_set_part_param(e, p, P.MOD_TYPE, 2);
    ex.pe_set_part_param(e, p, P.MOD_DEPTH, 0.3);
    ex.pe_set_part_param(e, p, P.MOD_SPEED, 0.6);
    ex.pe_set_part_param(e, p, P.DECAY, 0.8);
    ex.pe_set_part_param(e, p, P.GLIDE, 0.2);
    ex.pe_set_part_param(e, p, P.OSC_EDIT, 0.5);
    ex.pe_set_part_param(e, p, P.IFX_ON, 1);
    ex.pe_set_part_param(e, p, P.IFX_TYPE, p % nIfx);
    ex.pe_set_part_param(e, p, P.LEVEL, 0.4);
  }
  ex.pe_set_global_param(e, G.MFX_TYPE, reverb < 0 ? 0 : reverb);
  ex.pe_set_global_param(e, G.MFX_ON, 1);
  ex.pe_set_global_param(e, G.BPM, 140);
}

// ---- WAV I/O (16-bit PCM) ------------------------------------------------------
export function writeWav16(file, interleaved, channels, sampleRate) {
  const n = interleaved.length;
  const buf = Buffer.alloc(44 + n * 2);
  buf.write('RIFF', 0); buf.writeUInt32LE(36 + n * 2, 4); buf.write('WAVEfmt ', 8);
  buf.writeUInt32LE(16, 16); buf.writeUInt16LE(1, 20); buf.writeUInt16LE(channels, 22);
  buf.writeUInt32LE(sampleRate, 24); buf.writeUInt32LE(sampleRate * channels * 2, 28);
  buf.writeUInt16LE(channels * 2, 32); buf.writeUInt16LE(16, 34);
  buf.write('data', 36); buf.writeUInt32LE(n * 2, 40);
  for (let i = 0; i < n; i++) {
    const s = Math.max(-1, Math.min(1, interleaved[i]));
    buf.writeInt16LE(Math.round(s * 32767), 44 + i * 2);
  }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, buf);
}

/** Reads a canonical 16-bit PCM WAV into a Float32Array (interleaved). */
export function readWav16(file) {
  const b = fs.readFileSync(file);
  let off = 12;
  let channels = 0, sampleRate = 0, data = null;
  while (off + 8 <= b.length) {
    const id = b.toString('ascii', off, off + 4);
    const size = b.readUInt32LE(off + 4);
    if (id === 'fmt ') {
      channels = b.readUInt16LE(off + 10);
      sampleRate = b.readUInt32LE(off + 12);
    } else if (id === 'data') {
      data = new Float32Array(size / 2);
      for (let i = 0; i < data.length; i++) data[i] = b.readInt16LE(off + 8 + i * 2) / 32767;
    }
    off += 8 + size + (size & 1);
  }
  return { channels, sampleRate, data };
}

export function rmsDb(x, from, to) {
  let s = 0;
  for (let i = from; i < to; i++) s += x[i] * x[i];
  return 10 * Math.log10(s / Math.max(1, to - from) + 1e-20);
}
