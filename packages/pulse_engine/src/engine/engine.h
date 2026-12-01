// engine.h — the audio engine core: command intake, pattern double buffer,
// sequencer, arpeggiator, 16 parts, master FX, metronome, audio input,
// sampling/resampling and the output stage. Device-independent (miniaudio
// glue lives in pulse_engine.cpp), so it can be rendered offline and tested.
//
// Threading:
//   * enqueue(), sample*/capture*/collectGarbage(): control (producer) thread.
//   * process(): audio thread only (or the pe_render caller). Never allocates,
//     locks, logs, frees or makes syscalls.
//   * prepare(): control thread while process() is not running.
//   * readouts: atomics, any thread.
#pragma once

#include <atomic>
#include <cstdint>

#include "arp.h"
#include "commands.h"
#include "constants.h"
#include "dsp/dsp_api.h"
#include "events.h"
#include "output_stage.h"
#include "part.h"
#include "pattern.h"
#include "perform.h"
#include "samples.h"
#include "sequencer.h"
#include "spsc_queue.h"

namespace pulse {

class Engine {
 public:
  Engine();
  ~Engine();
  Engine(const Engine&) = delete;
  Engine& operator=(const Engine&) = delete;

  /// (Re)prepares all DSP for `sampleRate`; patterns, parameters, samples and
  /// transport are preserved. Must not run concurrently with process().
  void prepare(int sampleRate);
  int sampleRate() const noexcept { return sampleRate_; }

  // ---- control thread ----
  /// Returns false (and counts a drop) when the command queue is full.
  bool enqueue(const Command& c) noexcept;
  float* sampleAlloc(int slot, int frames, int channels, int sampleRate) noexcept;
  int32_t sampleCommit(int slot) noexcept;
  int32_t sampleFree(int slot) noexcept;
  int32_t collectGarbage() noexcept;
  int32_t captureStart(int source, int channels, int maxFrames) noexcept;
  int32_t captureStop() noexcept;
  int32_t captureRead(float* out, int maxFrames) noexcept;
  int32_t pollEvents(pe_out_event* out, int max) noexcept;
  /// Renders ROM waves [first, first+count) and publishes them (allocates).
  int32_t romGenerate(int first, int count) noexcept;
  int32_t romState(int index) const noexcept;
  /// Pattern blob (wire v1): parse + validate into a free staging pattern and
  /// enqueue its publication. PE_OK / PE_ERR_INVALID_ARG / PE_ERR_QUEUE_FULL.
  int32_t loadPatternBlob(const uint8_t* data, int len, int target) noexcept;

  // ---- audio thread ----
  /// in may be nullptr (silence). Both interleaved stereo.
  void process(const float* in, float* out, int frames) noexcept { process(in, out, nullptr, frames); }
  /// aux4 != nullptr: writes 4 interleaved channels (main L/R, aux L/R) to
  /// aux4 and ignores out; otherwise the aux bus is mixed into out (stereo).
  void process(const float* in, float* out, float* out4, int frames) noexcept;

  // ---- readouts (any thread) ----
  int currentStep() const noexcept { return currentStep_.load(std::memory_order_relaxed); }
  int loopCount() const noexcept { return loopCount_.load(std::memory_order_relaxed); }
  int pendingState() const noexcept { return pendingState_.load(std::memory_order_relaxed); }
  float partLevel(int p) const noexcept { return partLevel_[p].load(std::memory_order_relaxed); }
  float masterLevel() const noexcept { return masterLevel_.load(std::memory_order_relaxed); }
  float inputLevel() const noexcept { return inputLevel_.load(std::memory_order_relaxed); }
  float liveParam(int p, int id) const noexcept { return liveParam_[p][id].load(std::memory_order_relaxed); }
  float liveFx(int slot, int id) const noexcept { return liveFx_[slot][id].load(std::memory_order_relaxed); }
  int currentTick() const noexcept { return currentTick_.load(std::memory_order_relaxed); }
  int32_t droppedEvents() const noexcept { return droppedEvents_.load(std::memory_order_relaxed); }
  int bpmState() const noexcept { return bpmState_.load(std::memory_order_acquire); }
  float bpmResult() const noexcept { return bpmResult_.load(std::memory_order_relaxed); }
  float bpmConfidence() const noexcept { return bpmConfidence_.load(std::memory_order_relaxed); }
  float liveGlobal(int id) const noexcept { return liveGlobal_[id].load(std::memory_order_relaxed); }
  int captureFrames() const noexcept { return captureFrames_.load(std::memory_order_relaxed); }
  int captureState() const noexcept { return captureState_.load(std::memory_order_acquire); }
  int64_t framesRendered() const noexcept { return framesRendered_.load(std::memory_order_relaxed); }
  int32_t droppedCommands() const noexcept { return dropped_.load(std::memory_order_relaxed); }

  /// Transport state as last commanded by the control thread (pe_is_playing
  /// reflects pe_play/pe_stop immediately, before the next audio block).
  std::atomic<int32_t> transportRequested{0};  // 0 stopped, 1 playing, 2 paused

  // ---- test hooks (call only while process() is not running) ----
  TriggerLog& triggerLog() noexcept { return triggerLog_; }
  const Part& part(int i) const noexcept { return parts_[i]; }
  const Sequencer& sequencer() const noexcept { return seq_; }
  const Pattern& activePattern() const noexcept { return active_; }
  const Pattern& pendingPattern() const noexcept { return *pending_; }
  /// Test hook: disables the idle skips (muted-part output, idle FX slots) to
  /// verify render identity. Call only while process() is not running.
  void setIdleSkip(bool on) noexcept;
  int64_t fxSkippedBlocks(int slot) const noexcept { return fx_[slot].skippedBlocks(); }
  /// Test/bench hook: idle-slot parking on (default) / off (off = every
  /// existing slot is processed every block, the pre-parking behaviour).
  void setFxParking(bool on) noexcept;
  bool fxParked(int slot) const noexcept { return fxParked_[slot]; }
  int32_t fxRunningMask() const noexcept { return fxRunningMask_.load(std::memory_order_relaxed); }
  int outstandingSampleBuffers() const noexcept { return outstanding_; }

 private:
  void drainCommands() noexcept;
  void apply(const Command& c) noexcept;
  Pattern& target() noexcept { return editPending_ ? *pending_ : active_; }
  void applyPatternGlobal(int id) noexcept;
  void applyPerfGlobal(int id, float old) noexcept;
  void reapplyActive() noexcept;
  void commit() noexcept;
  void handleDueEvents() noexcept;
  void prepareInput(const float* in, int n) noexcept;
  void renderSegment(float* out, float* out4, int inOffset, int n) noexcept;
  void updateFxControls() noexcept;
  void processFxSlots(int n) noexcept;
  void fireTimedEvents() noexcept;
  void applyTimedEvent(const TimedEvent& ev) noexcept;
  int framesUntilTimedEvent(int maxFrames) const noexcept;
  void resetEventCursor(bool afterCurrent) noexcept;
  void setPartParamLive(int part, int id, float v) noexcept;
  void setGlobalLive(int id, float v) noexcept;
  void setFxParamLive(int slot, int param, float v) noexcept;
  void updatePerfClock() noexcept;
  bool slotValid(int slot) const noexcept;
  SampleSlot* slotPtr(int slot) noexcept;
  SampleBuffer*& stagedPtr(int slot) noexcept;
  void publishRomView(int slot) noexcept;
  void captureFrame(float l, float r) noexcept;
  void retireBuffer(SampleBuffer* b) noexcept;
  void serviceRetires(int frames) noexcept;
  void updateReadouts(int frames) noexcept;
  float globalValue(int id) const noexcept;
  static void freeBuffer(SampleBuffer* b) noexcept;

  // ---- control-thread state ----
  SpscQueue<Command, kCommandQueueCapacity> queue_;
  std::atomic<int32_t> dropped_{0};
  SpscQueue<SampleBuffer*, kRetireQueueCapacity> retire_;
  SampleBuffer* staged_[kMaxSamples] = {};
  SampleBuffer* stagedRom_[kMaxRomWaves] = {};
  std::atomic<uint8_t> romReady_[kMaxRomWaves];
  OutQueue outEvents_;
  std::atomic<int32_t> droppedEvents_{0};
  int outstanding_ = 0;           // buffers handed to the audio thread, not yet freed
  float* captureOwned_ = nullptr; // capture buffer (owned by the control thread)
  int captureOwnedChannels_ = 1;
  int captureOwnedMax_ = 0;

  // ---- audio-thread state ----
  int sampleRate_ = kDefaultSampleRate;
  Pattern active_;
  // PENDING buffer + blob staging buffers (wire v1). poolOwner_[i]: 0 = free
  // (control thread may parse into it), 1 = audio side (pending or in flight).
  static constexpr int kPatternPool = 3;
  Pattern pool_[kPatternPool];
  Pattern* pending_ = &pool_[0];
  std::atomic<uint8_t> poolOwner_[kPatternPool];
  bool editPending_ = false;
  bool commitPending_ = false;
  float perf_[PE_G_COUNT] = {};   // performance-scoped globals (live values)
  Part parts_[kNumParts];
  Sequencer seq_;
  Arp arp_;
  Performer perf3_;
  OutSink sink_;
  dsp::MasterFx fx_[kFxSlots];
  dsp::TubeStage tube_;
  dsp::BpmDetector bpm_;
  OutputStage output_, auxOutput_;
  int eventCursor_ = 0;
  bool loopCursorReset_ = false;
  float fxOn_[kFxSlots] = {};      // live ON (slot 0 = perf_[PE_G_MFX_ON]); ctor: slots 1.. = 1
  bool fxOnApplied_[kFxSlots] = {};
  float fxP1Applied_[kFxSlots] = {}, fxP2Applied_[kFxSlots] = {};  // ctor/prepare: -1
  int fxTypeApplied_[kFxSlots] = {};                               // ctor/prepare: -1
  float fxEff_[kFxSlots][5] = {};  // pe_fx_param 0..PE_FX_INPUT
  // idle parking (dynamic FX slots)
  bool fxParking_ = true;
  bool fxParked_[kFxSlots] = {};
  int64_t fxZeroRun_[kFxSlots] = {};
  int64_t fxParkFrames_ = 153600;  // 3.2 s (prepare)
  uint32_t fxRunAccum_ = 0;        // slots processed during this process() call
  bool fxSilentOut_[kFxSlots] = {};
  int bpmLastState_ = 0;
  TriggerLog triggerLog_;
  SampleSlot slots_[kMaxSamples];
  SampleSlot romSlots_[kMaxRomWaves];
  dsp::SampleView romViews_[kMaxRomWaves];
  struct Deferred {
    SampleBuffer* buffer;
    int countdown;
  };
  Deferred deferred_[kMaxOutstandingSampleBuffers + kMaxSamples + kMaxRomWaves] = {};
  int deferredCount_ = 0;

  Smoothed masterGain_, inputGain_, thruGain_;
  double beatPos_ = 0.0;          // transport position in quarter notes
  int64_t nextClickBeat_ = 0;
  int clickLeft_ = 0;
  float clickPhase_ = 0.0f, clickInc_ = 0.0f, clickEnv_ = 0.0f, clickDecay_ = 0.999f;

  // capture (audio side)
  float* capBuf_ = nullptr;
  int capMax_ = 0, capChannels_ = 1, capSource_ = 0, capPos_ = 0;

  float inL_[kMaxBlock] = {}, inR_[kMaxBlock] = {};
  float dryL_[kMaxBlock] = {}, dryR_[kMaxBlock] = {};
  float sendL_[kFxSlots][kMaxBlock] = {}, sendR_[kFxSlots][kMaxBlock] = {};
  float auxL_[kMaxBlock] = {}, auxR_[kMaxBlock] = {};
  float mono_[kMaxBlock] = {};

  int64_t frameCounter_ = 0;
  float partMeter_[kNumParts] = {};
  float masterMeter_ = 0.0f, masterPeak_ = 0.0f;
  float inputMeter_ = 0.0f, inputPeak_ = 0.0f;

  std::atomic<int32_t> currentStep_{-1};
  std::atomic<int32_t> loopCount_{0};
  std::atomic<int32_t> pendingState_{0};
  std::atomic<float> partLevel_[kNumParts];
  std::atomic<float> masterLevel_{0.0f};
  std::atomic<float> inputLevel_{0.0f};
  std::atomic<float> liveParam_[kNumPartSlots][PE_P_COUNT];
  std::atomic<float> liveFx_[kFxSlots][5];
  std::atomic<int32_t> fxRunningMask_{0};
  std::atomic<int32_t> currentTick_{-1};
  std::atomic<int32_t> bpmState_{0};
  std::atomic<float> bpmResult_{0.0f};
  std::atomic<float> bpmConfidence_{0.0f};
  std::atomic<float> liveGlobal_[PE_G_COUNT];
  std::atomic<int32_t> captureFrames_{0};
  std::atomic<int32_t> captureState_{0};
  std::atomic<int64_t> framesRendered_{0};
};

}  // namespace pulse
