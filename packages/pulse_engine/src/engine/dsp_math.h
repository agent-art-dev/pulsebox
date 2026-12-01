// dsp_math.h — small math helpers, parameter mappings and smoothing.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace pulse {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kTwoPi = 2.0f * kPi;

inline float clampf(float x, float lo, float hi) noexcept {
  return x < lo ? lo : (x > hi ? hi : x);
}
inline int clampi(int x, int lo, int hi) noexcept { return x < lo ? lo : (x > hi ? hi : x); }

// ---- Parameter mappings (documented in pulse_engine.h) --------------------

/// PE_P_CUTOFF: 0..1 -> 20 Hz .. 20 kHz, exponential (10 octaves).
inline float cutoffToHz(float c) noexcept { return 20.0f * std::exp2(c * 9.965784f); }
/// PE_P_ATTACK: 0..1 -> 0..2 s, exponential-ish (0 maps to exactly 0).
inline float attackSeconds(float p) noexcept { return 2.0f * (std::pow(1000.0f, p) - 1.0f) / 999.0f; }
/// PE_P_DECAY: 0..1 -> 5 ms .. 4 s, exponential.
inline float decaySeconds(float p) noexcept { return 0.005f * std::pow(800.0f, p); }
/// PE_P_DECAY for one-shot (drum) models: 0..1 -> 0.25x .. 4x natural decay.
inline float drumDecayScale(float p) noexcept { return 0.25f * std::pow(16.0f, p); }
/// PE_P_MOD_SPEED (free-running types): 0..1 -> 0.05 .. 20 Hz, exponential.
inline float modSpeedHz(float p) noexcept { return 0.05f * std::pow(400.0f, p); }
/// PE_P_MOD_SPEED (tempo-synced types): 0..1 -> period 4 bars .. 1/32 bar in
/// 8 musical steps (4, 2, 1, 1/2, 1/4, 1/8, 1/16, 1/32 bar).
inline double modSyncBars(float p) noexcept {
  const int idx = static_cast<int>(std::lround(clampf(p, 0.0f, 1.0f) * 7.0f));
  return 4.0 / static_cast<double>(1 << idx);
}
/// PE_P_MOD_SPEED, classic curve (v3 generic types / explicit MOD_SYNC = 0): 0.05 .. 100 Hz exp.
inline float modSpeedHzClassic(float p) noexcept { return 0.05f * std::pow(2000.0f, p); }
/// PE_P_MOD_SPEED, classic synced curve: 8/1 .. 1/64 note in 10 steps -> period in quarter notes.
inline double modSyncBeatsClassic(float p) noexcept {
  const int idx = static_cast<int>(std::lround(clampf(p, 0.0f, 1.0f) * 9.0f));
  return 32.0 / static_cast<double>(1 << idx);
}
/// PE_P_GLIDE: 0..1 -> 0 .. 500 ms.
inline float glideSeconds(float p) noexcept { return 0.5f * p; }
/// PE_P_SAMPLE_GAIN: dB -> linear.
inline float dbToGain(float db) noexcept { return std::pow(10.0f, db * 0.05f); }

inline float semitonesToRatio(float semis) noexcept { return std::exp2(semis * (1.0f / 12.0f)); }
inline float midiToHz(float note) noexcept { return 440.0f * std::exp2((note - 69.0f) * (1.0f / 12.0f)); }

/// Per-sample multiplier for an exponential decay that falls by 60 dB in `seconds`.
inline float t60Coefficient(float seconds, float sampleRate) noexcept {
  const float n = std::max(seconds * sampleRate, 1.0f);
  return std::exp(-6.907755279f / n);
}

/// Per-sample multiplier for an exponential with time constant `seconds` (1/e).
inline float tauCoefficient(float seconds, float sampleRate) noexcept {
  const float n = std::max(seconds * sampleRate, 1.0f);
  return std::exp(-1.0f / n);
}

/// Soft saturation: identity for |x| <= knee, then a tanh curve that
/// approaches `ceiling` asymptotically. C1-continuous at the knee.
inline float softLimit(float x, float knee, float ceiling) noexcept {
  const float a = std::fabs(x);
  if (a <= knee) return x;
  const float range = ceiling - knee;
  const float y = knee + range * std::tanh((a - knee) / range);
  return x < 0.0f ? -y : y;
}

/// Deterministic xorshift32 random source (identical native / wasm).
class Rng {
 public:
  explicit Rng(uint32_t seed = 0x9E3779B9u) noexcept { seed_(seed); }
  void seed_(uint32_t s) noexcept { state_ = s != 0 ? s : 0x9E3779B9u; }
  uint32_t nextU32() noexcept {
    state_ ^= state_ << 13;
    state_ ^= state_ >> 17;
    state_ ^= state_ << 5;
    return state_;
  }
  /// Uniform in [-1, 1).
  float nextBipolar() noexcept { return static_cast<float>(nextU32() >> 8) * (2.0f / 16777216.0f) - 1.0f; }

 private:
  uint32_t state_ = 0x9E3779B9u;
};

/// One-pole parameter smoother (avoids zipper noise on knob moves).
class Smoothed {
 public:
  void setTimeConstant(float seconds, float sampleRate) noexcept {
    coef_ = 1.0f - tauCoefficient(seconds, sampleRate);
  }
  void setTarget(float t) noexcept { target_ = t; }
  void snap() noexcept { current_ = target_; }
  void snapTo(float v) noexcept { current_ = target_ = v; }
  float target() const noexcept { return target_; }
  float current() const noexcept { return current_; }
  bool settled() const noexcept { return current_ == target_; }
  float next() noexcept {
    const float d = target_ - current_;
    const float next = current_ + d * coef_;
    // Settle exactly once the step is inaudible or float rounding stalls
    // (near 1.0 the increment rounds away long before the target is reached).
    current_ = (std::fabs(d) < 1.0e-5f || next == current_) ? target_ : next;
    return current_;
  }

 private:
  float current_ = 0.0f;
  float target_ = 0.0f;
  float coef_ = 1.0f;
};

}  // namespace pulse
