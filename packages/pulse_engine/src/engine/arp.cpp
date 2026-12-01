// arp.cpp
#include "arp.h"

#include <cmath>

#include "tables.h"

namespace pulse {
namespace {
constexpr double kArpMinGateSeconds = 0.002;
constexpr double kLateFireFraction = 0.3;
}  // namespace

void Arp::setTempo(double samplesPerQuarter) noexcept {
  const double old = tickLen_;
  samplesPerQuarter_ = samplesPerQuarter;
  tickLen_ = samplesPerQuarter_ * 4.0 / static_cast<double>(division_);
  if (old > 0.0 && old != tickLen_) {
    const double r = tickLen_ / old;
    toNextTick_ *= r;
    gateLeft_ *= r;
  }
}

void Arp::setRate(float rate) noexcept {
  division_ = arpDivision(rate);
  setTempo(samplesPerQuarter_);
}

bool Arp::anyHeld() const noexcept {
  for (int c : heldCount_)
    if (c > 0) return true;
  return false;
}

void Arp::onPlay() noexcept {
  // Align the grid with the transport: a tick coincides with step 0.
  toNextTick_ = 0.0;
  tickCount_ = 0;
  clockRunning_ = true;
  fireNow_ = false;
}

void Arp::noteOn(int p, int note, float velocity, bool playing) noexcept {
  const bool wasIdle = !anyHeld();
  int c = heldCount_[p];
  for (int i = 0; i < c; ++i) {
    if (held_[p][i].note == note) {  // re-press: move to the end
      for (int j = i + 1; j < c; ++j) held_[p][j - 1] = held_[p][j];
      --c;
      break;
    }
  }
  if (c == kMaxHeld) {
    for (int j = 1; j < c; ++j) held_[p][j - 1] = held_[p][j];
    --c;
  }
  held_[p][c++] = Held{static_cast<int8_t>(note), clampf(velocity, 0.0f, 1.0f)};
  heldCount_[p] = c;
  if (!wasIdle) return;
  if (!playing) {
    // Free-run: start the clock with this note.
    toNextTick_ = 0.0;
    tickCount_ = 0;
    clockRunning_ = true;
    for (uint32_t& q : pos_) q = 0;
  } else {
    const double elapsed = tickLen_ - toNextTick_;
    if (elapsed >= 0.0 && elapsed < kLateFireFraction * tickLen_ && toNextTick_ > 0.0) fireNow_ = true;
  }
}

bool Arp::noteOff(int p, int note, Part* parts) noexcept {
  int c = heldCount_[p];
  bool found = false;
  for (int i = 0; i < c; ++i) {
    if (note < 0 || held_[p][i].note == note) {
      for (int j = i + 1; j < c; ++j) held_[p][j - 1] = held_[p][j];
      --c;
      --i;
      found = true;
    }
  }
  heldCount_[p] = c;
  if (c == 0) {
    releasePart(p, parts);
    pos_[p] = 0;
  }
  return found;
}

void Arp::releasePart(int p, Part* parts) noexcept {
  for (int i = 0; i < soundingCount_[p]; ++i) {
    parts[p].noteOff(sounding_[p][i], NoteSource::Arp);
    if (sink_) sink_->emit(PE_OUT_ARP_NOTE_OFF, p, sounding_[p][i], 0.0f, -1);
  }
  soundingCount_[p] = 0;
}

void Arp::clear(int part, Part* parts) noexcept {
  for (int p = 0; p < kNumParts; ++p) {
    if (part >= 0 && p != part) continue;
    releasePart(p, parts);
    heldCount_[p] = 0;
    pos_[p] = 0;
  }
}

void Arp::releaseSounding(Part* parts) noexcept {
  for (int p = 0; p < kNumParts; ++p) releasePart(p, parts);
  gateOpen_ = false;
}

void Arp::handOver(Part* parts) noexcept {
  for (int p = 0; p < kNumParts; ++p) {
    releasePart(p, parts);
    for (int i = 0; i < heldCount_[p]; ++i)
      parts[p].noteOn(held_[p][i].note, held_[p][i].velocity, NoteSource::Live, false);
    heldCount_[p] = 0;
    pos_[p] = 0;
  }
  gateOpen_ = false;
}

int Arp::framesUntilNextEvent(int maxFrames) const noexcept {
  if (!clockRunning_) return maxFrames;
  if (fireNow_) return 0;
  double nearest = toNextTick_;
  if (gateOpen_ && gateLeft_ < nearest) nearest = gateLeft_;
  if (nearest <= 0.0) return 0;
  const double f = std::ceil(nearest);
  return f >= static_cast<double>(maxFrames) ? maxFrames : static_cast<int>(f);
}

void Arp::advance(int frames) noexcept {
  if (!clockRunning_) return;
  toNextTick_ -= frames;
  if (gateOpen_) gateLeft_ -= frames;
}

int Arp::buildSequence(int p, int8_t* out) const noexcept {
  const ArpPattern& pat = arpPattern(type_);
  const int c = heldCount_[p];
  int8_t base[kMaxHeld];
  for (int i = 0; i < c; ++i) base[i] = held_[p][i].note;
  if (pat.order != ArpOrder::AsPlayed) {  // sort ascending (insertion sort, <= 16)
    for (int i = 1; i < c; ++i) {
      const int8_t x = base[i];
      int j = i - 1;
      while (j >= 0 && base[j] > x) {
        base[j + 1] = base[j];
        --j;
      }
      base[j + 1] = x;
    }
  }
  int n = 0;
  for (int o = 0; o < pat.octaves; ++o)
    for (int i = 0; i < c; ++i) {
      const int note = base[i] + 12 * o;
      out[n++] = static_cast<int8_t>(note > 127 ? 127 : note);
    }
  if (pat.order == ArpOrder::Down || pat.order == ArpOrder::DownUp) {
    for (int i = 0; i < n / 2; ++i) {
      const int8_t t = out[i];
      out[i] = out[n - 1 - i];
      out[n - 1 - i] = t;
    }
  }
  if ((pat.order == ArpOrder::UpDown || pat.order == ArpOrder::DownUp) && n > 2) {
    const int m = n;
    for (int i = m - 2; i >= 1; --i) out[n++] = out[i];
  }
  return n;
}

void Arp::tick(Part* parts, TriggerLog& log, int64_t frame) noexcept {
  const ArpPattern& pat = arpPattern(type_);
  const uint32_t t = tickCount_++;
  const bool plays = ((pat.mask >> (t & 15u)) & 1u) != 0;
  static constexpr float kFade[4] = {1.0f, 0.75f, 0.5f, 0.25f};
  const float fade = pat.fade ? kFade[t & 3u] : 1.0f;
  for (int p = 0; p < kNumParts; ++p) {
    if (soundingCount_[p] > 0) releasePart(p, parts);
    if (heldCount_[p] == 0 || !plays) continue;
    if (pat.order == ArpOrder::Chord) {
      int count = heldCount_[p];
      if (parts[p].isMono() || parts[p].isDrum()) count = 1;
      for (int i = 0; i < count; ++i) {
        const Held& h = held_[p][heldCount_[p] - 1 - i];  // newest first (mono: last note)
        const float vel = h.velocity * fade;
        if (seq_ && i == 0) seq_->chokeOthers(p, parts);
        parts[p].noteOn(h.note, vel, NoteSource::Arp, false);
        if (sink_) sink_->emit(PE_OUT_ARP_NOTE_ON, p, h.note, vel, -1);
        sounding_[p][soundingCount_[p]++] = h.note;
        log.push(TriggerEvent{frame, static_cast<int16_t>(p), -2, h.note, vel});
      }
      continue;
    }
    int8_t seq[kMaxHeld * 4];
    const int n = buildSequence(p, seq);
    if (n == 0) continue;
    int8_t note;
    if (pat.order == ArpOrder::Random) {
      note = seq[rng_.nextU32() % static_cast<uint32_t>(n)];
    } else {
      note = seq[(pos_[p] / pat.repeats) % static_cast<uint32_t>(n)];
    }
    ++pos_[p];
    float vel = held_[p][heldCount_[p] - 1].velocity;
    for (int i = 0; i < heldCount_[p]; ++i)
      if (held_[p][i].note == note % 128) vel = held_[p][i].velocity;
    vel *= fade;
    if (seq_) seq_->chokeOthers(p, parts);
    parts[p].noteOn(note, vel, NoteSource::Arp, false);
    if (sink_) sink_->emit(PE_OUT_ARP_NOTE_ON, p, note, vel, -1);
    sounding_[p][soundingCount_[p]++] = note;
    log.push(TriggerEvent{frame, static_cast<int16_t>(p), -2, note, vel});
  }
  if (gate_ >= 0.999f) {
    gateOpen_ = false;  // legato: held until the next tick
  } else {
    gateOpen_ = true;
    gateLeft_ = std::max((0.05 + 0.95 * static_cast<double>(gate_)) * tickLen_, kArpMinGateSeconds * sampleRate_);
  }
}

void Arp::processDueEvents(Part* parts, TriggerLog& log, int64_t frame) noexcept {
  if (!clockRunning_) return;
  if (gateOpen_ && gateLeft_ <= 0.0) {
    gateOpen_ = false;
    for (int p = 0; p < kNumParts; ++p) releasePart(p, parts);
  }
  if (fireNow_) {
    fireNow_ = false;
    // Late first note: play the tick that just passed (the grid stays).
    if (tickCount_ > 0) --tickCount_;
    tick(parts, log, frame);
  }
  if (toNextTick_ <= 0.0) {
    toNextTick_ += tickLen_;
    if (toNextTick_ <= 0.0) toNextTick_ = tickLen_;
    tick(parts, log, frame);
  }
}

}  // namespace pulse
