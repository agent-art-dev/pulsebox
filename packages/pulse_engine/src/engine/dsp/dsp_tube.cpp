// dsp_tube.cpp — master "Tube Drive" stage (v3).
//
// Signal path per channel (on):
//   x -> [2x halfband up] -> [2x halfband up]  (4x rate)
//     -> stage 1: drive D, asymmetric biased sigmoid s(u + b1) - s(b1)   (even harmonics)
//     -> 18 Hz coupling high-pass (lets the stage-1 bias shift breathe = soft "sag")
//     -> stage 2: inverting, gain K2 = 1 + 2 g, bias b2                  (cascaded triode feel)
//     -> plate/Miller HF loss: one-pole LP 17 kHz .. 12 kHz (falls with gain)
//     -> [2x halfband down] -> [2x halfband down] -> DC blocker -> x makeup(g)
// s(x) = x / sqrt(1 + x^2) (smooth, odd; first-order ADAA on top of the 4x
// oversampling, antiderivative sqrt(1 + x^2)); both stages are normalised to unit
// small-signal slope, so the whole chain has unity small-signal gain and
// makeup(g) (table built in prepare from a -12 dBFS RMS sine) keeps the
// loudness of a typical mix within ~1 dB over the gain range (+0.8 dB at full
// drive: a valve stage should feel slightly hotter when pushed).
// Soft compression: a linked input envelope lowers the drive by up to 25 %
// on loud passages (program-dependent "sag").
//
// Gain map: D = 0.006 * 1000^(g^0.75): g 0 -> 0.006 (THD << 0.1 %), 0.3 -> 0.1,
// 0.5 -> 0.37, 1 -> 6 (heavy). On/off crossfades in 10 ms against a dry path
// delayed by the resampler latency (35 samples); fully off (after the fade) =
// bit-exact identity. Fully on: 35.25 samples latency (0.73 ms at 48 kHz).
#include "dsp_api.h"

#include <cmath>

#include "dsp_halfband.h"

namespace pe {
namespace dsp {
namespace tube_detail {

using namespace du;
using detail::TubeState;

constexpr float kB1 = 0.35f, kB2 = 0.22f;
constexpr int kLatency = 35;      // base-rate samples of the 4x resampling chain (35.25)
constexpr int kMakeupPoints = 33;

inline float sig(float x) noexcept { return x / std::sqrt(1.0f + x * x); }
inline float sigD(float x) noexcept {  // derivative
  const float q = 1.0f + x * x;
  return 1.0f / (q * std::sqrt(q));
}
// First-order antiderivative anti-aliasing of sig (F = sqrt(1 + v^2)), in
// double so the difference quotient stays exact for tiny steps.
inline float sigAdaa(float v, float& vPrev) noexcept {
  const double d = static_cast<double>(v) - static_cast<double>(vPrev);
  double y;
  if (std::fabs(d) < 1.0e-5) {
    const double m = 0.5 * (static_cast<double>(v) + vPrev);
    y = m / std::sqrt(1.0 + m * m);
  } else {
    y = (std::sqrt(1.0 + static_cast<double>(v) * v) - std::sqrt(1.0 + static_cast<double>(vPrev) * vPrev)) / d;
  }
  vPrev = v;
  return static_cast<float>(y);
}
inline float driveOf(float g) noexcept { return 0.006f * std::pow(1000.0f, std::pow(clampf(g, 0.0f, 1.0f), 0.75f)); }

struct Stage {  // static curve of the two stages (no filters) for gain g
  float D, K2, n1, n2;
  explicit Stage(float g) noexcept
      : D(driveOf(g)), K2(1.0f + 2.0f * g), n1(1.0f / sigD(kB1)), n2(1.0f / sigD(kB2)) {}
  float s1(float x, float d) const noexcept { return (sig(d * x + kB1) - sig(kB1)) * n1; }
  float s2(float y1) const noexcept { return (sig(-K2 * y1 + kB2) - sig(kB2)) * n2 / K2; }
};

// makeup[k] for g = k / 32 (static RMS compensation at a -12 dBFS RMS sine)
struct MakeupTable {
  float v[kMakeupPoints];
  MakeupTable() noexcept {
    for (int k = 0; k < kMakeupPoints; ++k) {
      const float g = static_cast<float>(k) / static_cast<float>(kMakeupPoints - 1);
      const Stage st(g);
      const float A = 0.355f;  // -12 dBFS RMS
      double si = 0.0, so = 0.0, mean = 0.0;
      constexpr int N = 512;
      float buf[N];
      for (int i = 0; i < N; ++i) {
        const float x = A * std::sin(6.283185307f * static_cast<float>(i) / N);
        const float y1 = st.s1(x, st.D) / st.D;  // unit small-signal slope per stage
        buf[i] = -st.s2(y1 * st.D) / st.D;
        mean += buf[i];
        si += static_cast<double>(x) * x;
      }
      mean /= N;
      for (int i = 0; i < N; ++i) so += (buf[i] - mean) * (buf[i] - mean);
      v[k] = static_cast<float>(std::sqrt(si / std::fmax(so, 1e-20))) * (1.0f + 0.1f * g);
    }
  }
};
inline const MakeupTable& makeupTable() {
  static const MakeupTable t;
  return t;
}
inline float makeupOf(float g) noexcept {
  const float p = clampf(g, 0.0f, 1.0f) * static_cast<float>(kMakeupPoints - 1);
  const int i = clampi(static_cast<int>(p), 0, kMakeupPoints - 2);
  const float fr = p - static_cast<float>(i);
  const MakeupTable& t = makeupTable();
  return t.v[i] + fr * (t.v[i + 1] - t.v[i]);
}

}  // namespace tube_detail

void TubeStage::prepare(double sampleRate, int maxBlock) { using namespace tube_detail;
  auto& s = s_;
  s.sr = clampf(static_cast<float>(sampleRate), 8000.0f, 384000.0f);
  s.maxBlock = maxBlock > 0 ? maxBlock : 256;
  s.gainS.setTime(0.03f, s.sr);
  s.mixStep = 1.0f / (0.010f * s.sr);  // linear 10 ms crossfade
  s.dcR = 1.0f - kTwoPi * 5.0f / s.sr;
  (void)hb::coefs();
  (void)makeupTable();
  s.gainS.snap(s.gain);
  reset();
}

void TubeStage::reset() { using namespace tube_detail;
  auto& s = s_;
  for (int c = 0; c < 2; ++c) {
    s.up1[c].clear();
    s.up2[c].clear();
    s.dn1[c].clear();
    s.dn2[c].clear();
    for (float& v : s.st[c]) v = 0.0f;
    s.st[c][2] = kB1;  // ADAA previous inputs at rest
    s.st[c][3] = kB2;
    s.dcX[c] = s.dcY[c] = 0.0f;
  }
  for (auto& c : s.dry)
    for (float& v : c) v = 0.0f;
  s.dryW = 0;
  s.env = 0.0f;
  s.meter = 0.0f;
  s.mixCur = s.on ? 1.0f : 0.0f;
  s.gainS.snap(s.gain);
}

void TubeStage::setGain(float gain) { s_.gain = du::clampf(du::finiteOr(gain, 0.3f), 0.0f, 1.0f); s_.gainS.target = s_.gain; }
void TubeStage::setOn(bool on) { s_.on = on; }
bool TubeStage::isOn() const { return s_.on; }
float TubeStage::meter() const { return s_.meter; }

void TubeStage::process(float* l, float* r, int n) { using namespace tube_detail;
  auto& s = s_;
  if (n <= 0) return;
  // fully off: exact identity (keep the dry delay line fed for a clean fade-in)
  const bool idle = !s.on && s.mixCur <= 0.0f;
  if (idle) {
    for (int i = 0; i < n; ++i) {
      s.dry[0][s.dryW] = l[i];
      s.dry[1][s.dryW] = r[i];
      if (++s.dryW >= 64) s.dryW = 0;
    }
    s.meter *= 0.9f;
    return;
  }
  const float* c = hb::coefs().c;
  const float sr4 = 4.0f * s.sr;
  const float aHp = 1.0f - std::exp(-kTwoPi * 18.0f / sr4);
  const float envA = 1.0f - tau(0.005f, s.sr), envR = 1.0f - tau(0.25f, s.sr);
  // control values at block rate (gain smoothed per block)
  for (int i = 0; i < n; ++i) s.gainS.next();
  const float g = s.gainS.cur;
  const Stage st(g);
  const float mk = makeupOf(g);
  const float aLp = 1.0f - std::exp(-kTwoPi * (17000.0f - 5000.0f * g) / sr4);
  const float sagAmt = 0.25f * g;
  float meterAcc = 0.0f;
  for (int i = 0; i < n; ++i) {
    s.mixCur = s.on ? minf(1.0f, s.mixCur + s.mixStep) : maxf(0.0f, s.mixCur - s.mixStep);
    const float m = s.mixCur;
    const float xl = l[i], xr = r[i];
    // linked envelope -> drive sag
    const float pk = maxf(std::fabs(xl), std::fabs(xr));
    s.env += (pk - s.env) * (pk > s.env ? envA : envR);
    const float D = st.D / (1.0f + sagAmt * minf(s.env * 2.0f, 2.0f));
    const float invD = 1.0f / st.D;
    float out[2];
    for (int k = 0; k < 2; ++k) {
      float* z = s.st[k];  // 0 coupling HP state, 1 HF LP state
      float u[4];
      float a0, a1;
      hb::interp(s.up1[k], k == 0 ? xl : xr, a0, a1, c);
      hb::interp(s.up2[k], a0, u[0], u[1], c);
      hb::interp(s.up2[k], a1, u[2], u[3], c);
      for (int j = 0; j < 4; ++j) {
        // stage 1 (ADAA): (sig(D u + b1) - sig(b1)) n1  ~ D * u for small u
        const float y1 = (sigAdaa(D * u[j] + kB1, z[2]) - sig(kB1)) * st.n1;
        z[0] += (y1 - z[0]) * aHp;                  // coupling capacitor (HP = y1 - lp)
        // stage 2 (ADAA, inverting, re-inverted): slope +1
        const float y2 = -(sigAdaa(-st.K2 * (y1 - z[0]) + kB2, z[3]) - sig(kB2)) * st.n2 / st.K2;
        z[1] += (y2 - z[1]) * aLp;
        u[j] = z[1] * invD;
      }
      const float b0 = hb::decim(s.dn1[k], u[0], u[1], c);
      const float b1 = hb::decim(s.dn1[k], u[2], u[3], c);
      float y = hb::decim(s.dn2[k], b0, b1, c);
      // DC blocker
      const float dcy = y - s.dcX[k] + s.dcR * s.dcY[k];
      s.dcX[k] = y;
      s.dcY[k] = flush(dcy);
      y = dcy * mk;
      // dry path delayed by the resampler latency (only audible during the fade)
      s.dry[k][s.dryW] = k == 0 ? xl : xr;
      int rp = s.dryW - kLatency;
      if (rp < 0) rp += 64;
      const float dry = s.dry[k][rp];
      out[k] = dry + m * (y - dry);
      z[0] = flush(z[0]);
      z[1] = flush(z[1]);
    }
    if (++s.dryW >= 64) s.dryW = 0;
    meterAcc += std::fabs(out[0] - xl) + std::fabs(out[1] - xr);
    l[i] = out[0];
    r[i] = out[1];
  }
  s.env = flush(s.env);
  for (int k = 0; k < 2; ++k) {
    hb::flushState(s.up1[k]);
    hb::flushState(s.up2[k]);
    hb::flushState(s.dn1[k]);
    hb::flushState(s.dn2[k]);
  }
  // meter: saturation amount ~ drive x level (0..1), smoothed
  const float target = clampf(st.D * minf(s.env, 1.0f) * 0.8f, 0.0f, 1.0f) * s.mixCur;
  s.meter += (target - s.meter) * 0.2f;
  (void)meterAcc;
}

}  // namespace dsp
}  // namespace pe
