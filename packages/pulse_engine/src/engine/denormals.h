// denormals.h — flush-to-zero handling for the audio thread.
//
// Denormal (subnormal) floats appear in decaying recursive filters, reverbs
// and envelopes and can be 10-100x slower on x86. We enable FTZ/DAZ for the
// duration of a render call (restoring the previous mode afterwards, because
// pe_render() may run on a non-audio thread), and additionally guard feedback
// paths with flushDenormal() for targets without FTZ control.
#pragma once

#include <cmath>
#include <cstdint>

#if defined(__SSE__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 1)
#include <xmmintrin.h>
#define PULSE_HAS_MXCSR 1
#endif

namespace pulse {

class ScopedFlushDenormals {
 public:
  ScopedFlushDenormals() noexcept {
#if defined(PULSE_HAS_MXCSR)
    saved_ = _mm_getcsr();
    _mm_setcsr(saved_ | 0x8040u);  // FTZ (bit 15) | DAZ (bit 6)
#elif defined(__aarch64__) && defined(__GNUC__)
    uint64_t fpcr = 0;
    __asm__ __volatile__("mrs %0, fpcr" : "=r"(fpcr));
    saved_ = fpcr;
    __asm__ __volatile__("msr fpcr, %0" : : "r"(fpcr | (uint64_t{1} << 24)));  // FZ
#endif
  }
  ~ScopedFlushDenormals() {
#if defined(PULSE_HAS_MXCSR)
    _mm_setcsr(saved_);
#elif defined(__aarch64__) && defined(__GNUC__)
    __asm__ __volatile__("msr fpcr, %0" : : "r"(saved_));
#endif
  }
  ScopedFlushDenormals(const ScopedFlushDenormals&) = delete;
  ScopedFlushDenormals& operator=(const ScopedFlushDenormals&) = delete;

 private:
#if defined(PULSE_HAS_MXCSR)
  unsigned int saved_ = 0;
#elif defined(__aarch64__) && defined(__GNUC__)
  uint64_t saved_ = 0;
#endif
};

/// Guard for feedback state on targets without hardware FTZ.
inline float flushDenormal(float x) noexcept { return std::fabs(x) < 1.0e-20f ? 0.0f : x; }

}  // namespace pulse
