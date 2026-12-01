// test_wasm.mjs — verifies app/web/pulse/pulse_engine.wasm in Node (no browser):
//   1. ABI v2 smoke test (all pe_* exports, WASI-only imports, device
//      functions report errors, tables, validation, input path, capture).
//   2. v2 demo (the exact call sequence recorded by native_test/tools/
//      render_demo.cpp in out/demo_v2_script.json) rendered in 128-frame
//      quanta at 48 kHz: finite + bounded, compared with the native render
//      (sample correlation, per-segment RMS) -> out/web_demo_v2.wav.
//   3. Worst-case CPU load (bench_cpu program: 16 busy parts, poly chords,
//      IFX on every part, reverb) at 128-frame quanta.
//   4. Denormals: wasm has no FTZ/DAZ, so long decaying tails must not get
//      slower over time (software guards) and must decay to silence.
//
//   node packages/pulse_engine/web_build/test_wasm.mjs [native_demo_v2.wav]
//
// The native reference is rendered with native_test/build/render_demo if it
// exists (into out/native/), else native_test/out/demo_v2.wav is used.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import {
  check, finish, loadWorklet, loadModule, instantiate, demoScript, callExport, writeWav16, readWav16,
  rmsDb, OUT_DIR, HERE, P, G, WASM_PATH, benchProgram, tableNames, cString, NATIVE_OUT,
} from './test_util.mjs';

const SR = 48000;
const Q = 128;  // AudioWorklet render quantum

const { makeWasiImports } = loadWorklet(SR);
const module = loadModule();

function newEngine(ex, sr = SR) {
  const e = ex.pe_create(sr);
  const ptr = ex.malloc(Q * 2 * 4);
  return { e, ptr };
}

/** Renders `frames` in Q-frame quanta, appending into out (Float32Array) at pos. */
function renderInto(ex, eng, frames, out, pos, inPtr = 0) {
  for (let done = 0; done < frames; done += Q) {
    const n = Math.min(Q, frames - done);
    ex.pe_render(eng.e, inPtr, eng.ptr, n);
    const view = new Float32Array(ex.memory.buffer, eng.ptr, n * 2);
    if (out) out.set(view, pos + done * 2);
  }
}

// ---- 1. ABI smoke -------------------------------------------------------------
{
  console.log(`wasm: ${WASM_PATH} (${fs.statSync(WASM_PATH).size} bytes)`);
  const imports = WebAssembly.Module.imports(module).map((i) => `${i.module}.${i.name}`);
  console.log(`imports: ${imports.join(', ')}`);
  check(imports.every((i) => i.startsWith('wasi_snapshot_preview1.')), 'only WASI imports');
  const ex = instantiate(module, makeWasiImports);
  const header = fs.readFileSync(path.join(HERE, '../src/include/pulse_engine.h'), 'utf8');
  const abi = [...header.matchAll(/PE_API[^(]*?\b(pe_[a-z0-9_]+)\(/g)].map((m) => m[1]);
  check(abi.length >= 45, `header declares ${abi.length} functions`);
  for (const fn of [...abi, 'malloc', 'free']) check(typeof ex[fn] === 'function', `export ${fn}`);
  check(ex.memory instanceof WebAssembly.Memory, 'memory exported');
  check(ex.pe_abi_version() === 3, 'abi version 3');
  const eng = newEngine(ex);
  check(eng.e !== 0 && eng.ptr !== 0, 'pe_create/malloc');
  check(ex.pe_start_audio(eng.e, 1) === -2, 'pe_start_audio -> PE_ERR_DEVICE');
  check(ex.pe_stop_audio(eng.e) === -4, 'pe_stop_audio -> PE_ERR_STATE');
  check(ex.pe_start_audio(0, 0) === -1, 'pe_start_audio(NULL) -> PE_ERR_INVALID_ARG');
  check(ex.pe_set_part_param(eng.e, 16, 0, 1) === -1, 'invalid part rejected');
  check(ex.pe_set_part_param(eng.e, 0, P.LEVEL, NaN) === -1, 'NaN rejected');
  check(ex.pe_set_motion(eng.e, 0, P.CUTOFF, 0, NaN) === 0, 'NaN accepted by pe_set_motion');
  check(Number.isNaN(ex.pe_get_live_param(eng.e, 0, P.OSC_TYPE)), 'live param of non-motion param is NaN');
  const counts = [0, 1, 2, 3, 4, 5, 6].map((t) => ex.pe_table_count(t));
  console.log(`tables: osc ${counts[0]}, filter ${counts[1]}, mod ${counts[2]}, ifx ${counts[3]}, mfx ${counts[4]}, ` +
    `groove ${counts[5]}, arp ${counts[6]}`);
  for (let t = 0; t < 7; t++) {
    check(counts[t] > 0, `table ${t} not empty`);
    check(tableNames(ex, t).every((n) => n.length > 0), `table ${t} names non-empty`);
  }
  check(cString(ex, ex.pe_table_name(5, 0)) === 'Off' && cString(ex, ex.pe_table_name(9, 0)) === '', 'table name edge cases');
  check(ex.pe_play(eng.e) === 0 && ex.pe_is_playing(eng.e) === 1, 'pe_play sets is_playing immediately');
  renderInto(ex, eng, Q, null, 0);
  check(ex.pe_get_frames_rendered(eng.e) === 128n, 'frames rendered (int64 -> BigInt)');
  check(ex.pe_get_current_step(eng.e) === 0, 'step 0 after first quantum');
  // Input path: thru + meter + capture of the input.
  const inPtr = ex.malloc(Q * 2 * 4);
  const inView = new Float32Array(ex.memory.buffer, inPtr, Q * 2);
  for (let i = 0; i < Q; i++) inView[2 * i] = inView[2 * i + 1] = 0.5 * Math.sin(2 * Math.PI * 1000 * i / SR);
  ex.pe_stop(eng.e);
  for (let p = 0; p < 16; p++) ex.pe_set_part_param(eng.e, p, P.MUTE, 1);
  ex.pe_set_global_param(eng.e, G.AUDIO_IN_THRU, 1);
  check(ex.pe_capture_start(eng.e, 0, 2, Q * 4) === 0, 'capture start');
  for (let k = 0; k < 8; k++) renderInto(ex, eng, Q, null, 0, inPtr);
  check(Math.abs(ex.pe_get_input_level(eng.e) - 0.5) < 0.01, `input meter ${ex.pe_get_input_level(eng.e)}`);
  check(ex.pe_get_capture_state(eng.e) === 2 && ex.pe_get_capture_frames(eng.e) === Q * 4, 'capture done');
  const capPtr = ex.malloc(Q * 4 * 2 * 4);
  check(ex.pe_capture_read(eng.e, capPtr, Q * 4) === Q * 4, 'capture read');
  const cap = new Float32Array(ex.memory.buffer, capPtr, Q * 8);
  const inNow = new Float32Array(ex.memory.buffer, inPtr, Q * 2);
  check(cap[2 * 10] === inNow[2 * 10] && cap[2 * (Q + 10) + 1] === inNow[2 * 10 + 1], 'captured input equals input');
  const outView = new Float32Array(ex.memory.buffer, eng.ptr, Q * 2);
  let pk = 0;
  for (const v of outView) pk = Math.max(pk, Math.abs(v));
  check(pk > 0.3 && pk <= 1, `audio-in thru audible (${pk.toFixed(3)})`);
  ex.pe_destroy(eng.e);
  ex.free(eng.ptr);
}

// ---- 2. v2 demo vs native -----------------------------------------------------
{
  const ex = instantiate(module, makeWasiImports);
  const eng = newEngine(ex);
  const script = demoScript();
  const total = script.reduce((s, seg) => s + seg.frames, 0);
  const out = new Float32Array(total * 2);
  let pos = 0;
  let renderMs = 0;
  for (const seg of script) {
    for (const c of seg.cmds) check(callExport(ex, eng.e, c) === 0, `command ${c[0]} ok`);
    const t0 = performance.now();
    renderInto(ex, eng, seg.frames, out, pos * 2);
    renderMs += performance.now() - t0;
    pos += seg.frames;
  }
  let finite = true, peak = 0;
  for (const s of out) {
    if (!Number.isFinite(s)) finite = false;
    peak = Math.max(peak, Math.abs(s));
  }
  check(finite, 'demo output finite');
  check(peak <= 1.0 && peak > 0.3, `demo peak bounded and audible (${peak.toFixed(3)})`);
  const secs = total / SR;
  console.log(`demo: ${secs.toFixed(2)} s rendered in ${renderMs.toFixed(1)} ms -> realtime factor ` +
    `${(secs * 1000 / renderMs).toFixed(0)}x`);
  writeWav16(path.join(OUT_DIR, 'web_demo_v2.wav'), out, 2, SR);
  console.log(`wrote ${path.join(OUT_DIR, 'web_demo_v2.wav')}`);

  // Native reference.
  let refPath = process.argv[2];
  if (!refPath) {
    const bin = path.join(HERE, '../native_test/build/render_demo');
    if (fs.existsSync(bin)) {
      const dir = path.join(OUT_DIR, 'native');
      fs.mkdirSync(dir, { recursive: true });
      execFileSync(bin, [dir, 'demo-only'], { stdio: 'ignore' });
      refPath = path.join(dir, 'demo_v2.wav');
    } else {
      refPath = path.join(NATIVE_OUT, 'demo_v2.wav');
    }
  }
  const ref = readWav16(refPath);
  check(ref.sampleRate === SR && ref.channels === 2, 'native reference format');
  check(ref.data.length === out.length, `same length as native (${ref.data.length} vs ${out.length})`);
  // Compare the 16-bit-quantized web render (what the WAV contains).
  const q16 = out.map((s) => Math.round(Math.max(-1, Math.min(1, s)) * 32767) / 32767);
  const bounds = [];
  let b = 0;
  for (const seg of script) { bounds.push([b, b + seg.frames]); b += seg.frames; }
  let maxDiff = 0;
  const rows = [];
  bounds.forEach(([from, to], i) => {
    const w = rmsDb(q16, from * 2, to * 2);
    const n = rmsDb(ref.data, from * 2, to * 2);
    maxDiff = Math.max(maxDiff, Math.abs(w - n));
    rows.push(`${i}:${w.toFixed(2)}/${n.toFixed(2)}`);
    check(Math.abs(w - n) <= 0.5, `segment ${i} RMS web ${w.toFixed(2)} dB vs native ${n.toFixed(2)} dB`);
  });
  let num = 0, dw = 0, dn = 0, maxAbs = 0;
  for (let i = 0; i < out.length; i++) {
    num += q16[i] * ref.data[i]; dw += q16[i] * q16[i]; dn += ref.data[i] * ref.data[i];
    maxAbs = Math.max(maxAbs, Math.abs(q16[i] - ref.data[i]));
  }
  const corr = num / Math.sqrt(dw * dn);
  console.log(`per-segment RMS dB web/native: ${rows.join('  ')}`);
  console.log(`max |RMS diff| ${maxDiff.toFixed(3)} dB, sample correlation ${corr.toFixed(5)}, ` +
    `max |sample diff| ${maxAbs.toFixed(4)}`);
  check(corr > 0.999, `web/native correlation ${corr.toFixed(5)} > 0.999`);
  check(maxAbs < 0.05, `max sample difference ${maxAbs.toFixed(4)} < 0.05`);
  ex.pe_destroy(eng.e);
}

// ---- 2b. v3 demo (classic style) vs native --------------------------------------
{
  const scriptPath = path.join(HERE, '../native_test/out/demo_v3_script.json');
  const wavPath = path.join(HERE, '../native_test/out/demo_v3.wav');
  if (!fs.existsSync(scriptPath) || !fs.existsSync(wavPath)) {
    console.log('  [skip] v3 demo: run native_test/build*/render_demo_v3 first');
  } else {
    const script = JSON.parse(fs.readFileSync(scriptPath, 'utf8'));
    const ex = instantiate(module, makeWasiImports);
    const eng = newEngine(ex, script.sampleRate);
    const evPtr = ex.malloc(24 * 64);
    const total = script.segments.reduce((a, seg) => a + seg.frames, 0);
    const out = new Float32Array(total * 2);
    let pos = 0, bad = 0, notes = 0;
    const t0 = performance.now();
    for (const seg of script.segments) {
      for (const c of seg.cmds) {
        const args = c.slice(1).map((v) => (v === 'NaN' ? NaN : v));
        const r = ex[c[0]](eng.e, ...args);
        if (c[0] !== 'pe_rom_generate' && r !== 0) bad++;
      }
      for (let done = 0; done < seg.frames; done += Q) {
        const n = Math.min(Q, seg.frames - done);
        ex.pe_render(eng.e, 0, eng.ptr, n);
        out.set(new Float32Array(ex.memory.buffer, eng.ptr, n * 2), (pos + done) * 2);
        let k;
        while ((k = ex.pe_poll_events(eng.e, evPtr, 64)) > 0) {
          const dv = new DataView(ex.memory.buffer, evPtr, k * 24);
          for (let i = 0; i < k; i++) notes += dv.getUint8(i * 24 + 12) === 0 ? 1 : 0;
        }
      }
      pos += seg.frames;
    }
    const ms = performance.now() - t0;
    check(bad === 0, `v3 demo commands ok (${bad} failed)`);
    const ref = fs.readFileSync(wavPath);
    const pcm = new Int16Array(ref.buffer, ref.byteOffset + 44, (ref.length - 44) / 2);
    let maxDiff = 0;
    for (let i = 0; i < pcm.length && i < out.length; i++) {
      const q = Math.max(-32768, Math.min(32767, Math.round(out[i] * 32767)));
      maxDiff = Math.max(maxDiff, Math.abs(q - pcm[i]));
    }
    check(pcm.length === out.length, `v3 demo length (${pcm.length} vs ${out.length})`);
    check(maxDiff <= 1, `v3 demo wasm == native (max 16-bit diff ${maxDiff})`);
    check(notes > 100, `v3 demo FIFO note events (${notes})`);
    console.log(`v3 demo: ${(total / script.sampleRate).toFixed(2)} s in ${ms.toFixed(0)} ms, max diff ${maxDiff} LSB, ${notes} note-ons`);
    writeWav16(path.join(OUT_DIR, 'web_demo_v3.wav'), out, 2, script.sampleRate);
    ex.free(evPtr);
    ex.pe_destroy(eng.e);
  }
}

// ---- 3 + 4. Worst-case CPU and denormals --------------------------------------
function timeWindow(ex, eng, seconds) {
  const t0 = performance.now();
  renderInto(ex, eng, Math.round(seconds * SR), null, 0);
  return performance.now() - t0;
}

/**
 * Counts linear-memory words holding a subnormal float bit pattern that were
 * not there at `baseline` (snapshot taken after programming). Integers share
 * that bit pattern, so ring-buffer indices (advancing by exactly Q per
 * quantum) are skipped and the remaining count is only compared over time:
 * with working guards it stays flat; without them it grows by thousands once
 * reverb/delay/filter state decays into the subnormal range (subnormals often
 * get *stuck*, e.g. x += (0 - x) * c rounds back to x, so they never reach 0).
 */
function countSubnormalWords(ex, eng, baseline) {
  const a = new Uint32Array(ex.memory.buffer).slice();
  ex.pe_render(eng.e, 0, eng.ptr, Q);
  const b = new Uint32Array(ex.memory.buffer).slice();
  ex.pe_render(eng.e, 0, eng.ptr, Q);
  const c = new Uint32Array(ex.memory.buffer);
  let n = 0;
  for (let i = 0; i < c.length; i++) {
    const x = c[i];
    if (x === 0 || x === 0x80000000 || (x & 0x7f800000) !== 0) continue;  // not subnormal
    if (i < baseline.length && x === baseline[i]) continue;              // static int
    if (b[i] - a[i] === Q || x - b[i] === Q) continue;                  // index-like
    // Static ints / counters (e.g. idle-skip bookkeeping of a skipped FX slot):
    // a decaying subnormal float changes every quantum.
    if ((x === b[i] && b[i] === a[i]) || (x - b[i] === 1 && b[i] - a[i] === 1)) continue;
    n++;
  }
  return n;
}

function peakOfNextQuanta(ex, eng, quanta) {
  let peak = 0, nonZero = 0;
  for (let i = 0; i < quanta; i++) {
    ex.pe_render(eng.e, 0, eng.ptr, Q);
    const v = new Float32Array(ex.memory.buffer, eng.ptr, Q * 2);
    for (const s of v) { peak = Math.max(peak, Math.abs(s)); if (s !== 0) nonZero++; }
  }
  return { peak, nonZero };
}

{
  const ex = instantiate(module, makeWasiImports);
  // Idle baseline (fresh engine, nothing sounding).
  const idle = newEngine(ex);
  timeWindow(ex, idle, 1);  // warm-up (JIT tier-up)
  const idleMs = timeWindow(ex, idle, 2);

  const eng = newEngine(ex);
  benchProgram(ex, eng.e);
  renderInto(ex, eng, Q, null, 0);  // apply the commands
  const baseline = new Uint32Array(ex.memory.buffer).slice();
  ex.pe_play(eng.e);
  timeWindow(ex, eng, 2);  // warm-up
  const busyMs = timeWindow(ex, eng, 20);
  const rtf = 20000 / busyMs;
  console.log(`worst case (16 parts, poly chords, IFX x16, reverb, 128-frame quanta): realtime factor ${rtf.toFixed(1)}x ` +
    `(${(100 / rtf).toFixed(2)}% of one core); idle ${(2000 / idleMs).toFixed(0)}x`);

  {
    const e3 = newEngine(ex);
    benchProgram(ex, e3.e);
    const reverb3 = tableNames(ex, 4).findIndex((n) => n.includes('Reverb'));
    for (let sl = 0; sl < 3; sl++) { ex.pe_set_fx_param(e3.e, sl, 0, reverb3); ex.pe_set_fx_param(e3.e, sl, 3, 1); }
    ex.pe_set_global_param(e3.e, 22, 3);    // FX_CHAIN 1->2->3
    ex.pe_set_global_param(e3.e, 27, 1);    // TUBE_ON
    ex.pe_set_global_param(e3.e, 28, 0.8);  // TUBE_GAIN
    ex.pe_set_global_param(e3.e, G.BPM, 300);
    ex.pe_set_global_param(e3.e, 21, 4);    // ROLL_TYPE
    for (let p = 0; p < 16; p++) {
      ex.pe_set_part_param(e3.e, p, 34, p % 3);       // FX_SELECT
      if (p < 8) ex.pe_set_part_param(e3.e, p, 31, 1); // ROLL
    }
    renderInto(ex, e3, Q, null, 0);
    ex.pe_play(e3.e);
    timeWindow(ex, e3, 2);
    const ms3 = timeWindow(ex, e3, 20);
    const rtf3 = 20000 / ms3;
    console.log(`v3 worst case (+3 reverb slots chained, tube, roll 4 @300 BPM): realtime factor ${rtf3.toFixed(1)}x`);
    check(rtf3 > 3, `v3 worst case realtime factor ${rtf3.toFixed(1)}`);
    ex.pe_destroy(e3.e);
  }  check(rtf > 5, `worst-case realtime factor ${rtf.toFixed(1)} > 5 (target 10)`);

  // Stop (voices release) and let every tail decay for 60 s in 2-s windows.
  // Exponential decays reach the subnormal range eventually; wasm has no
  // FTZ/DAZ, so the engine's software guards must flush them first.
  ex.pe_stop(eng.e);
  const subAtStop = countSubnormalWords(ex, eng, baseline);
  const windows = [];
  for (let i = 0; i < 30; i++) windows.push(timeWindow(ex, eng, 2));
  const late = Math.max(...windows.slice(-10));
  console.log(`tail windows (ms per 2 s): ${windows.map((w) => w.toFixed(1)).join(' ')}`);
  console.log(`idle ${idleMs.toFixed(1)} ms/2 s, busy ${(busyMs / 10).toFixed(1)} ms/2 s, ` +
    `late tail max ${late.toFixed(1)} ms/2 s`);
  // Timing is noisy on shared machines; a denormal stall is 10-100x, so only
  // require the late tail to stay below the full-load cost.
  check(late < busyMs / 10, `late tail (${late.toFixed(1)} ms) cheaper than full load (${(busyMs / 10).toFixed(1)} ms)`);
  // Deterministic check: no subnormal values accumulated in engine state.
  const subLate = countSubnormalWords(ex, eng, baseline);
  console.log(`subnormal-pattern words: ${subAtStop} at stop, ${subLate} after 60 s of tails`);
  check(subLate - subAtStop <= 16, `no subnormals accumulated during tails (${subAtStop} -> ${subLate})`);
  const { peak, nonZero } = peakOfNextQuanta(ex, eng, 100);
  check(peak === 0 && nonZero === 0, `tail decayed to exact silence (peak ${peak}, ${nonZero} non-zero samples)`);

  // Delay feedback tail (max feedback) must also end in silence.
  const d = newEngine(ex);
  ex.pe_set_global_param(d.e, G.MFX_ON, 1);
  ex.pe_set_global_param(d.e, G.MFX_Y, 1.0);  // max feedback
  ex.pe_set_part_param(d.e, 0, P.MFX_SEND, 1);
  renderInto(ex, d, Q, null, 0);
  const dBase = new Uint32Array(ex.memory.buffer).slice();
  const dSub0 = countSubnormalWords(ex, d, dBase);
  ex.pe_note_on(d.e, 0, 60, 1.0);
  const dWindows = [];
  for (let i = 0; i < 40; i++) dWindows.push(timeWindow(ex, d, 2));
  const dLate = Math.max(...dWindows.slice(-10));
  check(dLate < busyMs / 10, `delay tail windows stay cheap (late ${dLate.toFixed(1)} ms)`);
  const dSub = countSubnormalWords(ex, d, dBase);
  check(dSub - dSub0 <= 16, `no subnormals accumulated in delay tail (${dSub0} -> ${dSub})`);
  const dTail = peakOfNextQuanta(ex, d, 100);
  console.log(`delay tail after 80 s: peak ${dTail.peak}`);
  check(dTail.peak < 1e-6, `delay tail decayed (peak ${dTail.peak})`);
}

finish('test_wasm');
