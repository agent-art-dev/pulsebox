// dsp_wavetable.h — original built-in wavetables for the "Wavetable *"
// oscillator models. Generated once per process (thread-safe function-local
// static, first touched from Oscillator::prepare(), never on the audio thread)
// by inverse FFT from harmonic recipes; band-limited mip-maps (one per octave)
// so no table ever holds harmonics above ~0.45 fs for the pitch it plays.
//
// Layout: set (4) x frame (8, the morph positions) x mip (10) x (N + 1).
// Mip m holds harmonics 1 .. min(N/2 - 1, 512 >> m). Every frame is
// normalised to peak 1 at mip 0 (same gain for all of its mips).
#pragma once

#include <cmath>
#include <complex>
#include <cstdint>
#include <vector>

namespace pe {
namespace dsp {
namespace wt {

constexpr int kSets = 4, kFrames = 8, kMips = 10, kN = 1024, kStride = kN + 1;

struct Tables {
  std::vector<float> data;
  const float* table(int set, int frame, int mip) const noexcept {
    return data.data() + (static_cast<size_t>((set * kFrames + frame) * kMips + mip) * kStride);
  }
};

namespace gen {

inline void fft(std::vector<std::complex<double>>& a) {
  const size_t n = a.size();
  for (size_t i = 1, j = 0; i < n; ++i) {
    size_t bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) std::swap(a[i], a[j]);
  }
  for (size_t len = 2; len <= n; len <<= 1) {
    const double ang = 2.0 * 3.14159265358979323846 / static_cast<double>(len);  // inverse transform
    const std::complex<double> wl(std::cos(ang), std::sin(ang));
    for (size_t i = 0; i < n; i += len) {
      std::complex<double> w(1.0);
      for (size_t j = 0; j < len / 2; ++j) {
        const auto u = a[i + j], v = a[i + j + len / 2] * w;
        a[i + j] = u + v;
        a[i + j + len / 2] = u - v;
        w *= wl;
      }
    }
  }
}

// Harmonic recipe: sine amplitude a[n], cosine amplitude b[n] (n = 1 .. 511).
struct Spec {
  double a[kN / 2] = {};
  double b[kN / 2] = {};
};

inline double formantEnv(double hz, const double* F, const double* bw, const double* amp) {
  double e = 0.0;
  for (int j = 0; j < 3; ++j) {
    const double d = (hz - F[j]) / bw[j];
    e += amp[j] / (1.0 + d * d);
  }
  return e;
}

inline bool isPrime(int n) {
  if (n < 2) return false;
  for (int d = 2; d * d <= n; ++d)
    if (n % d == 0) return false;
  return true;
}

inline void recipe(int set, int frame, Spec& s) {
  const double pi = 3.14159265358979323846;
  const int H = kN / 2 - 1;
  uint32_t rng = 0x2545F491u + static_cast<uint32_t>(set * 131 + frame * 17);
  auto rnd = [&]() {
    rng = rng * 1664525u + 1013904223u;
    return static_cast<double>(rng >> 8) / 16777216.0;
  };
  for (int n = 1; n <= H; ++n) {
    const double dn = n;
    double a = 0.0, b = 0.0;
    switch (set) {
      case 0:  // Basic: sine, triangle, soft saw, saw, square, pulse 25 %, pulse 10 %, sync-ish
        switch (frame) {
          case 0: a = n == 1 ? 1.0 : 0.0; break;
          case 1: a = (n & 1) ? ((((n - 1) / 2) & 1) ? -1.0 : 1.0) / (dn * dn) : 0.0; break;
          case 2: a = 1.0 / std::pow(dn, 1.5); break;
          case 3: a = 1.0 / dn; break;
          case 4: a = (n & 1) ? 1.0 / dn : 0.0; break;
          case 5: b = std::sin(pi * dn * 0.25) / dn; break;
          case 6: b = std::sin(pi * dn * 0.10) / dn; break;
          default: a = (1.0 + 3.0 * std::exp(-((dn - 7.0) / 2.0) * ((dn - 7.0) / 2.0))) / dn; break;
        }
        break;
      case 1: {  // Formant: vowel-like spectral envelopes (relative to a 110 Hz voice)
        static const double F[8][3] = {{800, 1150, 2900}, {660, 1700, 2400}, {400, 1600, 2700}, {280, 2250, 2900},
                                       {450, 800, 2830},  {325, 700, 2530},  {490, 1350, 1690}, {600, 1000, 3300}};
        static const double A[3] = {1.0, 0.5, 0.25};
        static const double BW[3] = {90, 120, 160};
        const double hz = 110.0 * dn;
        a = formantEnv(hz, F[frame], BW, A) / std::sqrt(dn) * (frame == 7 ? 1.0 + 0.4 * rnd() : 1.0);
        break;
      }
      case 2:  // Digital: sparse / bit-pattern spectra
        switch (frame) {
          case 0: a = ((n & 1) && n <= 9) ? 1.0 / dn : 0.0; break;
          case 1: a = (__builtin_popcount(static_cast<unsigned>(n)) & 1) ? 1.0 / dn : 0.0; break;
          case 2: a = ((n & (n - 1)) == 0) ? 1.0 / std::sqrt(dn) : 0.0; break;
          case 3: a = (n % 3) ? 1.0 / dn : 0.0; break;
          case 4: a = (n == 1 || isPrime(n)) ? 1.0 / std::sqrt(dn) : 0.0; break;
          case 5: a = (n % 4 == 0 ? 3.0 : 1.0) / dn; break;
          case 6: a = n == 1 ? 1.0 : ((n >= 16 && n <= 24) ? 0.35 : 0.0); break;
          default: {
            const double r = rnd(), ph = 2.0 * pi * rnd();
            a = r * std::cos(ph) / std::sqrt(dn);
            b = r * std::sin(ph) / std::sqrt(dn);
            break;
          }
        }
        break;
      default:  // Glass: hollow / bell / shimmer partial sets
        switch (frame) {
          case 0: a = (n == 1) ? 1.0 : (n == 3 ? 0.4 : (n == 5 ? 0.2 : 0.0)); break;
          case 1: a = (n == 1) ? 1.0 : (n == 4 ? 0.6 : (n == 9 ? 0.35 : 0.0)); break;
          case 2: a = (n == 1 || n == 2 || n == 4 || n == 9 || n == 16) ? 1.0 / std::sqrt(dn) : 0.0; break;
          case 3: a = 1.0 / (dn * dn) + ((n == 6 || n == 10) ? 0.4 : 0.0); break;
          case 4: a = (n == 1 || n == 2 || n == 3 || n == 4 || n == 6 || n == 8) ? 0.8 / std::sqrt(dn) : 0.0; break;
          case 5: a = (n == 1) ? 1.0 : ((n == 5 || n == 8 || n == 11 || n == 14) ? 0.45 : 0.0); break;
          case 6: a = (n == 1) ? 1.0 : ((n >= 12 && n <= 20) ? 0.25 * (1.0 + 0.5 * std::sin(dn)) : 0.0); break;
          default: a = 1.0 / std::sqrt(dn); break;
        }
        break;
    }
    s.a[n] = a;
    s.b[n] = b;
  }
}

}  // namespace gen

inline const Tables& tables() {
  static const Tables t = [] {
    Tables tb;
    tb.data.assign(static_cast<size_t>(kSets * kFrames * kMips) * kStride, 0.0f);
    std::vector<std::complex<double>> buf(kN);
    std::vector<double> tmp(kN);
    for (int set = 0; set < kSets; ++set) {
      for (int fr = 0; fr < kFrames; ++fr) {
        gen::Spec sp;
        gen::recipe(set, fr, sp);
        double norm = 1.0;
        for (int mip = 0; mip < kMips; ++mip) {
          const int H = std::min(kN / 2 - 1, 512 >> mip);
          for (auto& c : buf) c = 0.0;
          // x[t] = sum a_n sin(2 pi n t/N) + b_n cos(2 pi n t/N)
          for (int n = 1; n <= H; ++n) {
            const std::complex<double> X(0.5 * sp.b[n], -0.5 * sp.a[n]);
            buf[static_cast<size_t>(n)] = X;
            buf[static_cast<size_t>(kN - n)] = std::conj(X);
          }
          gen::fft(buf);
          double peak = 1e-12, mean = 0.0;
          for (int i = 0; i < kN; ++i) {
            tmp[static_cast<size_t>(i)] = buf[static_cast<size_t>(i)].real();
            mean += tmp[static_cast<size_t>(i)];
          }
          mean /= kN;
          for (int i = 0; i < kN; ++i) peak = std::max(peak, std::fabs(tmp[static_cast<size_t>(i)] - mean));
          if (mip == 0) norm = 1.0 / peak;
          float* dst = tb.data.data() + static_cast<size_t>((set * kFrames + fr) * kMips + mip) * kStride;
          for (int i = 0; i < kN; ++i) dst[i] = static_cast<float>((tmp[static_cast<size_t>(i)] - mean) * norm);
          dst[kN] = dst[0];
        }
      }
    }
    return tb;
  }();
  return t;
}

}  // namespace wt
}  // namespace dsp
}  // namespace pe
