// dsp_mfx.cpp — master effect table (touch pad X/Y).
//
// Output model per type:
//  * time-based (delays, reverbs, shimmer, pitch delay): out = bus + wet; the
//    effect INPUT is gated by the (smoothed) on state, so tails ring out when
//    the pad is released.
//  * whole-bus (filters, lo-fi, chorus/flanger, phaser, roll, pump, freeze):
//    out = bus + onMix * (processed - bus); on/off crossfades in ~8 ms.
//  * Type changes fade the effect out (5 ms), clear its state, fade back in.
// X/Y are smoothed (30 ms); delay times glide (tape-style) instead of clicking.
//
//  #  name             X                                   Y
//  0  Delay            time 1/32,1/16,3/32,1/8,3/16,1/4,3/8,1/2 (tempo)  feedback 0..92 %
//  1  Ping-Pong Delay  same as Delay                       feedback
//  2  Tape Delay       time 60 ms .. 1.2 s (free, glides)  feedback 0..108 % (saturating, wow/flutter)
//  3  Reverb Hall      decay 1.2 .. 7.8 s                  wet level
//  4  Reverb Room      decay 0.25 .. 1.5 s                 wet level
//  5  Shimmer          decay 2 .. 6 s (+octave feedback)   wet level
//  6  LPF Sweep        cutoff 20 Hz .. 20 kHz              resonance
//  7  HPF Sweep        cutoff 20 Hz .. 12.6 kHz            resonance
//  8  BPF Sweep        centre 60 Hz .. 10 kHz              resonance (Q)
//  9  Lo-Fi            sample rate 800 Hz .. full          bit depth 16 .. 2 bit
// 10  Chorus/Flanger   LFO rate 0.05 .. 6.4 Hz             chorus (low) -> flanger + feedback (high)
// 11  Phaser           LFO rate 0.05 .. 8 Hz               depth + feedback
// 12  Roll             slice 1/4,1/8,1/16,1/32,1/64        mix (0..0.7), > 0.7 repeats fade out
// 13  Pitch Delay      pitch -12 .. +12 semitones (1/8 delay)  feedback (each echo shifts further)
// 14  Pump             duck release 15 .. 90 % of a beat   depth (to -24 dB), re-syncs on kicks
// 15  Freeze           grain size 20 .. 300 ms             mix 25 .. 100 %
// --- v2.1
// 16  Dotted Delay     time 1/16., 1/8., 1/4., 1/8T, 1/4T (ping-pong)   feedback 0 .. 90 %
// 17  Multi-Tap Delay  tap spacing 1/32, 1/16, 3/32, 1/8 (4 taps L/R)    feedback 0 .. 85 %
// 18  Reverse Delay    chunk 1/8, 1/4, 1/2 note (played backwards)       feedback 0 .. 75 %
// 19  Spring Reverb    decay 0.6 .. 3.2 s (dispersive "boing")           wet level
// 20  Gated Reverb     gate time 80 .. 600 ms (opens on hits)            wet level
// 21  Plate Reverb     decay 0.6 .. 5 s (bright, dense)                  wet level
// 22  Tape Stop        stop time 80 ms .. 2 s (from the touch)           depth: end speed 100 % .. 0 %
// 23  Vinyl Brake      brake time 60 ms .. 1.5 s (from the touch)        scratch back-and-forth after the stop (1/16)
// 24  Filter Delay     LP cutoff 150 Hz .. 13 kHz in the loop (3/16)     feedback 0 .. 95 %
// 25  Beat Slicer      gate rate 1/8, 1/16, 1/32, 1/16T, 1/32T           gate length 15 .. 90 %
// 26  Bit Rush         rise time 1/2 .. 8 beats (from the touch)         end intensity (bits 16 -> 3, rate down)
// 27  Granular Cloud   grain size 30 .. 250 ms + scatter                 wet + pitch spread (octaves)
// --- v3 (FX slot types, see dsp_mfx_v3.inc): 28 Short Delay, 29 Mod Delay, 30 L/R Delay,
//     31 Grain Shifter, 32 Talk Mod, 33 Pitch Shifter, 34 Distortion, 35 Ring Modulator,
//     36 Compressor, 37 EQ 2-Band.
// v3 slots: 3 independent instances; setChainInput() adds the upstream slot's
// output to this slot's input for the next process() call.
#include "dsp_api.h"

#include <algorithm>

namespace pe {
namespace dsp {
namespace mfx_detail {

using namespace du;
using detail::MfxState;

enum MType : uint8_t {
  X_DELAY, X_PINGPONG, X_TAPE, X_HALL, X_ROOM, X_SHIMMER, X_LPF, X_HPF, X_BPF, X_LOFI,
  X_CHORUS, X_PHASER, X_ROLL, X_PITCHDLY, X_PUMP, X_FREEZE,
  X_DOTTED, X_MULTITAP, X_REVDLY, X_SPRING, X_GATED, X_PLATE, X_TAPESTOP, X_BRAKE, X_FLTDLY,
  X_SLICER, X_BITRUSH, X_CLOUD,
  X_SHORTDLY, X_MODDLY, X_LRDLY, X_GRAIN, X_TALK, X_PITCH, X_DIST, X_RINGMOD, X_COMP, X_EQ
};

constexpr const char* kMfxNames[] = {
    "Delay", "Ping-Pong Delay", "Tape Delay", "Reverb Hall", "Reverb Room", "Shimmer",
    "LPF Sweep", "HPF Sweep", "BPF Sweep", "Lo-Fi", "Chorus/Flanger", "Phaser",
    "Roll", "Pitch Delay", "Pump", "Freeze",
    // ---- v2.1 (append only)
    "Dotted Delay", "Multi-Tap Delay", "Reverse Delay", "Spring Reverb", "Gated Reverb",
    "Plate Reverb", "Tape Stop", "Vinyl Brake", "Filter Delay", "Beat Slicer", "Bit Rush",
    "Granular Cloud",
    // ---- v3 (append only)
    "Short Delay", "Mod Delay", "L/R Delay", "Grain Shifter", "Talk Mod", "Pitch Shifter", "Distortion",
    "Ring Modulator", "Compressor", "EQ 2-Band"};
constexpr int kMfxCount = static_cast<int>(sizeof(kMfxNames) / sizeof(kMfxNames[0]));

constexpr float kDelayDiv[8] = {1.f / 32, 1.f / 16, 3.f / 32, 1.f / 8, 3.f / 16, 1.f / 4, 3.f / 8, 1.f / 2};
constexpr float kRollDiv[5] = {1.f / 4, 1.f / 8, 1.f / 16, 1.f / 32, 1.f / 64};
constexpr float kFdnMs[8] = {31.3f, 37.9f, 41.9f, 47.3f, 53.9f, 61.1f, 67.3f, 73.7f};
constexpr float kApMs[4] = {4.77f, 3.59f, 12.73f, 9.31f};
constexpr float kDelaySeconds = 3.1f;   // >= 1/4 note at 20 BPM (roll) and 1/2 note at 40 BPM
constexpr float kPsSeconds = 0.12f;
constexpr float kSpringSeconds = 0.06f;
constexpr float kDottedDiv[5] = {3.f / 64, 3.f / 32, 3.f / 16, 1.f / 24, 1.f / 12};
constexpr float kTapDiv[4] = {1.f / 32, 1.f / 16, 3.f / 32, 1.f / 8};
constexpr float kRevDiv[3] = {1.f / 8, 1.f / 4, 1.f / 2};
constexpr float kSliceDiv[5] = {1.f / 8, 1.f / 16, 1.f / 32, 1.f / 24, 1.f / 48};

inline bool isTimeBased(int t) noexcept {
  return t == X_DELAY || t == X_PINGPONG || t == X_TAPE || t == X_HALL || t == X_ROOM || t == X_SHIMMER || t == X_PITCHDLY ||
         t == X_DOTTED || t == X_MULTITAP || t == X_REVDLY || t == X_SPRING || t == X_GATED || t == X_PLATE ||
         t == X_FLTDLY || t == X_CLOUD || t == X_SHORTDLY || t == X_MODDLY || t == X_LRDLY;
}

inline float readLin(const std::vector<float>& b, int size, int w, float delay) noexcept {
  float rp = static_cast<float>(w) - delay;
  while (rp < 0.0f) rp += static_cast<float>(size);
  int i0 = static_cast<int>(rp);
  // fraction BEFORE wrapping (v2 bug: rp rounding up to `size` gave a fraction
  // of ~size -> a single-sample spike on long delay lines)
  const float fr = rp - static_cast<float>(i0);
  if (i0 >= size) i0 -= size;
  const int i1 = (i0 + 1 >= size) ? 0 : i0 + 1;
  return b[static_cast<size_t>(i0)] + fr * (b[static_cast<size_t>(i1)] - b[static_cast<size_t>(i0)]);
}

inline int wrapIdx(int i, int size) noexcept {
  while (i < 0) i += size;
  while (i >= size) i -= size;
  return i;
}

// Two-tap delay-line pitch shifter on s.ps (both channels share the phase).
inline void pitchShift(MfxState& s, float inL, float inR, float ratio, float windowSec, float& outL, float& outR) noexcept {
  const int size = s.psSize;
  s.ps[0][static_cast<size_t>(s.psW)] = inL;
  s.ps[1][static_cast<size_t>(s.psW)] = inR;
  const float W = minf(windowSec * s.sr, static_cast<float>(size) - 8.0f);
  s.psPhase += (1.0f - ratio) / W;
  s.psPhase -= std::floor(s.psPhase);
  const float p0 = s.psPhase;
  float p1 = p0 + 0.5f;
  if (p1 >= 1.0f) p1 -= 1.0f;
  const float g0 = sin2pi(0.5f * p0), g1 = sin2pi(0.5f * p1);  // sin(pi p)
  const float d0 = 2.0f + p0 * W, d1 = 2.0f + p1 * W;
  outL = g0 * g0 * readLin(s.ps[0], size, s.psW, d0) + g1 * g1 * readLin(s.ps[0], size, s.psW, d1);
  outR = g0 * g0 * readLin(s.ps[1], size, s.psW, d0) + g1 * g1 * readLin(s.ps[1], size, s.psW, d1);
  if (++s.psW >= size) s.psW = 0;
}

void clearState(MfxState& s, bool buffers = true) { using namespace mfx_detail;
  if (buffers) {
    for (auto& b : s.dl) std::fill(b.begin(), b.end(), 0.0f);
    for (auto& b : s.ps) std::fill(b.begin(), b.end(), 0.0f);
    for (auto& b : s.rv) std::fill(b.begin(), b.end(), 0.0f);
    for (auto& b : s.ap) std::fill(b.begin(), b.end(), 0.0f);
  }
  s.dlW = s.psW = 0;
  for (int i = 0; i < 8; ++i) {
    s.rvW[i] = 0;
    s.rvLp[i] = 0.0f;
  }
  for (int i = 0; i < 4; ++i) s.apW[i] = 0;
  for (auto& c : s.z)
    for (float& v : c) v = 0.0f;
  for (float& v : s.g) v = 0.0f;
  for (int c = 0; c < 2; ++c)
    for (auto& f : s.s[c]) f.reset();
  s.lfo = s.lfo2 = s.psPhase = 0.0f;
  s.rollT = 0;
  s.rollActive = false;
  s.frozen = false;
  s.grainPh[0] = 0.0f;
  s.grainPh[1] = 0.5f;
  s.grainStart[0] = s.grainStart[1] = 0.0f;
  s.grainPos[0] = s.grainPos[1] = 0.0f;
  s.duckEnv = 1.0f;
  s.detEnv = s.detPrev = 0.0f;
  s.rvT60 = -1.0f;
  s.ctl = 0;
  s.quiet = false;
  s.quietRun = 0;
  // reverb geometry for the current type
  const float scale = s.type == X_ROOM ? 0.38f : (s.type == X_PLATE ? 0.55f : (s.type == X_GATED ? 0.45f : 1.0f));
  for (int i = 0; i < 8; ++i)
    s.rvLen[i] = clampi(static_cast<int>(kFdnMs[i] * 0.001f * s.sr * scale), 8, std::max(8, s.rvMax - 2));
  s.rvA = lpAlpha(s.type == X_ROOM ? 7000.0f : (s.type == X_SHIMMER ? 9000.0f : (s.type == X_PLATE ? 9500.0f : (s.type == X_GATED ? 6500.0f : 5200.0f))), s.sr);
  // v2.1 state
  if (buffers)
    for (auto& b : s.sp) std::fill(b.begin(), b.end(), 0.0f);
  s.spW = 0;
  for (auto& c : s.ap2)
    for (float& v : c) v = 0.0f;
  s.tapePos = 0.0;
  s.tapeWrite = 0;
  s.tapeV = 1.0f;
  s.tapeT = 0.0f;
  s.tapeLp[0] = s.tapeLp[1] = 0.0f;
  for (auto& g : s.gr)
    for (float& v : g) v = 0.0f;
  for (int k = 0; k < 8; ++k) s.gr[k][0] = static_cast<float>(k) / 8.0f;
  s.gateEnv = s.gateHold = 0.0f;
  for (auto& c : s.v3)
    for (float& v : c) v = 0.0f;
  for (float& v : s.v3g) v = 0.0f;
  s.delayT.snap(s.delayT.target);
  s.tapeD = s.delayT.target;
}

// FDN reverb tick (v2.1 types; the v2 reverbs keep their inline code).
inline void fdnTick(MfxState& s, float in, float t60s, float diffuse, float& oL, float& oR) noexcept {
  if (--s.ctl <= 0) {
    s.ctl = 32;
    if (std::fabs(t60s - s.rvT60) > 1.0e-3f) {
      s.rvT60 = t60s;
      for (int k = 0; k < 8; ++k) s.rvGain[k] = fastExp2(-9.96578f * static_cast<float>(s.rvLen[k]) / (t60s * s.sr));
    }
  }
  for (int k = 0; k < 4; ++k) {
    std::vector<float>& b = s.ap[k];
    const float bo = b[static_cast<size_t>(s.apW[k])];
    const float v = in + diffuse * bo;
    b[static_cast<size_t>(s.apW[k])] = flush(v);
    in = bo - diffuse * v;
    if (++s.apW[k] >= s.apLen[k]) s.apW[k] = 0;
  }
  float v[8];
  float sum = 0.0f;
  for (int k = 0; k < 8; ++k) {
    int rp = s.rvW[k] - s.rvLen[k];
    if (rp < 0) rp += s.rvMax;
    const float o = s.rv[k][static_cast<size_t>(rp)];
    s.rvLp[k] = flush(s.rvLp[k] + (o - s.rvLp[k]) * s.rvA);
    v[k] = s.rvLp[k] * s.rvGain[k];
    sum += v[k];
  }
  const float hh = 0.25f * sum;
  for (int k = 0; k < 8; ++k) {
    const float u = v[k] - hh + ((k & 1) ? -in : in);
    s.rv[k][static_cast<size_t>(s.rvW[k])] = flush(clampf(u, -4.0f, 4.0f));
    if (++s.rvW[k] >= s.rvMax) s.rvW[k] = 0;
  }
  oL = 0.45f * (v[0] - v[2] + v[4] - v[6] + 0.5f * (v[1] + v[5]));
  oR = 0.45f * (v[1] - v[3] + v[5] - v[7] + 0.5f * (v[2] + v[6]));
}

// Variable-speed read head over s.dl (tape stop / vinyl brake): advances by v,
// never closer than 2 samples to the write head nor further than the line.
inline float headRead(MfxState& s, int c, float lag) noexcept { return readLin(s.dl[c], s.dlSize, s.dlW, lag); }

// One sample of the v2.1 master FX. Writes the whole-bus result into out*
// or the time-based wet signal into wet*.
void processV21(MfxState& s, int T, float inL, float inR, float feedL, float feedR, float x, float y, float m,
                float& outL, float& outR, float& wetL, float& wetR) noexcept {
  const float sr = s.sr, inv = 1.0f / sr;
  switch (T) {
    case X_DOTTED: {
      const int idx = clampi(static_cast<int>(x * 4.999f), 0, 4);
      s.delayT.target = clampf(noteSeconds(s.bpm, kDottedDiv[idx]) * sr, 4.0f, static_cast<float>(s.dlSize - 8));
      const float d = s.delayT.next();
      const float dlL = readLin(s.dl[0], s.dlSize, s.dlW, d);
      const float dlR = readLin(s.dl[1], s.dlSize, s.dlW, d);
      const float fb = 0.9f * y * (0.9f + 0.1f * m);
      const float a = lpAlpha(5000.0f, sr);
      float f[2] = {dlL, dlR};
      for (int c = 0; c < 2; ++c) {
        s.z[c][0] = flush(s.z[c][0] + (f[c] - s.z[c][0]) * a);
        s.z[c][1] = flush(s.z[c][1] + (s.z[c][0] - s.z[c][1]) * 0.02f);
        f[c] = s.z[c][0] - s.z[c][1];
      }
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(0.5f * (feedL + feedR) + fb * f[1]));
      s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(fb * f[0]));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      wetL = 0.55f * dlL;
      wetR = 0.55f * dlR;
      break;
    }
    case X_MULTITAP: {
      const int idx = clampi(static_cast<int>(x * 3.999f), 0, 3);
      s.delayT.target = clampf(noteSeconds(s.bpm, kTapDiv[idx]) * sr, 4.0f, static_cast<float>(s.dlSize - 8) * 0.25f);
      const float d = s.delayT.next();
      const float mono[4] = {readLin(s.dl[0], s.dlSize, s.dlW, d), readLin(s.dl[0], s.dlSize, s.dlW, 2.0f * d),
                             readLin(s.dl[0], s.dlSize, s.dlW, 3.0f * d), readLin(s.dl[0], s.dlSize, s.dlW, 4.0f * d)};
      const float fb = 0.85f * y * (0.6f + 0.4f * m);  // long loop (4 taps): decays faster once released
      s.z[0][0] = flush(s.z[0][0] + (mono[3] - s.z[0][0]) * lpAlpha(4500.0f, sr));
      s.z[0][1] = flush(s.z[0][1] + (s.z[0][0] - s.z[0][1]) * 0.02f);
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(0.5f * (feedL + feedR) + fb * (s.z[0][0] - s.z[0][1])));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      wetL = 0.5f * (mono[0] + 0.65f * mono[2]);
      wetR = 0.5f * (0.8f * mono[1] + 0.5f * mono[3]);
      break;
    }
    case X_REVDLY: {
      const int idx = clampi(static_cast<int>(x * 2.999f), 0, 2);
      const float L = clampf(noteSeconds(s.bpm, kRevDiv[idx]) * sr, 256.0f, static_cast<float>(s.dlSize) / 2.2f);
      // two reverse grains, half a chunk apart, sin^2 windows (sum = 1)
      float o[2] = {0.0f, 0.0f};
      for (int k = 0; k < 2; ++k) {
        float& ph = s.grainPh[k];
        float& len = s.grainPos[k];
        if (len <= 0.0f) len = L;
        const float tau = ph * len;
        const float d = 2.0f * tau + 1.0f;
        const float w = sin2pi(0.5f * ph);
        o[0] += w * w * readLin(s.dl[0], s.dlSize, s.dlW, d);
        o[1] += w * w * readLin(s.dl[1], s.dlSize, s.dlW, d);
        ph += 1.0f / len;
        if (ph >= 1.0f) {
          ph -= 1.0f;
          len = L;  // new chunk length applies at the grain boundary (window = 0)
        }
      }
      const float fb = 0.75f * y * (0.9f + 0.1f * m);
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedL + fb * o[1]));
      s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedR + fb * o[0]));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      wetL = 0.65f * o[0];
      wetR = 0.65f * o[1];
      break;
    }
    case X_SPRING: {
      const float t60s = 0.6f * fastExp2(x * 2.415f);
      const float Ls[2] = {0.037f * sr, 0.043f * sr};
      const float aLp = lpAlpha(4200.0f, sr);
      const float in2[2] = {feedL + 0.3f * feedR, feedR + 0.3f * feedL};
      float o[2];
      for (int c = 0; c < 2; ++c) {
        const float dly = minf(Ls[c], static_cast<float>(s.spSize - 4));
        const float g = fastExp2(-9.96578f * dly / (t60s * sr));
        int rp = s.spW - static_cast<int>(dly);
        if (rp < 0) rp += s.spSize;
        float v = s.sp[c][static_cast<size_t>(rp)];
        // dispersion: cascade of first-order all-passes -> the chirpy "boing"
        for (int j = 0; j < 12; ++j) {
          const float a = j < 8 ? 0.62f : -0.45f;
          const float yv = a * v + s.ap2[c][j];
          s.ap2[c][j] = flush(v - a * yv);
          v = yv;
        }
        s.z[c][0] = flush(s.z[c][0] + (v - s.z[c][0]) * aLp);
        s.z[c][1] = flush(s.z[c][1] + (s.z[c][0] - s.z[c][1]) * 0.01f);
        const float tone = s.z[c][0] - s.z[c][1];
        s.sp[c][static_cast<size_t>(s.spW)] = flush(clampf(0.5f * in2[c] + g * tone, -4.0f, 4.0f));
        o[c] = tone;
      }
      if (++s.spW >= s.spSize) s.spW = 0;
      wetL = 1.1f * y * o[0];
      wetR = 1.1f * y * o[1];
      break;
    }
    case X_GATED:
    case X_PLATE: {
      float in = 0.5f * (feedL + feedR);
      float oL, oR;
      if (T == X_PLATE) {
        fdnTick(s, in, 0.6f * fastExp2(x * 3.06f), 0.72f, oL, oR);
        wetL = y * oL;
        wetR = y * oR;
      } else {
        // gate keyed by input hits: opens on onsets, held for the gate time
        const float lev = std::fabs(in);
        s.detEnv = flush(s.detEnv + (lev - s.detEnv) * (lev > s.detEnv ? 0.2f : 0.0015f));
        s.detPrev = flush(s.detPrev + (lev - s.detPrev) * 0.0002f);
        if (s.detEnv > 2.0f * s.detPrev + 0.01f) s.gateHold = (0.08f + 0.52f * x) * sr;
        const float target = s.gateHold > 0.0f ? 1.0f : 0.0f;
        if (s.gateHold > 0.0f) s.gateHold -= 1.0f;
        s.gateEnv = flush(s.gateEnv + (target - s.gateEnv) * (target > s.gateEnv ? 0.02f : 0.004f) * 48000.0f * inv);
        fdnTick(s, in, 2.4f, 0.68f, oL, oR);
        wetL = 1.5f * y * s.gateEnv * oL;
        wetR = 1.5f * y * s.gateEnv * oR;
      }
      break;
    }
    case X_TAPESTOP:
    case X_BRAKE: {
      // live input always recorded; the read head slows from the touch on
      s.dl[0][static_cast<size_t>(s.dlW)] = inL;
      s.dl[1][static_cast<size_t>(s.dlW)] = inR;
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      ++s.tapeWrite;
      if (s.armed) {
        s.armed = false;
        s.tapePos = static_cast<double>(s.tapeWrite - 1);
        s.tapeT = 0.0f;
        s.tapeV = 1.0f;
        s.tapeLp[0] = inL;
        s.tapeLp[1] = inR;
      }
      float v;
      if (T == X_TAPESTOP) {
        const float Ts = 0.08f * fastExp2(x * 4.64f) * sr;
        const float vEnd = 1.0f - y;
        const float pr = minf(s.tapeT / Ts, 1.0f);
        v = vEnd + (1.0f - vEnd) * (1.0f - pr) * (1.0f - pr);
      } else {
        const float Ts = 0.06f * fastExp2(x * 4.64f) * sr;
        if (s.tapeT < Ts) {
          v = 1.0f - s.tapeT / Ts;
        } else {
          const float P = maxf(noteSeconds(s.bpm, 1.0f / 16.0f) * sr, 64.0f);
          v = 3.0f * y * sin2pi((s.tapeT - Ts) / P);
        }
      }
      s.tapeT += 1.0f;
      s.tapePos += static_cast<double>(v);
      double lag = static_cast<double>(s.tapeWrite - 1) - s.tapePos;
      const double maxLag = static_cast<double>(s.dlSize - 16);
      if (lag > maxLag) {
        s.tapePos += lag - maxLag;
        lag = maxLag;
      }
      if (lag < 1.0) {
        s.tapePos -= 1.0 - lag;
        lag = 1.0;
      }
      // speed-dependent level and tone (heads lose highs as the tape slows)
      const float av = std::fabs(v);
      if ((s.ctl++ & 15) == 0) s.tapeV = lpAlpha(150.0f + 17000.0f * minf(av, 1.0f), sr);
      const float gain = minf(1.0f, av * (T == X_TAPESTOP ? 2.5f : 2.0f));
      const float rl = headRead(s, 0, static_cast<float>(lag)), rr = headRead(s, 1, static_cast<float>(lag));
      s.tapeLp[0] = flush(s.tapeLp[0] + (rl - s.tapeLp[0]) * s.tapeV);
      s.tapeLp[1] = flush(s.tapeLp[1] + (rr - s.tapeLp[1]) * s.tapeV);
      outL = s.tapeLp[0] * gain;
      outR = s.tapeLp[1] * gain;
      break;
    }
    case X_FLTDLY: {
      s.delayT.target = clampf(noteSeconds(s.bpm, 3.0f / 16.0f) * sr, 4.0f, static_cast<float>(s.dlSize - 8));
      const float d = s.delayT.next();
      if ((s.ctl++ & 3) == 0) {
        const float g = Svf::gFor(150.0f * fastExp2(x * 6.5f), sr);
        for (int c = 0; c < 2; ++c) s.s[c][0].setG(g, 1.1f);
      }
      const float dl[2] = {readLin(s.dl[0], s.dlSize, s.dlW, d), readLin(s.dl[1], s.dlSize, s.dlW, d)};
      const float fb = 0.86f * y * (0.6f + 0.4f * m);  // x LP peak (Q 0.9) stays < 1
      float lp[2];
      for (int c = 0; c < 2; ++c) lp[c] = s.s[c][0].tick(dl[c]);
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedL + fb * lp[1]));
      s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedR + fb * lp[0]));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      wetL = 0.65f * lp[0];
      wetR = 0.65f * lp[1];
      break;
    }
    case X_SLICER: {
      const int idx = clampi(static_cast<int>(x * 4.999f), 0, 4);
      const float P = maxf(noteSeconds(s.bpm, kSliceDiv[idx]) * sr, 32.0f);
      if (s.armed) {
        s.armed = false;
        s.g[1] = 0.0f;
        s.g[2] = 1.0f;
      }
      const float duty = 0.15f + 0.75f * y;
      const float ph = s.g[1] / P;
      const float target = ph < duty ? 1.0f : 0.0f;
      s.g[1] += 1.0f;
      if (s.g[1] >= P) s.g[1] -= P;
      s.g[2] += (target - s.g[2]) * (1.0f - tau(0.0015f, sr));
      outL = inL * s.g[2];
      outR = inR * s.g[2];
      break;
    }
    case X_BITRUSH: {
      if (s.armed) {
        s.armed = false;
        s.g[3] = 0.0f;  // time
        s.g[4] = 0.0f;  // hold accumulator
      }
      if ((s.ctl++ & 15) == 0) {
        const float rise = maxf(noteSeconds(s.bpm, 0.25f) * 0.5f * fastExp2(x * 4.0f) * sr, 64.0f);
        const float pr = minf(s.g[3] / rise, 1.0f);
        const float I = pr * pr * (0.2f + 0.8f * y);
        s.g[5] = fastExp2(15.0f - 13.0f * I);        // quantiser levels (16 bit .. 3 bit)
        s.g[6] = 1.0f / (1.0f + 40.0f * I * I);      // hold rate
      }
      s.g[3] += 1.0f;
      s.g[4] += s.g[6];
      if (s.g[4] >= 1.0f) {
        s.g[4] -= std::floor(s.g[4]);
        const float lv = s.g[5];
        s.z[0][0] = std::floor(clampf(inL, -1.0f, 1.0f) * lv + 0.5f) / lv;
        s.z[1][0] = std::floor(clampf(inR, -1.0f, 1.0f) * lv + 0.5f) / lv;
      }
      outL = s.z[0][0];
      outR = s.z[1][0];
      break;
    }
    case X_CLOUD: {
      s.dl[0][static_cast<size_t>(s.dlW)] = feedL;
      s.dl[1][static_cast<size_t>(s.dlW)] = feedR;
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      const float len = (0.03f + 0.22f * x) * sr;
      const float scatter = (0.05f + 0.6f * x) * sr;
      float gl = 0.0f, grr = 0.0f;
      for (int k = 0; k < 8; ++k) {
        float* g = s.gr[k];
        if (g[1] <= 0.0f || g[0] >= 1.0f) {  // spawn
          if (g[0] >= 1.0f) g[0] -= 1.0f;
          const float u = s.noise.uni();
          float ratio = semis(s.noise.next() * 0.15f * (1.0f + y));
          if (u < 0.35f * y) ratio *= 2.0f;
          else if (u < 0.5f * y) ratio *= 0.5f;
          const float l = len * (0.6f + 0.8f * s.noise.uni());
          g[1] = 1.0f / maxf(l, 32.0f);
          g[3] = ratio;
          g[2] = l * maxf(ratio - 1.0f, 0.0f) + 4.0f + scatter * s.noise.uni();  // start delay (behind the write head)
          const float pan = s.noise.uni();
          g[4] = std::sqrt(1.0f - pan);
          g[5] = std::sqrt(pan);
        }
        const float t = g[0] / g[1];  // samples since grain start
        const float d = minf(g[2] + t * (1.0f - g[3]), static_cast<float>(s.dlSize - 8));
        const float v = 0.5f * (readLin(s.dl[0], s.dlSize, s.dlW, maxf(d, 2.0f)) + readLin(s.dl[1], s.dlSize, s.dlW, maxf(d, 2.0f)));
        const float w = sin2pi(0.5f * g[0]);
        gl += w * w * v * g[4];
        grr += w * w * v * g[5];
        g[0] += g[1];
      }
      const float wet = 0.35f + 0.55f * y;
      wetL = 0.55f * wet * gl;
      wetR = 0.55f * wet * grr;
      break;
    }
    default:
      break;
  }
  (void)inv;
}

#include "dsp_mfx_v3.inc"
static_assert(sizeof(kFxParams) / sizeof(kFxParams[0]) == sizeof(kMfxNames) / sizeof(kMfxNames[0]),
              "every MFX type needs parameter names");

}  // namespace mfx_detail


int mfxCount() { using namespace mfx_detail; return kMfxCount; }
const char* mfxName(int type) { using namespace mfx_detail; return (type >= 0 && type < kMfxCount) ? kMfxNames[type] : ""; }

void MasterFx::prepare(double sampleRate, int maxBlock) { using namespace mfx_detail;
  auto& s = s_;
  s.sr = clampf(static_cast<float>(sampleRate), 8000.0f, 384000.0f);
  s.maxBlock = std::max(1, maxBlock);
  s.dlSize = static_cast<int>(s.sr * kDelaySeconds) + 8;
  s.psSize = static_cast<int>(s.sr * kPsSeconds) + 8;
  for (int c = 0; c < 2; ++c) {
    s.dl[c].assign(static_cast<size_t>(s.dlSize), 0.0f);
    s.ps[c].assign(static_cast<size_t>(s.psSize), 0.0f);
  }
  s.rvMax = static_cast<int>(0.080f * s.sr) + 8;
  for (int i = 0; i < 8; ++i) s.rv[i].assign(static_cast<size_t>(s.rvMax), 0.0f);
  for (int i = 0; i < 4; ++i) {
    s.apLen[i] = std::max(4, static_cast<int>(kApMs[i] * 0.001f * s.sr));
    s.ap[i].assign(static_cast<size_t>(s.apLen[i]), 0.0f);
  }
  s.spSize = static_cast<int>(s.sr * kSpringSeconds) + 8;
  for (int c = 0; c < 2; ++c) s.sp[c].assign(static_cast<size_t>(s.spSize), 0.0f);
  s.onMix.setTime(0.008f, s.sr);
  s.typeFade.setTime(0.005f, s.sr);
  s.xs.setTime(0.03f, s.sr);
  s.ys.setTime(0.03f, s.sr);
  s.delayT.setTime(0.08f, s.sr);
  s.noise.seed(0x5EED1234u);
  s.xs.snap(s.x);
  s.ys.snap(s.y);
  reset();
}

void MasterFx::reset() { using namespace mfx_detail;
  auto& s = s_;
  s.type = s.pendingType;
  s.delayT.target = 0.25f * s.sr;
  clearState(s);
  s.onMix.snap(s.on ? 1.0f : 0.0f);
  s.typeFade.snap(1.0f);
  s.xs.snap(s.xs.target);
  s.ys.snap(s.ys.target);
  s.armed = s.on;
}

void MasterFx::restart() { using namespace mfx_detail;
  auto& s = s_;
  s.type = s.pendingType;
  s.delayT.target = 0.25f * s.sr;
  clearState(s, false);
  s.onMix.snap(s.on ? 1.0f : 0.0f);
  s.typeFade.snap(1.0f);
  s.xs.snap(s.xs.target);
  s.ys.snap(s.ys.target);
  s.armed = s.on;
  s.noise.seed(0x5EED1234u);
  s.rollStart = 0;
  s.freezePoint = 0;
  s.sinceOnset = 0;
  s.psW = 0;
  s.spW = 0;
}

bool MasterFx::parkable() const { using namespace mfx_detail;
  if (!s_.on) return true;
  switch (s_.pendingType) {
    case X_ROLL: case X_FREEZE: case X_PUMP: case X_SLICER: case X_BITRUSH: case X_TAPESTOP: case X_BRAKE:
      return false;
    default: return s_.type == s_.pendingType;
  }
}

void MasterFx::setType(int type) { using namespace mfx_detail; s_.pendingType = clampi(type, 0, kMfxCount - 1); }

void MasterFx::setOn(bool on) { using namespace mfx_detail;
  if (on && !s_.on) s_.armed = true;  // roll / freeze / pump start on the press
  s_.on = on;
  s_.onMix.target = on ? 1.0f : 0.0f;
}

void MasterFx::setXY(float x, float y) { using namespace mfx_detail;
  s_.x = clampf(finiteOr(x, 0.5f), 0.0f, 1.0f);
  s_.y = clampf(finiteOr(y, 0.5f), 0.0f, 1.0f);
  s_.xs.target = s_.x;
  s_.ys.target = s_.y;
}

void MasterFx::setChainInput(const float* l, const float* r) {
  s_.chainL = l;
  s_.chainR = r ? r : l;
}
bool MasterFx::isOn() const { return s_.on; }
const char* mfxParamName(int type, int which) { using namespace mfx_detail;
  if (type < 0 || type >= kMfxCount || (which != 1 && which != 2)) return "";
  return which == 1 ? kFxParams[type].p1 : kFxParams[type].p2;
}
int mfxParamUnit(int type, int which) { using namespace mfx_detail;
  const FxParamInfo& p = kFxParams[clampi(type, 0, kMfxCount - 1)];
  return which == 2 ? p.u2 : p.u1;
}

void MasterFx::setTempo(float bpm) { using namespace mfx_detail; s_.bpm = clampf(finiteOr(bpm, 120.0f), 20.0f, 300.0f); }

namespace mfx_detail {
// Types whose complete state is {dl[0..1], z[c][0..1] / v3[c][0], delayT} and
// that have no free-running modulators, counters or noise.
inline bool idleType(int t) noexcept {
  return t == X_DELAY || t == X_PINGPONG || t == X_DOTTED || t == X_MULTITAP || t == X_SHORTDLY || t == X_LRDLY;
}
// Smoother at a fixed point: next() would not change it.
inline bool fixedPoint(const du::Smooth& m) noexcept { return m.cur + (m.target - m.cur) * m.coef == m.cur; }
inline bool filterStateZero(const MfxState& s, int t) noexcept {
  if (t == X_LRDLY) return s.v3[0][0] == 0.0f && s.v3[1][0] == 0.0f;
  if (t == X_SHORTDLY) return true;
  return s.z[0][0] == 0.0f && s.z[0][1] == 0.0f && s.z[1][0] == 0.0f && s.z[1][1] == 0.0f;
}
// Skipping a block == processing it: state all zero (quiet), every smoother at
// a fixed point and the in-loop delay target unchanged (same x, same tempo).
inline bool canSkip(const MfxState& s) noexcept {
  return s.idleSkip && s.quiet && s.type == s.pendingType && s.type == s.quietType && s.bpm == s.quietBpm &&
         fixedPoint(s.onMix) && fixedPoint(s.typeFade) && fixedPoint(s.xs) && fixedPoint(s.ys) &&
         fixedPoint(s.delayT);
}
// After a processed block of type t: were all n delay-line writes zero?
inline void trackQuiet(MfxState& s, int t, int n) noexcept {
  if (!s.idleSkip || !idleType(t) || s.type != t || s.pendingType != t) {
    s.quiet = false;
    s.quietRun = 0;
    return;
  }
  bool zero = filterStateZero(s, t);
  for (int k = 1; zero && k <= n; ++k) {
    int idx = s.dlW - k;
    if (idx < 0) idx += s.dlSize;
    zero = s.dl[0][static_cast<size_t>(idx)] == 0.0f && s.dl[1][static_cast<size_t>(idx)] == 0.0f;
  }
  s.quietRun = zero ? s.quietRun + n : 0;
  s.quiet = s.quietRun >= s.dlSize;  // the whole line was rewritten with zeros
  if (s.quiet) {
    s.quietType = t;
    s.quietBpm = s.bpm;
  }
}
}  // namespace mfx_detail

void MasterFx::setIdleSkip(bool on) {
  s_.idleSkip = on;
  if (!on) {
    s_.quiet = false;
    s_.quietRun = 0;
  }
}
int64_t MasterFx::skippedBlocks() const { return s_.skippedBlocks; }

void MasterFx::process(float* l, float* r, int n) { using namespace mfx_detail;
  auto& s = s_;
  if (s.chainL) {  // v3 chain: own send bus + upstream slot output
    if (n > 0)
      for (int i = 0; i < n; ++i) {
        l[i] += s.chainL[i];
        r[i] += s.chainR[i];
      }
    s.chainL = s.chainR = nullptr;
  }
  if (n <= 0 || s.dlSize <= 0) return;
  if (canSkip(s)) {
    // Off (mix exactly 0): output = input whatever the input is. On: the
    // output of a zero state is the (silent) input itself.
    bool silent = s.onMix.cur == 0.0f && s.onMix.target == 0.0f;
    if (!silent) {
      silent = true;
      for (int i = 0; i < n && silent; ++i) silent = l[i] == 0.0f && r[i] == 0.0f;
    }
    if (silent) {
      // The write head still advances (readLin's interpolation fraction is
      // computed from the absolute index): equivalent to writing n zeros
      // into an all-zero line.
      s.dlW += n;
      while (s.dlW >= s.dlSize) s.dlW -= s.dlSize;
      ++s.skippedBlocks;
      return;
    }
  }

  // type change: fade out, switch + clear, fade in
  if (s.pendingType != s.type) {
    s.typeFade.target = 0.0f;
    if (s.typeFade.cur < 1.0e-3f) {
      s.type = s.pendingType;
      clearState(s);
      s.armed = s.on;
      s.typeFade.target = 1.0f;
    }
  }

  const float sr = s.sr, inv = 1.0f / sr;
  const int T = s.type;
  const bool timeBased = isTimeBased(T);
  const float aDelay = lpAlpha(6000.0f, sr), aTape = lpAlpha(3200.0f, sr);
  const float tapeGlide = 1.0f - tau(0.25f, sr), aPump = lpAlpha(150.0f, sr);
  const float duckAtt = 1.0f - tau(0.002f, sr);

  for (int i = 0; i < n; ++i) {
    const float m = s.onMix.next();
    const float x = s.xs.next(), y = s.ys.next();
    const float tf = s.typeFade.next();
    const float inL = l[i], inR = r[i];
    float outL = inL, outR = inR;           // whole-bus "processed" signal
    float wetL = 0.0f, wetR = 0.0f;         // time-based wet signal
    const float feedL = inL * m, feedR = inR * m;

    switch (T) {
      case X_DELAY:
      case X_PINGPONG: {
        const int idx = clampi(static_cast<int>(x * 7.999f), 0, 7);
        s.delayT.target = clampf(noteSeconds(s.bpm, kDelayDiv[idx]) * sr, 4.0f, static_cast<float>(s.dlSize - 8));
        const float d = s.delayT.next();
        const float dlL = readLin(s.dl[0], s.dlSize, s.dlW, d);
        const float dlR = readLin(s.dl[1], s.dlSize, s.dlW, d);
        const float fb = 0.92f * y * (0.9f + 0.1f * m);  // released: tails still ring, but always decay
        const float a = aDelay;
        float f[2] = {dlL, dlR};
        for (int c = 0; c < 2; ++c) {
          s.z[c][0] = flush(s.z[c][0] + (f[c] - s.z[c][0]) * a);   // damping
          s.z[c][1] = flush(s.z[c][1] + (s.z[c][0] - s.z[c][1]) * 0.008f);  // HP state
          f[c] = s.z[c][0] - s.z[c][1];
        }
        if (T == X_DELAY) {
          s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedL + fb * f[0]));
          s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedR + fb * f[1]));
        } else {
          s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(0.5f * (feedL + feedR) + fb * f[1]));
          s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(fb * f[0]));
        }
        if (++s.dlW >= s.dlSize) s.dlW = 0;
        wetL = 0.55f * dlL;
        wetR = 0.55f * dlR;
        break;
      }
      case X_TAPE: {
        const float target = clampf(0.06f * std::exp2(x * 4.3f) * sr, 8.0f, static_cast<float>(s.dlSize) * 0.6f);
        s.tapeD += (target - s.tapeD) * tapeGlide;
        s.lfo += 0.55f * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        s.lfo2 += 6.3f * inv;
        if (s.lfo2 >= 1.0f) s.lfo2 -= 1.0f;
        const float mod = 1.0f + 0.0025f * sin2pi(s.lfo) + 0.0004f * sin2pi(s.lfo2);
        const float d = s.tapeD * mod;
        const float dlL = readLin(s.dl[0], s.dlSize, s.dlW, d);
        const float dlR = readLin(s.dl[1], s.dlSize, s.dlW, minf(d * 1.015f, static_cast<float>(s.dlSize - 8)));
        const float fb = 1.08f * y * (0.75f + 0.25f * m);  // may self-oscillate only while held
        const float a = aTape;
        float f[2] = {dlL, dlR};
        for (int c = 0; c < 2; ++c) {
          s.z[c][0] = flush(s.z[c][0] + (f[c] - s.z[c][0]) * a);
          s.z[c][1] = flush(s.z[c][1] + (s.z[c][0] - s.z[c][1]) * 0.012f);
          f[c] = s.z[c][0] - s.z[c][1];
        }
        s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(1.2f * (feedL + fb * f[0])) * 0.85f);
        s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(1.2f * (feedR + fb * f[1])) * 0.85f);
        if (++s.dlW >= s.dlSize) s.dlW = 0;
        wetL = 0.6f * dlL;
        wetR = 0.6f * dlR;
        break;
      }
      case X_HALL:
      case X_ROOM:
      case X_SHIMMER: {
        if (--s.ctl <= 0) {
          s.ctl = 32;
          float t60s;
          if (T == X_HALL) t60s = 1.2f * std::exp2(x * 2.7f);
          else if (T == X_ROOM) t60s = 0.25f * std::exp2(x * 2.6f);
          else t60s = 2.0f * std::exp2(x * 1.6f);
          if (std::fabs(t60s - s.rvT60) > 1.0e-3f) {
            s.rvT60 = t60s;
            for (int k = 0; k < 8; ++k)
              s.rvGain[k] = std::pow(10.0f, -3.0f * static_cast<float>(s.rvLen[k]) / (t60s * sr));
          }
        }
        float in = 0.5f * (feedL + feedR);
        if (T == X_SHIMMER) {
          float shL, shR;
          pitchShift(s, s.g[0], s.g[0], 2.0f, 0.05f, shL, shR);
          in += 0.3f * (0.5f + 0.5f * m) * fastTanh(shL);
        }
        // input diffusion
        for (int k = 0; k < 4; ++k) {
          std::vector<float>& b = s.ap[k];
          const float bo = b[static_cast<size_t>(s.apW[k])];
          const float v = in + 0.62f * bo;
          b[static_cast<size_t>(s.apW[k])] = flush(v);
          in = bo - 0.62f * v;
          if (++s.apW[k] >= s.apLen[k]) s.apW[k] = 0;
        }
        float v[8];
        float sum = 0.0f;
        for (int k = 0; k < 8; ++k) {
          const int len = s.rvLen[k];
          int rp = s.rvW[k] - len;
          if (rp < 0) rp += s.rvMax;
          const float o = s.rv[k][static_cast<size_t>(rp)];
          s.rvLp[k] = flush(s.rvLp[k] + (o - s.rvLp[k]) * s.rvA);
          v[k] = s.rvLp[k] * s.rvGain[k];
          sum += v[k];
        }
        const float hh = 0.25f * sum;
        for (int k = 0; k < 8; ++k) {
          const float u = v[k] - hh + ((k & 1) ? -in : in);
          s.rv[k][static_cast<size_t>(s.rvW[k])] = flush(clampf(u, -4.0f, 4.0f));
          if (++s.rvW[k] >= s.rvMax) s.rvW[k] = 0;
        }
        const float oL = 0.45f * (v[0] - v[2] + v[4] - v[6] + 0.5f * (v[1] + v[5]));
        const float oR = 0.45f * (v[1] - v[3] + v[5] - v[7] + 0.5f * (v[2] + v[6]));
        s.g[0] = 0.5f * (oL + oR);
        const float mix = y;
        wetL = mix * oL;
        wetR = mix * oR;
        break;
      }
      case X_LPF:
      case X_HPF:
      case X_BPF: {
        if ((s.ctl++ & 3) == 0) {
          float hz, k1, k2;
          if (T == X_LPF) {
            hz = 20.0f * std::exp2(x * 9.966f);
            k1 = 1.0f;
            k2 = 1.6f - 1.55f * y;
          } else if (T == X_HPF) {
            hz = 20.0f * std::exp2(x * 9.3f);
            k1 = 1.0f;
            k2 = 1.6f - 1.55f * y;
          } else {
            hz = 60.0f * std::exp2(x * 7.4f);
            k1 = 1.4f - 1.3f * y;
            k2 = k1;
          }
          const float g = Svf::gFor(hz, sr);
          for (int c = 0; c < 2; ++c) {
            s.s[c][0].setG(g, k1);
            s.s[c][1].setG(g, k2);
          }
        }
        float in2[2] = {inL, inR};
        float o[2];
        for (int c = 0; c < 2; ++c) {
          s.s[c][0].tick(in2[c]);
          if (T == X_LPF) {
            s.s[c][1].tick(s.s[c][0].lp);
            o[c] = s.s[c][1].lp;
          } else if (T == X_HPF) {
            s.s[c][1].tick(s.s[c][0].hp);
            o[c] = s.s[c][1].hp;
          } else {
            o[c] = 1.6f * s.s[c][0].bp * s.s[c][0].k;
          }
        }
        outL = o[0];
        outR = o[1];
        break;
      }
      case X_LOFI: {
        const float span = std::log2(maxf(sr / 800.0f, 1.0f));
        const float rate = std::exp2((x - 1.0f) * span);  // 800 Hz .. full rate
        const float levels = std::exp2(15.0f - 14.0f * y) * 0.5f;
        s.g[1] += rate;
        if (s.g[1] >= 1.0f) {
          s.g[1] -= std::floor(s.g[1]);
          s.z[0][0] = std::floor(clampf(inL, -1.0f, 1.0f) * levels + 0.5f) / levels;
          s.z[1][0] = std::floor(clampf(inR, -1.0f, 1.0f) * levels + 0.5f) / levels;
        }
        outL = s.z[0][0];
        outR = s.z[1][0];
        break;
      }
      case X_CHORUS: {
        const float rate = 0.05f * std::exp2(x * 7.0f);
        s.lfo += rate * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        const float yy = y * y * (3.0f - 2.0f * y);
        const float base = lerp(0.015f, 0.0025f, yy), depth = lerp(0.004f, 0.0018f, yy);
        const float fb = clampf((y - 0.45f) * 1.5f, 0.0f, 0.82f);
        float in2[2] = {inL, inR};
        float o[2];
        for (int c = 0; c < 2; ++c) {
          const float d = (base + depth * sin2pi(s.lfo + (c ? 0.25f : 0.0f))) * sr;
          const float del = readLin(s.ps[c], s.psSize, s.psW, maxf(d, 2.0f));
          s.ps[c][static_cast<size_t>(s.psW)] = flush(clampf(in2[c] + fb * del, -4.0f, 4.0f));
          o[c] = 0.7f * in2[c] + 0.6f * del;
        }
        if (++s.psW >= s.psSize) s.psW = 0;
        outL = o[0];
        outR = o[1];
        break;
      }
      case X_PHASER: {
        const float rate = 0.05f * std::exp2(x * 7.3f);
        s.lfo += rate * inv;
        if (s.lfo >= 1.0f) s.lfo -= 1.0f;
        if ((s.ctl++ & 7) == 0) {
          for (int c = 0; c < 2; ++c) {
            const float mm = 0.5f + 0.5f * sin2pi(s.lfo + (c ? 0.25f : 0.0f));
            const float hz = 200.0f * fastExp2(mm * (2.0f + 3.0f * y));
            const float t = tanPi(minf(hz, 0.45f * sr) / sr);
            s.z[c][7] = (t - 1.0f) / (t + 1.0f);
          }
        }
        const float fb = 0.75f * y;
        float in2[2] = {inL, inR};
        float o[2];
        for (int c = 0; c < 2; ++c) {
          const float a = s.z[c][7];
          float v = in2[c] + fb * s.z[c][6];
          for (int k = 0; k < 6; ++k) {
            float& st = s.g[c * 6 + k];
            const float yv = a * v + st;
            st = flush(v - a * yv);
            v = yv;
          }
          s.z[c][6] = flush(clampf(v, -2.0f, 2.0f));
          o[c] = 0.6f * (in2[c] + v);
        }
        outL = o[0];
        outR = o[1];
        break;
      }
      case X_ROLL: {
        // g[7] = repetition, g[8] = phase in samples, g[9] = current slice
        const float quarter = minf(noteSeconds(s.bpm, 0.25f) * sr, static_cast<float>(s.dlSize - 8));
        const int idx = clampi(static_cast<int>(x * 4.999f), 0, 4);
        const float target = maxf(minf(noteSeconds(s.bpm, kRollDiv[idx]) * sr, quarter), 16.0f);
        if (s.armed) {
          s.armed = false;
          s.rollStart = s.dlW;
          s.rollT = 0;
          s.rollActive = true;
          s.g[7] = 0.0f;
          s.g[8] = 0.0f;
          s.g[9] = target;
        }
        if (!s.rollActive || static_cast<float>(s.rollT) < quarter) {
          s.dl[0][static_cast<size_t>(s.dlW)] = inL;
          s.dl[1][static_cast<size_t>(s.dlW)] = inR;
          if (++s.dlW >= s.dlSize) s.dlW = 0;
        }
        if (s.rollActive) {
          const float slice = s.g[9];
          const float ph = s.g[8];
          const float rep = s.g[7];
          const float fadeLen = maxf(0.0015f * sr, 1.0f);
          float gain = clampf(minf((ph + 1.0f) / fadeLen, (slice - ph) / fadeLen), 0.0f, 1.0f);
          if (rep < 1.0f && ph < fadeLen) gain = 1.0f;  // seamless entry (first pass is live)
          const float decay = y > 0.7f ? std::pow(1.0f - (y - 0.7f) * 1.5f, rep) : 1.0f;
          const int rp = wrapIdx(s.rollStart + static_cast<int>(ph), s.dlSize);
          const float mix = minf(1.0f, y / 0.7f);
          outL = lerp(inL, s.dl[0][static_cast<size_t>(rp)] * gain * decay, mix);
          outR = lerp(inR, s.dl[1][static_cast<size_t>(rp)] * gain * decay, mix);
          ++s.rollT;
          s.g[8] += 1.0f;
          if (s.g[8] >= slice) {  // slice changes are applied at repetition boundaries (gain is 0 there)
            s.g[8] = 0.0f;
            s.g[7] += 1.0f;
            s.g[9] = target;
          }
          if (!s.on && m < 1.0e-3f) s.rollActive = false;
        }
        break;
      }
      case X_PITCHDLY: {
        s.delayT.target = clampf(noteSeconds(s.bpm, 0.125f) * sr, 4.0f, static_cast<float>(s.dlSize - 8));
        const float d = s.delayT.next();
        const float dlL = readLin(s.dl[0], s.dlSize, s.dlW, d);
        const float dlR = readLin(s.dl[1], s.dlSize, s.dlW, d);
        const float semi = std::floor((x - 0.5f) * 24.0f + 0.5f);
        float shL, shR;
        pitchShift(s, dlL, dlR, semis(semi), 0.07f, shL, shR);
        const float fb = 0.85f * y * (0.9f + 0.1f * m);
        s.dl[0][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedL + fb * shL));
        s.dl[1][static_cast<size_t>(s.dlW)] = flush(fastTanh(feedR + fb * shR));
        if (++s.dlW >= s.dlSize) s.dlW = 0;
        wetL = 0.6f * shL;
        wetR = 0.6f * shR;
        break;
      }
      case X_PUMP: {
        const float P = maxf(noteSeconds(s.bpm, 0.25f) * sr, 64.0f);
        if (s.armed) {
          s.armed = false;
          s.g[1] = 0.0f;
        }
        // kick-onset re-sync (low band)
        const float mono = 0.5f * (inL + inR);
        s.z[0][0] = flush(s.z[0][0] + (mono - s.z[0][0]) * aPump);
        const float lv = std::fabs(s.z[0][0]);
        s.detEnv = flush(s.detEnv + (lv - s.detEnv) * (lv > s.detEnv ? 0.05f : 0.0005f));
        s.g[5] = flush(s.g[5] + (lv - s.g[5]) * 0.00005f);
        if (s.g[1] > 0.6f * P && s.detEnv > 2.0f * s.g[5] && s.detEnv > 0.05f) s.g[1] = 0.0f;
        const float frac = s.g[1] / P;
        s.g[1] += 1.0f;
        if (s.g[1] >= P) s.g[1] -= P;
        const float rel = 0.15f + 0.75f * x;
        float sh = minf(1.0f, frac / rel);
        sh = sh * sh * (3.0f - 2.0f * sh);
        const float gain = 1.0f - 0.94f * y * (1.0f - sh);
        s.duckEnv += (gain - s.duckEnv) * (gain < s.duckEnv ? duckAtt : 0.2f);
        outL = inL * s.duckEnv;
        outR = inR * s.duckEnv;
        break;
      }
      case X_FREEZE: {
        // g[12] = recorded samples (capped), g[13] = latched region length
        if (s.armed) {
          s.armed = false;
          s.frozen = true;
          s.freezePoint = s.dlW;
          s.grainPh[0] = 0.0f;
          s.grainPh[1] = 0.5f;
          s.grainStart[0] = s.grainStart[1] = -1.0f;
          s.g[10] = s.g[11] = 0.0f;
          s.g[13] = minf(minf(0.6f * sr, static_cast<float>(s.dlSize) * 0.5f), s.g[12]);
        }
        // Recording continues while frozen (no seams on quick re-freezes) until
        // it would reach the frozen region.
        const int guard = wrapIdx(s.freezePoint - static_cast<int>(s.g[13]) - 2, s.dlSize);
        if (!s.frozen || s.dlW != guard) {
          s.dl[0][static_cast<size_t>(s.dlW)] = inL;
          s.dl[1][static_cast<size_t>(s.dlW)] = inR;
          if (++s.dlW >= s.dlSize) s.dlW = 0;
          if (s.g[12] < static_cast<float>(s.dlSize)) s.g[12] += 1.0f;
        }
        if (s.frozen) {
          const float region = s.g[13];
          const float L = minf(0.02f * std::exp2(x * 3.9f) * sr, maxf(region * 0.5f, 16.0f));
          float gl = 0.0f, gr = 0.0f;
          for (int k = 0; k < 2; ++k) {
            float& gL = s.g[10 + k];
            if (s.grainStart[k] < 0.0f || gL <= 0.0f) {
              gL = L;
              s.grainStart[k] = maxf(region - gL, 0.0f) * s.noise.uni() + gL;
            }
            const float pos = s.grainPh[k] * gL;
            const int rp = wrapIdx(s.freezePoint - static_cast<int>(s.grainStart[k]) + static_cast<int>(pos), s.dlSize);
            const float w = sin2pi(0.5f * s.grainPh[k]);
            gl += w * w * s.dl[0][static_cast<size_t>(rp)];
            gr += w * w * s.dl[1][static_cast<size_t>(rp)];
            s.grainPh[k] += 1.0f / maxf(gL, 16.0f);
            if (s.grainPh[k] >= 1.0f) {
              s.grainPh[k] -= 1.0f;
              gL = L;
              s.grainStart[k] = maxf(region - gL, 0.0f) * s.noise.uni() + gL;
            }
          }
          const float mix = 0.25f + 0.75f * y;
          outL = lerp(inL, gl, mix);
          outR = lerp(inR, gr, mix);
          if (!s.on && m < 1.0e-3f) s.frozen = false;
        }
        break;
      }
      default:
        if (T >= X_SHORTDLY) processV3(s, T, inL, inR, feedL, feedR, x, y, m, outL, outR, wetL, wetR);
        else processV21(s, T, inL, inR, feedL, feedR, x, y, m, outL, outR, wetL, wetR);
        break;
    }

    float yl, yr;
    if (timeBased) {
      yl = inL + wetL;
      yr = inR + wetR;
    } else {
      yl = inL + m * (outL - inL);
      yr = inR + m * (outR - inR);
    }
    l[i] = inL + tf * (yl - inL);
    r[i] = inR + tf * (yr - inR);
  }
  trackQuiet(s, T, n);
}

}  // namespace dsp
}  // namespace pe
