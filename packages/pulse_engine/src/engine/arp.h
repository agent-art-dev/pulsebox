// arp.h — tempo-synced gate arpeggiator (audio-thread only).
//
// While PE_G_ARP_ON, live note_on/note_off on a part only update that part's
// held-note list; a global clock (rate PE_G_ARP_RATE: 1/4 .. 1/64 note, with
// triplets) re-triggers the held notes per pattern type (PE_TABLE_ARP: note
// order, octave range, repeats, 16-tick rhythm mask, velocity fade) with gate
// length PE_G_ARP_GATE. The clock runs on the transport grid while playing
// (a first note within 30 % of a tick fires immediately, else it waits for the
// next grid tick) and free-runs from the first held note while stopped.
#pragma once

#include <cstdint>

#include "constants.h"
#include "dsp_math.h"
#include "part.h"
#include "sequencer.h"

namespace pulse {

class Arp {
 public:
  void prepare(double sampleRate) noexcept { sampleRate_ = sampleRate; }
  void setTempo(double samplesPerQuarter) noexcept;
  void setType(int type) noexcept { type_ = type; }
  void setRate(float rate) noexcept;
  void setGate(float gate) noexcept { gate_ = gate; }
  void setSink(OutSink* sink, Sequencer* seq) noexcept {
    sink_ = sink;
    seq_ = seq;
  }

  void noteOn(int part, int note, float velocity, bool playing) noexcept;
  /// Returns true if the note was held by the arp.
  bool noteOff(int part, int note, Part* parts) noexcept;
  /// Releases sounding arp notes and forgets all held notes (part -1 = all).
  void clear(int part, Part* parts) noexcept;
  /// Releases sounding notes only (held notes stay; transport stop).
  void releaseSounding(Part* parts) noexcept;
  /// Moves held notes out of the arp (arp switched off): they become
  /// sustained live notes.
  void handOver(Part* parts) noexcept;
  void onPlay() noexcept;
  bool anyHeld() const noexcept;

  int framesUntilNextEvent(int maxFrames) const noexcept;
  void advance(int frames) noexcept;
  void processDueEvents(Part* parts, TriggerLog& log, int64_t frame) noexcept;

 private:
  struct Held {
    int8_t note;
    float velocity;
  };
  void tick(Part* parts, TriggerLog& log, int64_t frame) noexcept;
  void releasePart(int p, Part* parts) noexcept;
  int buildSequence(int p, int8_t* out) const noexcept;

  static constexpr int kMaxHeld = 16;
  OutSink* sink_ = nullptr;
  Sequencer* seq_ = nullptr;
  double sampleRate_ = 48000.0;
  double samplesPerQuarter_ = 24000.0;
  double tickLen_ = 6000.0;
  int division_ = 16;
  int type_ = 0;
  float gate_ = 0.5f;

  double toNextTick_ = 0.0;
  double gateLeft_ = 0.0;
  bool gateOpen_ = false;
  bool fireNow_ = false;
  bool clockRunning_ = false;  // stopped transport: free-run since first note
  uint32_t tickCount_ = 0;

  Held held_[kNumParts][kMaxHeld] = {};
  int heldCount_[kNumParts] = {};
  uint32_t pos_[kNumParts] = {};
  int8_t sounding_[kNumParts][kMaxHeld] = {};
  int soundingCount_[kNumParts] = {};
  Rng rng_{0xA4F1u};
};

}  // namespace pulse
