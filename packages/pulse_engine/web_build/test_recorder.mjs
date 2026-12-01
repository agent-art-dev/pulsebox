// test_recorder.mjs — audio recording paths of the web bridge (UX v5 §1/§2).
//
//   node packages/pulse_engine/web_build/test_recorder.mjs
//
//  1. Engine capture (pe_capture_*) through the bridge in wire mode (SAB and
//     transfer): captureStop resolves with the recording.
//  2. Recorder tap (recStart / recPause / recStop): the worklet streams the
//     audible output (or the input) in chunks; pause skips audio; the result
//     equals what was played; no engine capture buffer is allocated.
//  3. Preview (previewPlay / previewStop / previewPosition) on the AudioContext.
//  4. Ribbon notes reach drainEvents() as ARP_NOTE_ON/OFF with loop ticks,
//     also after the first drain (LiveRecorder input).
import fs from 'node:fs';
import vm from 'node:vm';
import { check, finish, loadWorklet, MockPort, BRIDGE_PATH, WASM_PATH } from './test_util.mjs';

const SR = 48000;
const Q = 128;
const { cls: Processor } = loadWorklet(SR);
const wasmBytes = fs.readFileSync(WASM_PATH);

function makeBridge({ sab }) {
  const processors = [];
  const sources = [];
  class MockBuffer {
    constructor(ch, frames, rate) {
      this.numberOfChannels = ch; this.length = frames; this.sampleRate = rate; this.duration = frames / rate;
      this.ch = []; for (let c = 0; c < ch; c++) this.ch.push(new Float32Array(frames));
    }
    getChannelData(c) { return this.ch[c]; }
  }
  class MockAudioContext {
    constructor() { this.sampleRate = SR; this.state = 'running'; this.currentTime = 0; this.destination = {}; this.audioWorklet = { addModule: async () => {} }; }
    resume() { return Promise.resolve(); }
    close() { return Promise.resolve(); }
    createBuffer(ch, frames, rate) { return new MockBuffer(ch, frames, rate); }
    createBufferSource() {
      const s = { buffer: null, started: null, stopped: false, connected: false, onended: null,
        connect() { this.connected = true; }, disconnect() { this.connected = false; },
        start(when, offset) { this.started = { when, offset }; }, stop() { this.stopped = true; } };
      sources.push(s);
      return s;
    }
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
  return { pb: sandbox.pulsebox, processors, sources };
}

const tick = () => new Promise((res) => setTimeout(res, 0));
function runQ(proc, n, collect, inputs) {
  const o = [[new Float32Array(Q), new Float32Array(Q)]];
  for (let i = 0; i < n; i++) {
    proc.process(inputs ? inputs(i) : [], o, {});
    if (collect) for (let k = 0; k < Q; k++) collect.push(o[0][0][k], o[0][1][k]);
  }
}

for (const sab of [true, false]) {
  const tag = sab ? '[sab]' : '[transfer]';
  const { pb, processors, sources } = makeBridge({ sab });
  await pb.init();
  const proc = processors[0];
  pb.readState();
  pb.drainEvents();   // the Dart app uses the raw APIs from the start
  for (const m of ['recStart', 'recPause', 'recStop', 'previewPlay', 'previewStop', 'previewPosition'])
    check(typeof pb[m] === 'function', `${tag} pulsebox.${m}()`);

  // ---- 1. engine capture in wire mode
  pb.cmd('pe_set_step', 0, 0, 1, 60, -1, -1, -1, 1.0, 0.5);
  pb.cmd('pe_play');
  pb.cmd('pe_note_on', 8, 60, 1.0);
  pb.captureStart(1, 2, SR);   // 1 s
  await tick();
  runQ(proc, 20);
  const cp = pb.captureStop();
  await tick();
  runQ(proc, 2);
  await tick();
  const cap = await cp;
  check(cap && cap.frames === 20 * Q && cap.channels === 2 && cap.data.length === 40 * Q,
    `${tag} captureStop resolves with the recording in wire mode (${cap && cap.frames} frames)`);

  // ---- 2. recorder tap: master output, stereo, pause / resume
  const before = proc.exports.pe_get_capture_state(proc.engine);
  check(pb.recStart(1, 2) === true, `${tag} recStart`);
  await tick();
  const playedA = [], skipped = [], playedB = [];
  runQ(proc, 300, playedA);            // > 2 chunks (16384 frames)
  pb.recPause(true);
  await tick();
  runQ(proc, 50, skipped);
  pb.recPause(false);
  await tick();
  runQ(proc, 77, playedB);
  await tick();
  const mid = pb.recFrames;
  check(mid > 0 && mid % 16384 === 0, `${tag} chunks streamed while recording (${mid} frames so far)`);
  const rp = pb.recStop();
  await tick();
  const r = await rp;
  const expected = playedA.concat(playedB);
  check(r && r.frames === (300 + 77) * Q && r.channels === 2 && r.sampleRate === SR,
    `${tag} recStop: ${(r && r.frames)} frames (= played minus paused)`);
  let diff = 0, peak = 0;
  for (let i = 0; i < expected.length; i++) {
    if (r.data[i] !== Math.fround(expected[i])) diff++;
    peak = Math.max(peak, Math.abs(r.data[i]));
  }
  check(diff === 0 && peak > 0.01, `${tag} recording == audible output (${diff} diffs, peak ${peak.toFixed(3)})`);
  check(proc.exports.pe_get_capture_state(proc.engine) === before, `${tag} recorder tap allocates no engine capture buffer`);
  check(proc.rec === null && await pb.recStop() === null, `${tag} stopped (worklet idle, recStop -> null)`);

  // mono + input source
  check(pb.recStart(0, 1), `${tag} recStart(input, mono)`);
  await tick();
  const inp = (i) => [[new Float32Array(Q).fill(0.25 + i * 0.001), new Float32Array(Q).fill(-0.05)]];
  runQ(proc, 10, null, inp);
  const ri = await pb.recStop();
  check(ri && ri.frames === 10 * Q && ri.channels === 1 && Math.abs(ri.data[0] - 0.1) < 1e-6 &&
    Math.abs(ri.data[9 * Q] - Math.fround(0.5 * (0.259 - 0.05))) < 1e-6, `${tag} input recording, mono mixdown`);

  // ---- 3. preview
  const audio = new Float32Array([0.1, -0.1, 0.2, -0.2, 0.3, -0.3, 0.4, -0.4]);
  const ok = await pb.previewPlay(audio, 2, SR, 0);
  const src = sources[sources.length - 1];
  check(ok === true && src.connected && src.started && src.buffer.numberOfChannels === 2 && src.buffer.length === 4,
    `${tag} previewPlay starts an AudioBufferSource`);
  check(src.buffer.getChannelData(0)[2] === Math.fround(0.3) && src.buffer.getChannelData(1)[3] === Math.fround(-0.4),
    `${tag} preview deinterleaves`);
  check(pb.previewPosition() === 0, `${tag} previewPosition 0 at start`);
  pb.previewStop();
  check(src.stopped && pb.previewPosition() === -1, `${tag} previewStop`);
  const long = new Float32Array(SR * 2);
  await pb.previewPlay(long, 1, SR, 0.5);
  check(sources[sources.length - 1].started.offset === 0.5, `${tag} preview from an offset`);
  pb.previewStop();

  // ---- 4. ribbon notes in the raw event stream (also after earlier drains)
  pb.drainEvents();
  pb.cmd('pe_ribbon', 3, 1, 0.5, 0.5, 1);
  await tick();
  const counts = { on: 0, off: 0, ticks: [] };
  for (let k = 0; k < 10; k++) {
    runQ(proc, 20);
    await tick();
    const n = pb.drainEvents();
    for (let i = 0; i < n; i++) {
      const t = pb.eventsU8[24 * i + 12], part = pb.eventsU8[24 * i + 13];
      if (part !== 3) continue;
      if (t === 2) { counts.on++; counts.ticks.push(pb.eventsI32[6 * i + 2]); }
      if (t === 3) counts.off++;
    }
  }
  pb.cmd('pe_ribbon', 3, 0, 0.5, 0.5, 0);
  check(counts.on >= 3 && counts.off >= 2 && counts.ticks.every((t) => t >= 0),
    `${tag} ribbon ARP_NOTE_ON/OFF via drainEvents with loop ticks (${counts.on} on, ${counts.off} off)`);
}

finish('test_recorder (web)');
