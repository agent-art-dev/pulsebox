// pulse_worklet.js — AudioWorkletProcessor hosting the Pulsebox engine
// (WebAssembly build of packages/pulse_engine/src, ABI v3, see docs/WEB.md "v3-Vertrag").
//
// Protocol (AudioWorkletNode.port):
//   main -> worklet  {type:'init', module: WebAssembly.Module}
//                    {type:'cmds', seq, cmds: [[name, a0..a9], ...]}
//                    {type:'loadSample', id, slot, data: Float32Array (transferred),
//                     frames, channels, sampleRate, start, end, loopStart, rootNote}
//                    {type:'captureStart', source, channels, maxFrames}
//                    {type:'captureStop', id}
//                    {type:'romGenerate', id, first, count}
//                    {type:'dispose'}
//   wire v1 (docs/PERFORMANCE.md "Wire formats"):
//                    {type:'wire', sab: {cmd, ev, ro} | null}   switches to wire mode (no legacy state)
//                    {type:'bin', seq, buf: ArrayBuffer (transferred), len}  binary command batch
//                    {type:'roReturn'|'evReturn', buf}        pooled buffers back from the bridge
//                    {type:'romLoad', id, index, data, frames, sampleRate, loopStart, rootNote}
//                    ordered messages carry `fence` in SAB mode (applied at the ring's FENCE record)
//   recorder tap (long audio recordings without an engine capture buffer):
//                    {type:'recStart', source: 0 input | 1 output, channels, paused, bufs: [ArrayBuffer]}
//                    {type:'recPause', paused} | {type:'recBuf', buf} | {type:'recStop', id}
//   worklet -> main  {type:'ready', sampleRate, abiVersion, wireVersion}
//                    wire mode: {type:'bufReturn', buf, seq} | {type:'ro', buf} (<= 30 Hz, transfer mode)
//                    | {type:'ev', buf, count} | {type:'anchor', frame0, time0} (1 Hz) | {type:'romLoaded', id, index, ok}
//                    {type:'state', playing, step, loopCount, pending, partLevels[16],
//                     masterLevel, inputLevel, liveParams[18*40], liveGlobals{mfxOn,mfxX,mfxY},
//                     captureFrames, captureState, framesRendered, dropped, ackSeq,
//                     transport, tick, liveFx[3*4], bpmScan{state,result,confidence},
//                     droppedEvents, tubeOn, frame0, time0}  (~60 Hz)
//                    {type:'events', frame0, time0, data: Float64Array (8 per event, transferred)}
//                    {type:'romReady', id, first, count, done}
//                    {type:'sampleLoaded', id, ok, error}
//                    {type:'captured', id, data: Float32Array (transferred), frames, channels, sampleRate}
//                    {type:'error', message}
//                    {type:'recChunk', buf (transferred), frames, channels} | {type:'recDone', id, frames,
//                     channels, sampleRate}
//
// loadSample / captureStart / captureStop travel through the same ordered queue
// as 'cmds' batches, so they apply in exactly the order they were issued.
//
// Real-time rules for process(): never throw, no allocation per quantum
// (typed-array views are re-created only when wasm memory grows), output
// silence until the engine is ready or after a fatal error. One-off events
// (sample load, capture completion) may allocate.
'use strict';

const NUM_PARTS = 16;
const NUM_PART_SLOTS = 18;         // + accent parts 16/17
const NUM_PART_PARAMS = 41;  // PE_P_COUNT (v3.1: + PART_LENGTH)
const FX_SLOTS = 3;
const EVENT_BYTES = 24;            // sizeof(pe_out_event)
const MAX_EVENTS_PER_POLL = 256;
const G_TUBE_ON = 27;
const P_LEVEL = 1;
const MAX_FRAMES = 128;            // render buffer capacity (one render quantum)
const PE_ERR_QUEUE_FULL = -3;
// Commands applied per quantum. The engine drains its whole queue (32768) in
// every pe_render, so staying below that never hits PE_ERR_QUEUE_FULL; larger
// batches are spread over several quanta.
const MAX_CMDS_PER_QUANTUM = 8192;
const GC_INTERVAL_FRAMES = 48000;  // pe_collect_garbage about once a second
const WASI_ENOSYS = 52;
const WASI_EBADF = 8;
const G_MFX_ON = 8, G_MFX_X = 9, G_MFX_Y = 10;
// ---- wire v1
const PE_BATCH_HOST_RECORD = 1;
const PE_ERR_INVALID_ARG = -1;
const OP_HOST_SEQ = 0xFF01, OP_HOST_FENCE = 0xFF02, OP_HOST_WRAP = 0xFF03;
const RING_HDR = 64;               // bytes before the ring data (SAB header)
const RO_WORDS = 128;              // PE_READOUT_MAX_WORDS
const RO_SAB_HDR = 4;              // words before the block in the readout SAB (seqlock)
const EV_WORDS = 6;                // 24-byte pe_out_event
const EV_POST_CAP = 1024;          // events per 'ev' message (transfer mode)
const BIN_INITIAL = 256 * 1024;    // wasm scratch for batches (grows on demand)
const REC_CHUNK_FRAMES = 16384;    // recorder tap: frames per posted chunk (~0.34 s at 48 kHz)
const now = (typeof performance === 'object' && performance && typeof performance.now === 'function')
  ? () => performance.now() : () => Date.now();
// Motion-capable part params (pulse_engine.h, "motion" / "motion (T)").
const MOTION_PARAMS = [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 19, 26, 27, 28, 29, 31, 34];

// Commands accepted from the main thread: C function -> argument types after
// the engine handle ('i' = int32, 'f' = float32, NaN allowed).
const COMMANDS = {
  pe_set_edit_target: 'i',
  pe_commit_pending: 'i',
  pe_set_part_param: 'iif',
  pe_set_global_param: 'if',
  pe_set_step: 'iiiiiiiff',
  pe_set_motion: 'iiif',
  pe_clear_motion: 'i',
  pe_set_mfx_motion: 'iiff',
  pe_clear_mfx_motion: '',
  pe_clear_pattern: '',
  pe_play: '',
  pe_stop: '',
  pe_note_on: 'iif',
  pe_note_off: 'ii',
  pe_all_notes_off: '',
  pe_set_step_jump: 'ii',
  pe_sample_set_points: 'iiiii',
  pe_sample_free: 'i',
  // ---- v3
  pe_set_fx_param: 'iif',
  pe_set_fx_motion: 'iiiff',
  pe_clear_fx_motion: 'i',
  pe_pause: '',
  pe_resume: '',
  pe_set_step_jump128: 'uuuu',
  pe_roll_hold: 'ii',
  pe_ribbon: 'iiffi',
  pe_pitch_bend: 'if',
  pe_add_timed_event: 'iiiiff',
  pe_clear_timed_events: '',
  pe_bpm_scan_start: 'f',
  pe_bpm_scan_cancel: '',
};

// Argument coercion: ints truncate (booleans -> 0/1), floats stay floats
// (NaN allowed, numeric strings incl. "NaN" are parsed); missing/garbage
// ints -> 0, missing floats -> 0, garbage floats -> NaN.
function toInt(v) {
  return v === true ? 1 : (v | 0);
}
// uint32 masks: JS numbers up to 2^32-1 -> the same bits as int32 for wasm.
function toU32(v) {
  return (v === true ? 1 : Number(v)) | 0;
}
function arg(sig, i, v) {
  const c = sig.charCodeAt(i);
  return c === 102 ? toFloat(v) : (c === 117 ? toU32(v) : toInt(v));
}
function toFloat(v) {
  return typeof v === 'number' ? v : (v === true ? 1 : (v === false || v == null ? 0 : Number(v)));
}

/**
 * Calls one command on the wasm exports without allocating (no spread).
 * Returns the engine result code (0 for unknown names).
 */
function callCommand(fns, e, c) {
  const name = c[0];
  const sig = COMMANDS[name];
  if (sig === undefined) return 0;
  const fn = fns[name];
  const n = sig.length;
  const a0 = n > 0 ? arg(sig, 0, c[1]) : 0;
  const a1 = n > 1 ? arg(sig, 1, c[2]) : 0;
  const a2 = n > 2 ? arg(sig, 2, c[3]) : 0;
  const a3 = n > 3 ? arg(sig, 3, c[4]) : 0;
  const a4 = n > 4 ? arg(sig, 4, c[5]) : 0;
  switch (n) {
    case 0: return fn(e);
    case 1: return fn(e, a0);
    case 2: return fn(e, a0, a1);
    case 3: return fn(e, a0, a1, a2);
    case 4: return fn(e, a0, a1, a2, a3);
    case 5: return fn(e, a0, a1, a2, a3, a4);
    case 6: return fn(e, a0, a1, a2, a3, a4, arg(sig, 5, c[6]));
    case 9:
      return fn(e, a0, a1, a2, a3, a4, toInt(c[6]), toInt(c[7]), toFloat(c[8]), toFloat(c[9]));
  }
  return 0;
}

/**
 * Minimal WASI preview1 stubs. The reactor build only imports fd_write,
 * fd_seek and fd_close (reachable from abort()/stdio paths); everything else
 * the module might import is stubbed generically, so a rebuilt module with a
 * slightly different import set still instantiates.
 */
function makeWasiImports(module, getMemory) {
  const view = () => new DataView(getMemory().buffer);
  const known = {
    fd_write(fd, iovs, iovsLen, nwrittenPtr) {
      const dv = view();
      let total = 0;
      for (let i = 0; i < iovsLen; i++) total += dv.getUint32(iovs + i * 8 + 4, true);
      dv.setUint32(nwrittenPtr, total, true);
      return 0;
    },
    fd_close() { return 0; },
    fd_seek() { return WASI_ENOSYS; },
    fd_fdstat_get() { return WASI_EBADF; },
    fd_prestat_get() { return WASI_EBADF; },
    proc_exit(code) { throw new Error('wasm proc_exit(' + code + ')'); },
    clock_time_get(id, precision, timePtr) {
      const ns = BigInt(Math.round((typeof currentTime === 'number' ? currentTime : 0) * 1e9));
      view().setBigUint64(timePtr, ns, true);
      return 0;
    },
    random_get(ptr, len) {
      const bytes = new Uint8Array(getMemory().buffer, ptr, len);
      for (let i = 0; i < len; i++) bytes[i] = (Math.random() * 256) | 0;
      return 0;
    },
    environ_sizes_get(countPtr, sizePtr) {
      const dv = view();
      dv.setUint32(countPtr, 0, true);
      dv.setUint32(sizePtr, 0, true);
      return 0;
    },
    args_sizes_get(countPtr, sizePtr) {
      const dv = view();
      dv.setUint32(countPtr, 0, true);
      dv.setUint32(sizePtr, 0, true);
      return 0;
    },
    environ_get() { return 0; },
    args_get() { return 0; },
    sched_yield() { return 0; },
  };
  const imports = {};
  for (const imp of WebAssembly.Module.imports(module)) {
    if (imp.kind !== 'function') continue;
    const ns = imports[imp.module] || (imports[imp.module] = {});
    ns[imp.name] = (imp.module === 'wasi_snapshot_preview1' && known[imp.name]) || (() => WASI_ENOSYS);
  }
  return imports;
}

/** Copies a sample into the engine: alloc -> copy -> commit -> set points. */
function loadSampleInto(ex, e, m) {
  const frames = m.frames | 0, channels = m.channels | 0;
  const data = m.data;
  if (!(data instanceof Float32Array) || data.length < frames * channels) throw new Error('loadSample: bad data');
  const ptr = ex.pe_sample_alloc(e, m.slot | 0, frames, channels, m.sampleRate | 0);
  if (!ptr) throw new Error('pe_sample_alloc failed');
  new Float32Array(ex.memory.buffer, ptr, frames * channels).set(data.subarray(0, frames * channels));
  let r = ex.pe_sample_commit(e, m.slot | 0);
  if (r !== 0) throw new Error('pe_sample_commit: ' + r);
  r = ex.pe_sample_set_points(e, m.slot | 0, (m.start | 0), (m.end | 0), m.loopStart == null ? -1 : (m.loopStart | 0),
    m.rootNote == null ? 60 : (m.rootNote | 0));
  if (r !== 0) throw new Error('pe_sample_set_points: ' + r);
}

class PulseProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.exports = null;     // wasm exports once ready
    this.fns = null;         // command name -> wasm export
    this.memory = null;
    this.engine = 0;         // pe_engine* (linear memory address)
    this.bufPtr = 0;         // float[2 * MAX_FRAMES] interleaved render buffer
    this.inPtr = 0;          // float[2 * MAX_FRAMES] interleaved input buffer
    this.heapBuffer = null;  // ArrayBuffer the views below were created on
    this.buf = null;         // Float32Array view of the render buffer
    this.inBuf = null;       // Float32Array view of the input buffer
    this.failed = false;
    this.alive = true;

    this.queue = [];         // pending batches (arrays of commands / '@' events)
    this.queueBatch = 0;
    this.queueCmd = 0;
    this.ackSeq = 0;
    this.captureWaitId = -1; // captureStop request waiting for the engine
    this.gcFrames = 0;
    this.lastCaptureChannels = 1;

    this.stateInterval = Math.max(MAX_FRAMES, Math.round(sampleRate / 60));
    this.framesSinceState = 0;
    this.evPtr = 0;          // pe_out_event[MAX_EVENTS_PER_POLL]
    this.romJobs = [];       // pending {id, first, count, next, done}
    const liveParams = new Array(NUM_PART_SLOTS * NUM_PART_PARAMS).fill(NaN);
    this.state = {
      type: 'state', playing: false, step: -1, loopCount: 0, pending: 0,
      partLevels: new Array(NUM_PARTS).fill(0), masterLevel: 0, inputLevel: 0,
      liveParams, liveGlobals: { mfxOn: 0, mfxX: 0.5, mfxY: 0.5 },
      captureFrames: 0, captureState: 0, framesRendered: 0, dropped: 0, ackSeq: 0,
      transport: 0, tick: -1, liveFx: new Array(FX_SLOTS * 4).fill(0),
      bpmScan: { state: 0, result: NaN, confidence: 0 }, droppedEvents: 0, tubeOn: false,
      frame0: 0, time0: 0,
    };

    // ---- wire v1 state
    this.wire = null;        // null = legacy protocol; else {sab}
    this.binPtr = 0;
    this.binCap = 0;
    this.consumedPtr = 0;
    this.roPtr = 0;
    this.heapU8 = null;
    this.heapI32 = null;
    this.ring = null;        // {i32, u8, data32, cap}
    this.evRing = null;      // {i32, data32, cap}
    this.roSab = null;       // Int32Array over the readout SAB
    this.fenced = new Map(); // fence id -> ordered message (SAB mode)
    this.roPool = [];        // transfer mode: returned readout buffers
    this.evPool = [];
    this.evBuf = null;       // pending 'ev' batch (Int32Array view)
    this.evCount = 0;
    this.evAge = 0;
    this.anchorFrames = 0;
    this.f32scratch = new Float32Array(1);
    this.i32scratch = new Int32Array(this.f32scratch.buffer);
    this.ringUsed = 0;
    this.quanta = 0;
    this.winMax = 0; this.winSum = 0; this.winN = 0;
    this.lastMax = 0; this.lastAvg = 0;
    this.rec = null;         // recorder tap state (recStart .. recStop)
    this.port.onmessage = (ev) => this.onMessage(ev.data);
  }

  onMessage(msg) {
    if (!msg || typeof msg !== 'object') return;
    switch (msg.type) {
      case 'init':
        this.init(msg.module);
        break;
      case 'cmds':
        if (Array.isArray(msg.cmds)) {
          if (typeof msg.seq === 'number') msg.cmds.seq = msg.seq;
          this.queue.push(msg.cmds);
        }
        break;
      case 'loadSample':
      case 'captureStart':
      case 'captureStop':
      case 'romGenerate':
      case 'romLoad':
        if (typeof msg.fence === 'number') this.fenced.set(msg.fence, msg);  // SAB: applied at its FENCE
        else this.queue.push([['@' + msg.type, msg]]);
        break;
      case 'bin':
        if (msg.buf instanceof ArrayBuffer) {
          msg.off = 0;
          this.queue.push([['@bin', msg]]);
        }
        break;
      case 'wire':
        this.setupWire(msg);
        break;
      case 'roReturn':
        if (msg.buf instanceof ArrayBuffer && msg.buf.byteLength >= RO_WORDS * 4) this.roPool.push(msg.buf);
        break;
      case 'evReturn':
        if (msg.buf instanceof ArrayBuffer && msg.buf.byteLength >= EV_POST_CAP * 24) this.evPool.push(msg.buf);
        break;
      case 'recStart':
        this.recStart(msg);
        break;
      case 'recPause':
        if (this.rec) this.rec.paused = !!msg.paused;
        break;
      case 'recBuf':
        if (this.rec && msg.buf instanceof ArrayBuffer) this.rec.pool.push(msg.buf);
        break;
      case 'recStop':
        this.recStop(msg.id);
        break;
      case 'dispose':
        this.dispose();
        break;
    }
  }

  // ======================================================== recorder tap
  // Copies the audible output (source 1) or the audio input (source 0) into
  // chunks posted to the main thread. Unlike pe_capture_* nothing is
  // preallocated for the maximum length (no 100+ MB allocation on the audio
  // thread), recordings have no length limit and can be paused. Buffers come
  // from a pool the main thread refills ('recBuf'); allocation only when it
  // runs dry.
  recStart(msg) {
    const pool = [];
    if (Array.isArray(msg.bufs)) for (const b of msg.bufs) if (b instanceof ArrayBuffer) pool.push(b);
    this.rec = { source: msg.source === 0 ? 0 : 1, ch: msg.channels === 1 ? 1 : 2, paused: !!msg.paused,
      pool, buf: null, n: 0, cap: 0, frames: 0 };
  }

  recTake() {
    const r = this.rec;
    let b = null;
    while (r.pool.length && !b) {
      const c = r.pool.pop();
      if (c.byteLength >= r.ch * 4 * 128) b = c;
    }
    if (!b) b = new ArrayBuffer(REC_CHUNK_FRAMES * 2 * 4);
    r.buf = new Float32Array(b);
    r.cap = Math.floor(r.buf.length / r.ch);
    r.n = 0;
  }

  recFlush() {
    const r = this.rec;
    if (!r || !r.buf || r.n === 0) return;
    const buf = r.buf.buffer;
    const frames = r.n;
    r.buf = null;
    r.n = 0;
    this.post({ type: 'recChunk', buf, frames, channels: r.ch }, [buf]);
  }

  recWrite(L, R, frames) {
    const r = this.rec;
    if (r.paused || !L) return;
    let i = 0;
    while (i < frames) {
      if (!r.buf) this.recTake();
      const d = r.buf;
      const m = Math.min(frames - i, r.cap - r.n);
      let o = r.n * r.ch;
      if (r.ch === 2) {
        for (let k = 0; k < m; k++) {
          d[o++] = L[i + k];
          d[o++] = R ? R[i + k] : L[i + k];
        }
      } else if (R) {
        for (let k = 0; k < m; k++) d[o++] = 0.5 * (L[i + k] + R[i + k]);
      } else {
        for (let k = 0; k < m; k++) d[o++] = L[i + k];
      }
      r.n += m;
      r.frames += m;
      i += m;
      if (r.n >= r.cap) this.recFlush();
    }
  }

  recStop(id) {
    const r = this.rec;
    if (r) this.recFlush();
    this.rec = null;
    this.post({ type: 'recDone', id, frames: r ? r.frames : 0, channels: r ? r.ch : 2, sampleRate });
  }

  init(module) {
    if (this.exports || this.failed) return;  // idempotent
    try {
      let memory = null;
      const instance = new WebAssembly.Instance(module, makeWasiImports(module, () => memory));
      const ex = instance.exports;
      memory = ex.memory;
      if (typeof ex._initialize === 'function') ex._initialize();  // reactor: C++ static init
      const engine = ex.pe_create(sampleRate | 0);
      if (!engine) throw new Error('pe_create failed');
      const bufPtr = ex.malloc(2 * MAX_FRAMES * 4);
      const inPtr = ex.malloc(2 * MAX_FRAMES * 4);
      const evPtr = ex.malloc(MAX_EVENTS_PER_POLL * EVENT_BYTES);
      if (!bufPtr || !inPtr || !evPtr) throw new Error('malloc failed');
      this.binPtr = ex.malloc(BIN_INITIAL);
      this.binCap = BIN_INITIAL;
      this.consumedPtr = ex.malloc(4);
      this.roPtr = ex.malloc(RO_WORDS * 4);
      if (!this.binPtr || !this.consumedPtr || !this.roPtr) throw new Error('malloc failed');
      this.evPtr = evPtr;
      this.memory = memory;
      this.engine = engine;
      this.bufPtr = bufPtr;
      this.inPtr = inPtr;
      this.fns = {};
      for (const name in COMMANDS) this.fns[name] = ex[name];
      this.exports = ex;
      this.refreshViews();
      this.port.postMessage({ type: 'ready', sampleRate, abiVersion: ex.pe_abi_version(),
        wireVersion: typeof ex.pe_wire_version === 'function' ? ex.pe_wire_version() : 0 });
    } catch (err) {
      this.fail(err);
    }
  }

  dispose() {
    this.alive = false;
    if (this.exports && this.engine) {
      try { this.exports.pe_destroy(this.engine); } catch (_) { /* ignore */ }
    }
    this.exports = null;
    this.engine = 0;
  }

  fail(err) {
    this.failed = true;
    this.exports = null;
    this.post({ type: 'error', message: String((err && err.message) || err) });
  }

  post(msg, transfer) {
    try {
      if (transfer) this.port.postMessage(msg, transfer);
      else this.port.postMessage(msg);
    } catch (_) { /* ignore */ }
  }

  /** (Re-)creates the typed-array views; needed whenever wasm memory grew. */
  refreshViews() {
    const buffer = this.memory.buffer;
    this.heapBuffer = buffer;
    this.buf = new Float32Array(buffer, this.bufPtr, 2 * MAX_FRAMES);
    this.inBuf = new Float32Array(buffer, this.inPtr, 2 * MAX_FRAMES);
    this.heapU8 = new Uint8Array(buffer);
    this.heapI32 = new Int32Array(buffer);
  }

  // ======================================================== wire v1
  setupWire(msg) {
    const sab = msg.sab || null;
    this.wire = { sab: !!sab };
    this.stateInterval = Math.max(MAX_FRAMES, Math.round(sampleRate / 30));
    this.framesSinceState = this.stateInterval;
    if (sab) {
      const i32 = new Int32Array(sab.cmd, 0, RING_HDR / 4);
      this.ring = { i32, u8: new Uint8Array(sab.cmd, RING_HDR), data32: new Int32Array(sab.cmd, RING_HDR), cap: i32[2] };
      const e32 = new Int32Array(sab.ev, 0, RING_HDR / 4);
      this.evRing = { i32: e32, data32: new Int32Array(sab.ev, RING_HDR), cap: e32[2] };
      this.roSab = new Int32Array(sab.ro);
    } else {
      for (let i = 0; i < 3; i++) this.roPool.push(new ArrayBuffer(RO_WORDS * 4));
      for (let i = 0; i < 3; i++) this.evPool.push(new ArrayBuffer(EV_POST_CAP * 24));
    }
  }

  /** Makes sure the wasm scratch can hold `len` bytes (rare allocation). */
  ensureBin(len) {
    if (len <= this.binCap) return true;
    const ex = this.exports;
    let cap = this.binCap;
    while (cap < len) cap *= 2;
    const p = ex.malloc(cap);
    if (!p) return false;
    ex.free(this.binPtr);
    this.binPtr = p;
    this.binCap = cap;
    this.refreshViews();
    return true;
  }

  /**
   * Runs records already copied to wasm [binPtr, binPtr+len) from byte `off`.
   * Returns {off, stop} through this.binOff / return value: 0 done, 1 blocked
   * (queue full or fence not yet arrived), 2 wrap (ring only).
   */
  runBin(len, off) {
    const ex = this.exports;
    const e = this.engine;
    const cp = this.consumedPtr >> 2;
    for (;;) {
      if (off >= len) { this.binOff = off; return 0; }
      const r = ex.pe_cmd_batch(e, this.binPtr + off, len - off, this.consumedPtr);
      if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
      off += this.heapI32[cp];
      if (r === 0) { this.binOff = len; return 0; }
      if (r === PE_ERR_QUEUE_FULL) { this.binOff = off; return 1; }
      if (r === PE_BATCH_HOST_RECORD) {
        const w = (this.binPtr + off) >> 2;
        const hdr = this.heapI32[w];
        const op = hdr & 0xFFFF, argc = hdr >>> 16;
        if (op === OP_HOST_SEQ) {
          this.ackSeq = this.heapI32[w + 1];
          if (this.ring) Atomics.store(this.ring.i32, 4, this.ackSeq);
        } else if (op === OP_HOST_FENCE) {
          const id = this.heapI32[w + 1];
          const m = this.fenced.get(id);
          if (!m) { this.binOff = off; return 1; }   // message not here yet: retry next quantum
          this.fenced.delete(id);
          this.applyEvent(['@' + m.type, m]);
        } else if (op === OP_HOST_WRAP) {
          this.binOff = off;
          return 2;
        }
        off += 4 + 4 * (argc === 0xFFFF ? 0 : argc);
        continue;
      }
      // framing error: drop the rest of this chunk
      this.post({ type: 'error', message: 'pe_cmd_batch framing error at byte ' + off });
      this.binOff = len;
      return 0;
    }
  }

  /** Transfer mode: one queued 'bin' message (may resume after QUEUE_FULL). */
  applyBin(m) {
    const len = m.len | 0;
    if (!this.ensureBin(len)) return PE_ERR_QUEUE_FULL;
    this.heapU8.set(new Uint8Array(m.buf, 0, len), this.binPtr);  // (re)copy: scratch is shared
    const st = this.runBin(len, m.off);
    m.off = this.binOff;
    if (st === 1) return PE_ERR_QUEUE_FULL;
    if (typeof m.seq === 'number') this.ackSeq = m.seq;
    this.post({ type: 'bufReturn', buf: m.buf, seq: this.ackSeq }, [m.buf]);
    return 0;
  }

  /** SAB mode: consume the command ring (start of every quantum). */
  consumeRing() {
    const r = this.ring;
    const h = r.i32;
    const cap = r.cap;
    const head = Atomics.load(h, 0) >>> 0;
    let tail = Atomics.load(h, 1) >>> 0;
    for (let guard = 0; guard < 4 && tail !== head; guard++) {
      const pos = tail & (cap - 1);
      const avail = Math.min((head - tail) >>> 0, cap - pos);
      if (!this.ensureBin(avail)) break;
      // copy (records are 4-byte aligned): small chunks word by word (no allocation)
      if (avail <= 4096) {
        const src = r.data32, dst = this.heapI32;
        const s0 = pos >> 2, d0 = this.binPtr >> 2, n = avail >> 2;
        for (let i = 0; i < n; i++) dst[d0 + i] = src[s0 + i];
      } else {
        this.heapU8.set(r.u8.subarray(pos, pos + avail), this.binPtr);
      }
      const st = this.runBin(avail, 0);
      if (st === 2) {                        // WRAP: continue at offset 0
        tail = (tail + (cap - pos)) >>> 0;
        continue;
      }
      tail = (tail + this.binOff) >>> 0;
      if (st === 1) break;                   // blocked: retry next quantum
    }
    Atomics.store(h, 1, tail | 0);
    this.ringUsed = (head - tail) >>> 0;
  }

  /** Wire mode: readout block (SAB every quantum, transfer <= 30 Hz). */
  writeReadout(frames, t0) {
    const ex = this.exports;
    const n = ex.pe_read_state(this.engine, this.roPtr, RO_WORDS);
    if (n < 0) return;
    if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
    const w = this.roPtr >> 2;
    const hp = this.heapI32;
    // host words 59..63
    const dt = now() - t0;
    this.quanta++;
    if (dt > this.winMax) this.winMax = dt;
    this.winSum += dt;
    this.winN++;
    if (this.winN * frames >= sampleRate) {
      this.lastMax = this.winMax; this.lastAvg = this.winSum / this.winN;
      this.winMax = 0; this.winSum = 0; this.winN = 0;
    }
    hp[w + 59] = this.quanta | 0;
    this.f32scratch[0] = this.lastMax; hp[w + 60] = this.i32scratch[0];
    this.f32scratch[0] = this.lastAvg; hp[w + 61] = this.i32scratch[0];
    hp[w + 62] = (this.ringUsed || 0) | 0;
    hp[w + 63] = (this.wire.sab ? 1 : 0) | 2;
    if (this.roSab) {
      const ro = this.roSab;
      Atomics.add(ro, 0, 1);                 // odd: writing
      for (let i = 0; i < n; i++) ro[RO_SAB_HDR + i] = hp[w + i];
      Atomics.add(ro, 0, 1);                 // even: consistent
    } else if (this.framesSinceState >= this.stateInterval && this.roPool.length) {
      this.framesSinceState = 0;
      const buf = this.roPool.pop();
      const dst = new Int32Array(buf);
      for (let i = 0; i < n; i++) dst[i] = hp[w + i];
      this.post({ type: 'ro', buf }, [buf]);
    }
    this.anchorFrames += frames;
    if (this.anchorFrames >= sampleRate) {
      this.anchorFrames = 0;
      this.post({ type: 'anchor', frame0: Number(ex.pe_get_frames_rendered(this.engine)), time0: this.endTime || 0 });
    }
  }

  /** Wire mode: raw 24-byte events -> SAB ring, or batched 'ev' messages. */
  pumpEvents() {
    const ex = this.exports;
    const n = ex.pe_poll_events(this.engine, this.evPtr, MAX_EVENTS_PER_POLL);
    if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
    const src = this.heapI32, s0 = this.evPtr >> 2;
    if (this.evRing) {
      if (n <= 0) return;
      const r = this.evRing, h = r.i32, cap = r.cap;
      let head = Atomics.load(h, 0) >>> 0;
      const tail = Atomics.load(h, 1) >>> 0;
      for (let i = 0; i < n; i++) {
        if (((head - tail) >>> 0) >= cap) { Atomics.add(h, 3, n - i); break; }
        const d0 = (head & (cap - 1)) * EV_WORDS;
        for (let k = 0; k < EV_WORDS; k++) r.data32[d0 + k] = src[s0 + i * EV_WORDS + k];
        head = (head + 1) >>> 0;
      }
      Atomics.store(h, 0, head | 0);
      return;
    }
    if (n > 0) {
      if (!this.evBuf) {
        const b = this.evPool.length ? this.evPool.pop() : new ArrayBuffer(EV_POST_CAP * 24);
        this.evBuf = new Int32Array(b);
        this.evCount = 0;
        this.evAge = 0;
      }
      const m = Math.min(n, EV_POST_CAP - this.evCount);
      const d = this.evBuf, d0 = this.evCount * EV_WORDS;
      for (let i = 0; i < m * EV_WORDS; i++) d[d0 + i] = src[s0 + i];
      this.evCount += m;
    }
    if (this.evBuf && this.evCount > 0 && (++this.evAge >= 3 || this.evCount >= EV_POST_CAP / 2)) {
      const buf = this.evBuf.buffer;
      this.post({ type: 'ev', buf, count: this.evCount }, [buf]);
      this.evBuf = null;
      this.evCount = 0;
    }
  }

  /** One-off queued events (ordered with the commands). */
  applyEvent(c) {
    const ex = this.exports;
    const e = this.engine;
    const m = c[1] || {};
    switch (c[0]) {
      case '@loadSample':
        try {
          loadSampleInto(ex, e, m);
          this.post({ type: 'sampleLoaded', id: m.id, ok: true, error: null });
        } catch (err) {
          this.post({ type: 'sampleLoaded', id: m.id, ok: false, error: String((err && err.message) || err) });
        }
        if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
        ex.pe_collect_garbage(e);
        return 0;
      case '@captureStart': {
        const r = ex.pe_capture_start(e, m.source | 0, m.channels | 0, m.maxFrames | 0);
        if (r === 0) this.lastCaptureChannels = m.channels | 0;
        if (r !== 0) this.post({ type: 'error', message: 'pe_capture_start: ' + r });
        if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
        return 0;
      }
      case '@bin':
        return this.applyBin(m);
      case '@romLoad': {
        let ok = true;
        try {
          const slot = 1024 + (m.index | 0);   // PE_ROM_SLOT_BASE
          loadSampleInto(ex, e, { slot, data: m.data, frames: m.frames, channels: 1, sampleRate: m.sampleRate,
            start: 0, end: 0, loopStart: m.loopStart, rootNote: m.rootNote });
        } catch (err) {
          ok = false;
        }
        if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
        ex.pe_collect_garbage(e);
        this.post({ type: 'romLoaded', id: m.id, index: m.index, ok });
        return 0;
      }
      case '@captureStop':
        ex.pe_capture_stop(e);
        this.captureWaitId = typeof m.id === 'number' ? m.id : 0;
        return 0;
      case '@romGenerate': {
        const first = Math.max(0, m.first | 0);
        const total = ex.pe_table_count(7);  // PE_TABLE_ROM
        const count = Math.max(0, Math.min(m.count | 0, total - first));
        this.romJobs.push({ id: m.id, first, count, next: first, done: 0 });
        return 0;
      }
    }
    return 0;
  }

  /** Applies queued commands in order, at most MAX_CMDS_PER_QUANTUM; stops
   * early if the engine queue is full (retried after the next render). */
  drainQueue() {
    const q = this.queue;
    let budget = MAX_CMDS_PER_QUANTUM;
    while (this.queueBatch < q.length) {
      const batch = q[this.queueBatch];
      while (this.queueCmd < batch.length) {
        if (budget-- <= 0) return;
        const c = batch[this.queueCmd];
        if (Array.isArray(c)) {
          const r = (typeof c[0] === 'string' && c[0].charCodeAt(0) === 64)  // '@'
            ? this.applyEvent(c) : callCommand(this.fns, this.engine, c);
          if (r === PE_ERR_QUEUE_FULL) return;
        }
        this.queueCmd++;
      }
      if (typeof batch.seq === 'number') this.ackSeq = batch.seq;
      this.queueBatch++;
      this.queueCmd = 0;
    }
    if (this.queueBatch > 0) {  // everything applied: reset without reallocating
      q.length = 0;
      this.queueBatch = 0;
    }
  }

  /** After a captureStop: once the engine reports "done", read and post. */
  pollCapture() {
    const ex = this.exports;
    const e = this.engine;
    const st = ex.pe_get_capture_state(e);
    if (st === 1) return;  // stop takes effect at the next engine block
    if (st === 0) {        // nothing was recorded
      const emptyId = this.captureWaitId;
      this.captureWaitId = -1;
      const empty = new Float32Array(0);
      this.post({ type: 'captured', id: emptyId, data: empty, frames: 0, channels: 1, sampleRate }, [empty.buffer]);
      return;
    }
    const id = this.captureWaitId;
    this.captureWaitId = -1;
    const frames = ex.pe_get_capture_frames(e);
    const channels = this.lastCaptureChannels || 1;
    const out = new Float32Array(Math.max(0, frames) * 2);  // room for stereo
    let n = 0, ch = 1;
    const ptr = ex.malloc(Math.max(1, frames) * 2 * 4);
    if (ptr) {
      n = ex.pe_capture_read(e, ptr, frames);
      if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
      ch = channels;  // as recorded at captureStart
      if (n > 0) out.set(new Float32Array(this.memory.buffer, ptr, n * ch));
      ex.free(ptr);
    }
    const data = out.slice(0, Math.max(0, n) * ch);
    this.post({ type: 'captured', id, data, frames: Math.max(0, n), channels: ch, sampleRate }, [data.buffer]);
  }

  /** One ROM wave per quantum (generation allocates and takes ~ms). */
  stepRomJobs() {
    const job = this.romJobs[0];
    if (!job) return;
    const ex = this.exports;
    if (job.next < job.first + job.count) {
      const r = ex.pe_rom_generate(this.engine, job.next, 1);
      if (r > 0) job.done += r;
      job.next++;
      if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
    }
    if (job.next >= job.first + job.count) {
      this.romJobs.shift();
      this.post({ type: 'romReady', id: job.id, first: job.first, count: job.count, done: job.done });
    }
  }

  /** Engine event FIFO -> main thread (one message per quantum with events). */
  pollEvents() {
    const ex = this.exports;
    let n = ex.pe_poll_events(this.engine, this.evPtr, MAX_EVENTS_PER_POLL);
    if (n <= 0) return;
    if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
    const dv = new DataView(this.memory.buffer, this.evPtr, n * EVENT_BYTES);
    const data = new Float64Array(n * 8);
    for (let i = 0; i < n; i++) {
      const o = i * EVENT_BYTES;
      data[i * 8] = Number(dv.getBigInt64(o, true));
      data[i * 8 + 1] = dv.getInt32(o + 8, true);
      data[i * 8 + 2] = dv.getUint8(o + 12);
      data[i * 8 + 3] = dv.getUint8(o + 13);
      data[i * 8 + 4] = dv.getUint8(o + 14);
      data[i * 8 + 5] = dv.getUint8(o + 15);
      data[i * 8 + 6] = dv.getInt16(o + 16, true);
      data[i * 8 + 7] = dv.getInt16(o + 18, true);
    }
    const frame0 = Number(ex.pe_get_frames_rendered(this.engine));
    this.post({ type: 'events', frame0, time0: this.endTime || 0, data }, [data.buffer]);
  }

  postState() {
    const ex = this.exports;
    const e = this.engine;
    const s = this.state;
    s.playing = ex.pe_is_playing(e) !== 0;
    s.transport = ex.pe_get_transport_state(e);
    s.tick = ex.pe_get_current_tick(e);
    for (let sl = 0; sl < FX_SLOTS; sl++)
      for (let q = 0; q < 4; q++) s.liveFx[sl * 4 + q] = ex.pe_get_live_fx(e, sl, q);
    s.bpmScan.state = ex.pe_get_bpm_scan_state(e);
    s.bpmScan.result = ex.pe_get_bpm_scan_result(e);
    s.bpmScan.confidence = ex.pe_get_bpm_scan_confidence(e);
    s.droppedEvents = ex.pe_get_dropped_events(e);
    s.tubeOn = ex.pe_get_live_global(e, G_TUBE_ON) >= 0.5;
    for (let a = NUM_PARTS; a < NUM_PART_SLOTS; a++) s.liveParams[a * NUM_PART_PARAMS + P_LEVEL] = ex.pe_get_live_param(e, a, P_LEVEL);
    s.step = ex.pe_get_current_step(e);
    s.loopCount = ex.pe_get_loop_count(e);
    s.pending = ex.pe_get_pending_state(e);
    for (let p = 0; p < NUM_PARTS; p++) {
      s.partLevels[p] = ex.pe_get_part_level(e, p);
      for (let k = 0; k < MOTION_PARAMS.length; k++) {
        const id = MOTION_PARAMS[k];
        s.liveParams[p * NUM_PART_PARAMS + id] = ex.pe_get_live_param(e, p, id);
      }
    }
    s.masterLevel = ex.pe_get_master_level(e);
    s.inputLevel = ex.pe_get_input_level(e);
    s.liveGlobals.mfxOn = ex.pe_get_live_global(e, G_MFX_ON);
    s.liveGlobals.mfxX = ex.pe_get_live_global(e, G_MFX_X);
    s.liveGlobals.mfxY = ex.pe_get_live_global(e, G_MFX_Y);
    s.captureFrames = ex.pe_get_capture_frames(e);
    s.captureState = ex.pe_get_capture_state(e);
    s.framesRendered = Number(ex.pe_get_frames_rendered(e));  // int64 -> BigInt -> Number
    s.dropped = ex.pe_get_dropped_commands(e);
    s.ackSeq = this.ackSeq;
    s.frame0 = s.framesRendered;
    s.time0 = this.endTime || 0;
    this.port.postMessage(s);
  }

  process(inputs, outputs) {
    const out = outputs[0];
    if (!out || out.length === 0) return this.alive;
    const left = out[0];
    const right = out.length > 1 ? out[1] : null;
    const frames = left.length;
    if (!this.exports) {
      left.fill(0);
      if (right) right.fill(0);
      return this.alive;
    }
    try {
      const t0 = now();
      if (this.ring) this.consumeRing();
      this.drainQueue();
      const ex = this.exports;
      if (!this.exports) throw new Error('engine lost');
      const input = inputs && inputs[0];
      const inL = input && input.length > 0 ? input[0] : null;
      const inR = input && input.length > 1 ? input[1] : inL;
      for (let done = 0; done < frames; done += MAX_FRAMES) {
        const n = Math.min(MAX_FRAMES, frames - done);
        let inPtr = 0;
        if (inL && inL.length >= done + n) {
          if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
          const ib = this.inBuf;
          for (let i = 0; i < n; i++) {
            ib[2 * i] = inL[done + i];
            ib[2 * i + 1] = inR[done + i];
          }
          inPtr = this.inPtr;
        }
        ex.pe_render(this.engine, inPtr, this.bufPtr, n);
        if (this.memory.buffer !== this.heapBuffer) this.refreshViews();
        const buf = this.buf;
        if (right) {
          for (let i = 0; i < n; i++) {
            left[done + i] = buf[2 * i];
            right[done + i] = buf[2 * i + 1];
          }
        } else {
          for (let i = 0; i < n; i++) left[done + i] = 0.5 * (buf[2 * i] + buf[2 * i + 1]);
        }
      }
      for (let ch = 2; ch < out.length; ch++) out[ch].fill(0);
      if (this.rec) {
        if (this.rec.source === 1) this.recWrite(left, right, frames);
        else this.recWrite(inL, inR, frames);
      }
      if (this.captureWaitId >= 0) this.pollCapture();
      this.endTime = (typeof currentTime === 'number' ? currentTime : 0) + frames / sampleRate;
      if (this.wire) this.pumpEvents();
      else this.pollEvents();
      if (this.romJobs.length) this.stepRomJobs();
      this.gcFrames += frames;
      if (this.gcFrames >= GC_INTERVAL_FRAMES) {
        this.gcFrames = 0;
        ex.pe_collect_garbage(this.engine);
      }
      this.framesSinceState += frames;
      if (this.wire) {
        this.writeReadout(frames, t0);
      } else if (this.framesSinceState >= this.stateInterval) {
        this.framesSinceState -= this.stateInterval;  // keeps the average at ~60 Hz
        this.postState();
      }
    } catch (err) {
      left.fill(0);
      if (right) right.fill(0);
      this.fail(err);
    }
    return this.alive;
  }
}

registerProcessor('pulse-processor', PulseProcessor);
