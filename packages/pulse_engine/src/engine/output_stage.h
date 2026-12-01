// output_stage.h — master output stage: DC blocker + soft-knee peak limiter
// (instant attack, ~80 ms release; knee at -2.5 dBFS, ceiling -0.5 dBFS) and a
// final hard clamp to [-1, 1] as a guarantee.
#pragma once

#include <cmath>

#include "denormals.h"
#include "dsp_math.h"

namespace pulse {

class OutputStage {
 public:
  void prepare(float sampleRate) noexcept {
    dcR_ = 1.0f - kTwoPi * 8.0f / sampleRate;  // ~8 Hz DC blocker
    release_ = tauCoefficient(0.080f, sampleRate);
    reset();
  }
  void reset() noexcept {
    dcXL_ = dcYL_ = dcXR_ = dcYR_ = 0.0f;
    env_ = 0.0f;
    gain_ = 1.0f;
  }
  void process(float& l, float& r) noexcept {
    const float yl = l - dcXL_ + dcR_ * dcYL_;
    const float yr = r - dcXR_ + dcR_ * dcYR_;
    if (!std::isfinite(yl) || !std::isfinite(yr)) {  // defensive: never latch a NaN/Inf
      reset();
      l = r = 0.0f;
      return;
    }
    dcXL_ = l;
    dcXR_ = r;
    dcYL_ = flushDenormal(yl);
    dcYR_ = flushDenormal(yr);
    // The envelope jumps to any new peak instantly (no overshoot) and decays
    // exponentially; above the knee the gain follows a tanh curve towards the
    // ceiling (soft knee), so loud material is compressed smoothly.
    const float peak = std::max(std::fabs(yl), std::fabs(yr));
    env_ = std::max(peak, flushDenormal(env_ * release_));
    gain_ = env_ > kKnee ? softLimit(env_, kKnee, kCeiling) / env_ : 1.0f;
    l = clampf(yl * gain_, -1.0f, 1.0f);
    r = clampf(yr * gain_, -1.0f, 1.0f);
  }
  float gainReduction() const noexcept { return gain_; }

 private:
  static constexpr float kKnee = 0.75f;
  static constexpr float kCeiling = 0.944f;
  float dcR_ = 0.999f;
  float dcXL_ = 0.0f, dcYL_ = 0.0f, dcXR_ = 0.0f, dcYR_ = 0.0f;
  float env_ = 0.0f, release_ = 0.999f;
  float gain_ = 1.0f;
};

}  // namespace pulse
