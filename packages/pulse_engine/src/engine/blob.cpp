// blob.cpp — pattern blob v1 parser (docs/PERFORMANCE.md "Wire formats", W2).
//
// Runs on the control (command) thread, writes into a staging Pattern that the
// audio thread does not see yet. Validation is all-or-nothing: the caller only
// publishes the staging pattern when parsePatternBlob() returns PE_OK. Every
// field is normalised exactly like the equivalent command (pulse_engine.cpp
// argument checks + Engine::apply()), so a blob push renders identically to
// pe_clear_pattern + the command sequence.
#include "blob.h"

#include <cmath>
#include <cstring>

#include "dsp_math.h"

namespace pulse {
namespace {

inline uint32_t rdU32(const uint8_t* p) noexcept {
  return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) | (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}
inline uint16_t rdU16(const uint8_t* p) noexcept {
  return static_cast<uint16_t>(p[0] | (p[1] << 8));
}
inline int32_t rdI32(const uint8_t* p) noexcept { return static_cast<int32_t>(rdU32(p)); }
inline float rdF32(const uint8_t* p) noexcept {
  const uint32_t u = rdU32(p);
  float f;
  std::memcpy(&f, &u, sizeof f);
  return f;
}

constexpr int kSectionCount = 9;  // ids 1..8 known (8 = FX_ROUTING, blob minor 1)
constexpr int kHeaderBytes = 16;

bool validNote(int n) noexcept { return n >= -1 && n <= 127; }
bool isAccent(int part) noexcept { return part == kAccentDrum || part == kAccentSynth; }

struct Span {
  const uint8_t* p = nullptr;
  uint32_t n = 0;
  bool present = false;
};

int32_t parseGlobals(const Span& s, Pattern& pt) noexcept {
  if (s.n < 4) return PE_ERR_INVALID_ARG;
  const uint32_t count = rdU32(s.p);
  if (count > 1024 || s.n != 4 + 8 * count) return PE_ERR_INVALID_ARG;
  for (uint32_t i = 0; i < count; ++i) {
    const uint8_t* r = s.p + 4 + 8 * i;
    const uint32_t id = rdU32(r);
    const float v = rdF32(r + 4);
    if (id >= static_cast<uint32_t>(PE_G_COUNT) || !isPatternGlobal(static_cast<int>(id)) || !std::isfinite(v))
      return PE_ERR_INVALID_ARG;
    pt.setGlobal(static_cast<int>(id), clampGlobalParam(static_cast<int>(id), v));  // FX_CHAIN alias
  }
  return PE_OK;
}

int32_t parsePartParams(const Span& s, Pattern& pt) noexcept {
  if (s.n < 8) return PE_ERR_INVALID_ARG;
  const uint32_t slots = rdU32(s.p), params = rdU32(s.p + 4);
  if (slots < 1 || slots > static_cast<uint32_t>(kNumPartSlots) || params < 1 || params > 64 ||
      s.n != 8 + 4 * slots * params)
    return PE_ERR_INVALID_ARG;
  for (uint32_t sl = 0; sl < slots; ++sl) {
    for (uint32_t id = 0; id < params; ++id) {
      const float v = rdF32(s.p + 8 + 4 * (sl * params + id));
      if (std::isnan(v)) continue;  // keep default
      if (!std::isfinite(v)) return PE_ERR_INVALID_ARG;
      if (id >= static_cast<uint32_t>(PE_P_COUNT)) continue;  // forward compatible
      if (isAccent(static_cast<int>(sl)) && id != PE_P_LEVEL) return PE_ERR_INVALID_ARG;
      pt.part[sl][id] = clampPartParam(static_cast<int>(id), v);
    }
  }
  return PE_OK;
}

int32_t parseSteps(const Span& s, Pattern& pt) noexcept {
  if (s.n < 4) return PE_ERR_INVALID_ARG;
  const uint32_t count = rdU32(s.p);
  if (count > 65536 || s.n != 4 + 16 * count) return PE_ERR_INVALID_ARG;
  for (uint32_t i = 0; i < count; ++i) {
    const uint8_t* r = s.p + 4 + 16 * i;
    const int part = r[0], step = r[1];
    const bool on = r[2] != 0;
    if (part >= kNumPartSlots || step >= kMaxSteps) return PE_ERR_INVALID_ARG;
    StepData sd;  // off = default step (pe_set_step(on = 0))
    if (on) {
      int n[4] = {static_cast<int8_t>(r[4]), static_cast<int8_t>(r[5]), static_cast<int8_t>(r[6]),
                  static_cast<int8_t>(r[7])};
      float vel = rdF32(r + 8), gate = rdF32(r + 12);
      if (isAccent(part)) {
        n[0] = 60;
        n[1] = n[2] = n[3] = -1;
        vel = 1.0f;
        gate = 0.5f;
      }
      if (!validNote(n[0]) || !validNote(n[1]) || !validNote(n[2]) || !validNote(n[3]) || !std::isfinite(vel) ||
          !std::isfinite(gate))
        return PE_ERR_INVALID_ARG;
      sd.on = true;
      for (int k = 0; k < kNotesPerStep; ++k) sd.notes[k] = static_cast<int8_t>(n[k]);
      sd.velocity = clampf(vel, 0.0f, 1.0f);
      sd.gate = clampf(gate, 0.0f, PE_MAX_GATE_STEPS);
      decodeStepFlags(sd, static_cast<uint32_t>(r[2]) | (static_cast<uint32_t>(r[3]) << 8));  // v3.1
    }
    pt.steps[part][step] = sd;
  }
  return PE_OK;
}

int32_t parseMotion(const Span& s, Pattern& pt) noexcept {
  if (s.n < 4) return PE_ERR_INVALID_ARG;
  const uint32_t lanes = rdU32(s.p);
  if (lanes > 4096) return PE_ERR_INVALID_ARG;
  uint32_t off = 4;
  for (uint32_t l = 0; l < lanes; ++l) {
    if (s.n - off < 20) return PE_ERR_INVALID_ARG;
    const uint8_t* r = s.p + off;
    const int part = r[0], param = r[1];
    if (part >= kNumPartSlots || !isMotionParam(param) || (isAccent(part) && param != PE_P_LEVEL))
      return PE_ERR_INVALID_ARG;
    uint32_t mask[4];
    uint32_t pop = 0;
    for (int w = 0; w < 4; ++w) {
      mask[w] = rdU32(r + 4 + 4 * w);
      pop += static_cast<uint32_t>(popCount(mask[w]));
    }
    off += 20;
    if ((s.n - off) / 4 < pop) return PE_ERR_INVALID_ARG;
    const uint8_t* v = s.p + off;
    for (int w = 0; w < 4; ++w) {
      for (uint32_t m = mask[w]; m != 0; m &= m - 1) {
        const int step = 32 * w + lowestBit(m);
        const float value = rdF32(v);
        v += 4;
        if (!std::isfinite(value)) return PE_ERR_INVALID_ARG;
        pt.setMotion(part, param, step, value);
      }
    }
    off += 4 * pop;
  }
  return off == s.n ? PE_OK : PE_ERR_INVALID_ARG;
}

int32_t parseFx(const Span& s, Pattern& pt) noexcept {
  if (s.n < 4) return PE_ERR_INVALID_ARG;
  const uint32_t count = rdU32(s.p);
  if (count > static_cast<uint32_t>(kFxSlots) || s.n != 4 + 16 * count) return PE_ERR_INVALID_ARG;
  for (uint32_t slot = 0; slot < count; ++slot) {
    const uint8_t* r = s.p + 4 + 16 * slot;
    const uint32_t flags = rdU32(r);
    const float type = rdF32(r + 4), p1 = rdF32(r + 8), p2 = rdF32(r + 12);
    if (flags & ~7u) return PE_ERR_INVALID_ARG;
    if (((flags & 1) && !std::isfinite(type)) || ((flags & 2) && !std::isfinite(p1)) ||
        ((flags & 4) && !std::isfinite(p2)))
      return PE_ERR_INVALID_ARG;
    if (flags & 1) {
      const float t = clampGlobalParam(PE_G_MFX_TYPE, type);
      if (slot == 0) {
        pt.global[PE_G_MFX_TYPE] = t;
      } else {
        pt.fx[slot].type = t;
      }
    }
    if (flags & 2) pt.fx[slot].p1 = clampf(p1, 0.0f, 1.0f);
    if (flags & 4) pt.fx[slot].p2 = clampf(p2, 0.0f, 1.0f);
    if (slot == 0 && (flags & 6)) pt.fx[0].p12Set = true;
  }
  return PE_OK;
}

int32_t parseFxMotion(const Span& s, Pattern& pt) noexcept {
  if (s.n < 4) return PE_ERR_INVALID_ARG;
  const uint32_t count = rdU32(s.p);
  if (count > 65536 || s.n != 4 + 12 * count) return PE_ERR_INVALID_ARG;
  for (uint32_t i = 0; i < count; ++i) {
    const uint8_t* r = s.p + 4 + 12 * i;
    const int slot = r[0], step = r[1], on = static_cast<int8_t>(r[2]);
    const float p1 = rdF32(r + 4), p2 = rdF32(r + 8);
    if (slot >= kFxSlots || step >= kMaxSteps || on < -1 || on > 1 || std::isinf(p1) || std::isinf(p2))
      return PE_ERR_INVALID_ARG;
    pt.setFxMotion(slot, step, on, p1, p2);
  }
  return PE_OK;
}

// Ticks are < PE_MAX_STEPS * 32 (pe_add_timed_event range).
constexpr int kTickRange = PE_MAX_STEPS * 32;

int32_t parseEvents(const Span& s, Pattern& pt) noexcept {
  if (s.n < 4) return PE_ERR_INVALID_ARG;
  const uint32_t count = rdU32(s.p);
  if (count > static_cast<uint32_t>(kMaxTimedEvents) || s.n != 4 + 16 * count) return PE_ERR_INVALID_ARG;
  // Stable counting sort by tick (== repeated sorted insertion, but O(n + K)
  // instead of O(n^2) for unsorted input): pass 1 counts, pass 2 places.
  uint16_t start[kTickRange];
  std::memset(start, 0, sizeof start);
  for (uint32_t i = 0; i < count; ++i) {
    const int32_t tick = rdI32(s.p + 4 + 16 * i);
    if (tick < 0 || tick >= kTickRange) return PE_ERR_INVALID_ARG;
    ++start[tick];
  }
  uint32_t sum = 0;
  for (int t = 0; t < kTickRange; ++t) {
    const uint32_t c = start[t];
    start[t] = static_cast<uint16_t>(sum);
    sum += c;
  }
  for (uint32_t i = 0; i < count; ++i) {
    const uint8_t* r = s.p + 4 + 16 * i;
    const int32_t tick = rdI32(r);
    const int type = r[4];
    int part = r[5];
    int param = static_cast<int16_t>(rdU16(r + 6));
    const float value = rdF32(r + 8), value2 = rdF32(r + 12);
    // Same checks as pe_add_timed_event.
    if (tick < 0 || tick >= PE_MAX_STEPS * 32 || type >= PE_EV_COUNT || !std::isfinite(value) ||
        !std::isfinite(value2))
      return PE_ERR_INVALID_ARG;
    switch (type) {
      case PE_EV_NOTE_ON:
        if (part >= kNumParts || param < 0 || param > 127) return PE_ERR_INVALID_ARG;
        break;
      case PE_EV_NOTE_OFF:
        if (part >= kNumParts || param < -1 || param > 127) return PE_ERR_INVALID_ARG;
        break;
      case PE_EV_PART_PARAM:
        if (part >= kNumPartSlots || param < 0 || param >= PE_P_COUNT) return PE_ERR_INVALID_ARG;
        if (isAccent(part) && param != PE_P_LEVEL) return PE_ERR_INVALID_ARG;
        break;
      case PE_EV_GLOBAL_PARAM:
        if (param < 0 || param >= PE_G_COUNT) return PE_ERR_INVALID_ARG;
        part = 0;
        break;
      case PE_EV_FX_PARAM:
        if (part >= kFxSlots || param < PE_FX_TYPE || param > PE_FX_INPUT) return PE_ERR_INVALID_ARG;
        if (param == PE_FX_INPUT && fxInputValue(part, value) < -1) return PE_ERR_INVALID_ARG;
        break;
      case PE_EV_RIBBON:
        if (part >= kNumParts || param < 0 || param > 3) return PE_ERR_INVALID_ARG;
        break;
      default:  // MUTE, ROLL_HOLD, PITCH_BEND
        if (part >= kNumParts) return PE_ERR_INVALID_ARG;
        param = 0;
        break;
    }
    TimedEvent ev;
    ev.tick = tick;
    ev.type = static_cast<uint8_t>(type);
    ev.part = static_cast<int8_t>(part);
    ev.param = static_cast<int16_t>(static_cast<int8_t>(param));  // = command path (int8 field)
    ev.value = value;
    ev.value2 = value2;
    pt.events[start[tick]++] = ev;
  }
  pt.eventCount = static_cast<int>(count);
  return PE_OK;
}

// Section 8 (blob minor 1): u32 slotCount (0 = keep, 1..8) | u32 n (<= 8) |
// n x i32 input of slot i (-1 parts, 0..i-1). Applied last (after GLOBALS,
// whose PE_G_FX_CHAIN alias it overrides).
int32_t parseFxRouting(const Span& s, Pattern& pt) noexcept {
  if (s.n < 8) return PE_ERR_INVALID_ARG;
  const uint32_t count = rdU32(s.p), n = rdU32(s.p + 4);
  if (count > static_cast<uint32_t>(kFxSlots) || n > static_cast<uint32_t>(kFxSlots) || s.n != 8 + 4 * n)
    return PE_ERR_INVALID_ARG;
  for (uint32_t i = 0; i < n; ++i) {
    const int32_t in = rdI32(s.p + 8 + 4 * i);
    if (in < -1 || in >= static_cast<int32_t>(i)) return PE_ERR_INVALID_ARG;
    pt.fx[i].input = static_cast<int8_t>(in);
  }
  if (count > 0) pt.setGlobal(PE_G_FX_SLOT_COUNT, static_cast<float>(count));
  return PE_OK;
}

}  // namespace

int32_t parsePatternBlob(const uint8_t* data, int len, Pattern& pt) noexcept {
  if (!data || len < kHeaderBytes || len > PE_BLOB_MAX_BYTES) return PE_ERR_INVALID_ARG;
  if (rdU32(data) != PE_PATTERN_BLOB_MAGIC || rdU16(data + 4) != PE_PATTERN_BLOB_VERSION ||
      rdU16(data + 6) != kHeaderBytes || rdU32(data + 8) != static_cast<uint32_t>(len) || rdU32(data + 12) != 0)
    return PE_ERR_INVALID_ARG;
  Span sec[kSectionCount];
  uint32_t off = kHeaderBytes;
  const uint32_t total = static_cast<uint32_t>(len);
  while (off < total) {
    if (total - off < 8) return PE_ERR_INVALID_ARG;
    const uint16_t id = rdU16(data + off);
    const uint32_t bytes = rdU32(data + off + 4);
    off += 8;
    if ((bytes & 3) != 0 || bytes > total - off) return PE_ERR_INVALID_ARG;
    if (id >= 1 && id < kSectionCount) {
      if (sec[id].present) return PE_ERR_INVALID_ARG;  // each section at most once
      sec[id].present = true;
      sec[id].p = data + off;
      sec[id].n = bytes;
    } else if (id == 0) {
      return PE_ERR_INVALID_ARG;
    }  // unknown ids >= 9: skipped (forward compatible)
    off += bytes;
  }
  pt.setDefaults();
  using Fn = int32_t (*)(const Span&, Pattern&) noexcept;
  static constexpr Fn kParsers[kSectionCount] = {nullptr,     parseGlobals, parsePartParams, parseSteps,
                                                 parseMotion, parseFx,      parseFxMotion,   parseEvents,
                                                 parseFxRouting};
  for (int id = 1; id < kSectionCount; ++id) {
    if (!sec[id].present) continue;
    const int32_t r = kParsers[id](sec[id], pt);
    if (r != PE_OK) return r;
  }
  pt.updatePlayed();
  return PE_OK;
}

}  // namespace pulse
