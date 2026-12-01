#!/usr/bin/env python3
"""Numerical "listen proxy" for rendered WAVs (needs numpy).

usage: analyze_wav.py demo.wav [voices_dir] [--bpm 120]
Prints peak/clipping/DC, RMS per bar, band energy distribution, and a click
detector (isolated spikes in the 2nd difference relative to local activity).
"""
import sys
import wave
from pathlib import Path

import numpy as np

BANDS = [(20, 60), (60, 150), (150, 500), (500, 2000), (2000, 8000), (8000, 20000)]


def load(path):
    with wave.open(str(path), "rb") as w:
        sr, ch, n = w.getframerate(), w.getnchannels(), w.getnframes()
        data = np.frombuffer(w.readframes(n), dtype="<i2").astype(np.float64) / 32768.0
    return sr, data.reshape(-1, ch)


def db(x):
    return 20 * np.log10(max(x, 1e-12))


def band_energy(mono, sr):
    spec = np.abs(np.fft.rfft(mono * np.hanning(len(mono)))) ** 2
    freqs = np.fft.rfftfreq(len(mono), 1 / sr)
    total = spec[(freqs >= 20) & (freqs <= 20000)].sum() + 1e-30
    return [(lo, hi, spec[(freqs >= lo) & (freqs < hi)].sum() / total) for lo, hi in BANDS], \
        float((spec * freqs).sum() / (spec.sum() + 1e-30))


def _biquad(x, b, a):
    y = np.empty_like(x)
    z1 = z2 = 0.0
    b0, b1, b2 = b
    a1, a2 = a[1], a[2]
    for i, v in enumerate(x):
        o = b0 * v + z1
        z1 = b1 * v - a1 * o + z2
        z2 = b2 * v - a2 * o
        y[i] = o
    return y


def lufs(x, sr):
    """BS.1770-4 integrated loudness (48 kHz K-weighting coefficients)."""
    if sr != 48000:
        return float("nan")
    e = np.zeros(len(x))
    for c in range(x.shape[1]):
        y = _biquad(x[:, c], (1.53512485958697, -2.69169618940638, 1.19839281085285),
                    (1.0, -1.69065929318241, 0.73248077421585))
        y = _biquad(y, (1.0, -2.0, 1.0), (1.0, -1.99004745483398, 0.99007225036621))
        e += y * y
    blk, hop = int(0.4 * sr), int(0.1 * sr)
    c = np.concatenate([[0.0], np.cumsum(e)])
    ms = np.array([(c[a + blk] - c[a]) / blk for a in range(0, len(e) - blk + 1, hop)])
    lu = -0.691 + 10 * np.log10(ms + 1e-20)
    ms = ms[lu > -70]
    if len(ms) == 0:
        return -70.0
    rel = -0.691 + 10 * np.log10(ms.mean()) - 10
    ms = ms[-0.691 + 10 * np.log10(ms) > rel]
    return float(-0.691 + 10 * np.log10(ms.mean()))


def clicks(mono, sr, ratio=12.0):
    """Frames where |2nd diff| exceeds `ratio` x the local (5 ms) RMS of the
    2nd diff *and* the signal was quiet before (an isolated discontinuity)."""
    d2 = np.abs(np.diff(mono, 2))
    win = max(1, int(0.005 * sr))
    local = np.sqrt(np.convolve(d2 ** 2, np.ones(win) / win, mode="same")) + 1e-9
    cand = np.where((d2 > ratio * local) & (d2 > 0.02))[0]
    return cand


def analyze_demo(path, bpm):
    sr, x = load(path)
    mono = x.mean(axis=1)
    print(f"== {path}  ({len(x)/sr:.2f} s, {sr} Hz, {x.shape[1]} ch)")
    peak = np.abs(x).max()
    clipped = int((np.abs(x) >= 0.999).sum())
    print(f"peak {peak:.3f} ({db(peak):.2f} dBFS), samples >= 0.999: {clipped}")
    print(f"DC offset L {x[:,0].mean():+.6f} R {x[:,1].mean():+.6f}")
    rms = np.sqrt((x ** 2).mean())
    print(f"RMS {rms:.4f} ({db(rms):.1f} dBFS), crest factor {db(peak) - db(rms):.1f} dB")
    print(f"integrated loudness {lufs(x, sr):.1f} LUFS")
    corr = np.corrcoef(x[:, 0], x[:, 1])[0, 1]
    print(f"L/R correlation {corr:.3f}")
    bar = int(sr * 60 / bpm * 4)
    print("bar  RMS(dBFS)  peak   low<150Hz  centroid")
    for b in range(int(np.ceil(len(x) / bar))):
        seg = mono[b * bar:(b + 1) * bar]
        if len(seg) < sr // 10:
            continue
        bands, centroid = band_energy(seg, sr)
        low = bands[0][2] + bands[1][2]
        print(f"{b+1:3d}  {db(np.sqrt((seg**2).mean())):8.1f}  {np.abs(seg).max():.3f}  {low*100:6.1f}%   {centroid:7.0f} Hz")
    bands, centroid = band_energy(mono, sr)
    print("band energy: " + "  ".join(f"{lo}-{hi}Hz {e*100:.1f}%" for lo, hi, e in bands))
    c = clicks(mono, sr)
    print(f"isolated-discontinuity candidates: {len(c)}" + (f" at s {np.round(c[:10]/sr, 3)}" if len(c) else ""))


def analyze_voices(d):
    print(f"== voices in {d}")
    print(f"{'voice':14s} peak   rms(0-0.3s)  <150Hz   centroid  tail(last .5s)  clicks")
    for p in sorted(Path(d).glob("*.wav")):
        sr, x = load(p)
        mono = x.mean(axis=1)
        head = mono[: int(0.3 * sr)]
        bands, centroid = band_energy(head, sr)
        low = bands[0][2] + bands[1][2]
        tail = np.abs(mono[-sr // 2:]).max()
        c = clicks(mono, sr)
        print(f"{p.stem:14s} {np.abs(mono).max():.3f}  {np.sqrt((head**2).mean()):.4f}       "
              f"{low*100:5.1f}%   {centroid:6.0f} Hz  {db(tail):7.1f} dB     {len(c)}")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    bpm = 120.0
    if "--bpm" in sys.argv:
        bpm = float(sys.argv[sys.argv.index("--bpm") + 1])
    analyze_demo(args[0] if args else "out/demo.wav", bpm)
    analyze_voices(args[1] if len(args) > 1 else "out/voices")
