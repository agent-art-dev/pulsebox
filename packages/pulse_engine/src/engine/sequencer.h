// sequencer.h — sample-accurate step sequencer (audio-thread only).
//
// Timing: a step lasts S = samplesPerQuarter / div samples, div = 4 (16th),
// 8 (32nd), 3 (8th triplet), 6 (16th triplet). Only PLAYED steps take time:
// step k plays iff k < LENGTH && k % 16 < LAST_STEP (hidden steps keep their
// data). Step k starts at its nominal time plus an offset (in steps): swing
// (odd steps) + groove depth * template offset (16-step cycle). The distance to
// the next onset is kept as a double, so fractional step lengths never
// accumulate drift; events execute at the first integer frame >= their exact
// time. The engine asks for the frames until the next event and splits its
// render blocks there.
//
// Per-part swing switch (PE_P_SWING_SW): when a part has it off, odd-step
// onsets happen at the earlier of the swung / unswung time and the parts that
// need the later time are deferred sample-accurately.
//
// Gates (in steps): gate < 1 releases gate*S after the onset (v2). gate >= 1
// holds the notes for `gate` played steps; a new note starting while such a
// gate is still open plays legato (exactly 1.0 = v2 tie).
//
// Roll (PE_P_ROLL, lane = trigger hold): ROLL_TYPE hits evenly spaced over the
// actual (swung) step. Choke groups: the highest part index of a group firing
// at the same instant wins; any trigger fast-releases the other members.
// Accent: parts with ACCENT_GROUP 1/2 get +-6 dB * L from accent part 16/17.
//
// Grid: the unswung position in played steps since the loop start (timed
// events / tick readout) is derived from the onset clock, so a tick on a step
// boundary fires on exactly the same frame as the step.
#pragma once

#include <cstdint>

#include "constants.h"
#include "events.h"
#include "part.h"
#include "pattern.h"

namespace pulse {

/// Every trigger the sequencer / live input / arp executes (test hook).
/// Fixed capacity, never allocates; stops recording when full.
struct TriggerEvent {
  int64_t frame;
  int16_t part;
  int16_t step;  // -1 live, -2 arp, -3 ribbon / roll hold, -4 timed event
  int16_t note;
  float velocity;
};

class TriggerLog {
 public:
  static constexpr int kCapacity = 8192;
  void clear() noexcept { count_ = 0; }
  void push(const TriggerEvent& e) noexcept {
    if (count_ < kCapacity) events_[count_++] = e;
  }
  int size() const noexcept { return count_; }
  const TriggerEvent& operator[](int i) const noexcept { return events_[i]; }

 private:
  TriggerEvent events_[kCapacity] = {};
  int count_ = 0;
};

class Sequencer {
 public:
  void setPattern(const Pattern* active) noexcept { pattern_ = active; }
  void setSink(OutSink* sink) noexcept { sink_ = sink; }
  void prepare(double sampleRate) noexcept;  // keeps transport position
  /// Re-reads BPM / BEAT from the active pattern (rescales pending times).
  void updateTempo() noexcept;
  double samplesPerQuarter() const noexcept { return samplesPerQuarter_; }
  double samplesPerStep() const noexcept { return samplesPerStep_; }

  void play() noexcept;
  void stop(Part* parts) noexcept;
  void pause(Part* parts) noexcept;
  void resume() noexcept;
  bool playing() const noexcept { return playing_; }
  bool paused() const noexcept { return paused_; }
  int currentStep() const noexcept { return (playing_ || paused_) ? current_ : -1; }
  int loopCount() const noexcept { return loopCount_; }
  void setJumpMask(const Mask128& mask) noexcept { jumpMask_ = mask; }
  bool jumping() const noexcept { return (jumpMask_ & pattern_->played).any(); }
  /// The next onset starts a new loop at the first step (after a pattern commit).
  void forceLoopStart() noexcept {
    forceLoopStart_ = true;
    for (int p = 0; p < kNumParts; ++p) earlyOn_[p] = skipNext_[p] = false;
  }
  /// PE_G_FILL (step conditions FILL / !FILL).
  void setFill(bool on) noexcept { fill_ = on; }
  /// Step part p plays / last played (polymeter parts: their own position),
  /// for motion lanes. Equals currentStep() for parts that follow the pattern.
  int partStep(int p) const noexcept {
    const int c = currentStep();
    if (c < 0) return 0;
    return (p >= 0 && p < kNumParts && partStep_[p] >= 0) ? partStep_[p] : c;
  }

  /// Frames until the next due event, clamped to maxFrames; 0 = due now.
  int framesUntilNextEvent(int maxFrames) const noexcept;
  void advance(int frames) noexcept;
  /// True when the next due event is a step onset that starts a new loop.
  bool loopStartDue() const noexcept;
  bool onsetDue() const noexcept { return playing_ && toNextStep_ <= 0.0; }
  /// The due onset starts a new loop (or the first loop after play).
  bool onsetStartsLoop() const noexcept;
  /// Gate-offs (and nothing else) due now.
  void processGateOffs(Part* parts) noexcept;
  /// The step onset due now (call after processGateOffs and timed events).
  void processOnset(Part* parts, TriggerLog& log) noexcept;
  /// Deferred part triggers (per-part swing) and roll sub-hits due now.
  void processSubEvents(Part* parts, TriggerLog& log) noexcept;
  /// Progress (0..1) through the current step `offset` frames from now.
  float stepProgress(int offset) const noexcept;

  /// Unswung position in played steps since the loop start (valid while
  /// playing / paused). While a loop-start onset is due it is ~0.
  double gridSteps() const noexcept;
  int ticksPerStep() const noexcept;
  /// Loop-relative tick (-1 when stopped).
  int currentTick() const noexcept;

  /// Kills the other members of p's choke group (voices + held notes).
  void chokeOthers(int p, Part* parts) noexcept;
  /// Accent level L (0..1) latched at the last step for group 1/2 (readout).
  float accentLevel(int group) const noexcept { return accentLive_[group == 2 ? 1 : 0]; }

 private:
  void firePart(int p, int k, Part* parts, TriggerLog& log, int cycle) noexcept;
  /// Step of part p at onset number `idx` of global step k (polymeter
  /// mapping); `cycle` = loop count the step conditions use.
  int mapStep(int p, int k, int64_t idx, int loops, int* cycle) const noexcept;
  bool stepPasses(const StepData& s, int cycle) noexcept;
  void releaseHeld(int p, Part* parts) noexcept;
  int nextStepAfter(int k) const noexcept;
  int firstStep() const noexcept;
  int dueStep() const noexcept;
  double stepOffset(int k, bool swing) const noexcept;  // in steps
  double onsetOffset(int k) const noexcept;
  float grooveVelocity(int k) const noexcept;
  float accentGain(int p, int k) noexcept;
  bool rollOn(int p, int k, const Part& part) const noexcept;
  bool anySwingOff() const noexcept;

  const Pattern* pattern_ = nullptr;
  OutSink* sink_ = nullptr;
  double sampleRate_ = 48000.0;
  double samplesPerQuarter_ = 24000.0;
  double samplesPerStep_ = 6000.0;

  bool playing_ = false;
  bool paused_ = false;
  int current_ = -1;
  int next_ = 0;
  int loopCount_ = 0;
  Mask128 jumpMask_;
  bool forceLoopStart_ = false;
  double toNextStep_ = 0.0;        // samples until the next step onset
  double scheduledOffset_ = 0.0;   // offset (steps) already applied to the next onset
  double curStepLen_ = 6000.0;     // samples from the current onset to the next one
  float accentLive_[2] = {0.0f, 0.0f};
  int64_t onsets_ = 0;            // onsets since PLAY / pattern change (polymeter clock)
  uint32_t rng_ = 0x9e3779b9u;    // step chance (deterministic per PLAY)
  bool fill_ = false;

  // per part
  bool gateOpen_[kNumParts] = {};
  bool longGate_[kNumParts] = {};   // gate >= 1 (counts onsets)
  bool timerOn_[kNumParts] = {};    // gateLeft_ running
  double gateLeft_[kNumParts] = {};
  int gateSteps_[kNumParts] = {};   // onsets still to pass (long gates)
  float gateFrac_[kNumParts] = {};  // remainder after the last counted onset
  int8_t held_[kNumParts][kNotesPerStep] = {};
  int heldCount_[kNumParts] = {};
  double deferLeft_[kNumParts] = {};
  int deferStep_[kNumParts] = {};
  bool deferOn_[kNumParts] = {};
  int rollLeft_[kNumParts] = {};
  double rollNext_[kNumParts] = {};
  double rollInterval_[kNumParts] = {};
  float rollGate_[kNumParts] = {};
  float rollVel_[kNumParts] = {};
  float rollGain_[kNumParts] = {};
  int rollStep_[kNumParts] = {};
  int8_t rollNotes_[kNumParts][kNotesPerStep] = {};
  int rollCount_[kNumParts] = {};
  int deferCycle_[kNumParts] = {};
  int partStep_[kNumParts] = {};
  // micro timing < 0: the step fires before its onset
  bool earlyOn_[kNumParts] = {};
  bool skipNext_[kNumParts] = {};
  double earlyLeft_[kNumParts] = {};
  int earlyStep_[kNumParts] = {};
  int earlyCycle_[kNumParts] = {};
};

}  // namespace pulse
