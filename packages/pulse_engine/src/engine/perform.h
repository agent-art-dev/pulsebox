// perform.h — per-part performance generators (audio-thread only):
//   * ribbon arpeggiator (pe_ribbon): synth parts play one note per pattern
//     step at a scale note chosen by the slider, gate from the ribbon position;
//     drum parts retrigger at a resolution chosen by the ribbon position.
//   * manual roll (pe_roll_hold): ROLL_TYPE hits per step at BASE_NOTE.
// Clocks align to the transport grid while playing and free-run while
// stopped. Notes go to the event FIFO as PE_OUT_ARP_NOTE_ON/OFF.
#pragma once

#include <cstdint>

#include "constants.h"
#include "events.h"
#include "part.h"
#include "sequencer.h"

namespace pulse {

struct PerfClock {
  bool playing = false;
  double beatPos = 0.0;          // transport position in quarter notes
  double samplesPerQuarter = 24000.0;
  double samplesPerStep = 6000.0;
  int rollType = 2;
  int scaleMask = 0xFFF;
  int span = 2;
};

/// Notes of `mask` (bit i = i semitones above base) over `span` octaves around
/// base (span 1: base..+12, 2: -12..+12, 3: -12..+24, 4: -24..+24). Returns count.
int ribbonScale(int base, int mask, int span, int8_t* out, int max) noexcept;
/// Ribbon slider (0..1) -> note.
int ribbonNote(int base, int mask, int span, float slider) noexcept;

class Performer {
 public:
  void setSink(OutSink* sink, Sequencer* seq) noexcept {
    sink_ = sink;
    seq_ = seq;
  }
  void setClock(const PerfClock& c) noexcept { clock_ = c; }
  void ribbon(int p, bool touching, float position, float slider, bool retrigger, Part* parts) noexcept;
  void rollHold(int p, bool on, Part* parts) noexcept;
  /// Releases sounding notes (transport pause / stop); held states stay.
  void releaseSounding(Part* parts) noexcept;
  void reset(Part* parts) noexcept;

  int framesUntilNextEvent(int maxFrames) const noexcept;
  void advance(int frames) noexcept;
  void processDueEvents(Part* parts, TriggerLog& log) noexcept;

 private:
  struct Gen {
    bool on = false;
    bool gateOpen = false;
    double toNext = 0.0;
    double gateLeft = 0.0;
    int note = -1;          // sounding
  };
  struct Ribbon : Gen {
    float position = 0.0f, slider = 0.5f;
  };
  double gridDelay(double intervalBeats) const noexcept;
  double ribbonInterval(int p, const Part& part, double* beats) const noexcept;
  void releaseGen(Gen& g, int p, Part* parts, NoteSource src) noexcept;

  OutSink* sink_ = nullptr;
  Sequencer* seq_ = nullptr;
  PerfClock clock_;
  Ribbon ribbon_[kNumParts];
  Gen roll_[kNumParts];
};

}  // namespace pulse
