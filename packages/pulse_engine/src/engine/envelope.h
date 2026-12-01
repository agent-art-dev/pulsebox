// envelope.h — attack / decay(-to-sustain) / release envelope.
//
// Attack is a linear ramp from the *current* level (so retriggering a sounding
// voice never jumps), decay and release are exponential (expressed as T60, the
// time to fall by 60 dB). With sustain = 0 this is an AD envelope, with
// sustain = 1 a gate envelope.
#pragma once

#include <cstdint>

#include "dsp_math.h"

namespace pulse {

class Envelope {
 public:
  enum class Stage : uint8_t { Idle, Attack, Decay, Release };

  void setSampleRate(float sr) noexcept { sampleRate_ = sr; }
  void setAttackSeconds(float s) noexcept { attackInc_ = 1.0f / std::max(s * sampleRate_, 1.0f); }
  void setDecaySeconds(float s) noexcept {
    decayCoef_ = t60Coefficient(s, sampleRate_);
    cachedN_ = -1;
  }
  void setReleaseSeconds(float s) noexcept {
    releaseCoef_ = t60Coefficient(s, sampleRate_);
    cachedN_ = -1;
  }
  void setSustain(float level) noexcept { sustain_ = clampf(level, 0.0f, 1.0f); }

  void trigger() noexcept { stage_ = Stage::Attack; }
  void release() noexcept {
    if (stage_ != Stage::Idle) stage_ = Stage::Release;
  }
  void reset() noexcept {
    stage_ = Stage::Idle;
    level_ = 0.0f;
  }

  float process() noexcept {
    switch (stage_) {
      case Stage::Attack:
        level_ += attackInc_;
        if (level_ >= 1.0f) {
          level_ = 1.0f;
          stage_ = Stage::Decay;
        }
        break;
      case Stage::Decay:
        level_ = sustain_ + (level_ - sustain_) * decayCoef_;
        if (sustain_ <= 0.0f && level_ < kIdleLevel) reset();
        break;
      case Stage::Release:
        level_ *= releaseCoef_;
        if (level_ < kIdleLevel) reset();
        break;
      case Stage::Idle:
        break;
    }
    return level_;
  }

  /// Advances `n` samples in closed form (control rate); returns the level
  /// at the end of the block. Matches process() up to float rounding.
  float advance(int n) noexcept {
    if (stage_ == Stage::Idle || n <= 0) return level_;
    if (n != cachedN_) {
      cachedN_ = n;
      decayN_ = std::pow(decayCoef_, static_cast<float>(n));
      releaseN_ = std::pow(releaseCoef_, static_cast<float>(n));
    }
    switch (stage_) {
      case Stage::Attack: {
        level_ += attackInc_ * static_cast<float>(n);
        if (level_ >= 1.0f) {
          const float over = (level_ - 1.0f) / attackInc_;  // samples spent in decay
          stage_ = Stage::Decay;
          level_ = sustain_ + (1.0f - sustain_) * std::pow(decayCoef_, over);
          if (sustain_ <= 0.0f && level_ < kIdleLevel) reset();
        }
        break;
      }
      case Stage::Decay:
        level_ = sustain_ + (level_ - sustain_) * decayN_;
        if (sustain_ <= 0.0f && level_ < kIdleLevel) reset();
        break;
      case Stage::Release:
        level_ *= releaseN_;
        if (level_ < kIdleLevel) reset();
        break;
      case Stage::Idle: break;
    }
    return level_;
  }

  bool active() const noexcept { return stage_ != Stage::Idle; }
  Stage stage() const noexcept { return stage_; }
  float level() const noexcept { return level_; }

 private:
  static constexpr float kIdleLevel = 1.0e-5f;  // -100 dB
  float sampleRate_ = 48000.0f;
  float attackInc_ = 1.0f;
  float decayCoef_ = 0.999f;
  float releaseCoef_ = 0.999f;
  float sustain_ = 0.0f;
  float level_ = 0.0f;
  int cachedN_ = -1;
  float decayN_ = 1.0f, releaseN_ = 1.0f;
  Stage stage_ = Stage::Idle;
};

}  // namespace pulse
