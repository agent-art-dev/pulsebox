// dsp_halfband.h — 2x halfband resampling (47-tap Kaiser FIR, beta 8, DC gain
// exactly 1; pass band <= 0.39 fs, stop band >= 0.61 fs at the lower rate, ~85 dB).
// Used by the v3 oversampled oscillators and the tube stage. Header-only.
#pragma once

#include <cmath>

#include "dsp_state.h"

namespace pe {
namespace dsp {
namespace hb {

struct Coefs {
  float c[12];  // odd taps +-1, +-3, ... +-23 (centre tap = 0.5)
};
inline const Coefs& coefs() {
  static const Coefs h = [] {
    Coefs r{};
    auto I0 = [](double x) {
      double sum = 1.0, t = 1.0;
      for (int k = 1; k < 40; ++k) {
        const double q = x / (2.0 * k);
        t *= q * q;
        sum += t;
      }
      return sum;
    };
    const double beta = 8.0, pi = 3.14159265358979323846;
    double acc = 0.0, c[12];
    for (int k = 0; k < 12; ++k) {
      const double n = 2.0 * k + 1.0;
      const double w = I0(beta * std::sqrt(1.0 - (n / 24.0) * (n / 24.0))) / I0(beta);
      c[k] = ((k & 1) ? -1.0 : 1.0) / (pi * n) * w;
      acc += 2.0 * c[k];
    }
    for (int k = 0; k < 12; ++k) r.c[k] = static_cast<float>(c[k] * (0.5 / acc));
    return r;
  }();
  return h;
}

inline void push(detail::Halfband& h, float x) noexcept {
  h.h[h.pos] = x;
  h.h[h.pos + 48] = x;
  if (++h.pos >= 48) h.pos = 0;
}
/// Decimate: push two high-rate samples, return one low-rate sample
/// (group delay 23 high-rate samples).
inline float decim(detail::Halfband& h, float a, float b, const float* __restrict c) noexcept {
  push(h, a);
  push(h, b);
  const float* ctr = h.h + h.pos + 24;
  float y = 0.5f * ctr[0];
  for (int k = 0; k < 12; ++k) y += c[k] * (ctr[-(2 * k + 1)] + ctr[2 * k + 1]);
  return y;
}
/// Interpolate: push one low-rate sample, write two high-rate samples
/// (group delay 12 low-rate samples).
inline void interp(detail::Halfband& h, float x, float& o0, float& o1, const float* __restrict c) noexcept {
  push(h, x);
  const float* p = h.h + h.pos;  // p[47] = newest
  o0 = p[35];
  float y = 0.0f;
  for (int k = 0; k < 12; ++k) y += c[k] * (p[35 - k] + p[36 + k]);
  o1 = 2.0f * y;
}
inline void flushState(detail::Halfband& h) noexcept {
  for (float& v : h.h) v = (std::fabs(v) < 1.0e-15f) ? 0.0f : v;
}

}  // namespace hb
}  // namespace dsp
}  // namespace pe
