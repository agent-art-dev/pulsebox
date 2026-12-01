// test_wire.mjs — wire formats v1 on the web (docs/PERFORMANCE.md "Wire formats").
//
//   node packages/pulse_engine/web_build/test_wire.mjs
//
//  1. wasm: pattern blob == command push (render-identical), batch decoder ==
//     direct calls, fuzzed batches/blobs never trap.
//  2. Bridge + worklet end-to-end, SAB mode (real SharedArrayBuffer/Atomics in
//     Node, crossOriginIsolated mocked) and transfer mode: cmdBatch, cmd()
//     compat, loadPatternBlob, setWatch, readState (seqlock block == engine
//     readouts), drainEvents (raw 24-byte events), fences (loadSample ordered
//     with the ring), ring wrap + overflow backlog, legacy state/onEvents,
//     ROM via the main-thread fallback (32 kHz), perf counters, and the
//     worklet output == a direct render of the same command stream.
//  3. Benchmarks: full pattern switch blob vs commands (bytes, main + decode
//     µs), 16x mute toggle, BPM change latency in quanta.
import fs from 'node:fs';
import vm from 'node:vm';
import { check, finish, loadWorklet, loadModule, instantiate, MockPort, BRIDGE_PATH, genSample } from './test_util.mjs';

const SR = 48000;
const Q = 128;
const { cls: Processor, makeWasiImports } = loadWorklet(SR);
const module = loadModule();
const nowMs = () => performance.now();

// ------------------------------------------------------------ JS reference encoder
class Enc {
  constructor(cap = 1 << 16) { this.buf = new ArrayBuffer(cap); this.dv = new DataView(this.buf); this.len = 0; }
  reserve(n) {
    if (this.len + n <= this.buf.byteLength) return;
    let cap = this.buf.byteLength;
    while (cap < this.len + n) cap *= 2;
    const nb = new ArrayBuffer(cap);
    new Uint8Array(nb).set(new Uint8Array(this.buf, 0, this.len));
    this.buf = nb;
    this.dv = new DataView(nb);
  }
  u8(v) { this.reserve(1); this.dv.setUint8(this.len++, v & 255); }
  u16(v) { this.reserve(2); this.dv.setUint16(this.len, v, true); this.len += 2; }
  u32(v) { this.reserve(4); this.dv.setUint32(this.len, v >>> 0, true); this.len += 4; }
  i32(v) { this.reserve(4); this.dv.setInt32(this.len, v, true); this.len += 4; }
  f32(v) { this.reserve(4); this.dv.setFloat32(this.len, v, true); this.len += 4; }
  bytes() { return new Uint8Array(this.buf, 0, this.len).slice(); }
  rec(op, sig, args) { this.u16(op); this.u16(sig.length); for (let i = 0; i < sig.length; i++) (sig[i] === 'f' ? this.f32(args[i]) : this.i32(args[i] | 0)); }
}
const OPS = {
  pe_set_part_param: [3, 'iif'], pe_set_global_param: [4, 'if'], pe_set_step: [5, 'iiiiiiiff'], pe_set_motion: [6, 'iiif'],
  pe_clear_pattern: [10, ''], pe_play: [11, ''], pe_stop: [12, ''], pe_note_on: [13, 'iif'], pe_set_fx_param: [19, 'iif'],
  pe_set_fx_motion: [20, 'iiiff'], pe_add_timed_event: [28, 'iiiiff'], pe_set_edit_target: [1, 'i'], pe_commit_pending: [2, 'i'],
};
function encodeCmds(cmds) {
  const e = new Enc();
  for (const c of cmds) { const [op, sig] = OPS[c[0]]; e.rec(op, sig, c.slice(1)); }
  return e.bytes();
}

// Deterministic pattern -> {cmds (after clear_pattern), blob}
function lcg(seed) { let s = seed >>> 0; return () => ((s = (Math.imul(s, 1664525) + 1013904223) >>> 0) / 4294967296); }
const MOTION = [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 19, 26, 27, 28, 29, 31, 34];
function makePattern(seed, heavy = false) {
  const r = lcg(seed);
  const R = (n) => Math.floor(r() * n);
  const f = (x) => Math.fround(x);
  const globals = [[0, f(100 + 60 * r())], [1, f(0.2 * r())], [2, 16 * (1 + R(4))], [4, f(0.7)], [7, R(20)], [20, 12 + R(5)], [22, R(4)]];
  const pp = []; // [slot, id, v]
  for (let p = 0; p < 16; p++) {
    pp.push([p, 1, f(0.3 + 0.5 * r())], [p, 2, f(r() - 0.5)], [p, 7, f(0.3 + 0.7 * r())], [p, 16, R(2)], [p, 34, R(3)]);
    if (p >= 8) pp.push([p, 21, R(4)]);
    if (R(3) === 0) pp.push([p, 22, 1 + R(2)]);
  }
  pp.push([16, 1, f(r())], [17, 1, f(r())]);
  const steps = [];
  for (let p = 0; p < 18; p++) for (let s = 0; s < (heavy ? 128 : 32); s++) if (R(heavy ? 2 : 4) === 0)
    steps.push([p, s, 1, 36 + R(40), R(3) ? -1 : 50 + R(20), -1, -1, f(0.3 + 0.7 * r()), f(0.1 + (p >= 8 ? 2 : 0.8) * r())]);
  const lanes = []; // {part, param, pts: [[step, v]]}
  for (let p = 0; p < 18; p++) {
    const nl = p >= 16 ? 1 : (heavy ? 23 : R(3));
    for (let k = 0; k < nl; k++) {
      const param = p >= 16 ? 1 : MOTION[heavy ? k : R(23)];
      const pts = [];
      for (let s = 0; s < 128; s++) if (heavy || R(6) === 0) pts.push([s, f(param === 3 ? 24 * r() - 12 : r())]);
      if (pts.length) lanes.push({ part: p, param, pts });
    }
  }
  const fx = [[7, R(20), f(r()), f(r())], [5, R(20), f(r()), 0], [3, R(20), f(r()), f(r())]];
  const fxm = [];
  for (let i = 0; i < (heavy ? 384 : 10); i++) fxm.push([R(3), heavy ? i % 128 : R(128), R(3) - 1, R(4) ? f(r()) : NaN, f(r())]);
  const ev = [];
  for (let i = 0; i < (heavy ? 4096 : 30); i++) ev.push([R(384), 2, R(16), 7, f(r()), 0]);  // part param events (cutoff)

  const cmds = [];
  for (const [id, v] of globals) cmds.push(['pe_set_global_param', id, v]);
  for (const [s, id, v] of pp) cmds.push(['pe_set_part_param', s, id, v]);
  for (const st of steps) cmds.push(['pe_set_step', ...st]);
  for (const l of lanes) for (const [s, v] of l.pts) cmds.push(['pe_set_motion', l.part, l.param, s, v]);
  fx.forEach(([fl, t, p1, p2], slot) => {
    if (fl & 1) cmds.push(['pe_set_fx_param', slot, 0, t]);
    if (fl & 2) cmds.push(['pe_set_fx_param', slot, 1, p1]);
    if (fl & 4) cmds.push(['pe_set_fx_param', slot, 2, p2]);
  });
  for (const m of fxm) cmds.push(['pe_set_fx_motion', ...m]);
  for (const e of ev) cmds.push(['pe_add_timed_event', ...e]);

  const b = new Enc();
  b.u32(0x31504250); b.u16(1); b.u16(16); b.u32(0); b.u32(0);
  const sec = (id, fill) => { b.u16(id); b.u16(0); const at = b.len; b.u32(0); const st = b.len; fill(); b.dv.setUint32(at, b.len - st, true); };
  sec(1, () => { b.u32(globals.length); for (const [id, v] of globals) { b.u32(id); b.f32(v); } });
  sec(2, () => {
    b.u32(18); b.u32(40);
    const grid = new Float32Array(18 * 40).fill(NaN);
    for (const [s, id, v] of pp) grid[s * 40 + id] = v;
    for (const v of grid) b.f32(v);
  });
  sec(3, () => { b.u32(steps.length); for (const s of steps) { b.u8(s[0]); b.u8(s[1]); b.u8(s[2]); b.u8(0); for (let k = 3; k < 7; k++) b.u8(s[k]); b.f32(s[7]); b.f32(s[8]); } });
  sec(4, () => {
    b.u32(lanes.length);
    for (const l of lanes) {
      b.u8(l.part); b.u8(l.param); b.u16(0);
      const m = [0, 0, 0, 0];
      for (const [s] of l.pts) m[s >> 5] |= 1 << (s & 31);
      for (const w of m) b.u32(w);
      for (const [, v] of l.pts) b.f32(v);
    }
  });
  sec(5, () => { b.u32(3); for (const [fl, t, p1, p2] of fx) { b.u32(fl); b.f32(t); b.f32(p1); b.f32(p2); } });
  sec(6, () => { b.u32(fxm.length); for (const m of fxm) { b.u8(m[0]); b.u8(m[1]); b.u8(m[2]); b.u8(0); b.f32(m[3]); b.f32(m[4]); } });
  sec(7, () => { b.u32(ev.length); for (const e of ev) { b.i32(e[0]); b.u8(e[1]); b.u8(e[2]); b.u16(e[3]); b.f32(e[4]); b.f32(e[5]); } });
  b.dv.setUint32(8, b.len, true);
  return { cmds, blob: b.bytes() };
}

// ------------------------------------------------------------ 1. wasm level
const ex = instantiate(module, makeWasiImports);
check(ex.pe_wire_version() === 1 && ex.pe_pattern_blob_version() === 1, 'wire / blob version 1');
const scratch = ex.malloc(1 << 21);
const consumed = ex.malloc(4);
function wasmBatch(e, u8) {
  new Uint8Array(ex.memory.buffer).set(u8, scratch);
  let off = 0, r;
  while ((r = ex.pe_cmd_batch(e, scratch + off, u8.length - off, consumed)) === -3) {
    off += new Int32Array(ex.memory.buffer, consumed, 1)[0];
    ex.pe_render(e, 0, 0, 0);
  }
  return r;
}
function wasmRender(e, frames) {
  const ptr = ex.malloc(Q * 8);
  const out = new Float32Array(frames * 2);
  for (let d = 0; d < frames; d += Q) {
    const n = Math.min(Q, frames - d);
    ex.pe_render(e, 0, ptr, n);
    out.set(new Float32Array(ex.memory.buffer, ptr, n * 2), d * 2);
  }
  ex.free(ptr);
  return out;
}
const diffCount = (a, b) => { let d = 0; for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) d++; return d + Math.abs(a.length - b.length); };
{
  const { cmds, blob } = makePattern(5);
  const a = ex.pe_create(SR), b = ex.pe_create(SR);
  check(wasmBatch(a, encodeCmds([['pe_set_edit_target', 1], ['pe_clear_pattern'], ...cmds, ['pe_set_edit_target', 0], ['pe_commit_pending', 0], ['pe_play']])) === 0, 'commands via pe_cmd_batch');
  const p = ex.malloc(blob.length);
  new Uint8Array(ex.memory.buffer).set(blob, p);
  check(ex.pe_load_pattern_blob(b, p, blob.length, 1) === 0, `blob accepted (${blob.length} B)`);
  ex.pe_commit_pending(b, 0);
  ex.pe_play(b);
  check(diffCount(wasmRender(a, SR * 3), wasmRender(b, SR * 3)) === 0, 'wasm: blob push renders identically to the command push');
  // fuzz: never trap, rejected blobs change nothing audible
  const r = lcg(77);
  let rej = 0;
  for (let it = 0; it < 1500; it++) {
    const f = blob.slice(0, it % 3 === 0 ? Math.floor(r() * blob.length) : blob.length);
    for (let k = 0; k < 3; k++) f[Math.floor(r() * f.length)] ^= 1 << Math.floor(r() * 8);
    new Uint8Array(ex.memory.buffer).set(f, p);
    const res = ex.pe_load_pattern_blob(b, p, f.length, 1);
    if (res === -1) rej++;
    check(res === 0 || res === -1 || res === -3, 'fuzz result code');
    if (it % 16 === 0) ex.pe_render(b, 0, 0, 0);
    const junk = new Uint8Array(Math.floor(r() * 300));
    for (let k = 0; k < junk.length; k++) junk[k] = Math.floor(r() * 256);
    wasmBatch(b, junk);
  }
  check(rej > 150, `fuzzed blobs rejected safely (${rej}/1500)`);
  ex.free(p);
  ex.pe_destroy(a); ex.pe_destroy(b);
}

// ------------------------------------------------------------ 1b. dynamic FX slots (blob minor 1)
{
  check(ex.pe_pattern_blob_minor() === 1, 'blob minor 1');
  const G_FX_CHAIN = 22, G_FX_SLOT_COUNT = 29, FX_TYPE = 0, FX_ON = 3, FX_INPUT = 4;
  const scene = [
    ...Array.from({ length: 16 }, (_, s) => ['pe_set_step', 8, s, 1, 36 + (s % 5), -1, -1, -1, 0.8, 0.5]),
    ...Array.from({ length: 4 }, (_, s) => ['pe_set_step', 10, 4 * s, 1, 60, 64, 67, -1, 0.7, 2]),
    ['pe_set_part_param', 8, 16, 1], ['pe_set_part_param', 8, 34, 0],
    ['pe_set_part_param', 10, 16, 1], ['pe_set_part_param', 10, 34, 1],
    ['pe_set_fx_param', 0, FX_TYPE, 10], ['pe_set_fx_param', 0, FX_ON, 1],
    ['pe_set_fx_param', 1, FX_TYPE, 3], ['pe_set_fx_param', 2, FX_TYPE, 11],
  ];
  const renderWith = (extra) => {
    const e = ex.pe_create(SR);
    check(wasmBatch(e, encodeCmds([...scene, ...extra, ['pe_play']])) === 0, 'fx batch applied');
    const out = wasmRender(e, SR * 2);
    const st = new Int32Array(ex.memory.buffer, scratch, 128);
    const n = ex.pe_read_state(e, scratch, 128);
    const rejected = st[17];
    ex.pe_destroy(e);
    return { out, n, rejected };
  };
  for (const mode of [1, 2, 3]) {
    const a = renderWith([['pe_set_global_param', G_FX_CHAIN, mode]]);
    const b = renderWith([['pe_set_global_param', G_FX_SLOT_COUNT, 3],
      ['pe_set_fx_param', 1, FX_INPUT, (mode & 1) ? 0 : -1], ['pe_set_fx_param', 2, FX_INPUT, (mode & 2) ? 1 : -1]]);
    check(diffCount(a.out, b.out) === 0 && b.rejected === 0, `wasm: chain mode ${mode} == ops 4/19 slot routing`);
  }
  // 8 slots via ops 4/19: slot 1 content moved to slot 6 (input 0) renders like chain 1->2
  const a = renderWith([['pe_set_global_param', G_FX_CHAIN, 1]]);
  const b = renderWith([['pe_set_global_param', G_FX_SLOT_COUNT, 8], ['pe_set_fx_param', 6, FX_TYPE, 3],
    ['pe_set_fx_param', 6, FX_INPUT, 0], ['pe_set_fx_param', 1, FX_TYPE, 0], ['pe_set_part_param', 10, 34, 6]]);
  check(diffCount(a.out, b.out) === 0, 'wasm: 8 slots, slot 6 <- 0 == chain 1->2 (index invariance)');
  const bad = renderWith([['pe_set_fx_param', 3, FX_INPUT, 3], ['pe_set_fx_param', 8, FX_TYPE, 1]]);
  check(bad.rejected === 2, `cyclic input / slot 8 records rejected (${bad.rejected})`);
  // watch pseudo-parts
  {
    const e = ex.pe_create(SR);
    wasmBatch(e, encodeCmds([['pe_set_global_param', G_FX_SLOT_COUNT, 8], ['pe_set_fx_param', 5, FX_INPUT, 2]]));
    const enc = new Enc();
    enc.u16(32); enc.u16(5); enc.i32(2); enc.i32(32 + 5); enc.i32(FX_INPUT); enc.i32(32 + 5); enc.i32(5);
    check(wasmBatch(e, enc.bytes()) === 0, 'set_watch with FX pseudo-parts');
    wasmRender(e, Q);
    const n = ex.pe_read_state(e, scratch, 128);
    const F = new Float32Array(ex.memory.buffer, scratch, 128);
    check(n === 66 && F[64] === 2 && (F[65] === 0 || F[65] === 1), `watch FX input ${F[64]} running ${F[65]}`);
    ex.pe_destroy(e);
  }
  // blob section 8 (FX_ROUTING) + FX section with 8 slots
  const blobEnc = new Enc();
  blobEnc.u32(0x31504250); blobEnc.u16(1); blobEnc.u16(16); blobEnc.u32(0); blobEnc.u32(0);
  blobEnc.u16(5); blobEnc.u16(0); blobEnc.u32(4 + 16 * 8); blobEnc.u32(8);
  for (let k = 0; k < 8; k++) { blobEnc.u32(1); blobEnc.f32(k === 6 ? 3 : (k === 0 ? 10 : 0)); blobEnc.f32(0); blobEnc.f32(0); }
  blobEnc.u16(8); blobEnc.u16(0); blobEnc.u32(8 + 4 * 7); blobEnc.u32(8); blobEnc.u32(7);
  for (const v of [-1, -1, -1, -1, -1, -1, 0]) blobEnc.i32(v);
  const blob = blobEnc.bytes();
  new DataView(blob.buffer).setUint32(8, blob.length, true);
  {
    const e = ex.pe_create(SR);
    const p = ex.malloc(blob.length);
    new Uint8Array(ex.memory.buffer).set(blob, p);
    check(ex.pe_load_pattern_blob(e, p, blob.length, 0) === 0, 'blob with FX_ROUTING section accepted');
    wasmRender(e, Q);
    check(ex.pe_get_live_fx(e, 6, FX_INPUT) === 0 && ex.pe_get_live_global(e, G_FX_SLOT_COUNT) === 8 &&
      ex.pe_get_live_fx(e, 6, FX_TYPE) === 3, 'blob routing applied');
    const badBlob = blob.slice();
    new DataView(badBlob.buffer).setInt32(badBlob.length - 4, 6, true);  // slot 6 <- 6: cycle
    new Uint8Array(ex.memory.buffer).set(badBlob, p);
    check(ex.pe_load_pattern_blob(e, p, badBlob.length, 0) === -1, 'blob with self input rejected');
    ex.free(p);
    ex.pe_destroy(e);
  }
}

// ------------------------------------------------------------ 2. bridge + worklet
function makeBridge({ sab }) {
  const processors = [];
  class MockAudioContext {
    constructor() { this.sampleRate = SR; this.state = 'running'; this.currentTime = 0; this.destination = {}; this.audioWorklet = { addModule: async () => {} }; }
    resume() { return Promise.resolve(); }
    close() { return Promise.resolve(); }
  }
  class MockAudioWorkletNode {
    constructor() {
      this.proc = new Processor();
      processors.push(this.proc);
      this.port = new MockPort();
      this.port.peer = this.proc.port;
      this.proc.port.peer = this.port;
    }
    connect() {}
    disconnect() {}
  }
  const wasmBytes = fs.readFileSync(new URL('../../../app/web/pulse/pulse_engine.wasm', import.meta.url));
  const sandbox = {
    console, Promise, URL, WebAssembly, Float32Array, Uint8Array, Int32Array, DataView, Map, TextDecoder, Date, setTimeout,
    Number, Math, JSON, Array, Object, String, Error, ArrayBuffer,
    crossOriginIsolated: sab,
    document: { currentScript: { src: 'https://example.test/app/pulse/pulse_bridge.js' }, baseURI: 'https://example.test/app/' },
    AudioContext: MockAudioContext,
    AudioWorkletNode: MockAudioWorkletNode,
    navigator: {},
    fetch: async () => new Response(wasmBytes, { headers: { 'content-type': 'application/wasm' } }),
  };
  if (sab) { sandbox.SharedArrayBuffer = SharedArrayBuffer; sandbox.Atomics = Atomics; }
  sandbox.window = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(BRIDGE_PATH, 'utf8'), sandbox, { filename: BRIDGE_PATH });
  return { pb: sandbox.pulsebox, processors, sandbox };
}
function makeOutputs() { return [[new Float32Array(Q), new Float32Array(Q)]]; }
function runQ(proc, n, collect) {
  const o = makeOutputs();
  for (let i = 0; i < n; i++) {
    proc.process([], o, {});
    globalThis.currentTime += Q / SR;
    if (collect) for (let k = 0; k < Q; k++) collect.push(o[0][0][k], o[0][1][k]);
  }
}
const tick = () => new Promise((res) => setTimeout(res, 0));

for (const sab of [true, false]) {
  const tag = sab ? '[sab]' : '[transfer]';
  const { pb, processors } = makeBridge({ sab });
  // cmd() before init + cmdBatch
  pb.cmd('pe_set_global_param', 0, 133);
  await pb.init();
  const proc = processors[0];
  check(pb.wire.version === 1 && pb.wire.sab === sab, `${tag} wire info (sab ${pb.wire.sab})`);
  check(proc.wire && proc.wire.sab === sab, `${tag} worklet in wire mode`);
  check(pb.readState() === -1 || pb.readoutI32[0] === 0, `${tag} no readout before the first quantum`);

  const { cmds, blob } = makePattern(9);
  pb.setWatch([9, 7, 0, 1, 16, 1]);
  pb.cmdBatch(encodeCmds([['pe_set_edit_target', 1], ['pe_clear_pattern'], ...cmds.slice(0, 200)]));
  pb.cmdBatch(encodeCmds([...cmds.slice(200), ['pe_set_edit_target', 0], ['pe_commit_pending', 0], ['pe_play']]));
  check(pb.state.playing === true, `${tag} local transport from cmdBatch(play)`);
  await tick();
  const outA = [];
  runQ(proc, 4 * 375, outA);
  // reference: same stream applied directly
  const e = ex.pe_create(SR);
  ex.pe_set_global_param(e, 0, 133);
  wasmBatch(e, encodeCmds([['pe_set_edit_target', 1], ['pe_clear_pattern'], ...cmds, ['pe_set_edit_target', 0], ['pe_commit_pending', 0], ['pe_play']]));
  const ref = wasmRender(e, 4 * 375 * Q);
  let d = 0;
  for (let i = 0; i < outA.length; i++) if (outA[i] !== ref[i]) d++;
  check(d === 0, `${tag} worklet output == direct render of the same binary stream (${d} diffs)`);

  // readout block
  if (!sab) await tick();
  const seq = pb.readState();
  const I = pb.readoutI32, F = pb.readoutF32;
  const pe = proc.exports, eng = proc.engine;
  check(seq >= 0 && I[0] === 1 && I[1] === 67 && I[15] === 3, `${tag} readout header (seq ${seq}, words ${I[1]})`);
  if (sab) {
    check(I[4] === pe.pe_get_current_step(eng) && I[5] === pe.pe_get_current_tick(eng) && I[3] === 1, `${tag} readout step/tick live`);
    check(F[21] === pe.pe_get_master_level(eng) && F[41] === pe.pe_get_part_level(eng, 0), `${tag} readout levels == engine`);
    check(F[64] === pe.pe_get_live_param(eng, 9, 7) && F[66] === pe.pe_get_live_param(eng, 16, 1), `${tag} watch values`);
  } else {
    check(I[3] === 1 && I[4] >= 0, `${tag} readout (<= 30 Hz snapshot) playing`);
  }
  check(Math.abs(F[20] - Math.fround(cmds[0][2])) < 1e-6, `${tag} readout bpm = pattern bpm`);
  check((I[63] & 1) === (sab ? 1 : 0) && (I[63] & 2) === 2 && (I[59] >>> 0) > 1000, `${tag} host words (flags ${I[63]}, quanta ${I[59] >>> 0})`);
  check(I[16] >>> 0 >= cmds.length, `${tag} records applied ${I[16] >>> 0}`);

  // raw events
  if (!sab) await tick();
  let nEv = pb.drainEvents();
  const U = pb.eventsU8, EI = pb.eventsI32;
  let ons = 0;
  for (let i = 0; i < nEv; i++) if (U[24 * i + 12] === 0) ons++;
  check(nEv > 10 && ons > 0, `${tag} drainEvents: ${nEv} raw events (${ons} note-ons)`);
  const fr = (EI[0] >>> 0) + EI[1] * 4294967296;
  check(nEv === 0 || (fr >= 0 && fr <= (I[8] >>> 0) + I[9] * 4294967296 + Q), `${tag} event frame on the engine timeline`);
  check(pb.drainEvents() === 0, `${tag} drain empties`);

  // pattern switch via blob (PENDING) + commit at loop end through cmdBatch record
  const p2 = makePattern(10);
  pb.loadPatternBlob(p2.blob, 1);
  pb.cmd('pe_commit_pending', 1);
  await tick();
  runQ(proc, 16);  // transfer readout: <= 30 Hz snapshot
  await tick();
  pb.readState();
  check(pb.readoutI32[18] === 1 && pb.readoutI32[7] === 1, `${tag} blob loaded, commit pending (blobs ${pb.readoutI32[18]})`);

  // fences: loadSample stays ordered with ring commands
  const lp = pb.loadSample(3, genSample(4800), 4800, 1, SR, 0, 0, -1, 60);
  pb.cmd('pe_set_part_param', 5, 23, 3);
  await tick();
  runQ(proc, 2);
  let ok = false;
  try { await lp; ok = true; } catch (_) { /* */ }
  check(ok, `${tag} loadSample resolved (fence ${sab ? 'applied in ring order' : 'n/a'})`);

  // ROM via the main-thread fallback (no Worker in Node): 32 kHz waves loaded into the worklet
  const rp = pb.romGenerate(0, 3);
  for (let k = 0; k < 40 && pb.romState(2) !== 1; k++) { await tick(); runQ(proc, 1); }
  const romDone = await rp;
  check(romDone === 3 && pb.romState(0) === 1 && pe.pe_rom_state(eng, 2) === 1, `${tag} romGenerate via 32 kHz render + load (${romDone})`);

  // legacy compat: state + onEvents synthesised from wire data
  const legacy = [];
  pb.onEvents = (evs) => legacy.push(...evs);
  check(pb.state.liveParams.length === 720 && pb.state.partLevels.length === 16, `${tag} legacy state shape`);

  if (sab) {
    // ring wrap + overflow backlog: 12 x heavy blob (~290 KB) without consuming
    const heavy = makePattern(3, true).blob;
    for (let k = 0; k < 12; k++) pb.loadPatternBlob(heavy, 1);
    const h = new Int32Array(proc.ring.i32.buffer, 0, 16);
    check(Atomics.load(h, 5) > 0, `${tag} overflow backlog used (${Atomics.load(h, 5)} waits)`);
    for (let k = 0; k < 60; k++) { runQ(proc, 1); await tick(); }
    pb.readState();
    check(pb.readoutI32[18] === 13 && pb.readoutI32[19] === 0, `${tag} all 12 heavy blobs applied across ring wraps (${pb.readoutI32[18]})`);
    check(Atomics.load(h, 0) === Atomics.load(h, 1), `${tag} ring drained`);
    // BPM latency: cmd -> applied in the next quantum
    pb.cmd('pe_set_global_param', 0, 177);
    await tick();
    runQ(proc, 1);
    pb.readState();
    check(pb.readoutF32[20] === 177, `${tag} BPM change visible after 1 quantum`);
    // fuzz the ring with junk records: worklet must not fail
    const r = lcg(5);
    for (let k = 0; k < 200; k++) {
      const n = 4 * (1 + Math.floor(r() * 30));
      const j = new Uint8Array(n);
      for (let q = 0; q < n; q++) j[q] = Math.floor(r() * 256);
      j[1] = j[1] & 0x7F;  // no host opcodes from Dart
      j[2] = Math.floor(r() * (n / 4)); j[3] = 0;  // valid framing for one record, junk afterwards
      pb.cmdBatch(j);
      runQ(proc, 1);
    }
    check(!proc.failed && proc.exports, `${tag} worklet survives junk batches`);
    const before = pb.lastError;
    pb.cmdBatch(new Uint8Array([5, 0, 9, 0, 1, 0, 0, 0]));  // truncated record
    check(/malformed/.test(pb.lastError || '') && pb.lastError !== before || /malformed/.test(before || ''), `${tag} malformed batch rejected by the bridge`);
    pb.cmd('pe_play');
    await tick();
    runQ(proc, 400);
    await new Promise((res) => setTimeout(res, 20));  // legacy pump (10 ms interval) - setInterval absent in sandbox
  }
  check(typeof pb.perf === 'object' && pb.perf.mode === (sab ? 'sab' : 'transfer'), `${tag} perf.mode`);
  ex.pe_destroy(e);
}

// ------------------------------------------------------------ 3. benchmarks
{
  const heavy = makePattern(3, true), typical = makePattern(1, false);
  const results = [];
  for (const [label, pat] of [['typical', typical], ['heavy', heavy]]) {
    const cmdBytes = encodeCmds(pat.cmds);
    const e = ex.pe_create(SR);
    const p = ex.malloc(pat.blob.length);
    new Uint8Array(ex.memory.buffer).set(pat.blob, p);
    const reps = label === 'heavy' ? 20 : 200;
    // blob: main (copy) + decode
    let t0 = nowMs();
    for (let i = 0; i < reps; i++) { new Uint8Array(ex.memory.buffer).set(pat.blob, p); ex.pe_load_pattern_blob(e, p, pat.blob.length, 1); ex.pe_render(e, 0, 0, 0); }
    const blobUs = (nowMs() - t0) * 1000 / reps;
    // commands through the binary batch (worst case for the queue: one record per field)
    t0 = nowMs();
    for (let i = 0; i < reps; i++) { wasmBatch(e, encodeCmds([['pe_set_edit_target', 1], ['pe_clear_pattern']])); wasmBatch(e, cmdBytes); ex.pe_render(e, 0, 0, 0); }
    const batchUs = (nowMs() - t0) * 1000 / reps;
    // legacy: JS arrays + per-command wasm calls (what the v3 worklet did) + structured clone
    t0 = nowMs();
    for (let i = 0; i < Math.max(2, reps / 4); i++) {
      const arr = structuredClone(pat.cmds);
      for (const c of arr) ex[c[0]](e, ...c.slice(1));
      ex.pe_render(e, 0, 0, 0);
    }
    const legacyUs = (nowMs() - t0) * 1000 / Math.max(2, reps / 4);
    results.push({ label, blobBytes: pat.blob.length, cmdBytes: cmdBytes.length, cmds: pat.cmds.length, blobUs, batchUs, legacyUs });
    ex.free(p);
    ex.pe_destroy(e);
  }
  for (const r of results)
    console.log(`bench pattern switch (${r.label}): blob ${r.blobBytes} B ${r.blobUs.toFixed(0)} us | binary cmds ${r.cmds} rec ${r.cmdBytes} B ${r.batchUs.toFixed(0)} us | legacy arrays ${r.legacyUs.toFixed(0)} us`);
  check(results[1].blobUs < results[1].legacyUs, 'blob switch faster than legacy command push');

  // 16 x mute toggle: encoded bytes + decode, engine render cost muted vs unmuted
  const e = ex.pe_create(SR);
  const enc = new Enc();
  for (let p = 0; p < 16; p++) enc.rec(3, 'iif', [p, 20, 1]);
  const mb = enc.bytes();
  let t0 = nowMs();
  for (let i = 0; i < 1000; i++) wasmBatch(e, mb);
  const muteUs = (nowMs() - t0) * 1000 / 1000;
  console.log(`bench 16x mute toggle: ${mb.length} B, apply ${muteUs.toFixed(1)} us (one batch)`);
  const busy = makePattern(4, false);
  for (const muted of [0, 1]) {
    const e2 = ex.pe_create(SR);
    wasmBatch(e2, encodeCmds([...busy.cmds, ['pe_play']]));
    wasmRender(e2, SR * 4);  // let tails settle after mute
    for (let p = 0; p < 16; p++) ex.pe_set_part_param(e2, p, 20, muted);
    wasmRender(e2, SR * 5);
    t0 = nowMs();
    wasmRender(e2, SR * 10);
    const ms = nowMs() - t0;
    console.log(`bench render 10 s, ${muted ? 'all 16 parts muted' : 'unmuted'}: ${ms.toFixed(1)} ms (${(1000 / ms * 10).toFixed(0)}x realtime)`);
    ex.pe_destroy(e2);
  }
  ex.pe_destroy(e);
}

finish('test_wire (web)');
