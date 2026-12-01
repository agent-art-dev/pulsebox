// constants.h — compile-time engine limits shared by all engine modules.
#pragma once

#include <cstddef>

#include "pulse_engine.h"

namespace pulse {

constexpr int kNumParts = PE_NUM_PARTS;
constexpr int kMaxSteps = PE_MAX_STEPS;
constexpr int kNumPartSlots = PE_NUM_PART_SLOTS;  // 16 sound parts + 2 accent parts
constexpr int kAccentDrum = PE_ACCENT_PART_DRUM;
constexpr int kAccentSynth = PE_ACCENT_PART_SYNTH;
/// FX slot instances (all preallocated); a pattern uses PE_G_FX_SLOT_COUNT of them.
constexpr int kFxSlots = PE_FX_SLOTS_MAX;
constexpr int kFxSlotsDefault = PE_FX_SLOTS;
constexpr int kMaxTimedEvents = PE_MAX_TIMED_EVENTS;
constexpr int kMaxRomWaves = PE_MAX_ROM_WAVES;
constexpr int kRomSlotBase = PE_ROM_SLOT_BASE;
constexpr int kPpqn = PE_PPQN;
constexpr int kNotesPerStep = PE_NOTES_PER_STEP;
constexpr int kMaxPoly = PE_MAX_POLY;
constexpr int kMaxSamples = PE_MAX_SAMPLES;

/// Physical voices per part: PE_MAX_POLY sounding voices plus spares that let
/// stolen / retriggered voices fade out (anti-click) while the new note starts.
constexpr int kVoicesPerPart = kMaxPoly + 2;

/// Internal render chunk. Blocks handed to process() of any size are split
/// into chunks of at most this many frames (scratch buffers are this large).
constexpr int kMaxBlock = 256;
/// Control rate: modulation, motion and filter coefficients are updated at
/// least every kControlBlock samples.
constexpr int kControlBlock = 32;

/// Command ring capacity (power of two). A full v3 pattern push from the Dart
/// side is ~18*40 part params + 29 globals + 18*128 steps + motion points +
/// up to 4096 timed events; the queue holds 65536 compact (32-byte) commands,
/// so even a pattern with thousands of motion points fits between two audio
/// callbacks (no bulk path needed, see docs/DESIGN_DECISIONS.md "v3 decisions" C20).
constexpr std::size_t kCommandQueueCapacity = 65536;
/// Output event FIFO (audio -> main) capacity (power of two).
constexpr std::size_t kOutEventCapacity = 8192;

/// Sample buffers committed/freed but not yet returned by pe_collect_garbage.
constexpr int kMaxOutstandingSampleBuffers = 1536;
/// Audio -> main retire ring (must exceed outstanding + live slots).
constexpr std::size_t kRetireQueueCapacity = 4096;

constexpr int kMinSampleRate = 8000;
constexpr int kMaxSampleRate = 384000;
constexpr int kDefaultSampleRate = 48000;

}  // namespace pulse
