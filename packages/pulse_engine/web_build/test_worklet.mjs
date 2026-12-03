// test_worklet.mjs — tests app/web/pulse/pulse_worklet.js and pulse_bridge.js
// in Node with mocked AudioWorkletGlobalScope / WebAudio / DOM globals.
//
//   node packages/pulse_engine/web_build/test_worklet.mjs
//
//  1. Processor: silence before init, init/ready, commands (play, set_step
//     with chords, note_on, motion with NaN, stop), v2 state messages (~60 Hz,
//     16 part levels, liveParams 18*41, liveGlobals), non-silent output,
//     input path (process() inputs -> pe_render input), loadSample and
//     capture (ordered with the commands), robustness (garbage commands,
//     mono/odd-sized outputs, wasm memory growth, bad module, traps).
//  2. Bit-exactness: the v2 demo driven through the worklet equals a direct
//     render through the wasm exports.
//  3. Bridge: window.pulsebox v2 contract (docs/WEB.md) end-to-end against the
//     processor through a mocked AudioWorkletNode port: tables, cmd with 10
//     args + NaN, enableInput (mocked getUserMedia), loadSample, capture,
//     renderOffline (== direct render), midi (mocked Web MIDI), files.
import fs from 'node:fs';
import vm from 'node:vm';
import {
  check, finish, loadWorklet, loadModule, instantiate, demoScript, callExport, MockPort,
  BRIDGE_PATH, P, G, genSample,
} from './test_util.mjs';

const SR = 48000;
const Q = 128;
const { cls: Processor, name, makeWasiImports, COMMANDS } = loadWorklet(SR);
const module = loadModule();

check(name === 'pulse-processor', `registered as pulse-processor (${name})`);
check(Object.keys(COMMANDS).length === 31, 'v3 command whitelist (18 + 13)');

/** Creates a processor wired to a main-side MockPort. */
function makeProcessor() {
  const proc = new Processor();
  const main = new MockPort();
  main.peer = proc.port;
  proc.port.peer = main;
  const received = [];
  main.onmessage = (ev) => received.push(ev.data);
  return { proc, main, received };
}

function makeOutputs(channels = 2, frames = Q) {
  const ch = [];
  for (let i = 0; i < channels; i++) ch.push(new Float32Array(frames).fill(0.5));  // garbage
  return [ch];
}

/** Runs `n` quanta; returns peak |sample| across both channels. */
function run(proc, n, outputs = makeOutputs(), inputs = []) {
  let peak = 0;
  for (let i = 0; i < n; i++) {
    const r = proc.process(inputs, outputs, {});
    if (r !== true) throw new Error('process() returned ' + r);
    for (const ch of outputs[0]) for (const s of ch) peak = Math.max(peak, Math.abs(s));
  }
  return peak;
}

// ---- 1. Processor -----------------------------------------------------------------
{
  const { proc, main, received } = makeProcessor();
  // Before init: silence, no throw, commands are queued.
  const out = makeOutputs();
  check(proc.process([], out, {}) === true, 'process() before init returns true');
  check(out[0][0].every((s) => s === 0) && out[0][1].every((s) => s === 0), 'silence before init');
  main.postMessage({
    type: 'cmds', seq: 1, cmds: [
      ['pe_set_step', 0, 0, 1, 60, -1, -1, -1, 1.0, 0.5],
      ['pe_set_step', 0, 4, true, 60, -1, -1, -1, 1.0, 0.5],      // boolean on -> 1
      ['pe_set_step', 0, 8, 1, '60', -1, -1, -1, '0.9', 0.5],     // numeric strings coerced
      ['pe_set_step', 0, 12, 1, 60, -1, -1, -1, 1.0],             // missing gate -> 0
      ['pe_set_step', 10, 0, 1, 57, 60, 64, 67, 0.8, 0.9],        // chord on the pad part
    ],
  });
  run(proc, 4);
  check(received.length === 0, 'no messages before init');

  main.postMessage({ type: 'init', module });
  const ready = received.find((m) => m.type === 'ready');
  check(ready && ready.sampleRate === SR && ready.abiVersion === 3, 'ready message (sampleRate, abiVersion 3)');
  main.postMessage({ type: 'init', module });  // idempotent
  check(received.filter((m) => m.type === 'ready').length === 1, 'init is idempotent');

  // Not playing yet: silent output, state reports stopped.
  run(proc, 375);  // 1 s
  let states = received.filter((m) => m.type === 'state');
  check(states.length >= 59 && states.length <= 61, `~60 state messages per second (${states.length})`);
  const s0 = states[states.length - 1];
  check(s0.playing === false && s0.step === -1, 'state: stopped');
  check(Array.isArray(s0.partLevels) && s0.partLevels.length === 16, 'state: partLevels[16]');
  check(Array.isArray(s0.liveParams) && s0.liveParams.length === 738, 'state: liveParams[18*41]');
  check(Number.isNaN(s0.liveParams[0]) && Math.abs(s0.liveParams[P.LEVEL] - 0.85) < 1e-6, 'liveParams: NaN for non-motion, value for motion');
  check(s0.liveGlobals && s0.liveGlobals.mfxX === 0.5 && s0.liveGlobals.mfxOn === 0, 'state: liveGlobals');
  check(s0.loopCount === 0 && s0.pending === 0 && s0.captureState === 0 && s0.inputLevel === 0, 'state: v2 fields');
  check(s0.framesRendered === 375 * Q, `state: framesRendered ${s0.framesRendered}`);
  check(s0.ackSeq === 1 && s0.dropped === 0, 'state: batch 1 acknowledged, nothing dropped');

  // play -> kick pattern sounds, step advances, levels move.
  received.length = 0;
  main.postMessage({ type: 'cmds', seq: 2, cmds: [['pe_play']] });
  const peak = run(proc, 375);
  states = received.filter((m) => m.type === 'state');
  check(peak > 0.1 && peak <= 1.0, `non-silent, bounded output while playing (peak ${peak.toFixed(3)})`);
  check(states.every((s) => s.playing === true), 'state: playing after pe_play');
  const steps = new Set(states.map((s) => s.step));
  check(steps.size >= 7, `step advances (${[...steps].join(',')})`);
  check(states.some((s) => s.partLevels[0] > 0.1) && states.some((s) => s.masterLevel > 0.1), 'kick level/meter move');

  // note_on on a synth part while playing.
  main.postMessage({ type: 'cmds', seq: 3, cmds: [['pe_set_part_param', 8, P.LEVEL, 1.0], ['pe_note_on', 8, 48, 1.0],
    ['pe_set_part_param', 9, P.MOTION_SEQ, 2], ['pe_set_motion', 9, P.CUTOFF, 0, 0.25],
    ['pe_set_motion', 9, P.CUTOFF, 1, NaN], ['pe_set_motion', 9, P.CUTOFF, 2, 'NaN']] });
  received.length = 0;
  run(proc, 60);
  check(received.some((m) => m.type === 'state' && m.partLevels[8] > 0.01), 'note_on: synth part 9 level > 0');
  const lastS = received.filter((m) => m.type === 'state').pop();
  check(lastS.liveParams[9 * 41 + P.CUTOFF] === 0.25, `motion via cmds (NaN accepted): ${lastS.liveParams[9 * 41 + P.CUTOFF]}`);

  // Garbage: unknown command, malformed entries, NaN, out-of-range part.
  main.postMessage({
    type: 'cmds', seq: 4, cmds: [['nope', 1], 'not-an-array', null, ['pe_set_part_param', 99, 0, 1],
      ['pe_set_global_param', G.BPM, NaN], ['pe_note_off', 8, -1], ['@loadSample'], ['@bogus', 1]],
  });
  main.postMessage({ type: 'cmds', cmds: 'garbage' });
  main.postMessage(null);
  main.postMessage({ type: 'whatever' });
  let threw = false;
  try { run(proc, 20); } catch (e) { threw = true; }
  check(!threw && !received.some((m) => m.type === 'error'), 'garbage commands are ignored');

  // Odd output shapes: mono, 256 frames, extra channels, no outputs.
  const mono = makeOutputs(1);
  run(proc, 2, mono);
  check(mono[0][0].some((s) => s !== 0), 'mono output gets a downmix');
  const big = makeOutputs(2, 256);
  run(proc, 2, big);
  check(big[0][0].some((s) => s !== 0) && big[0][1].some((s) => s !== 0), '256-frame output rendered');
  const four = makeOutputs(4);
  run(proc, 1, four);
  check(four[0][2].every((s) => s === 0) && four[0][3].every((s) => s === 0), 'extra channels are silenced');
  check(proc.process([], [], {}) === true && proc.process([], [[]], {}) === true, 'no outputs: no throw');

  // Views are reused per quantum; re-created after wasm memory growth.
  const viewBefore = proc.buf;
  run(proc, 10);
  check(proc.buf === viewBefore, 'render-buffer view reused across quanta (no per-quantum allocation)');
  const bytesBefore = proc.memory.buffer.byteLength;
  const big64 = proc.exports.malloc(64 << 20);  // forces memory.grow
  check(big64 !== 0 && proc.memory.buffer.byteLength > bytesBefore, 'memory grew');
  const peakAfterGrow = run(proc, 375);
  check(proc.buf !== viewBefore && proc.buf.buffer === proc.memory.buffer, 'view re-created after growth');
  check(peakAfterGrow > 0.1, `output still correct after growth (peak ${peakAfterGrow.toFixed(3)})`);

  // stop
  received.length = 0;
  main.postMessage({ type: 'cmds', seq: 5, cmds: [['pe_stop']] });
  run(proc, 375 * 3);
  const last = received.filter((m) => m.type === 'state').pop();
  check(last.playing === false && last.step === -1 && last.ackSeq === 5, 'state after pe_stop');
  check(last.framesRendered > 0 && Number.isInteger(last.framesRendered), 'framesRendered is a Number');

  // Engine queue overflow is retried, never dropped by the worklet.
  const flood = [];
  for (let i = 0; i < 50000; i++) flood.push(['pe_set_part_param', i % 16, P.PAN, ((i % 21) - 10) / 10]);
  received.length = 0;
  main.postMessage({ type: 'cmds', seq: 6, cmds: flood });
  run(proc, 1);
  check(proc.queue.length > 0, 'oversized batch is split across quanta');
  run(proc, 40);
  const afterFlood = received.filter((m) => m.type === 'state').pop();
  check(proc.queue.length === 0 && afterFlood.ackSeq === 6, 'oversized batch fully applied');
  check(afterFlood.dropped === 0, `nothing dropped by the engine (dropped ${afterFlood.dropped})`);

  // Input: process() inputs feed pe_render (thru + meter), capture via messages.
  received.length = 0;
  main.postMessage({ type: 'cmds', seq: 7, cmds: [['pe_all_notes_off'], ['pe_set_global_param', G.AUDIO_IN_THRU, 1]] });
  const inL = new Float32Array(Q), inR = new Float32Array(Q);
  for (let i = 0; i < Q; i++) inL[i] = inR[i] = 0.4 * Math.sin(2 * Math.PI * 8 * i / Q);
  main.postMessage({ type: 'captureStart', source: 0, channels: 2, maxFrames: 1000 });
  run(proc, 20, makeOutputs(), [[inL, inR]]);
  let st = received.filter((m) => m.type === 'state').pop();
  check(st && Math.abs(st.inputLevel - 0.4) < 0.01, `input level from process() inputs (${st && st.inputLevel})`);
  check(st && st.captureState === 2 && st.captureFrames === 1000, 'capture reached max frames');
  main.postMessage({ type: 'captureStop', id: 77 });
  run(proc, 2, makeOutputs(), [[inL, inR]]);
  const capMsg = received.find((m) => m.type === 'captured');
  check(capMsg && capMsg.id === 77 && capMsg.frames === 1000 && capMsg.channels === 2 && capMsg.data.length === 2000,
    'captured message (id, frames, channels)');
  check(capMsg && capMsg.data[2 * 5] === inL[5] && capMsg.data[2 * 5 + 1] === inR[5], 'captured data equals input');
  // Mono input (one channel) is duplicated; no input -> silence on the input path.
  run(proc, 5, makeOutputs(), [[inL]]);
  run(proc, 5, makeOutputs(), [[]]);
  // Stop before anything was recorded -> empty capture.
  main.postMessage({ type: 'captureStop', id: 78 });
  run(proc, 2);
  const cap2 = received.filter((m) => m.type === 'captured').pop();
  check(cap2 && cap2.id === 78, 'second captureStop answered');
  // loadSample through the ordered queue; then play it.
  const smp = genSample(24000);
  received.length = 0;
  main.postMessage({ type: 'cmds', seq: 8, cmds: [['pe_set_global_param', G.AUDIO_IN_THRU, 0], ['pe_sample_free', 3]] });
  main.postMessage({ type: 'loadSample', id: 5, slot: 3, data: smp, frames: 24000, channels: 1, sampleRate: SR,
    start: 0, end: 0, loopStart: -1, rootNote: 60 });
  main.postMessage({ type: 'loadSample', id: 6, slot: 200, data: smp, frames: 24000, channels: 1, sampleRate: SR });
  main.postMessage({ type: 'cmds', seq: 9, cmds: [['pe_set_part_param', 12, P.OSC_TYPE, 50], ['pe_set_part_param', 12, P.SAMPLE_SLOT, 3],
    ['pe_set_part_param', 12, P.VOICE_ASSIGN, 0], ['pe_note_on', 12, 60, 1.0]] });
  const smpPeak = run(proc, 40);
  const loaded = received.filter((m) => m.type === 'sampleLoaded');
  check(loaded.length === 2 && loaded[0].id === 5 && loaded[0].ok === true, 'sampleLoaded ok (applied after the earlier free)');
  check(loaded.length === 2 && loaded[1].id === 6 && loaded[1].ok === false && /alloc/.test(loaded[1].error), 'bad slot -> error');
  check(smpPeak > 0.05, `sample plays (peak ${smpPeak.toFixed(3)})`);

  // dispose
  main.postMessage({ type: 'dispose' });
  check(proc.process([], makeOutputs(), {}) === false, 'process() returns false after dispose');
}

// Bad module: error message, silence, no throw.
{
  const { proc, main, received } = makeProcessor();
  main.postMessage({ type: 'init', module: 'not a module' });
  const err = received.find((m) => m.type === 'error');
  check(!!err && typeof err.message === 'string', `error reported for bad module (${err && err.message})`);
  const out = makeOutputs();
  check(proc.process([], out, {}) === true && out[0][0].every((s) => s === 0), 'silence after init failure');
}

// Trap inside the engine during process(): caught, reported, silence afterwards.
{
  const { proc, main, received } = makeProcessor();
  main.postMessage({ type: 'init', module });
  // Exports are frozen: swap in a copy whose pe_render traps.
  proc.exports = { ...proc.exports, pe_render: () => { throw new WebAssembly.RuntimeError('unreachable'); } };
  const out = makeOutputs();
  let threw = false;
  try { proc.process([], out, {}); } catch (e) { threw = true; }
  check(!threw && out[0][0].every((s) => s === 0), 'trap in process() is caught, output silent');
  check(received.some((m) => m.type === 'error' && /unreachable/.test(m.message)), 'trap reported as error');
  check(proc.process([], out, {}) === true, 'processor keeps running (silent) after a trap');
}

// ---- 1b. Processor: v3 additions --------------------------------------------------
{
  const { proc, main, received } = makeProcessor();
  main.postMessage({ type: 'init', module });
  run(proc, 1);
  main.postMessage({
    type: 'cmds', seq: 1, cmds: [
      ['pe_set_global_param', G.LENGTH, 128],
      ['pe_set_step', 0, 0, 1, 36, -1, -1, -1, 1.0, 0.5],
      ['pe_set_step', 0, 127, 1, 36, -1, -1, -1, 0.5, 0.5],
      ['pe_set_step', 16, 0, 1, -1, -1, -1, -1, 1, 0.5],          // accent part
      ['pe_set_part_param', 16, P.LEVEL, 1.0],
      ['pe_set_part_param', 0, 33, 1],                            // ACCENT_GROUP drum
      ['pe_set_fx_param', 1, 2, 0.3], ['pe_set_fx_motion', 2, 0, 1, 0.7, NaN],
      ['pe_add_timed_event', 12, 2, 1, P.CUTOFF, 0.4, 0],
      ['pe_play'],
    ],
  });
  received.length = 0;
  run(proc, 40);
  const evMsgs = received.filter((m) => m.type === 'events');
  check(evMsgs.length > 0 && evMsgs.every((m) => m.data instanceof Float64Array && m.data.length % 8 === 0),
    'events messages (Float64Array, 8 per event)');
  const evs = [];
  for (const m of evMsgs) for (let i = 0; i < m.data.length; i += 8) evs.push(Array.from(m.data.subarray(i, i + 8)));
  const on = evs.find((e) => e[2] === 0 && e[3] === 0);
  check(on && on[4] === 36 && on[5] === 127 && on[6] === 0 && on[1] === 0, `note-on event decoded ${on}`);
  check(evs.some((e) => e[2] === 4), 'loop-start event');
  check(evMsgs.every((m) => typeof m.frame0 === 'number' && typeof m.time0 === 'number'), 'events carry frame0/time0');
  let st = received.filter((m) => m.type === 'state').pop();
  check(st && st.transport === 1 && st.tick >= 0 && st.liveFx.length === 12 && st.liveParams.length === 738,
    'v3 state fields');
  check(st && Math.abs(st.liveFx[1 * 4 + 2] - 0.3) < 1e-6 && Math.abs(st.liveFx[2 * 4 + 1] - 0.7) < 1e-6,
    `liveFx p2 slot1 / motion p1 slot2 (${st && st.liveFx})`);
  check(st && st.bpmScan && st.bpmScan.state === 0 && Number.isNaN(st.bpmScan.result), 'bpmScan idle');
  // Pause / resume, step jump over 2^31 (step 127 = bit 31 of m3).
  main.postMessage({ type: 'cmds', seq: 2, cmds: [['pe_pause']] });
  received.length = 0;
  run(proc, 30);
  st = received.filter((m) => m.type === 'state').pop();
  check(st && st.transport === 2 && st.playing === false, 'paused transport state');
  main.postMessage({ type: 'cmds', seq: 3, cmds: [['pe_resume'], ['pe_set_step_jump128', 0, 0, 0, 0x80000000]] });
  received.length = 0;
  run(proc, 200);
  st = received.filter((m) => m.type === 'state').pop();
  check(st && st.transport === 1 && st.step === 127, `step jump128 with bit 31 (step ${st && st.step})`);
  // ROM generation request -> romReady.
  main.postMessage({ type: 'romGenerate', id: 7, first: 0, count: 3 });
  received.length = 0;
  run(proc, 10);
  const rr = received.find((m) => m.type === 'romReady');
  const romCount = proc.exports.pe_table_count(7);
  check(rr && rr.id === 7 && rr.done === Math.min(3, romCount), `romReady (${rr && rr.done} of ${Math.min(3, romCount)})`);
  check(!received.some((m) => m.type === 'error'), 'no errors in v3 flow');
}

// ---- 2. Bit-exactness: worklet vs direct exports -----------------------------------
{
  const script = demoScript();
  // Direct.
  const ex = instantiate(module, makeWasiImports);
  const e = ex.pe_create(SR);
  const ptr = ex.malloc(Q * 8);
  const direct = [];
  for (const seg of script) {
    for (const c of seg.cmds) callExport(ex, e, c);
    for (let done = 0; done < seg.frames; done += Q) {
      ex.pe_render(e, 0, ptr, Math.min(Q, seg.frames - done));
      direct.push(new Float32Array(ex.memory.buffer, ptr, Q * 2).slice());
    }
  }
  // Through the worklet: cmds batches, "@sample" as loadSample messages in order.
  const { proc, main } = makeProcessor();
  main.postMessage({ type: 'init', module });
  let q = 0, mismatches = 0, seq = 1, compared = 0;
  for (const seg of script) {
    let batch = [];
    for (const c of seg.cmds) {
      if (c[0] === '@sample') {
        if (batch.length) main.postMessage({ type: 'cmds', seq: seq++, cmds: batch });
        batch = [];
        main.postMessage({ type: 'loadSample', id: 1, slot: c[1], data: c[3].slice(), frames: c[2], channels: 1,
          sampleRate: SR, start: 0, end: 0, loopStart: -1, rootNote: 60 });
      } else {
        batch.push(c);
      }
    }
    if (batch.length) main.postMessage({ type: 'cmds', seq: seq++, cmds: batch });
    for (let done = 0; done < seg.frames; done += Q, q++) {
      const n = Math.min(Q, seg.frames - done);
      const out = makeOutputs(2, n);
      proc.process([], out, {});
      const d = direct[q];
      for (let i = 0; i < n; i++, compared++) {
        if (out[0][0][i] !== d[2 * i] || out[0][1][i] !== d[2 * i + 1]) mismatches++;
      }
    }
  }
  check(mismatches === 0, `worklet output bit-identical to direct render (${q} quanta, ${compared} frames, ${mismatches} mismatches)`);
}

// ---- 3. Bridge (window.pulsebox) -----------------------------------------------------
await (async () => {
  const log = [];
  const processors = [];
  const midiSent = [];
  // Minimal WebAudio/DOM/MIDI mocks. The AudioWorkletNode's port is wired to a
  // real PulseProcessor instance; the test drives process() manually.
  class MockAudioContext {
    constructor(opts) {
      this.opts = opts;
      this.sampleRate = SR;
      this.state = 'suspended';
      this.destination = {};
      this.audioWorklet = { addModule: async (url) => { log.push(['addModule', url]); } };
    }
    resume() { this.state = 'running'; return Promise.resolve(); }
    close() { this.state = 'closed'; return Promise.resolve(); }
    createMediaStreamSource(stream) {
      log.push(['mediaSource', stream.id]);
      return { connect: (dest) => log.push(['inputConnected', dest === nodeRef.node]) };
    }
  }
  const nodeRef = { node: null };
  class MockAudioWorkletNode {
    constructor(ctx, procName, opts) {
      log.push(['node', procName, opts]);
      this.proc = new Processor();
      processors.push(this.proc);
      this.port = new MockPort();
      this.port.peer = this.proc.port;
      this.proc.port.peer = this.port;
      nodeRef.node = this;
    }
    connect(dest) { log.push(['connect', dest]); }
    disconnect() {}
  }
  const midiInput = { id: 'in1', name: 'Pad Controller', onmidimessage: null };
  const midiOutput = { id: 'out1', name: 'Synth', send: (d) => midiSent.push(d) };
  const midiAccess = {
    inputs: new Map([['in1', midiInput]]),
    outputs: new Map([['out1', midiOutput]]),
    onstatechange: null,
  };
  const created = [];
  const wasmBytes = fs.readFileSync(new URL('../../../app/web/pulse/pulse_engine.wasm', import.meta.url));
  const sandbox = {
    console, Promise, URL, WebAssembly, Object, Array, String, Error, Float32Array, Uint8Array, DataView, Map,
    TextDecoder, Date, setTimeout, Number, Math, JSON,
    document: {
      currentScript: { src: 'https://example.test/app/pulse/pulse_bridge.js' }, baseURI: 'https://example.test/app/',
      createElement: (tag) => {
        const el = { tag, style: {}, listeners: {}, files: null,
          addEventListener(type, fn) { this.listeners[type] = fn; },
          click() { log.push(['click', tag, this.download || this.accept]); if (this.onClickHook) this.onClickHook(this); } };
        created.push(el);
        return el;
      },
      body: { appendChild: (el) => { el.parentNode = sandbox.document.body; }, removeChild: (el) => { el.parentNode = null; } },
    },
    Blob: class { constructor(parts, opts) { this.parts = parts; this.type = opts && opts.type; } },
    AudioContext: MockAudioContext,
    AudioWorkletNode: MockAudioWorkletNode,
    navigator: {
      mediaDevices: { getUserMedia: async (c) => { log.push(['getUserMedia', JSON.stringify(c)]); return { id: 'mic' }; } },
      requestMIDIAccess: async (o) => { log.push(['midi', JSON.stringify(o)]); return midiAccess; },
    },
    fetch: async (url) => {
      log.push(['fetch', url]);
      return new Response(wasmBytes, { headers: { 'content-type': 'application/wasm' } });
    },
  };
  sandbox.URL = class extends URL {};
  sandbox.URL.createObjectURL = (b) => { log.push(['objectURL', b.type]); return 'blob:x'; };
  sandbox.URL.revokeObjectURL = () => {};
  sandbox.window = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(BRIDGE_PATH, 'utf8'), sandbox, { filename: BRIDGE_PATH });
  const pb = sandbox.window.pulsebox;
  check(!!pb, 'window.pulsebox defined');
  for (const m of ['init', 'resume', 'cmd', 'enableInput', 'loadSample', 'captureStart', 'captureStop', 'renderOffline',
    'downloadFile', 'pickFile']) check(typeof pb[m] === 'function', `pulsebox.${m}()`);
  for (const m of ['requestAccess', 'poll', 'send']) check(typeof pb.midi[m] === 'function', `pulsebox.midi.${m}()`);
  check(pb.isRunning === false && pb.sampleRate === 0 && pb.lastError === null && pb.tables === null, 'initial members');
  check(pb.state.playing === false && pb.state.step === -1 && pb.state.partLevels.length === 16 &&
    pb.state.liveParams.length === 738, 'initial state (v3 shape)');

  // Commands before init are buffered; playing updates locally right away.
  pb.cmd('pe_set_step', 0, 0, 1, 60, -1, -1, -1, 1.0, 0.5);
  pb.cmd('pe_set_step', 0, 8, 1, 60, -1, -1, -1, 1.0, 0.5);
  pb.cmd('pe_play');
  check(pb.state.playing === true, 'state.playing set locally on pe_play');
  pb.cmd('pe_bogus');
  check(/unknown command/.test(pb.lastError), 'unknown command sets lastError');
  await Promise.resolve();

  const p1 = pb.init();
  const p2 = pb.init();
  check(p1 === p2, 'init() idempotent (same promise)');
  await p1;
  check(processors.length === 1, 'one AudioWorkletNode created');
  const proc = processors[0];
  const nodeLog = log.find((l) => l[0] === 'node');
  check(nodeLog[1] === 'pulse-processor' && nodeLog[2].outputChannelCount[0] === 2 && nodeLog[2].numberOfInputs === 1,
    'stereo pulse-processor node with one input');
  check(log.some((l) => l[0] === 'addModule' && l[1] === 'https://example.test/app/pulse/pulse_worklet.js'), 'worklet URL relative to bridge');
  check(log.some((l) => l[0] === 'fetch' && l[1] === 'https://example.test/app/pulse/pulse_engine.wasm'), 'wasm URL relative to bridge');
  check(proc.exports !== null, 'worklet received the module and is ready');
  check(proc.queue.length === 1 && proc.queue[0][0][0] === '@bin' && proc.queue[0][0][1].len === 2 * 40 + 4,
    'pre-init commands delivered as one binary batch (2 x set_step + play)');
  // Tables from the main-thread instance.
  const t = pb.tables;
  check(t && t.osc.length >= 52 && t.osc[51].name === 'Audio In' && t.osc[0].name.length > 0 && typeof t.osc[0].category === 'number', 'tables.osc');
  check(t && t.filter.length > 0 && t.mod.length === 30 && t.ifx.length > 0 && t.mfx.length > 0 &&
    t.groove[0] === 'Off' && t.arp[0] === 'Up', 'tables (filter, mod, ifx, mfx, groove, arp)');

  await pb.resume();
  check(pb.isRunning === true, 'isRunning after resume()');
  run(proc, 188);
  check(pb.state.playing === true && pb.state.step >= 0, `bridge state from worklet (step ${pb.state.step})`);
  check(pb.state.partLevels.length === 16 && pb.state.partLevels[0] > 0, 'partLevels[16] from worklet');
  check(pb.state.liveParams.length === 738 && pb.state.liveGlobals.mfxY === 0.5, 'liveParams / liveGlobals from worklet');

  // 10-argument command + NaN.
  pb.cmd('pe_set_step', 10, 4, 1, 57, 60, 64, 67, 0.7, 1.0);
  pb.cmd('pe_set_motion', 10, P.CUTOFF, 0, NaN);
  pb.cmd('pe_set_mfx_motion', 0, -1, 0.3, NaN);
  await Promise.resolve();
  run(proc, 4);
  check(pb.lastError === null || /unknown command/.test(pb.lastError), 'no new error for 10-arg / NaN commands');
  check(proc.queue.length === 0, 'applied');

  // Batching: several cmds in one tick -> one postMessage.
  const sentBefore = proc.port.peer.sent.length;
  pb.cmd('pe_note_on', 8, 48, 1.0);
  pb.cmd('pe_note_off', 8, -1);
  pb.cmd('pe_stop');
  check(pb.state.playing === false, 'state.playing cleared locally on pe_stop');
  proc.postState();
  check(pb.state.playing === false, 'stale worklet state does not override local playing');
  await Promise.resolve();
  const sent = proc.port.peer.sent.slice(sentBefore).filter((m) => m.type === 'bin');
  check(sent.length === 1 && sent[0].len === 16 + 12 + 4, `commands batched per microtask (one binary transfer, ${sent.length} / ${sent[0] && sent[0].len} B)`);
  run(proc, 20);
  check(pb.state.playing === false && pb.state.step === -1, 'worklet confirms stop');

  // enableInput: getUserMedia without processing, source connected to the node.
  await pb.enableInput();
  const gum = log.find((l) => l[0] === 'getUserMedia');
  check(gum && /"echoCancellation":false/.test(gum[1]) && /"autoGainControl":false/.test(gum[1]), 'getUserMedia constraints');
  check(log.some((l) => l[0] === 'inputConnected' && l[1] === true), 'input connected to the worklet node');
  await pb.enableInput();
  check(log.filter((l) => l[0] === 'getUserMedia').length === 1, 'enableInput idempotent');

  // loadSample (transfer) + play it.
  const smp = genSample(12000);
  const lp = pb.loadSample(2, smp, 12000, 1, SR, 0, 0, -1, 60);
  await Promise.resolve();
  run(proc, 1);
  await lp;
  check(smp.length === 0, 'sample buffer transferred (detached)');
  const bad = pb.loadSample(999, new Float32Array(10), 10, 1, SR, 0, 0, -1, 60);
  await Promise.resolve();
  run(proc, 1);
  let rejected = false;
  try { await bad; } catch (e) { rejected = true; }
  check(rejected, 'loadSample rejects on engine error');

  // Capture (resample) through the bridge.
  pb.cmd('pe_note_on', 0, 60, 1.0);
  pb.captureStart(1, 1, 4800);
  await Promise.resolve();
  run(proc, 10);
  const cp = pb.captureStop();
  run(proc, 2);
  const cap = await cp;
  check(cap && cap.frames === 1280 && cap.channels === 1 && cap.data.length === 1280 && cap.sampleRate === SR,
    `captureStop resolves with the recording (${cap && cap.frames} frames)`);
  let capPeak = 0;
  for (const v of cap.data) capPeak = Math.max(capPeak, Math.abs(v));
  check(capPeak > 0.05, `captured audio (${capPeak.toFixed(3)})`);

  // renderOffline == direct render of the same program.
  const prog = [['pe_set_global_param', G.BPM, 128], ['pe_set_part_param', 12, P.OSC_TYPE, 50],
    ['pe_set_part_param', 12, P.SAMPLE_SLOT, 1], ['pe_set_step', 12, 2, 1, 60, -1, -1, -1, 1, 0.5],
    ['pe_set_step', 10, 0, 1, 57, 60, 64, 67, 0.8, 1.0]];
  for (let s2 = 0; s2 < 16; s2 += 4) prog.push(['pe_set_step', 0, s2, 1, 60, -1, -1, -1, 1, 0.5]);
  prog.push(['pe_play']);
  const smpData = genSample(20000);
  const frames = 3 * SR + 77;
  const offline = await pb.renderOffline(prog, [{ slot: 1, data: smpData, frames: 20000, channels: 1, sampleRate: SR,
    start: 0, end: 0, loopStart: -1, rootNote: 60 }], frames, SR);
  check(offline instanceof sandbox.Float32Array && offline.length === frames * 2, `renderOffline length (${offline.length})`);
  const ex2 = instantiate(module, makeWasiImports);
  const e2 = ex2.pe_create(SR);
  const p2ptr = ex2.malloc(8192 * 8);
  const sp = ex2.pe_sample_alloc(e2, 1, 20000, 1, SR);
  new Float32Array(ex2.memory.buffer, sp, 20000).set(smpData);
  ex2.pe_sample_commit(e2, 1);
  ex2.pe_sample_set_points(e2, 1, 0, 0, -1, 60);
  for (const c of prog) callExport(ex2, e2, c);
  let diff = 0, offPeak = 0;
  for (let done = 0; done < frames; done += 8192) {
    const n = Math.min(8192, frames - done);
    ex2.pe_render(e2, 0, p2ptr, n);
    const v = new Float32Array(ex2.memory.buffer, p2ptr, n * 2);
    for (let i = 0; i < n * 2; i++) {
      if (v[i] !== offline[done * 2 + i]) diff++;
      offPeak = Math.max(offPeak, Math.abs(offline[done * 2 + i]));
    }
  }
  check(diff === 0 && offPeak > 0.1, `renderOffline equals a direct render (${diff} diffs, peak ${offPeak.toFixed(3)})`);

  // MIDI.
  check(await pb.midi.requestAccess() === true, 'midi access');
  check(pb.midi.inputs.length === 1 && pb.midi.inputs[0].name === 'Pad Controller' && pb.midi.outputs[0].id === 'out1', 'midi ports');
  for (let i = 0; i < 600; i++) midiInput.onmidimessage({ data: new Uint8Array([0x90, i & 127, 100]), timeStamp: i });
  const events = pb.midi.poll();
  check(events.length === 512 && events[511].data[1] === (599 & 127) && events[0].time === 88, 'midi poll (max 512, newest kept)');
  check(pb.midi.poll().length === 0, 'poll clears');
  pb.midi.send(null, [0xB0, 7, 100]);
  pb.midi.send('nope', [0xB0, 7, 1]);
  check(midiSent.length === 1 && midiSent[0][2] === 100, 'midi send (all / by id)');

  // Files.
  pb.downloadFile('song.pulse', new Uint8Array([1, 2, 3]), 'application/json');
  check(log.some((l) => l[0] === 'click' && l[1] === 'a' && l[2] === 'song.pulse') && log.some((l) => l[0] === 'objectURL'),
    'downloadFile clicks a download link');
  const pick = pb.pickFile('.wav');
  const input = created.filter((c) => c.tag === 'input').pop();
  check(input && input.type === 'file' && input.accept === '.wav', 'pickFile creates a file input');
  input.files = [{ name: 'kick.wav', arrayBuffer: async () => new Uint8Array([9, 8]).buffer }];
  input.listeners.change();
  const picked = await pick;
  check(picked && picked.name === 'kick.wav' && picked.bytes.length === 2 && picked.bytes[0] === 9, 'pickFile result');
  const pick2 = pb.pickFile('.pulse');
  created.filter((c) => c.tag === 'input').pop().listeners.cancel();
  check(await pick2 === null, 'pickFile cancel -> null');
})();

finish('test_worklet');
