// pulse_bridge.js — main-thread side of the Pulsebox web audio engine (ABI v3).
//
// Defines `window.pulsebox`, the JS contract used by the Dart WebPulseEngine
// (docs/WEB.md, "v2-Vertrag" + "v3-Vertrag"). Plain ES2019 script (no module), include with
//   <script src="pulse/pulse_bridge.js"></script>
//
//   init()        creates the AudioContext, loads pulse_worklet.js and
//                 pulse_engine.wasm (relative to this script), creates the
//                 AudioWorkletNode, posts the compiled module, reads the tables
//                 from a main-thread wasm instance. Idempotent.
//   resume()      audioContext.resume(); call from a user gesture.
//   cmd(name, ...args)   queues a C-ABI command (<= 10 args, NaN allowed);
//                 batched per microtask, applied in order by the worklet.
//   state / tables / lastError
//   enableInput(), loadSample(...), captureStart(...), captureStop(),
//   renderOffline(...), midi.*, downloadFile(...), pickFile(...)
//   v3: onEvents / pollEvents() / frameToTime(), romGenerate(), romState()
//   wire v1 (docs/PERFORMANCE.md "Wire formats", docs/WEB.md "Wire v1"):
//     cmdBatch(u8), loadPatternBlob(u8, target), setWatch(pairs), readState() + readoutI32/F32,
//     drainEvents() + eventsU8/I32, wire, perf. cmd() is encoded into the same binary stream.
//     Transport: SharedArrayBuffer rings when crossOriginIsolated, else pooled transfers.
//   recorder tap: recStart(source, channels), recPause(paused), recStop() -> Promise<{data, frames,
//     channels, sampleRate}>, recFrames — long master / input recordings streamed from the worklet
//     in chunks (no engine capture buffer, no length limit, pausable).
//   preview: previewPlay(Float32Array interleaved, channels, sampleRate, offsetSec) -> Promise<bool>,
//     previewStop(), previewPosition() (seconds, -1 when not playing) — plays audio (e.g. a recording)
//     directly on the AudioContext, next to the engine.
(function () {
  'use strict';
  if (window.pulsebox) return;

  // Resolve asset URLs relative to this script (works with any <base href>).
  var scriptSrc = (document.currentScript && document.currentScript.src) || 'pulse/pulse_bridge.js';
  var WORKLET_URL = new URL('pulse_worklet.js', new URL(scriptSrc, document.baseURI)).href;
  var WASM_URL = new URL('pulse_engine.wasm', new URL(scriptSrc, document.baseURI)).href;
  var ROM_WORKER_URL = new URL('pulse_rom_worker.js', new URL(scriptSrc, document.baseURI)).href;

  var NUM_PARTS = 16;
  var NUM_PART_SLOTS = 18;
  var NUM_PART_PARAMS = 41;  // PE_P_COUNT (v3.1: + PART_LENGTH)
  var FX_SLOTS = 3;          // readout words 29..40 (liveFx compat)
  var FX_SLOTS_MAX = 8;      // PE_FX_SLOTS_MAX (dynamic FX slots)
  var WATCH_FX_BASE = 32;    // PE_WATCH_FX_BASE: watch part 32+slot, param 0..4 liveFx, 5 running
  var EVENTS_MAX = 4096;
  var PE_TABLE_ROM = 7;
  var MIDI_QUEUE_MAX = 512;
  var OFFLINE_CHUNK = 8192;        // frames per pe_render call in renderOffline
  var OFFLINE_SLICE_MS = 30;       // yield to the event loop after this much work
  var PE_ERR_QUEUE_FULL = -3;
  // ---- wire v1
  var OP_PATTERN_BLOB = 33, OP_SET_WATCH = 32, OP_HOST_SEQ = 0xFF01, OP_HOST_FENCE = 0xFF02, OP_HOST_WRAP = 0xFF03;
  var RING_HDR = 64;
  var CMD_RING_BYTES = 2 * 1024 * 1024;
  var EV_RING_EVENTS = 4096;
  var RO_WORDS = 128, RO_SAB_HDR = 4;
  var EV_WORDS = 6;
  var ROM_SAMPLE_RATE = 32000;     // ROM waves are rendered at 32 kHz (resampled by the engine)
  var MAX_WATCH = 64;

  // C function -> argument types after the engine handle (same as the worklet).
  var COMMANDS = {
    pe_set_edit_target: 'i', pe_commit_pending: 'i', pe_set_part_param: 'iif', pe_set_global_param: 'if',
    pe_set_step: 'iiiiiiiff', pe_set_motion: 'iiif', pe_clear_motion: 'i', pe_set_mfx_motion: 'iiff',
    pe_clear_mfx_motion: '', pe_clear_pattern: '', pe_play: '', pe_stop: '', pe_note_on: 'iif',
    pe_note_off: 'ii', pe_all_notes_off: '', pe_set_step_jump: 'ii', pe_sample_set_points: 'iiiii',
    pe_sample_free: 'i',
    // v3
    pe_set_fx_param: 'iif', pe_set_fx_motion: 'iiiff', pe_clear_fx_motion: 'i', pe_pause: '', pe_resume: '',
    pe_set_step_jump128: 'uuuu', pe_roll_hold: 'ii', pe_ribbon: 'iiffi', pe_pitch_bend: 'if',
    pe_add_timed_event: 'iiiiff', pe_clear_timed_events: '', pe_bpm_scan_start: 'f', pe_bpm_scan_cancel: '',
  };
  // opcode per command (docs/PERFORMANCE.md W1), same order as the table there
  var OPCODES = {
    pe_set_edit_target: 1, pe_commit_pending: 2, pe_set_part_param: 3, pe_set_global_param: 4, pe_set_step: 5,
    pe_set_motion: 6, pe_clear_motion: 7, pe_set_mfx_motion: 8, pe_clear_mfx_motion: 9, pe_clear_pattern: 10,
    pe_play: 11, pe_stop: 12, pe_note_on: 13, pe_note_off: 14, pe_all_notes_off: 15, pe_set_step_jump: 16,
    pe_sample_set_points: 17, pe_sample_free: 18, pe_set_fx_param: 19, pe_set_fx_motion: 20, pe_clear_fx_motion: 21,
    pe_pause: 22, pe_resume: 23, pe_set_step_jump128: 24, pe_roll_hold: 25, pe_ribbon: 26, pe_pitch_bend: 27,
    pe_add_timed_event: 28, pe_clear_timed_events: 29, pe_bpm_scan_start: 30, pe_bpm_scan_cancel: 31,
  };
  var eventQueue = [];
  var anchor = { frame0: 0, time0: 0 };
  var romReady = [];

  var ctx = null;          // AudioContext
  var node = null;         // AudioWorkletNode
  var wasmModule = null;   // compiled WebAssembly.Module
  var mainInstance = null; // main-thread wasm exports (tables, offline render)
  var initPromise = null;
  // Pending binary stream (records not yet handed to the worklet).
  var enc = { buf: new ArrayBuffer(64 * 1024), u8: null, dv: null, len: 0 };
  enc.u8 = new Uint8Array(enc.buf);
  enc.dv = new DataView(enc.buf);
  var sabMode = false;
  var cmdRing = null;      // {i32, u8, cap}
  var evRing = null;       // {i32, data32, cap}
  var roSab = null;        // Int32Array
  var ringBacklog = [];    // Uint8Array batches waiting for ring space (in order)
  var binPool = [];        // transfer mode: returned ArrayBuffers
  var ackSeq = 0;
  var nextFence = 1;
  var watchPairs = [];
  var rawEvents = false;   // drainEvents() used: no legacy event objects
  var rawReadout = false;  // readState() used
  var roLatest = null;     // transfer mode: newest readout ArrayBuffer
  var roSeq = 0;
  var evStore = new Uint8Array(4096 * 24);   // transfer mode: received raw events not yet drained
  var evStoreCount = 0;
  var legacyPump = null;
  var romWorker = null;
  var romJobs = {};        // id -> {left, done, resolve}
  var counters = { bytes: 0, batches: 0, overflowWaits: 0, highWater: 0 };
  var flushScheduled = false;
  var nextSeq = 1;
  var playingSeq = 0;
  var localPlaying = false;
  var localTransport = 0;
  var nextRequestId = 1;
  var requests = {};       // id -> {resolve, reject}
  var inputStream = null;
  var inputSource = null;
  var REC_CHUNK_FRAMES = 16384;   // same as the worklet
  var REC_POOL = 4;
  var rec = null;          // recorder tap: {chunks: [{buf, frames}], frames, channels, resolve}
  var preview = null;      // {src, t0, offset, duration}

  function nanArray(n) {
    var a = new Array(n);
    for (var i = 0; i < n; i++) a[i] = NaN;
    return a;
  }
  function zeros(n) {
    var a = new Array(n);
    for (var i = 0; i < n; i++) a[i] = 0;
    return a;
  }

  var state = {
    playing: false, step: -1, loopCount: 0, pending: 0, partLevels: zeros(NUM_PARTS),
    masterLevel: 0, inputLevel: 0, liveParams: nanArray(NUM_PART_SLOTS * NUM_PART_PARAMS),
    liveGlobals: { mfxOn: 0, mfxX: 0.5, mfxY: 0.5 }, captureFrames: 0, captureState: 0,
    framesRendered: 0, dropped: 0,
    transport: 0, tick: -1, liveFx: zeros(FX_SLOTS * 4), bpmScan: { state: 0, result: NaN, confidence: 0 },
    droppedEvents: 0, tubeOn: false,
  };

  var api = {
    lastError: null,
    tables: null,
    init: init,
    resume: resume,
    cmd: cmd,
    enableInput: enableInput,
    loadSample: loadSample,
    captureStart: captureStart,
    captureStop: captureStop,
    recStart: recStart,
    recPause: recPause,
    recStop: recStop,
    previewPlay: previewPlay,
    previewStop: previewStop,
    previewPosition: previewPosition,
    renderOffline: renderOffline,
    downloadFile: downloadFile,
    pickFile: pickFile,
    midi: null,
    onEvents: null,
    pollEvents: pollEvents,
    frameToTime: frameToTime,
    romGenerate: romGenerate,
    romState: function (i) { return romReady[i | 0] ? 1 : 0; },
    // wire v1
    cmdBatch: cmdBatch,
    loadPatternBlob: loadPatternBlob,
    setWatch: setWatch,
    readState: readState,
    drainEvents: drainEvents,
    readoutI32: null,
    readoutF32: null,
    eventsU8: null,
    eventsI32: null,
    wire: { version: 1, blobVersion: 1, blobMinor: 1, fxSlotsMax: 8, sab: false },
    perf: {
      mode: 'none', cmdsPerSec: 0, bytesPerSec: 0, batchesPerSec: 0, quanta: 0, maxProcessMs: 0, avgProcessMs: 0,
      underrunEstimate: 0, audioClockDeficitMs: 0, ringUsedBytes: 0, ringHighWater: 0, ringCapacity: 0,
      overflowWaits: 0, blobsLoaded: 0, blobsRejected: 0, recordsRejected: 0, droppedCommands: 0, droppedEvents: 0,
      eventRingDropped: 0, playoutFallbackFrames: null,
    },
  };
  var roBuf = new ArrayBuffer(RO_WORDS * 4);
  api.readoutI32 = new Int32Array(roBuf);
  api.readoutF32 = new Float32Array(roBuf);
  var evOut = new ArrayBuffer(EV_RING_EVENTS * 24);
  api.eventsU8 = new Uint8Array(evOut);
  api.eventsI32 = new Int32Array(evOut);
  Object.defineProperty(api, 'isRunning', {
    enumerable: true,
    get: function () { return !!ctx && ctx.state === 'running'; },
  });
  Object.defineProperty(api, 'recFrames', {
    enumerable: true,
    get: function () { return rec ? rec.frames : 0; },
  });
  Object.defineProperty(api, 'sampleRate', {
    enumerable: true,
    get: function () { return ctx ? ctx.sampleRate : 0; },
  });
  Object.defineProperty(api, 'state', {
    enumerable: true,
    // Wire mode with readState() in use (the Dart app): the legacy object is
    // no longer pumped, so synthesise it on access from the newest readout
    // block (devtools / diagnostics; nothing in the app reads it then).
    // Without this it stayed at its initial values (mfxOn 0, liveFx zeros).
    get: function () {
      if (rawReadout && copyReadout() >= 0) updateLegacyState(api.readoutI32, api.readoutF32);
      return state;
    },
  });

  function setError(e) {
    api.lastError = String((e && e.message) || e);
    if (window.console) console.error('[pulsebox]', api.lastError);
  }

  // ---- wasm helpers (main-thread instance) -----------------------------------
  function makeWasiImports(module, getMemory) {
    var imports = {};
    var list = WebAssembly.Module.imports(module);
    for (var i = 0; i < list.length; i++) {
      var imp = list[i];
      if (imp.kind !== 'function') continue;
      var ns = imports[imp.module] || (imports[imp.module] = {});
      if (imp.module === 'wasi_snapshot_preview1' && imp.name === 'fd_write') {
        ns[imp.name] = function (fd, iovs, iovsLen, nwrittenPtr) {
          var dv = new DataView(getMemory().buffer);
          var total = 0;
          for (var k = 0; k < iovsLen; k++) total += dv.getUint32(iovs + k * 8 + 4, true);
          dv.setUint32(nwrittenPtr, total, true);
          return 0;
        };
      } else if (imp.name === 'fd_close' || imp.name === 'environ_get' || imp.name === 'args_get') {
        ns[imp.name] = function () { return 0; };
      } else if (imp.name === 'proc_exit') {
        ns[imp.name] = function (code) { throw new Error('wasm proc_exit(' + code + ')'); };
      } else {
        ns[imp.name] = function () { return 52; };  // ENOSYS
      }
    }
    return imports;
  }

  function instantiateMain(module) {
    var memory = null;
    var inst = new WebAssembly.Instance(module, makeWasiImports(module, function () { return memory; }));
    memory = inst.exports.memory;
    if (typeof inst.exports._initialize === 'function') inst.exports._initialize();
    return inst.exports;
  }

  function cString(ex, ptr) {
    if (!ptr) return '';
    var bytes = new Uint8Array(ex.memory.buffer);
    var end = ptr;
    while (bytes[end] !== 0) end++;
    var sub = bytes.subarray(ptr, end);
    if (typeof TextDecoder !== 'undefined') return new TextDecoder('utf-8').decode(sub);
    var s = '';
    for (var i = 0; i < sub.length; i++) s += String.fromCharCode(sub[i]);
    return s;
  }

  function readTables(ex) {
    function names(t, withCat) {
      var n = ex.pe_table_count(t);
      var out = [];
      for (var i = 0; i < n; i++) {
        var name = cString(ex, ex.pe_table_name(t, i));
        out.push(withCat ? { name: name, category: ex.pe_table_category(t, i) } : name);
      }
      return out;
    }
    var osc = names(0, true), mfx = names(4, false);
    var oscInfo = osc.map(function (_, t) {
      var waves = [];
      for (var w = 0; w < ex.pe_osc_wave_count(t); w++) waves.push(cString(ex, ex.pe_osc_wave_name(t, w)));
      return {
        waves: waves,
        edit1: { name: cString(ex, ex.pe_osc_edit_name(t, 1)), unit: ex.pe_osc_edit_unit(t, 1) },
        edit2: { name: cString(ex, ex.pe_osc_edit_name(t, 2)), unit: ex.pe_osc_edit_unit(t, 2) },
      };
    });
    var fxInfo = mfx.map(function (_, t) {
      return {
        p1: { name: cString(ex, ex.pe_fx_param_name(t, 1)), unit: ex.pe_fx_param_unit(t, 1) },
        p2: { name: cString(ex, ex.pe_fx_param_name(t, 2)), unit: ex.pe_fx_param_unit(t, 2) },
      };
    });
    var chords = [];
    for (var c = 0; c < 16; c++) chords.push(cString(ex, ex.pe_chord_name(c)));
    return {
      osc: osc, filter: names(1, true), mod: names(2, false), ifx: names(3, false),
      mfx: mfx, groove: names(5, false), arp: names(6, false), rom: names(PE_TABLE_ROM, true),
      oscInfo: oscInfo, fxInfo: fxInfo, chords: chords,
    };
  }

  function toInt(v) { return v === true ? 1 : (v | 0); }
  function toU32(v) { return (v === true ? 1 : Number(v)) | 0; }
  function toFloat(v) {
    return typeof v === 'number' ? v : (v === true ? 1 : (v === false || v == null ? 0 : Number(v)));
  }
  function callCommand(ex, e, c) {
    var sig = COMMANDS[c[0]];
    if (sig === undefined) return 0;
    var args = [e];
    for (var i = 0; i < sig.length; i++) {
      var t = sig.charAt(i);
      args.push(t === 'f' ? toFloat(c[i + 1]) : (t === 'u' ? toU32(c[i + 1]) : toInt(c[i + 1])));
    }
    return ex[c[0]].apply(null, args);
  }

  function loadModule() {
    function viaBuffer() {
      return fetch(WASM_URL).then(function (r) {
        if (!r.ok) throw new Error('failed to load ' + WASM_URL + ': HTTP ' + r.status);
        return r.arrayBuffer();
      }).then(function (b) { return WebAssembly.compile(b); });
    }
    if (WebAssembly.compileStreaming) {
      return WebAssembly.compileStreaming(fetch(WASM_URL)).catch(viaBuffer);
    }
    return viaBuffer();
  }

  // ---- worklet ------------------------------------------------------------------
  function onWorkletMessage(ev) {
    var m = ev.data;
    if (!m) return;
    if (m.type === 'state') {
      // Until the worklet has applied the batch with the last local play/stop,
      // keep the locally set value (no flicker, same semantics as pe_is_playing).
      var playing = m.ackSeq >= playingSeq ? m.playing : localPlaying;  // legacy worklet protocol
      state = {
        playing: playing, step: m.step, loopCount: m.loopCount, pending: m.pending, partLevels: m.partLevels,
        masterLevel: m.masterLevel, inputLevel: m.inputLevel, liveParams: m.liveParams, liveGlobals: m.liveGlobals,
        captureFrames: m.captureFrames, captureState: m.captureState, framesRendered: m.framesRendered,
        dropped: m.dropped, transport: m.ackSeq >= playingSeq ? m.transport : localTransport, tick: m.tick,
        liveFx: m.liveFx, bpmScan: m.bpmScan, droppedEvents: m.droppedEvents, tubeOn: m.tubeOn,
      };
      anchor = { frame0: m.frame0, time0: m.time0 };
    } else if (m.type === 'events') {
      anchor = { frame0: m.frame0, time0: m.time0 };
      var d = m.data, evs = [];
      for (var i = 0; i + 7 < d.length; i += 8) {
        evs.push({ frame: d[i], tick: d[i + 1], type: d[i + 2], part: d[i + 3], note: d[i + 4], velocity: d[i + 5],
          step: d[i + 6], reserved: d[i + 7] });
      }
      if (typeof api.onEvents === 'function') {
        try { api.onEvents(evs); } catch (e) { setError(e); }
      } else {
        for (var k = 0; k < evs.length; k++) eventQueue.push(evs[k]);
        if (eventQueue.length > EVENTS_MAX) eventQueue.splice(0, eventQueue.length - EVENTS_MAX);
      }
    } else if (m.type === 'bufReturn') {
      if (typeof m.seq === 'number') ackSeq = m.seq;
      if (m.buf && binPool.length < 8) binPool.push(m.buf);
    } else if (m.type === 'ro') {
      if (roLatest && node) node.port.postMessage({ type: 'roReturn', buf: roLatest }, [roLatest]);
      roLatest = m.buf;
      roSeq++;
      if (!rawReadout) updateLegacyState(new Int32Array(roLatest), new Float32Array(roLatest));
    } else if (m.type === 'ev') {
      var src = new Uint8Array(m.buf, 0, m.count * 24);
      // raw store always (newest kept, max 4096); legacy objects until drainEvents() is used
      var take = Math.min(EV_RING_EVENTS, m.count);
      if (evStoreCount + take > EV_RING_EVENTS) {
        var drop = evStoreCount + take - EV_RING_EVENTS;
        evStore.copyWithin(0, drop * 24, evStoreCount * 24);
        evStoreCount -= drop;
      }
      evStore.set(src.subarray((m.count - take) * 24, m.count * 24), evStoreCount * 24);
      evStoreCount += take;
      if (!rawEvents) deliverLegacyEvents(new Int32Array(m.buf, 0, m.count * EV_WORDS), m.count);
      if (node) node.port.postMessage({ type: 'evReturn', buf: m.buf }, [m.buf]);
    } else if (m.type === 'anchor') {
      anchor = { frame0: m.frame0, time0: m.time0 };
    } else if (m.type === 'romLoaded') {
      if (m.ok) romReady[m.index] = true;
      var job = romJobs[m.id];
      if (job) {
        if (m.ok) job.done++;
        if (--job.left <= 0) { delete romJobs[m.id]; job.resolve(job.done); }
      }
    } else if (m.type === 'romReady') {
      for (var r = m.first; r < m.first + m.count; r++) romReady[r] = true;
      settle(m.id, true, m.done);
    } else if (m.type === 'sampleLoaded') {
      settle(m.id, m.ok, m.ok ? undefined : new Error(m.error || 'loadSample failed'));
    } else if (m.type === 'captured') {
      settle(m.id, true, { data: m.data, frames: m.frames, channels: m.channels, sampleRate: m.sampleRate });
    } else if (m.type === 'recChunk') {
      if (rec && m.buf) {
        rec.chunks.push({ buf: m.buf, frames: m.frames | 0 });
        rec.frames += m.frames | 0;
        if (node && !rec.resolve) {   // refill the worklet's pool
          var nb = new ArrayBuffer(REC_CHUNK_FRAMES * 2 * 4);
          node.port.postMessage({ type: 'recBuf', buf: nb }, [nb]);
        }
      }
    } else if (m.type === 'recDone') {
      var done = rec;
      if (done && done.id === m.id) {
        rec = null;
        done.resolve(recResult(done, m.sampleRate));
      }
    } else if (m.type === 'error') {
      setError(m.message);
    }
  }

  // ---- recorder tap ----------------------------------------------------------------------
  /** Starts streaming the output (source 1) or the audio input (0) from the worklet. */
  function recStart(source, channels) {
    if (!node) { setError('recStart before init'); return false; }
    if (rec && rec.resolve) { setError('recStart while a recording is being stopped'); return false; }
    var ch = channels === 1 ? 1 : 2;
    rec = { chunks: [], frames: 0, channels: ch, id: 0, resolve: null };
    var bufs = [];
    for (var i = 0; i < REC_POOL; i++) bufs.push(new ArrayBuffer(REC_CHUNK_FRAMES * 2 * 4));
    node.port.postMessage({ type: 'recStart', source: source === 0 ? 0 : 1, channels: ch, bufs: bufs }, bufs);
    return true;
  }
  function recPause(paused) {
    if (node && rec && !rec.resolve) node.port.postMessage({ type: 'recPause', paused: !!paused });
  }
  /** Ends the recording; resolves with everything recorded (null when nothing runs). */
  function recStop() {
    if (!node || !rec) return Promise.resolve(null);
    var r = rec;
    if (r.promise) return r.promise;
    r.promise = new Promise(function (resolve) {
      r.id = nextRequestId++;
      r.resolve = resolve;
    });
    node.port.postMessage({ type: 'recStop', id: r.id });   // after r.promise is set (sync ports)
    return r.promise;
  }
  function recResult(r, sampleRate) {
    var ch = r.channels;
    var out = new Float32Array(r.frames * ch);
    var o = 0;
    for (var i = 0; i < r.chunks.length; i++) {
      var c = r.chunks[i];
      var n = c.frames * ch;
      out.set(new Float32Array(c.buf, 0, n), o);
      o += n;
    }
    return { data: out, frames: r.frames, channels: ch, sampleRate: sampleRate || (ctx ? ctx.sampleRate : 48000) };
  }

  // ---- preview (plays audio on the AudioContext, next to the engine) ----------------
  function previewPlay(data, channels, sampleRate, offset) {
    return init().then(function () {
      previewStop();
      var ch = channels === 2 ? 2 : 1;
      var frames = Math.floor((data ? data.length : 0) / ch);
      if (frames <= 0 || !ctx) return false;
      var buf = ctx.createBuffer(ch, frames, sampleRate || ctx.sampleRate);
      for (var c = 0; c < ch; c++) {
        var dst = buf.getChannelData(c);
        if (ch === 1) { dst.set(data.subarray(0, frames)); continue; }
        for (var i = 0; i < frames; i++) dst[i] = data[i * 2 + c];
      }
      var src = ctx.createBufferSource();
      src.buffer = buf;
      src.connect(ctx.destination);
      var dur = frames / (sampleRate || ctx.sampleRate);
      var off = Math.max(0, Math.min(Number(offset) || 0, dur));
      var p = { src: src, t0: ctx.currentTime, offset: off, duration: dur };
      src.onended = function () { if (preview === p) preview = null; };
      src.start(0, off);
      preview = p;
      return true;
    });
  }
  function previewStop() {
    var p = preview;
    preview = null;
    if (!p) return;
    try { p.src.stop(); } catch (_) { /* already stopped */ }
    try { p.src.disconnect(); } catch (_) { /* ignore */ }
  }
  function previewPosition() {
    if (!preview || !ctx) return -1;
    var t = preview.offset + (ctx.currentTime - preview.t0);
    return t >= preview.duration ? -1 : t;
  }

  function settle(id, ok, value) {
    var r = requests[id];
    if (!r) return;
    delete requests[id];
    if (ok) r.resolve(value);
    else r.reject(value);
  }

  function request(msg, transfer) {
    return new Promise(function (resolve, reject) {
      var id = nextRequestId++;
      requests[id] = { resolve: resolve, reject: reject };
      msg.id = id;
      flush();  // keep the order with earlier cmd() calls
      fence(msg);
      try {
        if (transfer) node.port.postMessage(msg, transfer);
        else node.port.postMessage(msg);
      } catch (e) {
        delete requests[id];
        reject(e);
      }
    });
  }

  function init() {
    if (initPromise) return initPromise;
    try {
      var AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) throw new Error('WebAudio is not supported');
      ctx = new AC({ latencyHint: 'interactive' });
      if (!ctx.audioWorklet) throw new Error('AudioWorklet is not supported (secure context required)');
    } catch (e) {
      setError(e);
      ctx = null;
      return Promise.reject(e);
    }
    initPromise = Promise.all([ctx.audioWorklet.addModule(WORKLET_URL), loadModule()])
      .then(function (r) {
        wasmModule = r[1];
        node = new AudioWorkletNode(ctx, 'pulse-processor', {
          numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [2],
          channelCount: 2, channelCountMode: 'explicit', channelInterpretation: 'speakers',
        });
        node.port.onmessage = onWorkletMessage;
        node.onprocessorerror = function () { setError('audio worklet processor error'); };
        node.connect(ctx.destination);
        node.port.postMessage({ type: 'init', module: wasmModule });
        setupWire();
        flush();  // commands issued before init
        try {
          mainInstance = instantiateMain(wasmModule);
          api.tables = readTables(mainInstance);
        } catch (e) {
          setError(e);
        }
      })
      .catch(function (e) {
        setError(e);
        if (node) { try { node.disconnect(); } catch (_) { /* ignore */ } }
        node = null;
        if (ctx) { try { ctx.close(); } catch (_) { /* ignore */ } }
        ctx = null;
        initPromise = null;
        throw e;
      });
    return initPromise;
  }

  function resume() {
    if (!ctx) {
      var p = init();
      if (!ctx) return p;
    }
    var r = ctx.resume();
    return Promise.all([r, initPromise]).then(function () {}, function (e) {
      setError(e);
      throw e;
    });
  }

  // ---- binary stream (wire v1) ---------------------------------------------------------
  function encReserve(n) {
    if (enc.len + n <= enc.buf.byteLength) return;
    var cap = enc.buf.byteLength;
    while (cap < enc.len + n) cap *= 2;
    var nb = new ArrayBuffer(cap);
    new Uint8Array(nb).set(enc.u8.subarray(0, enc.len));
    enc.buf = nb;
    enc.u8 = new Uint8Array(nb);
    enc.dv = new DataView(nb);
  }
  function encHeader(op, argc) {
    encReserve(4 + 4 * argc);
    enc.dv.setUint16(enc.len, op, true);
    enc.dv.setUint16(enc.len + 2, argc, true);
    enc.len += 4;
  }
  function encI32(v) { enc.dv.setInt32(enc.len, v, true); enc.len += 4; }
  function encF32(v) { enc.dv.setFloat32(enc.len, v, true); enc.len += 4; }
  function encBytes(u8) {
    encReserve(u8.length);
    enc.u8.set(u8, enc.len);
    enc.len += u8.length;
  }
  function scheduleFlush() {
    if (!flushScheduled) {
      flushScheduled = true;
      Promise.resolve().then(flush);  // one hand-off per microtask
    }
  }

  function setupWire() {
    var sab = null;
    sabMode = !!(window.crossOriginIsolated && typeof SharedArrayBuffer === 'function' && typeof Atomics === 'object');
    if (sabMode) {
      var cmd = new SharedArrayBuffer(RING_HDR + CMD_RING_BYTES);
      var ch = new Int32Array(cmd, 0, RING_HDR / 4);
      ch[2] = CMD_RING_BYTES;
      ch[3] = 1;
      cmdRing = { i32: ch, u8: new Uint8Array(cmd, RING_HDR), cap: CMD_RING_BYTES };
      var ev = new SharedArrayBuffer(RING_HDR + EV_RING_EVENTS * 24);
      var eh = new Int32Array(ev, 0, RING_HDR / 4);
      eh[2] = EV_RING_EVENTS;
      evRing = { i32: eh, data32: new Int32Array(ev, RING_HDR), cap: EV_RING_EVENTS };
      var ro = new SharedArrayBuffer((RO_SAB_HDR + RO_WORDS) * 4);
      roSab = new Int32Array(ro);
      sab = { cmd: cmd, ev: ev, ro: ro };
    }
    api.wire = { version: 1, blobVersion: 1, blobMinor: 1, fxSlotsMax: FX_SLOTS_MAX, sab: sabMode };
    api.perf.mode = sabMode ? 'sab' : 'transfer';
    api.perf.ringCapacity = sabMode ? CMD_RING_BYTES : 0;
    node.port.postMessage({ type: 'wire', sab: sab });
    if (sabMode && !legacyPump && typeof setInterval === 'function') legacyPump = setInterval(pumpLegacy, 10);
    if (typeof setInterval === 'function') setInterval(updatePerf, 1000);
  }

  /** Writes whole records into the SAB ring; false = no room (caller keeps it). */
  function ringWrite(u8) {
    var r = cmdRing, h = r.i32, cap = r.cap;
    var head = Atomics.load(h, 0) >>> 0, tail = Atomics.load(h, 1) >>> 0;
    var len = u8.length;
    var pos = head & (cap - 1);
    var need = len + (pos + len > cap ? cap - pos : 0);   // + wrap padding
    if (cap - ((head - tail) >>> 0) < need + 4) return false;
    if (pos + len > cap) {                                 // records never straddle the end
      r.u8[pos] = OP_HOST_WRAP & 255; r.u8[pos + 1] = OP_HOST_WRAP >> 8; r.u8[pos + 2] = 0; r.u8[pos + 3] = 0;
      head = (head + (cap - pos)) >>> 0;
      pos = 0;
    }
    r.u8.set(u8, pos);
    head = (head + len) >>> 0;
    Atomics.store(h, 0, head | 0);
    var used = (head - tail) >>> 0;
    if (used > counters.highWater) { counters.highWater = used; Atomics.store(h, 6, used); }
    return true;
  }
  function drainBacklog() {
    while (ringBacklog.length && ringWrite(ringBacklog[0])) ringBacklog.shift();
    if (ringBacklog.length) {
      if (typeof requestAnimationFrame === 'function') requestAnimationFrame(drainBacklog);
      else setTimeout(drainBacklog, 4);
    }
  }

  function flush() {
    flushScheduled = false;
    if (!node || enc.len === 0) return;
    var seq = nextSeq++;
    if (sabMode) {
      encHeader(OP_HOST_SEQ, 1);
      encI32(seq);
      var bytes = enc.u8.slice(0, enc.len);
      enc.len = 0;
      counters.bytes += bytes.length;
      counters.batches++;
      if (ringBacklog.length || !ringWrite(bytes)) {
        ringBacklog.push(bytes);
        counters.overflowWaits++;
        Atomics.add(cmdRing.i32, 5, 1);
        drainBacklog();
      }
      return;
    }
    var len = enc.len;
    var buf = null;
    for (var i = 0; i < binPool.length; i++) {
      if (binPool[i].byteLength >= len) { buf = binPool.splice(i, 1)[0]; break; }
    }
    if (!buf) buf = new ArrayBuffer(Math.max(4096, len));
    new Uint8Array(buf).set(enc.u8.subarray(0, len));
    enc.len = 0;
    counters.bytes += len;
    counters.batches++;
    node.port.postMessage({ type: 'bin', seq: seq, buf: buf, len: len }, [buf]);
  }

  /** SAB mode: orders a port message with the ring via a FENCE record. */
  function fence(msg) {
    if (!sabMode || !node) return;
    var id = nextFence++;
    msg.fence = id;
    encHeader(OP_HOST_FENCE, 1);
    encI32(id);
    flush();
  }

  function trackTransport(name) {
    if (name === 'pe_play' || name === 'pe_stop' || name === 'pe_resume' || name === 'pe_pause') {
      if (name === 'pe_pause') {
        if (localTransport === 1) localTransport = 2;
      } else {
        localTransport = name === 'pe_stop' ? 0 : 1;
      }
      localPlaying = localTransport === 1;
      playingSeq = nextSeq;  // the batch this command will be flushed in
      state.playing = localPlaying;
      state.transport = localTransport;
    }
  }

  function cmd(name) {
    if (!COMMANDS.hasOwnProperty(name)) {
      setError('unknown command: ' + name);
      return;
    }
    var sig = COMMANDS[name];
    encHeader(OPCODES[name], sig.length);
    for (var i = 0; i < sig.length; i++) {
      var v = arguments[i + 1];
      var t = sig.charCodeAt(i);
      if (t === 102) encF32(toFloat(v));
      else encI32(t === 117 ? toU32(v) : toInt(v));
    }
    trackTransport(name);
    scheduleFlush();
  }

  /** Whole binary records from Dart (copied right away; one call per frame). */
  function cmdBatch(u8) {
    if (!(u8 instanceof Uint8Array)) u8 = new Uint8Array(u8);
    if (u8.length & 3) { setError('cmdBatch: length must be a multiple of 4'); return; }
    // transport ops (play 11, stop 12, pause 22, resume 23) update the local state now
    // Validate the framing first (whole records, no host opcodes): a broken
    // batch must never reach the ring, where it would hide later batches.
    var dv = new DataView(u8.buffer, u8.byteOffset, u8.length);
    var off = 0;
    while (off + 4 <= u8.length) {
      var argc0 = dv.getUint16(off + 2, true);
      var size0 = argc0 === 0xFFFF ? (off + 8 <= u8.length ? 8 + 4 * dv.getUint32(off + 4, true) : Infinity) : 4 + 4 * argc0;
      if (dv.getUint16(off, true) >= 0xFF00 || off + size0 > u8.length) break;
      off += size0;
    }
    if (off !== u8.length) { setError('cmdBatch: malformed batch rejected (byte ' + off + ')'); return; }
    for (off = 0; off + 4 <= u8.length;) {
      var op = dv.getUint16(off, true), argc = dv.getUint16(off + 2, true);
      var size = argc === 0xFFFF ? 8 + 4 * dv.getUint32(off + 4, true) : 4 + 4 * argc;
      if (op === 11) trackTransport('pe_play');
      else if (op === 12) trackTransport('pe_stop');
      else if (op === 22) trackTransport('pe_pause');
      else if (op === 23) trackTransport('pe_resume');
      off += size;
    }
    encBytes(u8);
    flush();
  }

  function loadPatternBlob(u8, target) {
    if (!(u8 instanceof Uint8Array)) u8 = new Uint8Array(u8);
    var words = 1 + ((u8.length + 3) >> 2);
    encReserve(12 + 4 * words);
    enc.dv.setUint16(enc.len, OP_PATTERN_BLOB, true);
    enc.dv.setUint16(enc.len + 2, 0xFFFF, true);
    enc.dv.setUint32(enc.len + 4, words, true);
    enc.dv.setInt32(enc.len + 8, target | 0, true);
    enc.len += 12;
    encBytes(u8);
    while (enc.len & 3) enc.u8[enc.len++] = 0;
    flush();
  }

  function setWatch(pairs) {
    var n = Math.min(MAX_WATCH, (pairs.length / 2) | 0);
    watchPairs = [];
    encHeader(OP_SET_WATCH, 1 + 2 * n);
    encI32(n);
    for (var i = 0; i < 2 * n; i++) {
      encI32(pairs[i] | 0);
      watchPairs.push(pairs[i] | 0);
    }
    scheduleFlush();
  }

  /** Copies the newest consistent readout block into readoutI32/F32. */
  function readState() {
    rawReadout = true;
    return copyReadout();
  }
  function copyReadout() {
    var dst = api.readoutI32;
    if (roSab) {
      for (var tries = 0; tries < 4; tries++) {
        var s1 = Atomics.load(roSab, 0);
        if (s1 & 1) continue;
        for (var i = 0; i < RO_WORDS; i++) dst[i] = roSab[RO_SAB_HDR + i];
        if (Atomics.load(roSab, 0) === s1) return s1 >>> 1;
      }
      return dst[0] === 1 ? 0 : -1;  // keep the previous block
    }
    if (!roLatest) return -1;
    dst.set(new Int32Array(roLatest));
    return roSeq;
  }

  /** Raw events (24 bytes each) into eventsU8/I32; returns the count. */
  function drainEvents() {
    rawEvents = true;
    return drainRaw();
  }
  function drainRaw() {
    if (evRing) {
      var h = evRing.i32, cap = evRing.cap;
      var head = Atomics.load(h, 0) >>> 0, tail = Atomics.load(h, 1) >>> 0;
      var n = Math.min((head - tail) >>> 0, EV_RING_EVENTS);
      var dst = api.eventsI32;
      for (var i = 0; i < n; i++) {
        var s0 = ((tail + i) & (cap - 1)) * EV_WORDS;
        for (var k = 0; k < EV_WORDS; k++) dst[i * EV_WORDS + k] = evRing.data32[s0 + k];
      }
      Atomics.store(h, 1, (tail + n) | 0);
      return n;
    }
    var c = evStoreCount;
    api.eventsU8.set(evStore.subarray(0, c * 24));
    evStoreCount = 0;
    return c;
  }

  // ---- compat: legacy state / event objects from the wire data ----------------------------
  function updateLegacyState(I, F) {
    if (I[0] !== 1) return;
    var lp = nanArray(NUM_PART_SLOTS * NUM_PART_PARAMS);
    var wc = I[15];
    // FX pseudo-parts (dynamic FX slots): fxWatch[slot * 6 + param], NaN if not watched.
    var fxw = nanArray(FX_SLOTS_MAX * 6);
    for (var w = 0; w < wc && 2 * w + 1 < watchPairs.length; w++) {
      var wp = watchPairs[2 * w], wq = watchPairs[2 * w + 1];
      if (wp >= WATCH_FX_BASE) fxw[(wp - WATCH_FX_BASE) * 6 + wq] = F[64 + w];
      else lp[wp * NUM_PART_PARAMS + wq] = F[64 + w];
    }
    lp[16 * NUM_PART_PARAMS + 1] = F[57];
    lp[17 * NUM_PART_PARAMS + 1] = F[58];
    var levels = [];
    for (var p = 0; p < NUM_PARTS; p++) levels.push(F[41 + p]);
    var fx = [];
    for (var q = 0; q < FX_SLOTS * 4; q++) fx.push(F[29 + q]);
    var acked = (sabMode ? Atomics.load(cmdRing.i32, 4) : ackSeq) >= playingSeq;
    state = {
      playing: acked ? I[3] !== 0 : localPlaying, step: I[4], loopCount: I[6], pending: I[7], partLevels: levels,
      masterLevel: F[21], inputLevel: F[22], liveParams: lp, liveGlobals: { mfxOn: F[26], mfxX: F[27], mfxY: F[28] },
      captureFrames: I[13], captureState: I[12], framesRendered: (I[8] >>> 0) + I[9] * 4294967296, dropped: I[10],
      transport: acked ? I[2] : localTransport, tick: I[5], liveFx: fx, fxWatch: fxw,
      bpmScan: { state: I[14], result: F[23], confidence: F[24] }, droppedEvents: I[11], tubeOn: F[25] >= 0.5,
    };
  }
  function deliverLegacyEvents(I, n) {
    var evs = [];
    for (var i = 0; i < n; i++) {
      var o = i * EV_WORDS;
      var b = I[o + 3];
      evs.push({ frame: (I[o] >>> 0) + I[o + 1] * 4294967296, tick: I[o + 2], type: b & 255, part: (b >>> 8) & 255,
        note: (b >>> 16) & 255, velocity: (b >>> 24) & 255, step: (I[o + 4] << 16) >> 16, reserved: I[o + 4] >> 16 });
    }
    if (typeof api.onEvents === 'function') {
      try { api.onEvents(evs); } catch (e) { setError(e); }
    } else {
      for (var k = 0; k < evs.length; k++) eventQueue.push(evs[k]);
      if (eventQueue.length > EVENTS_MAX) eventQueue.splice(0, eventQueue.length - EVENTS_MAX);
    }
  }
  function pumpLegacy() {   // SAB mode, until the raw APIs are used
    if (!rawEvents && evRing) {
      var n = drainRaw();
      if (n > 0) deliverLegacyEvents(api.eventsI32, n);
    }
    if (!rawReadout && roSab && copyReadout() >= 0) updateLegacyState(api.readoutI32, api.readoutF32);
  }

  // ---- perf counters (1 Hz) ------------------------------------------------------------------
  var perfLast = null;
  function updatePerf() {
    var I = api.readoutI32, F = api.readoutF32;
    if (!rawReadout) copyReadout();
    var t = (typeof performance === 'object' && performance.now) ? performance.now() : Date.now();
    var ct = ctx ? ctx.currentTime : 0;
    var cur = { t: t, ct: ct, bytes: counters.bytes, batches: counters.batches, rec: I[16] >>> 0, quanta: I[59] >>> 0 };
    var pf = api.perf;
    if (perfLast) {
      var dt = (cur.t - perfLast.t) / 1000;
      if (dt > 0) {
        pf.bytesPerSec = (cur.bytes - perfLast.bytes) / dt;
        pf.batchesPerSec = (cur.batches - perfLast.batches) / dt;
        pf.cmdsPerSec = ((cur.rec - perfLast.rec) >>> 0) / dt;
      }
      // Underrun estimate: the audio clock falls behind wall time while running.
      if (ctx && ctx.state === 'running') {
        var deficit = (cur.t - perfLast.t) - (cur.ct - perfLast.ct) * 1000;
        var quantumMs = 128000 / (ctx.sampleRate || 48000);
        if (deficit > 2 * quantumMs) {
          pf.audioClockDeficitMs += deficit;
          pf.underrunEstimate += Math.round(deficit / quantumMs);
        }
      }
    }
    perfLast = cur;
    pf.quanta = cur.quanta;
    pf.maxProcessMs = F[60];
    pf.avgProcessMs = F[61];
    pf.ringUsedBytes = I[62] >>> 0;
    pf.ringHighWater = counters.highWater;
    pf.overflowWaits = counters.overflowWaits;
    pf.recordsRejected = I[17];
    pf.blobsLoaded = I[18];
    pf.blobsRejected = I[19];
    pf.droppedCommands = I[10];
    pf.droppedEvents = I[11];
    pf.eventRingDropped = evRing ? Atomics.load(evRing.i32, 3) : 0;
    if (ctx && ctx.playoutStats) pf.playoutFallbackFrames = ctx.playoutStats.fallbackFramesEvents;
  }

  // ---- v3: events / ROM -----------------------------------------------------------------
  function pollEvents() {
    var q = eventQueue;
    eventQueue = [];
    return q;
  }

  function frameToTime(frame) {
    var sr = ctx ? ctx.sampleRate : 48000;
    return anchor.time0 + (Number(frame) - anchor.frame0) / sr;
  }

  // ROM waves are rendered at 32 kHz off the audio thread (a Worker, or the
  // main-thread instance in slices) and loaded into the worklet as samples:
  // the audio thread only copies, never renders (no dropouts).
  function romGenerate(first, count) {
    return init().then(function () {
      var total = mainInstance ? mainInstance.pe_table_count(PE_TABLE_ROM) : 0;
      first = Math.max(0, first | 0);
      var n = Math.max(0, Math.min(count | 0, total - first));
      if (n === 0) return 0;
      return new Promise(function (resolve) {
        var id = nextRequestId++;
        romJobs[id] = { left: n, done: 0, resolve: resolve };
        var list = [];
        for (var i = first; i < first + n; i++) list.push(i);
        renderRomWaves(id, list);
      });
    });
  }
  function sendRomWave(id, w) {
    if (!w.ok) {
      var job = romJobs[id];
      if (job && --job.left <= 0) { delete romJobs[id]; job.resolve(job.done); }
      return;
    }
    flush();
    var msg = { type: 'romLoad', id: id, index: w.index, data: w.data, frames: w.frames, sampleRate: ROM_SAMPLE_RATE,
      loopStart: w.loopStart, rootNote: w.rootNote };
    fence(msg);
    node.port.postMessage(msg, [w.data.buffer]);
  }
  function renderRomWaves(id, list) {
    if (typeof Worker === 'function') {
      try {
        if (!romWorker) {
          romWorker = new Worker(ROM_WORKER_URL);
          romWorker.postMessage({ type: 'init', module: wasmModule });
        }
        var handler = function (ev) {
          var w = ev.data;
          if (!w || w.type !== 'wave' || w.id !== id) return;
          sendRomWave(id, w);
          if (!romJobs[id] || list.length === 0) romWorker.removeEventListener('message', handler);
        };
        romWorker.addEventListener('message', handler);
        list.forEach(function (i) { romWorker.postMessage({ type: 'render', id: id, index: i, sampleRate: ROM_SAMPLE_RATE }); });
        return;
      } catch (e) {
        romWorker = null;  // fall through: main thread
      }
    }
    var ex = mainInstance;
    var i = 0;
    function slice() {
      var t0 = Date.now();
      while (i < list.length && Date.now() - t0 < 8) {
        var idx = list[i++];
        var max = ex.pe_rom_max_frames(idx, ROM_SAMPLE_RATE);
        var w = { index: idx, ok: false };
        if (max > 0) {
          var p = ex.malloc(max * 4), ip = ex.malloc(16);
          var got = ex.pe_rom_render(idx, ROM_SAMPLE_RATE, p, max, ip);
          if (got > 0) {
            var info = new Int32Array(ex.memory.buffer, ip, 4);
            w = { index: idx, ok: true, data: new Float32Array(ex.memory.buffer, p, got).slice(), frames: got,
              loopStart: info[2], rootNote: info[3] };
          }
          ex.free(p);
          ex.free(ip);
        }
        sendRomWave(id, w);
      }
      if (i < list.length) setTimeout(slice, 0);
    }
    slice();
  }

  // ---- audio input ------------------------------------------------------------------
  function enableInput() {
    return init().then(function () {
      if (inputSource) return;
      var md = navigator.mediaDevices;
      if (!md || !md.getUserMedia) throw new Error('getUserMedia is not supported');
      return md.getUserMedia({ audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false } })
        .then(function (stream) {
          inputStream = stream;
          inputSource = ctx.createMediaStreamSource(stream);
          inputSource.connect(node);
        });
    }).catch(function (e) {
      setError(e);
      throw e;
    });
  }

  // ---- samples / capture --------------------------------------------------------------
  function loadSample(slot, data, frames, channels, sampleRate, start, end, loopStart, rootNote) {
    return init().then(function () {
      if (!(data instanceof Float32Array)) throw new Error('loadSample: data must be a Float32Array');
      // Copy when the caller's buffer is a view into something larger (transfer
      // would detach memory the caller still uses).
      var own = (data.byteOffset === 0 && data.byteLength === data.buffer.byteLength) ? data : data.slice();
      return request({
        type: 'loadSample', slot: slot, data: own, frames: frames, channels: channels, sampleRate: sampleRate,
        start: start || 0, end: end || 0, loopStart: loopStart == null ? -1 : loopStart,
        rootNote: rootNote == null ? 60 : rootNote,
      }, [own.buffer]);
    });
  }

  function captureStart(source, channels, maxFrames) {
    if (!node) { setError('captureStart before init'); return; }
    flush();
    var msg = { type: 'captureStart', source: source, channels: channels, maxFrames: maxFrames };
    fence(msg);
    node.port.postMessage(msg);
  }

  function captureStop() {
    if (!node) return Promise.reject(new Error('captureStop before init'));
    return request({ type: 'captureStop' });
  }

  // ---- offline render (export) ---------------------------------------------------------
  function renderOffline(cmds, samples, frames, sampleRate, options) {
    var opts = options || {};
    var channels = opts.channels === 4 ? 4 : 2;
    return init().then(function () {
      if (!mainInstance) mainInstance = instantiateMain(wasmModule);
      var ex = mainInstance;
      var sr = sampleRate | 0 || (ctx ? ctx.sampleRate : 48000);
      var e = ex.pe_create(sr);
      if (!e) throw new Error('pe_create failed');
      var chunkPtr = ex.malloc(OFFLINE_CHUNK * channels * 4);
      var evPtr = ex.malloc(24 * 256);
      var total = Math.max(0, frames | 0);
      var out = new Float32Array(total * channels);
      function cleanup() {
        try { ex.free(chunkPtr); ex.free(evPtr); ex.pe_destroy(e); } catch (_) { /* ignore */ }
      }
      try {
        (samples || []).forEach(function (s) {
          var ptr = ex.pe_sample_alloc(e, s.slot | 0, s.frames | 0, s.channels | 0, s.sampleRate | 0);
          if (!ptr) throw new Error('pe_sample_alloc failed (slot ' + s.slot + ')');
          new Float32Array(ex.memory.buffer, ptr, (s.frames | 0) * (s.channels | 0))
            .set(s.data.subarray(0, (s.frames | 0) * (s.channels | 0)));
          ex.pe_sample_commit(e, s.slot | 0);
          ex.pe_sample_set_points(e, s.slot | 0, s.start | 0, s.end | 0, s.loopStart == null ? -1 : s.loopStart | 0,
            s.rootNote == null ? 60 : s.rootNote | 0);
        });
        if (opts.rom) {  // ROM waves the render needs (true = all)
          var romCount = ex.pe_table_count(PE_TABLE_ROM);
          var list = opts.rom === true ? null : opts.rom;
          for (var ri = 0; ri < (list ? list.length : romCount); ri++) {
            var idx = list ? list[ri] | 0 : ri;
            if (idx >= 0 && idx < romCount) ex.pe_rom_generate(e, idx, 1);
          }
          ex.pe_collect_garbage(e);
        }
        (cmds || []).forEach(function (c) {
          if (!Array.isArray(c)) return;
          if (callCommand(ex, e, c) === PE_ERR_QUEUE_FULL) {
            ex.pe_render(e, 0, chunkPtr, 0);  // drains the queue
            callCommand(ex, e, c);
          }
        });
      } catch (err) {
        cleanup();
        throw err;
      }
      var done = 0;
      return new Promise(function (resolve, reject) {
        function slice() {
          try {
            var t0 = Date.now();
            while (done < total) {
              var n = Math.min(OFFLINE_CHUNK, total - done);
              if (channels === 4) ex.pe_render_multi(e, 0, chunkPtr, n);
              else ex.pe_render(e, 0, chunkPtr, n);
              out.set(new Float32Array(ex.memory.buffer, chunkPtr, n * channels), done * channels);
              while (ex.pe_poll_events(e, evPtr, 256) > 0) { /* offline: events unused, keep the FIFO empty */ }
              done += n;
              if (Date.now() - t0 > OFFLINE_SLICE_MS) break;
            }
            if (done < total) {
              setTimeout(slice, 0);  // keep the UI responsive
              return;
            }
            cleanup();
            resolve(out);
          } catch (err) {
            cleanup();
            reject(err);
          }
        }
        slice();
      });
    });
  }

  // ---- MIDI -----------------------------------------------------------------------------
  var midiAccess = null;
  var midiQueue = [];
  var midi = { inputs: [], outputs: [] };
  function refreshMidiPorts() {
    var ins = [], outs = [];
    if (midiAccess) {
      midiAccess.inputs.forEach(function (p) {
        ins.push({ id: p.id, name: p.name || p.id });
        p.onmidimessage = onMidiMessage;
      });
      midiAccess.outputs.forEach(function (p) { outs.push({ id: p.id, name: p.name || p.id }); });
    }
    midi.inputs = ins;
    midi.outputs = outs;
  }
  function onMidiMessage(ev) {
    if (!ev || !ev.data) return;
    midiQueue.push({ data: Array.prototype.slice.call(ev.data), time: typeof ev.timeStamp === 'number' ? ev.timeStamp : 0 });
    if (midiQueue.length > MIDI_QUEUE_MAX) midiQueue.splice(0, midiQueue.length - MIDI_QUEUE_MAX);
  }
  midi.requestAccess = function () {
    if (midiAccess) return Promise.resolve(true);
    if (!navigator.requestMIDIAccess) return Promise.resolve(false);
    return navigator.requestMIDIAccess({ sysex: false }).then(function (access) {
      midiAccess = access;
      access.onstatechange = refreshMidiPorts;
      refreshMidiPorts();
      return true;
    }, function (e) {
      setError(e);
      return false;
    });
  };
  midi.poll = function () {
    var q = midiQueue;
    midiQueue = [];
    return q;
  };
  midi.send = function (outputId, data) {
    if (!midiAccess) return;
    midiAccess.outputs.forEach(function (p) {
      if (outputId == null || p.id === outputId) {
        try { p.send(data); } catch (e) { setError(e); }
      }
    });
  };
  api.midi = midi;

  // ---- files ----------------------------------------------------------------------------
  function downloadFile(name, bytes, mime) {
    var blob = new Blob([bytes], { type: mime || 'application/octet-stream' });
    var url = URL.createObjectURL(blob);
    var a = document.createElement('a');
    a.href = url;
    a.download = name;
    a.style.display = 'none';
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
  }

  function pickFile(accept) {
    return new Promise(function (resolve, reject) {
      var input = document.createElement('input');
      input.type = 'file';
      if (accept) input.accept = accept;
      input.style.display = 'none';
      var settled = false;
      function done(v, err) {
        if (settled) return;
        settled = true;
        if (input.parentNode) input.parentNode.removeChild(input);
        if (err) reject(err);
        else resolve(v);
      }
      input.addEventListener('change', function () {
        var f = input.files && input.files[0];
        if (!f) { done(null); return; }
        f.arrayBuffer().then(function (buf) {
          done({ name: f.name, bytes: new Uint8Array(buf) });
        }, function (e) { done(null, e); });
      });
      input.addEventListener('cancel', function () { done(null); });
      document.body.appendChild(input);
      input.click();
    });
  }

  window.pulsebox = api;
})();
