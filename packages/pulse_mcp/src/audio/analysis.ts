// Offline audio analysis (pure TypeScript) so agents can "hear" a render:
// peak, 4x-oversampled true peak, RMS per bar, integrated loudness (BS.1770
// K-weighting, 400 ms blocks, absolute -70 LUFS + relative -10 LU gating),
// clipping, spectral balance (low < 250 Hz, mid, high > 4 kHz), spectral
// centroid, onsets (spectral flux), stereo width / correlation, DC offset.

export interface AnalysisOptions {
  sampleRate: number;
  /** frames per bar (to report RMS per bar), optional */
  barFrames?: number;
  /** frames per step (to quantise onsets to steps), optional */
  stepFrames?: number;
  /** analyse only the first N frames (e.g. without the release tail) for onsets/bars */
  loopFrames?: number;
}

export interface AnalysisResult {
  durationSec: number;
  peakDbfs: number;
  truePeakDbfs: number;
  rmsDbfs: number;
  loudnessLufs: number;
  crestDb: number;
  clippedSamples: number;
  dcOffset: number;
  rmsPerBarDbfs: number[];
  spectrum: { lowPct: number; midPct: number; highPct: number; centroidHz: number; bandsDb: { band: string; db: number }[] };
  onsets: { count: number; perSecond: number; times: number[]; steps?: number[] };
  stereo: { correlation: number; width: number; balanceDb: number };
  silent: boolean;
}

const db = (x: number) => (x <= 1e-10 ? -200 : 20 * Math.log10(x));
const r1 = (x: number) => Math.round(x * 10) / 10;
const r2 = (x: number) => Math.round(x * 100) / 100;

// ---- FFT (radix-2, in place) -------------------------------------------------
export function fft(re: Float64Array, im: Float64Array): void {
  const n = re.length;
  for (let i = 1, j = 0; i < n; i++) {
    let bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) { [re[i], re[j]] = [re[j], re[i]]; [im[i], im[j]] = [im[j], im[i]]; }
  }
  for (let len = 2; len <= n; len <<= 1) {
    const ang = (-2 * Math.PI) / len;
    const wr = Math.cos(ang), wi = Math.sin(ang);
    for (let i = 0; i < n; i += len) {
      let cr = 1, ci = 0;
      for (let k = 0; k < len / 2; k++) {
        const a = i + k, b = a + len / 2;
        const tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr;
        re[b] = re[a] - tr; im[b] = im[a] - ti; re[a] += tr; im[a] += ti;
        const nr = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = nr;
      }
    }
  }
}

// ---- biquad (RBJ / BS.1770 coefficients) -------------------------------------
interface Biquad { b0: number; b1: number; b2: number; a1: number; a2: number }
function kWeighting(sr: number): [Biquad, Biquad] {
  // BS.1770-4 stage 1 (high shelf) and stage 2 (RLB high-pass), recomputed for sr.
  let f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196;
  let K = Math.tan((Math.PI * f0) / sr);
  const Vh = Math.pow(10, G / 20), Vb = Math.pow(Vh, 0.4996667741545416);
  let a0 = 1 + K / Q + K * K;
  const s1: Biquad = { b0: (Vh + (Vb * K) / Q + K * K) / a0, b1: (2 * (K * K - Vh)) / a0, b2: (Vh - (Vb * K) / Q + K * K) / a0, a1: (2 * (K * K - 1)) / a0, a2: (1 - K / Q + K * K) / a0 };
  f0 = 38.13547087602444; Q = 0.5003270373238773; K = Math.tan((Math.PI * f0) / sr);
  a0 = 1 + K / Q + K * K;
  const s2: Biquad = { b0: 1, b1: -2, b2: 1, a1: (2 * (K * K - 1)) / a0, a2: (1 - K / Q + K * K) / a0 };
  return [s1, s2];
}
function filt(x: Float64Array, f: Biquad): Float64Array {
  const y = new Float64Array(x.length);
  let x1 = 0, x2 = 0, y1 = 0, y2 = 0;
  for (let i = 0; i < x.length; i++) {
    const v = f.b0 * x[i] + f.b1 * x1 + f.b2 * x2 - f.a1 * y1 - f.a2 * y2;
    x2 = x1; x1 = x[i]; y2 = y1; y1 = v; y[i] = v;
  }
  return y;
}

/** Integrated loudness (LUFS) of stereo channels. */
export function integratedLoudness(L: Float64Array, R: Float64Array, sr: number): number {
  const [s1, s2] = kWeighting(sr);
  const kl = filt(filt(L, s1), s2), kr = filt(filt(R, s1), s2);
  const block = Math.round(0.4 * sr), hop = Math.round(0.1 * sr);
  const z: number[] = [];
  for (let s = 0; s + block <= kl.length; s += hop) {
    let sum = 0;
    for (let i = s; i < s + block; i++) sum += kl[i] * kl[i] + kr[i] * kr[i];
    z.push(sum / block);
  }
  if (!z.length) {
    let sum = 0;
    for (let i = 0; i < kl.length; i++) sum += kl[i] * kl[i] + kr[i] * kr[i];
    z.push(sum / Math.max(1, kl.length));
  }
  const lk = (p: number) => -0.691 + 10 * Math.log10(p + 1e-20);
  const abs = z.filter((p) => lk(p) > -70);
  if (!abs.length) return -200;
  const rel = lk(abs.reduce((a, b) => a + b, 0) / abs.length) - 10;
  const gated = abs.filter((p) => lk(p) > rel);
  return lk(gated.reduce((a, b) => a + b, 0) / gated.length);
}

/** True peak estimate via 4x windowed-sinc oversampling. */
export function truePeak(x: Float64Array): number {
  const taps = 8; // per side
  const os = 4;
  const kernel: number[][] = [];
  for (let ph = 1; ph < os; ph++) {
    const k: number[] = [];
    for (let t = -taps + 1; t <= taps; t++) {
      const d = t - ph / os;
      const sinc = Math.sin(Math.PI * d) / (Math.PI * d);
      const w = 0.5 + 0.5 * Math.cos((Math.PI * d) / taps);
      k.push(sinc * w);
    }
    kernel.push(k);
  }
  let peak = 0;
  for (let i = 0; i < x.length; i++) {
    const a = Math.abs(x[i]);
    if (a > peak) peak = a;
    if (a < peak * 0.5) continue; // inter-sample peaks only matter near peaks
    for (const k of kernel) {
      let s = 0;
      for (let t = 0; t < k.length; t++) {
        const idx = i + t - taps + 1;
        if (idx >= 0 && idx < x.length) s += x[idx] * k[t];
      }
      if (Math.abs(s) > peak) peak = Math.abs(s);
    }
  }
  return peak;
}

export function analyze(interleaved: Float32Array, o: AnalysisOptions): AnalysisResult {
  const sr = o.sampleRate;
  const n = interleaved.length >> 1;
  const L = new Float64Array(n), R = new Float64Array(n), M = new Float64Array(n);
  let peak = 0, clipped = 0, sumSq = 0, dc = 0, sLL = 0, sRR = 0, sLR = 0, sMM = 0, sSS = 0;
  for (let i = 0; i < n; i++) {
    const l = interleaved[2 * i], r = interleaved[2 * i + 1];
    L[i] = l; R[i] = r; M[i] = 0.5 * (l + r);
    const al = Math.abs(l), ar = Math.abs(r);
    if (al > peak) peak = al;
    if (ar > peak) peak = ar;
    if (al >= 0.999) clipped++;
    if (ar >= 0.999) clipped++;
    sumSq += l * l + r * r; dc += l + r;
    sLL += l * l; sRR += r * r; sLR += l * r;
    const m = 0.5 * (l + r), s = 0.5 * (l - r);
    sMM += m * m; sSS += s * s;
  }
  const rms = Math.sqrt(sumSq / Math.max(1, 2 * n));
  const silent = peak < 1e-5;
  const tp = Math.max(truePeak(L), truePeak(R));

  // bars
  const rmsPerBar: number[] = [];
  const loopN = Math.min(n, o.loopFrames ?? n);
  if (o.barFrames && o.barFrames > 0) {
    for (let s = 0; s + 1 < loopN; s += o.barFrames) {
      const e = Math.min(loopN, Math.round(s + o.barFrames));
      let q = 0;
      for (let i = Math.round(s); i < e; i++) q += L[i] * L[i] + R[i] * R[i];
      rmsPerBar.push(r1(db(Math.sqrt(q / Math.max(1, 2 * (e - Math.round(s)))))));
    }
  }

  // spectrum: averaged power spectrum (Hann, 4096, 50 % overlap) of the mid signal
  const N = 4096;
  const power = new Float64Array(N / 2);
  const win = new Float64Array(N).map((_, i) => 0.5 - 0.5 * Math.cos((2 * Math.PI * i) / (N - 1)));
  const re = new Float64Array(N), im = new Float64Array(N);
  let frames = 0;
  // onset detection via spectral flux on 1024 frames, hop 256
  const No = 1024, hopO = 256;
  for (let s = 0; s + N <= n; s += N / 2) {
    for (let i = 0; i < N; i++) { re[i] = M[s + i] * win[i]; im[i] = 0; }
    fft(re, im);
    for (let k = 0; k < N / 2; k++) power[k] += re[k] * re[k] + im[k] * im[k];
    frames++;
  }
  let low = 0, mid = 0, high = 0, wsum = 0, ptot = 0;
  const bandEdges = [20, 60, 120, 250, 500, 1000, 2000, 4000, 8000, 16000, 24000];
  const bands = new Array(bandEdges.length - 1).fill(0);
  for (let k = 1; k < N / 2; k++) {
    const f = (k * sr) / N;
    const p = power[k];
    if (f < 20) continue;
    ptot += p; wsum += p * f;
    if (f < 250) low += p; else if (f > 4000) high += p; else mid += p;
    for (let b = 0; b < bands.length; b++) if (f >= bandEdges[b] && f < bandEdges[b + 1]) bands[b] += p;
  }
  const tot = low + mid + high || 1;
  const norm = frames ? frames * N * N / 8 : 1;

  // onsets
  const winO = new Float64Array(No).map((_, i) => 0.5 - 0.5 * Math.cos((2 * Math.PI * i) / (No - 1)));
  const reO = new Float64Array(No), imO = new Float64Array(No);
  let prevMag: Float64Array = new Float64Array(No / 2);
  const flux: number[] = [];
  for (let s = 0; s + No <= loopN; s += hopO) {
    for (let i = 0; i < No; i++) { reO[i] = M[s + i] * winO[i]; imO[i] = 0; }
    fft(reO, imO);
    const mag = new Float64Array(No / 2);
    let f = 0;
    for (let k = 1; k < No / 2; k++) {
      mag[k] = Math.log1p(1000 * Math.sqrt(reO[k] * reO[k] + imO[k] * imO[k]));
      const d = mag[k] - prevMag[k]; if (d > 0) f += d;
    }
    flux.push(f);
    prevMag = mag;
  }
  const onsetTimes: number[] = [];
  const maxFlux = Math.max(1e-9, ...flux);
  const minGap = Math.max(1, Math.round((0.05 * sr) / hopO));
  let lastIdx = -1e9;
  for (let i = 0; i < flux.length - 1; i++) {
    const lo = Math.max(0, i - 8), hi = Math.min(flux.length, i + 8);
    let mean = 0;
    for (let j = lo; j < hi; j++) mean += flux[j];
    mean /= hi - lo;
    if (flux[i] > (i > 0 ? flux[i - 1] : 0) && flux[i] >= flux[i + 1] && flux[i] > mean * 1.5 && flux[i] > 0.1 * maxFlux && i - lastIdx >= minGap) {
      // the flux frame centre is ~ where energy rose; report frame start + No/4
      onsetTimes.push((i * hopO + No / 4) / sr);
      lastIdx = i;
    }
  }
  let steps: number[] | undefined;
  if (o.stepFrames) {
    steps = [...new Set(onsetTimes.map((t) => Math.round((t * sr - o.stepFrames! * 0.15) / o.stepFrames!)).map((s) => Math.max(0, s)))];
  }

  const corr = sLL > 0 && sRR > 0 ? sLR / Math.sqrt(sLL * sRR) : 1;
  const width = sMM > 0 ? Math.sqrt(sSS / sMM) : 0;
  return {
    durationSec: r2(n / sr),
    peakDbfs: r1(db(peak)),
    truePeakDbfs: r1(db(tp)),
    rmsDbfs: r1(db(rms)),
    loudnessLufs: silent ? -200 : r1(integratedLoudness(L, R, sr)),
    crestDb: r1(db(peak) - db(rms)),
    clippedSamples: clipped,
    dcOffset: Math.round((dc / Math.max(1, 2 * n)) * 1e5) / 1e5,
    rmsPerBarDbfs: rmsPerBar,
    spectrum: {
      lowPct: Math.round((100 * low) / tot), midPct: Math.round((100 * mid) / tot), highPct: Math.round((100 * high) / tot),
      centroidHz: ptot ? Math.round(wsum / ptot) : 0,
      bandsDb: bands.map((p, b) => ({ band: `${bandEdges[b]}-${bandEdges[b + 1]}Hz`, db: r1(10 * Math.log10(p / norm + 1e-20)) })),
    },
    onsets: { count: onsetTimes.length, perSecond: r2(onsetTimes.length / Math.max(1e-9, loopN / sr)), times: onsetTimes.map((t) => Math.round(t * 1000) / 1000), steps },
    stereo: { correlation: r2(corr), width: r2(width), balanceDb: r1(10 * Math.log10((sLL + 1e-20) / (sRR + 1e-20))) },
    silent,
  };
}

/** Concise human-readable verdict with actionable hints. */
export function summarize(a: AnalysisResult): string {
  if (a.silent) return 'SILENT: the render contains no audio. Check that parts have steps, are not muted, and levels are > 0.';
  const lines: string[] = [];
  lines.push(`Loudness ${a.loudnessLufs} LUFS, peak ${a.peakDbfs} dBFS (true peak ~${a.truePeakDbfs}), RMS ${a.rmsDbfs} dBFS, crest ${a.crestDb} dB.`);
  lines.push(`Spectrum: low ${a.spectrum.lowPct}% / mid ${a.spectrum.midPct}% / high ${a.spectrum.highPct}%, centroid ${a.spectrum.centroidHz} Hz.`);
  lines.push(`Onsets: ${a.onsets.count} (${a.onsets.perSecond}/s). Stereo: correlation ${a.stereo.correlation}, width ${a.stereo.width}.`);
  if (a.rmsPerBarDbfs.length > 1) lines.push(`RMS per bar: ${a.rmsPerBarDbfs.join(', ')} dBFS.`);
  const hints: string[] = [];
  if (a.clippedSamples > 0) hints.push(`${a.clippedSamples} samples at full scale -> lower part levels or pattern level.`);
  if (a.truePeakDbfs > -0.5) hints.push('true peak close to 0 dBFS -> leave ~1 dB headroom.');
  if (a.loudnessLufs < -24) hints.push('quiet mix (< -24 LUFS) -> raise levels of the main parts or the pattern level.');
  if (a.loudnessLufs > -7) hints.push('very loud/dense (> -7 LUFS) -> may sound squashed.');
  if (a.spectrum.lowPct > 75) hints.push('low end dominates -> lower bass/kick level or bass cutoff, shorten kick decay, or add mids/highs (chords, hats).');
  if (a.spectrum.highPct > 35) hints.push('bright/harsh top -> lower hats/noise, close filters.');
  if (a.spectrum.lowPct < 15) hints.push('thin low end -> add kick/bass or open the bass filter.');
  if (a.stereo.correlation < 0.2) hints.push('low stereo correlation -> mono compatibility risk.');
  if (a.stereo.width < 0.05) hints.push('practically mono -> pan hats/perc or use chorus/ping-pong delay for width.');
  if (Math.abs(a.dcOffset) > 0.01) hints.push('DC offset present.');
  if (hints.length) lines.push('Hints: ' + hints.join(' '));
  return lines.join('\n');
}

// ---- studio helpers (sections, stems, mix check) --------------------------------

/** Loudness, peak and low/mid/high balance of a frame range (interleaved stereo). */
export function rangeStats(interleaved: Float32Array, sr: number, start = 0, end = interleaved.length >> 1) {
  const s = Math.max(0, Math.min(start, interleaved.length >> 1)), e = Math.max(s, Math.min(end, interleaved.length >> 1));
  const n = e - s;
  const L = new Float64Array(n), R = new Float64Array(n), M = new Float64Array(n);
  let peak = 0;
  for (let i = 0; i < n; i++) {
    const l = interleaved[2 * (s + i)], r = interleaved[2 * (s + i) + 1];
    L[i] = l; R[i] = r; M[i] = 0.5 * (l + r);
    const a = Math.max(Math.abs(l), Math.abs(r));
    if (a > peak) peak = a;
  }
  const silent = peak < 1e-5;
  const lufs = silent ? -200 : integratedLoudness(L, R, sr);
  const N = 4096;
  const win = new Float64Array(N).map((_, i) => 0.5 - 0.5 * Math.cos((2 * Math.PI * i) / (N - 1)));
  const re = new Float64Array(N), im = new Float64Array(N);
  let low = 0, mid = 0, high = 0, sub = 0;
  for (let p = 0; p + N <= n; p += N) {
    for (let i = 0; i < N; i++) { re[i] = M[p + i] * win[i]; im[i] = 0; }
    fft(re, im);
    for (let k = 1; k < N / 2; k++) {
      const f = (k * sr) / N, pw = re[k] * re[k] + im[k] * im[k];
      if (f < 20) continue;
      if (f < 150) sub += pw;
      if (f < 250) low += pw; else if (f > 4000) high += pw; else mid += pw;
    }
  }
  const tot = low + mid + high || 1;
  return {
    lufs: r1(lufs), peakDbfs: r1(db(peak)), silent,
    lowPct: Math.round((100 * low) / tot), midPct: Math.round((100 * mid) / tot), highPct: Math.round((100 * high) / tot), subPct: Math.round((100 * sub) / tot),
  };
}

/** RMS (dBFS) per block of the mid signal low-passed at `cutoffHz` (2x 2nd-order Butterworth). */
export function lowBandBlocksDb(interleaved: Float32Array, sr: number, cutoffHz = 150, blockSec = 0.02): number[] {
  const n = interleaved.length >> 1;
  const w = Math.tan((Math.PI * cutoffHz) / sr), q = Math.SQRT1_2;
  const a0 = 1 + w / q + w * w;
  const f: Biquad = { b0: (w * w) / a0, b1: (2 * w * w) / a0, b2: (w * w) / a0, a1: (2 * (w * w - 1)) / a0, a2: (1 - w / q + w * w) / a0 };
  const m = new Float64Array(n);
  for (let i = 0; i < n; i++) m[i] = 0.5 * (interleaved[2 * i] + interleaved[2 * i + 1]);
  const y = filt(filt(m, f), f);
  const B = Math.max(1, Math.round(blockSec * sr));
  const out: number[] = [];
  for (let s = 0; s < n; s += B) {
    let q2 = 0;
    const e = Math.min(n, s + B);
    for (let i = s; i < e; i++) q2 += y[i] * y[i];
    out.push(db(Math.sqrt(q2 / Math.max(1, e - s))));
  }
  return out;
}
