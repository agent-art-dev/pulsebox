// tables.cpp
#include "tables.h"

#include <atomic>
#include <cmath>
#include <cstring>

#include "dsp/dsp_api.h"

namespace pulse {
namespace {

using S = ModShape;
using T = ModTarget;

constexpr ModType kMod[] = {
    {"Off", S::None, T::None, false, 1.0f},
    {"LFO Tri > Pitch", S::Tri, T::Pitch, false, 1.0f},
    {"LFO Tri > Cutoff", S::Tri, T::Cutoff, false, 1.0f},
    {"LFO Tri > Amp", S::Tri, T::Amp, false, 1.0f},
    {"LFO Tri > Pan", S::Tri, T::Pan, false, 1.0f},
    {"LFO Sine > Pitch", S::Sine, T::Pitch, false, 1.0f},
    {"LFO Saw > Pitch", S::SawUp, T::Pitch, false, 1.0f},
    {"LFO Saw > Cutoff", S::SawUp, T::Cutoff, false, 1.0f},
    {"LFO Square > Pitch", S::Square, T::Pitch, false, 1.0f},
    {"LFO Square > Cutoff", S::Square, T::Cutoff, false, 1.0f},
    {"LFO Square > Amp", S::Square, T::Amp, false, 1.0f},
    {"LFO S&H > Pitch", S::SampleHold, T::Pitch, false, 1.0f},
    {"LFO S&H > Cutoff", S::SampleHold, T::Cutoff, false, 1.0f},
    {"LFO Random > Cutoff", S::SmoothRandom, T::Cutoff, false, 1.0f},
    {"LFO Random > Pan", S::SmoothRandom, T::Pan, false, 1.0f},
    {"Sync Tri > Cutoff", S::Tri, T::Cutoff, true, 1.0f},
    {"Sync Tri > Pan", S::Tri, T::Pan, true, 1.0f},
    {"Sync Saw > Pitch", S::SawUp, T::Pitch, true, 1.0f},
    {"Sync Saw > Cutoff", S::SawUp, T::Cutoff, true, 1.0f},
    {"Sync Saw Down > Amp", S::SawDown, T::Amp, true, 1.0f},
    {"Sync Square > Amp", S::Square, T::Amp, true, 1.0f},
    {"Sync S&H > Cutoff", S::SampleHold, T::Cutoff, true, 1.0f},
    {"EG > Pitch Up", S::Eg, T::Pitch, false, 1.0f},
    {"EG > Pitch Down", S::Eg, T::Pitch, false, -1.0f},
    {"EG > Cutoff", S::Eg, T::Cutoff, false, 1.0f},
    // v3 generic types (destination / sync from PE_P_MOD_DEST / PE_P_MOD_SYNC).
    {"Saw", S::SawUp, T::Pitch, false, 1.0f, true},
    {"Square", S::Square, T::Pitch, false, 1.0f, true},
    {"Triangle", S::Tri, T::Pitch, false, 1.0f, true},
    {"S&H", S::SampleHold, T::Pitch, false, 1.0f, true},
    {"Envelope", S::Eg, T::Pitch, false, 1.0f, true},
};
constexpr int kModCount = static_cast<int>(sizeof(kMod) / sizeof(kMod[0]));

// Offsets in fractions of a step (+ = late), velocity scales (1 = unchanged).
constexpr GrooveTemplate kGroove[] = {
    {"Off", {0}, {1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}},
    {"Shuffle",
     {0, .33f, 0, .33f, 0, .33f, 0, .33f, 0, .33f, 0, .33f, 0, .33f, 0, .33f},
     {1, .8f, .95f, .8f, 1, .8f, .95f, .8f, 1, .8f, .95f, .8f, 1, .8f, .95f, .8f}},
    {"Shuffle Heavy",
     {0, .5f, 0, .5f, 0, .5f, 0, .5f, 0, .5f, 0, .5f, 0, .5f, 0, .5f},
     {1, .7f, .9f, .75f, 1, .7f, .9f, .75f, 1, .7f, .9f, .75f, 1, .7f, .9f, .75f}},
    {"Hip-Hop",
     {0, .28f, .06f, .3f, .04f, .28f, .08f, .3f, 0, .28f, .06f, .3f, .05f, .28f, .08f, .32f},
     {1, .65f, .85f, .7f, .95f, .6f, .85f, .7f, 1, .65f, .85f, .7f, .95f, .6f, .85f, .75f}},
    {"Funk",
     {0, .12f, -.04f, .1f, 0, .14f, -.05f, .1f, 0, .12f, -.04f, .1f, 0, .14f, -.05f, .12f},
     {1, .6f, .85f, .7f, .9f, .6f, .95f, .65f, 1, .6f, .85f, .75f, .9f, .6f, .95f, .7f}},
    {"Bossa",
     {0, .06f, 0, .04f, 0, .06f, 0, .04f, 0, .06f, 0, .04f, 0, .06f, 0, .04f},
     {1, .6f, .7f, 1, .6f, .7f, 1, .6f, .7f, .6f, 1, .6f, .7f, 1, .6f, .7f}},
    {"House Push",
     {0, .05f, -.08f, .05f, 0, .05f, -.08f, .05f, 0, .05f, -.08f, .05f, 0, .05f, -.08f, .05f},
     {.9f, .7f, 1, .7f, .9f, .7f, 1, .7f, .9f, .7f, 1, .7f, .9f, .7f, 1, .7f}},
    {"Laid-back",
     {0, .12f, .08f, .14f, .16f, .12f, .08f, .14f, .02f, .12f, .08f, .14f, .16f, .12f, .08f, .14f},
     {1, .75f, .85f, .75f, .95f, .75f, .85f, .75f, 1, .75f, .85f, .75f, .95f, .75f, .85f, .75f}},
    {"Drunken",
     {0, .18f, -.12f, .22f, .08f, -.1f, .16f, .05f, -.06f, .2f, -.15f, .12f, .1f, -.08f, .24f, -.04f},
     {1, .72f, .9f, .66f, .94f, .8f, .7f, .88f, .97f, .68f, .84f, .74f, .92f, .7f, .86f, .78f}},
    {"Triplet Feel",
     {0, .17f, .33f, .25f, 0, .17f, .33f, .25f, 0, .17f, .33f, .25f, 0, .17f, .33f, .25f},
     {1, .75f, .9f, .7f, 1, .75f, .9f, .7f, 1, .75f, .9f, .7f, 1, .75f, .9f, .7f}},
    {"Rush",
     {0, -.12f, -.06f, -.14f, -.02f, -.12f, -.06f, -.14f, 0, -.12f, -.06f, -.14f, -.02f, -.12f, -.06f, -.14f},
     {1, .8f, .9f, .85f, 1, .8f, .9f, .85f, 1, .8f, .9f, .85f, 1, .8f, .9f, .85f}},
    {"Dembow",
     {0, 0, 0, .04f, 0, 0, .04f, 0, 0, 0, 0, .04f, 0, 0, .04f, 0},
     {1, .6f, .7f, 1, .9f, .6f, 1, .6f, 1, .6f, .7f, 1, .9f, .6f, 1, .6f}},
    {"Half-time Swing",
     {0, .08f, .33f, .08f, 0, .08f, .33f, .08f, 0, .08f, .33f, .08f, 0, .08f, .33f, .08f},
     {1, .7f, .85f, .7f, .9f, .7f, .85f, .7f, 1, .7f, .85f, .7f, .9f, .7f, .85f, .7f}},
};
constexpr int kGrooveCount = static_cast<int>(sizeof(kGroove) / sizeof(kGroove[0]));

using O = ArpOrder;
constexpr uint16_t kAll = 0xFFFF;
// Masks are written tick 0 first (bit i = tick i).
constexpr uint16_t bits(const char* s) {
  uint16_t m = 0;
  for (int i = 0; i < 16 && s[i]; ++i)
    if (s[i] == 'x') m = static_cast<uint16_t>(m | (1u << i));
  return m;
}
constexpr ArpPattern kArp[] = {
    {"Up", O::Up, 1, 1, kAll, false},
    {"Down", O::Down, 1, 1, kAll, false},
    {"Up-Down", O::UpDown, 1, 1, kAll, false},
    {"Down-Up", O::DownUp, 1, 1, kAll, false},
    {"Random", O::Random, 1, 1, kAll, false},
    {"As Played", O::AsPlayed, 1, 1, kAll, false},
    {"Up 2 Oct", O::Up, 2, 1, kAll, false},
    {"Down 2 Oct", O::Down, 2, 1, kAll, false},
    {"Up Stutter", O::Up, 1, 2, kAll, false},
    {"Chord Gate", O::Chord, 1, 1, kAll, false},
    {"Gate Offbeat", O::Chord, 1, 1, bits(".x.x.x.x.x.x.x.x"), false},
    {"Gate Dotted", O::Chord, 1, 1, bits("x..x..x..x..x..x"), false},
    {"Trance Gate A", O::Chord, 1, 1, bits("x.xx.xx.x.xx.xx."), false},
    {"Trance Gate B", O::Chord, 1, 1, bits("xx.x.xx.xx.x.x.x"), false},
    {"Trance Gate C", O::Chord, 1, 1, bits("xxxx.xx.xxx..x.x"), false},
    {"Echo Fade", O::Chord, 1, 1, kAll, true},
};
constexpr int kArpCount = static_cast<int>(sizeof(kArp) / sizeof(kArp[0]));

int clampIndex(int i, int n) { return i < 0 ? 0 : (i >= n ? n - 1 : i); }

// dB trims per model (see oscLevelTrim()). Generated by level_probe --raw:
// trim = kTargetLufs - measured.
struct Trim {
  const char* name;
  float db;
};
constexpr Trim kTrims[] = {
#include "level_trims.inc"
};
constexpr int kMaxOscTypes = 256;
struct TrimTable {
  float gain[kMaxOscTypes];
  TrimTable() noexcept {
    const int n = ::pe::dsp::oscCount();
    for (int t = 0; t < kMaxOscTypes; ++t) {
      gain[t] = 1.0f;
      if (t >= n) continue;
      const char* name = ::pe::dsp::oscName(t);
      for (const Trim& tr : kTrims)
        if (name && std::strcmp(name, tr.name) == 0) gain[t] = std::pow(10.0f, tr.db / 20.0f);
    }
  }
};
// Built on first use (thread-safe static init); the engine constructor
// touches it on the control thread so the audio thread never builds it.
const TrimTable& trimTable() noexcept {
  static const TrimTable table;
  return table;
}
std::atomic<bool> g_trimsEnabled{true};

}  // namespace

int modCount() noexcept { return kModCount; }
const ModType& modType(int index) noexcept { return kMod[clampIndex(index, kModCount)]; }
ModTarget modDestTarget(int dest) noexcept {
  switch (dest) {
    case 0: return T::Pitch;
    case 1: return T::Amp;
    case 2: return T::Pan;
    case 3: return T::Edit1;
    case 4: return T::Edit2;
    case 5: return T::Cutoff;
    default: return T::None;
  }
}

int grooveCount() noexcept { return kGrooveCount; }
const GrooveTemplate& grooveTemplate(int index) noexcept { return kGroove[clampIndex(index, kGrooveCount)]; }
int arpCount() noexcept { return kArpCount; }
const ArpPattern& arpPattern(int index) noexcept { return kArp[clampIndex(index, kArpCount)]; }

float oscLevelTrim(int oscType) noexcept {
  if (!g_trimsEnabled.load(std::memory_order_relaxed) || oscType < 0 || oscType >= kMaxOscTypes) return 1.0f;
  return trimTable().gain[oscType];
}

void setLevelTrimsEnabled(bool on) noexcept { g_trimsEnabled.store(on, std::memory_order_relaxed); }

int arpDivision(float rate) noexcept {
  static constexpr int kDiv[8] = {4, 8, 12, 16, 24, 32, 48, 64};
  float r = rate < 0.0f ? 0.0f : (rate > 1.0f ? 1.0f : rate);
  return kDiv[static_cast<int>(std::lround(r * 7.0f))];
}

}  // namespace pulse

extern "C" void pe_debug_disable_level_trims(int disable) { pulse::setLevelTrimsEnabled(disable == 0); }
