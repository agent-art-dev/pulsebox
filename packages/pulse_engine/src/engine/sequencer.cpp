// sequencer.cpp
#include "sequencer.h"

#include <cmath>

#include "dsp_math.h"
#include "tables.h"

namespace pulse {
namespace {
constexpr double kMinGateSeconds = 0.002;
constexpr double kStepDivisor[4] = {4.0, 8.0, 3.0, 6.0};  // 16th, 32nd, 8th triplet, 16th triplet
}  // namespace

void Sequencer::prepare(double sampleRate) noexcept {
  sampleRate_ = sampleRate;
  updateTempo();
}

void Sequencer::updateTempo() noexcept {
  const double bpm = pattern_ ? static_cast<double>(pattern_->global[PE_G_BPM]) : 120.0;
  const int beat = pattern_ ? clampi(static_cast<int>(pattern_->global[PE_G_BEAT]), 0, 3) : 0;
  const double old = samplesPerStep_;
  samplesPerQuarter_ = sampleRate_ * 60.0 / bpm;
  samplesPerStep_ = samplesPerQuarter_ / kStepDivisor[beat];
  if (old > 0.0 && old != samplesPerStep_) {
    // Keep the musical proportion of everything pending.
    const double ratio = samplesPerStep_ / old;
    toNextStep_ *= ratio;
    curStepLen_ *= ratio;
    for (int p = 0; p < kNumParts; ++p) {
      gateLeft_[p] *= ratio;
      deferLeft_[p] *= ratio;
      rollNext_[p] *= ratio;
      rollInterval_[p] *= ratio;
      earlyLeft_[p] *= ratio;
    }
  }
}

int Sequencer::ticksPerStep() const noexcept {
  return pulse::ticksPerStep(pattern_ ? static_cast<int>(pattern_->global[PE_G_BEAT]) : 0);
}

bool Sequencer::anySwingOff() const noexcept {
  for (int p = 0; p < kNumParts; ++p)
    if (pattern_->part[p][PE_P_SWING_SW] < 0.5f) return true;
  return false;
}

double Sequencer::stepOffset(int k, bool swing) const noexcept {
  double off = ((k & 1) && swing) ? static_cast<double>(pattern_->global[PE_G_SWING]) : 0.0;
  const int g = static_cast<int>(pattern_->global[PE_G_GROOVE_TYPE]);
  if (g > 0) off += static_cast<double>(pattern_->global[PE_G_GROOVE_DEPTH] * grooveTemplate(g).offset[k & 15]);
  return off < -0.9 ? -0.9 : (off > 0.9 ? 0.9 : off);
}

double Sequencer::onsetOffset(int k) const noexcept {
  const double sw = stepOffset(k, true);
  if (!anySwingOff()) return sw;
  const double un = stepOffset(k, false);
  return sw < un ? sw : un;
}

float Sequencer::grooveVelocity(int k) const noexcept {
  const int g = static_cast<int>(pattern_->global[PE_G_GROOVE_TYPE]);
  if (g <= 0) return 1.0f;
  const float d = pattern_->global[PE_G_GROOVE_DEPTH];
  return 1.0f + d * (grooveTemplate(g).velocity[k & 15] - 1.0f);
}

void Sequencer::play() noexcept {
  playing_ = true;
  paused_ = false;
  current_ = -1;
  next_ = firstStep();
  forceLoopStart_ = false;
  loopCount_ = 0;
  scheduledOffset_ = onsetOffset(next_);
  toNextStep_ = scheduledOffset_ > 0.0 ? scheduledOffset_ * samplesPerStep_ : 0.0;
  curStepLen_ = samplesPerStep_;
  onsets_ = 0;
  rng_ = 0x9e3779b9u;
  for (int p = 0; p < kNumParts; ++p) {
    gateOpen_[p] = longGate_[p] = timerOn_[p] = false;
    heldCount_[p] = 0;
    deferOn_[p] = false;
    rollLeft_[p] = 0;
    earlyOn_[p] = skipNext_[p] = false;
    partStep_[p] = -1;
  }
}

void Sequencer::releaseHeld(int p, Part* parts) noexcept {
  for (int i = 0; i < heldCount_[p]; ++i) {
    parts[p].noteOff(held_[p][i], NoteSource::Sequencer);
    if (sink_) sink_->emit(PE_OUT_NOTE_OFF, p, held_[p][i], 0.0f, current_);
  }
  heldCount_[p] = 0;
}

void Sequencer::stop(Part* parts) noexcept {
  for (int p = 0; p < kNumParts; ++p) {
    if (heldCount_[p] > 0) releaseHeld(p, parts);
    gateOpen_[p] = longGate_[p] = timerOn_[p] = false;
    deferOn_[p] = false;
    rollLeft_[p] = 0;
    earlyOn_[p] = skipNext_[p] = false;
  }
  playing_ = false;
  paused_ = false;
  current_ = -1;
}

void Sequencer::pause(Part* parts) noexcept {
  if (!playing_) return;
  for (int p = 0; p < kNumParts; ++p) {
    if (heldCount_[p] > 0) releaseHeld(p, parts);
    gateOpen_[p] = longGate_[p] = timerOn_[p] = false;
    deferOn_[p] = false;
    rollLeft_[p] = 0;
    earlyOn_[p] = skipNext_[p] = false;
  }
  playing_ = false;
  paused_ = true;
}

void Sequencer::resume() noexcept {
  if (paused_) {
    paused_ = false;
    playing_ = true;
  } else if (!playing_) {
    play();
  }
}

int Sequencer::framesUntilNextEvent(int maxFrames) const noexcept {
  if (!playing_) return maxFrames;
  double nearest = toNextStep_;
  for (int p = 0; p < kNumParts; ++p) {
    if (gateOpen_[p] && timerOn_[p] && gateLeft_[p] < nearest) nearest = gateLeft_[p];
    if (deferOn_[p] && deferLeft_[p] < nearest) nearest = deferLeft_[p];
    if (rollLeft_[p] > 0 && rollNext_[p] < nearest) nearest = rollNext_[p];
    if (earlyOn_[p] && earlyLeft_[p] < nearest) nearest = earlyLeft_[p];
  }
  if (nearest <= 0.0) return 0;
  const double frames = std::ceil(nearest);
  return frames >= static_cast<double>(maxFrames) ? maxFrames : static_cast<int>(frames);
}

void Sequencer::advance(int frames) noexcept {
  if (!playing_) return;
  const double f = static_cast<double>(frames);
  toNextStep_ -= f;
  for (int p = 0; p < kNumParts; ++p) {
    if (gateOpen_[p] && timerOn_[p]) gateLeft_[p] -= f;
    if (deferOn_[p]) deferLeft_[p] -= f;
    if (rollLeft_[p] > 0) rollNext_[p] -= f;
    if (earlyOn_[p]) earlyLeft_[p] -= f;
  }
}

float Sequencer::stepProgress(int offset) const noexcept {
  if (!playing_ || current_ < 0 || curStepLen_ <= 0.0) return 0.0f;
  const double done = curStepLen_ - (toNextStep_ - static_cast<double>(offset));
  return clampf(static_cast<float>(done / curStepLen_), 0.0f, 1.0f);
}

int Sequencer::firstStep() const noexcept {
  const int f = pattern_->played.lowest();
  return f < 0 ? 0 : f;
}

int Sequencer::nextStepAfter(int k) const noexcept {
  const Mask128 jm = jumpMask_ & pattern_->played;
  if (jm.any()) return k < 0 ? jm.lowest() : motionNext(jm, k);  // ascending, wrapping
  if (k < 0) return firstStep();
  const int n = motionNext(pattern_->played, k);
  return n < 0 ? 0 : n;
}

int Sequencer::dueStep() const noexcept {
  if (forceLoopStart_ || current_ < 0) {
    const Mask128 jm = jumpMask_ & pattern_->played;
    return (current_ < 0 && jm.any()) ? jm.lowest() : firstStep();
  }
  return nextStepAfter(current_);
}

bool Sequencer::loopStartDue() const noexcept {
  if (!playing_ || toNextStep_ > 0.0 || current_ < 0) return false;
  if (jumping()) return false;
  return dueStep() <= current_;
}

bool Sequencer::onsetStartsLoop() const noexcept {
  if (!onsetDue() || jumping()) return false;
  return current_ < 0 || forceLoopStart_ || dueStep() <= current_;
}

double Sequencer::gridSteps() const noexcept {
  if (!playing_ && !paused_) return 0.0;
  int nextIdx;
  if (onsetDue() && onsetStartsLoop()) {
    nextIdx = 0;  // the loop restarts at this instant
  } else if (current_ >= 0 && !jumping() && next_ <= current_) {
    nextIdx = pattern_->playedCount;  // next onset wraps
  } else {
    nextIdx = pattern_->playedIndex(next_);
  }
  return static_cast<double>(nextIdx) - (toNextStep_ / samplesPerStep_ - scheduledOffset_);
}

int Sequencer::currentTick() const noexcept {
  if (!playing_ && !paused_) return -1;
  const int tps = ticksPerStep();
  double g = gridSteps();
  if (g < 0.0) g = 0.0;
  int t = static_cast<int>(std::floor(g * tps + 1e-9));
  const int maxT = pattern_->playedCount * tps - 1;
  return t > maxT ? maxT : t;
}

void Sequencer::processGateOffs(Part* parts) noexcept {
  if (!playing_) return;
  for (int p = 0; p < kNumParts; ++p) {
    if (gateOpen_[p] && timerOn_[p] && gateLeft_[p] <= 0.0) {
      gateOpen_[p] = longGate_[p] = timerOn_[p] = false;
      releaseHeld(p, parts);
    }
  }
}

float Sequencer::accentGain(int p, int k) noexcept {
  const int group = static_cast<int>(pattern_->part[p][PE_P_ACCENT_GROUP]);
  if (group < 1 || group > 2) return 1.0f;
  const float L = accentLive_[group - 1];
  if (L <= 0.0f) return 1.0f;
  const bool accented = pattern_->steps[kAccentDrum + group - 1][k].on;
  return std::pow(10.0f, (accented ? 6.0f : -6.0f) * L / 20.0f);
}

bool Sequencer::rollOn(int p, int k, const Part& part) const noexcept {
  float r = part.param(PE_P_ROLL);
  (void)pattern_->laneValue(p, PE_P_ROLL, k, 0.0f, false, &r);
  return r >= 0.5f;
}

void Sequencer::chokeOthers(int p, Part* parts) noexcept {
  const int g = parts[p].chokeGroup();
  if (g <= 0) return;
  for (int q = 0; q < kNumParts; ++q) {
    if (q == p || parts[q].chokeGroup() != g) continue;
    parts[q].killAll();
    for (int i = 0; i < heldCount_[q]; ++i)
      if (sink_) sink_->emit(PE_OUT_NOTE_OFF, q, held_[q][i], 0.0f, current_);
    heldCount_[q] = 0;
    gateOpen_[q] = longGate_[q] = timerOn_[q] = false;
    rollLeft_[q] = 0;
    deferOn_[q] = false;
  }
}

int Sequencer::mapStep(int p, int k, int64_t idx, int loops, int* cycle) const noexcept {
  const int len = static_cast<int>(pattern_->part[p][PE_P_PART_LENGTH]);
  if (len <= 0 || jumping()) {
    *cycle = loops;
    return k;
  }
  *cycle = static_cast<int>(idx / len);
  return static_cast<int>(idx % len);
}

bool Sequencer::stepPasses(const StepData& s, int cycle) noexcept {
  switch (s.cond) {
    case 0: break;
    case 10: if (cycle != 0) return false; break;            // 1ST
    case 11: if (cycle == 0) return false; break;            // !1ST
    case 12: if (!fill_) return false; break;                // FILL
    case 13: if (fill_) return false; break;                 // !FILL
    default: {                                               // A:B
      static constexpr int kA[10] = {0, 1, 2, 1, 2, 3, 1, 2, 3, 4};
      static constexpr int kB[10] = {1, 2, 2, 3, 3, 3, 4, 4, 4, 4};
      const int c = s.cond < 10 ? s.cond : 0;
      if (c > 0 && (cycle % kB[c]) != kA[c] - 1) return false;
      break;
    }
  }
  if (s.chance < 100) {
    rng_ = rng_ * 1664525u + 1013904223u;
    if ((rng_ >> 8) % 100u >= s.chance) return false;
  }
  return true;
}

void Sequencer::processOnset(Part* parts, TriggerLog& log) noexcept {
  if (!playing_ || toNextStep_ > 0.0) return;
  const int k = dueStep();
  const bool jump = jumping();
  const bool newLoop = !jump && current_ >= 0 && k <= current_;
  const bool loopStart = !jump && (current_ < 0 || newLoop || forceLoopStart_);
  if (newLoop) ++loopCount_;
  if (current_ < 0 || forceLoopStart_) onsets_ = 0;  // polymeter parts restart with the pattern
  forceLoopStart_ = false;
  current_ = k;
  const int64_t idx = onsets_++;
  if (loopStart && sink_) sink_->emit(PE_OUT_LOOP_START, 0, 0, 0.0f, k, loopCount_ & 0x7fff);

  // Pending deferred / early triggers of the previous step fire first.
  for (int p = 0; p < kNumParts; ++p) {
    if (deferOn_[p]) {
      deferOn_[p] = false;
      firePart(p, deferStep_[p], parts, log, deferCycle_[p]);
    }
    if (earlyOn_[p]) {  // not yet due (e.g. tempo jump): fire with the onset
      earlyOn_[p] = false;
      skipNext_[p] = true;
      firePart(p, earlyStep_[p], parts, log, earlyCycle_[p]);
    }
  }
  int kp[kNumParts], cyc[kNumParts];
  for (int p = 0; p < kNumParts; ++p) {
    kp[p] = mapStep(p, k, idx, loopCount_, &cyc[p]);
    partStep_[p] = kp[p];
  }

  // Schedule the next onset: one nominal step, minus the offset this step
  // got, plus the offset of the next step.
  const double thisOffset = scheduledOffset_;
  next_ = nextStepAfter(k);
  const double nextOffset = onsetOffset(next_);
  const double delta = (1.0 - scheduledOffset_ + nextOffset) * samplesPerStep_;
  toNextStep_ += delta;
  curStepLen_ = std::max(toNextStep_, 1.0);
  scheduledOffset_ = nextOffset;

  // Accent levels latched at this step (trigger hold).
  for (int g = 0; g < 2; ++g) {
    const int a = kAccentDrum + g;
    float L = pattern_->part[a][PE_P_LEVEL];
    (void)pattern_->laneValue(a, PE_P_LEVEL, k, 0.0f, false, &L);
    accentLive_[g] = clampf(L, 0.0f, 1.0f);
  }

  // Per-part swing: parts whose offset is later than this onset are deferred.
  const bool swingSplit = anySwingOff();
  const double swungOff = stepOffset(k, true), unswOff = stepOffset(k, false);
  bool now[kNumParts];
  for (int p = 0; p < kNumParts; ++p) {
    now[p] = true;
    if (skipNext_[p]) {  // fired early (negative micro timing)
      skipNext_[p] = false;
      now[p] = false;
      continue;
    }
    double delay = 0.0;
    if (swingSplit) {
      const double off = parts[p].param(PE_P_SWING_SW) >= 0.5f ? swungOff : unswOff;
      delay = (off - thisOffset) * samplesPerStep_;
    }
    const StepData& st = pattern_->steps[p][kp[p]];
    if (st.on && st.micro > 0) delay = std::max(delay, 0.0) + st.micro * (1.0 / 16.0) * samplesPerStep_;
    if (delay > 0.0) {
      now[p] = false;
      deferOn_[p] = true;
      deferLeft_[p] = delay;
      deferStep_[p] = kp[p];
      deferCycle_[p] = cyc[p];
    }
  }
  // Steps of the next onset with negative micro timing fire early.
  {
    const bool nextWraps = !jumping() && next_ <= k;
    const int loops = loopCount_ + (nextWraps ? 1 : 0);
    for (int p = 0; p < kNumParts; ++p) {
      int nc;
      const int nk = mapStep(p, next_, onsets_, loops, &nc);
      const StepData& ns = pattern_->steps[p][nk];
      if (!ns.on || ns.micro >= 0 || parts[p].muted()) continue;
      earlyOn_[p] = true;
      earlyLeft_[p] = std::max(0.0, toNextStep_ + ns.micro * (1.0 / 16.0) * samplesPerStep_);
      earlyStep_[p] = nk;
      earlyCycle_[p] = nc;
    }
  }
  // Choke pre-scan: per group only the highest part index firing now sounds.
  int winner[PE_MAX_CHOKE_GROUPS + 1];
  for (int& w : winner) w = -1;
  for (int p = 0; p < kNumParts; ++p) {
    const int g = parts[p].chokeGroup();
    if (g > 0 && now[p] && pattern_->steps[p][kp[p]].on && !parts[p].muted()) winner[g] = p;
  }
  for (int p = 0; p < kNumParts; ++p) {
    if (!now[p]) continue;
    const int g = parts[p].chokeGroup();
    if (g > 0 && winner[g] >= 0 && winner[g] != p && pattern_->steps[p][kp[p]].on) {
      // Suppressed by a higher part of its group: behaves like an empty step.
      firePart(p, -1 - kp[p], parts, log, cyc[p]);
      continue;
    }
    firePart(p, kp[p], parts, log, cyc[p]);
  }
}

void Sequencer::firePart(int p, int kIn, Part* parts, TriggerLog& log, int cycle) noexcept {
  const bool suppressed = kIn < 0;
  const int k = suppressed ? -1 - kIn : kIn;
  const StepData& s = pattern_->steps[p][k];
  Part& part = parts[p];

  // Long-gate bookkeeping at this onset.
  bool overlap = false, tieEnds = false;
  if (gateOpen_[p] && longGate_[p]) {
    if (!timerOn_[p]) {
      if (gateSteps_[p] > 0) --gateSteps_[p];
      if (gateSteps_[p] == 0) {
        if (gateFrac_[p] > 0.0f) {
          timerOn_[p] = true;
          gateLeft_[p] = std::max(static_cast<double>(gateFrac_[p]) * samplesPerStep_, kMinGateSeconds * sampleRate_);
          overlap = true;
        } else {
          tieEnds = true;  // ends exactly here (v2 tie)
        }
      } else {
        overlap = true;
      }
    } else {
      overlap = true;  // remainder still running: end >= onset
    }
  }

  const double minGate = kMinGateSeconds * sampleRate_;
  if (s.on && !part.muted() && !suppressed && stepPasses(s, cycle)) {
    int8_t notes[kNotesPerStep];
    int count = 0;
    for (int i = 0; i < kNotesPerStep; ++i) {
      const int8_t n = s.notes[i];
      if (n < 0) continue;
      bool dup = false;
      for (int j = 0; j < count; ++j) dup = dup || notes[j] == n;
      if (!dup) notes[count++] = n;
    }
    if (count == 0) notes[count++] = 60;
    if (part.isDrum() || part.isMono()) count = 1;
    const float vel = clampf(s.velocity * grooveVelocity(k), 0.0f, 1.0f);
    const float gain = accentGain(p, k);
    const bool roll = rollOn(p, k, part);
    const float outVel = vel * gain;
    chokeOthers(p, parts);

    if (!roll && (overlap || tieEnds) && heldCount_[p] > 0) {
      // Legato from the held notes: release what is not repeated, start new ones.
      for (int i = 0; i < heldCount_[p]; ++i) {
        bool kept = false;
        for (int j = 0; j < count; ++j) kept = kept || held_[p][i] == notes[j];
        if (!kept && !part.isMono()) {
          part.noteOff(held_[p][i], NoteSource::Sequencer);
          if (sink_) sink_->emit(PE_OUT_NOTE_OFF, p, held_[p][i], 0.0f, k);
        }
      }
      for (int j = 0; j < count; ++j) {
        bool kept = false;
        for (int i = 0; i < heldCount_[p]; ++i) kept = kept || held_[p][i] == notes[j];
        if (!kept || part.isDrum()) {
          part.noteOn(notes[j], vel, NoteSource::Sequencer, true, gain);
          if (sink_) sink_->emit(PE_OUT_NOTE_ON, p, notes[j], outVel, k);
        }
      }
      if (part.isMono() && sink_) {  // mono legato: the old note ends after the new one starts
        for (int i = 0; i < heldCount_[p]; ++i) {
          bool kept = false;
          for (int j = 0; j < count; ++j) kept = kept || held_[p][i] == notes[j];
          if (!kept) sink_->emit(PE_OUT_NOTE_OFF, p, held_[p][i], 0.0f, k);
        }
      }
    } else {
      for (int i = 0; i < heldCount_[p]; ++i) {
        part.noteOff(held_[p][i], NoteSource::Sequencer);
        if (sink_) sink_->emit(PE_OUT_NOTE_OFF, p, held_[p][i], 0.0f, k);
      }
      for (int j = 0; j < count; ++j) {
        part.noteOn(notes[j], vel, NoteSource::Sequencer, false, gain, roll);
        if (sink_) sink_->emit(PE_OUT_NOTE_ON, p, notes[j], outVel, k);
      }
    }
    for (int j = 0; j < count; ++j) {
      held_[p][j] = notes[j];
      log.push(TriggerEvent{sink_ ? sink_->frame : 0, static_cast<int16_t>(p), static_cast<int16_t>(k), notes[j], vel});
    }
    heldCount_[p] = count;

    const float gate = s.gate;
    rollLeft_[p] = 0;
    gateOpen_[p] = true;
    if (roll) {
      const int hits = clampi(static_cast<int>(pattern_->global[PE_G_ROLL_TYPE]), 2, 4);
      const double interval = curStepLen_ / static_cast<double>(hits);
      rollLeft_[p] = hits - 1;
      rollInterval_[p] = interval;
      rollNext_[p] = interval;
      rollGate_[p] = std::min(gate, 1.0f);
      rollVel_[p] = vel;
      rollGain_[p] = gain;
      rollStep_[p] = k;
      rollCount_[p] = count;
      for (int j = 0; j < count; ++j) rollNotes_[p][j] = notes[j];
      longGate_[p] = false;
      timerOn_[p] = true;
      gateLeft_[p] = std::max(static_cast<double>(rollGate_[p]) * interval, minGate);
    } else if (gate < 1.0f) {
      longGate_[p] = false;
      timerOn_[p] = true;
      gateLeft_[p] = std::max(static_cast<double>(gate) * samplesPerStep_, minGate);
    } else {
      longGate_[p] = true;
      timerOn_[p] = false;
      const float whole = std::floor(gate);
      gateSteps_[p] = static_cast<int>(whole);
      gateFrac_[p] = gate - whole;
    }
  } else if (tieEnds) {
    gateOpen_[p] = longGate_[p] = timerOn_[p] = false;
    releaseHeld(p, parts);
  }
}

void Sequencer::processSubEvents(Part* parts, TriggerLog& log) noexcept {
  if (!playing_) return;
  for (int p = 0; p < kNumParts; ++p) {
    if (deferOn_[p] && deferLeft_[p] <= 0.0) {
      deferOn_[p] = false;
      firePart(p, deferStep_[p], parts, log, deferCycle_[p]);
    }
    if (earlyOn_[p] && earlyLeft_[p] <= 0.0) {
      earlyOn_[p] = false;
      skipNext_[p] = true;
      firePart(p, earlyStep_[p], parts, log, earlyCycle_[p]);
    }
    if (rollLeft_[p] > 0 && rollNext_[p] <= 0.0) {
      Part& part = parts[p];
      --rollLeft_[p];
      rollNext_[p] += rollInterval_[p];
      if (part.muted()) {
        rollLeft_[p] = 0;
        continue;
      }
      const int count = rollCount_[p];
      const int8_t* notes = rollNotes_[p];
      releaseHeld(p, parts);
      chokeOthers(p, parts);
      for (int j = 0; j < count; ++j) {
        part.noteOn(notes[j], rollVel_[p], NoteSource::Sequencer, false, rollGain_[p], true);
        if (sink_) sink_->emit(PE_OUT_NOTE_ON, p, notes[j], rollVel_[p] * rollGain_[p], rollStep_[p]);
        held_[p][j] = notes[j];
        log.push(TriggerEvent{sink_ ? sink_->frame : 0, static_cast<int16_t>(p), static_cast<int16_t>(rollStep_[p]),
                              notes[j], rollVel_[p]});
      }
      heldCount_[p] = count;
      gateOpen_[p] = true;
      longGate_[p] = false;
      timerOn_[p] = true;
      gateLeft_[p] = std::max(static_cast<double>(rollGate_[p]) * rollInterval_[p], kMinGateSeconds * sampleRate_);
    }
  }
}

}  // namespace pulse
