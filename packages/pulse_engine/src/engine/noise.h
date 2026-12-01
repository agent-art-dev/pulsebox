// noise.h — cheap white noise (xorshift32), deterministic per seed.
#pragma once

#include <cstdint>

namespace pulse {

class WhiteNoise {
 public:
  explicit WhiteNoise(uint32_t seed = 0x9E3779B9u) noexcept { setSeed(seed); }
  void setSeed(uint32_t seed) noexcept { state_ = seed != 0 ? seed : 0x9E3779B9u; }
  /// Uniform in [-1, 1).
  float next() noexcept {
    state_ ^= state_ << 13;
    state_ ^= state_ >> 17;
    state_ ^= state_ << 5;
    return static_cast<float>(state_ >> 8) * (2.0f / 16777216.0f) - 1.0f;
  }

 private:
  uint32_t state_ = 0x9E3779B9u;
};

}  // namespace pulse
