// dsp_filter.cpp — part filter table. Coefficients are ramped linearly across
// each process() call from the previous to the new setParams() target, so
// control-rate updates (<= 32 samples) are zipper free. All types are stable
// for every cutoff/resonance; non-linear types are bounded by saturation.
//
// Mono fast path: oscillators write identical L/R for mono models, so while
// both input channels are identical and both channels' filter states are
// bit-identical, only channel 0 is computed and copied (bit-exact with the
// stereo computation, ~half the cost per voice).
//
//  #  name                cat  cutoff                 resonance
//  0  Off                  0   -                      -
//  1  LPF 12dB             1   cutoff                 Q 0.5 .. 25
//  2  LPF 24dB             1   cutoff                 ladder feedback
//  3  LPF Dirty            1   cutoff                 Q (saturated)
//  4  LPF 6dB              1   cutoff                 -
//  5  HPF 12dB             2   cutoff                 Q
//  6  HPF 24dB             2   cutoff                 Q (2nd section)
//  7  BPF Narrow           3   centre                 Q 2 .. 33
//  8  BPF Wide             3   centre                 Q
//  9  Notch                3   centre                 width
// 10  Comb                 3   pitch (delay 1/f)      feedback
// --- v2.1
// 11  LPF 36dB             1   cutoff (6-pole)        Q of the last section (saturated)
// 12  LPF Ladder Classic   1   cutoff (4-pole)        feedback; bass kept (HP'd feedback), driven
// 13  LPF Scream           1   cutoff (2-pole)        screaming, asymmetric saturated resonance
// 14  HPF Ladder           2   cutoff (4-pole HP)     feedback
// 15  BPF 24dB             3   centre (2 x 2-pole)    Q
// 16  Formant              3   vowel a-e-i-o-u (low -> high cutoff)   sharpness
// 17  Peak EQ              3   bell frequency         gain 0 .. +18 dB
// 18  Morph LP-BP-HP       1   cutoff                 morph LP (0) -> BP (0.5) -> HP (1)
// 19  Phaser Filter        3   notch frequency (6 all-pass stages)    feedback
// 20  All-pass Comb        3   pitch (delay 1/f)      all-pass gain (metallic notches)
// --- v3
// 21  BPF Plus             3   centre                 band boost 0 .. +24 dB with Q 0.7 .. 8 (out = in + boost * BP,
//                                                     band soft-limited at 8; res 0 = unity)
//
// v3 Drive (setDrive, every type except Off): pre-filter gain 0 .. +24 dB into
// a first-order anti-aliased (ADAA) soft clipper; wet/dry blended in below
// drive 0.12 so drive 0 -> 0+ is continuous; makeup keeps a 0.5-peak signal at
// roughly constant level over the sweep. Drive 0 = bit-identical to v2.1.
#include "dsp_api.h"

#include <algorithm>
#include <cstring>

namespace pe {
namespace dsp {
namespace flt_detail {

using namespace du;
using detail::FilterState;

enum FType : uint8_t {
  F_OFF, F_LP12, F_LP24, F_LPDIRTY, F_LP6, F_HP12, F_HP24, F_BPN, F_BPW, F_NOTCH, F_COMB,
  F_LP36, F_LADDER, F_SCREAM, F_HPLADDER, F_BP24, F_FORMANT, F_PEAK, F_MORPH, F_PHASER, F_APCOMB,
  F_BPPLUS
};

struct FilterDef {
  const char* name;
  uint8_t cat;  // 0 off, 1 LP, 2 HP, 3 BP
  uint8_t kind;
};

constexpr FilterDef kFilters[] = {
    {"Off", 0, F_OFF},
    {"LPF 12dB", 1, F_LP12},
    {"LPF 24dB", 1, F_LP24},
    {"LPF Dirty", 1, F_LPDIRTY},
    {"LPF 6dB", 1, F_LP6},
    {"HPF 12dB", 2, F_HP12},
    {"HPF 24dB", 2, F_HP24},
    {"BPF Narrow", 3, F_BPN},
    {"BPF Wide", 3, F_BPW},
    {"Notch", 3, F_NOTCH},
    {"Comb", 3, F_COMB},
    // ---- v2.1 (append only)
    {"LPF 36dB", 1, F_LP36},
    {"LPF Ladder Classic", 1, F_LADDER},
    {"LPF Scream", 1, F_SCREAM},
    {"HPF Ladder", 2, F_HPLADDER},
    {"BPF 24dB", 3, F_BP24},
    {"Formant", 3, F_FORMANT},
    {"Peak EQ", 3, F_PEAK},
    {"Morph LP-BP-HP", 1, F_MORPH},
    {"Phaser Filter", 3, F_PHASER},
    {"All-pass Comb", 3, F_APCOMB},
    // ---- v3 (append only)
    {"BPF Plus", 3, F_BPPLUS},
};
constexpr int kFilterCount = static_cast<int>(sizeof(kFilters) / sizeof(kFilters[0]));

constexpr float kFormantsF[5][3] = {
    {730.f, 1090.f, 2440.f}, {530.f, 1840.f, 2480.f}, {270.f, 2290.f, 3010.f},
    {570.f, 840.f, 2410.f}, {300.f, 870.f, 2240.f}};

inline float kFor(int kind, float r) noexcept {
  switch (kind) {
    case F_LP12:
    case F_HP12: return 2.0f - 1.96f * r;         // Q 0.5 .. 25
    case F_LP24: return 3.9f * r * (2.0f - r);    // ladder feedback 0 .. 3.9
    case F_LPDIRTY: return 1.9f - 1.88f * r;      // Q up to 50, saturated band state
    case F_HP24: return 0.765f - 0.72f * r;       // 2nd Butterworth section -> resonant
    case F_BPN: return 0.5f - 0.47f * r;          // Q 2 .. 33
    case F_BPW: return 2.2f - 1.5f * r;
    case F_NOTCH: return 1.8f - 1.6f * r;
    case F_LP36: return 0.5176f - 0.47f * r;      // last Butterworth section -> Q ~ 20
    case F_LADDER: return 3.95f * r * (2.0f - r);
    case F_SCREAM: return 1.6f - 1.58f * r;
    case F_HPLADDER: return 3.9f * r * (2.0f - r);
    case F_BP24: return 1.2f - 1.0f * r;
    case F_FORMANT: return 0.42f - 0.32f * r;
    case F_PEAK: return 1.0f / 1.2f;              // Q 1.2 (gain applied via p0/p1)
    case F_MORPH: return r;                       // morph position (k fixed in kernel)
    case F_PHASER: return 0.9f * r;               // feedback
    case F_BPPLUS: return 1.0f / (0.7f + 7.3f * r * r);  // Q 0.7 .. 8
    default: return 1.414f;
  }
}

// ------------------------------------------------------------------ kernels
// C = number of channels computed (1: mono fast path, 2: stereo).
// Channel-outer loops with the filter state in locals: no per-sample state
// stores (the compiler cannot prove the output never aliases the state),
// which matters most in wasm. Coefficients are recomputed per channel
// (deterministic -> identical to the shared computation).
template <int C, int KIND>
void runSvf(FilterState& s, float** ch, int n, float g0, float dg, float k0, float dk) noexcept {
  for (int c = 0; c < C; ++c) {
    float* __restrict x = ch[c];
    float ic1 = s.a[c].ic1, ic2 = s.a[c].ic2;
    float g = g0, k = k0;
    float a1 = 1.0f / (1.0f + (g + dg) * ((g + dg) + (k + dk))), a2 = 0.0f, a3 = 0.0f;
    // gentle ramps: a1 = 1/(1+g(g+k)) by one Newton step from the previous
    // sample (error ~ (da1/a1)^2 << 1e-7); abrupt jumps use the division
    const bool gentle = std::fabs(dg) < 2.0e-4f * (1.0f + g0) && std::fabs(dk) < 2.0e-3f;
    for (int i = 0; i < n; ++i) {
      g += dg;
      k += dk;
      const float den = 1.0f + g * (g + k);
      if (!gentle) a1 = 1.0f / den;
      else if (i) a1 = a1 * (2.0f - den * a1);
      a2 = g * a1;
      a3 = g * a2;
      const float v0 = x[i];
      const float v3 = v0 - ic2;
      const float v1 = a1 * ic1 + a2 * v3;
      const float v2 = ic2 + a2 * ic1 + a3 * v3;
      ic1 = 2.0f * v1 - ic1;
      ic2 = 2.0f * v2 - ic2;
      float y;
      switch (KIND) {
        case F_LP12: y = v2; break;
        case F_HP12: y = v0 - k * v1 - v2; break;
        case F_BPN: y = 1.5f * k * v1; break;
        case F_BPW: y = k * v1; break;
        default: y = v0 - k * v1; break;  // notch
      }
      x[i] = y;
    }
    Svf& f = s.a[c];
    f.ic1 = ic1;
    f.ic2 = ic2;
    f.g = g; f.k = k; f.a1 = a1; f.a2 = a2; f.a3 = a3;
  }
}

template <int C>
void runHp24(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  for (int i = 0; i < n; ++i) {
    g += dg;
    k += dk;
    s.a[0].setG(g, 1.848f);
    s.b[0].setG(g, k);
    for (int c = 0; c < C; ++c) {
      Svf& f1 = s.a[c];
      Svf& f2 = s.b[c];
      if (c == 1) {
        f1.k = s.a[0].k; f1.a1 = s.a[0].a1; f1.a2 = s.a[0].a2; f1.a3 = s.a[0].a3;
        f2.k = s.b[0].k; f2.a1 = s.b[0].a1; f2.a2 = s.b[0].a2; f2.a3 = s.b[0].a3;
      }
      f1.tickNF(ch[c][i]);
      f2.tickNF(f1.hp);
      ch[c][i] = f2.hp;
    }
  }
}

template <int C>
void runDirty(FilterState& s, float** ch, int n, float g0, float dg, float k0, float dk) noexcept {
  const float outG = 0.9f * (1.0f + 0.3f * s.res);
  for (int c = 0; c < C; ++c) {
    float* __restrict x = ch[c];
    float ic1 = s.a[c].ic1, ic2 = s.a[c].ic2;
    float g = g0, k = k0;
    float a1 = 1.0f / (1.0f + (g + dg) * ((g + dg) + (k + dk)));
    const bool gentle = std::fabs(dg) < 2.0e-4f * (1.0f + g0) && std::fabs(dk) < 2.0e-3f;
    for (int i = 0; i < n; ++i) {
      g += dg;
      k += dk;
      const float den = 1.0f + g * (g + k);
      if (!gentle) a1 = 1.0f / den;
      else if (i) a1 = a1 * (2.0f - den * a1);
      // drive in, SVF with saturated band-pass state (bounded self-oscillation)
      const float in = fastTanh(1.6f * x[i]);
      const float v3 = in - ic2;
      float v1 = a1 * (ic1 + g * v3);
      v1 = fastTanh(v1 * 1.2f) * (1.0f / 1.2f);
      const float v2 = ic2 + g * v1;
      ic1 = 2.0f * v1 - ic1;
      ic2 = 2.0f * v2 - ic2;
      x[i] = outG * v2;
    }
    s.a[c].ic1 = ic1;
    s.a[c].ic2 = ic2;
  }
}

template <int C>
void runLp6(FilterState& s, float** ch, int n, float g0, float dg) noexcept {
  for (int c = 0; c < C; ++c) {
    float* __restrict x = ch[c];
    float one = s.one[c];
    float g = g0;
    for (int i = 0; i < n; ++i) {
      g += dg;
      const float G = g / (1.0f + g);
      const float v = (x[i] - one) * G;
      const float y = v + one;
      one = y + v;
      x[i] = y;
    }
    s.one[c] = one;
  }
}

// Ladder coefficients for one sample.
struct LadCoef {
  float b, G, G2, G3, G4;
  void set(float g) noexcept {
    b = 1.0f / (1.0f + g);
    powers(g);
  }
  // b = 1/(1+g) by one Newton step from the previous sample's b (g ramps by
  // tiny steps within a control block: error ~ (db/b)^2, far below 1e-7).
  void step(float g, float bPrev) noexcept {
    const float d = 1.0f + g;
    b = bPrev * (2.0f - d * bPrev);
    powers(g);
  }
  void powers(float g) noexcept {
    G = g * b;
    G2 = G * G;
    G3 = G2 * G;
    G4 = G2 * G2;
  }
};

// Zero-delay 4-pole ladder (stage j: y_j = G x_j + b s_j, s_j' = 2 y_j - s_j)
// written so the per-sample dependency chain is short: with c_j = old-state
// part of y_j, y_j = G^(j+1) u + c_j, and the next sample's feedback sum
// S' = P u + Q where P depends on coefficients and Q on the old states only.
// Algebraically identical to the stage-by-stage form (differs by rounding).
// hpFb > 0: the feedback is high-passed (one-pole LP of the output, coef hpFb,
// subtracted) -> bass is kept at high resonance (LPF Ladder Classic).
template <int C, bool HPFB>
void runLadderZdf(FilterState& s, float** ch, int n, float g0, float dg, float k0, float dk, float inGain, float compK,
                  float sat, float outGain, float hpFb) noexcept {
  const float invSat = 1.0f / sat;
  for (int c = 0; c < C; ++c) {
    float* __restrict x = ch[c];
    float s0 = s.lad[c][0], s1 = s.lad[c][1], s2 = s.lad[c][2], s3 = s.lad[c][3];
    float lpY = s.aux[c][0];
    float g = g0 + dg, k = k0;
    LadCoef cur, nxt;
    cur.set(g);
    float S = (cur.G3 * s0 + cur.G2 * s1 + cur.G * s2 + s3) * cur.b;
    float invDen = 1.0f / (1.0f + (k + dk) * cur.G4);
    // Newton reciprocals only for gentle ramps (typical modulation); abrupt
    // parameter jumps use exact divisions.
    const bool gentle = std::fabs(dg) < 2.0e-4f * (1.0f + g) && std::fabs(dk) < 2.0e-3f;
    for (int i = 0; i < n; ++i) {
      k += dk;
      if (gentle) {
        nxt.step(g + dg, cur.b);  // coefficients of the next sample (for S')
        if (i) invDen = invDen * (2.0f - (1.0f + k * cur.G4) * invDen);
      } else {
        nxt.set(g + dg);
        if (i) invDen = 1.0f / (1.0f + k * cur.G4);
      }
      const float A = inGain * (1.0f + compK * k) * invDen * sat, B = k * invDen * sat;
      const float P = 2.0f * nxt.b * (nxt.G3 * cur.G + nxt.G2 * cur.G2 + nxt.G * cur.G3 + cur.G4);
      const float c0 = cur.b * s0;
      const float c1 = cur.G * c0 + cur.b * s1;
      const float c2 = cur.G * c1 + cur.b * s2;
      const float Q = nxt.b * (nxt.G3 * (2.0f * c0 - s0) + nxt.G2 * (2.0f * c1 - s1) + nxt.G * (2.0f * c2 - s2) +
                               (2.0f * S - s3));
      const float fbS = HPFB ? S - lpY : S;
      const float u = fastTanh(A * x[i] - B * fbS) * invSat;
      const float y0 = cur.G * u + c0, y1 = cur.G2 * u + c1, y2 = cur.G3 * u + c2, y3 = cur.G4 * u + S;
      s0 = 2.0f * y0 - s0;
      s1 = 2.0f * y1 - s1;
      s2 = 2.0f * y2 - s2;
      s3 = 2.0f * y3 - s3;
      S = P * u + Q;
      if (HPFB) lpY += (y3 - lpY) * hpFb;
      x[i] = outGain * y3;
      g += dg;
      cur = nxt;
    }
    s.lad[c][0] = s0;
    s.lad[c][1] = s1;
    s.lad[c][2] = s2;
    s.lad[c][3] = s3;
    s.aux[c][0] = lpY;
  }
}

template <int C>
void runLp24(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  runLadderZdf<C, false>(s, ch, n, g, dg, k, dk, 1.0f, 0.6f, 0.7f, 1.0f, 0.0f);
}

// Classic ladder: driven input, feedback high-passed (~110 Hz one-pole of the
// output subtracted) so resonance does not thin out the bass; tanh-bounded.
template <int C>
void runLadder(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  runLadderZdf<C, true>(s, ch, n, g, dg, k, dk, 1.25f, 0.25f, 0.8f, 0.85f, lpAlpha(110.0f, s.sr));
}

// Screaming 2-pole: driven SVF whose band state is saturated asymmetrically
// (diode-like) -> resonance growls and screams instead of whistling.
template <int C>
void runScream(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  const float bias = fastTanh(0.25f);
  for (int i = 0; i < n; ++i) {
    g += dg;
    k += dk;
    const float a1 = 1.0f / (1.0f + g * (g + k));
    for (int c = 0; c < C; ++c) {
      Svf& f = s.a[c];
      const float x = fastTanh(2.2f * ch[c][i]);
      const float v3 = x - f.ic2;
      float v1 = a1 * (f.ic1 + g * v3);
      v1 = (fastTanh(1.6f * v1 + 0.25f) - bias) * (1.0f / 1.6f);
      const float v2 = f.ic2 + g * v1;
      f.ic1 = 2.0f * v1 - f.ic1;
      f.ic2 = 2.0f * v2 - f.ic2;
      ch[c][i] = 0.8f * v2;
    }
  }
}

template <int C>
void runHpLadder(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  // 4 TPT one-pole high-passes (hp_j = a (x_j - s_j)) in a zero-delay loop
  for (int i = 0; i < n; ++i) {
    g += dg;
    k += dk;
    const float a = 1.0f / (1.0f + g);
    const float a2 = a * a, a3 = a2 * a, a4 = a2 * a2;
    const float invDen = 1.0f / (1.0f + k * a4);
    const float comp = 1.0f + 0.6f * k;
    for (int c = 0; c < C; ++c) {
      float* st = s.lad[c];
      const float t0 = -a * st[0];
      const float t1 = a * t0 - a * st[1];
      const float t2 = a * t1 - a * st[2];
      const float T = -(a4 * st[0] + a3 * st[1] + a2 * st[2] + a * st[3]);
      float u = (comp * ch[c][i] - k * T) * invDen;
      u = fastTanh(0.7f * u) * (1.0f / 0.7f);
      const float y0 = a * u + t0, y1 = a2 * u + t1, y2 = a3 * u + t2, y3 = a4 * u + T;
      // lp_j = x_j - y_j ; s_j' = 2 lp_j - s_j
      st[0] = 2.0f * (u - y0) - st[0];
      st[1] = 2.0f * (y0 - y1) - st[1];
      st[2] = 2.0f * (y1 - y2) - st[2];
      st[3] = 2.0f * (y2 - y3) - st[3];
      ch[c][i] = y3;
    }
  }
}

template <int C>
void runLp36(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  for (int i = 0; i < n; ++i) {
    g += dg;
    k += dk;
    s.a[0].setG(g, 1.9319f);
    s.b[0].setG(g, 1.4142f);
    const float a1 = 1.0f / (1.0f + g * (g + k));
    for (int c = 0; c < C; ++c) {
      Svf& f1 = s.a[c];
      Svf& f2 = s.b[c];
      Svf& f3 = s.c[c];
      if (c == 1) {
        f1.a1 = s.a[0].a1; f1.a2 = s.a[0].a2; f1.a3 = s.a[0].a3;
        f2.a1 = s.b[0].a1; f2.a2 = s.b[0].a2; f2.a3 = s.b[0].a3;
      }
      f1.tickNF(ch[c][i]);
      f2.tickNF(f1.lp);
      // last (resonant) section with a soft-limited band state
      const float v3 = f2.lp - f3.ic2;
      float v1 = a1 * (f3.ic1 + g * v3);
      v1 = fastTanh(v1 * 0.5f) * 2.0f;
      const float v2 = f3.ic2 + g * v1;
      f3.ic1 = 2.0f * v1 - f3.ic1;
      f3.ic2 = 2.0f * v2 - f3.ic2;
      ch[c][i] = v2;
    }
  }
}

template <int C>
void runBp24(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  for (int i = 0; i < n; ++i) {
    g += dg;
    k += dk;
    s.a[0].setG(g, k);
    for (int c = 0; c < C; ++c) {
      Svf& f1 = s.a[c];
      Svf& f2 = s.b[c];
      f1.a1 = f2.a1 = s.a[0].a1;
      f1.a2 = f2.a2 = s.a[0].a2;
      f1.a3 = f2.a3 = s.a[0].a3;
      f1.tickNF(ch[c][i]);
      f2.tickNF(k * f1.bp);
      ch[c][i] = 1.2f * k * f2.bp;
    }
  }
}

template <int C>
void runFormant(FilterState& s, float** ch, int n, float k, float dk) noexcept {
  const float inv = 1.0f / static_cast<float>(n);
  float g[3], dg[3];
  for (int j = 0; j < 3; ++j) {
    g[j] = s.fg0[j];
    dg[j] = (s.fg1[j] - s.fg0[j]) * inv;
  }
  for (int i = 0; i < n; ++i) {
    k += dk;
    for (int j = 0; j < 3; ++j) g[j] += dg[j];
    s.a[0].setG(g[0], k);
    s.b[0].setG(g[1], 0.75f * k);
    s.c[0].setG(g[2], 0.6f * k);
    for (int c = 0; c < C; ++c) {
      Svf& f1 = s.a[c];
      Svf& f2 = s.b[c];
      Svf& f3 = s.c[c];
      if (c == 1) {
        f1.a1 = s.a[0].a1; f1.a2 = s.a[0].a2; f1.a3 = s.a[0].a3;
        f2.a1 = s.b[0].a1; f2.a2 = s.b[0].a2; f2.a3 = s.b[0].a3;
        f3.a1 = s.c[0].a1; f3.a2 = s.c[0].a2; f3.a3 = s.c[0].a3;
      }
      const float x = ch[c][i];
      f1.tickNF(x);
      f2.tickNF(x);
      f3.tickNF(x);
      ch[c][i] = 1.5f * (k * f1.bp + 0.6f * 0.75f * k * f2.bp + 0.35f * 0.6f * k * f3.bp) + 0.04f * x;
    }
  }
}

template <int C>
void runPeak(FilterState& s, float** ch, int n, float g, float dg) noexcept {
  const float inv = 1.0f / static_cast<float>(n);
  float m = s.p0;
  const float dm = (s.p1 - s.p0) * inv;
  constexpr float kq = 1.0f / 1.2f;
  for (int i = 0; i < n; ++i) {
    g += dg;
    m += dm;  // m = A^2 - 1 (A = 10^(dB/40)), kk = kq / A
    const float A = std::sqrt(1.0f + m);
    const float kk = kq / A;
    s.a[0].setG(g, kk);
    for (int c = 0; c < C; ++c) {
      Svf& f = s.a[c];
      if (c == 1) { f.a1 = s.a[0].a1; f.a2 = s.a[0].a2; f.a3 = s.a[0].a3; }
      const float x = ch[c][i];
      f.tickNF(x);
      ch[c][i] = x + kk * m * f.bp;
    }
  }
}

// BPF Plus: x + boost * k * BP(x) (k * BP has unity peak gain). p0/p1 = boost.
template <int C>
void runBpPlus(FilterState& s, float** ch, int n, float g, float dg, float k, float dk) noexcept {
  const float inv = 1.0f / static_cast<float>(n);
  float m = s.p0;
  const float dm = (s.p1 - s.p0) * inv;
  for (int i = 0; i < n; ++i) {
    g += dg;
    k += dk;
    m += dm;
    s.a[0].setG(g, k);
    for (int c = 0; c < C; ++c) {
      Svf& f = s.a[c];
      if (c == 1) { f.a1 = s.a[0].a1; f.a2 = s.a[0].a2; f.a3 = s.a[0].a3; }
      const float x = ch[c][i];
      f.tickNF(x);
      // the boosted band saturates softly above ~8 (analog-style headroom)
      ch[c][i] = x + 8.0f * fastTanh(0.125f * m * k * f.bp);
    }
  }
}

// ---- v3 drive: ADAA (first order) soft clipper on the rational tanh
// f(x) = x/9 + 24x/(9x^2+27) (|x| <= 3), sign(x) beyond; F = antiderivative.
inline float drvF1(float x) noexcept {
  const float a = std::fabs(x);
  if (a >= 3.0f) return a - 3.0f + 2.34839f;
  return x * x * (1.0f / 18.0f) + (4.0f / 3.0f) * 0.693147181f * fastLog2(9.0f * x * x + 27.0f) - 4.39445f;
}
template <int C>
void runDrive(FilterState& s, float** ch, int n) noexcept {
  const float inv = 1.0f / static_cast<float>(n);
  const float d0 = s.driveCur, d1 = s.drive;
  for (int c = 0; c < C; ++c) {
    float* __restrict x = ch[c];
    float x1 = s.dX1[c], f1 = s.dF1[c];
    float d = d0;
    const float dd = (d1 - d0) * inv;
    // per-block constants at the block's mean drive (gain/makeup glide is
    // linear in d; the blend handles the low end)
    const bool ramp = dd != 0.0f;
    float G = fastExp2(4.0f * d1);                                  // 0 .. +24 dB
    float mk = 0.5f / fastTanh(0.5f * G) * (fastTanh(0.5f) / 0.5f);  // makeup
    float mix = minf(d1 * (1.0f / 0.12f), 1.0f);
    for (int i = 0; i < n; ++i) {
      if (ramp) {
        d += dd;
        G = fastExp2(4.0f * d);
        mk = 0.5f / fastTanh(0.5f * G) * (fastTanh(0.5f) / 0.5f);
        mix = minf(d * (1.0f / 0.12f), 1.0f);
      }
      const float u = G * x[i];
      const float F = drvF1(u);
      const float du = u - x1;
      const float y = std::fabs(du) > 2.0e-3f ? (F - f1) / du : fastTanh(0.5f * (u + x1));
      x1 = u;
      f1 = F;
      x[i] = x[i] + mix * (y * mk - x[i]);
    }
    s.dX1[c] = x1;
    s.dF1[c] = f1;
  }
}

template <int C>
void runMorph(FilterState& s, float** ch, int n, float g, float dg, float m, float dm) noexcept {
  constexpr float kk = 0.7f;
  for (int i = 0; i < n; ++i) {
    g += dg;
    m += dm;
    s.a[0].setG(g, kk);
    const float wl = clampf(1.0f - 2.0f * m, 0.0f, 1.0f);
    const float wh = clampf(2.0f * m - 1.0f, 0.0f, 1.0f);
    const float wb = 1.0f - wl - wh;
    for (int c = 0; c < C; ++c) {
      Svf& f = s.a[c];
      if (c == 1) { f.a1 = s.a[0].a1; f.a2 = s.a[0].a2; f.a3 = s.a[0].a3; }
      f.tickNF(ch[c][i]);
      ch[c][i] = wl * f.lp + wb * 1.2f * kk * f.bp + wh * f.hp;
    }
  }
}

template <int C>
void runPhaser(FilterState& s, float** ch, int n, float k, float dk) noexcept {
  const float inv = 1.0f / static_cast<float>(n);
  float a = s.p0;
  const float da = (s.p1 - s.p0) * inv;
  for (int i = 0; i < n; ++i) {
    a += da;
    k += dk;
    for (int c = 0; c < C; ++c) {
      float* z = s.aux[c];
      const float x = ch[c][i];
      float v = x + k * z[6];
      for (int j = 0; j < 6; ++j) {
        const float y = a * v + z[j];
        z[j] = v - a * y;
        v = y;
      }
      z[6] = clampf(v, -2.0f, 2.0f);
      ch[c][i] = 0.6f * (x + v);
    }
  }
}

template <int C>
void runComb(FilterState& s, float** ch, int n, float inv, bool allpass) noexcept {
  const int size = static_cast<int>(s.comb[0].size());
  if (size < 8) return;
  const float dd = (s.combDelayTarget - s.combDelay) * inv;
  float d = s.combDelay;
  const float fb = s.combFb;
  const float damp = 0.6f;
  const float norm = 1.0f - 0.5f * fb;
  for (int i = 0; i < n; ++i) {
    d += dd;
    float rp = static_cast<float>(s.combW) - d;
    if (rp < 0.0f) rp += static_cast<float>(size);
    const int i0r = static_cast<int>(rp);
    const float fr = rp - static_cast<float>(i0r);
    const int i0 = i0r >= size ? i0r - size : i0r;  // rp may round up to exactly size
    const int i1 = (i0 + 1 >= size) ? 0 : i0 + 1;
    for (int c = 0; c < C; ++c) {
      std::vector<float>& b = s.comb[c];
      const float del = b[static_cast<size_t>(i0)] + fr * (b[static_cast<size_t>(i1)] - b[static_cast<size_t>(i0)]);
      if (!allpass) {
        s.combDamp[c] = s.combDamp[c] + (del - s.combDamp[c]) * damp;
        const float y = ch[c][i] + fb * s.combDamp[c];
        b[static_cast<size_t>(s.combW)] = clampf(y, -4.0f, 4.0f);
        ch[c][i] = y * norm;
      } else {
        // Schroeder all-pass (gain fb, lightly damped) mixed with the dry signal
        s.combDamp[c] = s.combDamp[c] + (del - s.combDamp[c]) * 0.85f;
        const float x = ch[c][i];
        const float v = x - fb * s.combDamp[c];
        b[static_cast<size_t>(s.combW)] = clampf(v, -4.0f, 4.0f);
        const float ap = fb * v + s.combDamp[c];
        ch[c][i] = 0.6f * (x + ap);
      }
    }
    if (++s.combW >= size) s.combW = 0;
  }
  s.combDelay = s.combDelayTarget;
}

template <int C>
void runKind(FilterState& s, int kind, float** ch, int n) noexcept {
  const float inv = 1.0f / static_cast<float>(n);
  const float dg = (s.g1 - s.g0) * inv;
  const float dk = (s.kTarget - s.k) * inv;
  const float g = s.g0, k = s.k;
  switch (kind) {
    case F_LP12: runSvf<C, F_LP12>(s, ch, n, g, dg, k, dk); break;
    case F_HP12: runSvf<C, F_HP12>(s, ch, n, g, dg, k, dk); break;
    case F_BPN: runSvf<C, F_BPN>(s, ch, n, g, dg, k, dk); break;
    case F_BPW: runSvf<C, F_BPW>(s, ch, n, g, dg, k, dk); break;
    case F_NOTCH: runSvf<C, F_NOTCH>(s, ch, n, g, dg, k, dk); break;
    case F_HP24: runHp24<C>(s, ch, n, g, dg, k, dk); break;
    case F_LPDIRTY: runDirty<C>(s, ch, n, g, dg, k, dk); break;
    case F_LP6: runLp6<C>(s, ch, n, g, dg); break;
    case F_LP24: runLp24<C>(s, ch, n, g, dg, k, dk); break;
    case F_COMB: runComb<C>(s, ch, n, inv, false); break;
    case F_LP36: runLp36<C>(s, ch, n, g, dg, k, dk); break;
    case F_LADDER: runLadder<C>(s, ch, n, g, dg, k, dk); break;
    case F_SCREAM: runScream<C>(s, ch, n, g, dg, k, dk); break;
    case F_HPLADDER: runHpLadder<C>(s, ch, n, g, dg, k, dk); break;
    case F_BP24: runBp24<C>(s, ch, n, g, dg, k, dk); break;
    case F_FORMANT: runFormant<C>(s, ch, n, k, dk); break;
    case F_PEAK: runPeak<C>(s, ch, n, g, dg); break;
    case F_MORPH: runMorph<C>(s, ch, n, g, dg, k, dk); break;
    case F_PHASER: runPhaser<C>(s, ch, n, k, dk); break;
    case F_APCOMB: runComb<C>(s, ch, n, inv, true); break;
    case F_BPPLUS: runBpPlus<C>(s, ch, n, g, dg, k, dk); break;
    default: break;
  }
}

inline void copySvf(Svf& d, const Svf& s) noexcept { d = s; }

// Which state groups a kind uses (mirror / flush only those, per block).
enum : uint8_t { U_A = 1, U_B = 2, U_C = 4, U_LAD = 8, U_AUX = 16, U_ONE = 32, U_COMB = 64 };
inline uint8_t usedState(int kind) noexcept {
  switch (kind) {
    case F_HP24: case F_BP24: return U_A | U_B;
    case F_LP36: case F_FORMANT: return U_A | U_B | U_C;
    case F_LP6: return U_ONE;
    case F_LP24: case F_HPLADDER: return U_LAD;
    case F_LADDER: return U_LAD | U_AUX;
    case F_PHASER: return U_AUX;
    case F_COMB: case F_APCOMB: return U_COMB;
    default: return U_A;
  }
}

// Channel 0 state -> channel 1 (after a mono pass).
void mirrorState(FilterState& s, uint8_t u) noexcept {
  if (u & U_A) copySvf(s.a[1], s.a[0]);
  if (u & U_B) copySvf(s.b[1], s.b[0]);
  if (u & U_C) copySvf(s.c[1], s.c[0]);
  if (u & U_LAD) for (int j = 0; j < 4; ++j) s.lad[1][j] = s.lad[0][j];
  if (u & U_AUX) for (int j = 0; j < 8; ++j) s.aux[1][j] = s.aux[0][j];
  if (u & U_ONE) s.one[1] = s.one[0];
  if (u & U_COMB) s.combDamp[1] = s.combDamp[0];
}

// Denormal guard once per block (the kernels skip the per-sample flush).
void flushAll(FilterState& s, int channels, uint8_t u) noexcept {
  for (int c = 0; c < channels; ++c) {
    if (u & U_A) s.a[c].flushState();
    if (u & U_B) s.b[c].flushState();
    if (u & U_C) s.c[c].flushState();
    if (u & U_LAD) for (float& v : s.lad[c]) v = flush(v);
    if (u & U_AUX) for (float& v : s.aux[c]) v = flush(v);
    if (u & U_ONE) s.one[c] = flush(s.one[c]);
    if (u & U_COMB) s.combDamp[c] = flush(s.combDamp[c]);
  }
}

inline bool sameBits(const void* a, const void* b, size_t n) noexcept { return std::memcmp(a, b, n) == 0; }

// True if both channels' (non-buffer) states are bit-identical.
bool statesEqual(const FilterState& s) noexcept {
  auto svfEq = [](const Svf& a, const Svf& b) { return sameBits(&a.ic1, &b.ic1, sizeof(float)) && sameBits(&a.ic2, &b.ic2, sizeof(float)); };
  return svfEq(s.a[0], s.a[1]) && svfEq(s.b[0], s.b[1]) && svfEq(s.c[0], s.c[1]) &&
         sameBits(s.lad[0], s.lad[1], sizeof(s.lad[0])) && sameBits(s.aux[0], s.aux[1], sizeof(s.aux[0])) &&
         sameBits(&s.one[0], &s.one[1], sizeof(float)) && sameBits(&s.combDamp[0], &s.combDamp[1], sizeof(float));
}

}  // namespace flt_detail


int filterCount() { using namespace flt_detail; return kFilterCount; }
const char* filterName(int type) { using namespace flt_detail; return (type >= 0 && type < kFilterCount) ? kFilters[type].name : ""; }
int filterCategory(int type) { using namespace flt_detail; return kFilters[clampi(type, 0, kFilterCount - 1)].cat; }

void Filter::prepare(double sampleRate) { using namespace flt_detail;
  auto& s = s_;
  s.sr = clampf(static_cast<float>(sampleRate), 8000.0f, 384000.0f);
  const size_t combLen = static_cast<size_t>(s.sr / 40.0f) + 8;
  s.comb[0].assign(combLen, 0.0f);
  s.comb[1].assign(combLen, 0.0f);
  reset();
}

void Filter::reset() { using namespace flt_detail;
  auto& s = s_;
  for (int c = 0; c < 2; ++c) {
    s.a[c].reset();
    s.b[c].reset();
    s.c[c].reset();
    for (float& v : s.lad[c]) v = 0.0f;
    for (float& v : s.aux[c]) v = 0.0f;
    s.one[c] = 0.0f;
    s.combDamp[c] = 0.0f;
    std::fill(s.comb[c].begin(), s.comb[c].end(), 0.0f);
  }
  s.combW = 0;
  s.fresh = true;
  s.mono = true;
  s.dX1[0] = s.dX1[1] = s.dF1[0] = s.dF1[1] = 0.0f;
  s.dLp[0] = s.dLp[1] = 0.0f;
}

void Filter::setType(int type) { using namespace flt_detail;
  const int t = clampi(type, 0, kFilterCount - 1);
  if (t == s_.type) return;
  s_.type = t;
  reset();
  setParams(s_.cutHz, s_.res);
}

void Filter::setParams(float cutoffHz, float resonance) { using namespace flt_detail;
  auto& s = s_;
  s.cutHz = clampf(finiteOr(cutoffHz, 20000.0f), 20.0f, 20000.0f);
  s.res = clampf(finiteOr(resonance, 0.0f), 0.0f, 1.0f);
  const int kind = kFilters[s.type].kind;
  switch (kind) {
    case F_COMB:
    case F_APCOMB:
      s.combDelayTarget = clampf(s.sr / maxf(s.cutHz, 40.0f), 2.0f, static_cast<float>(s.comb[0].size()) - 4.0f);
      s.combFb = kind == F_COMB ? 0.97f * s.res : 0.2f + 0.75f * s.res;
      break;
    case F_FORMANT: {
      // cutoff (log 20 Hz .. 20 kHz) selects the vowel a-e-i-o-u
      const float pos = clampf(std::log2(s.cutHz * (1.0f / 20.0f)) * (1.0f / 9.9658f), 0.0f, 1.0f) * 3.999f;
      const int v0 = static_cast<int>(pos);
      const float fr = pos - static_cast<float>(v0);
      for (int j = 0; j < 3; ++j) s.fg1[j] = Svf::gFor(lerp(kFormantsF[v0][j], kFormantsF[v0 + 1][j], fr), s.sr);
      break;
    }
    case F_PEAK: {
      const float A = std::pow(10.0f, 18.0f * s.res / 40.0f);
      s.p1 = A * A - 1.0f;
      s.g1 = Svf::gFor(s.cutHz, s.sr);
      break;
    }
    case F_BPPLUS:
      s.p1 = std::pow(10.0f, 24.0f * s.res / 20.0f) - 1.0f;
      s.g1 = Svf::gFor(s.cutHz, s.sr);
      break;
    case F_PHASER: {
      const float t = Svf::gFor(s.cutHz, s.sr);
      s.p1 = (t - 1.0f) / (t + 1.0f);
      break;
    }
    default:
      s.g1 = Svf::gFor(s.cutHz, s.sr);
      break;
  }
  s.kTarget = kFor(kind, s.res);
  if (s.fresh) {
    s.g0 = s.g1;
    s.k = s.kTarget;
    s.combDelay = s.combDelayTarget;
    s.p0 = s.p1;
    for (int j = 0; j < 3; ++j) s.fg0[j] = s.fg1[j];
    s.fresh = false;
  }
}

void Filter::setDrive(float drive) { s_.drive = du::clampf(du::finiteOr(drive, 0.0f), 0.0f, 1.0f); }

void Filter::process(float* l, float* r, int n) { using namespace flt_detail;
  auto& s = s_;
  if (n <= 0) return;
  const int kind = kFilters[s.type].kind;
  if (kind == F_OFF) return;
  if (s.fresh) setParams(s.cutHz, s.res);
  float* ch[2] = {l, r};
  const bool monoIn = sameFloats(l, r, n);
  // the comb buffers are not compared: comb types re-enter mono only via reset()
  if (monoIn && !s.mono && kind != F_COMB && kind != F_APCOMB)
    s.mono = statesEqual(s) && sameBits(s.dX1, s.dX1 + 1, sizeof(float)) && sameBits(s.dF1, s.dF1 + 1, sizeof(float));
  const bool driving = s.drive > 0.0f || s.driveCur > 0.0f;
  if (monoIn && s.mono) {
    if (driving) {
      runDrive<1>(s, ch, n);
      s.dX1[1] = s.dX1[0];
      s.dF1[1] = s.dF1[0];
    }
    runKind<1>(s, kind, ch, n);
    const uint8_t u = usedState(kind);
    flushAll(s, 1, u);
    std::memcpy(r, l, sizeof(float) * static_cast<size_t>(n));
    mirrorState(s, u);
    if (kind == F_COMB || kind == F_APCOMB) {
      // keep channel 1's delay line identical (cheap: only the samples just written)
      const int size = static_cast<int>(s.comb[0].size());
      int w = s.combW;
      for (int i = 0; i < n; ++i) {
        if (--w < 0) w = size - 1;
        s.comb[1][static_cast<size_t>(w)] = s.comb[0][static_cast<size_t>(w)];
      }
    }
  } else {
    if (driving) runDrive<2>(s, ch, n);
    runKind<2>(s, kind, ch, n);
    flushAll(s, 2, usedState(kind));
    s.mono = false;
  }
  s.driveCur = s.drive;
  s.g0 = s.g1;
  s.k = s.kTarget;
  s.p0 = s.p1;
  for (int j = 0; j < 3; ++j) s.fg0[j] = s.fg1[j];
}

}  // namespace dsp
}  // namespace pe
