// dsp_util.h — small, header-only DSP building blocks for the pe::dsp library.
// Everything is real-time safe and allocation free. Kept self-contained (no
// dependency on the v1 engine headers) so the core can refactor src/engine
// freely. All names live in pe::dsp::du to stay collision-free in the unity
// build.
#pragma once

#include <cmath>
#include <cstdint>

namespace pe {
namespace dsp {
namespace du {

/// Lets GCC if-convert / vectorise branch-free float selects (it refuses to
/// under its default -ftrapping-math). Values are unaffected (no FP
/// exceptions are ever enabled). Clang does this by default.
#if defined(__GNUC__) && !defined(__clang__)
#define PE_VEC_FN __attribute__((optimize("no-trapping-math")))
#else
#define PE_VEC_FN
#endif

constexpr float kPi = 3.14159265358979323846f;
constexpr float kTwoPi = 6.28318530717958647692f;

inline float clampf(float x, float lo, float hi) noexcept { return x < lo ? lo : (x > hi ? hi : x); }
inline int clampi(int x, int lo, int hi) noexcept { return x < lo ? lo : (x > hi ? hi : x); }
inline float minf(float a, float b) noexcept { return a < b ? a : b; }
inline float maxf(float a, float b) noexcept { return a > b ? a : b; }
inline float lerp(float a, float b, float t) noexcept { return a + (b - a) * t; }
/// Non-finite -> fallback (control inputs are sanitized with this).
inline float finiteOr(float x, float fb) noexcept { return std::isfinite(x) ? x : fb; }

/// Manual denormal flush for feedback state (wasm has no FTZ).
/// Branch-free (one compare + mask; the old two-compare form compiled to
/// branches that mispredict on noise-like signals). Same result set.
inline float flush(float x) noexcept { return std::fabs(x) < 1.0e-15f ? 0.0f : x; }

/// floor() for |x| < 2^31 (bit-exact with std::floor there). Native: two
/// conversions + compare (cheaper than the generic inline floor). Wasm has a
/// native f32.floor (and a float->int conversion could trap), so use it there.
inline float fastFloor(float x) noexcept {
#if defined(__wasm__)
  return std::floor(x);
#else
  const float t = static_cast<float>(static_cast<int32_t>(x));
  return t > x ? t - 1.0f : t;
#endif
}

/// Rational tanh approximation (Pade 3/2), exact at 0, |err| < 2.5% , clamps
/// to +-1 beyond |x| = 3. Monotonic, C1 at the clamp point. Branch-free: the
/// formula is exactly 1 at |x| = 3 (36*3/108), so clamping the input first is
/// bit-identical to the old early-out version.
inline float fastTanh(float x) noexcept {
  x = x > 3.0f ? 3.0f : (x < -3.0f ? -3.0f : x);
  const float x2 = x * x;
  return x * (27.0f + x2) / (27.0f + 9.0f * x2);
}

/// Round to nearest integer for |x| < 2^22 (magic-number trick: two adds,
/// identical on every IEEE target incl. wasm; no float->int conversion).
inline float roundNear(float x) noexcept { return (x + 12582912.0f) - 12582912.0f; }

/// sin(2*pi*phase) for |phase| < 2^22; ~4e-6 abs error. Range reduction by
/// rounding (p in [-0.5, 0.5]) and an Estrin-scheme polynomial keep the
/// dependency chain short (it sits inside feedback loops: FM, self-mod sine).
inline float sin2pi(float phase) noexcept {
  float p = phase - roundNear(phase);  // [-0.5, 0.5]
  p = p > 0.25f ? 0.5f - p : (p < -0.25f ? -0.5f - p : p);
  const float x = kTwoPi * p;
  const float x2 = x * x;
  const float x4 = x2 * x2;
  const float lo = 1.0f + x2 * (-1.0f / 6.0f);
  const float hi = (1.0f / 120.0f + x2 * (-1.0f / 5040.0f)) + x4 * (1.0f / 362880.0f);
  return x * (lo + x4 * hi);
}
inline float cos2pi(float phase) noexcept { return sin2pi(phase + 0.25f); }

inline float wrap01(float p) noexcept { return p - fastFloor(p); }

inline float semis(float s) noexcept { return std::exp2(s * (1.0f / 12.0f)); }
inline float midiToHz(float n) noexcept { return 440.0f * std::exp2((n - 69.0f) * (1.0f / 12.0f)); }

/// Per-sample multiplier that falls 60 dB in `seconds`.
inline float t60(float seconds, float sr) noexcept {
  const float n = maxf(seconds * sr, 1.0f);
  return std::exp(-6.907755279f / n);
}
/// Per-sample one-pole coefficient (1/e time constant).
inline float tau(float seconds, float sr) noexcept {
  const float n = maxf(seconds * sr, 1.0f);
  return std::exp(-1.0f / n);
}
/// One-pole low-pass "alpha" for a cutoff frequency.
inline float lpAlpha(float hz, float sr) noexcept {
  return 1.0f - std::exp(-kTwoPi * clampf(hz, 1.0f, 0.49f * sr) / sr);
}

inline float polyBlep(float t, float dt) noexcept {
  if (t < dt) {
    t /= dt;
    return t + t - t * t - 1.0f;
  }
  if (t > 1.0f - dt) {
    t = (t - 1.0f) / dt;
    return t * t + t + t + 1.0f;
  }
  return 0.0f;
}

/// xorshift32 white noise in [-1, 1).
struct Noise {
  uint32_t s = 0x9E3779B9u;
  void seed(uint32_t v) noexcept { s = v ? v : 0x9E3779B9u; }
  float next() noexcept {
    s ^= s << 13;
    s ^= s >> 17;
    s ^= s << 5;
    return static_cast<float>(s >> 8) * (2.0f / 16777216.0f) - 1.0f;
  }
  float uni() noexcept { return 0.5f * (next() + 1.0f); }  // [0,1)
};

/// Bitwise equality of two float buffers (word compare; wasm's memcmp is a
/// slow byte loop). Used to detect identical L/R (mono fast paths).
inline bool sameFloats(const float* a, const float* b, int n) noexcept {
  uint32_t diff = 0;
  for (int i = 0; i < n; ++i) {
    uint32_t x, y;
    __builtin_memcpy(&x, a + i, 4);
    __builtin_memcpy(&y, b + i, 4);
    diff |= x ^ y;
  }
  return diff == 0;
}

/// tan(pi * x) for x in [0, 0.48] as sin/cos of the polynomial sine (rel.
/// error ~1e-5 at the top, far below audibility for filter warping; avoids
/// libm tan, which is slow in wasm and called per voice per control block).
inline float tanPi(float x) noexcept {
  const float h = 0.5f * x;
  return sin2pi(h) / sin2pi(h + 0.25f);
}

/// 2^x, |rel err| < 2e-7 for |x| < 126 (exponent bits + degree-6 polynomial).
/// For control-rate parameter maps where libm exp2 is slow (wasm).
inline float fastExp2(float x) noexcept {
  x = clampf(x, -126.0f, 126.0f);
  const float fi = fastFloor(x);
  const float f = x - fi;  // [0,1)
  const float p = 1.0f + f * (0.693147181f + f * (0.240226507f + f * (0.0555041087f +
                  f * (0.00961812911f + f * (0.00133335581f + f * 0.000154035304f)))));
  const int32_t e = static_cast<int32_t>(fi) + 127;
  const uint32_t bits = static_cast<uint32_t>(e) << 23;
  float sc;
  __builtin_memcpy(&sc, &bits, 4);
  return p * sc;
}
/// log2(x) for x > 0 (normal floats), |abs err| < 1e-6 (mantissa in
/// [0.75, 1.5) + odd series of atanh). For control-rate dB conversions.
inline float fastLog2(float x) noexcept {
  uint32_t bits;
  __builtin_memcpy(&bits, &x, 4);
  int32_t e = static_cast<int32_t>((bits >> 23) & 0xFF) - 127;
  bits = (bits & 0x007FFFFFu) | 0x3F800000u;  // mantissa in [1,2)
  float m;
  __builtin_memcpy(&m, &bits, 4);
  if (m > 1.41421356f) {
    m *= 0.5f;
    ++e;
  }
  const float t = (m - 1.0f) / (m + 1.0f);  // |t| <= 0.172
  const float t2 = t * t;
  const float ln = 2.0f * t * (1.0f + t2 * (1.0f / 3.0f + t2 * (1.0f / 5.0f + t2 * (1.0f / 7.0f + t2 * (1.0f / 9.0f)))));
  return static_cast<float>(e) + ln * 1.44269504f;
}

/// One-pole smoother.
struct Smooth {
  float cur = 0.0f, target = 0.0f, coef = 1.0f;
  void setTime(float seconds, float sr) noexcept { coef = 1.0f - tau(seconds, sr); }
  void snap(float v) noexcept { cur = target = v; }
  float next() noexcept {
    cur += (target - cur) * coef;
    return cur;
  }
};

/// TPT state-variable filter core (Simper). Linear, unconditionally stable.
struct Svf {
  float g = 0.1f, k = 1.4f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
  float ic1 = 0.0f, ic2 = 0.0f;
  float lp = 0.0f, bp = 0.0f, hp = 0.0f;
  static float gFor(float hz, float sr) noexcept {
    return tanPi(clampf(hz, 5.0f, 0.47f * sr) / sr);
  }
  void setG(float gg, float kk) noexcept {
    g = gg;
    k = kk;
    a1 = 1.0f / (1.0f + g * (g + k));
    a2 = g * a1;
    a3 = g * a2;
  }
  void set(float hz, float sr, float kk) noexcept { setG(gFor(hz, sr), kk); }
  void reset() noexcept { ic1 = ic2 = lp = bp = hp = 0.0f; }
  float tick(float v0) noexcept {
    const float v3 = v0 - ic2;
    const float v1 = a1 * ic1 + a2 * v3;
    const float v2 = ic2 + a2 * ic1 + a3 * v3;
    ic1 = flush(2.0f * v1 - ic1);
    ic2 = flush(2.0f * v2 - ic2);
    bp = v1;
    lp = v2;
    hp = v0 - k * v1 - v2;
    return v2;
  }
  /// tick() without the per-sample denormal flush (shorter dependency chain);
  /// the caller flushes the state once per block (flushState()).
  float tickNF(float v0) noexcept {
    const float v3 = v0 - ic2;
    const float v1 = a1 * ic1 + a2 * v3;
    const float v2 = ic2 + a2 * ic1 + a3 * v3;
    ic1 = 2.0f * v1 - ic1;
    ic2 = 2.0f * v2 - ic2;
    bp = v1;
    lp = v2;
    hp = v0 - k * v1 - v2;
    return v2;
  }
  void flushState() noexcept {
    ic1 = flush(ic1);
    ic2 = flush(ic2);
  }
};

/// Simple one-pole LP / HP pair.
struct OnePole {
  float z = 0.0f, a = 1.0f;
  void set(float hz, float sr) noexcept { a = lpAlpha(hz, sr); }
  float lp(float x) noexcept {
    z = flush(z + (x - z) * a);
    return z;
  }
  float hp(float x) noexcept { return x - lp(x); }
};

/// DC blocker.
struct DcBlock {
  float x1 = 0.0f, y1 = 0.0f, r = 0.995f;
  void set(float hz, float sr) noexcept { r = 1.0f - kTwoPi * hz / sr; }
  float tick(float x) noexcept {
    const float y = x - x1 + r * y1;
    x1 = x;
    y1 = flush(y);
    return y;
  }
};

/// 4-point, 3rd-order Hermite interpolation (x in [0,1) between y0 and y1).
inline float hermite(float ym1, float y0, float y1, float y2, float x) noexcept {
  const float c1 = 0.5f * (y1 - ym1);
  const float c2 = ym1 - 2.5f * y0 + 2.0f * y1 - 0.5f * y2;
  const float c3 = 0.5f * (y2 - ym1) + 1.5f * (y0 - y1);
  return ((c3 * x + c2) * x + c1) * x + y0;
}

/// Note-value helpers: seconds of a note value (fraction of a whole note).
inline float noteSeconds(float bpm, float wholeFraction) noexcept {
  return (240.0f / clampf(bpm, 20.0f, 300.0f)) * wholeFraction;
}

}  // namespace du
}  // namespace dsp
}  // namespace pe
