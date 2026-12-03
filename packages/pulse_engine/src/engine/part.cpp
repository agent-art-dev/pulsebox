// part.cpp
#include "part.h"

#include <cmath>

#include "denormals.h"

namespace pulse {
namespace {

constexpr float kMinAttack = 0.0008f;    // s, de-click
constexpr float kGateRelease = 0.012f;   // s (T60) release in gate ("organ") mode
constexpr float kKillSeconds = 0.003f;   // anti-click fade of stolen voices
constexpr float kLfoPitchRange = 12.0f;  // semitones at depth 1 (depth^2 curve)
constexpr float kEgPitchRange = 24.0f;   // semitones at depth 1 (depth^2 curve)
constexpr float kLfoCutoffRange = 0.5f;  // normalized cutoff (= 5 octaves) at depth 1
constexpr float kIfxTailSeconds = 3.0f;  // IFX keeps running after the last voice
constexpr float kPolyHeadroom = 0.7071f;  // -3 dB per voice in Poly1/Poly2

constexpr float kLfoEditRange = 0.5f;   // normalized osc edit at depth 1
constexpr float kBendSeconds = 0.005f;  // pitch-bend smoothing (1/e)

inline float frac(double x) noexcept { return static_cast<float>(x - std::floor(x)); }

}  // namespace

void Part::init(int index, const Pattern* activePattern, const SampleSlot* slots, const SampleSlot* romSlots,
                const dsp::SampleView* romViews, int romCount) noexcept {
  index_ = index;
  pattern_ = activePattern;
  slots_ = slots;
  romSlots_ = romSlots;
  romViews_ = romViews;
  romCount_ = romCount;
  rng_.seed_(0x1234567u + 7919u * static_cast<uint32_t>(index + 1));
}

void Part::prepare(double sampleRate, uint32_t& seed) noexcept {
  sampleRate_ = sampleRate;
  const float sr = static_cast<float>(sampleRate);
  for (Voice& v : voices_) {
    v.osc.prepare(sampleRate);
    seed = seed * 1664525u + 1013904223u;  // same sequence as the DSP's first instance (v2 renders)
    v.osc.setNoiseSeed(seed);
    v.osc.setRomBank(romViews_, romCount_);
    v.filter.prepare(sampleRate);
    v.amp.setSampleRate(sr);
    v.eg.setSampleRate(sr);
    resetVoice(v);
    v.osc.reset();
    v.filter.reset();
  }
  ifx_.prepare(sampleRate, kControlBlock);
  ifx_.reset();
  level_.setTimeConstant(0.010f, sr);
  panL_.setTimeConstant(0.010f, sr);
  panR_.setTimeConstant(0.010f, sr);
  send_.setTimeConstant(0.008f, sr);
  aux_.setTimeConstant(0.008f, sr);
  for (Smoothed& sm : sel_) sm.setTimeConstant(0.008f, sr);
  ifxMix_.setTimeConstant(0.008f, sr);
  killStep_ = 1.0f / (kKillSeconds * sr);
  monoVoice_ = -1;
  liveCount_ = 0;
  tailSamples_ = 0;
  peak_ = 0.0f;
  lfoPhase_ = 0.0f;
  applyAll(params_);
  editDirty_ = envDirty_ = ifxTypeDirty_ = ifxEditDirty_ = edit2Dirty_ = driveDirty_ = true;
  bendCur_ = bendTarget_;
  level_.snap();
  panL_.snap();
  panR_.snap();
  send_.snap();
  aux_.snap();
  for (Smoothed& sm : sel_) sm.snap();
  ifxMix_.snap();
}

void Part::setParam(int id, float value) noexcept {
  if (id < 0 || id >= PE_P_COUNT) return;
  params_[id] = value;
  // While a motion sequence drives this parameter, the knob only changes the
  // base value (used again once motion stops).
  if (motionLive_[id]) return;
  eff_[id] = value;
  applyEffective(id);
}

void Part::applyAll(const float* params) noexcept {
  for (int id = 0; id < PE_P_COUNT; ++id) {
    params_[id] = params[id];
    eff_[id] = params[id];
    motionLive_[id] = false;
  }
  anyMotionLive_ = false;
  for (int id = 0; id < PE_P_COUNT; ++id) applyEffective(id);
}

void Part::applyEffective(int id) noexcept {
  const float v = eff_[id];
  switch (id) {
    case PE_P_OSC_TYPE: oscCategory_ = dsp::oscCategory(static_cast<int>(v)); break;
    case PE_P_LEVEL:
    case PE_P_PAN:
    case PE_P_MFX_SEND:
    case PE_P_FX_SELECT:
    case PE_P_OUT_BUS:
    case PE_P_MUTE: updateMix(); break;
    case PE_P_OSC_EDIT: editDirty_ = true; break;
    case PE_P_OSC_EDIT2: edit2Dirty_ = true; break;
    case PE_P_DRIVE: driveDirty_ = true; break;
    case PE_P_MOD_TYPE:
    case PE_P_MOD_DEST:
    case PE_P_MOD_SYNC:
    case PE_P_MOD_SPEED: updateMod(); break;
    case PE_P_FINE_TUNE:
    case PE_P_PART_KIND: updateTune(); break;
    case PE_P_ATTACK:
    case PE_P_DECAY:
    case PE_P_AMP_EG: envDirty_ = true; break;
    case PE_P_IFX_ON: ifxMix_.setTarget(v >= 0.5f ? 1.0f : 0.0f); break;
    case PE_P_IFX_TYPE: ifxTypeDirty_ = true; break;
    case PE_P_IFX_EDIT: ifxEditDirty_ = true; break;
    case PE_P_VOICE_ASSIGN:
      if (!isMono()) monoVoice_ = -1;
      break;
    default: break;  // read directly at control rate / note on
  }
}

void Part::updateEnvelopes() noexcept {
  envDirty_ = false;
  const float atk = std::max(attackSeconds(eff_[PE_P_ATTACK]), kMinAttack);
  const float dec = decaySeconds(eff_[PE_P_DECAY]);
  const bool adMode = eff_[PE_P_AMP_EG] >= 0.5f;
  decayScale_ = drumDecayScale(eff_[PE_P_DECAY]);
  for (Voice& v : voices_) {
    v.amp.setAttackSeconds(atk);
    if (adMode) {
      v.amp.setSustain(0.0f);
      v.amp.setDecaySeconds(dec);
      v.amp.setReleaseSeconds(dec);  // AD envelope: gate-off does not shorten it
    } else {
      v.amp.setSustain(1.0f);
      v.amp.setDecaySeconds(dec);
      v.amp.setReleaseSeconds(kGateRelease);
    }
    // Filter/mod EG is always attack/decay (shares the times).
    v.eg.setAttackSeconds(atk);
    v.eg.setSustain(0.0f);
    v.eg.setDecaySeconds(dec);
    v.eg.setReleaseSeconds(dec);
    if (v.active) v.osc.setDrumDecay(decayScale_);
  }
}

int Part::lowpassFilter() noexcept {
  static const int lp = [] {
    for (int i = 0; i < dsp::filterCount(); ++i)
      if (dsp::filterCategory(i) == 1) return i;
    return 0;
  }();
  return lp;
}

void Part::updateMod() noexcept {
  mod_ = modType(static_cast<int>(eff_[PE_P_MOD_TYPE]));
  modShape_ = mod_.shape;
  modSign_ = mod_.sign;
  const ModTarget dest = modDestTarget(static_cast<int>(eff_[PE_P_MOD_DEST]));
  modTarget_ = dest != ModTarget::None ? dest : mod_.target;
  const int sync = static_cast<int>(eff_[PE_P_MOD_SYNC]);
  modSynced_ = sync < 0 ? mod_.synced : sync == 1;
  modClassic_ = mod_.classic || sync >= 0;
  lfoHz_ = modClassic_ ? modSpeedHzClassic(eff_[PE_P_MOD_SPEED]) : modSpeedHz(eff_[PE_P_MOD_SPEED]);
}

void Part::setGlobalTune(float transpose, float masterCents) noexcept {
  transpose_ = transpose;
  masterCents_ = masterCents;
  updateTune();
}

void Part::updateTune() noexcept {
  const int k = static_cast<int>(params_[PE_P_PART_KIND]);
  float t = params_[PE_P_FINE_TUNE] * 0.01f;
  if (k != 1) t += masterCents_ * 0.01f;
  if (k == 2) t += transpose_;
  tune_ = t;
}

void Part::updateMix() noexcept {
  level_.setTarget(muted() ? 0.0f : eff_[PE_P_LEVEL]);
  const int sel = clampi(static_cast<int>(eff_[PE_P_FX_SELECT]), 0, kFxSlots - 1);
  send_.setTarget(eff_[PE_P_MFX_SEND] >= 0.5f && sel < fxCount_ ? 1.0f : 0.0f);
  aux_.setTarget(eff_[PE_P_OUT_BUS] >= 0.5f ? 1.0f : 0.0f);
  for (int i = 0; i < kFxSlots; ++i) sel_[i].setTarget(i == sel ? 1.0f : 0.0f);
  const float pan = clampf(eff_[PE_P_PAN] + panMod_, -1.0f, 1.0f);
  if (pan != lastPanTarget_) {
    lastPanTarget_ = pan;
    // Constant-power pan law, normalized so centre = unity on both sides.
    const float theta = (pan + 1.0f) * (kPi * 0.25f);
    panL_.setTarget(std::min(1.0f, 1.41421356f * std::cos(theta)));
    panR_.setTarget(std::min(1.0f, 1.41421356f * std::sin(theta)));
  }
}

void Part::setTempo(float bpm) noexcept { ifx_.setTempo(bpm); }

uint32_t Part::fxFeedMask() const noexcept {
  if (send_.target() == 0.0f && send_.settled()) return 0;
  if (aux_.target() >= 1.0f && aux_.settled()) return 0;
  uint32_t m = 0;
  for (int j = 0; j < fxCount_; ++j)
    if (sel_[j].target() > 0.0f || !sel_[j].settled()) m |= 1u << j;
  return m;
}

void Part::setFxSlotCount(int n) noexcept {
  n = clampi(n, 1, kFxSlots);
  if (n == fxCount_) return;
  fxCount_ = n;
  updateMix();
}

int Part::activeVoices() const noexcept {
  int n = 0;
  for (const Voice& v : voices_) n += v.active ? 1 : 0;
  return n;
}

// ---------------------------------------------------------------- voices

void Part::resetVoice(Voice& v) noexcept {
  // Light-weight: the DSP state (oscillator, filter) is reset when the voice
  // is started again (startVoice), so a note costs one reset, not two.
  v.amp.reset();
  v.eg.reset();
  v.active = false;
  v.gate = false;
  v.killing = false;
  v.killGain = 1.0f;
  v.buffer = nullptr;
  v.src = NoteSource::None;
  v.gainPrev = 0.0f;
  v.ampLevelPrev = 0.0f;
}

int Part::allocVoice() noexcept {
  for (int i = 0; i < kVoicesPerPart; ++i)
    if (!voices_[i].active) return i;
  // All busy: hard-stop the fading voice that is closest to silence (or, as a
  // last resort, the oldest voice).
  int best = -1;
  for (int i = 0; i < kVoicesPerPart; ++i) {
    const Voice& v = voices_[i];
    if (v.killing && (best < 0 || v.killGain < voices_[best].killGain)) best = i;
  }
  if (best < 0) {
    best = 0;
    for (int i = 1; i < kVoicesPerPart; ++i)
      if (voices_[i].age < voices_[best].age) best = i;
  }
  resetVoice(voices_[best]);
  return best;
}

void Part::startVoice(int i, int note, float velocity, NoteSource src, float gain) noexcept {
  Voice& v = voices_[i];
  resetVoice(v);
  v.accent = gain;
  v.osc.reset();
  v.filter.reset();
  const int type = static_cast<int>(params_[PE_P_OSC_TYPE]);
  v.type = type;
  v.category = oscCategory_;
  v.note = note;
  v.velocity = velocity;
  v.src = src;
  v.pitch = v.targetPitch = static_cast<float>(note);
  v.buffer = nullptr;
  const int wave = static_cast<int>(params_[PE_P_OSC_WAVE]);
  const dsp::SampleView* view = nullptr;
  if (v.category == PE_OSC_CAT_SAMPLE) {
    const int slot = static_cast<int>(params_[PE_P_SAMPLE_SLOT]);
    if (slot >= 0 && slot < kMaxSamples && slots_[slot].buffer) {
      const SampleSlot& s = slots_[slot];
      const SampleBuffer* b = s.buffer;
      v.view.data = b->data;
      v.view.frames = b->frames;
      v.view.channels = b->channels;
      v.view.sampleRate = b->sampleRate;
      int32_t start = clampi(s.start, 0, b->frames);
      int32_t end = s.end <= start ? b->frames : clampi(s.end, start, b->frames);
      if (end <= start) {
        start = 0;
        end = b->frames;
      }
      v.view.start = start;
      v.view.end = end;
      v.view.loopStart = (s.loopStart >= start && s.loopStart < end) ? s.loopStart : -1;
      v.view.rootNote = s.rootNote;
      v.view.gain = dbToGain(params_[PE_P_SAMPLE_GAIN]);
      v.buffer = b;
      view = &v.view;
    }
  }
  if (romSlots_) {
    const int rom = dsp::oscWaveRomIndex(type, wave);
    if (rom >= 0 && rom < kMaxRomWaves && romSlots_[rom].buffer) v.buffer = romSlots_[rom].buffer;
  }
  const float semis = eff_[PE_P_PITCH] + tune_ + (kind() != 1 ? bendCur_ : 0.0f);
  const float freq = midiToHz(static_cast<float>(note) + semis);
  const float ratio = semitonesToRatio(semis);
  if (envDirty_) updateEnvelopes();
  v.osc.setDrumDecay(decayScale_);
  v.osc.noteOn(type, freq, ratio, velocity, clampf(eff_[PE_P_OSC_EDIT] + editModNow_, 0.0f, 1.0f), view, wave,
               clampf(eff_[PE_P_OSC_EDIT2] + edit2ModNow_, 0.0f, 1.0f));
  v.osc.setDrumDecay(decayScale_);
  v.filter.setDrive(eff_[PE_P_DRIVE]);
  v.lastFreq = freq;
  v.lastRatio = ratio;
  v.lastCutHz = -1.0f;
  v.lastReso = -1.0f;
  v.oneShot = v.osc.isOneShot();
  // Drum and sample models apply velocity to their amplitude internally.
  v.coreVelocity = v.category > PE_OSC_CAT_CYMBAL && v.category != PE_OSC_CAT_SAMPLE &&
                   v.category != PE_OSC_CAT_DRUM_ROM;
  v.amp.reset();
  v.amp.trigger();
  v.ampLevelPrev = 0.0f;
  v.eg.reset();
  v.eg.trigger();
  v.active = true;
  v.gate = true;
  v.killing = false;
  v.killGain = 1.0f;
  // Poly modes get -3 dB headroom so a chord sits near a single mono note.
  v.trim = oscLevelTrim(type) * (params_[PE_P_VOICE_ASSIGN] >= 1.5f ? kPolyHeadroom : 1.0f);
  v.gainPrev = (v.coreVelocity ? velocity : 1.0f) * v.accent * v.trim;  // amp EG / one-shot model provide the onset
  v.age = ++ageCounter_;
}

void Part::retrigger(Voice& v, int note, float velocity, NoteSource src, bool glide, float gain) noexcept {
  v.accent = gain;
  v.amp.trigger();  // restarts the attack from the current level: no click
  v.eg.trigger();
  v.targetPitch = static_cast<float>(note);
  if (!glide) v.pitch = v.targetPitch;
  v.note = note;
  v.velocity = velocity;  // gain ramps there over one control block
  v.src = src;
  v.gate = true;
  v.age = ++ageCounter_;
}

void Part::releaseVoice(Voice& v) noexcept {
  v.gate = false;
  v.osc.noteOff();
  if (!v.oneShot) {
    v.amp.release();
    v.eg.release();
  }
}

void Part::killVoice(Voice& v) noexcept {
  if (!v.active || v.killing) return;
  v.killing = true;
  v.gate = false;
}

bool Part::monoValid() const noexcept {
  return monoVoice_ >= 0 && voices_[monoVoice_].active && !voices_[monoVoice_].killing;
}

void Part::pushLive(int note) noexcept {
  removeLive(note);
  if (liveCount_ == kLiveStack) {
    for (int i = 1; i < kLiveStack; ++i) liveNotes_[i - 1] = liveNotes_[i];
    --liveCount_;
  }
  liveNotes_[liveCount_++] = note;
}

bool Part::removeLive(int note) noexcept {
  for (int i = 0; i < liveCount_; ++i) {
    if (liveNotes_[i] == note) {
      for (int j = i + 1; j < liveCount_; ++j) liveNotes_[j - 1] = liveNotes_[j];
      --liveCount_;
      return true;
    }
  }
  return false;
}

void Part::noteOn(int note, float velocity, NoteSource src, bool legato, float gain, bool noGlide) noexcept {
  velocity = clampf(velocity, 0.0f, 1.0f);
  note = clampi(note, 0, 127);
  const int assign = static_cast<int>(params_[PE_P_VOICE_ASSIGN]);
  const bool glide = params_[PE_P_GLIDE] > 0.0f && !noGlide;
  const int type = static_cast<int>(params_[PE_P_OSC_TYPE]);

  if (assign <= 1) {  // ---- mono
    if (src == NoteSource::Live) pushLive(note);
    if (monoValid()) {
      Voice& v = voices_[monoVoice_];
      if (v.oneShot || v.type != type || v.category == PE_OSC_CAT_SAMPLE) {
        // One-shots restart: the old hit fades out while the new one starts.
        killVoice(v);
        const int i = allocVoice();
        startVoice(i, note, velocity, src, gain);
        monoVoice_ = i;
      } else if (legato || (assign == 1 && v.gate)) {
        // Ties, and Mono2 while a note is held: legato (no retrigger).
        v.targetPitch = static_cast<float>(note);
        if (!glide) v.pitch = v.targetPitch;
        v.note = note;
        v.src = src;
        v.gate = true;
        v.accent = gain;
      } else {
        retrigger(v, note, velocity, src, glide, gain);
      }
      return;
    }
    const int i = allocVoice();
    startVoice(i, note, velocity, src, gain);
    monoVoice_ = i;
    return;
  }

  // ---- poly
  if (assign == 3) {  // Poly2: the same note re-uses its voice
    for (Voice& v : voices_) {
      if (v.active && !v.killing && v.note == note) {
        if (v.oneShot || v.type != type || v.category == PE_OSC_CAT_SAMPLE) {
          killVoice(v);
          break;
        }
        retrigger(v, note, velocity, src, false, gain);
        return;
      }
    }
  }
  if (legato) {  // tie into a step that repeats a note: keep it sounding
    for (Voice& v : voices_)
      if (v.active && !v.killing && v.gate && v.note == note && v.src == src) return;
  }
  int sounding = 0;
  int oldestReleased = -1, oldest = -1;
  for (int i = 0; i < kVoicesPerPart; ++i) {
    const Voice& v = voices_[i];
    if (!v.active || v.killing) continue;
    ++sounding;
    if (!v.gate && (oldestReleased < 0 || v.age < voices_[oldestReleased].age)) oldestReleased = i;
    if (oldest < 0 || v.age < voices_[oldest].age) oldest = i;
  }
  if (sounding >= kMaxPoly) killVoice(voices_[oldestReleased >= 0 ? oldestReleased : oldest]);
  startVoice(allocVoice(), note, velocity, src, gain);
}

void Part::noteOff(int note, NoteSource src) noexcept {
  if (isMono()) {
    if (src == NoteSource::Live) {
      if (note < 0) {
        liveCount_ = 0;
      } else if (!removeLive(note)) {
        return;
      }
    }
    if (!monoValid()) return;
    Voice& v = voices_[monoVoice_];
    if (!v.gate || v.src != src || (note >= 0 && v.note != note)) return;
    if (src == NoteSource::Live && liveCount_ > 0 && !v.oneShot) {
      // Fall back to the previously held note (legato).
      v.targetPitch = static_cast<float>(liveNotes_[liveCount_ - 1]);
      if (params_[PE_P_GLIDE] <= 0.0f) v.pitch = v.targetPitch;
      v.note = liveNotes_[liveCount_ - 1];
      return;
    }
    releaseVoice(v);
    return;
  }
  for (Voice& v : voices_) {
    if (v.active && !v.killing && v.gate && v.src == src && (note < 0 || v.note == note)) releaseVoice(v);
  }
}

void Part::releaseAll() noexcept {
  liveCount_ = 0;
  for (Voice& v : voices_)
    if (v.active && v.gate) releaseVoice(v);
}

void Part::killAll() noexcept {
  liveCount_ = 0;
  for (Voice& v : voices_) killVoice(v);
}

void Part::killBuffer(const SampleBuffer* buffer) noexcept {
  if (!buffer) return;
  for (Voice& v : voices_)
    if (v.active && v.buffer == buffer) killVoice(v);
}

void Part::dropBuffer(const SampleBuffer* buffer) noexcept {
  for (int i = 0; i < kVoicesPerPart; ++i) {
    Voice& v = voices_[i];
    if (v.buffer == buffer) {
      if (monoVoice_ == i) monoVoice_ = -1;
      resetVoice(v);
      v.osc.reset();  // drops the oscillator's copy of the sample pointer
    }
  }
}

// ---------------------------------------------------------------- control rate

void Part::evaluateMotion(const PartContext& ctx) noexcept {
  const int mode = static_cast<int>(params_[PE_P_MOTION_SEQ]);
  if (!ctx.playing && !anyMotionLive_) return;
  const bool seqOn = ctx.playing && mode > 0;
  const int k = ctx.step < 0 ? 0 : ctx.step;
  bool any = false;
  for (int lane = 0; lane < kMotionLanes; ++lane) {
    const int id = laneParam(lane);
    // v2 lanes (and MFX_SEND / IFX_ON) need MOTION_SEQ != 0; v3 (T) lanes
    // play whenever data exists. (T) lanes are always trigger hold.
    const bool allowed = seqOn || (ctx.playing && playsWithoutMotionSeq(id));
    float target = params_[id];
    if (allowed && pattern_->laneValue(index_, id, k, ctx.stepFrac, mode == 1 && !isTrigHoldParam(id), &target)) {
      motionLive_[id] = true;
      any = true;
    } else {
      target = params_[id];
      motionLive_[id] = false;
    }
    if (target != eff_[id]) {
      eff_[id] = target;
      applyEffective(id);
    }
  }
  anyMotionLive_ = any;
}

float Part::lfoValue(const PartContext& ctx, int n) noexcept {
  const ModShape shape = modShape_;
  if (shape == ModShape::None || shape == ModShape::Eg) return 0.0f;
  const float prevPhase = lfoPhase_;
  float ph;
  if (modSynced_) {
    const double periodBeats =
        modClassic_ ? modSyncBeatsClassic(eff_[PE_P_MOD_SPEED]) : modSyncBars(eff_[PE_P_MOD_SPEED]) * 4.0;
    if (ctx.playing) {
      ph = frac(ctx.beatPos / periodBeats);  // transport-aligned
    } else {
      ph = prevPhase;
    }
    const double inc = static_cast<double>(ctx.bpm) / 60.0 / sampleRate_ / periodBeats;
    lfoPhase_ = frac(static_cast<double>(ph) + inc * n);
  } else {
    ph = prevPhase;
    lfoPhase_ = frac(static_cast<double>(ph) + static_cast<double>(lfoHz_) / sampleRate_ * n);
  }
  // Wrap (or transport jump backwards): next random value.
  if (shape == ModShape::SampleHold || shape == ModShape::SmoothRandom) {
    if (lfoPhase_ < ph) {
      shPrev_ = shValue_;
      shValue_ = rng_.nextBipolar();
    }
  }
  switch (shape) {
    case ModShape::Tri: return 1.0f - 4.0f * std::fabs(ph - 0.5f);
    case ModShape::SawUp: return 2.0f * ph - 1.0f;
    case ModShape::SawDown: return 1.0f - 2.0f * ph;
    case ModShape::Square: return ph < 0.5f ? 1.0f : -1.0f;
    case ModShape::Sine: return std::sin(kTwoPi * ph);
    case ModShape::SampleHold: return shValue_;
    case ModShape::SmoothRandom: return shPrev_ + (shValue_ - shPrev_) * ph;
    default: return 0.0f;
  }
}

void Part::render(int n, const PartContext& ctx, const MixBus& bus) noexcept {
  evaluateMotion(ctx);

  // Pitch bend smoothing (control rate).
  if (bendCur_ != bendTarget_) {
    const float k = 1.0f - std::exp(-static_cast<float>(n) / (kBendSeconds * static_cast<float>(sampleRate_)));
    bendCur_ += (bendTarget_ - bendCur_) * k;
    if (std::fabs(bendTarget_ - bendCur_) < 1.0e-4f) bendCur_ = bendTarget_;
  }

  const int active = activeVoices();
  if (active > 0) {
    tailSamples_ = static_cast<int>(kIfxTailSeconds * static_cast<float>(sampleRate_));
  } else if (tailSamples_ > 0) {
    tailSamples_ -= n;
  }
  const bool ifxRunning = ifxMix_.target() > 0.0f || !ifxMix_.settled();
  bool routeSettled = send_.settled() && aux_.settled();
  for (const Smoothed& sm : sel_) routeSettled = routeSettled && sm.settled();
  if (active == 0 && (tailSamples_ <= 0 || !ifxRunning) && level_.settled() && panL_.settled() &&
      panR_.settled() && routeSettled) {
    (void)lfoValue(ctx, n);  // keep the LFO running
    if (!ifxRunning) ifxMix_.snap();
    return;
  }

  if (envDirty_) updateEnvelopes();
  int filterType = static_cast<int>(eff_[PE_P_FILTER_TYPE]);

  // ---- part-level modulation (once per control block)
  float depth = eff_[PE_P_MOD_DEPTH];
  float lfo = lfoValue(ctx, n);
  float egSign = modSign_;
  if (depth < 0.0f) {  // v3: negative depth inverts the modulation
    depth = -depth;
    lfo = -lfo;
    egSign = -egSign;
  }
  const bool isEg = modShape_ == ModShape::Eg;
  float pitchMod = 0.0f, cutMod = 0.0f, ampMod = 1.0f, panMod = 0.0f;
  float egPitch = 0.0f, egCut = 0.0f, egAmp = 0.0f, editMod = 0.0f, edit2Mod = 0.0f, egEdit = 0.0f;
  bool modEdit1 = false, modEdit2 = false;
  switch (modShape_ == ModShape::None ? ModTarget::None : modTarget_) {
    case ModTarget::Pitch:
      if (isEg) {
        egPitch = egSign * depth * depth * kEgPitchRange;
      } else {
        pitchMod = lfo * depth * depth * kLfoPitchRange;
      }
      break;
    case ModTarget::Cutoff:
      if (isEg) {
        egCut = egSign * depth;
      } else {
        cutMod = lfo * depth * kLfoCutoffRange;
      }
      break;
    case ModTarget::Amp:
      if (isEg) {
        egAmp = depth;
      } else {
        ampMod = 1.0f - depth * (0.5f - 0.5f * lfo);
      }
      break;
    case ModTarget::Pan: panMod = isEg ? 0.0f : lfo * depth; break;
    case ModTarget::Edit1:
      modEdit1 = true;
      if (isEg) egEdit = egSign * depth * kLfoEditRange; else editMod = lfo * depth * kLfoEditRange;
      break;
    case ModTarget::Edit2:
      modEdit2 = true;
      if (isEg) egEdit = egSign * depth * kLfoEditRange; else edit2Mod = lfo * depth * kLfoEditRange;
      break;
    default: break;
  }
  if (panMod != panMod_) {
    panMod_ = panMod;
    updateMix();
  }
  // Cutoff modulation on a part without filter (drum kit default "Off"):
  // the part plays through a 12 dB low-pass instead, so the modulation is
  // audible. With the cutoff fully open the low-pass is transparent.
  if ((cutMod != 0.0f || egCut != 0.0f) && dsp::filterCategory(filterType) == 0) filterType = lowpassFilter();
  // Kept for note-ons: one-shot models (drums) read the edit only when hit.
  editModNow_ = modEdit1 ? editMod : 0.0f;
  edit2ModNow_ = modEdit2 ? edit2Mod : 0.0f;

  // Glide coefficient for this block (time constant = glide time / 5).
  float glideK = 1.0f;
  const float glideS = params_[PE_P_GLIDE_MODE] >= 0.5f
                           ? params_[PE_P_GLIDE] * 2.0f * static_cast<float>(ctx.samplesPerStep / sampleRate_)
                           : glideSeconds(params_[PE_P_GLIDE]);
  if (glideS > 0.0f) glideK = 1.0f - std::exp(-5.0f * static_cast<float>(n) / (glideS * static_cast<float>(sampleRate_)));

  for (int i = 0; i < n; ++i) bufL_[i] = bufR_[i] = 0.0f;

  const float basePitch = eff_[PE_P_PITCH] + tune_ + (kind() != 1 ? bendCur_ : 0.0f);
  const float cutBase = eff_[PE_P_CUTOFF];
  const float egInt = eff_[PE_P_EG_INT];
  const float reso = eff_[PE_P_RESONANCE];
  const float edit = eff_[PE_P_OSC_EDIT];
  const float edit2 = eff_[PE_P_OSC_EDIT2];
  const bool editDirty = editDirty_ || modEdit1;
  const bool edit2Dirty = edit2Dirty_ || modEdit2;
  const bool driveDirty = driveDirty_;
  editDirty_ = edit2Dirty_ = driveDirty_ = false;
  const float drive = eff_[PE_P_DRIVE];

  for (Voice& v : voices_) {
    if (!v.active) continue;
    const float egLevel = v.eg.advance(n);
    if (v.pitch != v.targetPitch) {
      v.pitch += (v.targetPitch - v.pitch) * glideK;
      if (std::fabs(v.targetPitch - v.pitch) < 0.01f) v.pitch = v.targetPitch;  // 1 cent
    }
    const float mod = pitchMod + egPitch * egLevel;
    const float freq = midiToHz(v.pitch + basePitch + mod);
    const float ratio = semitonesToRatio(basePitch + mod);
    if (freq != v.lastFreq || ratio != v.lastRatio) {
      v.osc.setFrequency(freq, ratio);
      v.lastFreq = freq;
      v.lastRatio = ratio;
    }
    if (editDirty) v.osc.setEdit(modEdit1 ? clampf(edit + editMod + egEdit * egLevel, 0.0f, 1.0f) : edit);
    if (edit2Dirty) v.osc.setEdit2(modEdit2 ? clampf(edit2 + edit2Mod + egEdit * egLevel, 0.0f, 1.0f) : edit2);
    if (driveDirty) v.filter.setDrive(drive);
    if (v.filterType != filterType) {
      v.filter.setType(filterType);
      v.filterType = filterType;
    }
    const float c = clampf(cutBase + egInt * egLevel + cutMod + egCut * egLevel, 0.0f, 1.0f);
    const float hz = cutoffToHz(c);
    if (hz != v.lastCutHz || reso != v.lastReso) {
      v.filter.setParams(hz, reso);
      v.lastCutHz = hz;
      v.lastReso = reso;
    }
    if (v.category == PE_OSC_CAT_AUDIO_IN) v.osc.setAudioInput(ctx.inL, ctx.inR);

    v.osc.process(vL_, vR_, n);
    v.filter.process(vL_, vR_, n);

    // Gain = velocity * accent * amp-mod * amp EG * kill fade, evaluated at
    // the block edges (envelopes in closed form) and interpolated linearly.
    const float am = egAmp > 0.0f ? ampMod * (1.0f - egAmp + egAmp * egLevel) : ampMod;
    const float vm1 = (v.coreVelocity ? v.velocity : 1.0f) * v.accent * am * v.trim;
    const float e0 = v.oneShot ? 1.0f : v.ampLevelPrev;
    const float e1 = v.oneShot ? 1.0f : v.amp.advance(n);
    float k = v.killGain;
    const float k1 = v.killing ? std::max(0.0f, k - killStep_ * static_cast<float>(n)) : k;
    const float ga = v.gainPrev * e0 * k;
    const float gb = vm1 * e1 * k1;
    const float dg = (gb - ga) / static_cast<float>(n);
    float g = ga;
    for (int i = 0; i < n; ++i) {
      g += dg;
      bufL_[i] += vL_[i] * g;
      bufR_[i] += vR_[i] * g;
    }
    k = k1;
    v.ampLevelPrev = e1;
    v.killGain = k;
    v.gainPrev = vm1;
    if ((v.killing && k <= 0.0f) || (v.oneShot && !v.osc.isActive()) || (!v.oneShot && !v.amp.active())) {
      if (monoVoice_ >= 0 && &voices_[monoVoice_] == &v) monoVoice_ = -1;
      resetVoice(v);
    }
  }

  // ---- insert FX (crossfaded on/off)
  if (ifxTypeDirty_) {
    ifx_.setType(static_cast<int>(params_[PE_P_IFX_TYPE]));
    ifxTypeDirty_ = false;
  }
  if (ifxEditDirty_) {
    ifx_.setEdit(eff_[PE_P_IFX_EDIT]);
    ifxEditDirty_ = false;
  }
  if (ifxRunning) {
    for (int i = 0; i < n; ++i) {
      wetL_[i] = bufL_[i];
      wetR_[i] = bufR_[i];
    }
    ifx_.process(wetL_, wetR_, n);
    if (ifxMix_.settled() && ifxMix_.target() >= 1.0f) {
      for (int i = 0; i < n; ++i) {
        bufL_[i] = wetL_[i];
        bufR_[i] = wetR_[i];
      }
    } else {
      for (int i = 0; i < n; ++i) {
        const float m = ifxMix_.next();
        bufL_[i] += (wetL_[i] - bufL_[i]) * m;
        bufR_[i] += (wetR_[i] - bufR_[i]) * m;
      }
    }
  }

  // ---- level / pan / bus routing
  float peak = peak_;
  if (level_.settled() && panL_.settled() && panR_.settled() && routeSettled) {
    const float lv = level_.target();
    const float gl = lv * panL_.target(), gr = lv * panR_.target();
    if (idleSkip_ && gl == 0.0f && gr == 0.0f) {
      // Muted (or level 0) and settled: every product is +-0, the buses and
      // the peak stay bit-identical. The voices/IFX above still run so an
      // unmute continues exactly where the sound is.
      return;
    }
    float* outL = bus.dryL;
    float* outR = bus.dryR;
    if (aux_.target() >= 1.0f) {
      outL = bus.auxL;
      outR = bus.auxR;
    } else if (send_.target() >= 1.0f) {
      const int sel = clampi(static_cast<int>(eff_[PE_P_FX_SELECT]), 0, kFxSlots - 1);
      outL = bus.sendL[sel];
      outR = bus.sendR[sel];
    }
    for (int i = 0; i < n; ++i) {
      // Tame resonant peaks before the mix bus (identity below 1.0).
      float xl = bufL_[i], xr = bufR_[i];
      if (std::fabs(xl) > 1.0f) xl = softLimit(xl, 1.0f, 1.6f);
      if (std::fabs(xr) > 1.0f) xr = softLimit(xr, 1.0f, 1.6f);
      const float l = xl * gl, r = xr * gr;
      outL[i] += l;
      outR[i] += r;
      const float a = std::max(std::fabs(l), std::fabs(r));
      if (a > peak) peak = a;
    }
  } else {
    for (int i = 0; i < n; ++i) {
      const float lv = level_.next();
      const float l = softLimit(bufL_[i], 1.0f, 1.6f) * lv * panL_.next();
      const float r = softLimit(bufR_[i], 1.0f, 1.6f) * lv * panR_.next();
      const float s = send_.next();
      const float ax = aux_.next();
      const float main = 1.0f - ax;
      bus.dryL[i] += l * (1.0f - s) * main;
      bus.dryR[i] += r * (1.0f - s) * main;
      for (int j = 0; j < kFxSlots; ++j) {
        const float sg = sel_[j].next();
        if (sg == 0.0f || j >= fxCount_) continue;  // slots >= count do not exist
        bus.sendL[j][i] += l * s * sg * main;
        bus.sendR[j][i] += r * s * sg * main;
      }
      if (ax != 0.0f) {
        bus.auxL[i] += l * ax;
        bus.auxR[i] += r * ax;
      }
      const float a = std::max(std::fabs(l), std::fabs(r));
      if (a > peak) peak = a;
    }
  }
  peak_ = peak;
}

}  // namespace pulse
