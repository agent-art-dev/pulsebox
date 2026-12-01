import { test } from 'node:test';
import assert from 'node:assert/strict';
import { analyze, integratedLoudness, truePeak, summarize } from '../src/audio/analysis.js';
import { encodeWav, decodeWav } from '../src/audio/wav.js';

const SR = 48000;
function stereo(n: number, f: (i: number) => [number, number]): Float32Array {
  const a = new Float32Array(n * 2);
  for (let i = 0; i < n; i++) { const [l, r] = f(i); a[2 * i] = l; a[2 * i + 1] = r; }
  return a;
}
const sine = (hz: number, amp: number) => (i: number): [number, number] => { const v = amp * Math.sin((2 * Math.PI * hz * i) / SR); return [v, v]; };

test('peak / RMS / crest of a sine', () => {
  const a = analyze(stereo(SR * 2, sine(1000, 0.5)), { sampleRate: SR });
  assert.ok(Math.abs(a.peakDbfs - -6.0) < 0.1, `peak ${a.peakDbfs}`);
  assert.ok(Math.abs(a.rmsDbfs - -9.0) < 0.1, `rms ${a.rmsDbfs}`);
  assert.ok(Math.abs(a.crestDb - 3.0) < 0.15);
  assert.equal(a.clippedSamples, 0);
  assert.equal(a.silent, false);
});

test('integrated loudness: 1 kHz stereo sine at -20 dBFS ≈ -20 LUFS (BS.1770)', () => {
  const x = stereo(SR * 3, sine(1000, 0.1));
  const L = new Float64Array(SR * 3), R = new Float64Array(SR * 3);
  for (let i = 0; i < L.length; i++) { L[i] = x[2 * i]; R[i] = x[2 * i + 1]; }
  const lufs = integratedLoudness(L, R, SR);
  assert.ok(Math.abs(lufs - -20) < 0.5, `lufs ${lufs}`);
  // gating: appending silence must not change the result
  const L2 = new Float64Array(L.length * 2); L2.set(L);
  const R2 = new Float64Array(R.length * 2); R2.set(R);
  assert.ok(Math.abs(integratedLoudness(L2, R2, SR) - lufs) < 0.3);
});

test('true peak detects inter-sample overs', () => {
  // fs/4 sine with 45° phase: samples at ±0.707·A, true peak A
  const n = 4800;
  const x = new Float64Array(n).map((_, i) => Math.sin((Math.PI / 2) * i + Math.PI / 4));
  let sp = 0; for (const v of x) sp = Math.max(sp, Math.abs(v));
  const tp = truePeak(x);
  assert.ok(sp < 0.72);
  assert.ok(tp > 0.95 && tp < 1.05, `tp ${tp}`);
});

test('spectral balance and centroid', () => {
  const lo = analyze(stereo(SR, sine(60, 0.5)), { sampleRate: SR });
  assert.ok(lo.spectrum.lowPct > 95, `low ${lo.spectrum.lowPct}`);
  const mid = analyze(stereo(SR, sine(1000, 0.5)), { sampleRate: SR });
  assert.ok(mid.spectrum.midPct > 95);
  assert.ok(Math.abs(mid.spectrum.centroidHz - 1000) < 60, `centroid ${mid.spectrum.centroidHz}`);
  const hi = analyze(stereo(SR, sine(8000, 0.5)), { sampleRate: SR });
  assert.ok(hi.spectrum.highPct > 95);
});

test('clipping, DC offset, silence', () => {
  const c = analyze(stereo(1000, (i) => [i % 10 === 0 ? 1 : 0.1, 0.1]), { sampleRate: SR });
  assert.equal(c.clippedSamples, 100);
  const d = analyze(stereo(SR, () => [0.2, 0.2]), { sampleRate: SR });
  assert.ok(Math.abs(d.dcOffset - 0.2) < 1e-3);
  const s = analyze(new Float32Array(SR * 2), { sampleRate: SR });
  assert.ok(s.silent);
  assert.match(summarize(s), /SILENT/);
});

test('stereo correlation / width', () => {
  const mono = analyze(stereo(SR, sine(440, 0.3)), { sampleRate: SR });
  assert.equal(mono.stereo.correlation, 1);
  assert.equal(mono.stereo.width, 0);
  const inv = analyze(stereo(SR, (i) => { const v = 0.3 * Math.sin((2 * Math.PI * 440 * i) / SR); return [v, -v]; }), { sampleRate: SR });
  assert.equal(inv.stereo.correlation, -1);
  const left = analyze(stereo(SR, (i) => [0.3 * Math.sin((2 * Math.PI * 440 * i) / SR), 0.03 * Math.sin((2 * Math.PI * 440 * i) / SR)]), { sampleRate: SR });
  assert.ok(left.stereo.balanceDb > 19 && left.stereo.balanceDb < 21);
});

test('onsets: clicks every 125 ms (16ths at 120 BPM) land on steps', () => {
  const stepFrames = SR * 0.125;
  const x = stereo(SR * 2, (i) => {
    const k = i % stepFrames;
    const env = k < 2400 ? Math.exp(-k / 300) : 0;
    const v = 0.5 * env * Math.sin((2 * Math.PI * 150 * k) / SR);
    return [v, v];
  });
  const a = analyze(x, { sampleRate: SR, stepFrames, barFrames: stepFrames * 16 });
  assert.equal(a.onsets.count, 16);
  assert.deepEqual(a.onsets.steps, Array.from({ length: 16 }, (_, i) => i));
  assert.equal(a.rmsPerBarDbfs.length, 1);
});

test('WAV encode/decode (pcm16 + float32)', () => {
  const x = stereo(100, (i) => [i / 100, -i / 100]);
  for (const fmt of ['pcm16', 'float32'] as const) {
    const b = encodeWav(x, 2, SR, fmt);
    assert.equal(b.toString('ascii', 0, 4), 'RIFF');
    const d = decodeWav(b);
    assert.equal(d.channels, 2); assert.equal(d.sampleRate, SR); assert.equal(d.data.length, 200);
    assert.ok(Math.abs(d.data[99] - x[99]) < (fmt === 'pcm16' ? 1e-4 : 1e-7));
  }
});
