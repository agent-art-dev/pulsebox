// part.h — one of the 16 instrument parts.
//
//   per voice (up to PE_MAX_POLY sounding + 2 fading spares):
//     dsp::Oscillator -> dsp::Filter (cutoff + EG_INT * EG + MOD) -> amp EG
//   per part: dsp::InsertFx (crossfaded on/off) -> level / pan -> dry bus,
//   one of 8 FX slot send buses (PE_P_FX_SELECT) or the aux bus (crossfaded).
//
// Audio-thread only. Base parameters (the ACTIVE pattern's values) are stored
// in real units; motion sequences override motion-capable parameters while
// playing (effective values, readable via liveValue()). Everything that is
// modulated is updated at control rate (render() is called with <= 32 frames).
#pragma once

#include <cstdint>

#include "constants.h"
#include "dsp/dsp_api.h"
#include "dsp_math.h"
#include "envelope.h"
#include "pattern.h"
#include "samples.h"
#include "tables.h"

namespace pulse {

namespace dsp = ::pe::dsp;

/// Who started a voice (note-off matching, last-note priority).
enum class NoteSource : uint8_t { None, Sequencer, Live, Arp, Ribbon, Roll };

/// Per-control-block context provided by the engine.
struct PartContext {
  bool playing = false;
  int step = 0;            // current step (motion position)
  float stepFrac = 0.0f;   // 0..1 progress within the step
  double samplesPerStep = 6000.0;  // tempo-relative glide
  double beatPos = 0.0;    // transport position in quarter notes (synced LFOs)
  float bpm = 120.0f;
  const float* inL = nullptr;  // audio input for this block (AUDIO_IN models)
  const float* inR = nullptr;
};

/// Output buses of one control block (pointers already offset).
struct MixBus {
  float* dryL;
  float* dryR;
  float* sendL[kFxSlots];
  float* sendR[kFxSlots];
  float* auxL;
  float* auxR;
};

struct Voice {
  dsp::Oscillator osc;
  dsp::Filter filter;
  Envelope amp;  // amplitude EG (bypassed for one-shot models)
  Envelope eg;   // filter / modulation EG (attack-decay)
  dsp::SampleView view;
  const SampleBuffer* buffer = nullptr;
  int type = 0;
  int category = 0;
  int note = 60;
  float velocity = 1.0f;
  float accent = 1.0f;    // accent gain (sequencer notes), ramps like velocity
  NoteSource src = NoteSource::None;
  bool active = false;
  bool gate = false;      // note held (not yet released)
  bool oneShot = false;
  float trim = 1.0f;          // per-model level trim (tables.h)
  bool coreVelocity = true;  // core applies velocity to loudness (synth/noise/audio-in models)
  bool killing = false;   // anti-click fade before the voice is freed
  uint32_t age = 0;
  float pitch = 60.0f, targetPitch = 60.0f;  // MIDI note, glides to target
  float killGain = 1.0f;
  float gainPrev = 0.0f;      // velocity * amp-mod gain at the previous block end
  float ampLevelPrev = 0.0f;  // amp EG level at the previous block end
  float lastFreq = -1.0f, lastRatio = -1.0f, lastCutHz = -1.0f, lastReso = -1.0f;
  int filterType = -1;
};

class Part {
 public:
  void init(int index, const Pattern* activePattern, const SampleSlot* slots, const SampleSlot* romSlots,
            const dsp::SampleView* romViews, int romCount) noexcept;
  /// Sets the sample rate and resets all DSP state; keeps parameters.
  /// `seed`: running per-engine noise seed (LCG, advanced once per voice) so
  /// every engine instance renders identically (the DSP's default seeds come
  /// from a process-wide counter).
  void prepare(double sampleRate, uint32_t& seed) noexcept;

  /// Applies a (clamped) base parameter of the active pattern.
  void setParam(int id, float value) noexcept;
  /// Re-applies all parameters (after a pattern commit).
  void applyAll(const float* params) noexcept;
  float param(int id) const noexcept { return params_[id]; }
  /// Effective (motion-applied) value.
  float liveValue(int id) const noexcept { return eff_[id]; }

  /// gain: accent gain (1 = none); noGlide: retrigger without glide (roll).
  void noteOn(int note, float velocity, NoteSource src, bool legato, float gain = 1.0f,
              bool noGlide = false) noexcept;
  /// note < 0: all notes of `src`.
  void noteOff(int note, NoteSource src) noexcept;
  void releaseAll() noexcept;
  /// Choke: fast (3 ms) fade of every voice.
  void killAll() noexcept;
  /// Performance tuning from the engine: PE_G_TRANSPOSE (semitones) and
  /// PE_G_MASTER_TUNE (cents); applied according to PE_P_PART_KIND.
  void setGlobalTune(float transpose, float masterCents) noexcept;
  void setBend(float semitones) noexcept { bendTarget_ = semitones; }
  /// Fades out (anti-click) every voice playing `buffer` (sample swap/free).
  void killBuffer(const SampleBuffer* buffer) noexcept;
  /// Hard-resets any voice still referencing `buffer` (safety net before the
  /// buffer is handed back to the control thread).
  void dropBuffer(const SampleBuffer* buffer) noexcept;
  void setTempo(float bpm) noexcept;
  /// PE_G_FX_SLOT_COUNT of the active pattern: a part selecting a slot >= n
  /// plays dry (crossfaded) and never writes send buses >= n.
  void setFxSlotCount(int n) noexcept;
  /// Bit j = this part currently routes (or crossfades) signal to FX slot j.
  uint32_t fxFeedMask() const noexcept;

  /// Renders n <= kControlBlock frames and adds them to the buses.
  void render(int n, const PartContext& ctx, const MixBus& bus) noexcept;

  float takePeak() noexcept {
    const float p = peak_;
    peak_ = 0.0f;
    return p;
  }

  /// Skip the bus mix when the part's gain is exactly 0 (muted / level 0;
  /// contributes exact zeros). Test hook to verify identity.
  void setIdleSkip(bool on) noexcept { idleSkip_ = on; }
  bool muted() const noexcept { return params_[PE_P_MUTE] >= 0.5f; }
  bool isMono() const noexcept { return params_[PE_P_VOICE_ASSIGN] < 1.5f; }
  /// Drum / percussion model: sequencer chords collapse to one trigger.
  bool isDrum() const noexcept { return oscCategory_ <= PE_OSC_CAT_CYMBAL || oscCategory_ == PE_OSC_CAT_DRUM_ROM; }
  int kind() const noexcept { return static_cast<int>(params_[PE_P_PART_KIND]); }
  int baseNote() const noexcept { return static_cast<int>(params_[PE_P_BASE_NOTE]); }
  int chokeGroup() const noexcept { return static_cast<int>(params_[PE_P_CHOKE_GROUP]); }
  int activeVoices() const noexcept;
  const Voice& voice(int i) const noexcept { return voices_[i]; }

 private:
  void applyEffective(int id) noexcept;
  void updateEnvelopes() noexcept;
  void updateMix() noexcept;
  void updateMod() noexcept;
  static int lowpassFilter() noexcept;
  void updateTune() noexcept;
  void evaluateMotion(const PartContext& ctx) noexcept;
  float lfoValue(const PartContext& ctx, int n) noexcept;

  int allocVoice() noexcept;
  void startVoice(int i, int note, float velocity, NoteSource src, float gain) noexcept;
  void retrigger(Voice& v, int note, float velocity, NoteSource src, bool glide, float gain) noexcept;
  void releaseVoice(Voice& v) noexcept;
  void killVoice(Voice& v) noexcept;
  void resetVoice(Voice& v) noexcept;
  bool monoValid() const noexcept;
  void pushLive(int note) noexcept;
  bool removeLive(int note) noexcept;

  static constexpr int kLiveStack = 16;

  int index_ = 0;
  const Pattern* pattern_ = nullptr;
  const SampleSlot* slots_ = nullptr;
  const SampleSlot* romSlots_ = nullptr;
  const dsp::SampleView* romViews_ = nullptr;
  int romCount_ = 0;
  double sampleRate_ = 48000.0;
  float params_[PE_P_COUNT] = {};
  float eff_[PE_P_COUNT] = {};
  bool motionLive_[PE_P_COUNT] = {};
  int oscCategory_ = 0;

  Voice voices_[kVoicesPerPart];
  uint32_t ageCounter_ = 0;
  int monoVoice_ = -1;
  int liveNotes_[kLiveStack] = {};
  int liveCount_ = 0;

  // modulation
  ModType mod_{};
  ModShape modShape_ = ModShape::None;
  ModTarget modTarget_ = ModTarget::None;
  bool modSynced_ = false, modClassic_ = false;
  float modSign_ = 1.0f;
  // tuning (semitones): fine tune + master tune + transpose, bend
  float transpose_ = 0.0f, masterCents_ = 0.0f, tune_ = 0.0f;
  float bendTarget_ = 0.0f, bendCur_ = 0.0f;
  float lfoPhase_ = 0.0f;
  float editModNow_ = 0.0f, edit2ModNow_ = 0.0f;  // last block's edit modulation (note-on)
  float lfoHz_ = 1.0f;
  float shValue_ = 0.0f, shPrev_ = 0.0f;
  Rng rng_;
  float killStep_ = 0.01f;     // per sample
  float decayScale_ = 1.0f;
  bool editDirty_ = true, envDirty_ = true, ifxTypeDirty_ = true, ifxEditDirty_ = true;
  bool edit2Dirty_ = true, driveDirty_ = true;
  bool anyMotionLive_ = false;
  float lastPanTarget_ = 2.0f;

  // part output
  dsp::InsertFx ifx_;
  Smoothed level_, panL_, panR_, send_, ifxMix_, aux_;
  Smoothed sel_[kFxSlots];
  int fxCount_ = kFxSlotsDefault;
  float panMod_ = 0.0f;
  int tailSamples_ = 0;        // keep processing IFX tails after voices end
  bool idleSkip_ = true;
  float peak_ = 0.0f;
  float bufL_[kControlBlock] = {}, bufR_[kControlBlock] = {};
  float vL_[kControlBlock] = {}, vR_[kControlBlock] = {};
  float wetL_[kControlBlock] = {}, wetR_[kControlBlock] = {};
};

}  // namespace pulse
