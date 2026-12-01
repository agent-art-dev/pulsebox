// perform.cpp
#include "perform.h"

#include <cmath>

#include "dsp_math.h"

namespace pulse {
namespace {
constexpr double kDrumResBeats[6] = {1.0, 0.5, 1.0 / 3.0, 0.25, 1.0 / 6.0, 0.125};  // 1/4 1/8 1/8T 1/16 1/16T 1/32
bool isDrumPart(const Part& part) noexcept { return part.kind() == 1 || part.isDrum(); }
}  // namespace

int ribbonScale(int base, int mask, int span, int8_t* out, int max) noexcept {
  mask &= 0xFFF;
  if (mask == 0) mask = 0xFFF;
  span = clampi(span, 1, 4);
  static constexpr int kLo[5] = {0, 0, -12, -12, -24};
  static constexpr int kHi[5] = {0, 12, 12, 24, 24};
  int n = 0;
  for (int off = kLo[span]; off <= kHi[span] && n < max; ++off) {
    const int pc = ((off % 12) + 12) % 12;
    if (!((mask >> pc) & 1)) continue;
    const int note = base + off;
    if (note < 0 || note > 127) continue;
    out[n++] = static_cast<int8_t>(note);
  }
  return n;
}

int ribbonNote(int base, int mask, int span, float slider) noexcept {
  int8_t notes[64];
  const int n = ribbonScale(base, mask, span, notes, 64);
  if (n == 0) return clampi(base, 0, 127);
  const int i = clampi(static_cast<int>(clampf(slider, 0.0f, 1.0f) * static_cast<float>(n)), 0, n - 1);
  return notes[i];
}

double Performer::gridDelay(double ib) const noexcept {
  if (!clock_.playing || ib <= 0.0) return 0.0;
  double phase = std::fmod(clock_.beatPos, ib);
  if (phase < 0.0) phase += ib;
  if (phase < 1e-9 || ib - phase < 1e-9) return 0.0;
  return (ib - phase) * clock_.samplesPerQuarter;
}

double Performer::ribbonInterval(int p, const Part& part, double* beats) const noexcept {
  if (isDrumPart(part)) {
    const int idx = clampi(static_cast<int>(ribbon_[p].position * 6.0f), 0, 5);
    *beats = kDrumResBeats[idx];
  } else {
    *beats = clock_.samplesPerStep / clock_.samplesPerQuarter;
  }
  return *beats * clock_.samplesPerQuarter;
}

void Performer::releaseGen(Gen& g, int p, Part* parts, NoteSource src) noexcept {
  if (g.note >= 0) {
    parts[p].noteOff(g.note, src);
    if (sink_) sink_->emit(PE_OUT_ARP_NOTE_OFF, p, g.note, 0.0f, -1);
  }
  g.note = -1;
  g.gateOpen = false;
}

void Performer::ribbon(int p, bool touching, float position, float slider, bool retrigger, Part* parts) noexcept {
  Ribbon& r = ribbon_[p];
  r.position = clampf(position, 0.0f, 1.0f);
  r.slider = clampf(slider, 0.0f, 1.0f);
  if (!touching) {
    if (r.on) releaseGen(r, p, parts, NoteSource::Ribbon);
    r.on = false;
    return;
  }
  if (r.on) return;  // update only
  r.on = true;
  double beats = 0.0;
  (void)ribbonInterval(p, parts[p], &beats);
  r.toNext = (retrigger || !clock_.playing) ? 0.0 : gridDelay(beats);
}

void Performer::rollHold(int p, bool on, Part* parts) noexcept {
  Gen& g = roll_[p];
  if (!on) {
    if (g.on) releaseGen(g, p, parts, NoteSource::Roll);
    g.on = false;
    return;
  }
  if (g.on) return;
  g.on = true;
  g.toNext = 0.0;  // first hit at the press
}

void Performer::releaseSounding(Part* parts) noexcept {
  for (int p = 0; p < kNumParts; ++p) {
    releaseGen(ribbon_[p], p, parts, NoteSource::Ribbon);
    releaseGen(roll_[p], p, parts, NoteSource::Roll);
  }
}

void Performer::reset(Part* parts) noexcept {
  releaseSounding(parts);
  for (int p = 0; p < kNumParts; ++p) {
    ribbon_[p].on = false;
    roll_[p].on = false;
  }
}

int Performer::framesUntilNextEvent(int maxFrames) const noexcept {
  double nearest = static_cast<double>(maxFrames);
  for (int p = 0; p < kNumParts; ++p) {
    const Gen* gens[2] = {&ribbon_[p], &roll_[p]};
    for (const Gen* g : gens) {
      if (g->gateOpen && g->gateLeft < nearest) nearest = g->gateLeft;
      if (g->on && g->toNext < nearest) nearest = g->toNext;
    }
  }
  if (nearest <= 0.0) return 0;
  const double f = std::ceil(nearest);
  return f >= static_cast<double>(maxFrames) ? maxFrames : static_cast<int>(f);
}

void Performer::advance(int frames) noexcept {
  const double f = static_cast<double>(frames);
  for (int p = 0; p < kNumParts; ++p) {
    Gen* gens[2] = {&ribbon_[p], &roll_[p]};
    for (Gen* g : gens) {
      if (g->gateOpen) g->gateLeft -= f;
      if (g->on) g->toNext -= f;
    }
  }
}

void Performer::processDueEvents(Part* parts, TriggerLog& log) noexcept {
  const double minGate = 96.0;  // ~2 ms at 48 kHz
  for (int p = 0; p < kNumParts; ++p) {
    Part& part = parts[p];
    // gate-offs first
    if (ribbon_[p].gateOpen && ribbon_[p].gateLeft <= 0.0) releaseGen(ribbon_[p], p, parts, NoteSource::Ribbon);
    if (roll_[p].gateOpen && roll_[p].gateLeft <= 0.0) releaseGen(roll_[p], p, parts, NoteSource::Roll);

    Ribbon& r = ribbon_[p];
    if (r.on && r.toNext <= 0.0) {
      double beats = 0.0;
      const double interval = ribbonInterval(p, part, &beats);
      releaseGen(r, p, parts, NoteSource::Ribbon);
      const bool drum = isDrumPart(part);
      const int note =
          drum ? part.baseNote() : ribbonNote(part.baseNote(), clock_.scaleMask, clock_.span, r.slider);
      if (!part.muted()) {
        if (seq_) seq_->chokeOthers(p, parts);
        part.noteOn(note, 1.0f, NoteSource::Ribbon, false);
        if (sink_) sink_->emit(PE_OUT_ARP_NOTE_ON, p, note, 1.0f, -1);
        log.push(TriggerEvent{sink_ ? sink_->frame : 0, static_cast<int16_t>(p), -3, static_cast<int16_t>(note), 1.0f});
        r.note = note;
        r.gateOpen = true;
        const double frac = drum ? 0.5 : 0.05 + 0.95 * static_cast<double>(r.position);
        r.gateLeft = std::max(frac * interval, minGate);
      }
      r.toNext += interval;
      if (r.toNext <= 0.0) r.toNext = interval;
    }
    Gen& g = roll_[p];
    if (g.on && g.toNext <= 0.0) {
      const double interval = clock_.samplesPerStep / static_cast<double>(clampi(clock_.rollType, 2, 4));
      releaseGen(g, p, parts, NoteSource::Roll);
      const int note = part.baseNote();
      if (!part.muted()) {
        if (seq_) seq_->chokeOthers(p, parts);
        part.noteOn(note, 1.0f, NoteSource::Roll, false, 1.0f, true);
        if (sink_) sink_->emit(PE_OUT_ARP_NOTE_ON, p, note, 1.0f, -1);
        log.push(TriggerEvent{sink_ ? sink_->frame : 0, static_cast<int16_t>(p), -3, static_cast<int16_t>(note), 1.0f});
        g.note = note;
        g.gateOpen = true;
        g.gateLeft = std::max(0.5 * interval, minGate);
      }
      // First hit at the press; following hits on the sub-step grid while playing.
      const double sub = interval / clock_.samplesPerQuarter;
      const double d = gridDelay(sub);
      g.toNext = (clock_.playing && d > 1.0) ? d : interval;
    }
  }
}

}  // namespace pulse
