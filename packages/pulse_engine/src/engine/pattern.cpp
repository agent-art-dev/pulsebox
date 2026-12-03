// pattern.cpp
#include "pattern.h"

#include <cmath>
#include <cstring>

#include "dsp/dsp_api.h"
#include "dsp_math.h"
#include "tables.h"

namespace pulse {
namespace dsp = ::pe::dsp;
namespace {

// Motion lanes (order = lane index). v2 lanes first.
constexpr int kLaneParams[kMotionLanes] = {
    PE_P_LEVEL,    PE_P_PAN,       PE_P_PITCH,       PE_P_OSC_EDIT, PE_P_CUTOFF,    PE_P_RESONANCE,
    PE_P_EG_INT,   PE_P_MOD_DEPTH, PE_P_MOD_SPEED,   PE_P_ATTACK,   PE_P_DECAY,     PE_P_MFX_SEND,
    PE_P_IFX_ON,   PE_P_IFX_EDIT,  PE_P_OSC_EDIT2,   PE_P_DRIVE,    PE_P_MOD_TYPE,  PE_P_FILTER_TYPE,
    PE_P_AMP_EG,   PE_P_MOD_DEST,  PE_P_MOD_SYNC,    PE_P_ROLL,     PE_P_FX_SELECT};

struct LaneTable {
  int8_t lane[PE_P_COUNT];
  constexpr LaneTable() : lane() {
    for (int i = 0; i < PE_P_COUNT; ++i) lane[i] = -1;
    for (int l = 0; l < kMotionLanes; ++l) lane[kLaneParams[l]] = static_cast<int8_t>(l);
  }
};
constexpr LaneTable kLanes{};

int maxIndex(int count) { return count > 0 ? count - 1 : 0; }

int firstOscOfCategory(int cat, int fallback) {
  const int n = dsp::oscCount();
  for (int i = 0; i < n; ++i)
    if (dsp::oscCategory(i) == cat) return i;
  return fallback;
}
int firstFilterOfCategory(int cat) {
  const int n = dsp::filterCount();
  for (int i = 0; i < n; ++i)
    if (dsp::filterCategory(i) == cat) return i;
  return 0;
}

struct PartDefaults {
  int osc;
  float level, pan, pitch, glide, edit;
  bool lowpass;
  float cutoff, reso, egInt, attack, decay, ampEg;
  int assign;
};

PartDefaults partDefaults(int part) {
  using D = dsp::DefaultOsc;
  //               osc  level pan  pitch glide edit  lp     cut  reso egint atk  dec  ampEg assign
  switch (part) {
    case 0: return {D::kick(), .85f, 0, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 1: return {D::snare(), .75f, 0, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 2: return {D::hatClosed(), .6f, .2f, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 3: return {D::hatOpen(), .5f, -.15f, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 4: return {D::clap(), .7f, 0, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 5: return {D::tom(), .7f, -.1f, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 6: return {firstOscOfCategory(PE_OSC_CAT_PERC, D::tom()), .6f, .3f, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    case 7: return {firstOscOfCategory(PE_OSC_CAT_CYMBAL, D::hatOpen()), .45f, -.3f, 0, 0, .5f, false, 1, .1f, 0, 0, .5f, 1, 0};
    // Synths: AD decays 0.7..0.72 = 0.54..0.6 s; bass, lead, pad and part 13 use
    // the gate envelope (note length = step gate / key hold, release = 12 ms).
    case 8: return {D::saw(), .8f, 0, 0, .1f, .3f, true, .52f, .3f, .3f, 0, .66f, 0, 1};     // saw bass, Mono2, gate (step length)
    case 9: return {D::square(), .6f, .1f, 0, .05f, .4f, true, .62f, .25f, .2f, 0, .62f, 0, 0};  // square lead, Mono1, gate
    case 10: return {D::sine(), .55f, 0, 0, 0, .3f, true, .8f, .1f, 0, .45f, .72f, 0, 2};     // soft pad, Poly1, gate
    case 11: return {D::saw(), .55f, -.2f, 0, 0, .5f, true, .66f, .2f, .15f, .02f, .7f, 1, 2};
    case 12: return {D::square(), .5f, .2f, 0, 0, .3f, true, .6f, .15f, .1f, .01f, .6f, 0, 2};
    case 13: return {D::saw(), .5f, 0, 12, 0, .6f, true, .7f, .2f, .2f, 0, .7f, 1, 2};
    case 14: return {D::sine(), .6f, -.3f, 0, 0, .5f, true, 1, .1f, 0, 0, .72f, 1, 3};
    default: return {D::square(), .5f, .3f, -12, 0, .5f, true, .6f, .3f, .3f, 0, .7f, 1, 2};
  }
}

}  // namespace

int laneOf(int id) noexcept { return (id >= 0 && id < PE_P_COUNT) ? kLanes.lane[id] : -1; }
bool isMotionParam(int id) noexcept { return laneOf(id) >= 0; }
int laneParam(int lane) noexcept { return kLaneParams[lane < 0 ? 0 : (lane >= kMotionLanes ? kMotionLanes - 1 : lane)]; }

bool isTrigHoldParam(int id) noexcept {
  switch (id) {
    case PE_P_MOD_TYPE:
    case PE_P_FILTER_TYPE:
    case PE_P_AMP_EG:
    case PE_P_MFX_SEND:
    case PE_P_IFX_ON:
    case PE_P_MOD_DEST:
    case PE_P_MOD_SYNC:
    case PE_P_ROLL:
    case PE_P_FX_SELECT: return true;
    default: return false;
  }
}

bool playsWithoutMotionSeq(int id) noexcept { return isTrigHoldParam(id) && id != PE_P_MFX_SEND && id != PE_P_IFX_ON; }

bool isPatternGlobal(int id) noexcept {
  return (id >= 0 && id <= PE_G_MFX_TYPE) || (id >= PE_G_LAST_STEP && id <= PE_G_ARP_SPAN) ||
         id == PE_G_FX_SLOT_COUNT;
}

int fxInputValue(int slot, float value) noexcept {
  if (!std::isfinite(value)) return -2;
  const float r = std::round(value);
  if (r < -1.0f || r >= static_cast<float>(slot)) return -2;
  return static_cast<int>(r);
}

void legacyChainInputs(int mode, int8_t* in1, int8_t* in2) noexcept {
  *in1 = (mode == 1 || mode == 3) ? 0 : -1;  // slot 1 <- slot 0
  *in2 = (mode == 2 || mode == 3) ? 1 : -1;  // slot 2 <- slot 1
}

void Pattern::setGlobal(int id, float v) noexcept {
  global[id] = v;
  switch (id) {
    case PE_G_FX_CHAIN: legacyChainInputs(static_cast<int>(v), &fx[1].input, &fx[2].input); break;
    case PE_G_LENGTH:
    case PE_G_LAST_STEP: updatePlayed(); break;
    default: break;
  }
}

int ticksPerStep(int beat) noexcept {
  static constexpr int kTps[4] = {24, 12, 32, 16};  // 16th, 32nd, 8th triplet, 16th triplet
  return kTps[beat < 0 ? 0 : (beat > 3 ? 3 : beat)];
}

float clampPartParam(int id, float v) noexcept {
  switch (id) {
    case PE_P_OSC_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(dsp::oscCount()))));
    case PE_P_FILTER_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(dsp::filterCount()))));
    case PE_P_MOD_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(modCount()))));
    case PE_P_IFX_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(dsp::ifxCount()))));
    case PE_P_PAN:
    case PE_P_MOD_DEPTH: return clampf(v, -1.0f, 1.0f);
    case PE_P_PITCH: return clampf(v, -24.0f, 24.0f);
    case PE_P_EG_INT: return clampf(v, -1.0f, 1.0f);
    case PE_P_AMP_EG:
    case PE_P_MFX_SEND:
    case PE_P_IFX_ON:
    case PE_P_MUTE: return v >= 0.5f ? 1.0f : 0.0f;
    case PE_P_VOICE_ASSIGN: return std::round(clampf(v, 0.0f, 3.0f));
    case PE_P_MOTION_SEQ: return std::round(clampf(v, 0.0f, 2.0f));
    case PE_P_SAMPLE_SLOT: return std::round(clampf(v, -1.0f, static_cast<float>(kMaxSamples - 1)));
    case PE_P_SAMPLE_GAIN: return clampf(v, 0.0f, 12.0f);
    case PE_P_OSC_WAVE: return std::round(clampf(v, 0.0f, static_cast<float>(kMaxRomWaves - 1)));
    case PE_P_MOD_DEST: return std::round(clampf(v, -1.0f, 5.0f));
    case PE_P_MOD_SYNC: return std::round(clampf(v, -1.0f, 1.0f));
    case PE_P_FINE_TUNE: return clampf(v, -50.0f, 50.0f);
    case PE_P_ROLL:
    case PE_P_SWING_SW:
    case PE_P_OUT_BUS:
    case PE_P_GLIDE_MODE: return v >= 0.5f ? 1.0f : 0.0f;
    case PE_P_ACCENT_GROUP:
    case PE_P_PART_KIND: return std::round(clampf(v, 0.0f, 2.0f));
    case PE_P_FX_SELECT: return std::round(clampf(v, 0.0f, static_cast<float>(kFxSlots - 1)));  // 0..7
    case PE_P_CHOKE_GROUP: return std::round(clampf(v, 0.0f, static_cast<float>(PE_MAX_CHOKE_GROUPS)));
    case PE_P_BASE_NOTE: return std::round(clampf(v, 0.0f, 127.0f));
    case PE_P_PART_LENGTH: return std::round(clampf(v, 0.0f, static_cast<float>(kMaxSteps)));
    default: return clampf(v, 0.0f, 1.0f);
  }
}

float clampGlobalParam(int id, float v) noexcept {
  switch (id) {
    case PE_G_BPM: return clampf(v, 20.0f, 300.0f);
    case PE_G_SWING: return clampf(v, -0.75f, 0.75f);
    case PE_G_LENGTH: return std::round(clampf(v, 1.0f, static_cast<float>(kMaxSteps)));
    case PE_G_BEAT: return std::round(clampf(v, 0.0f, 3.0f));
    case PE_G_GROOVE_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(grooveCount()))));
    case PE_G_MFX_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(dsp::mfxCount()))));
    case PE_G_ARP_TYPE: return std::round(clampf(v, 0.0f, static_cast<float>(maxIndex(arpCount()))));
    case PE_G_MFX_ON:
    case PE_G_AUDIO_IN_THRU:
    case PE_G_TUBE_ON:
    case PE_G_FILL:
    case PE_G_ARP_ON: return v >= 0.5f ? 1.0f : 0.0f;
    case PE_G_METRONOME: return v >= 1.5f ? 2.0f : (v >= 0.5f ? 1.0f : 0.0f);
    case PE_G_INPUT_GAIN: return clampf(v, 0.0f, 4.0f);
    case PE_G_LAST_STEP: return std::round(clampf(v, 1.0f, static_cast<float>(PE_STEPS_PER_BAR)));
    case PE_G_ROLL_TYPE: return std::round(clampf(v, 2.0f, 4.0f));
    case PE_G_FX_CHAIN: return std::round(clampf(v, 0.0f, 3.0f));
    case PE_G_FX_SLOT_COUNT: return std::round(clampf(v, 1.0f, static_cast<float>(kFxSlots)));
    case PE_G_ARP_SCALE_MASK: return std::round(clampf(v, 0.0f, 4095.0f));
    case PE_G_ARP_SPAN: return std::round(clampf(v, 1.0f, 4.0f));
    case PE_G_TRANSPOSE: return std::round(clampf(v, -24.0f, 24.0f));
    case PE_G_MASTER_TUNE: return clampf(v, -50.0f, 50.0f);
    default: return clampf(v, 0.0f, 1.0f);
  }
}

float defaultGlobalParam(int id) noexcept {
  switch (id) {
    case PE_G_BPM: return 120.0f;
    case PE_G_LENGTH: return 16.0f;
    case PE_G_PATTERN_LEVEL: return 0.8f;
    case PE_G_GROOVE_DEPTH: return 0.5f;
    case PE_G_MFX_X:
    case PE_G_MFX_Y: return 0.5f;
    case PE_G_MASTER_LEVEL: return 0.8f;
    case PE_G_METRONOME_LEVEL: return 0.5f;
    case PE_G_INPUT_GAIN: return 1.0f;
    case PE_G_ARP_RATE: return 0.5f;
    case PE_G_ARP_GATE: return 0.5f;
    case PE_G_LAST_STEP: return 16.0f;
    case PE_G_ROLL_TYPE: return 2.0f;
    case PE_G_ARP_SCALE_MASK: return 4095.0f;
    case PE_G_ARP_SPAN: return 2.0f;
    case PE_G_TUBE_GAIN: return 0.3f;
    case PE_G_FX_SLOT_COUNT: return static_cast<float>(kFxSlotsDefault);
    default: return 0.0f;
  }
}

float defaultPartParam(int part, int id) noexcept {
  if (part >= kNumParts) {  // accent parts: only LEVEL is meaningful (default 0 = no accent)
    if (id == PE_P_LEVEL) return 0.0f;
    part = kNumParts - 1;
  }
  switch (id) {
    case PE_P_OSC_EDIT2: return 0.5f;
    case PE_P_MOD_DEST:
    case PE_P_MOD_SYNC: return -1.0f;
    case PE_P_SWING_SW: return 1.0f;
    case PE_P_BASE_NOTE: return 60.0f;
    case PE_P_OSC_WAVE:
    case PE_P_DRIVE:
    case PE_P_FINE_TUNE:
    case PE_P_ROLL:
    case PE_P_ACCENT_GROUP:
    case PE_P_FX_SELECT:
    case PE_P_CHOKE_GROUP:
    case PE_P_OUT_BUS:
    case PE_P_GLIDE_MODE:
    case PE_P_PART_LENGTH:
    case PE_P_PART_KIND: return 0.0f;
    default: break;
  }
  const PartDefaults d = partDefaults(part < 0 ? 0 : (part >= kNumParts ? kNumParts - 1 : part));
  switch (id) {
    case PE_P_OSC_TYPE: return static_cast<float>(d.osc);
    case PE_P_LEVEL: return d.level;
    case PE_P_PAN: return d.pan;
    case PE_P_PITCH: return d.pitch;
    case PE_P_GLIDE: return d.glide;
    case PE_P_OSC_EDIT: return d.edit;
    case PE_P_FILTER_TYPE: return static_cast<float>(firstFilterOfCategory(d.lowpass ? 1 : 0));
    case PE_P_CUTOFF: return d.cutoff;
    case PE_P_RESONANCE: return d.reso;
    case PE_P_EG_INT: return d.egInt;
    case PE_P_MOD_TYPE: return 0.0f;
    case PE_P_MOD_DEPTH: return 0.0f;
    case PE_P_MOD_SPEED: return 0.5f;
    case PE_P_ATTACK: return d.attack;
    case PE_P_DECAY: return d.decay;
    case PE_P_AMP_EG: return d.ampEg;
    case PE_P_MFX_SEND: return 0.0f;
    case PE_P_IFX_ON: return 0.0f;
    case PE_P_IFX_TYPE: return 0.0f;
    case PE_P_IFX_EDIT: return 0.5f;
    case PE_P_MUTE: return 0.0f;
    case PE_P_VOICE_ASSIGN: return static_cast<float>(d.assign);
    case PE_P_MOTION_SEQ: return 0.0f;
    case PE_P_SAMPLE_SLOT: return -1.0f;
    case PE_P_SAMPLE_GAIN: return 0.0f;
    default: return 0.0f;
  }
}

void Pattern::setDefaults() noexcept {
  for (int p = 0; p < kNumPartSlots; ++p)
    for (int id = 0; id < PE_P_COUNT; ++id) part[p][id] = clampPartParam(id, defaultPartParam(p, id));
  for (int g = 0; g < PE_G_COUNT; ++g) global[g] = defaultGlobalParam(g);
  for (auto& row : steps)
    for (StepData& s : row) s = StepData{};
  clearMotion(-1);
  for (int i = 0; i < kFxSlots; ++i) fx[i] = FxSlotData{};
  clearFxMotion(-1);
  eventCount = 0;
  updatePlayed();
}

int Pattern::length() const noexcept { return clampi(static_cast<int>(global[PE_G_LENGTH]), 1, kMaxSteps); }
int Pattern::lastStep() const noexcept {
  return clampi(static_cast<int>(global[PE_G_LAST_STEP]), 1, PE_STEPS_PER_BAR);
}

void Pattern::updatePlayed() noexcept {
  const int len = length(), last = lastStep();
  played.clear();
  for (int k = 0; k < len; ++k)
    if ((k % PE_STEPS_PER_BAR) < last) played.set(k);
  playedCount = played.count();
}

void Pattern::clearMotion(int p) noexcept {
  const int lo = p < 0 ? 0 : p, hi = p < 0 ? kNumPartSlots : p + 1;
  for (int i = lo; i < hi; ++i) {
    std::memset(motion[i], 0, sizeof(motion[i]));
    for (Mask128& m : motionMask[i]) m.clear();
  }
}

void Pattern::clearFxMotion(int slot) noexcept {
  const int lo = slot < 0 ? 0 : slot, hi = slot < 0 ? kFxSlots : slot + 1;
  for (int s = lo; s < hi; ++s) {
    for (FxMotionPoint& m : fxm[s]) m = FxMotionPoint{};
    fxOnMask[s].clear();
    fxP1Mask[s].clear();
    fxP2Mask[s].clear();
  }
}

void Pattern::setMotion(int p, int param, int step, float value) noexcept {
  const int lane = laneOf(param);
  if (lane < 0 || p < 0 || p >= kNumPartSlots || step < 0 || step >= kMaxSteps) return;
  if (std::isnan(value)) {
    motionMask[p][lane].reset(step);
    motion[p][lane][step] = 0.0f;
    return;
  }
  motion[p][lane][step] = clampPartParam(param, value);
  motionMask[p][lane].set(step);
}

void Pattern::setFxMotion(int slot, int step, int on, float p1, float p2) noexcept {
  if (slot < 0 || slot >= kFxSlots || step < 0 || step >= kMaxSteps) return;
  FxMotionPoint& m = fxm[slot][step];
  if (on < 0) {
    m.on = -1;
    fxOnMask[slot].reset(step);
  } else {
    m.on = on ? 1 : 0;
    fxOnMask[slot].set(step);
  }
  if (std::isnan(p1)) {
    fxP1Mask[slot].reset(step);
  } else {
    m.p1 = clampf(p1, 0.0f, 1.0f);
    fxP1Mask[slot].set(step);
  }
  if (std::isnan(p2)) {
    fxP2Mask[slot].reset(step);
  } else {
    m.p2 = clampf(p2, 0.0f, 1.0f);
    fxP2Mask[slot].set(step);
  }
}

bool Pattern::addEvent(const TimedEvent& ev) noexcept {
  if (eventCount >= kMaxTimedEvents) return false;
  int i = eventCount;
  while (i > 0 && events[i - 1].tick > ev.tick) {
    events[i] = events[i - 1];
    --i;
  }
  events[i] = ev;
  ++eventCount;
  return true;
}

namespace {
// Shared lane evaluation over the played steps (distances in played index).
template <typename Get>
bool evalLane(const Pattern& pt, const Mask128& laneMask, int k, float frac, bool smooth, float* value,
              Get get) noexcept {
  const Mask128 m = laneMask & pt.played;
  if (!m.any()) return false;
  const int prev = motionPrev(m, k);
  if (!smooth || m.single()) {
    *value = get(prev);
    return true;
  }
  const int next = motionNext(m, k);
  const float L = static_cast<float>(pt.playedCount);
  const float pos = static_cast<float>(pt.playedIndex(k)) + frac;
  float d = pos - static_cast<float>(pt.playedIndex(prev));
  if (d < 0.0f) d += L;
  float span = static_cast<float>(pt.playedIndex(next) - pt.playedIndex(prev));
  if (span <= 0.0f) span += L;
  const float t = clampf(d / span, 0.0f, 1.0f);
  const float a = get(prev), b = get(next);
  *value = a + (b - a) * t;
  return true;
}
}  // namespace

bool Pattern::laneValue(int p, int param, int k, float frac, bool smooth, float* value) const noexcept {
  const int lane = laneOf(param);
  if (lane < 0) return false;
  const float* pts = motion[p][lane];
  return evalLane(*this, motionMask[p][lane], k, frac, smooth, value, [pts](int i) { return pts[i]; });
}

bool Pattern::fxLaneValue(int slot, int which, int k, float frac, bool smooth, float* value) const noexcept {
  const FxMotionPoint* pts = fxm[slot];
  switch (which) {
    case 0: return evalLane(*this, fxOnMask[slot], k, frac, false, value,
                            [pts](int i) { return static_cast<float>(pts[i].on); });
    case 1: return evalLane(*this, fxP1Mask[slot], k, frac, smooth, value, [pts](int i) { return pts[i].p1; });
    default: return evalLane(*this, fxP2Mask[slot], k, frac, smooth, value, [pts](int i) { return pts[i].p2; });
  }
}

}  // namespace pulse
