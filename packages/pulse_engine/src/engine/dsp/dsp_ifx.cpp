// dsp_ifx.cpp — insert effect table. Edit (0..1) is smoothed per sample.
// Tempo-synced types free-run from the tempo (no transport phase in the
// contract); their phase restarts on reset().
//
// Mono fast path: parts are mono until the core pans them (after the IFX), so
// for channel-symmetric types only channel 0 is computed while the input is
// mono and both channel states are bit-identical (bit-exact, ~half the cost).
// Edit-derived parameters that need exp2/divisions are memoised on the
// smoothed edit value (bit-exact: recomputed whenever the value changes).
//
//  #  name              edit (0 .. 1)
//  0  Distortion        drive (+ darker tone)
//  1  Overdrive         drive + mid push
//  2  Fuzz              gain (5 .. 200), octave-up above 0.5
//  3  Bitcrusher        bit depth 16 .. 3 + rate reduction
//  4  Decimator         sample rate full .. 600 Hz
//  5  Compressor        threshold / ratio (+ make-up)
//  6  Punch             attack emphasis
//  7  EQ Tilt           dark (0) .. flat (0.5) .. bright (1), +-12 dB
//  8  Lo/Hi Cut         LP sweep (0 .. 0.5) / HP sweep (0.5 .. 1)
//  9  Chorus            depth + mix
// 10  Flanger           depth + feedback
// 11  Phaser            range + feedback
// 12  Ring Mod          carrier 40 Hz .. 2.5 kHz
// 13  Tremolo           rate 1/4, 1/8, 1/8T, 1/16, 1/32 (tempo)
// 14  Auto-Pan          rate as Tremolo
// 15  Stutter           slice 1/8 .. 1/64 (repeats each beat)
// 16  Talk Box          vowel a-e-i-o-u
// --- v2.1
// 17  Tape Saturation   drive (soft asymmetric clip, HF loss, low bump)
// 18  Exciter           amount of saturated highs (> 3.5 kHz) added
// 19  Transient Shaper  0 = soft attack / long sustain, 0.5 = neutral, 1 = hard attack / short sustain
// 20  Auto-Wah          sensitivity / sweep range (envelope follower)
// 21  Wah               LFO rate 1/1, 1/2, 1/4, 1/8, 1/16 (tempo)
// 22  Octaver           sub-octave level (> 0.75: dry fades, octave-up added)
// 23  Stereo Widener    0 = mono, 0.5 = unchanged, 1 = extra wide (mono-compatible)
// 24  Ducker            pump depth (quarter-note, tempo-synced)
// 25  Lo-Fi Vinyl       amount: wow/flutter, band limit, crackle + hiss
// 26  Reverse           slice 1/16, 1/8, 1/4, 1/2 note (max 0.5 s), plays the previous slice reversed
// 27  Granular Smear    smear amount (mix, grain size, scatter)
// 28  Gate              threshold -60 .. -10 dB (with hysteresis)
// 29  Hard Clip         drive (anti-aliased hard clipper)
// 30  Wavefolder        fold amount (anti-aliased sine folder)
// 31  Resonator         pitch C2 .. C6 in semitones (tuned comb)
#include "dsp_api.h"

#include <algorithm>
#include <cstring>

namespace pe {
namespace dsp {
namespace ifx_detail {

using namespace du;
using detail::IfxState;

enum IType : uint8_t {
  I_DIST, I_OD, I_FUZZ, I_CRUSH, I_DECIM, I_COMP, I_PUNCH, I_TILT, I_DJ, I_CHORUS, I_FLANGER,
  I_PHASER, I_RING, I_TREMOLO, I_AUTOPAN, I_STUTTER, I_VOWEL,
  I_TAPE, I_EXCITER, I_TRANSIENT, I_AUTOWAH, I_WAH, I_OCTAVER, I_WIDEN, I_DUCKER, I_VINYL,
  I_REVERSE, I_SMEAR, I_GATE, I_HARDCLIP, I_FOLD, I_RESONATOR
};

constexpr const char* kIfxNames[] = {
    "Distortion", "Overdrive", "Fuzz", "Bitcrusher", "Decimator", "Compressor", "Punch",
    "EQ Tilt", "Lo/Hi Cut", "Chorus", "Flanger", "Phaser", "Ring Mod", "Tremolo", "Auto-Pan",
    "Stutter", "Talk Box",
    // ---- v2.1 (append only)
    "Tape Saturation", "Exciter", "Transient Shaper", "Auto-Wah", "Wah", "Octaver",
    "Stereo Widener", "Ducker", "Lo-Fi Vinyl", "Reverse", "Granular Smear", "Gate",
    "Hard Clip", "Wavefolder", "Resonator"};
constexpr int kIfxCount = static_cast<int>(sizeof(kIfxNames) / sizeof(kIfxNames[0]));

constexpr float kOldBufSeconds = 0.30f;  // v2 buffer length (stutter slice cap)
constexpr float kBufSeconds = 1.05f;     // >= 2 reverse slices of 0.5 s
// tempo-synced divisions (fractions of a whole note)
constexpr float kRates[5] = {0.25f, 0.125f, 1.0f / 12.0f, 0.0625f, 0.03125f};
constexpr float kWahRates[5] = {1.0f, 0.5f, 0.25f, 0.125f, 0.0625f};
constexpr float kSlices[4] = {0.125f, 0.0625f, 0.03125f, 0.015625f};
constexpr float kRevSlices[4] = {0.0625f, 0.125f, 0.25f, 0.5f};
constexpr float kFormantsI[5][3] = {
    {730.f, 1090.f, 2440.f}, {530.f, 1840.f, 2480.f}, {270.f, 2290.f, 3010.f},
    {570.f, 840.f, 2410.f}, {300.f, 870.f, 2240.f}};

inline float readFrac(const std::vector<float>& b, int size, int w, float delay) noexcept {
  float rp = static_cast<float>(w) - delay;
  if (rp < 0.0f) rp += static_cast<float>(size);  // delay < size by construction
  if (rp < 0.0f) rp = 0.0f;
  int i0 = static_cast<int>(rp);
  // fraction BEFORE wrapping: rp can round up to exactly `size` (v2 bug: the
  // fraction then became ~size -> a single-sample spike)
  const float fr = rp - static_cast<float>(i0);
  if (i0 >= size) i0 -= size;
  const int i1 = (i0 + 1 >= size) ? 0 : i0 + 1;
  return b[static_cast<size_t>(i0)] + fr * (b[static_cast<size_t>(i1)] - b[static_cast<size_t>(i0)]);
}

inline int wrapI(int i, int size) noexcept {
  while (i < 0) i += size;
  while (i >= size) i -= size;
  return i;
}

/// Types whose processing is identical per channel (mono fast path).
inline bool monoCapable(int t) noexcept {
  switch (t) {
    case I_DIST: case I_OD: case I_FUZZ: case I_CRUSH: case I_DECIM: case I_COMP: case I_PUNCH:
    case I_TILT: case I_DJ: case I_RING: case I_TREMOLO: case I_VOWEL:
    case I_TAPE: case I_EXCITER: case I_TRANSIENT: case I_AUTOWAH: case I_WAH: case I_OCTAVER:
    case I_DUCKER: case I_GATE: case I_HARDCLIP: case I_FOLD:
      return true;
    default:
      return false;
  }
}

inline bool sameBits(const void* a, const void* b, size_t n) noexcept { return std::memcmp(a, b, n) == 0; }

bool statesEqual(const IfxState& s) noexcept {
  if (!sameBits(s.z[0], s.z[1], sizeof(s.z[0])) || !sameBits(s.aux[0], s.aux[1], sizeof(s.aux[0]))) return false;
  for (int k = 0; k < 4; ++k)
    if (!sameBits(&s.s[0][k].ic1, &s.s[1][k].ic1, sizeof(float)) || !sameBits(&s.s[0][k].ic2, &s.s[1][k].ic2, sizeof(float)))
      return false;
  return true;
}

void mirrorState(IfxState& s) noexcept {
  std::memcpy(s.z[1], s.z[0], sizeof(s.z[0]));
  std::memcpy(s.aux[1], s.aux[0], sizeof(s.aux[0]));
  for (int k = 0; k < 4; ++k) s.s[1][k] = s.s[0][k];
}

// ADAA helpers
inline float hardClipF1(float x) noexcept {  // antiderivative of clamp(x, -1, 1)
  const float a = std::fabs(x);
  return a <= 1.0f ? 0.5f * x * x : a - 0.5f;
}

template <int C>
void runIfx(IfxState& s, float** ch, int n) noexcept {
  const float sr = s.sr;
  const float inv = 1.0f / sr;

  switch (s.type) {
    case I_DIST: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if ((s.count++ & 15) == 0 && e != s.memoE) {  // control rate: drive, tone, gain
          s.memoE = e;
          const float drive = 1.0f + 40.0f * e * e;
          s.g[4] = drive;
          s.g[5] = lpAlpha(12000.0f - 6000.0f * e, sr);
          s.g[6] = 1.3f / (1.0f + 0.12f * drive);
        }
        const float drive = s.g[4], a = s.g[5], norm = s.g[6];
        const float bias = fastTanh(0.15f);
        for (int c = 0; c < C; ++c) {
          float x = ch[c][i];
          x = fastTanh(drive * x + 0.15f) - bias;  // asymmetric (even harmonics)
          s.z[c][0] = flush(s.z[c][0] + (x - s.z[c][0]) * a);
          const float y = s.z[c][0] - s.z[c][1] + 0.995f * s.z[c][2];  // DC block
          s.z[c][1] = s.z[c][0];
          s.z[c][2] = flush(y);
          ch[c][i] = y * norm;
        }
      }
      break;
    }
    case I_OD: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float drive = 1.0f + 11.0f * e;
        if ((s.count++ & 15) == 0 && s.memoE < 0.0f) {  // constant: set once (same values as v2)
          s.memoE = 0.0f;
          s.s[0][0].set(900.0f, sr, 1.2f);
          s.s[1][0].set(900.0f, sr, 1.2f);
        }
        const float norm = 1.0f / (1.0f + 0.12f * drive);
        for (int c = 0; c < C; ++c) {
          float x = ch[c][i];
          s.s[c][0].tick(x);
          x = (x + 0.6f * e * s.s[c][0].bp) * drive;  // mid push
          x = x / (1.0f + std::fabs(x));              // soft clip
          s.z[c][0] = flush(s.z[c][0] + (x - s.z[c][0]) * 0.5f);
          ch[c][i] = s.z[c][0] * norm * 1.1f;
        }
      }
      break;
    }
    case I_FUZZ: {
      const float a = lpAlpha(5500.0f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          s.memo[0] = 5.0f * std::exp2(e * 5.3f);  // 5 .. 200
        }
        const float gain = s.memo[0];
        const float oct = clampf((e - 0.5f) * 2.0f, 0.0f, 1.0f);
        for (int c = 0; c < C; ++c) {
          float x = fastTanh(gain * ch[c][i]);
          x = clampf(1.4f * x, -0.8f, 0.8f);
          x = lerp(x, std::fabs(x) * 1.6f, 0.6f * oct);  // octave-up rectification (DC removed below)
          s.z[c][0] = flush(s.z[c][0] + (x - s.z[c][0]) * a);
          const float y = s.z[c][0] - s.z[c][1] + 0.995f * s.z[c][2];
          s.z[c][1] = s.z[c][0];
          s.z[c][2] = flush(y);
          ch[c][i] = 0.4f * y;
        }
      }
      break;
    }
    case I_CRUSH: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          s.memo[0] = std::exp2(15.0f - 13.0f * e) * 0.5f;  // 16 bit .. 3 bit
          s.memo[1] = 1.0f / (1.0f + 7.0f * e * e);
        }
        const float levels = s.memo[0];
        const float rate = s.memo[1];
        s.g[1] += rate;
        const bool take = s.g[1] >= 1.0f;
        if (take) s.g[1] -= 1.0f;
        for (int c = 0; c < C; ++c) {
          if (take) s.z[c][0] = std::floor(clampf(ch[c][i], -1.0f, 1.0f) * levels + 0.5f) / levels;
          ch[c][i] = s.z[c][0];
        }
      }
      break;
    }
    case I_DECIM: {
      const float span = std::log2(maxf(sr / 600.0f, 1.0f));
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          s.memo[0] = std::exp2(-e * span);  // sr .. 600 Hz
        }
        s.g[1] += s.memo[0];
        const bool take = s.g[1] >= 1.0f;
        if (take) s.g[1] -= std::floor(s.g[1]);
        for (int c = 0; c < C; ++c) {
          if (take) s.z[c][0] = ch[c][i];
          ch[c][i] = s.z[c][0];
        }
      }
      break;
    }
    case I_COMP: {
      const float att = 1.0f - tau(0.004f, sr), rel = 1.0f - tau(0.12f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float peak = C == 2 ? maxf(std::fabs(ch[0][i]), std::fabs(ch[C - 1][i])) : std::fabs(ch[0][i]);
        s.g[2] = flush(s.g[2] + (peak - s.g[2]) * (peak > s.g[2] ? att : rel));
        if ((s.count++ & 15) == 0) {
          const float thrDb = -4.0f - 32.0f * e;
          const float ratio = 2.0f + 6.0f * e;
          const float lev = 6.02059991f * fastLog2(maxf(s.g[2], 1.0e-6f));  // 20 log10
          const float over = maxf(lev - thrDb, 0.0f);
          const float grDb = over * (1.0f - 1.0f / ratio);
          const float makeup = -thrDb * (1.0f - 1.0f / ratio) * 0.5f;
          s.g[3] = fastExp2((makeup - grDb) * 0.166096405f);  // 10^(dB/20)
        }
        s.g[0] += (s.g[3] - s.g[0]) * 0.01f;
        const float gg = s.g[0];
        for (int c = 0; c < C; ++c) ch[c][i] = fastTanh(ch[c][i] * gg);
      }
      break;
    }
    case I_PUNCH: {
      const float fa = 1.0f - tau(0.001f, sr), fr = 1.0f - tau(0.025f, sr);
      const float sa = 1.0f - tau(0.020f, sr), sr2 = 1.0f - tau(0.20f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float x = C == 2 ? maxf(std::fabs(ch[0][i]), std::fabs(ch[C - 1][i])) : std::fabs(ch[0][i]);
        s.g[1] = flush(s.g[1] + (x - s.g[1]) * (x > s.g[1] ? fa : fr));
        s.g[2] = flush(s.g[2] + (x - s.g[2]) * (x > s.g[2] ? sa : sr2));
        const float ratio = s.g[1] / maxf(s.g[2], 1.0e-5f);
        const float gain = clampf(1.0f + 2.0f * e * (ratio - 1.0f), 0.5f, 4.0f);
        s.g[0] += (gain - s.g[0]) * 0.2f;
        for (int c = 0; c < C; ++c) ch[c][i] = 0.95f * fastTanh(ch[c][i] * s.g[0]);
      }
      break;
    }
    case I_TILT: {
      const float a = lpAlpha(800.0f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          const float t = (e - 0.5f) * 2.0f;                // -1 .. 1
          const float gh = std::exp2(t * 2.0f);              // +-12 dB
          s.memo[0] = gh;
          s.memo[1] = 1.0f / gh;
          s.memo[2] = 1.0f / (1.0f + 0.25f * std::fabs(t));
        }
        const float gh = s.memo[0], gl = s.memo[1], norm = s.memo[2];
        for (int c = 0; c < C; ++c) {
          s.z[c][0] = flush(s.z[c][0] + (ch[c][i] - s.z[c][0]) * a);
          const float lo = s.z[c][0], hi = ch[c][i] - lo;
          ch[c][i] = (lo * gl + hi * gh) * norm;
        }
      }
      break;
    }
    case I_DJ: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if ((s.count++ & 7) == 0 && e != s.memoE) {  // same values when e is unchanged
          s.memoE = e;
          const float d = (e - 0.5f) * 2.0f;
          s.g[4] = d;
          const float lpHz = d < 0.0f ? 20000.0f * std::exp2(d * 7.6f) : 20000.0f;  // -> ~100 Hz
          const float hpHz = d > 0.0f ? 20.0f * std::exp2(d * 8.6f) : 20.0f;        // -> ~8 kHz
          const float k = 1.0f - 0.45f * std::fabs(d);
          const float glp = Svf::gFor(lpHz, sr), ghp = Svf::gFor(hpHz, sr);
          for (int c = 0; c < 2; ++c) {
            s.s[c][0].setG(glp, k);
            s.s[c][1].setG(ghp, k);
          }
        }
        const float d = s.g[4];
        const float wet = clampf(std::fabs(d) * 12.0f, 0.0f, 1.0f);  // dead zone around centre
        for (int c = 0; c < C; ++c) {
          const float x = ch[c][i];
          s.s[c][0].tick(x);
          s.s[c][1].tick(x);
          const float y = d < 0.0f ? s.s[c][0].lp : s.s[c][1].hp;
          ch[c][i] = x + wet * (y - x);
        }
      }
      break;
    }
    case I_CHORUS:
    case I_FLANGER: {
      const int size = s.bufSize;
      if (size < 16) break;
      const bool fl = s.type == I_FLANGER;
      const float rate = fl ? 0.22f : 0.7f;
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        s.lfo += rate * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        // LFO sine evaluated every 16 samples, linear in between (sub-ppm error at <= 0.7 Hz)
        if ((s.count++ & 15) == 0) {
          for (int c = 0; c < 2; ++c) {
            const float m0 = sin2pi(s.lfo + (c ? 0.25f : 0.0f));
            const float m1 = sin2pi(s.lfo + 16.0f * rate * inv + (c ? 0.25f : 0.0f));
            s.gx[c] = m0;
            s.gx[2 + c] = (m1 - m0) * (1.0f / 16.0f);
          }
        } else {
          s.gx[0] += s.gx[2];
          s.gx[1] += s.gx[3];
        }
        const float base = fl ? 0.0025f : 0.012f;
        const float depth = fl ? (0.0004f + 0.0020f * e) : (0.0015f + 0.005f * e);
        const float fb = fl ? (0.2f + 0.65f * e) : 0.0f;
        const float mix = fl ? 0.5f : (0.25f + 0.25f * e);
        for (int c = 0; c < C; ++c) {
          const float m = s.gx[c];
          const float d = (base + depth * m) * sr;
          const float del = readFrac(s.buf[c], size, s.w, maxf(d, 1.0f));
          s.buf[c][static_cast<size_t>(s.w)] = flush(clampf(ch[c][i] + fb * del, -4.0f, 4.0f));
          ch[c][i] = ch[c][i] * (1.0f - mix * 0.5f) + mix * del;
        }
        if (++s.w >= size) s.w = 0;
      }
      break;
    }
    case I_PHASER: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        s.lfo += 0.35f * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        if ((s.count++ & 7) == 0) {
          for (int c = 0; c < 2; ++c) {
            const float m = 0.5f + 0.5f * sin2pi(s.lfo + (c ? 0.2f : 0.0f));
            const float hz = 250.0f * fastExp2(m * (1.5f + 2.5f * e));
            const float t = tanPi(minf(hz, 0.45f * sr) / sr);
            s.z[c][7] = (t - 1.0f) / (t + 1.0f);
          }
        }
        const float fb = 0.2f + 0.6f * e;
        for (int c = 0; c < C; ++c) {
          const float a = s.z[c][7];
          float x = ch[c][i] + fb * s.z[c][6];
          for (int k = 0; k < 4; ++k) {  // first-order allpasses
            const float y = a * x + s.z[c][k];
            s.z[c][k] = flush(x - a * y);
            x = y;
          }
          s.z[c][6] = flush(clampf(x, -2.0f, 2.0f));
          ch[c][i] = 0.6f * (ch[c][i] + x);
        }
      }
      break;
    }
    case I_RING: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          s.memo[0] = 40.0f * std::exp2(e * 6.0f);
          s.memo[1] = minf(1.0f, 0.3f + e * 3.0f);
        }
        s.lfo += s.memo[0] * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        const float m = sin2pi(s.lfo);
        const float mix = s.memo[1];
        for (int c = 0; c < C; ++c) ch[c][i] = lerp(ch[c][i], ch[c][i] * m, mix);
      }
      break;
    }
    case I_TREMOLO:
    case I_AUTOPAN: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE || s.memo[1] != s.bpm) {
          s.memoE = e;
          s.memo[1] = s.bpm;
          const int idx = clampi(static_cast<int>(e * 4.999f), 0, 4);
          s.memo[0] = 1.0f / noteSeconds(s.bpm, kRates[idx]);
        }
        s.lfo += s.memo[0] * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        const float m = (s.type == I_TREMOLO || (s.count & 15) == 0) ? sin2pi(s.lfo) : 0.0f;
        if (s.type == I_TREMOLO) {
          const float depth = 0.85f;
          const float g = 1.0f - depth * (0.5f + 0.5f * m);
          for (int c = 0; c < C; ++c) ch[c][i] *= g;
        } else {
          // pan gains evaluated every 16 samples, linear in between
          if ((s.count++ & 15) == 0) {
            const float lfo1 = s.lfo + 16.0f * s.memo[0] * inv;
            const float p0 = 0.5f + 0.45f * m, p1 = 0.5f + 0.45f * sin2pi(lfo1);
            const float l0 = cos2pi(0.25f * p0) * 1.4142f, r0 = sin2pi(0.25f * p0) * 1.4142f;
            const float l1 = cos2pi(0.25f * p1) * 1.4142f, r1 = sin2pi(0.25f * p1) * 1.4142f;
            s.gx[0] = l0;
            s.gx[1] = r0;
            s.gx[2] = (l1 - l0) * (1.0f / 16.0f);
            s.gx[3] = (r1 - r0) * (1.0f / 16.0f);
          } else {
            s.gx[0] += s.gx[2];
            s.gx[1] += s.gx[3];
          }
          const float gl = s.gx[0], gr = s.gx[1];
          const float mono = 0.5f * (ch[0][i] + ch[1][i]);
          const float side = 0.5f * (ch[0][i] - ch[1][i]);
          ch[0][i] = mono * gl + side * 0.5f;
          ch[1][i] = mono * gr - side * 0.5f;
        }
      }
      break;
    }
    case I_STUTTER: {
      const int size = s.bufSize;
      if (size < 16) break;
      const float period = maxf(noteSeconds(s.bpm, 0.25f) * sr, 64.0f);  // one beat
      const float fadeLen = maxf(0.0015f * sr, 1.0f);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const int idx = clampi(static_cast<int>(e * 3.999f), 0, 3);
        const float slice = minf(noteSeconds(s.bpm, kSlices[idx]) * sr, static_cast<float>(s.oldCap - 4));
        s.g[1] += 1.0f;
        s.g[3] += 1.0f;  // phase within the slice (incremental fmod(tIn, slice))
        if (s.g[1] >= period) {
          s.g[1] -= period;
          s.g[2] = static_cast<float>(s.w);  // slice start
          s.g[3] = s.g[1];
        }
        const float tIn = s.g[1];
        if (s.g[3] >= slice || s.g[4] != slice) {
          s.g[4] = slice;
          s.g[3] = std::fmod(tIn, slice);
        }
        const float ph = s.g[3];
        const bool live = tIn < slice;
        float gain = minf(minf((ph + 1.0f) / fadeLen, (slice - ph) / fadeLen), (period - tIn) / fadeLen);
        gain = clampf(gain, 0.0f, 1.0f);
        int rp = static_cast<int>(s.g[2] + ph);
        while (rp >= size) rp -= size;
        for (int c = 0; c < C; ++c) {
          float v;
          if (live) {
            s.buf[c][static_cast<size_t>(s.w)] = ch[c][i];
            v = ch[c][i];
          } else {
            v = s.buf[c][static_cast<size_t>(rp)];
          }
          ch[c][i] = v * gain;
        }
        if (live && ++s.w >= size) s.w = 0;
      }
      break;
    }
    case I_VOWEL: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if ((s.count++ & 15) == 0 && e != s.memoE) {
          s.memoE = e;
          const float pos = e * 3.999f;
          const int v0 = static_cast<int>(pos);
          const float fr = pos - static_cast<float>(v0);
          for (int k = 0; k < 3; ++k) {
            const float hz = lerp(kFormantsI[v0][k], kFormantsI[v0 + 1][k], fr);
            s.s[0][k].set(hz, sr, k == 0 ? 0.3f : 0.2f);
            s.s[1][k].set(hz, sr, k == 0 ? 0.3f : 0.2f);
          }
        }
        for (int c = 0; c < C; ++c) {
          const float x = fastTanh(1.5f * ch[c][i]);
          s.s[c][0].tick(x);
          s.s[c][1].tick(x);
          s.s[c][2].tick(x);
          const float y = s.s[c][0].bp * s.s[c][0].k + 0.7f * s.s[c][1].bp * s.s[c][1].k + 0.4f * s.s[c][2].bp * s.s[c][2].k;
          ch[c][i] = 1.8f * y + 0.15f * ch[c][i];
        }
      }
      break;
    }

    // ------------------------------------------------------------ v2.1
    case I_TAPE: {
      // z: 0 = HF-loss LP, 1/2 = DC blocker; s[c][0] = low "head bump"
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          const float drive = 1.0f + 7.0f * e * e;
          s.memo[0] = drive;
          s.memo[1] = lpAlpha(15000.0f - 8000.0f * e, sr);
          s.memo[2] = 1.05f / (0.35f + 0.65f * fastTanh(drive * 0.5f) / 0.462117f * 0.5f + 0.15f * drive);
          for (int c = 0; c < 2; ++c) s.s[c][0].set(85.0f, sr, 1.1f);
        }
        const float drive = s.memo[0], a = s.memo[1], norm = s.memo[2];
        const float bias = fastTanh(0.12f);
        for (int c = 0; c < C; ++c) {
          float x = ch[c][i];
          s.s[c][0].tick(x);
          x += 0.25f * s.s[c][0].bp * s.s[c][0].k;  // ~ +2 dB head bump
          x = fastTanh(drive * x + 0.12f) - bias;
          s.z[c][0] = flush(s.z[c][0] + (x - s.z[c][0]) * a);
          const float y = s.z[c][0] - s.z[c][1] + 0.997f * s.z[c][2];
          s.z[c][1] = s.z[c][0];
          s.z[c][2] = flush(y);
          ch[c][i] = y * norm;
        }
      }
      break;
    }
    case I_EXCITER: {
      if (s.memoE < 0.0f) {
        for (int c = 0; c < 2; ++c) s.s[c][0].set(3500.0f, sr, 1.0f);
        s.memoE = 0.0f;
      }
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float amt = 1.6f * e;
        for (int c = 0; c < C; ++c) {
          const float x = ch[c][i];
          s.s[c][0].tick(x);
          const float h = s.s[c][0].hp;
          const float sat = fastTanh(3.0f * h + 0.4f * h * h) * 0.5f;  // odd + even harmonics
          s.z[c][0] = flush(s.z[c][0] + (sat - s.z[c][0]) * 0.02f);   // remove DC of the even part
          ch[c][i] = (x + amt * (sat - s.z[c][0])) / (1.0f + 0.25f * e);
        }
      }
      break;
    }
    case I_TRANSIENT: {
      // gx: 0 fast env, 1 slow env, 2 gain (smoothed), 3 target gain
      const float fa = 1.0f - tau(0.0008f, sr), fr = 1.0f - tau(0.030f, sr);
      const float sa = 1.0f - tau(0.025f, sr), srl = 1.0f - tau(0.250f, sr);
      const float gs = 1.0f - tau(0.002f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float x = C == 2 ? maxf(std::fabs(ch[0][i]), std::fabs(ch[C - 1][i])) : std::fabs(ch[0][i]);
        s.gx[0] = flush(s.gx[0] + (x - s.gx[0]) * (x > s.gx[0] ? fa : fr));
        s.gx[1] = flush(s.gx[1] + (x - s.gx[1]) * (x > s.gx[1] ? sa : srl));
        if ((s.count++ & 7) == 0) {
          const float t = (e - 0.5f) * 2.0f;  // -1 .. 1
          const float ratio = clampf((s.gx[0] + 1.0e-5f) / (s.gx[1] + 1.0e-5f), 0.25f, 4.0f);
          s.gx[3] = clampf(std::exp2(1.6f * t * std::log2(ratio)), 0.25f, 4.0f);
        }
        s.gx[2] = flush(s.gx[2] + (s.gx[3] - s.gx[2]) * gs);
        for (int c = 0; c < C; ++c) ch[c][i] = 0.95f * fastTanh(ch[c][i] * s.gx[2] * 1.05f) / 1.0f;
      }
      break;
    }
    case I_AUTOWAH: {
      const float att = 1.0f - tau(0.003f, sr), rel = 1.0f - tau(0.12f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float x = C == 2 ? maxf(std::fabs(ch[0][i]), std::fabs(ch[C - 1][i])) : std::fabs(ch[0][i]);
        s.gx[0] = flush(s.gx[0] + (x - s.gx[0]) * (x > s.gx[0] ? att : rel));
        if ((s.count++ & 7) == 0) {
          const float env = minf(s.gx[0] * (1.5f + 10.0f * e), 1.0f);
          const float hz = 220.0f * std::exp2(env * (3.0f + 2.5f * e));
          const float g = Svf::gFor(hz, sr);
          for (int c = 0; c < 2; ++c) s.s[c][0].setG(g, 0.32f);
        }
        for (int c = 0; c < C; ++c) {
          Svf& f = s.s[c][0];
          f.tick(ch[c][i]);
          ch[c][i] = 1.25f * f.bp * f.k * 1.6f + 0.25f * f.lp;
        }
      }
      break;
    }
    case I_WAH: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE || s.memo[1] != s.bpm) {
          s.memoE = e;
          s.memo[1] = s.bpm;
          const int idx = clampi(static_cast<int>(e * 4.999f), 0, 4);
          s.memo[0] = 1.0f / noteSeconds(s.bpm, kWahRates[idx]);
        }
        s.lfo += s.memo[0] * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        if ((s.count++ & 7) == 0) {
          const float tri = 1.0f - std::fabs(2.0f * s.lfo - 1.0f);
          const float m = tri * tri * (3.0f - 2.0f * tri);
          const float g = Svf::gFor(350.0f * std::exp2(m * 2.65f), sr);
          for (int c = 0; c < 2; ++c) s.s[c][0].setG(g, 0.28f);
        }
        for (int c = 0; c < C; ++c) {
          Svf& f = s.s[c][0];
          f.tick(ch[c][i]);
          ch[c][i] = 2.0f * f.bp * f.k + 0.2f * f.lp;
        }
      }
      break;
    }
    case I_OCTAVER: {
      // per channel aux: 0 LP state, 1 LP2, 2 flip-flop (+-1), 3 armed, 4 env, 5 sub LP, 6/7 DC
      const float a1 = lpAlpha(500.0f, sr), a2 = lpAlpha(320.0f, sr);
      const float ea = 1.0f - tau(0.004f, sr), er = 1.0f - tau(0.08f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float sub = minf(e / 0.75f, 1.0f);
        const float up = clampf((e - 0.75f) * 4.0f, 0.0f, 1.0f);
        const float dry = 1.0f - 0.6f * up;
        for (int c = 0; c < C; ++c) {
          float* z = s.aux[c];
          const float x = ch[c][i];
          z[0] = flush(z[0] + (x - z[0]) * a1);
          z[1] = flush(z[1] + (z[0] - z[1]) * a1);
          const float lp = z[1];
          const float lev = std::fabs(lp);
          z[4] = flush(z[4] + (lev - z[4]) * (lev > z[4] ? ea : er));
          const float thr = 0.1f * z[4];
          if (z[3] == 0.0f && lp > thr) {
            z[3] = 1.0f;
            z[2] = z[2] > 0.0f ? -1.0f : 1.0f;  // toggle on each rising crossing -> f/2
          } else if (z[3] != 0.0f && lp < -thr) {
            z[3] = 0.0f;
          }
          if (z[2] == 0.0f) z[2] = 1.0f;
          const float sq = z[2] * z[4] * 1.4f;
          z[5] = flush(z[5] + (sq - z[5]) * a2);
          const float rect = std::fabs(x);
          z[6] = flush(z[6] + (rect - z[6]) * 0.002f);
          ch[c][i] = dry * x + 1.3f * sub * z[5] + 0.9f * up * (rect - z[6]);
        }
      }
      break;
    }
    case I_WIDEN: {
      const int size = s.bufSize;
      if (size < 16) break;
      const float d = minf(0.011f * sr, static_cast<float>(size - 4));
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float narrow = minf(2.0f * e, 1.0f);           // side gain 0..1 (0..0.5)
        const float extra = clampf((e - 0.5f) * 2.0f, 0.0f, 1.0f);
        const float sideG = narrow * (1.0f + 0.8f * extra);
        const float haas = 0.45f * extra;
        const float l = ch[0][i], r = ch[C - 1][i];
        const float mid = 0.5f * (l + r), side = 0.5f * (l - r);
        s.buf[0][static_cast<size_t>(s.w)] = mid;
        const float dm = readFrac(s.buf[0], size, s.w, d);
        // decorrelated side from the delayed mid, low end kept mono (HP ~ 250 Hz)
        s.gx[0] = flush(s.gx[0] + (dm - s.gx[0]) * lpAlpha(250.0f, sr));
        const float hs = (dm - s.gx[0]) * haas;
        if (++s.w >= size) s.w = 0;
        const float sd = side * sideG + hs;
        ch[0][i] = mid + sd;
        ch[1][i] = mid - sd;
      }
      break;
    }
    case I_DUCKER: {
      const float P = maxf(noteSeconds(s.bpm, 0.25f) * sr, 64.0f);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float frac = s.gx[0] / P;
        s.gx[0] += 1.0f;
        if (s.gx[0] >= P) s.gx[0] -= P;
        float sh = minf(1.0f, frac / 0.55f);
        sh = sh * sh * (3.0f - 2.0f * sh);
        const float target = 1.0f - 0.95f * e * (1.0f - sh);
        // fast (2 ms) attack into the duck, smooth recovery
        s.gx[1] += (target - s.gx[1]) * (target < s.gx[1] ? 0.02f * 48000.0f * inv : 0.3f);
        for (int c = 0; c < C; ++c) ch[c][i] *= s.gx[1];
      }
      break;
    }
    case I_VINYL: {
      const int size = s.bufSize;
      if (size < 16) break;
      const float aLo = lpAlpha(160.0f, sr);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if ((s.count++ & 15) == 0) {
          s.gx[5] = lpAlpha(9000.0f - 5500.0f * e, sr);
          s.gx[6] = 1.0f - tau(0.3f, sr);  // surface-noise release
        }
        s.lfo += 0.55f * inv;  // wow
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        s.lfo2 += 7.1f * inv;  // flutter
        if (s.lfo2 >= 1.0f) s.lfo2 -= 1.0f;
        const float d = (0.004f + e * (0.0018f * sin2pi(s.lfo) + 0.00025f * sin2pi(s.lfo2))) * sr + 2.0f;
        // crackle: sparse random clicks (shared by both channels) + hiss; the
        // surface noise rides on the input level (fades out ~1 s after the part
        // goes silent, so the insert does not hiss forever)
        const float lev = C == 2 ? maxf(std::fabs(ch[0][i]), std::fabs(ch[C - 1][i])) : std::fabs(ch[0][i]);
        s.gx[3] = flush(s.gx[3] + (minf(lev * 8.0f, 1.0f) - s.gx[3]) * (lev * 8.0f > s.gx[3] ? 0.01f : s.gx[6]));
        const float ride = s.gx[3] > 1.0e-3f ? s.gx[3] : 0.0f;
        const float u = s.noise.uni();
        float click = 0.0f;
        if (u < 0.00055f * e * 48000.0f * inv) click = (s.noise.next() > 0.0f ? 1.0f : -1.0f) * (0.2f + 0.5f * s.noise.uni()) * ride;
        s.gx[2] = flush(s.gx[2] * 0.6f + click);
        const float hiss = 0.006f * e * ride * s.noise.next();
        for (int c = 0; c < C; ++c) {
          s.buf[c][static_cast<size_t>(s.w)] = ch[c][i];
          float y = readFrac(s.buf[c], size, s.w, d);
          s.aux[c][0] = flush(s.aux[c][0] + (y - s.aux[c][0]) * s.gx[5]);  // band limit
          s.aux[c][1] = flush(s.aux[c][1] + (s.aux[c][0] - s.aux[c][1]) * aLo);
          y = s.aux[c][0] - e * s.aux[c][1];  // thin lows with the amount
          ch[c][i] = y + 0.35f * e * s.gx[2] + hiss;
        }
        if (++s.w >= size) s.w = 0;
      }
      break;
    }
    case I_REVERSE: {
      // gx: 0 phase in slice, 1 slice length, 2 read start (write pos at slice start)
      const int size = s.bufSize;
      if (size < 16) break;
      const float fadeLen = maxf(0.004f * s.sr, 1.0f);
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (s.gx[1] <= 0.0f || s.gx[0] >= s.gx[1]) {
          const int idx = clampi(static_cast<int>(e * 3.999f), 0, 3);
          s.gx[1] = clampf(noteSeconds(s.bpm, kRevSlices[idx]) * sr, 64.0f, minf(0.5f * sr, 0.45f * static_cast<float>(size)));
          s.gx[0] = 0.0f;
          s.gx[2] = static_cast<float>(s.w);
        }
        const float ph = s.gx[0];
        const float L = s.gx[1];
        const float gain = clampf(minf((ph + 1.0f) / fadeLen, (L - ph) / fadeLen), 0.0f, 1.0f);
        const int rp = wrapI(static_cast<int>(s.gx[2]) - 1 - static_cast<int>(ph), size);
        for (int c = 0; c < C; ++c) {
          s.buf[c][static_cast<size_t>(s.w)] = ch[c][i];
          ch[c][i] = s.buf[c][static_cast<size_t>(rp)] * gain;
        }
        if (++s.w >= size) s.w = 0;
        s.gx[0] += 1.0f;
      }
      break;
    }
    case I_SMEAR: {
      // two overlapping grains per channel; aux[c]: 0/1 grain phase, 2/3 grain start offset, 4/5 grain len
      const int size = s.bufSize;
      if (size < 16) break;
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float mix = minf(0.95f, 1.2f * e);
        const float glen = (0.035f + 0.09f * e) * sr;
        const float scatter = (0.02f + 0.35f * e) * sr;
        for (int c = 0; c < C; ++c) {
          float* z = s.aux[c];
          s.buf[c][static_cast<size_t>(s.w)] = ch[c][i];
          float acc = 0.0f;
          for (int k = 0; k < 2; ++k) {
            if (z[4 + k] <= 0.0f) {  // first use: stagger the two grains
              z[4 + k] = glen;
              z[k] = 0.5f * static_cast<float>(k);
              z[2 + k] = glen + scatter * s.noise.uni();
            }
            const float pos = z[k] * z[4 + k];
            const float back = z[2 + k] - pos;  // grain reads forward in time
            const float v = readFrac(s.buf[c], size, s.w, maxf(back, 1.0f));
            const float w = sin2pi(0.5f * z[k]);
            acc += w * w * v;
            z[k] += 1.0f / z[4 + k];
            if (z[k] >= 1.0f) {
              z[k] -= 1.0f;
              z[4 + k] = glen;
              z[2 + k] = glen + scatter * s.noise.uni();
            }
          }
          ch[c][i] = ch[c][i] * (1.0f - mix) + 1.1f * mix * acc;
        }
        if (++s.w >= size) s.w = 0;
      }
      break;
    }
    case I_GATE: {
      // gx: 0 env, 1 gain, 2 open flag, 3 hold counter
      const float att = 1.0f - tau(0.0005f, sr), rel = 1.0f - tau(0.05f, sr);
      const float gOpen = 1.0f - tau(0.0008f, sr), gClose = 1.0f - tau(0.045f, sr);
      const float hold = 0.02f * sr;
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          s.memo[0] = std::pow(10.0f, (-60.0f + 50.0f * e) / 20.0f);
          s.memo[1] = s.memo[0] * 0.63f;  // -4 dB hysteresis
        }
        const float x = C == 2 ? maxf(std::fabs(ch[0][i]), std::fabs(ch[C - 1][i])) : std::fabs(ch[0][i]);
        s.gx[0] = flush(s.gx[0] + (x - s.gx[0]) * (x > s.gx[0] ? att : rel));
        if (s.gx[0] > s.memo[0]) {
          s.gx[2] = 1.0f;
          s.gx[3] = hold;
        } else if (s.gx[0] < s.memo[1]) {
          if (s.gx[3] > 0.0f) s.gx[3] -= 1.0f;
          else s.gx[2] = 0.0f;
        }
        const float target = s.gx[2];
        s.gx[1] = flush(s.gx[1] + (target - s.gx[1]) * (target > s.gx[1] ? gOpen : gClose));
        for (int c = 0; c < C; ++c) ch[c][i] *= s.gx[1];
      }
      break;
    }
    case I_HARDCLIP: {
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          const float drive = 1.0f + 30.0f * e * e;
          s.memo[0] = drive;
          s.memo[1] = 0.8f / (1.0f + 0.1f * drive);
        }
        const float drive = s.memo[0], norm = s.memo[1];
        for (int c = 0; c < C; ++c) {
          float* z = s.aux[c];
          const float u = drive * ch[c][i];
          const float d = u - z[0];
          float y;
          if (std::fabs(d) > 1.0e-4f) y = (hardClipF1(u) - z[1]) / d;
          else y = clampf(0.5f * (u + z[0]), -1.0f, 1.0f);
          z[0] = u;
          z[1] = hardClipF1(u);
          ch[c][i] = y * norm * 1.4f;
        }
      }
      break;
    }
    case I_FOLD: {
      // y = sin(pi/2 * u) with first-order ADAA (F = -cos(pi/2 u) * 2/pi)
      constexpr float kInvTwoPi = 1.0f / kTwoPi;
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        const float gain = 1.0f + 5.0f * e;
        for (int c = 0; c < C; ++c) {
          float* z = s.aux[c];
          const float u = gain * ch[c][i];
          const float F = -cos2pi(0.25f * u) * (2.0f / kPi);
          const float d = u - z[0];
          float y;
          if (std::fabs(d) > 1.0e-3f) y = (F - z[1]) / d;
          else y = sin2pi(0.125f * (u + z[0]));
          z[0] = u;
          z[1] = F;
          ch[c][i] = 0.75f * y;
        }
      }
      (void)kInvTwoPi;
      break;
    }
    case I_RESONATOR: {
      const int size = s.bufSize;
      if (size < 16) break;
      for (int i = 0; i < n; ++i) {
        const float e = s.edit.next();
        if (e != s.memoE) {
          s.memoE = e;
          const float note = std::floor(36.0f + e * 48.0f + 0.5f);  // C2 .. C6
          s.memo[0] = clampf(sr / midiToHz(note), 2.0f, static_cast<float>(size - 4));
        }
        s.gx[0] += (s.memo[0] - s.gx[0]) * (s.gx[0] <= 0.0f ? 1.0f : 0.002f);  // glide between notes
        const float d = s.gx[0];
        for (int c = 0; c < C; ++c) {
          const float del = readFrac(s.buf[c], size, s.w, d);
          s.aux[c][0] = flush(s.aux[c][0] + (del - s.aux[c][0]) * 0.55f);  // loop damping
          const float x = ch[c][i];
          const float y = 0.35f * x + 0.94f * s.aux[c][0];
          s.buf[c][static_cast<size_t>(s.w)] = flush(clampf(y, -4.0f, 4.0f));
          ch[c][i] = 0.6f * x + 0.55f * y;
        }
        if (++s.w >= size) s.w = 0;
      }
      break;
    }
    default:
      break;
  }
}

}  // namespace ifx_detail


int ifxCount() { using namespace ifx_detail; return kIfxCount; }
const char* ifxName(int type) { using namespace ifx_detail; return (type >= 0 && type < kIfxCount) ? kIfxNames[type] : ""; }

void InsertFx::prepare(double sampleRate, int maxBlock) { using namespace ifx_detail;
  auto& s = s_;
  s.sr = clampf(static_cast<float>(sampleRate), 8000.0f, 384000.0f);
  s.maxBlock = std::max(1, maxBlock);
  s.oldCap = static_cast<int>(s.sr * kOldBufSeconds) + 8;
  s.bufSize = static_cast<int>(s.sr * kBufSeconds) + 8;
  s.buf[0].assign(static_cast<size_t>(s.bufSize), 0.0f);
  s.buf[1].assign(static_cast<size_t>(s.bufSize), 0.0f);
  s.edit.setTime(0.012f, s.sr);
  s.noise.seed(0xBADC0DEu);
  reset();
}

void InsertFx::reset() { using namespace ifx_detail;
  auto& s = s_;
  for (auto& c : s.z)
    for (float& v : c) v = 0.0f;
  for (float& v : s.g) v = 0.0f;
  for (auto& c : s.aux)
    for (float& v : c) v = 0.0f;
  for (float& v : s.gx) v = 0.0f;
  for (int c = 0; c < 2; ++c)
    for (auto& f : s.s[c]) f.reset();
  for (auto& b : s.buf) std::fill(b.begin(), b.end(), 0.0f);
  s.w = 0;
  s.lfo = s.lfo2 = 0.0f;
  s.count = 0;
  s.g[0] = 1.0f;  // compressor gain
  if (s.type == I_DUCKER) s.gx[1] = 1.0f;
  if (s.type == I_TRANSIENT) s.gx[2] = s.gx[3] = 1.0f;
  if (s.type == I_GATE) s.gx[1] = 0.0f;
  if (s.type == I_FOLD) s.aux[0][1] = s.aux[1][1] = -2.0f / kPi;  // F(0) of the ADAA folder
  s.edit.cur = s.edit.target;
  s.memoE = -1.0f;
  s.mono = true;
}

void InsertFx::setType(int type) { using namespace ifx_detail;
  const int t = clampi(type, 0, kIfxCount - 1);
  if (t == s_.type) return;
  s_.type = t;
  reset();
}

void InsertFx::setEdit(float edit) { using namespace ifx_detail; s_.edit.target = clampf(finiteOr(edit, 0.5f), 0.0f, 1.0f); }
void InsertFx::setTempo(float bpm) { using namespace ifx_detail; s_.bpm = clampf(finiteOr(bpm, 120.0f), 20.0f, 300.0f); }

void InsertFx::process(float* l, float* r, int n) { using namespace ifx_detail;
  auto& s = s_;
  if (n <= 0) return;
  float* ch[2] = {l, r};
  if (monoCapable(s.type)) {
    const bool monoIn = sameFloats(l, r, n);
    if (monoIn && !s.mono) s.mono = statesEqual(s);
    if (monoIn && s.mono) {
      runIfx<1>(s, ch, n);
      std::memcpy(r, l, sizeof(float) * static_cast<size_t>(n));
      mirrorState(s);
      return;
    }
    s.mono = false;
  }
  runIfx<2>(s, ch, n);
}

}  // namespace dsp
}  // namespace pe
