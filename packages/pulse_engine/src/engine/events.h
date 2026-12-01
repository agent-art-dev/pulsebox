// events.h — output event FIFO (audio thread -> command thread): sequencer,
// arp, ribbon and roll notes, loop starts and BPM-scan completion
// (pe_poll_events). The audio thread emits through an OutSink that carries the
// frame / tick of the event being processed.
#pragma once

#include <atomic>
#include <cmath>
#include <cstdint>

#include "constants.h"
#include "pulse_engine.h"
#include "spsc_queue.h"

namespace pulse {

static_assert(sizeof(pe_out_event) == 24, "pe_out_event layout (24 bytes) is part of the ABI");

using OutQueue = SpscQueue<pe_out_event, kOutEventCapacity>;

struct OutSink {
  OutQueue* queue = nullptr;
  std::atomic<int32_t>* dropped = nullptr;
  int64_t frame = 0;   // absolute frame of the event being processed
  int32_t tick = -1;   // loop tick at that frame (-1 when not playing)

  /// vel01: 0..1 (note on: mapped to 1..127; note off: 0).
  void emit(int type, int part, int note, float vel01, int step, int reserved = 0) noexcept {
    if (!queue) return;
    pe_out_event ev{};
    ev.frame = frame;
    ev.tick = tick;
    ev.type = static_cast<uint8_t>(type);
    ev.part = static_cast<uint8_t>(part);
    ev.note = static_cast<uint8_t>(note < 0 ? 0 : (note > 127 ? 127 : note));
    if (type == PE_OUT_NOTE_ON || type == PE_OUT_ARP_NOTE_ON) {
      const float v = vel01 < 0.0f ? 0.0f : (vel01 > 1.0f ? 1.0f : vel01);
      int q = static_cast<int>(std::lround(v * 127.0f));
      ev.velocity = static_cast<uint8_t>(q < 1 ? 1 : q);
    }
    ev.step = static_cast<int16_t>(step);
    ev.reserved = static_cast<int16_t>(reserved);
    if (!queue->tryPush(ev) && dropped) dropped->fetch_add(1, std::memory_order_relaxed);
  }
};

}  // namespace pulse
