// test_touchpad.mjs — Master-FX touch pad end-to-end on the web build
// (bug "the touch pad seems to do nothing").
//
//   node packages/pulse_engine/web_build/test_touchpad.mjs
//
// Drives the REAL pulse_bridge.js + pulse_worklet.js + pulse_engine.wasm
// (SAB mode: real SharedArrayBuffer/Atomics, crossOriginIsolated mocked, and
// transfer mode) with the exact W1 records the Dart app emits for the touch
// pad (PerformanceController.touchDown/touchMove/touchUp ->
// setMfx -> pe_set_global_param MFX_X(9) / MFX_Y(10) / MFX_ON(8), one
// cmdBatch per pointer event, see app/test/touch_pad_commands_test.dart),
// then checks
//   * engine state: readout W3 words 26..28 (live MFX on/x/y) and the FX slot 0
//     words 29..32 (C-decision: slot 0 ON/P1/P2 = MFX_ON/X/Y),
//   * HOLD on/off release semantics,
//   * the legacy `pulsebox.state.liveGlobals/liveFx` objects (devtools) follow
//     the engine also when Dart reads the raw readout (bug: they stayed at
//     the initial {mfxOn:0, mfxX:.5, mfxY:.5} / zeros in wire mode),
//   * audibility: touching changes the output when a playing part feeds FX 1,
//     does nothing when no part feeds it, and the factory routing (v3: drums
//     except kick + synths except bass -> FX 1) makes the effect clearly
//     audible on a "Deep House"-like pattern vs the old routing (STAB only).
import fs from 'node:fs';
import vm from 'node:vm';
import { check, finish, loadWorklet, MockPort, BRIDGE_PATH, WASM_PATH, tableNames, loadModule, instantiate } from './test_util.mjs';

const SR = 48000;
const Q = 128;
const { cls: Processor, makeWasiImports } = loadWorklet(SR);
const ex = instantiate(loadModule(), makeWasiImports);

// ---- W1 records (same layout as Dart's CommandBatchEncoder) ----------------
const OPS = {
  pe_set_edit_target: [1, 'i'], pe_commit_pending: [2, 'i'], pe_set_part_param: [3, 'iif'],
  pe_set_global_param: [4, 'if'], pe_set_step: [5, 'iiiiiiiff'], pe_clear_pattern: [10, ''], pe_play: [11, ''],
  pe_set_fx_param: [19, 'iif'],
};
function encode(cmds) {
  let n = 0;
  for (const c of cmds) n += 4 + 4 * OPS[c[0]][1].length;
  const buf = new ArrayBuffer(n), dv = new DataView(buf);
  let o = 0;
  for (const c of cmds) {
    const [op, sig] = OPS[c[0]];
    dv.setUint16(o, op, true); dv.setUint16(o + 2, sig.length, true); o += 4;
    for (let i = 0; i < sig.length; i++, o += 4) {
      if (sig[i] === 'f') dv.setFloat32(o, c[1 + i], true); else dv.setInt32(o, c[1 + i] | 0, true);
    }
  }
  return new Uint8Array(buf);
}
const G_MFX_ON = 8, G_MFX_X = 9, G_MFX_Y = 10;
// What PerformanceController.setMfx sends (order X, Y, ON) — one batch per pointer event.
const mfxBatch = (on, x, y) => encode([
  ['pe_set_global_param', G_MFX_X, x], ['pe_set_global_param', G_MFX_Y, y], ['pe_set_global_param', G_MFX_ON, on ? 1 : 0],
]);

// ---- a "Deep House"-like pattern (factory A01 shape: 124 BPM, 2 bars) -------
const OSC = tableNames(ex, 0), FLT = tableNames(ex, 1), MFX = tableNames(ex, 4);
const osc = (re) => OSC.findIndex((n) => re.test(n));
const TAPE = MFX.indexOf('Tape Delay');
const LPF24 = FLT.indexOf('LPF 24dB');
const P = { OSC: 0, LEVEL: 1, FILTER: 6, CUTOFF: 7, RES: 8, EG: 9, DECAY: 14, SEND: 16, VOICE: 21, SELECT: 34, KIND: 38 };
const KICK = 0, CLAP = 2, CHH = 3, OHH = 4, SHAKER = 9, BASS = 10, LEAD = 11, PAD = 12, STAB = 13, PLUCK = 14, FXP = 15;
const DRUMS = [[KICK, /^Kick Deep/, 'X...x...x...x...', 0.95], [CLAP, /^Clap Classic/, '....x.......x...', 0.7],
  [CHH, /^Hat Closed Metal/, '.o.o.o.o.o.o.o.o', 0.55], [OHH, /^Hat Open Metal/, '..x...x...x...x.', 0.5],
  [SHAKER, /^Shaker/, 'oooooooooooooooo', 0.45]];
// Routing presets (parts with PE_P_MFX_SEND = 1, FX_SELECT 0 = FX 1).
const ROUTING_OLD = [LEAD, PAD, STAB, PLUCK, FXP];  // v2/v3.0 default kit: synths except bass
const ROUTING_NEW = [1, 2, 3, 4, 5, 6, 7, 8, 9, LEAD, PAD, STAB, PLUCK, FXP];  // drums except kick + synths except bass
function patternCmds(sends) {
  const c = [['pe_set_edit_target', 1], ['pe_clear_pattern'], ['pe_set_global_param', 0, 124], ['pe_set_global_param', 2, 32],
    ['pe_set_fx_param', 0, 0, TAPE], ['pe_set_fx_param', 0, 1, 0.5], ['pe_set_fx_param', 0, 2, 0.5]];
  for (const [p, re, grid, lvl] of DRUMS) {
    c.push(['pe_set_part_param', p, P.OSC, osc(re)], ['pe_set_part_param', p, P.LEVEL, lvl], ['pe_set_part_param', p, P.KIND, 1]);
    for (let s = 0; s < 32; s++) {
      const ch = grid[s % 16];
      if (ch !== '.') c.push(['pe_set_step', p, s, 1, 60, -1, -1, -1, ch === 'X' ? 1 : ch === 'x' ? 0.85 : 0.4, 0.5]);
    }
  }
  for (const p of [BASS, STAB]) {
    c.push(['pe_set_part_param', p, P.OSC, osc(/^Saw$/)], ['pe_set_part_param', p, P.FILTER, LPF24], ['pe_set_part_param', p, P.KIND, 2]);
  }
  c.push(['pe_set_part_param', BASS, P.CUTOFF, 0.32], ['pe_set_part_param', BASS, P.EG, 0.45], ['pe_set_part_param', BASS, P.LEVEL, 0.75]);
  for (const [s, n] of [[2, 33], [6, 33], [10, 36], [14, 31], [18, 38], [22, 38], [26, 41], [30, 40]]) c.push(['pe_set_step', BASS, s, 1, n, -1, -1, -1, 0.85, 0.45]);
  c.push(['pe_set_part_param', STAB, P.CUTOFF, 0.5], ['pe_set_part_param', STAB, P.DECAY, 0.32], ['pe_set_part_param', STAB, P.VOICE, 2],
    ['pe_set_part_param', STAB, P.LEVEL, 0.5]);
  for (const s of [3, 10, 19, 26, 29]) c.push(['pe_set_step', STAB, s, 1, 57, 60, 64, 67, 0.8, 0.3]);
  for (let p = 0; p < 16; p++) c.push(['pe_set_part_param', p, P.SEND, sends.includes(p) ? 1 : 0], ['pe_set_part_param', p, P.SELECT, 0]);
  c.push(['pe_set_edit_target', 0], ['pe_commit_pending', 0], ['pe_play']);
  return encode(c);
}

// ---- real bridge + worklet in a sandbox (same harness as test_wire.mjs) -----
function makeBridge(sab) {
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
  const wasmBytes = fs.readFileSync(WASM_PATH);
  const sandbox = {
    console, Promise, URL, WebAssembly, Float32Array, Uint8Array, Int32Array, DataView, Map, TextDecoder, Date, setTimeout,
    Number, Math, JSON, Array, Object, String, Error, ArrayBuffer,
    crossOriginIsolated: sab,
    document: { currentScript: { src: 'https://example.test/app/pulse/pulse_bridge.js' }, baseURI: 'https://example.test/app/' },
    AudioContext: MockAudioContext, AudioWorkletNode: MockAudioWorkletNode, navigator: {},
    fetch: async () => new Response(wasmBytes, { headers: { 'content-type': 'application/wasm' } }),
  };
  if (sab) { sandbox.SharedArrayBuffer = SharedArrayBuffer; sandbox.Atomics = Atomics; }
  sandbox.window = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(BRIDGE_PATH, 'utf8'), sandbox, { filename: BRIDGE_PATH });
  return { pb: sandbox.pulsebox, processors };
}
const tick = () => new Promise((res) => setTimeout(res, 0));
function runQ(proc, n, out) {
  const o = [[new Float32Array(Q), new Float32Array(Q)]];
  for (let i = 0; i < n; i++) {
    proc.process([], o, {});
    if (out) for (let k = 0; k < Q; k++) out.push(o[0][0][k], o[0][1][k]);
  }
}
async function session(sab, sends) {
  const { pb, processors } = makeBridge(sab);
  await pb.init();
  const proc = processors[0];
  pb.cmdBatch(patternCmds(sends));
  await tick();
  return { pb, proc };
}
// Dart reads the readout itself (WebPulseEngine._pollWire): readState() + views.
// Transfer mode: the worklet posts a readout snapshot at <= 30 Hz (every
// ~13 quanta), so render a few more quanta there before reading.
async function readout(pb, sab, proc) {
  if (!sab) { runQ(proc, 16); await tick(); }
  pb.readState();
  return { I: pb.readoutI32, F: pb.readoutF32 };
}
const rms = (a, from = 0, to = a.length) => { let s = 0; for (let i = from; i < to; i++) s += a[i] * a[i]; return Math.sqrt(s / Math.max(1, to - from)); };
function diffDb(a, b, from) {
  const d = new Float32Array(a.length - from);
  for (let i = from; i < a.length; i++) d[i - from] = a[i] - b[i];
  return 20 * Math.log10(rms(d) / Math.max(1e-12, rms(b, from)) + 1e-12);
}

const Q_SEC = Math.round(SR / Q);   // quanta per second
check(TAPE >= 0 && LPF24 >= 0 && osc(/^Kick Deep/) >= 0, 'tables: Tape Delay, LPF 24dB, Kick Deep found');

for (const sab of [true, false]) {
  const tag = sab ? '[sab]' : '[transfer]';
  // ---------------------------------------------------------------- engine state
  {
    const { pb, proc } = await session(sab, ROUTING_NEW);
    runQ(proc, 10);
    let { I, F } = await readout(pb, sab, proc);
    check(I[0] === 1 && F[26] === 0 && F[27] === 0.5 && F[28] === 0.5, `${tag} before touch: MFX off, X/Y 0.5`);
    check(F[29 + 3] === 0 && F[29 + 4 + 3] === 1 && F[29 + 8 + 3] === 1, `${tag} FX slot 0 off, slots 1/2 on (engine defaults)`);
    // touch down (0.9, 0.8) — HOLD off
    pb.cmdBatch(mfxBatch(true, 0.9, 0.8));
    await tick();
    runQ(proc, 2);
    ({ I, F } = await readout(pb, sab, proc));
    check(F[26] === 1 && Math.abs(F[27] - 0.9) < 1e-6 && Math.abs(F[28] - 0.8) < 1e-6, `${tag} touch down: live MFX on=1 x=0.9 y=0.8 (got ${F[26]} ${F[27]} ${F[28]})`);
    check(F[29 + 3] === 1 && Math.abs(F[29 + 1] - 0.9) < 1e-6 && Math.abs(F[29 + 2] - 0.8) < 1e-6, `${tag} FX slot 0 live ON/P1/P2 == MFX ON/X/Y`);
    // legacy devtools objects follow the engine (bug fix in pulse_bridge.js)
    const st = pb.state;
    check(st.liveGlobals.mfxOn === 1 && Math.abs(st.liveGlobals.mfxX - 0.9) < 1e-6 && Math.abs(st.liveGlobals.mfxY - 0.8) < 1e-6,
      `${tag} pulsebox.state.liveGlobals follows the engine in raw-readout mode (${JSON.stringify(st.liveGlobals)})`);
    check(st.liveFx[3] === 1 && st.liveFx[7] === 1 && st.playing === true, `${tag} pulsebox.state.liveFx / playing follow the engine`);
    // move
    for (const [x, y] of [[0.7, 0.6], [0.5, 0.9], [0.95, 0.85]]) { pb.cmdBatch(mfxBatch(true, x, y)); await tick(); runQ(proc, 1); }
    ({ F } = await readout(pb, sab, proc));
    check(Math.abs(F[27] - 0.95) < 1e-6 && Math.abs(F[28] - 0.85) < 1e-6 && F[26] === 1, `${tag} touch move: last position wins`);
    // up without HOLD: stored slot 0 ON (off) restored at the last position
    pb.cmdBatch(mfxBatch(false, 0.95, 0.85));
    await tick();
    runQ(proc, 2);
    ({ I, F } = await readout(pb, sab, proc));
    check(F[26] === 0 && F[29 + 3] === 0, `${tag} touch up without HOLD: MFX off`);
    // with HOLD (setMfxHold(true) sends nothing; touchUp sends nothing)
    pb.cmdBatch(mfxBatch(true, 0.2, 0.3));
    await tick();
    runQ(proc, 2);
    runQ(proc, 50);  // released: no records
    ({ I, F } = await readout(pb, sab, proc));
    check(F[26] === 1 && Math.abs(F[27] - 0.2) < 1e-6, `${tag} touch up with HOLD: MFX stays on at the last position`);
    // HOLD off (PatternController.setMfxHold(false) -> MFX_ON 0)
    pb.cmdBatch(encode([['pe_set_global_param', G_MFX_ON, 0]]));
    await tick();
    runQ(proc, 2);
    ({ I, F } = await readout(pb, sab, proc));
    check(F[26] === 0, `${tag} HOLD off: MFX off`);
    check(I[17] === 0 && pb.lastError == null, `${tag} no rejected records (${I[17]}), no bridge error`);
  }
  if (!sab) continue;  // audio checks once (transfer mode renders identically, see test_wire.mjs)

  // ---------------------------------------------------------------- audibility
  // A/B: identical sessions, B touches at t = 2 s (x 0.9, y 0.8) and holds.
  async function ab(sends, hold = true) {
    const a = await session(true, sends), b = await session(true, sends);
    const outA = [], outB = [];
    runQ(a.proc, 2 * Q_SEC, outA); runQ(b.proc, 2 * Q_SEC, outB);
    b.pb.cmdBatch(mfxBatch(true, 0.9, 0.8));
    await tick();
    runQ(a.proc, Q_SEC, outA); runQ(b.proc, Q_SEC, outB);
    if (!hold) { b.pb.cmdBatch(mfxBatch(false, 0.9, 0.8)); await tick(); }
    runQ(a.proc, 3 * Q_SEC, outA); runQ(b.proc, 3 * Q_SEC, outB);
    let pre = 0;
    for (let i = 0; i < 2 * Q_SEC * Q * 2; i++) if (outA[i] !== outB[i]) pre++;
    return { pre, db: diffDb(outB, outA, 2 * Q_SEC * Q * 2), rmsA: rms(outA) };
  }
  const none = await ab([]);
  check(none.pre === 0, 'A/B: identical before the touch');
  check(none.db < -90, `no part feeds FX 1: touching is inaudible (wet-dry ${none.db.toFixed(1)} dB) -> UI hint needed`);
  const stabOnly = await ab([STAB]);
  const oldR = await ab(ROUTING_OLD);
  const newR = await ab(ROUTING_NEW);
  const newNoHold = await ab(ROUTING_NEW, false);
  console.log(`  wet-dry difference after touch (x .9, y .8, Tape Delay): none ${none.db.toFixed(1)} dB, ` +
    `old routing (STAB) ${oldR.db.toFixed(1)} dB, new routing ${newR.db.toFixed(1)} dB, new without hold ${newNoHold.db.toFixed(1)} dB`);
  check(Math.abs(stabOnly.db - oldR.db) < 1e-6, 'old routing == STAB only (other sending synths are silent in the pattern)');
  check(newR.db > -16, `new factory routing: effect clearly audible (${newR.db.toFixed(1)} dB re. dry)`);
  check(newR.db > oldR.db + 6, `new routing at least 6 dB more effect than the old (${newR.db.toFixed(1)} vs ${oldR.db.toFixed(1)} dB)`);
  check(newNoHold.db > -20 && newNoHold.db < newR.db, 'without hold the effect is audible while touched (and tails after release)');
}

finish('test_touchpad (web)');
