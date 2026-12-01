// pulse_rom_worker.js — renders built-in Pulse ROM waves off the main and audio
// threads (docs/WEB.md "Wire v1": ROM). Started by pulse_bridge.js.
//
//   main -> worker  {type:'init', module: WebAssembly.Module}
//                   {type:'render', id, index, sampleRate}
//   worker -> main  {type:'wave', id, index, ok, data: Float32Array (transferred), frames,
//                    loopStart, rootNote, sampleRate}
//
// Uses the stateless C API pe_rom_max_frames / pe_rom_render (reentrant), so
// the result is the same wave the engine would render at that sample rate.
'use strict';

let ex = null;
let outPtr = 0, outCap = 0, infoPtr = 0;

function instantiate(module) {
  let memory = null;
  const imports = {};
  for (const imp of WebAssembly.Module.imports(module)) {
    if (imp.kind !== 'function') continue;
    const ns = imports[imp.module] || (imports[imp.module] = {});
    ns[imp.name] = imp.name === 'fd_write'
      ? (fd, iovs, n, nw) => {
        const dv = new DataView(memory.buffer);
        let t = 0;
        for (let i = 0; i < n; i++) t += dv.getUint32(iovs + i * 8 + 4, true);
        dv.setUint32(nw, t, true);
        return 0;
      }
      : () => 52;
  }
  const inst = new WebAssembly.Instance(module, imports);
  memory = inst.exports.memory;
  if (inst.exports._initialize) inst.exports._initialize();
  return inst.exports;
}

function render(m) {
  const sr = m.sampleRate | 0;
  const index = m.index | 0;
  const max = ex.pe_rom_max_frames(index, sr);
  if (max <= 0) return { ok: false };
  if (max > outCap) {
    if (outPtr) ex.free(outPtr);
    outPtr = ex.malloc(max * 4);
    outCap = max;
  }
  if (!infoPtr) infoPtr = ex.malloc(16);
  const n = ex.pe_rom_render(index, sr, outPtr, max, infoPtr);
  if (n <= 0) return { ok: false };
  const info = new Int32Array(ex.memory.buffer, infoPtr, 4);
  const data = new Float32Array(ex.memory.buffer, outPtr, n).slice();
  return { ok: true, data, frames: n, loopStart: info[2], rootNote: info[3] };
}

self.onmessage = (ev) => {
  const m = ev.data || {};
  try {
    if (m.type === 'init') {
      ex = instantiate(m.module);
    } else if (m.type === 'render') {
      const r = ex ? render(m) : { ok: false };
      const msg = { type: 'wave', id: m.id, index: m.index, sampleRate: m.sampleRate, ...r };
      if (r.data) self.postMessage(msg, [r.data.buffer]);
      else self.postMessage(msg);
    }
  } catch (e) {
    self.postMessage({ type: 'wave', id: m.id, index: m.index, ok: false, error: String(e && e.message || e) });
  }
};
