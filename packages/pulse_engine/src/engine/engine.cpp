// engine.cpp
#include "engine.h"

#include <cmath>
#include <cstring>
#include <limits>
#include <new>

#include "blob.h"
#include "denormals.h"

namespace pulse {
namespace {
constexpr float kMeterFallSeconds = 0.13f;   // falls ~20 dB in 300 ms
constexpr int kMaxEventsPerCall = 1 << 16;   // safety net against scheduling bugs
constexpr float kRetireDelaySeconds = 0.010f;  // > anti-click fade of voices using the buffer
constexpr int64_t kMaxSampleFloats = int64_t{1} << 27;  // 512 MB per sample
constexpr float kClickSeconds = 0.030f;
const float kNaN = std::numeric_limits<float>::quiet_NaN();
}  // namespace

Engine::Engine() {
  for (auto& l : partLevel_) l.store(0.0f, std::memory_order_relaxed);
  for (auto& row : liveParam_)
    for (auto& v : row) v.store(kNaN, std::memory_order_relaxed);
  for (auto& row : liveFx_)
    for (auto& v : row) v.store(0.0f, std::memory_order_relaxed);
  for (auto& v : liveGlobal_) v.store(0.0f, std::memory_order_relaxed);
  for (int s = 0; s < kFxSlots; ++s) {
    fxOn_[s] = s == 0 ? 0.0f : 1.0f;  // slot 0 ON = perf_[PE_G_MFX_ON]; others default ON
    fxTypeApplied_[s] = -1;
    fxP1Applied_[s] = fxP2Applied_[s] = -1.0f;
    liveFx_[s][PE_FX_INPUT].store(-1.0f, std::memory_order_relaxed);
  }
  for (auto& r : romReady_) r.store(0, std::memory_order_relaxed);
  bpmResult_.store(kNaN, std::memory_order_relaxed);
  active_.setDefaults();
  *pending_ = active_;
  poolOwner_[0].store(1, std::memory_order_relaxed);
  for (int i = 1; i < kPatternPool; ++i) poolOwner_[i].store(0, std::memory_order_relaxed);
  for (int g = 0; g < PE_G_COUNT; ++g) perf_[g] = defaultGlobalParam(g);
  (void)oscLevelTrim(0);  // build the trim table on the control thread
  const int romCount = std::min(dsp::romCount(), kMaxRomWaves);
  for (int i = 0; i < kNumParts; ++i) parts_[i].init(i, &active_, slots_, romSlots_, romViews_, romCount);
  seq_.setPattern(&active_);
  sink_.queue = &outEvents_;
  sink_.dropped = &droppedEvents_;
  seq_.setSink(&sink_);
  arp_.setSink(&sink_, &seq_);
  perf3_.setSink(&sink_, &seq_);
}

void Engine::freeBuffer(SampleBuffer* b) noexcept {
  if (!b) return;
  delete[] b->data;
  delete b;
}

Engine::~Engine() {
  // No audio thread runs any more: everything can be freed from here.
  Command c;
  while (queue_.tryPop(c)) {
    if (c.type == CommandType::SampleCommit) freeBuffer(static_cast<SampleBuffer*>(c.u.ptr));
  }
  for (SampleSlot& s : slots_) {
    freeBuffer(s.buffer);
    s.buffer = nullptr;
  }
  for (SampleSlot& s : romSlots_) {
    freeBuffer(s.buffer);
    s.buffer = nullptr;
  }
  for (SampleBuffer*& s : stagedRom_) {
    freeBuffer(s);
    s = nullptr;
  }
  for (int i = 0; i < deferredCount_; ++i) freeBuffer(deferred_[i].buffer);
  deferredCount_ = 0;
  SampleBuffer* b = nullptr;
  while (retire_.tryPop(b)) freeBuffer(b);
  for (SampleBuffer*& s : staged_) {
    freeBuffer(s);
    s = nullptr;
  }
  delete[] captureOwned_;
  captureOwned_ = nullptr;
}

void Engine::prepare(int sampleRate) {
  if (sampleRate < kMinSampleRate || sampleRate > kMaxSampleRate) sampleRate = kDefaultSampleRate;
  sampleRate_ = sampleRate;
  const double sr = static_cast<double>(sampleRate);
  const float srf = static_cast<float>(sampleRate);
  for (dsp::MasterFx& f : fx_) {
    f.prepare(sr, kMaxBlock);  // may allocate (delay lines etc.)
    f.reset();
  }
  for (int i = 0; i < kFxSlots; ++i) {
    fxOnApplied_[i] = false;
    fxTypeApplied_[i] = -1;
    fxP1Applied_[i] = fxP2Applied_[i] = -1.0f;
    fxParked_[i] = false;
    fxZeroRun_[i] = 0;
  }
  fxParkFrames_ = static_cast<int64_t>(3.2 * sr);  // >= the longest MasterFx line (3.1 s)
  tube_.prepare(sr, kMaxBlock);
  tube_.reset();
  bpm_.prepare(sr, 16.0f);
  bpm_.setRange(70.0f, 180.0f);
  bpmLastState_ = 0;
  output_.prepare(srf);
  auxOutput_.prepare(srf);
  seq_.prepare(sr);
  arp_.prepare(sr);
  uint32_t seed = 0x1234567u;
  for (Part& p : parts_) p.prepare(sr, seed);
  masterGain_.setTimeConstant(0.010f, srf);
  inputGain_.setTimeConstant(0.010f, srf);
  thruGain_.setTimeConstant(0.010f, srf);
  clickDecay_ = t60Coefficient(kClickSeconds, srf);
  reapplyActive();
  for (int g = 0; g < PE_G_COUNT; ++g)
    if (!isPatternGlobal(g)) applyPerfGlobal(g, perf_[g]);
  masterGain_.snap();
  inputGain_.snap();
  thruGain_.snap();
}

// ============================================================ control thread

bool Engine::enqueue(const Command& c) noexcept {
  if (queue_.tryPush(c)) return true;
  dropped_.fetch_add(1, std::memory_order_relaxed);
  return false;
}

bool Engine::slotValid(int slot) const noexcept {
  return (slot >= 0 && slot < kMaxSamples) || (slot >= kRomSlotBase && slot < kRomSlotBase + kMaxRomWaves);
}
SampleSlot* Engine::slotPtr(int slot) noexcept {
  return slot < kMaxSamples ? &slots_[slot] : &romSlots_[slot - kRomSlotBase];
}
SampleBuffer*& Engine::stagedPtr(int slot) noexcept {
  return slot < kMaxSamples ? staged_[slot] : stagedRom_[slot - kRomSlotBase];
}

float* Engine::sampleAlloc(int slot, int frames, int channels, int sampleRate) noexcept {
  if (!slotValid(slot) || frames <= 0 || (channels != 1 && channels != 2) || sampleRate < kMinSampleRate ||
      sampleRate > kMaxSampleRate)
    return nullptr;
  const int64_t floats = static_cast<int64_t>(frames) * channels;
  if (floats > kMaxSampleFloats) return nullptr;
  SampleBuffer*& staged = stagedPtr(slot);
  freeBuffer(staged);
  staged = nullptr;
  SampleBuffer* b = new (std::nothrow) SampleBuffer();
  if (!b) return nullptr;
  b->data = new (std::nothrow) float[static_cast<size_t>(floats)];
  if (!b->data) {
    delete b;
    return nullptr;
  }
  std::memset(b->data, 0, static_cast<size_t>(floats) * sizeof(float));
  b->frames = frames;
  b->channels = channels;
  b->sampleRate = static_cast<double>(sampleRate);
  staged = b;
  return b->data;
}

int32_t Engine::sampleCommit(int slot) noexcept {
  if (!slotValid(slot)) return PE_ERR_INVALID_ARG;
  SampleBuffer*& staged = stagedPtr(slot);
  if (!staged) return PE_ERR_STATE;
  collectGarbage();
  if (outstanding_ >= kMaxOutstandingSampleBuffers) return PE_ERR_QUEUE_FULL;
  Command c;
  c.type = CommandType::SampleCommit;
  c.extra = slot;
  c.u.ptr = staged;
  if (!enqueue(c)) return PE_ERR_QUEUE_FULL;
  staged = nullptr;
  ++outstanding_;
  if (slot >= kRomSlotBase) romReady_[slot - kRomSlotBase].store(1, std::memory_order_relaxed);
  return PE_OK;
}

int32_t Engine::sampleFree(int slot) noexcept {
  if (!slotValid(slot)) return PE_ERR_INVALID_ARG;
  Command c;
  c.type = CommandType::SampleFree;
  c.extra = slot;
  if (!enqueue(c)) return PE_ERR_QUEUE_FULL;
  SampleBuffer*& staged = stagedPtr(slot);
  freeBuffer(staged);
  staged = nullptr;
  if (slot >= kRomSlotBase) romReady_[slot - kRomSlotBase].store(0, std::memory_order_relaxed);
  return PE_OK;
}

int32_t Engine::romGenerate(int first, int count) noexcept {
  const int n = std::min(dsp::romCount(), kMaxRomWaves);
  if (first < 0 || count < 0) return PE_ERR_INVALID_ARG;
  int published = 0;
  for (int i = first; i < first + count && i < n; ++i) {
    const int frames = dsp::romMaxFrames(i, static_cast<double>(sampleRate_));
    if (frames <= 0) continue;
    float* data = sampleAlloc(kRomSlotBase + i, frames, 1, sampleRate_);
    if (!data) return published > 0 ? published : PE_ERR_NO_MEMORY;
    dsp::RomWaveInfo info;
    const int written = dsp::romRender(i, data, frames, static_cast<double>(sampleRate_), &info);
    if (written <= 0) {
      freeBuffer(stagedRom_[i]);
      stagedRom_[i] = nullptr;
      continue;
    }
    stagedRom_[i]->frames = written;
    const int r = sampleCommit(kRomSlotBase + i);
    if (r != PE_OK) return published > 0 ? published : r;
    Command c;
    c.type = CommandType::SamplePoints;
    c.extra = kRomSlotBase + i;
    c.u.i.i1 = 0;
    c.u.i.i2 = 0;
    c.u.i.i3 = (info.loopStart >= 0 && info.loopStart < written) ? info.loopStart : -1;
    c.n[0] = static_cast<int8_t>(clampi(info.rootNote, 0, 127));
    if (!enqueue(c)) return published > 0 ? published : PE_ERR_QUEUE_FULL;
    ++published;
  }
  return published;
}

int32_t Engine::romState(int index) const noexcept {
  if (index < 0 || index >= kMaxRomWaves) return 0;
  return romReady_[index].load(std::memory_order_relaxed);
}

void Engine::setFxParking(bool on) noexcept {
  fxParking_ = on;
  if (!on) {
    for (int s = 0; s < kFxSlots; ++s) {
      if (fxParked_[s]) fx_[s].restart();
      fxParked_[s] = false;
      fxZeroRun_[s] = 0;
    }
  }
}

void Engine::setIdleSkip(bool on) noexcept {
  for (Part& p : parts_) p.setIdleSkip(on);
  for (dsp::MasterFx& f : fx_) f.setIdleSkip(on);
}

int32_t Engine::loadPatternBlob(const uint8_t* data, int len, int target) noexcept {
  if (target != PE_TARGET_ACTIVE && target != PE_TARGET_PENDING) return PE_ERR_INVALID_ARG;
  int idx = -1;
  for (int i = 0; i < kPatternPool; ++i) {
    if (poolOwner_[i].load(std::memory_order_acquire) == 0) {
      idx = i;
      break;
    }
  }
  if (idx < 0) return PE_ERR_QUEUE_FULL;  // both staging buffers in flight
  if (parsePatternBlob(data, len, pool_[idx]) != PE_OK) return PE_ERR_INVALID_ARG;
  poolOwner_[idx].store(1, std::memory_order_relaxed);  // published by the queue push (release)
  Command c;
  c.type = CommandType::PublishPattern;
  c.a = static_cast<int8_t>(target);
  c.extra = idx;
  if (!enqueue(c)) {
    poolOwner_[idx].store(0, std::memory_order_relaxed);
    return PE_ERR_QUEUE_FULL;
  }
  return PE_OK;
}

int32_t Engine::pollEvents(pe_out_event* out, int max) noexcept {
  if (max == 0) return 0;
  if (!out || max < 0) return PE_ERR_INVALID_ARG;
  int n = 0;
  while (n < max && outEvents_.tryPop(out[n])) ++n;
  return n;
}

int32_t Engine::collectGarbage() noexcept {
  SampleBuffer* b = nullptr;
  while (retire_.tryPop(b)) {
    freeBuffer(b);
    --outstanding_;
  }
  return PE_OK;
}

int32_t Engine::captureStart(int source, int channels, int maxFrames) noexcept {
  if ((source != PE_CAPTURE_INPUT && source != PE_CAPTURE_RESAMPLE) || (channels != 1 && channels != 2) ||
      maxFrames <= 0 || static_cast<int64_t>(maxFrames) * channels > kMaxSampleFloats)
    return PE_ERR_INVALID_ARG;
  if (captureState_.load(std::memory_order_acquire) == 1) return PE_ERR_STATE;
  // State 0/2: the audio thread holds no pointer to the old buffer.
  delete[] captureOwned_;
  captureOwned_ = nullptr;
  float* buf = new (std::nothrow) float[static_cast<size_t>(maxFrames) * static_cast<size_t>(channels)];
  if (!buf) return PE_ERR_NO_MEMORY;
  std::memset(buf, 0, static_cast<size_t>(maxFrames) * static_cast<size_t>(channels) * sizeof(float));
  Command c;
  c.type = CommandType::CaptureStart;
  c.a = static_cast<int8_t>(source);
  c.b = static_cast<int8_t>(channels);
  c.u.ptr = buf;
  c.extra = maxFrames;
  captureFrames_.store(0, std::memory_order_relaxed);
  captureState_.store(1, std::memory_order_release);
  if (!enqueue(c)) {
    captureState_.store(0, std::memory_order_release);
    delete[] buf;
    return PE_ERR_QUEUE_FULL;
  }
  captureOwned_ = buf;
  captureOwnedChannels_ = channels;
  captureOwnedMax_ = maxFrames;
  return PE_OK;
}

int32_t Engine::captureStop() noexcept {
  if (captureState_.load(std::memory_order_acquire) != 1) return PE_OK;
  Command c;
  c.type = CommandType::CaptureStop;
  return enqueue(c) ? PE_OK : PE_ERR_QUEUE_FULL;
}

int32_t Engine::captureRead(float* out, int maxFrames) noexcept {
  if (!out || maxFrames < 0) return PE_ERR_INVALID_ARG;
  if (captureState_.load(std::memory_order_acquire) != 2 || !captureOwned_) return PE_ERR_STATE;
  int n = captureFrames_.load(std::memory_order_relaxed);
  if (n > maxFrames) n = maxFrames;
  if (n > captureOwnedMax_) n = captureOwnedMax_;
  std::memcpy(out, captureOwned_, static_cast<size_t>(n) * static_cast<size_t>(captureOwnedChannels_) * sizeof(float));
  return n;
}

// ============================================================ audio thread

void Engine::drainCommands() noexcept {
  Command c;
  sink_.frame = frameCounter_;
  sink_.tick = seq_.currentTick();
  updatePerfClock();
  // Bounded: commands pushed while we drain are picked up next block.
  for (std::size_t i = 0; i < kCommandQueueCapacity && queue_.tryPop(c); ++i) apply(c);
}

float Engine::globalValue(int id) const noexcept { return isPatternGlobal(id) ? active_.global[id] : perf_[id]; }

void Engine::applyPatternGlobal(int id) noexcept {
  const float v = active_.global[id];
  switch (id) {
    case PE_G_BPM:
    case PE_G_BEAT:
      seq_.updateTempo();
      arp_.setTempo(seq_.samplesPerQuarter());
      if (id == PE_G_BPM) {
        for (Part& p : parts_) p.setTempo(v);
        for (dsp::MasterFx& f : fx_) f.setTempo(v);
      }
      break;
    case PE_G_PATTERN_LEVEL: masterGain_.setTarget(perf_[PE_G_MASTER_LEVEL] * v); break;
    case PE_G_LENGTH:
    case PE_G_LAST_STEP: active_.updatePlayed(); break;
    case PE_G_FX_SLOT_COUNT:
      for (Part& p : parts_) p.setFxSlotCount(static_cast<int>(v));
      break;
    default: break;  // swing, groove, fx type/chain (alias -> inputs), arp scale: read when needed
  }
}

void Engine::applyPerfGlobal(int id, float old) noexcept {
  const float v = perf_[id];
  switch (id) {
    case PE_G_MASTER_LEVEL: masterGain_.setTarget(v * active_.global[PE_G_PATTERN_LEVEL]); break;
    case PE_G_INPUT_GAIN: inputGain_.setTarget(v); break;
    case PE_G_AUDIO_IN_THRU: thruGain_.setTarget(v); break;
    case PE_G_ARP_ON:
      if (old >= 0.5f && v < 0.5f) arp_.handOver(parts_);
      break;
    case PE_G_ARP_TYPE: arp_.setType(static_cast<int>(v)); break;
    case PE_G_ARP_RATE: arp_.setRate(v); break;
    case PE_G_ARP_GATE: arp_.setGate(v); break;
    case PE_G_TRANSPOSE:
    case PE_G_MASTER_TUNE:
      for (Part& p : parts_) p.setGlobalTune(perf_[PE_G_TRANSPOSE], perf_[PE_G_MASTER_TUNE]);
      break;
    case PE_G_TUBE_ON: tube_.setOn(v >= 0.5f); break;
    case PE_G_FILL: seq_.setFill(v >= 0.5f); break;
    case PE_G_TUBE_GAIN: tube_.setGain(v); break;
    default: break;  // MFX on/x/y, metronome: read per block
  }
}

void Engine::reapplyActive() noexcept {
  active_.updatePlayed();
  for (int p = 0; p < kNumParts; ++p) parts_[p].applyAll(active_.part[p]);
  for (int g = 0; g < PE_G_COUNT; ++g)
    if (isPatternGlobal(g)) applyPatternGlobal(g);
}

void Engine::commit() noexcept {
  active_ = *pending_;
  // Slot 0 P1/P2 are performance values (v2 MFX X/Y); a buffer that set them
  // explicitly hands them over on commit.
  if (active_.fx[0].p12Set) {
    perf_[PE_G_MFX_X] = active_.fx[0].p1;
    perf_[PE_G_MFX_Y] = active_.fx[0].p2;
  }
  reapplyActive();
  commitPending_ = false;
}

void Engine::resetEventCursor(bool afterCurrent) noexcept {
  eventCursor_ = 0;
  if (!afterCurrent || !seq_.playing()) return;
  const int tick = seq_.currentTick();
  while (eventCursor_ < active_.eventCount && active_.events[eventCursor_].tick <= tick) ++eventCursor_;
}

void Engine::updatePerfClock() noexcept {
  PerfClock c;
  c.playing = seq_.playing();
  c.beatPos = beatPos_;
  c.samplesPerQuarter = seq_.samplesPerQuarter();
  c.samplesPerStep = seq_.samplesPerStep();
  c.rollType = static_cast<int>(active_.global[PE_G_ROLL_TYPE]);
  c.scaleMask = static_cast<int>(active_.global[PE_G_ARP_SCALE_MASK]);
  c.span = static_cast<int>(active_.global[PE_G_ARP_SPAN]);
  perf3_.setClock(c);
}

void Engine::setPartParamLive(int part, int id, float v) noexcept {
  v = clampPartParam(id, v);
  active_.part[part][id] = v;
  if (part < kNumParts) parts_[part].setParam(id, v);
}

void Engine::setGlobalLive(int id, float v) noexcept {
  v = clampGlobalParam(id, v);
  if (isPatternGlobal(id)) {
    active_.setGlobal(id, v);
    applyPatternGlobal(id);
  } else {
    const float old = perf_[id];
    perf_[id] = v;
    applyPerfGlobal(id, old);
  }
}

void Engine::setFxParamLive(int slot, int param, float v) noexcept {
  if (slot < 0 || slot >= kFxSlots) return;
  switch (param) {
    case PE_FX_TYPE:
      if (slot == 0) {
        setGlobalLive(PE_G_MFX_TYPE, v);
      } else {
        active_.fx[slot].type = clampGlobalParam(PE_G_MFX_TYPE, v);
      }
      break;
    case PE_FX_P1:
    case PE_FX_P2: {
      const float c = clampf(v, 0.0f, 1.0f);
      if (slot == 0) {
        perf_[param == PE_FX_P1 ? PE_G_MFX_X : PE_G_MFX_Y] = c;
      } else {
        (param == PE_FX_P1 ? active_.fx[slot].p1 : active_.fx[slot].p2) = c;
      }
      break;
    }
    case PE_FX_ON:
      if (slot == 0) {
        perf_[PE_G_MFX_ON] = v >= 0.5f ? 1.0f : 0.0f;
      } else {
        fxOn_[slot] = v >= 0.5f ? 1.0f : 0.0f;
      }
      break;
    case PE_FX_INPUT: {
      const int in = fxInputValue(slot, v);
      if (in >= -1) active_.fx[slot].input = static_cast<int8_t>(in);
      break;
    }
    default: break;
  }
}

void Engine::applyTimedEvent(const TimedEvent& ev) noexcept {
  const int p = ev.part;
  switch (ev.type) {
    case PE_EV_NOTE_ON:
      if (p >= 0 && p < kNumParts && ev.param >= 0 && ev.param <= 127) {
        seq_.chokeOthers(p, parts_);
        parts_[p].noteOn(ev.param, clampf(ev.value, 0.0f, 1.0f), NoteSource::Live, false);
        triggerLog_.push(TriggerEvent{frameCounter_, static_cast<int16_t>(p), -4, ev.param, ev.value});
      }
      break;
    case PE_EV_NOTE_OFF:
      if (p >= 0 && p < kNumParts) parts_[p].noteOff(ev.param < 0 ? -1 : ev.param, NoteSource::Live);
      break;
    case PE_EV_PART_PARAM:
      if (p >= 0 && p < kNumPartSlots && ev.param >= 0 && ev.param < PE_P_COUNT) setPartParamLive(p, ev.param, ev.value);
      break;
    case PE_EV_GLOBAL_PARAM:
      if (ev.param >= 0 && ev.param < PE_G_COUNT) setGlobalLive(ev.param, ev.value);
      break;
    case PE_EV_MUTE:
      if (p >= 0 && p < kNumParts) setPartParamLive(p, PE_P_MUTE, ev.value);
      break;
    case PE_EV_RIBBON:
      if (p >= 0 && p < kNumParts) perf3_.ribbon(p, (ev.param & 1) != 0, ev.value, ev.value2, (ev.param & 2) != 0, parts_);
      break;
    case PE_EV_FX_PARAM: setFxParamLive(p, ev.param, ev.value); break;
    case PE_EV_ROLL_HOLD:
      if (p >= 0 && p < kNumParts) perf3_.rollHold(p, ev.value >= 0.5f, parts_);
      break;
    case PE_EV_PITCH_BEND:
      if (p >= 0 && p < kNumParts) parts_[p].setBend(clampf(ev.value, -12.0f, 12.0f));
      break;
    default: break;
  }
}

void Engine::apply(const Command& c) noexcept {
  switch (c.type) {
    case CommandType::SetEditTarget: editPending_ = c.a == PE_TARGET_PENDING; break;
    case CommandType::Commit:
      if (c.a == PE_COMMIT_NOW || !seq_.playing()) {
        commit();
        resetEventCursor(true);
      } else {
        commitPending_ = true;
      }
      break;
    case CommandType::PartParam: {
      const float v = clampPartParam(c.a, c.u.f.v1);
      Pattern& t = target();
      t.part[c.part][c.a] = v;
      if (&t == &active_ && c.part < kNumParts) parts_[c.part].setParam(c.a, v);
      break;
    }
    case CommandType::GlobalParam: {
      const int id = c.a;
      const float v = clampGlobalParam(id, c.u.f.v1);
      if (isPatternGlobal(id)) {
        Pattern& t = target();
        t.setGlobal(id, v);
        if (&t == &active_) applyPatternGlobal(id);
      } else {
        const float old = perf_[id];
        perf_[id] = v;
        applyPerfGlobal(id, old);
      }
      break;
    }
    case CommandType::Step: {
      StepData s;
      s.on = c.b != 0;
      for (int i = 0; i < kNotesPerStep; ++i) s.notes[i] = c.n[i];
      s.velocity = clampf(c.u.f.v1, 0.0f, 1.0f);
      s.gate = clampf(c.u.f.v2, 0.0f, PE_MAX_GATE_STEPS);
      if (s.on) decodeStepFlags(s, static_cast<uint32_t>(c.extra));
      target().steps[c.part][static_cast<uint8_t>(c.a)] = s;
      break;
    }
    case CommandType::Motion: target().setMotion(c.part, c.a, static_cast<uint8_t>(c.b), c.u.f.v1); break;
    case CommandType::ClearMotion: target().clearMotion(c.part); break;
    case CommandType::MfxMotion: target().setFxMotion(0, static_cast<uint8_t>(c.a), c.b, c.u.f.v1, c.u.f.v2); break;
    case CommandType::ClearMfxMotion: target().clearFxMotion(0); break;
    case CommandType::ClearPattern: {
      Pattern& t = target();
      t.setDefaults();
      if (&t == &active_) {
        reapplyActive();
        eventCursor_ = 0;
      }
      break;
    }
    case CommandType::Play:
      seq_.play();
      arp_.onPlay();
      beatPos_ = 0.0;
      nextClickBeat_ = 0;
      eventCursor_ = 0;
      break;
    case CommandType::Stop:
      seq_.stop(parts_);
      for (Part& p : parts_) p.releaseAll();
      arp_.releaseSounding(parts_);
      perf3_.releaseSounding(parts_);
      if (commitPending_) commit();  // nothing to wait for
      break;
    case CommandType::Pause:
      if (seq_.playing()) {
        seq_.pause(parts_);
        for (Part& p : parts_) p.releaseAll();
        arp_.releaseSounding(parts_);
        perf3_.releaseSounding(parts_);
      }
      break;
    case CommandType::Resume:
      if (seq_.paused()) {
        seq_.resume();
      } else if (!seq_.playing()) {
        seq_.play();
        arp_.onPlay();
        beatPos_ = 0.0;
        nextClickBeat_ = 0;
        eventCursor_ = 0;
      }
      break;
    case CommandType::NoteOn:
      if (perf_[PE_G_ARP_ON] >= 0.5f) {
        arp_.noteOn(c.part, c.a, c.u.f.v1, seq_.playing());
      } else {
        seq_.chokeOthers(c.part, parts_);
        parts_[c.part].noteOn(c.a, c.u.f.v1, NoteSource::Live, false);
        triggerLog_.push(TriggerEvent{frameCounter_, c.part, -1, c.a, c.u.f.v1});
      }
      break;
    case CommandType::NoteOff:
      parts_[c.part].noteOff(c.a, NoteSource::Live);
      arp_.noteOff(c.part, c.a, parts_);
      break;
    case CommandType::AllNotesOff:
      arp_.clear(-1, parts_);
      perf3_.reset(parts_);
      for (Part& p : parts_) p.releaseAll();
      break;
    case CommandType::StepJump: {
      Mask128 m;
      m.w[0] = static_cast<uint64_t>(static_cast<uint32_t>(c.u.i.i1)) |
               (static_cast<uint64_t>(static_cast<uint32_t>(c.u.i.i2)) << 32);
      seq_.setJumpMask(m);
      break;
    }
    case CommandType::StepJump128: {
      Mask128 m;
      m.w[0] = static_cast<uint64_t>(static_cast<uint32_t>(c.u.i.i1)) |
               (static_cast<uint64_t>(static_cast<uint32_t>(c.u.i.i2)) << 32);
      m.w[1] = static_cast<uint64_t>(static_cast<uint32_t>(c.u.i.i3)) |
               (static_cast<uint64_t>(static_cast<uint32_t>(c.extra)) << 32);
      seq_.setJumpMask(m);
      break;
    }
    case CommandType::SampleCommit:
    case CommandType::SampleFree: {
      SampleSlot& s = *slotPtr(c.extra);
      SampleBuffer* old = s.buffer;
      s.buffer = c.type == CommandType::SampleCommit ? static_cast<SampleBuffer*>(c.u.ptr) : nullptr;
      if (c.type == CommandType::SampleFree) s = SampleSlot{};
      if (old) {
        for (Part& p : parts_) p.killBuffer(old);
        retireBuffer(old);
      }
      if (c.extra >= kRomSlotBase) publishRomView(c.extra);
      break;
    }
    case CommandType::SamplePoints: {
      SampleSlot& s = *slotPtr(c.extra);
      s.start = c.u.i.i1;
      s.end = c.u.i.i2;
      s.loopStart = c.u.i.i3;
      s.rootNote = c.n[0];
      if (c.extra >= kRomSlotBase) publishRomView(c.extra);
      break;
    }
    case CommandType::CaptureStart:
      capBuf_ = static_cast<float*>(c.u.ptr);
      capSource_ = c.a;
      capChannels_ = c.b;
      capMax_ = c.extra;
      capPos_ = 0;
      break;
    case CommandType::CaptureStop:
      if (capBuf_) {
        capBuf_ = nullptr;
        captureFrames_.store(capPos_, std::memory_order_relaxed);
        captureState_.store(2, std::memory_order_release);
      }
      break;
    case CommandType::FxParam: {
      const int slot = c.a, param = c.b;
      const float v = c.u.f.v1;
      if (param == PE_FX_ON) {
        setFxParamLive(slot, param, v);
        break;
      }
      Pattern& t = target();
      if (param == PE_FX_INPUT) {
        const int in = fxInputValue(slot, v);
        if (in >= -1) t.fx[slot].input = static_cast<int8_t>(in);
      } else if (param == PE_FX_TYPE) {
        if (slot == 0) {
          t.global[PE_G_MFX_TYPE] = clampGlobalParam(PE_G_MFX_TYPE, v);
        } else {
          t.fx[slot].type = clampGlobalParam(PE_G_MFX_TYPE, v);
        }
      } else {
        (param == PE_FX_P1 ? t.fx[slot].p1 : t.fx[slot].p2) = clampf(v, 0.0f, 1.0f);
        if (slot == 0) t.fx[0].p12Set = true;
        if (&t == &active_ && slot == 0) perf_[param == PE_FX_P1 ? PE_G_MFX_X : PE_G_MFX_Y] = clampf(v, 0.0f, 1.0f);
      }
      break;
    }
    case CommandType::FxMotion: target().setFxMotion(c.a, c.extra, c.b, c.u.f.v1, c.u.f.v2); break;
    case CommandType::ClearFxMotion: target().clearFxMotion(c.a); break;
    case CommandType::RollHold: perf3_.rollHold(c.part, c.a != 0, parts_); break;
    case CommandType::Ribbon: perf3_.ribbon(c.part, c.a != 0, c.u.f.v1, c.u.f.v2, c.b != 0, parts_); break;
    case CommandType::PitchBend: parts_[c.part].setBend(clampf(c.u.f.v1, -12.0f, 12.0f)); break;
    case CommandType::TimedEvent: {
      TimedEvent ev;
      ev.tick = c.extra;
      ev.type = static_cast<uint8_t>(c.a);
      ev.part = c.part;
      ev.param = c.b;
      ev.value = c.u.f.v1;
      ev.value2 = c.u.f.v2;
      Pattern& t = target();
      if (!t.addEvent(ev)) {
        dropped_.fetch_add(1, std::memory_order_relaxed);
      } else if (&t == &active_ && eventCursor_ < t.eventCount) {
        // Keep the cursor behind the already-fired region.
        resetEventCursor(true);
      }
      break;
    }
    case CommandType::ClearTimedEvents: {
      Pattern& t = target();
      t.eventCount = 0;
      if (&t == &active_) eventCursor_ = 0;
      break;
    }
    case CommandType::BpmScanStart:
      bpm_.start(c.u.f.v1);
      bpmState_.store(bpm_.state(), std::memory_order_release);
      bpmLastState_ = bpm_.state();
      break;
    case CommandType::BpmScanCancel:
      bpm_.cancel();
      bpmState_.store(bpm_.state(), std::memory_order_release);
      bpmLastState_ = bpm_.state();
      break;
    case CommandType::PublishPattern: {
      const int idx = c.extra;
      if (idx < 0 || idx >= kPatternPool) break;
      Pattern* staged = &pool_[idx];
      if (c.a == PE_TARGET_PENDING) {
        // O(1): the staged buffer becomes PENDING, the old one goes back.
        Pattern* old = pending_;
        pending_ = staged;
        poolOwner_[old - pool_].store(0, std::memory_order_release);
      } else {
        // Same as PE_COMMIT_NOW from a buffer holding the blob.
        active_ = *staged;
        if (active_.fx[0].p12Set) {
          perf_[PE_G_MFX_X] = active_.fx[0].p1;
          perf_[PE_G_MFX_Y] = active_.fx[0].p2;
        }
        reapplyActive();
        resetEventCursor(true);
        poolOwner_[idx].store(0, std::memory_order_release);
      }
      break;
    }
  }
}

void Engine::publishRomView(int slot) noexcept {
  const int i = slot - kRomSlotBase;
  const SampleSlot& s = romSlots_[i];
  dsp::SampleView v;
  if (const SampleBuffer* b = s.buffer) {
    v.data = b->data;
    v.frames = b->frames;
    v.channels = b->channels;
    v.sampleRate = b->sampleRate;
    v.start = clampi(s.start, 0, b->frames);
    v.end = s.end <= v.start ? b->frames : clampi(s.end, v.start, b->frames);
    v.loopStart = (s.loopStart >= v.start && s.loopStart < v.end) ? s.loopStart : -1;
    v.rootNote = s.rootNote;
  }
  romViews_[i] = v;
}

void Engine::retireBuffer(SampleBuffer* b) noexcept {
  const int cap = static_cast<int>(sizeof(deferred_) / sizeof(deferred_[0]));
  if (deferredCount_ < cap) {
    deferred_[deferredCount_++] = Deferred{b, static_cast<int>(kRetireDelaySeconds * static_cast<float>(sampleRate_))};
  } else if (!retire_.tryPush(b)) {
    // Unreachable by construction (outstanding buffers are bounded); leak
    // rather than free on the audio thread.
  }
}

void Engine::serviceRetires(int frames) noexcept {
  for (int i = 0; i < deferredCount_;) {
    Deferred& d = deferred_[i];
    d.countdown -= frames;
    if (d.countdown > 0) {
      ++i;
      continue;
    }
    // The fade-out of voices using it is over; make sure no voice (or its
    // oscillator's copy of the SampleView) still points into the buffer.
    for (Part& p : parts_) p.dropBuffer(d.buffer);
    if (retire_.tryPush(d.buffer)) {
      deferred_[i] = deferred_[--deferredCount_];
      continue;
    }
    ++i;
  }
}

void Engine::captureFrame(float l, float r) noexcept {
  if (capChannels_ == 1) {
    capBuf_[capPos_] = 0.5f * (l + r);
  } else {
    capBuf_[2 * capPos_] = l;
    capBuf_[2 * capPos_ + 1] = r;
  }
  if (++capPos_ >= capMax_) {
    capBuf_ = nullptr;
    captureFrames_.store(capPos_, std::memory_order_relaxed);
    captureState_.store(2, std::memory_order_release);
  }
}

void Engine::prepareInput(const float* in, int n) noexcept {
  float peak = inputPeak_;
  if (!in) {
    for (int i = 0; i < n; ++i) {
      inputGain_.next();
      inL_[i] = inR_[i] = 0.0f;
    }
  } else {
    for (int i = 0; i < n; ++i) {
      const float g = inputGain_.next();
      float l = in[2 * i] * g, r = in[2 * i + 1] * g;
      if (!std::isfinite(l)) l = 0.0f;
      if (!std::isfinite(r)) r = 0.0f;
      inL_[i] = l;
      inR_[i] = r;
      const float a = std::max(std::fabs(l), std::fabs(r));
      if (a > peak) peak = a;
    }
  }
  inputPeak_ = peak;
  if (capBuf_ && capSource_ == PE_CAPTURE_INPUT)
    for (int i = 0; i < n && capBuf_; ++i) captureFrame(inL_[i], inR_[i]);
  // Auto BPM scan on the (gained) input.
  if (bpmLastState_ == dsp::BpmDetector::SCANNING) {
    for (int i = 0; i < n; ++i) mono_[i] = 0.5f * (inL_[i] + inR_[i]);
    bpm_.process(mono_, n);
    const int st = bpm_.state();
    if (st != bpmLastState_) {
      bpmLastState_ = st;
      bpmResult_.store(bpm_.result(), std::memory_order_relaxed);
      bpmConfidence_.store(bpm_.confidence(), std::memory_order_relaxed);
      bpmState_.store(st, std::memory_order_release);
      sink_.frame = frameCounter_;
      sink_.emit(PE_OUT_BPM_SCAN_DONE, 0, 0, 0.0f, -1, st == dsp::BpmDetector::DONE ? 1 : 0);
    }
  } else if (bpmLastState_ != bpm_.state()) {  // start() may finish synchronously
    bpmLastState_ = bpm_.state();
    bpmResult_.store(bpm_.result(), std::memory_order_relaxed);
    bpmConfidence_.store(bpm_.confidence(), std::memory_order_relaxed);
    bpmState_.store(bpmLastState_, std::memory_order_release);
  }
}

void Engine::updateFxControls() noexcept {
  const int step = seq_.currentStep();
  const bool playing = seq_.playing() && step >= 0;
  const float frac = seq_.stepProgress(0);
  for (int s = 0; s < kFxSlots; ++s) {
    float on, p1, p2;
    int type;
    bool motionAllowed = playing;
    if (s == 0) {
      on = perf_[PE_G_MFX_ON];
      p1 = perf_[PE_G_MFX_X];
      p2 = perf_[PE_G_MFX_Y];
      type = static_cast<int>(active_.global[PE_G_MFX_TYPE]);
      motionAllowed = motionAllowed && on < 0.5f;  // touching the pad wins (v2)
    } else {
      on = fxOn_[s];
      p1 = active_.fx[s].p1;
      p2 = active_.fx[s].p2;
      type = static_cast<int>(active_.fx[s].type);
    }
    if (motionAllowed) {
      float v;
      if (active_.fxLaneValue(s, 0, step, frac, false, &v)) on = v;
      if (active_.fxLaneValue(s, 1, step, frac, true, &v)) p1 = v;
      if (active_.fxLaneValue(s, 2, step, frac, true, &v)) p2 = v;
    }
    fxEff_[s][PE_FX_TYPE] = static_cast<float>(type);
    fxEff_[s][PE_FX_P1] = p1;
    fxEff_[s][PE_FX_P2] = p2;
    fxEff_[s][PE_FX_ON] = on;
    fxEff_[s][PE_FX_INPUT] = static_cast<float>(active_.fx[s].input);
    dsp::MasterFx& f = fx_[s];
    if (type != fxTypeApplied_[s]) {
      f.setType(type);
      fxTypeApplied_[s] = type;
    }
    const bool onB = on >= 0.5f;
    if (onB != fxOnApplied_[s]) {
      f.setOn(onB);
      fxOnApplied_[s] = onB;
    }
    if (p1 != fxP1Applied_[s] || p2 != fxP2Applied_[s]) {
      f.setXY(p1, p2);
      fxP1Applied_[s] = p1;
      fxP2Applied_[s] = p2;
    }
  }
}

int Engine::framesUntilTimedEvent(int maxFrames) const noexcept {
  if (!seq_.playing() || seq_.jumping() || eventCursor_ >= active_.eventCount) return maxFrames;
  // A loop restart due now resets the cursor in handleDueEvents.
  int cursor = eventCursor_;
  if (seq_.onsetDue() && seq_.onsetStartsLoop() && !loopCursorReset_) cursor = 0;
  const TimedEvent& ev = active_.events[cursor];
  const int tps = seq_.ticksPerStep();
  if (ev.tick >= active_.playedCount * tps) return maxFrames;
  const double target = static_cast<double>(ev.tick) / static_cast<double>(tps);
  const double frames = (target - seq_.gridSteps()) * seq_.samplesPerStep();
  if (frames <= 1e-6) return 0;
  const double f = std::ceil(frames - 1e-6);
  return f >= static_cast<double>(maxFrames) ? maxFrames : static_cast<int>(f);
}

void Engine::fireTimedEvents() noexcept {
  if (!seq_.playing() || seq_.jumping()) return;
  const int tps = seq_.ticksPerStep();
  for (int guard = 0; guard < kMaxTimedEvents && eventCursor_ < active_.eventCount; ++guard) {
    const TimedEvent& ev = active_.events[eventCursor_];
    if (ev.tick >= active_.playedCount * tps) break;
    const double frames = (static_cast<double>(ev.tick) / tps - seq_.gridSteps()) * seq_.samplesPerStep();
    if (frames > 1e-6) break;
    ++eventCursor_;
    const TimedEvent copy = ev;  // applying may modify the buffer (never the event list)
    applyTimedEvent(copy);
  }
}

void Engine::handleDueEvents() noexcept {
  sink_.frame = frameCounter_;
  if (commitPending_ && seq_.loopStartDue()) {
    // Sample-accurate: the new pattern is active for the first step of the loop.
    commit();
    seq_.forceLoopStart();
  }
  sink_.tick = seq_.currentTick();
  seq_.processGateOffs(parts_);
  if (seq_.onsetDue() && seq_.onsetStartsLoop() && !loopCursorReset_) {
    eventCursor_ = 0;
    loopCursorReset_ = true;
  }
  updatePerfClock();
  fireTimedEvents();
  if (seq_.onsetDue()) {
    seq_.processOnset(parts_, triggerLog_);
    loopCursorReset_ = false;
  }
  sink_.tick = seq_.currentTick();
  seq_.processSubEvents(parts_, triggerLog_);
  arp_.processDueEvents(parts_, triggerLog_, frameCounter_);
  perf3_.processDueEvents(parts_, triggerLog_);
}

void Engine::process(const float* in, float* out, float* out4, int frames) noexcept {
  ScopedFlushDenormals noDenormals;
  drainCommands();

  int done = 0;
  int events = 0;
  while (done < frames) {
    const int chunk = std::min(kMaxBlock, frames - done);
    prepareInput(in ? in + 2 * done : nullptr, chunk);
    int pos = 0;
    while (pos < chunk) {
      int n = chunk - pos;
      int until = std::min(seq_.framesUntilNextEvent(n), arp_.framesUntilNextEvent(n));
      until = std::min(until, perf3_.framesUntilNextEvent(n));
      until = std::min(until, framesUntilTimedEvent(n));
      if (until == 0 && events < kMaxEventsPerCall) {
        handleDueEvents();
        ++events;
        continue;
      }
      if (until > 0) n = until;
      renderSegment(out4 ? nullptr : out + 2 * (done + pos), out4 ? out4 + 4 * (done + pos) : nullptr, pos, n);
      seq_.advance(n);
      arp_.advance(n);
      perf3_.advance(n);
      if (seq_.playing()) beatPos_ += static_cast<double>(n) / seq_.samplesPerQuarter();
      frameCounter_ += n;
      pos += n;
    }
    done += chunk;
  }
  if (capBuf_) captureFrames_.store(capPos_, std::memory_order_relaxed);
  serviceRetires(frames);  // after rendering: the fades of affected voices have run
  updateReadouts(frames);
}

void Engine::renderSegment(float* out, float* out4, int inOffset, int n) noexcept {
  const int fxCount = clampi(static_cast<int>(active_.global[PE_G_FX_SLOT_COUNT]), 1, kFxSlots);
  for (int i = 0; i < n; ++i) dryL_[i] = dryR_[i] = auxL_[i] = auxR_[i] = 0.0f;
  // Only existing slots' buses are written by parts (Part skips slots >= count).
  for (int s = 0; s < fxCount; ++s) {
    std::memset(sendL_[s], 0, sizeof(float) * static_cast<size_t>(n));
    std::memset(sendR_[s], 0, sizeof(float) * static_cast<size_t>(n));
  }

  const bool playing = seq_.playing();
  const double spq = seq_.samplesPerQuarter();
  PartContext ctx;
  ctx.playing = playing;
  ctx.step = playing ? std::max(0, seq_.currentStep()) : 0;
  ctx.bpm = active_.global[PE_G_BPM];
  ctx.samplesPerStep = seq_.samplesPerStep();
  for (int s = 0; s < n; s += kControlBlock) {
    const int m = std::min(kControlBlock, n - s);
    ctx.stepFrac = seq_.stepProgress(s);
    ctx.beatPos = beatPos_ + static_cast<double>(s) / spq;
    ctx.inL = inL_ + inOffset + s;
    ctx.inR = inR_ + inOffset + s;
    MixBus bus{dryL_ + s, dryR_ + s, {}, {}, auxL_ + s, auxR_ + s};
    for (int j = 0; j < kFxSlots; ++j) {
      bus.sendL[j] = sendL_[j] + s;
      bus.sendR[j] = sendR_[j] + s;
    }
    for (int pi = 0; pi < kNumParts; ++pi) {
      if (playing) ctx.step = seq_.partStep(pi);  // polymeter parts: their own position
      parts_[pi].render(m, ctx, bus);
    }
  }

  // ---- FX slots: routing graph in index order (inputs are lower slots only)
  updateFxControls();
  processFxSlots(n);
  // ---- tube stage (identity when off)
  tube_.process(dryL_, dryR_, n);

  // Metronome: quarter-note clicks on the transport grid (accent on beat 1).
  int clickAt = -1;
  if (playing) {
    if (static_cast<double>(nextClickBeat_) < beatPos_ - 1e-9)
      nextClickBeat_ = static_cast<int64_t>(std::ceil(beatPos_ - 1e-9));
    const double until = (static_cast<double>(nextClickBeat_) - beatPos_) * spq;
    if (until < static_cast<double>(n)) {
      clickAt = std::max(0, static_cast<int>(std::ceil(until - 1e-6)));
      if (clickAt >= n) clickAt = -1;
    }
  }
  const int metronome = static_cast<int>(perf_[PE_G_METRONOME]);
  const float clickLevel = perf_[PE_G_METRONOME_LEVEL] * 0.5f;

  float peak = masterPeak_;
  for (int i = 0; i < n; ++i) {
    const float g = masterGain_.next();
    const float t = thruGain_.next();
    float l = dryL_[i] * g + inL_[inOffset + i] * t;
    float r = dryR_[i] * g + inR_[inOffset + i] * t;
    float al = auxL_[i] * g, ar = auxR_[i] * g;
    if (!out4) {  // stereo: aux mixed into main before the limiter
      if (al != 0.0f || ar != 0.0f) {
        l += al;
        r += ar;
      }
    }
    output_.process(l, r);
    if (out4) auxOutput_.process(al, ar);
    if (capBuf_ && capSource_ == PE_CAPTURE_RESAMPLE) captureFrame(l, r);
    if (i == clickAt) {
      const bool accent = (nextClickBeat_ & 3) == 0;
      ++nextClickBeat_;
      if (metronome > 0) {
        clickLeft_ = static_cast<int>(kClickSeconds * static_cast<float>(sampleRate_));
        clickPhase_ = 0.0f;
        clickInc_ = (accent ? 2000.0f : 1200.0f) / static_cast<float>(sampleRate_);
        clickEnv_ = accent ? 1.0f : 0.7f;
      }
    }
    if (clickLeft_ > 0) {
      --clickLeft_;
      const float c = std::sin(kTwoPi * clickPhase_) * clickEnv_ * clickLevel;
      clickPhase_ += clickInc_;
      if (clickPhase_ >= 1.0f) clickPhase_ -= 1.0f;
      clickEnv_ *= clickDecay_;
      if (out4 && metronome == 2) {
        al = clampf(al + c, -1.0f, 1.0f);
        ar = clampf(ar + c, -1.0f, 1.0f);
      } else {
        l = clampf(l + c, -1.0f, 1.0f);
        r = clampf(r + c, -1.0f, 1.0f);
      }
    }
    if (out4) {
      out4[4 * i] = l;
      out4[4 * i + 1] = r;
      out4[4 * i + 2] = al;
      out4[4 * i + 3] = ar;
    } else {
      out[2 * i] = l;
      out[2 * i + 1] = r;
    }
    const float a = std::max(std::fabs(l), std::fabs(r));
    if (a > peak) peak = a;
  }
  masterPeak_ = peak;
}

namespace {
/// Index of the first frame where l or r is non-zero; n if the block is silent.
inline int firstNonSilent(const float* l, const float* r, int n) noexcept {
  for (int i = 0; i < n; ++i)
    if (l[i] != 0.0f || r[i] != 0.0f) return i;
  return n;
}
}  // namespace

// Processes the existing FX slots 0..count-1 in index order and mixes their
// returns into the main bus (dryL_/dryR_). Slot s takes its own send bus plus,
// with input k >= 0 (k < s by construction), slot k's processed output of this
// block; a slot that is some existing slot's input is not summed into the mix.
// No allocation: fixed-size flags on the stack.
//
// Idle parking: a slot no part routes to (directly or via its chain) whose input
// and output were exactly silent for fxParkFrames_ is not processed (its bus
// stays zero) until it is routed again or a non-silent input frame arrives; it restarts exactly there (MasterFx::restart: modulator state
// is a function of the parameters only, not of how long it was parked).
//
// Mix order is bit-compatible with the v3 three-slot code: slot 0 is added
// (and subtracted again when consumed), then the unconsumed slots 1.. in order.
void Engine::processFxSlots(int n) noexcept {
  const int count = clampi(static_cast<int>(active_.global[PE_G_FX_SLOT_COUNT]), 1, kFxSlots);
  bool consumed[kFxSlots] = {};
  // Structural feeders: only slots no part routes to may park (a routed slot
  // keeps running through silence exactly like v3, so existing projects
  // render bit-identically).
  uint32_t fed = 0;
  if (fxParking_)
    for (const Part& p : parts_) fed |= p.fxFeedMask();
  for (int s = 1; s < count; ++s) {
    const int k = active_.fx[s].input;
    if (k >= 0 && k < s) consumed[k] = true;
  }
  for (int s = 0; s < count; ++s) {
    float* L = sendL_[s];
    float* R = sendR_[s];
    const int k = s > 0 ? active_.fx[s].input : -1;
    const int up = (k >= 0 && k < s) ? k : -1;
    const float* uL = up >= 0 ? sendL_[up] : nullptr;
    const float* uR = up >= 0 ? sendR_[up] : nullptr;
    dsp::MasterFx& f = fx_[s];
    int first = n;
    if (fxParking_) {
      first = firstNonSilent(L, R, n);
      if (up >= 0 && !fxSilentOut_[up]) first = std::min(first, firstNonSilent(uL, uR, first));
    }
    if (up >= 0 && ((fed >> up) & 1u)) fed |= 1u << s;  // fed through the chain
    const bool unfed = ((fed >> s) & 1u) == 0;
    const bool inSilent = first >= n;
    if (fxParked_[s]) {
      if (inSilent && unfed) {  // bus is all zero = parked output
        fxSilentOut_[s] = true;
        continue;
      }
      fxParked_[s] = false;
      fxZeroRun_[s] = 0;
      f.restart();
      if (first < n) {
        if (up >= 0) f.setChainInput(uL + first, uR + first);
        f.process(L + first, R + first, n - first);  // frames before `first` stay silent
      }
    } else {
      if (up >= 0) f.setChainInput(uL, uR);
      f.process(L, R, n);
    }
    fxRunAccum_ |= 1u << s;
    if (!fxParking_) continue;
    const bool outSilent = firstNonSilent(L, R, n) >= n;
    fxSilentOut_[s] = outSilent;
    if (unfed && inSilent && outSilent && f.parkable()) {
      fxZeroRun_[s] += n;
      if (fxZeroRun_[s] >= fxParkFrames_) fxParked_[s] = true;
    } else {
      fxZeroRun_[s] = 0;
    }
  }
  // Main bus = dry + FX returns (legacy order for slot 0).
  {
    const float* s0L = sendL_[0];
    const float* s0R = sendR_[0];
    for (int i = 0; i < n; ++i) {
      float l = dryL_[i] + s0L[i], r = dryR_[i] + s0R[i];
      if (consumed[0]) {
        l -= s0L[i];
        r -= s0R[i];
      }
      dryL_[i] = l;
      dryR_[i] = r;
    }
  }
  for (int s = 1; s < count; ++s) {
    if (consumed[s] || (fxParking_ && fxSilentOut_[s])) continue;
    const float* sl = sendL_[s];
    const float* sr = sendR_[s];
    for (int i = 0; i < n; ++i) {
      dryL_[i] += sl[i];
      dryR_[i] += sr[i];
    }
  }
}

void Engine::updateReadouts(int frames) noexcept {
  const float fall =
      std::exp(-static_cast<float>(frames) / (kMeterFallSeconds * static_cast<float>(sampleRate_)));
  for (int i = 0; i < kNumParts; ++i) {
    const float pk = std::min(parts_[i].takePeak(), 1.0f);
    partMeter_[i] = std::max(pk, partMeter_[i] * fall);
    if (partMeter_[i] < 1.0e-5f) partMeter_[i] = 0.0f;
    partLevel_[i].store(partMeter_[i], std::memory_order_relaxed);
    for (int id = 0; id < PE_P_COUNT; ++id)
      if (isMotionParam(id)) liveParam_[i][id].store(parts_[i].liveValue(id), std::memory_order_relaxed);
  }
  for (int g = 0; g < 2; ++g) {
    const float base = active_.part[kAccentDrum + g][PE_P_LEVEL];
    const float lvl = seq_.playing() || seq_.paused() ? seq_.accentLevel(g + 1) : base;
    liveParam_[kAccentDrum + g][PE_P_LEVEL].store(lvl, std::memory_order_relaxed);
  }
  for (int s = 0; s < kFxSlots; ++s)
    for (int id = 0; id <= PE_FX_INPUT; ++id) liveFx_[s][id].store(fxEff_[s][id], std::memory_order_relaxed);
  fxRunningMask_.store(static_cast<int32_t>(fxRunAccum_), std::memory_order_relaxed);
  fxRunAccum_ = 0;
  masterMeter_ = std::max(masterPeak_, masterMeter_ * fall);
  if (masterMeter_ < 1.0e-5f) masterMeter_ = 0.0f;
  masterPeak_ = 0.0f;
  masterLevel_.store(masterMeter_, std::memory_order_relaxed);
  inputMeter_ = std::max(std::min(inputPeak_, 1.0f), inputMeter_ * fall);
  if (inputMeter_ < 1.0e-5f) inputMeter_ = 0.0f;
  inputPeak_ = 0.0f;
  inputLevel_.store(inputMeter_, std::memory_order_relaxed);
  for (int g = 0; g < PE_G_COUNT; ++g) liveGlobal_[g].store(globalValue(g), std::memory_order_relaxed);
  liveGlobal_[PE_G_MFX_ON].store(fxEff_[0][PE_FX_ON], std::memory_order_relaxed);
  liveGlobal_[PE_G_MFX_X].store(fxEff_[0][PE_FX_P1], std::memory_order_relaxed);
  liveGlobal_[PE_G_MFX_Y].store(fxEff_[0][PE_FX_P2], std::memory_order_relaxed);
  currentStep_.store(seq_.currentStep(), std::memory_order_relaxed);
  currentTick_.store(seq_.currentTick(), std::memory_order_relaxed);
  loopCount_.store(seq_.loopCount(), std::memory_order_relaxed);
  pendingState_.store(commitPending_ ? 1 : 0, std::memory_order_relaxed);
  framesRendered_.store(frameCounter_, std::memory_order_relaxed);
}

}  // namespace pulse
