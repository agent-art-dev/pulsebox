// samples.h — user sample buffers (main thread allocates, audio thread uses,
// audio thread retires, main thread frees in pe_collect_garbage).
#pragma once

#include <cstdint>

#include "constants.h"

namespace pulse {

struct SampleBuffer {
  float* data = nullptr;  // interleaved, frames * channels
  int32_t frames = 0;
  int32_t channels = 1;
  double sampleRate = 48000.0;
};

/// Audio-thread view of one sample slot.
struct SampleSlot {
  SampleBuffer* buffer = nullptr;
  int32_t start = 0;
  int32_t end = 0;          // <= start: whole sample
  int32_t loopStart = -1;   // -1 = no loop
  int32_t rootNote = 60;
};

}  // namespace pulse
