// tables.h — tables owned by the engine core: modulation types, groove
// templates and gate-arpeggiator patterns. (OSC/FILTER/IFX/MFX tables live in
// the DSP library, see dsp/dsp_api.h; pe_table_* forwards to them.)
#pragma once

#include <cstdint>

namespace pulse {

// ---------------------------------------------------------------- MOD
enum class ModShape : uint8_t { None, Tri, SawUp, SawDown, Square, SampleHold, SmoothRandom, Sine, Eg };
enum class ModTarget : uint8_t { None, Pitch, Cutoff, Amp, Pan, Edit1, Edit2 };

struct ModType {
  const char* name;
  ModShape shape;
  ModTarget target;
  bool synced;     // speed maps to 1/32 .. 4 bars (tempo-synced, transport-aligned)
  float sign;      // EG > Pitch up (+1) / down (-1)
  bool classic = false;  // v3 generic type: classic speed curve, dest/sync from PE_P_MOD_DEST/SYNC
};

/// PE_P_MOD_DEST value -> target (-1 / out of range: None = keep the table's).
ModTarget modDestTarget(int dest) noexcept;

int modCount() noexcept;
const ModType& modType(int index) noexcept;  // clamped

// ---------------------------------------------------------------- GROOVE
/// Per-step (16-step cycle) timing offset (fraction of a step, + = late) and
/// velocity scale, both scaled by PE_G_GROOVE_DEPTH.
struct GrooveTemplate {
  const char* name;
  float offset[16];
  float velocity[16];
};

int grooveCount() noexcept;
const GrooveTemplate& grooveTemplate(int index) noexcept;  // clamped

// ---------------------------------------------------------------- ARP
enum class ArpOrder : uint8_t { Up, Down, UpDown, DownUp, Random, AsPlayed, Chord };

struct ArpPattern {
  const char* name;
  ArpOrder order;
  uint8_t octaves;     // 1 or 2 (notes repeated an octave up)
  uint8_t repeats;     // each note played `repeats` times in a row
  uint16_t mask;       // 16-tick rhythm, bit i = tick i plays
  bool fade;           // velocity steps down 1, .75, .5, .25 over 4 ticks
};

int arpCount() noexcept;
const ArpPattern& arpPattern(int index) noexcept;  // clamped

/// PE_G_ARP_RATE 0..1 -> note division (4 = quarter ... 64 = 1/64), 8 steps
/// including triplets: 1/4, 1/8, 1/12, 1/16, 1/24, 1/32, 1/48, 1/64.
int arpDivision(float rate) noexcept;

// ---------------------------------------------------------------- level trims
/// Per oscillator model loudness trim (linear) applied by the core so that all
/// models sit at about the same perceived level (BS.1770 K-weighted, measured
/// with native_test/tools/level_probe) at the same LEVEL. Keyed by model name;
/// unknown models get 1.
float oscLevelTrim(int oscType) noexcept;
void setLevelTrimsEnabled(bool on) noexcept;  // test hook (level_probe --raw)

}  // namespace pulse
