// dsp_api.h — internal contract between the engine core (part/voice/sequencer,
// owned by the "core" engineer) and the DSP library (oscillator models,
// filters, insert FX, master FX, tube stage, BPM detector, Pulse ROM; owned by
// the "dsp" engineer).  DSP API v3 (see docs/DESIGN_DECISIONS.md, "DSP API v3").
//
// Rules for every class here:
//  * prepare() may allocate; everything else is real-time safe (no allocation,
//    no locks, no syscalls, no exceptions), branch-light, denormal-safe.
//  * Stereo processing is in-place on separate L/R float buffers, n <= maxBlock.
//  * The core calls control setters at most once per control block (<= 32
//    samples); implementations smooth internally where zipper noise matters.
//  * Table indices out of range are clamped, never UB.
//  * All v2 signatures still exist and behave exactly as in v2/v2.1 (v3 adds
//    overloads / new members only; defaults reproduce the v2.1 sound).
#pragma once
#include <cstdint>

#include "dsp_state.h"  // private state (complete types for embedding)

namespace pe {
namespace dsp {

constexpr int kDspApiVersion = 3;

// ---------------------------------------------------------------- tables
// Must match pe_table_count/name/category in the C ABI (the core forwards to
// these for OSC, FILTER, IFX, MFX, ROM; the core owns MOD, GROOVE, ARP tables).
int oscCount();
const char* oscName(int type);
int oscCategory(int type);          // pe_osc_category values (11 = DRUM_ROM, v3)
int filterCount();
const char* filterName(int type);
int filterCategory(int type);       // 0 off, 1 LP, 2 HP, 3 BP
int ifxCount();
const char* ifxName(int type);
int mfxCount();
const char* mfxName(int type);

// Osc category appended in v3 (one-shot ROM drum; velocity applied internally
// like the drum categories 0..6). Mirrors PE_OSC_CAT_DRUM_ROM.
constexpr int kOscCatDrumRom = 11;

// ---------------------------------------------------------------- v3 introspection
// Units of OSC EDIT 1/2 and FX P1/P2 (0..6 mirror pe_edit_unit; 7.. appended).
// Every value the core passes is still normalized 0..1; the unit only says how
// a UI should label / quantize it.
enum ParamUnit : int {
  UNIT_NORM = 0,         // 0..1 plain amount
  UNIT_BIPOLAR = 1,      // 0..1 shown as -63..+63 (0.5 = centre)
  UNIT_SEMITONES24 = 2,  // 0..1 -> -24..+24 semitones (0.5 = 0; for osc 2 pitch: centre = osc 2 off)
  UNIT_HARMONIC = 3,     // 0..1 -> quantized ratio table 0.25 .. 32 (harmonicRatio())
  UNIT_CHORD = 4,        // 0..1 -> chord form 0..15 (chordName())
  UNIT_VOICING = 5,      // 0..1 -> -3..+3 inversion steps (7 values)
  UNIT_OCTAVES4 = 6,     // 0..1 -> 0..+4 octaves
  UNIT_NOTE_DIV = 7,     // tempo-synced note division (quantized steps)
  UNIT_TIME = 8,         // free time (ms / s)
  UNIT_FREQ = 9,         // frequency (Hz)
  UNIT_DB = 10,          // level / gain in dB
  UNIT_PERCENT = 11,     // 0..100 %
  UNIT_CENTS = 12,       // pitch in cents (bipolar)
};

// Oscillator WAVE selector and edit naming (static data, any thread).
// Models without a WAVE selector return 0 / "". v2.1 models: wave count 0,
// edit 1 name "Edit", edit 2 name "" (unused, unchanged behaviour).
int oscWaveCount(int type);
const char* oscWaveName(int type, int wave);          // "" if out of range
const char* oscEditName(int type, int which);         // which = 1 | 2; "" = unused
int oscEditUnit(int type, int which);                 // ParamUnit
float oscEdit2Default(int type);                      // 0.5 for every model (classic-style centre)
// ROM index a (type, wave) pair plays, or -1 if the model does not use the ROM
// (so the core can generate that wave lazily when it is selected).
int oscWaveRomIndex(int type, int wave);
// Chord forms of the chord oscillators (WAVE of "Chord Saw"/"Chord Soft").
int chordCount();                                     // 16
const char* chordName(int index);
int chordIntervals(int index, int* semis, int max);   // returns note count (<= 5)
// UNIT_HARMONIC quantization (0..1 -> ratio 0.25 .. 32, 25 steps).
float harmonicRatio(float norm);

// Master FX (MFX table = FX slot types) parameter naming. which = 1 (X/P1) | 2 (Y/P2).
const char* mfxParamName(int type, int which);
int mfxParamUnit(int type, int which);                // ParamUnit

// Default OSC type indices the core uses for the factory kit.
struct DefaultOsc {
  static int kick();  static int snare(); static int hatClosed(); static int hatOpen();
  static int clap();  static int tom();   static int saw();       static int square();
  static int sine();  static int userSample(); static int audioIn();
  static int drumRom();  // v3 "Drum ROM"
};

// ---------------------------------------------------------------- samples
struct SampleView {
  const float* data = nullptr;   // interleaved
  int32_t frames = 0;
  int32_t channels = 1;          // 1 or 2
  double sampleRate = 48000.0;
  int32_t start = 0, end = 0;    // [start, end) in frames
  int32_t loopStart = -1;        // -1 = no loop
  int32_t rootNote = 60;
  float gain = 1.0f;             // linear (PE_P_SAMPLE_GAIN)
};

// ---------------------------------------------------------------- oscillator
// One voice's sound source. Drum/percussion categories are one-shot with their
// own internal envelope (isOneShot() == true) - the core then bypasses its amp
// EG attack/sustain and uses DECAY only via setDrumDecay(). SAMPLE type plays
// a SampleView (one-shot unless looped). AUDIO_IN type passes the input.
// v3: DRUM_ROM (cat 11) is one-shot like the drums (velocity applied inside,
// DECAY via setDrumDecay, PITCH via pitchRatio); ROM-based models read the
// bank given to setRomBank(). Models with category AUDIO_IN (incl. v3
// "Audio In Comb") read setAudioInput().
class Oscillator {
 public:
  void prepare(double sampleRate);
  void reset();
  // freqHz: target pitch for pitched models (from note + PITCH + mod).
  // pitchRatio: PITCH param as ratio (2^(semitones/12)) for unpitched/drum
  //   models, which ignore the note. velocity 0..1. edit = PE_P_OSC_EDIT.
  // sample: required for SAMPLE category (may be nullptr -> silence).
  // This v2 overload uses the WAVE / EDIT2 last set with setWave()/setEdit2().
  void noteOn(int type, float freqHz, float pitchRatio, float velocity, float edit,
              const SampleView* sample);
  // v3: wave = PE_P_OSC_WAVE (clamped to oscWaveCount; ignored by models
  // without WAVE), edit2 = PE_P_OSC_EDIT2 (0..1).
  void noteOn(int type, float freqHz, float pitchRatio, float velocity, float edit,
              const SampleView* sample, int wave, float edit2);
  void noteOff();                       // samples leave loop; others ignore
  void setFrequency(float freqHz, float pitchRatio);  // glide / modulation
  void setEdit(float edit);             // motion / knob
  void setEdit2(float edit2);           // v3: motion / knob (smoothed)
  void setWave(int wave);               // v3: takes effect at the next noteOn (latched, classic groovebox behaviour)
  void setDrumDecay(float scale);       // 0.25 .. 4 (1 = natural)
  void setAudioInput(const float* inL, const float* inR); // block pointers (AUDIO_IN)
  // v3: ROM bank, indexed by ROM index (romName(i)); `rom` must stay valid
  // while voices may play (the core swaps banks only when voices are idle or
  // via a pointer that stays alive). Entries with data == nullptr (not yet
  // generated) play silence. count <= romCount().
  void setRomBank(const SampleView* rom, int count);
  void setNoiseSeed(uint32_t seed);     // v3: deterministic noise (offline renders)
  // Writes (not adds) n samples. Mono models write identical L/R.
  void process(float* outL, float* outR, int n);
  bool isOneShot() const;               // drum/perc/cymbal, DRUM_ROM, sample without loop
  bool isActive() const;                // false once a one-shot has finished
  int type() const;
  int wave() const;                     // v3: wave latched at the last noteOn

 private:
  detail::OscState s_;
};
// NOTE: the DSP engineer owns this header and adds PRIVATE members/helpers to
// the classes above (the core needs complete types to embed them by value).

// ---------------------------------------------------------------- filter
class Filter {
 public:
  void prepare(double sampleRate);
  void reset();
  void setType(int type);               // index into filter table
  // cutoffHz 20..20000 (already includes EG/LFO modulation), resonance 0..1.
  void setParams(float cutoffHz, float resonance);
  // v3: pre-filter analog-style drive 0..1 (0 = bypass, bit-identical to v2.1;
  // 1 = +24 dB into an anti-aliased soft clipper, level-compensated). Applies
  // to every type except "Off" (Off stays a pure passthrough).
  void setDrive(float drive);
  void process(float* l, float* r, int n);   // in place; "Off" = passthrough

 private:
  detail::FilterState s_;
};

// ---------------------------------------------------------------- insert FX
class InsertFx {
 public:
  void prepare(double sampleRate, int maxBlock);
  void reset();
  void setType(int type);
  void setEdit(float edit);             // 0..1
  void setTempo(float bpm);
  void process(float* l, float* r, int n);   // in place (core skips when IFX off)

 private:
  detail::IfxState s_;
};

// ---------------------------------------------------------------- master FX / FX slot
// Processes the "send bus" (sum of parts with MFX_SEND on) IN PLACE: the result
// replaces the bus (delays/reverbs output dry + wet; filters/lo-fi process the
// whole bus). When off, it must pass the bus through unchanged but may let
// time-based tails ring out (mixed in) for musical behaviour.
//
// v3: the core instantiates 3 of these (FX slots 1..3; instances share no
// state). Chaining (PE_G_FX_CHAIN): for a chained slot the core calls
// setChainInput(upL, upR) with the upstream slot's processed output of THIS
// block before process(); process() then uses (own bus + upstream) as its
// input, so the upstream slot's output must NOT also be mixed to the main bus
// (only the last slot of a chain goes to the mix). The pointers are consumed
// by the next process() call and then cleared (call it every block).
class MasterFx {
 public:
  void prepare(double sampleRate, int maxBlock);
  void reset();
  void setType(int type);
  void setOn(bool on);
  void setXY(float x, float y);         // 0..1 each (touch pad) == P1 / P2
  void setParams(float p1, float p2) { setXY(p1, p2); }  // v3 slot naming
  void setTempo(float bpm);
  void setChainInput(const float* l, const float* r);    // v3 (nullptr = none)
  void process(float* l, float* r, int n);
  bool isOn() const;                    // v3
  // Dynamic FX slots (core idle parking): restart() resets every modulator /
  // filter / counter state, write heads and the noise seed and snaps the
  // smoothers to their targets WITHOUT clearing the big buffers (O(1); the
  // core only parks a slot whose in/out was exactly silent for >= the longest
  // line, so the lines are zero). parkable(): false while ON with a capture
  // type (Roll, Freeze, Pump, Beat Slicer, Bit Rush, Tape Stop, Vinyl Brake),
  // whose press-armed capture must not be restarted.
  void restart();
  bool parkable() const;
  // Idle skip (default on): delay-family types (Delay, Ping-Pong, Dotted,
  // Multi-Tap, Short, L/R) skip process() once every state value is exactly
  // zero and the input block is silent (or the slot is off). Output and later
  // state are bit-identical to processing; other types always process.
  void setIdleSkip(bool on);
  int64_t skippedBlocks() const;        // statistics / tests

 private:
  detail::MfxState s_;
};

// ---------------------------------------------------------------- tube stage (v3)
// Master "Tube Drive": 2-stage triode-style asymmetric saturator, 4x
// oversampled, gain-compensated (perceived loudness roughly stable over the
// gain range, slightly louder when driven - like a real valve stage), gentle
// HF loss and soft compression. Sits on the main bus BEFORE master level and
// the limiter; independent of master volume. setOn(false): after a 10 ms
// crossfade the output is bit-exactly the input (identity, no latency).
class TubeStage {
 public:
  void prepare(double sampleRate, int maxBlock);
  void reset();
  void setGain(float gain);             // 0..1 (PE_G_TUBE_GAIN, default 0.3)
  void setOn(bool on);                  // PE_G_TUBE_ON
  void process(float* l, float* r, int n);   // in place
  bool isOn() const;
  float meter() const;                  // 0..1 current saturation amount (UI glow)

 private:
  detail::TubeState s_;
};

// ---------------------------------------------------------------- BPM detector (v3)
// Auto BPM scan of a mono input: multi-band onset envelope (~190 Hz frame
// rate) -> generalized autocorrelation + comb (pulse train) scoring with an
// octave-error resolver; 60..200 BPM, 0.1 BPM resolution. Incremental: process()
// does O(n) work per block plus a bounded slice of the final analysis, so the
// audio thread never spikes. No allocation after prepare().
class BpmDetector {
 public:
  enum State : int { IDLE = 0, SCANNING = 1, DONE = 2, FAILED = 3 };
  void prepare(double sampleRate, float maxSeconds = 16.0f);
  void reset();                         // -> IDLE, clears everything
  void start(float seconds = 8.0f);     // 4..maxSeconds; -> SCANNING
  void cancel();                        // -> IDLE
  void setRange(float minBpm, float maxBpm);   // default 60..200 (clamped 40..250)
  void process(const float* mono, int n);      // no-op unless SCANNING
  int state() const;
  float result() const;                 // BPM (NaN unless DONE)
  float confidence() const;             // 0..1 (valid when DONE / FAILED)
  float progress() const;               // 0..1 of the scan

 private:
  detail::BpmState s_;
};

// ---------------------------------------------------------------- Pulse ROM (v3)
// Original procedural sample set (no recorded / third-party audio): drums
// first (indices 0 .. romDrumCount()-1, categories 0..11), then tonal waves
// (romDrumCount() .. romCount()-1, categories 16/17). Rendering is
// deterministic (same bytes for the same index + sample rate on every
// platform with IEEE float), NOT real-time safe (allocates; call from a
// worker / main thread; reentrant, so waves may be rendered in parallel).
enum RomCategory : int {
  ROM_KICK = 0, ROM_SNARE, ROM_RIM, ROM_CLAP, ROM_HAT, ROM_RIDE, ROM_CRASH, ROM_TOM, ROM_PERC,
  ROM_SYNTH_PERC, ROM_REVERSE, ROM_SCRATCH, ROM_TONAL = 16, ROM_CHORD = 17
};
struct RomWaveInfo {
  int32_t frames = 0;      // rendered frames
  int32_t channels = 1;    // always 1 (mono) in this ROM version
  int32_t loopStart = -1;  // tonal waves: sustain loop [loopStart, frames); -1 = one-shot
  int32_t rootNote = 60;   // MIDI root of tonal waves (drums: 60)
};
int romCount();
int romDrumCount();
int romTonalCount();
const char* romName(int index);
int romCategory(int index);                 // RomCategory
const char* romCategoryName(int category);  // "Kick", ... "Tonal", "Chord"
// Upper bound of the frames romRender() writes for `index` at `sampleRate`.
int romMaxFrames(int index, double sampleRate);
// Renders wave `index` (mono, peak-normalised to -1 dBFS) into out[0..maxFrames).
// Returns the frames written (0 on bad args). maxFrames >= romMaxFrames()
// guarantees the full wave; less truncates with a short fade.
int romRender(int index, float* out, int maxFrames, double sampleRate, RomWaveInfo* info = nullptr);
// Hash of the recipe table + generator version (cache key for rendered ROMs).
uint32_t romRecipeHash();

}  // namespace dsp
}  // namespace pe
