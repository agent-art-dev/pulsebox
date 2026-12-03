// pattern.h — the pattern data model held twice by the engine (ACTIVE and
// PENDING buffers): part parameters (16 sound parts + 2 accent parts),
// pattern-scoped globals, steps (chords), motion lanes (128-bit step masks),
// FX slot data + slot motion, and timed events. Plain data, audio-thread owned.
#pragma once

#include <cstdint>

#include "constants.h"

namespace pulse {

// ---- bit helpers (portable: GCC/Clang builtins, MSVC intrinsics) ----------
#if defined(_MSC_VER) && !defined(__clang__)
}  // namespace pulse
#include <intrin.h>
namespace pulse {
inline int highestBit(uint64_t m) noexcept {
  unsigned long i = 0;
  _BitScanReverse64(&i, m);
  return static_cast<int>(i);
}
inline int lowestBit(uint64_t m) noexcept {
  unsigned long i = 0;
  _BitScanForward64(&i, m);
  return static_cast<int>(i);
}
inline int popCount(uint64_t m) noexcept { return static_cast<int>(__popcnt64(m)); }
#else
inline int highestBit(uint64_t m) noexcept { return 63 - __builtin_clzll(m); }
inline int lowestBit(uint64_t m) noexcept { return __builtin_ctzll(m); }
inline int popCount(uint64_t m) noexcept { return __builtin_popcountll(m); }
#endif

/// 128-bit step set (bit k = step k).
struct Mask128 {
  uint64_t w[2] = {0, 0};

  bool any() const noexcept { return (w[0] | w[1]) != 0; }
  bool test(int k) const noexcept { return (w[k >> 6] >> (k & 63)) & 1u; }
  void set(int k) noexcept { w[k >> 6] |= uint64_t{1} << (k & 63); }
  void reset(int k) noexcept { w[k >> 6] &= ~(uint64_t{1} << (k & 63)); }
  void clear() noexcept { w[0] = w[1] = 0; }
  bool single() const noexcept { return popCount(w[0]) + popCount(w[1]) == 1; }
  int count() const noexcept { return popCount(w[0]) + popCount(w[1]); }
  Mask128 operator&(const Mask128& o) const noexcept {
    Mask128 r;
    r.w[0] = w[0] & o.w[0];
    r.w[1] = w[1] & o.w[1];
    return r;
  }
  bool operator==(const Mask128& o) const noexcept { return w[0] == o.w[0] && w[1] == o.w[1]; }
  int lowest() const noexcept { return w[0] ? lowestBit(w[0]) : (w[1] ? 64 + lowestBit(w[1]) : -1); }
  int highest() const noexcept { return w[1] ? 64 + highestBit(w[1]) : (w[0] ? highestBit(w[0]) : -1); }
  /// Bits strictly below k.
  int countBelow(int k) const noexcept {
    if (k <= 0) return 0;
    if (k >= 128) return count();
    if (k < 64) return popCount(w[0] & ((uint64_t{1} << k) - 1));
    const int r = k - 64;
    return popCount(w[0]) + (r ? popCount(w[1] & ((uint64_t{1} << r) - 1)) : 0);
  }
  /// Mask of bits <= k.
  static Mask128 upTo(int k) noexcept {
    Mask128 m;
    if (k < 0) return m;
    if (k >= 127) {
      m.w[0] = m.w[1] = ~uint64_t{0};
    } else if (k >= 63) {
      m.w[0] = ~uint64_t{0};
      m.w[1] = k == 63 ? 0 : ((uint64_t{2} << (k - 64)) - 1);
    } else {
      m.w[0] = (uint64_t{2} << k) - 1;
    }
    return m;
  }
  Mask128 operator~() const noexcept {
    Mask128 r;
    r.w[0] = ~w[0];
    r.w[1] = ~w[1];
    return r;
  }
};

/// Highest set bit <= k, wrapping to the highest overall; -1 if none.
inline int motionPrev(const Mask128& mask, int k) noexcept {
  if (!mask.any()) return -1;
  const Mask128 up = mask & Mask128::upTo(k);
  return up.any() ? up.highest() : mask.highest();
}
/// Lowest set bit > k, wrapping to the lowest overall; -1 if none.
inline int motionNext(const Mask128& mask, int k) noexcept {
  if (!mask.any()) return -1;
  const Mask128 above = mask & ~Mask128::upTo(k);
  return above.any() ? above.lowest() : mask.lowest();
}

struct StepData {
  bool on = false;
  int8_t notes[kNotesPerStep] = {60, -1, -1, -1};  // -1 = unused
  float velocity = 1.0f;
  float gate = 0.5f;  // in steps (0..128); >= 1 = long note (legato on overlap)
  // v3.1 step flags (see pe_set_step): chance 1..100 %, condition, micro timing.
  uint8_t chance = 100;
  uint8_t cond = 0;
  int8_t micro = 0;  // 1/16 step, -8..7
};

/// Decodes the v3.1 step flags (`on` of pe_set_step / blob byte 2 + 3) into `s`.
inline void decodeStepFlags(StepData& s, uint32_t flags) noexcept {
  const uint32_t c = flags & 0xffu;
  s.chance = static_cast<uint8_t>(c <= 1u || c > 100u ? 100u : c - 1u);
  const uint32_t cond = (flags >> 8) & 0xfu;
  s.cond = static_cast<uint8_t>(cond > 13u ? 0u : cond);
  const int m = static_cast<int>((flags >> 12) & 0xfu);
  s.micro = static_cast<int8_t>(m >= 8 ? m - 16 : m);
}

/// FX slot motion point: on (-1 no data, 0, 1), p1/p2 valid where the mask bit is set.
struct FxMotionPoint {
  int8_t on = -1;
  float p1 = 0.0f, p2 = 0.0f;
};

/// FX slot pattern data (slot 0's type lives in global[PE_G_MFX_TYPE]).
struct FxSlotData {
  float type = 0.0f;
  float p1 = 0.5f, p2 = 0.5f;
  bool p12Set = false;  // slot 0: P1/P2 explicitly set in this buffer (commit copies them live)
  int8_t input = -1;    // PE_FX_INPUT: -1 parts only, 0..slot-1 = also that slot's output
};

/// Normalises a PE_FX_INPUT value for `slot`: rounded; -1 or 0..slot-1, else
/// returns -2 (invalid: the command / blob record is rejected).
int fxInputValue(int slot, float value) noexcept;
/// PE_G_FX_CHAIN (0..3) -> inputs of slots 1 and 2 (legacy alias).
void legacyChainInputs(int mode, int8_t* in1, int8_t* in2) noexcept;

struct TimedEvent {
  int32_t tick = 0;
  uint8_t type = 0;
  int8_t part = 0;
  int16_t param = 0;
  float value = 0.0f, value2 = 0.0f;
};

/// Motion lanes: one per motion-capable part param (see laneOf()).
constexpr int kMotionLanes = 23;

struct Pattern {
  float part[kNumPartSlots][PE_P_COUNT];
  float global[PE_G_COUNT];  // only pattern-scoped ids are used (isPatternGlobal)
  StepData steps[kNumPartSlots][kMaxSteps];
  float motion[kNumPartSlots][kMotionLanes][kMaxSteps];
  Mask128 motionMask[kNumPartSlots][kMotionLanes];
  FxSlotData fx[kFxSlots];
  FxMotionPoint fxm[kFxSlots][kMaxSteps];
  Mask128 fxOnMask[kFxSlots], fxP1Mask[kFxSlots], fxP2Mask[kFxSlots];
  TimedEvent events[kMaxTimedEvents];
  int eventCount = 0;
  // Derived from LENGTH / LAST_STEP (updatePlayed()).
  Mask128 played;
  int playedCount = 16;

  /// Factory defaults: kit + synths, empty steps, no motion, no events.
  void setDefaults() noexcept;
  /// Writes a (clamped) pattern-scoped global; PE_G_FX_CHAIN also applies its
  /// legacy alias to the slot inputs, LENGTH / LAST_STEP update `played`.
  void setGlobal(int id, float clampedValue) noexcept;
  int fxSlotCount() const noexcept { return static_cast<int>(global[PE_G_FX_SLOT_COUNT]); }
  void clearMotion(int part) noexcept;  // -1 = all part slots
  void clearFxMotion(int slot) noexcept;  // -1 = all slots
  void setMotion(int part, int param, int step, float value) noexcept;  // NaN clears
  void setFxMotion(int slot, int step, int on, float p1, float p2) noexcept;
  /// Inserts sorted by tick (stable); false when full.
  bool addEvent(const TimedEvent& ev) noexcept;
  void updatePlayed() noexcept;
  int length() const noexcept;
  int lastStep() const noexcept;
  bool isPlayed(int k) const noexcept { return k >= 0 && k < kMaxSteps && played.test(k); }
  /// Index of step k among the played steps (0-based).
  int playedIndex(int k) const noexcept { return played.countBelow(k); }
  /// Value of lane (part, param) at step k (+ fraction) over the played steps.
  /// Returns false (value untouched) without data. smooth = linear
  /// interpolation between defined points (wrapping), else trigger hold.
  bool laneValue(int part, int param, int k, float frac, bool smooth, float* value) const noexcept;
  /// Same for an FX slot lane (which: 0 on, 1 p1, 2 p2).
  bool fxLaneValue(int slot, int which, int k, float frac, bool smooth, float* value) const noexcept;
};

/// Lane index of a motion-capable part param, -1 otherwise.
int laneOf(int param) noexcept;
/// Part param of a lane index.
int laneParam(int lane) noexcept;
/// Parameters with motion-sequence support (marked "motion" in the header).
bool isMotionParam(int id) noexcept;
/// (T) params: forced trigger hold.
bool isTrigHoldParam(int id) noexcept;
/// v3 (T) params that play whenever lane data exists (independent of MOTION_SEQ).
bool playsWithoutMotionSeq(int id) noexcept;
bool isPatternGlobal(int id) noexcept;
/// Clamps (and rounds integral params) to the documented range.
float clampPartParam(int id, float value) noexcept;
float clampGlobalParam(int id, float value) noexcept;
/// Factory default value of part param `id` for part slot `part` (0..17).
float defaultPartParam(int part, int id) noexcept;
float defaultGlobalParam(int id) noexcept;
/// Ticks (PE_PPQN) per step for a PE_G_BEAT value.
int ticksPerStep(int beat) noexcept;

}  // namespace pulse
