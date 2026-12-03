// dsp_osc.cpp — oscillator table and all oscillator / drum models.
//
// Velocity convention: one-shot drum categories (KICK..CYMBAL) and SAMPLE
// apply velocity to their amplitude internally (plus a little brightness).
// SYNTH / NOISE / AUDIO_IN apply velocity only to timbre (FM index, pluck
// brightness ...); the core's amp EG / velocity handles their loudness.
#include "dsp_api.h"

#include <algorithm>
#include <cstring>

#include "dsp_halfband.h"
#include "dsp_wavetable.h"
#include "pulse_engine.h"

namespace pe {
namespace dsp {
namespace osc_detail {

using namespace du;
using detail::OscState;

enum Model : uint8_t {
  M_MEMBRANE, M_SNARE, M_METAL, M_CLAP, M_TONAL, M_NOISEPERC,
  M_SAW, M_PULSE, M_TRI, M_SINE, M_SUPERSAW, M_SYNC, M_RING, M_FM, M_FOLD,
  M_PWM, M_SUBSAW, M_ORGAN, M_BELL, M_PLUCK, M_VOWEL,
  M_WHITE, M_PINK, M_DIGITAL, M_TUNEDNOISE,
  M_SAMPLE, M_AUDIOIN,
  // v2.1
  M_DRUMHEAD, M_REVCLAP, M_MODAL, M_TAMB, M_LASER, M_CRACKLE,
  M_WAVETABLE, M_DRAWBAR, M_GRAIN, M_MALLET, M_STRING, M_CHIPPULSE, M_CHIPTRI, M_ACID,
  M_HOOVER, M_REESE, M_HARDLEAD, M_VOX, M_PIANO, M_EPIANO, M_SUBBASS, M_PLUCKBELL,
  // v3 (dsp_osc_v3.inc)
  M_V3_ANALOG, M_V3_DUAL, M_V3_CHORD, M_V3_UNISON, M_V3_RING, M_V3_SYNC, M_V3_CROSS, M_V3_PM,
  M_V3_SHAPER, M_V3_ADD, M_V3_COMB, M_V3_FORMANT, M_V3_NOISE, M_V3_ROM, M_V3_DRUMROM, M_V3_INCOMB,
  // v3.1 (dsp_osc_v31.inc)
  M_V31_ZAAG, M_V31_SCREECH, M_V31_808, M_V31_GROWL, M_V31_KICK
};
constexpr int M_V31_FIRST = M_V31_ZAAG;
constexpr int M_V3_FIRST = M_V3_ANALOG;

enum Cat : uint8_t { C_KICK = 0, C_SNARE, C_HAT, C_CLAP, C_TOM, C_PERC, C_CYMBAL, C_SYNTH, C_NOISE, C_SAMPLE, C_AUDIO_IN,
                     C_DRUM_ROM /* v3 */ };
static_assert(int(C_DRUM_ROM) == kOscCatDrumRom, "DRUM_ROM category");

static_assert(int(C_KICK) == int(PE_OSC_CAT_KICK) && int(C_CYMBAL) == int(PE_OSC_CAT_CYMBAL) &&
                  int(C_SYNTH) == int(PE_OSC_CAT_SYNTH) && int(C_NOISE) == int(PE_OSC_CAT_NOISE) &&
                  int(C_SAMPLE) == int(PE_OSC_CAT_SAMPLE) && int(C_AUDIO_IN) == int(PE_OSC_CAT_AUDIO_IN),
              "category enum must match pe_osc_category");

struct OscDef {
  const char* name;
  uint8_t cat, model, variant;
};

// ---- drum model parameter tables ------------------------------------------
// Membrane: sine body with exponential pitch drop, hold + decay, tanh drive,
// beater click, optional band-passed noise (toms/congas) and lo-fi crush.
struct MembraneP {
  float baseHz, startMul, pitchTau, ampT60, hold, drive, click, noise, noiseHz, noiseT60, crush, lpHz, gain;
};
constexpr MembraneP kMembrane[] = {
    // baseHz startMul pTau   ampT60 hold   drive click noise nHz   nT60  crush lpHz   gain
    {45.f, 4.5f, 0.040f, 0.75f, 0.010f, 1.3f, 0.10f, 0.0f, 0.f, 0.1f, 0.f, 0.f, 0.95f},     // 0 Kick Deep
    {55.f, 6.5f, 0.022f, 0.42f, 0.015f, 2.2f, 0.30f, 0.0f, 0.f, 0.1f, 0.f, 0.f, 0.90f},     // 1 Kick Punch
    {43.f, 2.8f, 0.060f, 1.80f, 0.004f, 1.05f, 0.04f, 0.0f, 0.f, 0.1f, 0.f, 0.f, 1.00f},    // 2 Kick Boom
    {58.f, 9.0f, 0.012f, 0.32f, 0.008f, 3.2f, 0.70f, 0.0f, 0.f, 0.1f, 0.f, 0.f, 0.75f},     // 3 Kick Hard
    {50.f, 6.0f, 0.025f, 0.45f, 0.010f, 1.6f, 0.20f, 0.0f, 0.f, 0.1f, 1.f, 0.f, 0.90f},     // 4 Kick Lo-Fi
    {50.f, 6.0f, 0.030f, 0.60f, 0.012f, 9.0f, 0.20f, 0.0f, 0.f, 0.1f, 0.f, 1800.f, 0.80f},  // 5 Kick Distorted
    {85.f, 1.6f, 0.080f, 0.55f, 0.000f, 1.2f, 0.15f, 0.12f, 700.f, 0.08f, 0.f, 0.f, 0.90f}, // 6 Tom Lo
    {125.f, 1.6f, 0.070f, 0.45f, 0.000f, 1.2f, 0.15f, 0.12f, 900.f, 0.07f, 0.f, 0.f, 0.90f},// 7 Tom Mid
    {180.f, 1.6f, 0.060f, 0.38f, 0.000f, 1.2f, 0.15f, 0.12f, 1200.f, 0.06f, 0.f, 0.f, 0.90f},// 8 Tom Hi
    {215.f, 1.25f, 0.012f, 0.26f, 0.000f, 1.1f, 0.25f, 0.05f, 1800.f, 0.03f, 0.f, 0.f, 0.85f},// 9 Conga
    {390.f, 1.2f, 0.008f, 0.17f, 0.000f, 1.1f, 0.25f, 0.05f, 2600.f, 0.02f, 0.f, 0.f, 0.80f}, // 10 Bongo
    {110.f, 32.f, 0.016f, 0.30f, 0.000f, 1.0f, 0.00f, 0.0f, 0.f, 0.1f, 0.f, 0.f, 0.75f},     // 11 Zap
    // v2.1
    {40.f, 3.2f, 0.065f, 2.30f, 0.030f, 1.1f, 0.06f, 0.0f, 0.f, 0.1f, 0.f, 0.f, 1.00f},     // 12 Kick Sub Long
    {55.f, 7.0f, 0.030f, 0.60f, 0.060f, 26.f, 0.55f, 0.0f, 0.f, 0.1f, 0.f, 3800.f, 0.62f},  // 13 Kick Gabber
    {62.f, 8.5f, 0.018f, 0.42f, 0.035f, 14.f, 0.80f, 0.0f, 0.f, 0.1f, 0.f, 5500.f, 0.66f},  // 14 Kick Hardtekk
    {120.f, 2.4f, 0.110f, 0.55f, 0.000f, 1.15f, 0.12f, 0.05f, 1500.f, 0.03f, 0.f, 0.f, 0.90f}, // 15 Tom Electronic
};

struct SnareP {
  float f1, f2, bodyT60, noiseT60, hpHz, lpHz, body, noise, blip, drive;
};
constexpr SnareP kSnare[] = {
    {185.f, 330.f, 0.18f, 0.28f, 1000.f, 7000.f, 1.00f, 0.70f, 0.5f, 1.0f},   // 0 Snare Analog
    {240.f, 420.f, 0.10f, 0.17f, 1800.f, 9500.f, 0.72f, 0.75f, 0.6f, 1.2f},   // 1 Snare Tight
    {160.f, 280.f, 0.28f, 0.40f, 700.f, 5500.f, 0.95f, 0.65f, 0.8f, 1.5f},    // 2 Snare Fat
    {200.f, 350.f, 0.05f, 0.42f, 1200.f, 4200.f, 0.30f, 1.00f, 0.2f, 1.0f},   // 3 Snare Brush
    {210.f, 0.f, 0.15f, 0.22f, 1200.f, 12000.f, 0.80f, 0.70f, 2.5f, 2.0f},    // 4 Snare Electro
    // v2.1
    {330.f, 560.f, 0.09f, 0.14f, 2500.f, 12000.f, 1.00f, 0.55f, 1.6f, 3.0f},  // 5 Snare Rimshot
    {200.f, 0.f, 0.06f, 0.90f, 600.f, 5500.f, 0.45f, 1.00f, 0.3f, 1.0f},      // 6 Snare Noise Long
};

// Metal: six square oscillators at inharmonic ratios + noise, BP + HP.
constexpr float kMetalRatios[5][6] = {
    {1.0f, 1.4826f, 1.8003f, 2.5461f, 2.6303f, 3.8968f},  // hat set
    {1.0f, 1.3410f, 1.7830f, 2.3170f, 2.9410f, 3.6190f},  // crash set
    {1.0f, 2.0300f, 2.7100f, 3.9700f, 5.0200f, 6.3300f},  // ride / bell set
    {1.0f, 1.3040f, 1.4660f, 1.7870f, 1.9320f, 2.5360f},  // v2.1 metallic A (dense)
    {1.0f, 1.6210f, 2.0910f, 2.4390f, 3.1470f, 3.8020f},  // v2.1 metallic B
};
struct MetalP {
  int set;
  float baseHz, bpHz, hpHz, t60, noise, gain, bell;
};
constexpr MetalP kMetal[] = {
    {0, 349.f, 10000.f, 6500.f, 0.10f, 0.30f, 2.6f, 0.f},   // 0 Hat Closed Metal
    {0, 349.f, 9000.f, 7000.f, 0.09f, 1.00f, 1.8f, 0.f},    // 1 Hat Closed Noise
    {0, 450.f, 12000.f, 9000.f, 0.045f, 0.50f, 2.8f, 0.f},  // 2 Hat Closed Tick
    {0, 349.f, 10000.f, 6500.f, 0.75f, 0.30f, 2.4f, 0.f},   // 3 Hat Open Metal
    {0, 349.f, 9000.f, 6500.f, 0.65f, 1.00f, 1.7f, 0.f},    // 4 Hat Open Noise
    {1, 420.f, 7000.f, 3500.f, 1.90f, 0.60f, 2.0f, 0.f},    // 5 Crash
    {2, 510.f, 5500.f, 2200.f, 1.60f, 0.15f, 1.6f, 0.35f},  // 6 Ride
    // v2.1
    {0, 320.f, 7500.f, 5200.f, 0.06f, 0.40f, 2.6f, 0.f},    // 7 Hat Pedal
    {3, 540.f, 8000.f, 6000.f, 0.12f, 0.05f, 2.6f, 0.f},    // 8 Hat Metallic A
    {4, 410.f, 9500.f, 7000.f, 0.60f, 0.10f, 2.4f, 0.f},    // 9 Hat Metallic B
};

struct ClapP {
  int bursts;
  float spacing, bpHz, tailT60, gain;
};
constexpr ClapP kClap[] = {
    {4, 0.0105f, 1250.f, 0.32f, 1.1f},  // Clap Classic
    {6, 0.0085f, 1050.f, 0.65f, 1.0f},  // Clap Big
};

struct TonalP {
  float f1, f2;
  int square;
  float bpHz, bpK, t60a, t60b, mixB, click, gain;
};
constexpr TonalP kTonal[] = {
    {480.f, 1720.f, 0, 1800.f, 0.9f, 0.035f, 0.035f, 0.0f, 0.6f, 0.85f},  // 0 Rim
    {562.f, 835.f, 1, 2600.f, 1.0f, 0.06f, 0.38f, 0.4f, 0.0f, 0.95f},     // 1 Cowbell
    {2450.f, 0.f, 0, 2450.f, 0.5f, 0.09f, 0.09f, 0.0f, 0.1f, 0.5f},      // 2 Clave
};

struct NoisePercP {
  int mode;  // 0 LP, 1 BP, 2 HP
  float hz, k, attack, t60, gain;
};
constexpr NoisePercP kNoisePerc[] = {
    {2, 6000.f, 1.2f, 0.012f, 0.09f, 0.75f},  // 0 Shaker
    {0, 8000.f, 1.0f, 0.000f, 0.25f, 0.8f},  // 1 Noise Burst
};

// ---- the table ---------------------------------------------------------------
constexpr OscDef kOsc[] = {
    {"Kick Deep", C_KICK, M_MEMBRANE, 0},
    {"Kick Punch", C_KICK, M_MEMBRANE, 1},
    {"Kick Boom", C_KICK, M_MEMBRANE, 2},
    {"Kick Hard", C_KICK, M_MEMBRANE, 3},
    {"Kick Lo-Fi", C_KICK, M_MEMBRANE, 4},
    {"Kick Distorted", C_KICK, M_MEMBRANE, 5},
    {"Snare Analog", C_SNARE, M_SNARE, 0},
    {"Snare Tight", C_SNARE, M_SNARE, 1},
    {"Snare Fat", C_SNARE, M_SNARE, 2},
    {"Snare Brush", C_SNARE, M_SNARE, 3},
    {"Snare Electro", C_SNARE, M_SNARE, 4},
    {"Hat Closed Metal", C_HAT, M_METAL, 0},
    {"Hat Closed Noise", C_HAT, M_METAL, 1},
    {"Hat Closed Tick", C_HAT, M_METAL, 2},
    {"Hat Open Metal", C_HAT, M_METAL, 3},
    {"Hat Open Noise", C_HAT, M_METAL, 4},
    {"Clap Classic", C_CLAP, M_CLAP, 0},
    {"Clap Big", C_CLAP, M_CLAP, 1},
    {"Tom Lo", C_TOM, M_MEMBRANE, 6},
    {"Tom Mid", C_TOM, M_MEMBRANE, 7},
    {"Tom Hi", C_TOM, M_MEMBRANE, 8},
    {"Rim", C_PERC, M_TONAL, 0},
    {"Cowbell", C_PERC, M_TONAL, 1},
    {"Clave", C_PERC, M_TONAL, 2},
    {"Shaker", C_PERC, M_NOISEPERC, 0},
    {"Conga", C_PERC, M_MEMBRANE, 9},
    {"Bongo", C_PERC, M_MEMBRANE, 10},
    {"Zap", C_PERC, M_MEMBRANE, 11},
    {"Noise Burst", C_PERC, M_NOISEPERC, 1},
    {"Crash", C_CYMBAL, M_METAL, 5},
    {"Ride", C_CYMBAL, M_METAL, 6},
    {"Saw", C_SYNTH, M_SAW, 0},
    {"Pulse", C_SYNTH, M_PULSE, 0},
    {"Triangle", C_SYNTH, M_TRI, 0},
    {"Sine", C_SYNTH, M_SINE, 0},
    {"Supersaw", C_SYNTH, M_SUPERSAW, 0},
    {"Sync Saw", C_SYNTH, M_SYNC, 0},
    {"Ring Mod", C_SYNTH, M_RING, 0},
    {"FM 2-Op", C_SYNTH, M_FM, 0},
    {"Wavefold", C_SYNTH, M_FOLD, 0},
    {"PWM", C_SYNTH, M_PWM, 0},
    {"Sub Saw", C_SYNTH, M_SUBSAW, 0},
    {"Organ", C_SYNTH, M_ORGAN, 0},
    {"FM Bell", C_SYNTH, M_BELL, 0},
    {"Pluck", C_SYNTH, M_PLUCK, 0},
    {"Vowel", C_SYNTH, M_VOWEL, 0},
    {"Noise White", C_NOISE, M_WHITE, 0},
    {"Noise Pink", C_NOISE, M_PINK, 0},
    {"Noise Digital", C_NOISE, M_DIGITAL, 0},
    {"Noise Tuned", C_NOISE, M_TUNEDNOISE, 0},
    {"User Sample", C_SAMPLE, M_SAMPLE, 0},
    {"Audio In", C_AUDIO_IN, M_AUDIOIN, 0},
    // ---- v2.1 (append only: indices and names are persisted)
    {"Kick Sub Long", C_KICK, M_MEMBRANE, 12},
    {"Kick Acoustic", C_KICK, M_DRUMHEAD, 0},
    {"Kick Gabber", C_KICK, M_MEMBRANE, 13},
    {"Kick Hardtekk", C_KICK, M_MEMBRANE, 14},
    {"Snare Rimshot", C_SNARE, M_SNARE, 5},
    {"Snare Noise Long", C_SNARE, M_SNARE, 6},
    {"Clap Reverse", C_CLAP, M_REVCLAP, 0},
    {"Hat Pedal", C_HAT, M_METAL, 7},
    {"Hat Metallic A", C_HAT, M_METAL, 8},
    {"Hat Metallic B", C_HAT, M_METAL, 9},
    {"Tom Electronic", C_TOM, M_MEMBRANE, 15},
    {"Perc Metal", C_PERC, M_MODAL, 0},
    {"Perc Wood", C_PERC, M_MODAL, 1},
    {"Tambourine", C_PERC, M_TAMB, 0},
    {"Triangle Ding", C_PERC, M_MODAL, 2},
    {"Agogo", C_PERC, M_MODAL, 3},
    {"Timbale", C_PERC, M_DRUMHEAD, 1},
    {"Laser Drop", C_PERC, M_LASER, 0},
    {"Vinyl Crackle", C_NOISE, M_CRACKLE, 0},
    {"Wavetable Basic", C_SYNTH, M_WAVETABLE, 0},
    {"Wavetable Formant", C_SYNTH, M_WAVETABLE, 1},
    {"Wavetable Digital", C_SYNTH, M_WAVETABLE, 2},
    {"Wavetable Glass", C_SYNTH, M_WAVETABLE, 3},
    {"Organ Drawbar", C_SYNTH, M_DRAWBAR, 0},
    {"Granular Pad", C_SYNTH, M_GRAIN, 0},
    {"Modal Mallet", C_SYNTH, M_MALLET, 0},
    {"String", C_SYNTH, M_STRING, 0},
    {"Chip Pulse", C_SYNTH, M_CHIPPULSE, 0},
    {"Chip Triangle", C_SYNTH, M_CHIPTRI, 0},
    {"Acid Saw", C_SYNTH, M_ACID, 0},
    {"Hoover", C_SYNTH, M_HOOVER, 0},
    {"Reese", C_SYNTH, M_REESE, 0},
    {"Hard Lead", C_SYNTH, M_HARDLEAD, 0},
    {"Formant Vox", C_SYNTH, M_VOX, 0},
    {"Piano", C_SYNTH, M_PIANO, 0},
    {"E-Piano FM", C_SYNTH, M_EPIANO, 0},
    {"Sub Sine Bass", C_SYNTH, M_SUBBASS, 0},
    {"Pluck Bell", C_SYNTH, M_PLUCKBELL, 0},
    // ---- v3 model oscillators (append only; WAVE + EDIT 1 + EDIT 2)
    {"Analog Shape", C_SYNTH, M_V3_ANALOG, 0},
    {"Dual Osc", C_SYNTH, M_V3_DUAL, 0},
    {"Chord Saw", C_SYNTH, M_V3_CHORD, 0},
    {"Chord Soft", C_SYNTH, M_V3_CHORD, 1},
    {"Unison", C_SYNTH, M_V3_UNISON, 0},
    {"Ring Duo", C_SYNTH, M_V3_RING, 0},
    {"Sync Duo", C_SYNTH, M_V3_SYNC, 0},
    {"Cross Mod", C_SYNTH, M_V3_CROSS, 0},
    {"Phase Mod", C_SYNTH, M_V3_PM, 0},
    {"Shaper", C_SYNTH, M_V3_SHAPER, 0},
    {"Additive 3", C_SYNTH, M_V3_ADD, 0},
    {"Comb Osc", C_SYNTH, M_V3_COMB, 0},
    {"Formant Duo", C_SYNTH, M_V3_FORMANT, 0},
    {"Noise Color", C_NOISE, M_V3_NOISE, 0},
    {"ROM Synth", C_SYNTH, M_V3_ROM, 0},
    {"ROM Comb", C_SYNTH, M_V3_ROM, 1},
    {"ROM Shaper", C_SYNTH, M_V3_ROM, 2},
    {"Drum ROM", C_DRUM_ROM, M_V3_DRUMROM, 0},
    {"Audio In Comb", C_AUDIO_IN, M_V3_INCOMB, 0},
    // ---- v3.1 (append only)
    {"Zaag Bass", C_SYNTH, M_V31_ZAAG, 0},
    {"Screech Lead", C_SYNTH, M_V31_SCREECH, 0},
    {"808 Bass", C_SYNTH, M_V31_808, 0},
    {"FM Growl", C_SYNTH, M_V31_GROWL, 0},
    {"Kick Zaag", C_KICK, M_V31_KICK, 0},
    {"Kick Hardstyle", C_KICK, M_V31_KICK, 1},
};
constexpr int kOscCount = static_cast<int>(sizeof(kOsc) / sizeof(kOsc[0]));

inline int clampType(int t) noexcept { return clampi(t, 0, kOscCount - 1); }
inline int findOsc(const char* name) noexcept {
  for (int i = 0; i < kOscCount; ++i)
    if (std::strcmp(kOsc[i].name, name) == 0) return i;
  return 0;
}

constexpr float kSilent = 1.0e-4f;  // -80 dB: one-shot is finished

// Default noise seed of a freshly prepared instance: deterministic and
// per-instance (no process-wide state, so concurrently created engines can
// never race and every render is reproducible). It is the first value of the
// v2 seed sequence (= what the first instance got in v2). The core seeds each
// voice explicitly via setNoiseSeed() after prepare() (same LCG sequence per
// engine), so engine renders do not depend on this default.
constexpr uint32_t kDefaultNoiseSeed = 0x1234567u * 1664525u + 1013904223u;

// Delayed-BLEP helper for a step of height h that happened x samples (0..1)
// before the current sample: corrects previous and current output.
inline void blepStep(float& prev, float& cur, float h, float x) noexcept {
  prev += 0.5f * h * x * x;
  const float y = 1.0f - x;
  cur -= 0.5f * h * y * y;
}

inline float sawBlep(float ph, float dt) noexcept { return 2.0f * ph - 1.0f - polyBlep(ph, dt); }
inline float pulseBlep(float ph, float dt, float pw) noexcept {
  float v = ph < pw ? 1.0f : -1.0f;
  v += polyBlep(ph, dt);
  float t2 = ph - pw;
  if (t2 < 0.0f) t2 += 1.0f;
  v -= polyBlep(t2, dt);
  return v;
}
inline void adv(float& ph, float dt) noexcept {
  ph += dt;
  if (ph >= 1.0f) ph -= 1.0f;
}

// Formant table (Hz): a e i o u
constexpr float kFormants[5][3] = {
    {730.f, 1090.f, 2440.f}, {530.f, 1840.f, 2480.f}, {270.f, 2290.f, 3010.f},
    {570.f, 840.f, 2410.f}, {300.f, 870.f, 2240.f}};

#include "dsp_osc_v21.inc"
// v3.1 models (defined in dsp_osc_v31.inc, dispatched from the v3 code)
void initV31(OscState& s, const OscDef& d) noexcept;
void decayV31(OscState& s) noexcept;
void runV31(OscState& s, const OscDef& d, float* __restrict outL, int n) noexcept;
#include "dsp_osc_v3.inc"
#include "dsp_osc_v31.inc"

// v3 introspection data per model
inline const V3Info* v3Info(int type) noexcept {
  static constexpr V3Info kInfo[] = {
      {M_V3_ANALOG, 4, kW4, "Shape", UNIT_NORM, "Osc 2 Pitch", UNIT_SEMITONES24},
      {M_V3_DUAL, 20, kW20, "Balance", UNIT_NORM, "Osc 2 Pitch", UNIT_SEMITONES24},
      {M_V3_CHORD, 16, nullptr, "Voicing", UNIT_VOICING, "Spread", UNIT_NORM},
      {M_V3_UNISON, 16, kUni16, "Detune", UNIT_NORM, "Stereo Spread", UNIT_NORM},
      {M_V3_RING, 20, kW20, "Depth", UNIT_NORM, "Mod Pitch", UNIT_SEMITONES24},
      {M_V3_SYNC, 4, kW4p, "Shape", UNIT_NORM, "Sync Pitch", UNIT_OCTAVES4},
      {M_V3_CROSS, 20, kW20, "Depth", UNIT_NORM, "Mod Pitch", UNIT_SEMITONES24},
      {M_V3_PM, 4, kW4, "Index", UNIT_NORM, "Harmonic", UNIT_HARMONIC},
      {M_V3_SHAPER, 2, kShaperW, "Depth", UNIT_NORM, "Osc 2 Pitch", UNIT_SEMITONES24},
      {M_V3_ADD, 4, kW4, "Osc 2 Harmonic", UNIT_HARMONIC, "Osc 3 Harmonic", UNIT_HARMONIC},
      {M_V3_COMB, 5, kW5, "Feedback", UNIT_NORM, "Comb Pitch", UNIT_OCTAVES4},
      {M_V3_FORMANT, 0, nullptr, "Spacing", UNIT_NORM, "Offset", UNIT_BIPOLAR},
      {M_V3_NOISE, 0, nullptr, "S&H Hold", UNIT_NORM, "Color", UNIT_BIPOLAR},
      {M_V3_ROM, -2, nullptr, "Start", UNIT_NORM, "Tone", UNIT_BIPOLAR},          // variant 0
      {M_V3_ROM, -2, nullptr, "Feedback", UNIT_NORM, "Comb Pitch", UNIT_OCTAVES4},  // variant 1
      {M_V3_ROM, -2, nullptr, "Shape", UNIT_NORM, "Character", UNIT_BIPOLAR},     // variant 2
      {M_V3_DRUMROM, -1, nullptr, "Tune", UNIT_SEMITONES24, "Start / Reverse", UNIT_BIPOLAR},
      {M_V3_INCOMB, 0, nullptr, "Feedback", UNIT_NORM, "Comb Pitch", UNIT_OCTAVES4},
      {M_V31_ZAAG, 0, nullptr, "Zaag", UNIT_NORM, "Detune", UNIT_NORM},
      {M_V31_SCREECH, 0, nullptr, "Scream", UNIT_NORM, "Detune", UNIT_NORM},
      {M_V31_808, 0, nullptr, "Drive", UNIT_NORM, "Pitch Drop", UNIT_NORM},
      {M_V31_GROWL, 0, nullptr, "Growl", UNIT_NORM, "Formant", UNIT_NORM},
      {M_V31_KICK, 0, nullptr, "Zaag", UNIT_NORM, "Tune", UNIT_SEMITONES24},       // variant 0
      {M_V31_KICK, 0, nullptr, "Distortion", UNIT_NORM, "Tail Pitch", UNIT_SEMITONES24},  // variant 1
  };
  if (type < 0 || type >= kOscCount) return nullptr;
  const OscDef& d = kOsc[type];
  if (d.model < M_V3_FIRST) return nullptr;
  int k = 0;
  for (const V3Info& in : kInfo) {
    if (in.model == d.model) return &kInfo[k + ((d.model == M_V3_ROM || d.model == M_V31_KICK) ? d.variant : 0)];
    ++k;
  }
  return nullptr;
}

}  // namespace osc_detail

// ============================================================ table API

int oscCount() { using namespace osc_detail; return kOscCount; }
const char* oscName(int type) { using namespace osc_detail; return (type >= 0 && type < kOscCount) ? kOsc[type].name : ""; }
int oscCategory(int type) { using namespace osc_detail; return kOsc[clampType(type)].cat; }

int DefaultOsc::kick() { using namespace osc_detail; return findOsc("Kick Punch"); }
int DefaultOsc::snare() { using namespace osc_detail; return findOsc("Snare Analog"); }
int DefaultOsc::hatClosed() { using namespace osc_detail; return findOsc("Hat Closed Metal"); }
int DefaultOsc::hatOpen() { using namespace osc_detail; return findOsc("Hat Open Metal"); }
int DefaultOsc::clap() { using namespace osc_detail; return findOsc("Clap Classic"); }
int DefaultOsc::tom() { using namespace osc_detail; return findOsc("Tom Mid"); }
int DefaultOsc::saw() { using namespace osc_detail; return findOsc("Saw"); }
int DefaultOsc::square() { using namespace osc_detail; return findOsc("Pulse"); }
int DefaultOsc::sine() { using namespace osc_detail; return findOsc("Sine"); }
int DefaultOsc::userSample() { using namespace osc_detail; return findOsc("User Sample"); }
int DefaultOsc::audioIn() { using namespace osc_detail; return findOsc("Audio In"); }
int DefaultOsc::drumRom() { using namespace osc_detail; return findOsc("Drum ROM"); }

// ---- v3 introspection
int oscWaveCount(int type) { using namespace osc_detail;
  const V3Info* in = v3Info(type);
  if (!in) return 0;
  if (in->waves == -1) return romDrumCount();
  if (in->waves == -2) return romTonalCount();
  return in->waves;
}
const char* oscWaveName(int type, int wave) { using namespace osc_detail;
  const V3Info* in = v3Info(type);
  if (!in || wave < 0 || wave >= oscWaveCount(type)) return "";
  if (in->model == M_V3_CHORD) return kChords[wave].name;
  if (in->waves == -1) return romName(wave);
  if (in->waves == -2) return romName(romDrumCount() + wave);
  return in->waveNames ? in->waveNames[wave] : "";
}
const char* oscEditName(int type, int which) { using namespace osc_detail;
  if (type < 0 || type >= kOscCount || (which != 1 && which != 2)) return "";
  const V3Info* in = v3Info(type);
  if (!in) return which == 1 ? "Edit" : "";
  return which == 1 ? in->e1 : in->e2;
}
int oscEditUnit(int type, int which) { using namespace osc_detail;
  const V3Info* in = v3Info(type);
  if (!in) return UNIT_NORM;
  return which == 2 ? in->u2 : in->u1;
}
float oscEdit2Default(int) { return 0.5f; }
int oscWaveRomIndex(int type, int wave) { using namespace osc_detail;
  const V3Info* in = v3Info(type);
  if (!in || in->waves >= 0) return -1;
  const int nw = oscWaveCount(type);
  if (nw <= 0) return -1;
  const int w = clampi(wave, 0, nw - 1);
  return in->waves == -1 ? w : romDrumCount() + w;
}
int chordCount() { return 16; }
const char* chordName(int index) { using namespace osc_detail; return (index >= 0 && index < 16) ? kChords[index].name : ""; }
int chordIntervals(int index, int* semis, int max) { using namespace osc_detail;
  const ChordDef& c = kChords[clampi(index, 0, 15)];
  for (int k = 0; k < c.n && k < max && semis; ++k) semis[k] = c.iv[k];
  return c.n;
}
float harmonicRatio(float norm) { using namespace osc_detail; return harmQ(clampf(finiteOr(norm, 0.5f), 0.0f, 1.0f)); }

// ============================================================ Oscillator
void Oscillator::prepare(double sampleRate) { using namespace osc_detail;
  auto& s = s_;
  s.sr = static_cast<float>(clampf(static_cast<float>(sampleRate), 8000.0f, 384000.0f));
  s.invSr = 1.0f / s.sr;
  s.ks.assign(static_cast<size_t>(s.sr / 20.0f) + 8, 0.0f);
  s.noise.seed(kDefaultNoiseSeed);
  s.wt = wt::tables().data.data();  // built once per process (first prepare)
  s.editS.setTime(0.005f, s.sr);
  s.edit2S.setTime(0.005f, s.sr);
  s.edit2S.snap(s.edit2);
  (void)hbCoefs();  // build the decimator taps off the audio thread
  s.declickCoef = tau(0.0015f, s.sr);
  reset();
}

void Oscillator::reset() { using namespace osc_detail;
  auto& s = s_;
  s.active = false;
  s.gate = false;
  s.started = false;
  for (int i = 0; i < 8; ++i) s.ph[i] = s.z[i] = 0.0f;
  for (int i = 0; i < 4; ++i) s.env[i] = 0.0f;
  for (auto& f : s.f) f.reset();
  s.prevOut = s.lastOut = s.declick = 0.0f;
  // (the pluck delay line is re-initialized by noteOn; not cleared here to keep reset cheap)
  s.sData = nullptr;
  s.t = 0;
}

int Oscillator::type() const { using namespace osc_detail; return s_.type; }

bool Oscillator::isOneShot() const { using namespace osc_detail;
  const int c = s_.cat;
  if (c <= C_CYMBAL || c == C_DRUM_ROM) return true;
  if (c == C_SAMPLE) return s_.sLoop < 0;
  return false;
}

bool Oscillator::isActive() const { using namespace osc_detail; return s_.active; }

void Oscillator::setDrumDecay(float scale) { using namespace osc_detail;
  auto& s = s_;
  s.decay = clampf(finiteOr(scale, 1.0f), 0.25f, 4.0f);
  for (int i = 0; i < 4; ++i)
    if (s.envBase[i] > 0.0f) s.envCoef[i] = t60(s.envBase[i] * s.decay, s.sr);
  if (kOsc[clampType(s.type)].model >= M_V31_FIRST) osc_detail::decayV31(s);
  else if (kOsc[clampType(s.type)].model >= M_V3_FIRST) osc_detail::decayV3(s);
  else if (kOsc[clampType(s.type)].model >= M_DRUMHEAD) osc_detail::decayV21(s);
}

void Oscillator::setEdit(float edit) { using namespace osc_detail;
  s_.edit = clampf(finiteOr(edit, 0.5f), 0.0f, 1.0f);
  s_.editS.target = s_.edit;
}

void Oscillator::setAudioInput(const float* inL, const float* inR) { using namespace osc_detail;
  s_.inL = inL;
  s_.inR = inR;
}

void Oscillator::setFrequency(float freqHz, float pitchRatio) { using namespace osc_detail;
  auto& s = s_;
  s.freq = clampf(finiteOr(freqHz, 440.0f), 1.0f, 0.45f * s.sr);
  s.ratio = clampf(finiteOr(pitchRatio, 1.0f), 0.125f, 8.0f);
  s.dt = s.freq * s.invSr;
  if (s.cat == C_SAMPLE && s.sData) {
    s.inc = clampf(static_cast<float>((s.freq / midiToHz(static_cast<float>(s.sRoot))) * (s.sRate / s.sr)), 1.0f / 256.0f, 16.0f);
  }
  if (kOsc[clampType(s.type)].model == M_PLUCK || kOsc[clampType(s.type)].model == M_STRING) {
    // one-pole loop LP phase delay ~ (1-c)/c samples at low frequencies
    const float c = s.z[1] > 0.0f ? s.z[1] : 0.5f;
    s.ksLen = clampf(s.sr / s.freq - (1.0f - c) / c - 0.0f, 2.0f, static_cast<float>(s.ks.size()) - 4.0f);
  }
}

void Oscillator::setEdit2(float edit2) {
  s_.edit2 = du::clampf(du::finiteOr(edit2, 0.5f), 0.0f, 1.0f);
  s_.edit2S.target = s_.edit2;
}
void Oscillator::setWave(int wave) { s_.waveReq = wave < 0 ? 0 : wave; }
void Oscillator::setRomBank(const SampleView* rom, int count) {
  s_.rom = rom;
  s_.romN = rom ? (count < 0 ? 0 : count) : 0;
}
void Oscillator::setNoiseSeed(uint32_t seed) { s_.noise.seed(seed); }
int Oscillator::wave() const { return s_.wave; }
void Oscillator::noteOn(int type, float freqHz, float pitchRatio, float velocity, float edit,
                        const SampleView* sample, int wave, float edit2) {
  setWave(wave);
  setEdit2(edit2);
  s_.edit2S.snap(s_.edit2);
  noteOn(type, freqHz, pitchRatio, velocity, edit, sample);
}

void Oscillator::noteOff() { using namespace osc_detail;
  s_.gate = false;
}

void Oscillator::noteOn(int type, float freqHz, float pitchRatio, float velocity, float edit,
                        const SampleView* sample) {
  using namespace osc_detail;
  auto& s = s_;
  // de-click: carry the last output as a decaying offset if we were sounding
  const bool wasActive = s.active;
  s.declick = s.active ? s.lastOut : 0.0f;
  if (!std::isfinite(s.declick)) s.declick = 0.0f;
  s.type = clampType(type);
  const OscDef& d = kOsc[s.type];
  s.cat = d.cat;
  s.vel = clampf(finiteOr(velocity, 1.0f), 0.0f, 1.0f);
  s.edit = clampf(finiteOr(edit, 0.5f), 0.0f, 1.0f);
  s.editS.snap(s.edit);
  s.active = true;
  s.gate = true;
  s.t = 0;
  s.ctl = 0;
  s.memoE = s.memoF = -1.0f;
  s.sLoop = -1;
  for (int i = 0; i < 4; ++i) {
    s.envBase[i] = 0.0f;
    s.env[i] = 0.0f;
  }
  const bool wasStarted = s.started;
  s.started = true;
  setFrequency(freqHz, pitchRatio);
  const float sr = s.sr;
  const float vel = s.vel;
  const float tone = s.edit;
  const float ratio = s.ratio;

  switch (d.model) {
    case M_MEMBRANE: {
      const MembraneP& p = kMembrane[d.variant];
      s.ph[0] = 0.0f;
      s.z[0] = p.startMul * std::exp2((tone - 0.5f) * 1.5f) * (0.85f + 0.3f * vel);  // sweep multiplier
      s.env[0] = 1.0f;
      s.envBase[0] = p.ampT60;
      s.env[1] = 1.0f;
      s.envCoef[1] = tau(p.pitchTau, sr);
      s.env[2] = 1.0f;
      s.envCoef[2] = tau(0.0010f, sr);
      s.env[3] = 1.0f;
      s.envBase[3] = p.noiseT60;
      s.hold = static_cast<int64_t>(p.hold * sr);
      s.z[1] = p.click * (0.5f + tone) * (0.6f + 0.4f * vel);
      s.z[2] = 0.0f;  // click hp state
      s.z[3] = 0.0f;  // crush hold value
      s.z[4] = 0.0f;  // crush counter
      s.z[5] = 0.0f;  // lp state
      s.z[6] = p.lpHz > 0.0f ? lpAlpha(p.lpHz * (0.6f + 0.8f * tone), sr) : 1.0f;
      if (p.noise > 0.0f) s.f[0].set(p.noiseHz * ratio, sr, 1.0f), s.f[0].reset();
      break;
    }
    case M_SNARE: {
      const SnareP& p = kSnare[d.variant];
      s.ph[0] = s.ph[1] = 0.0f;
      s.env[0] = 1.0f;
      s.envBase[0] = p.bodyT60;
      s.env[1] = 1.0f;
      s.envCoef[1] = tau(0.006f, sr);
      s.env[2] = 1.0f;
      s.envBase[2] = p.noiseT60;
      s.f[0].set(p.hpHz * ratio, sr, 1.3f);
      s.f[0].reset();
      s.z[0] = lpAlpha(p.lpHz * (0.75f + 0.25f * vel), sr);
      s.z[1] = 0.0f;
      s.z[2] = p.body * (1.0f - 0.5f * tone);
      s.z[3] = p.noise * (0.45f + 0.55f * tone) / 0.725f;
      break;
    }
    case M_METAL: {
      const MetalP& p = kMetal[d.variant];
      const float toneR = std::exp2((tone - 0.5f) * 1.2f) * (0.9f + 0.2f * vel);
      for (int i = 0; i < 6; ++i) s.ph[i] = 0.13f * static_cast<float>(i);
      s.f[0].set(p.bpHz * toneR * ratio, sr, 1.1f);
      s.f[1].set(p.hpHz * toneR * ratio, sr, 1.4f);
      s.f[0].reset();
      s.f[1].reset();
      s.env[0] = 1.0f;
      s.envBase[0] = p.t60;
      s.env[1] = 1.0f;
      s.envBase[1] = p.t60 * 0.25f;  // bell partial / bright attack
      break;
    }
    case M_CLAP: {
      const ClapP& p = kClap[d.variant];
      const float toneR = std::exp2((tone - 0.5f) * 1.0f);
      s.f[0].set(p.bpHz * toneR * ratio, sr, 0.75f);
      s.f[1].set(2.1f * p.bpHz * toneR * ratio, sr, 1.2f);
      s.f[0].reset();
      s.f[1].reset();
      s.z[0] = 0.0f;  // next burst index
      s.env[0] = 0.0f;
      s.envCoef[0] = tau(0.0035f, sr);
      s.env[1] = 0.0f;
      s.envBase[1] = p.tailT60;
      break;
    }
    case M_TONAL: {
      const TonalP& p = kTonal[d.variant];
      s.ph[0] = s.ph[1] = 0.0f;
      s.f[0].set(p.bpHz * ratio * std::exp2((tone - 0.5f)), sr, p.bpK);
      s.f[0].reset();
      s.env[0] = 1.0f;
      s.envBase[0] = p.t60a;
      s.env[1] = 1.0f;
      s.envBase[1] = p.t60b;
      s.env[2] = 1.0f;
      s.envCoef[2] = tau(0.0008f, sr);
      break;
    }
    case M_NOISEPERC: {
      const NoisePercP& p = kNoisePerc[d.variant];
      s.f[0].set(p.hz * ratio * std::exp2((tone - 0.5f) * 1.5f), sr, p.k);
      s.f[0].reset();
      s.env[0] = 0.0f;
      s.z[0] = p.attack > 0.0f ? 1.0f / maxf(p.attack * sr, 1.0f) : 1.0f;
      s.z[1] = 0.0f;  // attack done flag
      s.envBase[1] = p.t60;
      s.env[1] = 1.0f;
      break;
    }
    case M_SUPERSAW:
      if (!wasStarted)
        for (int i = 0; i < 7; ++i) s.ph[i] = s.noise.uni();
      break;
    case M_FM:
    case M_SINE:
    case M_RING:
    case M_FOLD:
      s.ph[0] = s.ph[1] = 0.0f;
      s.z[0] = 0.0f;
      break;
    case M_BELL:
      s.ph[0] = s.ph[1] = s.ph[2] = 0.0f;
      s.env[0] = 1.0f;
      s.envCoef[0] = t60(1.4f, sr);
      break;
    case M_PLUCK: {
      // excitation: noise burst low-passed by brightness (edit * velocity)
      const float bright = clampf(tone * (0.6f + 0.4f * vel), 0.02f, 1.0f);
      s.z[1] = 0.25f + 0.74f * bright;  // loop LP coefficient
      setFrequency(freqHz, pitchRatio);
      const int len = static_cast<int>(s.ksLen) + 2;
      float lp = 0.0f;
      const float a = 0.05f + 0.95f * bright * bright;
      const int size = static_cast<int>(s.ks.size());
      for (int i = 0; i < size; ++i) s.ks[static_cast<size_t>(i)] = 0.0f;
      float mean = 0.0f;
      for (int i = 0; i < len && i < size; ++i) {
        lp += (s.noise.next() - lp) * a;
        s.ks[static_cast<size_t>(i)] = lp;
        mean += lp;
      }
      mean /= static_cast<float>(len);
      for (int i = 0; i < len && i < size; ++i) s.ks[static_cast<size_t>(i)] = (s.ks[static_cast<size_t>(i)] - mean) * (1.4f / (0.3f + 0.7f * bright));
      s.ksW = len % size;
      s.z[0] = 0.0f;
      break;
    }
    case M_SAMPLE: {
      s.sData = nullptr;
      if (!sample || !sample->data || sample->frames <= 1 || (sample->channels != 1 && sample->channels != 2)) {
        s.active = false;
        break;
      }
      s.sData = sample->data;
      s.sFrames = sample->frames;
      s.sCh = sample->channels;
      s.sRate = (sample->sampleRate > 1000.0 && sample->sampleRate < 1.0e6) ? sample->sampleRate : 48000.0;
      int end = sample->end;
      if (end <= 0 || end > s.sFrames) end = s.sFrames;
      int start = clampi(sample->start, 0, end - 1);
      if (end - start < 2) {
        s.active = false;
        s.sData = nullptr;
        break;
      }
      s.sStart = start;
      s.sEnd = end;
      s.sLoop = (sample->loopStart >= start && sample->loopStart < end - 1) ? sample->loopStart : -1;
      s.sRoot = clampi(sample->rootNote, 0, 127);
      s.sGain = clampf(finiteOr(sample->gain, 1.0f), 0.0f, 8.0f);
      setFrequency(freqHz, pitchRatio);
      const float len = static_cast<float>(end - start);
      if (tone >= 0.5f) {
        const float off = clampf((tone - 0.5f) * 2.0f, 0.0f, 0.98f);
        s.dir = 1;
        s.pos = start + static_cast<double>(off * len);
        s.fade = off > 0.0f ? 0.0f : 1.0f;
      } else {
        const float off = clampf((0.5f - tone) * 2.0f, 0.0f, 0.98f);
        s.dir = -1;
        s.pos = static_cast<double>(end - 1) - static_cast<double>(off * len);
        s.fade = 0.0f;
      }
      s.fadeInc = 1.0f / maxf(0.002f * sr, 1.0f);
      break;
    }
    default:
      if (d.model >= M_V3_FIRST) initV3(s, d, wasActive, wasStarted);
      else if (d.model >= M_DRUMHEAD) initV21(s, d, vel, tone, ratio, wasStarted);
      break;
  }
  setDrumDecay(s.decay);
}

// ---------------------------------------------------------------- process
namespace osc_detail {

void runMembrane(OscState& s, const MembraneP& p, float* __restrict out, int n) { using namespace osc_detail;
  const float sr = s.sr;
  const float base = p.baseHz * s.ratio;
  const float gain = p.gain * s.vel;
  const float drive = p.drive;
  const float norm = 1.0f / fastTanh(drive);
  for (int i = 0; i < n; ++i) {
    const float hz = base * (1.0f + (s.z[0] - 1.0f) * s.env[1]);
    s.env[1] = flush(s.env[1] * s.envCoef[1]);
    const float body = sin2pi(s.ph[0]);
    s.ph[0] += minf(hz * s.invSr, 0.45f);
    if (s.ph[0] >= 1.0f) s.ph[0] -= 1.0f;
    if (s.t >= s.hold) s.env[0] = flush(s.env[0] * s.envCoef[0]);
    float y = fastTanh(drive * body * s.env[0]) * norm;
    // click: differentiated noise burst
    const float nz = s.noise.next();
    y += (nz - s.z[2]) * 0.5f * s.env[2] * s.z[1];
    s.z[2] = nz;
    s.env[2] = flush(s.env[2] * s.envCoef[2]);
    if (p.noise > 0.0f) {
      s.f[0].tick(nz);
      y += p.noise * 2.0f * s.f[0].bp * s.env[3];
      s.env[3] = flush(s.env[3] * s.envCoef[3]);
    }
    if (p.lpHz > 0.0f) {
      s.z[5] = flush(s.z[5] + (y - s.z[5]) * s.z[6]);
      y = s.z[5] * 1.4f;
    }
    if (p.crush > 0.0f) {
      s.z[4] += 9000.0f / sr;
      if (s.z[4] >= 1.0f) {
        s.z[4] -= 1.0f;
        s.z[3] = std::floor(y * 24.0f + 0.5f) * (1.0f / 24.0f);
      }
      y = s.z[3];
    }
    out[i] = y * gain;
    ++s.t;
  }
  (void)sr;
  if (s.t >= s.hold && s.env[0] < kSilent && (p.noise <= 0.0f || s.env[3] < kSilent)) s.active = false;
}

void runSnare(OscState& s, const SnareP& p, float* __restrict out, int n) { using namespace osc_detail;
  const float f1 = p.f1 * s.ratio * s.invSr, f2 = p.f2 * s.ratio * s.invSr;
  const float gain = s.vel;
  for (int i = 0; i < n; ++i) {
    const float pe = s.env[1];
    s.env[1] = flush(s.env[1] * s.envCoef[1]);
    const float s1 = sin2pi(s.ph[0]);
    s.ph[0] += minf(f1 * (1.0f + p.blip * pe), 0.45f);
    if (s.ph[0] >= 1.0f) s.ph[0] -= 1.0f;
    float body = s1;
    if (p.f2 > 0.0f) {
      body = 0.65f * s1 + 0.35f * sin2pi(s.ph[1]);
      s.ph[1] += minf(f2 * (1.0f + 0.6f * p.blip * pe), 0.45f);
      if (s.ph[1] >= 1.0f) s.ph[1] -= 1.0f;
    }
    body *= s.env[0];
    s.env[0] = flush(s.env[0] * s.envCoef[0]);
    if (p.drive > 1.0f) body = fastTanh(p.drive * body) / fastTanh(p.drive);
    s.f[0].tick(s.noise.next());
    s.z[1] = flush(s.z[1] + (s.f[0].hp - s.z[1]) * s.z[0]);
    const float nz = s.z[1] * s.env[2];
    s.env[2] = flush(s.env[2] * s.envCoef[2]);
    out[i] = gain * (s.z[2] * body + s.z[3] * nz);
    ++s.t;
  }
  if (s.env[0] < kSilent && s.env[2] < kSilent) s.active = false;
}

// Branch-free PolyBLEP square (pw 0.5) for lane-parallel evaluation: the six
// metal oscillators run as an 8-lane loop the compiler vectorises (SSE/wasm
// SIMD); identical to pulseBlep(ph, dt, 0.5) up to rounding.
PE_VEC_FN inline float squareBlepBF(float ph, float invDt) noexcept {
  // every candidate is computed unconditionally, then selected (if-convertible)
  const float sq = ph < 0.5f ? 1.0f : -1.0f;
  const float a = ph * invDt;                        // rising edge at 0
  const float b = (ph - 1.0f) * invDt;
  const float ra = a + a - a * a - 1.0f, rb = b * b + b + b + 1.0f;
  const float t2m = ph - 0.5f, t2p = ph + 0.5f;      // falling edge at 0.5
  const float t2 = t2m < 0.0f ? t2p : t2m;
  const float c = t2 * invDt;
  const float d = (t2 - 1.0f) * invDt;
  const float rc = c + c - c * c - 1.0f, rd = d * d + d + d + 1.0f;
  const float up = b > -1.0f ? rb : 0.0f;
  const float dn = d > -1.0f ? rd : 0.0f;
  return sq + (a < 1.0f ? ra : up) - (c < 1.0f ? rc : dn);
}

PE_VEC_FN void runMetal(OscState& s, const MetalP& p, float* __restrict out, int n) { using namespace osc_detail;
  alignas(16) float dts[8], inv[8], wgt[8];
  for (int k = 0; k < 8; ++k) {
    dts[k] = k < 6 ? minf(kMetalRatios[p.set][k] * p.baseHz * s.ratio * s.invSr, 0.45f) : 0.0f;
    inv[k] = k < 6 ? 1.0f / dts[k] : 0.0f;
    wgt[k] = k < 6 ? 1.0f : 0.0f;
  }
  const float metalGain = 1.0f - 0.85f * clampf(p.noise - 0.3f, 0.0f, 1.0f) / 0.7f;
  const float gain = p.gain * s.vel;
  float* ph = s.ph;
  for (int i = 0; i < n; ++i) {
    alignas(16) float sq[8];
    for (int k = 0; k < 8; ++k) {
      sq[k] = wgt[k] * squareBlepBF(ph[k], inv[k]);
      const float q = ph[k] + dts[k], qm = q - 1.0f;
      ph[k] = q >= 1.0f ? qm : q;
    }
    const float m = ((sq[0] + sq[1]) + (sq[2] + sq[3])) + ((sq[4] + sq[5]) + (sq[6] + sq[7]));
    const float src = m * (metalGain / 6.0f) + p.noise * 0.6f * s.noise.next();
    s.f[0].tickNF(src);
    s.f[1].tickNF(s.f[0].bp);
    float y = s.f[1].hp * s.env[0];
    if (p.bell > 0.0f) y += p.bell * 0.15f * (squareBlepBF(ph[3], inv[3]) + squareBlepBF(ph[4], inv[4])) * s.env[1];
    else y *= (1.0f + 0.5f * s.env[1]);
    s.env[0] = s.env[0] * s.envCoef[0];
    s.env[1] = s.env[1] * s.envCoef[1];
    out[i] = gain * y;
    ++s.t;
  }
  s.f[0].flushState();
  s.f[1].flushState();
  s.env[0] = flush(s.env[0]);
  s.env[1] = flush(s.env[1]);
  if (s.env[0] < kSilent) s.active = false;
}

void runClap(OscState& s, const ClapP& p, float* __restrict out, int n) { using namespace osc_detail;
  const float gain = p.gain * s.vel;
  for (int i = 0; i < n; ++i) {
    const int next = static_cast<int>(s.z[0]);
    if (next < p.bursts && s.t >= static_cast<int64_t>(p.spacing * static_cast<float>(next) * s.sr * (next == p.bursts - 1 ? 1.08f : 1.0f))) {
      s.env[0] = 1.0f;
      if (next == p.bursts - 1) s.env[1] = 1.0f;
      s.z[0] = static_cast<float>(next + 1);
    }
    const float env = s.env[0] + 0.6f * s.env[1];
    s.env[0] = flush(s.env[0] * s.envCoef[0]);
    s.env[1] = flush(s.env[1] * s.envCoef[1]);
    const float nz = s.noise.next();
    s.f[0].tick(nz);
    s.f[1].tick(nz);
    out[i] = gain * (s.f[0].bp + 0.3f * s.f[1].bp) * env;
    ++s.t;
  }
  if (static_cast<int>(s.z[0]) >= p.bursts && s.env[0] < kSilent && s.env[1] < kSilent) s.active = false;
}

void runTonal(OscState& s, const TonalP& p, float* __restrict out, int n) { using namespace osc_detail;
  const float d1 = minf(p.f1 * s.ratio * s.invSr, 0.45f), d2 = minf(p.f2 * s.ratio * s.invSr, 0.45f);
  const float gain = p.gain * s.vel;
  for (int i = 0; i < n; ++i) {
    float v;
    if (p.square) {
      v = 0.5f * (pulseBlep(s.ph[0], d1, 0.5f) + pulseBlep(s.ph[1], d2, 0.5f));
    } else {
      v = sin2pi(s.ph[0]) + (p.f2 > 0.0f ? 0.5f * sin2pi(s.ph[1]) : 0.0f);
    }
    adv(s.ph[0], d1);
    adv(s.ph[1], d2);
    const float nz = s.noise.next();
    v += p.click * nz * s.env[2];
    s.env[2] = flush(s.env[2] * s.envCoef[2]);
    s.f[0].tick(v);
    const float env = (1.0f - p.mixB) * s.env[0] + p.mixB * s.env[1];
    s.env[0] = flush(s.env[0] * s.envCoef[0]);
    s.env[1] = flush(s.env[1] * s.envCoef[1]);
    out[i] = gain * (0.6f * v + 0.8f * s.f[0].bp) * env;
    ++s.t;
  }
  if (s.env[0] < kSilent && s.env[1] < kSilent) s.active = false;
}

void runNoisePerc(OscState& s, const NoisePercP& p, float* __restrict out, int n) { using namespace osc_detail;
  const float gain = p.gain * s.vel;
  for (int i = 0; i < n; ++i) {
    float env;
    if (s.z[1] == 0.0f) {
      s.env[0] += s.z[0];
      if (s.env[0] >= 1.0f) {
        s.env[0] = 1.0f;
        s.z[1] = 1.0f;
      }
      env = s.env[0];
    } else {
      s.env[1] = flush(s.env[1] * s.envCoef[1]);
      env = s.env[1];
    }
    s.f[0].tick(s.noise.next());
    const float y = p.mode == 0 ? s.f[0].lp : (p.mode == 1 ? s.f[0].bp * s.f[0].k : s.f[0].hp);
    out[i] = gain * y * env;
    ++s.t;
  }
  if (s.z[1] != 0.0f && s.env[1] < kSilent) s.active = false;
}

void runSynth(OscState& s, int model, float* __restrict out, int n) { using namespace osc_detail;
  const float dt = minf(s.dt, 0.45f);
  // Settled edit smoother (next() would not change it): constant for the block,
  // skip the per-sample smoothing (bit-identical).
  const bool editConst = s.editS.cur + (s.editS.target - s.editS.cur) * s.editS.coef == s.editS.cur;
  auto editNext = [&s, editConst](OscState&) noexcept { return editConst ? s.editS.cur : s.editS.next(); };
  switch (model) {
    case M_SAW:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        if (--s.ctl <= 0) {  // detune ratio at control rate (exp2 is slow in wasm)
          s.ctl = 16;
          if (e != s.memoE) {  // unchanged edit -> same value (skip the exp2)
            s.memoE = e;
            s.z[2] = semis(e * 0.3f);
          }
        }
        const float a = sawBlep(s.ph[0], dt);
        adv(s.ph[0], dt);
        const float d2 = minf(dt * s.z[2], 0.45f);
        const float b = sawBlep(s.ph[1], d2);
        adv(s.ph[1], d2);
        const float mix = minf(e * 4.0f, 1.0f);
        out[i] = 0.8f * (a + mix * b) / (1.0f + 0.6f * mix);
      }
      break;
    case M_PULSE:
      for (int i = 0; i < n; ++i) {
        const float pw = 0.5f - 0.45f * editNext(s);
        out[i] = 0.7f * pulseBlep(s.ph[0], dt, pw);
        adv(s.ph[0], dt);
      }
      break;
    case M_TRI:
      for (int i = 0; i < n; ++i) {
        const float sk = minf(0.5f + 0.48f * editNext(s), 1.0f - 2.0f * dt);
        const float p = s.ph[0];
        const float v = p < sk ? (2.0f * p / sk - 1.0f) : (1.0f - 2.0f * (p - sk) / (1.0f - sk));
        out[i] = 0.9f * v;
        adv(s.ph[0], dt);
      }
      break;
    case M_SINE: {
      const float fbMax = minf(1.0f, 0.02f / maxf(dt, 1.0e-6f));
      for (int i = 0; i < n; ++i) {
        const float fb = 0.35f * editNext(s) * fbMax;
        const float v = sin2pi(s.ph[0] + fb * s.z[0]);
        s.z[0] = 0.5f * (s.z[0] + v);  // averaged feedback (stable)
        out[i] = 0.9f * v;
        adv(s.ph[0], dt);
      }
      break;
    }
    case M_SUPERSAW: {
      constexpr float kOff[7] = {-1.0f, -0.62f, -0.31f, 0.0f, 0.29f, 0.6f, 0.97f};
      float dk[7];
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        if (--s.ctl <= 0 || i == 0) {
          if (s.ctl <= 0) s.ctl = 16;
          if (e != s.memoE) {  // detune ratios cached in z[0..6] (exp2 only when the edit moves)
            s.memoE = e;
            const float spread = 0.05f + 0.75f * e * e;  // semitones
            for (int k = 0; k < 7; ++k) s.z[k] = semis(kOff[k] * spread);
          }
          for (int k = 0; k < 7; ++k) dk[k] = minf(dt * s.z[k], 0.45f);
        }
        const float side = 0.3f + 0.5f * e;
        float sum = 0.0f;
        for (int k = 0; k < 7; ++k) {
          sum += (k == 3 ? 1.0f : side) * sawBlep(s.ph[k], dk[k]);
          adv(s.ph[k], dk[k]);
        }
        out[i] = sum * (0.8f / (1.0f + 6.0f * side * 0.55f));
      }
      break;
    }
    case M_SYNC:
      for (int i = 0; i < n; ++i) {
        const float ratio = 1.0f + 7.0f * editNext(s);
        const float sdt = minf(dt * ratio, 0.45f);
        float cur = 0.0f;
        s.ph[0] += dt;          // master
        s.ph[1] += sdt;         // slave
        if (s.ph[0] >= 1.0f) {
          s.ph[0] -= 1.0f;
          const float x = s.ph[0] / dt;              // samples since reset (0..1)
          float before = s.ph[1] - x * sdt;          // slave phase at reset
          before -= std::floor(before);
          s.ph[1] = x * sdt;
          cur = 2.0f * s.ph[1] - 1.0f;
          const float h = -2.0f * before;            // saw value drop at reset
          blepStep(s.prevOut, cur, h, x);
        } else {
          if (s.ph[1] >= 1.0f) {
            s.ph[1] -= 1.0f;
            const float x = s.ph[1] / sdt;
            cur = 2.0f * s.ph[1] - 1.0f;
            blepStep(s.prevOut, cur, -2.0f, minf(x, 1.0f));
          } else {
            cur = 2.0f * s.ph[1] - 1.0f;
          }
        }
        out[i] = 0.75f * s.prevOut;
        s.prevOut = cur;
      }
      break;
    case M_RING:
      for (int i = 0; i < n; ++i) {
        const float r = 0.5f + 7.5f * editNext(s);
        const float d2 = minf(dt * r, 0.45f);
        const float c = sawBlep(s.ph[0], dt);
        const float m = sin2pi(s.ph[1]);
        adv(s.ph[0], dt);
        adv(s.ph[1], d2);
        out[i] = 0.8f * (0.85f * c * m + 0.15f * c);
      }
      break;
    case M_FM: {
      const float imax = maxf(0.0f, 0.42f / maxf(dt, 1.0e-6f) - 1.0f);
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        const float index = minf(e * 8.0f * (0.7f + 0.3f * s.vel), imax);
        const float m = sin2pi(s.ph[1]);
        const float v = sin2pi(s.ph[0] + index * m * (1.0f / kTwoPi));
        adv(s.ph[0], dt);
        adv(s.ph[1], dt);
        out[i] = 0.85f * v;
      }
      break;
    }
    case M_FOLD: {
      const float gmax = maxf(1.0f, (0.45f / maxf(dt, 1.0e-6f) - 2.0f) / 1.6f);
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        const float g = minf(1.0f + 7.0f * e * (0.7f + 0.3f * s.vel), gmax);
        const float v = sin2pi(0.25f * g * sin2pi(s.ph[0]));
        adv(s.ph[0], dt);
        out[i] = 0.85f * v;
      }
      break;
    }
    case M_PWM:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        const float rate = 0.4f + 5.0f * e;
        s.ph[1] += rate * s.invSr;
        if (s.ph[1] >= 1.0f) s.ph[1] -= 1.0f;
        // slow LFO (<= 5.4 Hz): sine every 16 samples, linear in between
        if (--s.ctl <= 0) {
          s.ctl = 16;
          const float m0 = sin2pi(s.ph[1]);
          s.z[3] = m0;
          s.z[4] = (sin2pi(s.ph[1] + 16.0f * rate * s.invSr) - m0) * (1.0f / 16.0f);
        } else {
          s.z[3] += s.z[4];
        }
        const float pw = 0.5f + (0.1f + 0.33f * e) * s.z[3];
        out[i] = 0.7f * pulseBlep(s.ph[0], dt, pw);
        adv(s.ph[0], dt);
      }
      break;
    case M_SUBSAW:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        const float a = sawBlep(s.ph[0], dt);
        adv(s.ph[0], dt);
        const float sub = pulseBlep(s.ph[1], 0.5f * dt, 0.5f);
        adv(s.ph[1], 0.5f * dt);
        out[i] = 0.75f * (a + e * 0.9f * sub) / (1.0f + 0.5f * e);
      }
      break;
    case M_ORGAN: {
      constexpr float kH[7] = {0.5f, 1.0f, 2.0f, 3.0f, 4.0f, 6.0f, 8.0f};
      constexpr float kA[7] = {0.6f, 1.0f, 0.7f, 0.3f, 0.1f, 0.0f, 0.0f};
      constexpr float kB[7] = {0.0f, 1.0f, 0.5f, 0.6f, 0.5f, 0.4f, 0.35f};
      // harmonics are multiples m = 1,2,4,6,8,12,16 of theta = 2 pi ph (ph runs
      // at f/2): one sin/cos pair + complex doubling instead of 7 sines;
      // partials above 0.45 fs get weight 0 (straight-line, no branches).
      float wA[7], wB[7];
      for (int k = 0; k < 7; ++k) {
        const bool ok = !(kH[k] * dt > 0.45f);
        wA[k] = ok ? kA[k] : 0.0f;
        wB[k] = ok ? kB[k] : 0.0f;
      }
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        const float hd = 0.5f * dt;  // phase runs at f/2
        const float s1 = sin2pi(s.ph[0]), c1 = cos2pi(s.ph[0]);
        const float c2 = c1 * c1 - s1 * s1, s2 = 2.0f * s1 * c1;
        const float c4 = c2 * c2 - s2 * s2, s4 = 2.0f * s2 * c2;
        const float s6 = s4 * c2 + c4 * s2;
        const float c8 = c4 * c4 - s4 * s4, s8 = 2.0f * s4 * c4;
        const float s12 = s8 * c4 + c8 * s4;
        const float s16 = 2.0f * s8 * c8;
        const float h[7] = {s1, s2, s4, s6, s8, s12, s16};
        float sum = 0.0f;
        for (int k = 0; k < 7; ++k) sum += lerp(wA[k], wB[k], e) * h[k];
        s.ph[0] += hd;
        if (s.ph[0] >= 1.0f) s.ph[0] -= 1.0f;
        out[i] = 0.32f * sum;
      }
      break;
    }
    case M_BELL: {
      const float d2 = minf(dt * 3.5f, 0.45f);
      const float imax = maxf(0.0f, 0.42f / maxf(dt, 1.0e-6f) - 3.5f) / 3.5f;
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        const float index = minf((0.8f + 4.0f * e) * (0.5f + 0.5f * s.vel) * s.env[0], imax);
        s.env[0] = flush(s.env[0] * s.envCoef[0]);
        const float m = sin2pi(s.ph[1]);
        const float v = sin2pi(s.ph[0] + index * m * (1.0f / kTwoPi));
        const float d3 = minf(dt * 2.76f, 0.45f);
        const float p2 = sin2pi(s.ph[2]) * 0.25f * (0.3f + s.env[0]);
        adv(s.ph[0], dt);
        adv(s.ph[1], d2);
        adv(s.ph[2], d3);
        out[i] = 0.75f * (v + p2);
      }
      break;
    }
    case M_PLUCK: {
      const int size = static_cast<int>(s.ks.size());
      if (size < 8) {
        std::fill(out, out + n, 0.0f);
        break;
      }
      const float c = s.z[1];
      const float fb = 0.9985f - 0.002f * (1.0f - s.editS.cur);
      for (int i = 0; i < n; ++i) {
        float rp = static_cast<float>(s.ksW) - s.ksLen;
        while (rp < 0.0f) rp += static_cast<float>(size);
        const int i0r = static_cast<int>(rp);
        const float fr = rp - static_cast<float>(i0r);
        const int i0 = i0r >= size ? i0r - size : i0r;  // rp may round up to exactly size
        const int i1 = (i0 + 1 >= size) ? 0 : i0 + 1;
        const float y = s.ks[static_cast<size_t>(i0)] + fr * (s.ks[static_cast<size_t>(i1)] - s.ks[static_cast<size_t>(i0)]);
        s.z[0] = flush(s.z[0] + (y - s.z[0]) * c);
        s.ks[static_cast<size_t>(s.ksW)] = s.z[0] * fb;
        if (++s.ksW >= size) s.ksW = 0;
        out[i] = 0.65f * y;
      }
      break;
    }
    case M_VOWEL:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        if (--s.ctl <= 0) {
          s.ctl = 16;
          if (e != s.memoE) {
            s.memoE = e;
            const float pos = e * 3.999f;
            const int v0 = static_cast<int>(pos);
            const float fr = pos - static_cast<float>(v0);
            for (int k = 0; k < 3; ++k) {
              const float hz = lerp(kFormants[v0][k], kFormants[v0 + 1][k], fr);
              s.f[k].set(hz, s.sr, k == 0 ? 0.25f : 0.18f);
            }
          }
        }
        const float src = sawBlep(s.ph[0], dt);
        adv(s.ph[0], dt);
        s.f[0].tick(src);
        s.f[1].tick(src);
        s.f[2].tick(src);
        out[i] = 1.6f * (s.f[0].bp * s.f[0].k + 0.7f * s.f[1].bp * s.f[1].k + 0.4f * s.f[2].bp * s.f[2].k) + 0.05f * src;
      }
      break;
    case M_WHITE:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        if (--s.ctl <= 0) {
          s.ctl = 16;
          if (e != s.memoE) {
            s.memoE = e;
            s.z[1] = lpAlpha(250.0f * std::exp2((1.0f - e) * 6.5f), s.sr);
          }
        }
        s.z[0] = flush(s.z[0] + (s.noise.next() - s.z[0]) * s.z[1]);
        out[i] = 0.6f * s.z[0] * (1.0f + 2.0f * e);
      }
      break;
    case M_PINK:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        if (--s.ctl <= 0) {
          s.ctl = 16;
          if (e != s.memoE) {
            s.memoE = e;
            s.z[5] = lpAlpha(250.0f * std::exp2((1.0f - e) * 6.5f), s.sr);
          }
        }
        const float w = s.noise.next();
        // Paul Kellet's economy pink filter
        s.z[0] = flush(0.99765f * s.z[0] + w * 0.0990460f);
        s.z[1] = flush(0.96300f * s.z[1] + w * 0.2965164f);
        s.z[2] = flush(0.57000f * s.z[2] + w * 1.0526913f);
        const float pink = (s.z[0] + s.z[1] + s.z[2] + w * 0.1848f) * 0.25f;
        s.z[4] = flush(s.z[4] + (pink - s.z[4]) * s.z[5]);
        out[i] = 0.5f * s.z[4] * (1.0f + 1.2f * e);
      }
      break;
    case M_DIGITAL:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        // 15-bit LFSR clocked at a pitch-relative rate; edit > 0.5 = short
        // (metallic, tonal) mode, edit sets the clock multiplier.
        if (e != s.memoE || s.freq != s.memoF) {
          s.memoE = e;
          s.memoF = s.freq;
          s.z[2] = minf(s.freq * 8.0f * std::exp2((e - 0.5f) * 6.0f), s.sr) * s.invSr;
        }
        const float rate = s.z[2];
        s.ph[0] += rate;
        while (s.ph[0] >= 1.0f) {
          s.ph[0] -= 1.0f;
          uint32_t r = static_cast<uint32_t>(s.z[0]);
          if (r == 0) r = 1;
          const uint32_t tap = e > 0.5f ? 6u : 1u;
          const uint32_t bit = (r ^ (r >> tap)) & 1u;
          r = (r >> 1) | (bit << 14);
          s.z[0] = static_cast<float>(r);
          s.z[1] = (r & 1u) ? 0.5f : -0.5f;
        }
        out[i] = s.z[1];
      }
      break;
    case M_TUNEDNOISE:
      for (int i = 0; i < n; ++i) {
        const float e = editNext(s);
        if (--s.ctl <= 0) {
          s.ctl = 16;
          if (e != s.memoE || s.freq != s.memoF) {
            s.memoE = e;
            s.memoF = s.freq;
            const float k = 0.6f * std::exp2(-e * 5.0f);  // 0.6 .. 0.019
            s.f[0].set(s.freq, s.sr, k);
            s.z[1] = 2.0f / std::sqrt(k);
          }
        }
        s.f[0].tick(s.noise.next());
        out[i] = 0.9f * fastTanh(s.f[0].bp * s.f[0].k * s.z[1]);
      }
      break;
    default:
      std::fill(out, out + n, 0.0f);
      break;
  }
}

inline float sampleAt(const OscState& s, int idx, int ch) noexcept {
  idx = clampi(idx, s.sStart, s.sEnd - 1);
  return s.sData[static_cast<size_t>(idx) * static_cast<size_t>(s.sCh) + static_cast<size_t>(ch)];
}

void runSample(OscState& s, float* outL, float* outR, int n) { using namespace osc_detail;
  int i = 0;
  if (!s.sData) {
    s.active = false;
  } else {
    const float g = s.sGain * s.vel;
    const double start = s.sStart, end = s.sEnd;
    const double loopLen = s.sLoop >= 0 ? (end - s.sLoop) : 0.0;
    const float fadeLen = maxf(0.0015f * s.sr, 1.0f);
    for (; i < n; ++i) {
      const bool looping = s.sLoop >= 0 && s.gate;
      if (s.dir > 0) {
        if (s.pos >= end) {
          if (looping) {
            while (s.pos >= end) s.pos -= loopLen;
          } else {
            s.active = false;
            break;
          }
        }
      } else {
        if (looping && s.pos < s.sLoop) {
          while (s.pos < s.sLoop) s.pos += loopLen;
        } else if (s.pos < start) {
          s.active = false;
          break;
        }
      }
      const int i0 = static_cast<int>(std::floor(s.pos));
      const float fr = static_cast<float>(s.pos - i0);
      float env = s.fade;
      if (s.fade < 1.0f) s.fade = minf(1.0f, s.fade + s.fadeInc);
      if (!looping) {
        const double remain = s.dir > 0 ? (end - s.pos) / s.inc : (s.pos - start) / s.inc;
        if (remain < fadeLen) env *= static_cast<float>(remain) / fadeLen;
      }
      const float l = hermite(sampleAt(s, i0 - 1, 0), sampleAt(s, i0, 0), sampleAt(s, i0 + 1, 0), sampleAt(s, i0 + 2, 0), fr);
      float r = l;
      if (s.sCh == 2)
        r = hermite(sampleAt(s, i0 - 1, 1), sampleAt(s, i0, 1), sampleAt(s, i0 + 1, 1), sampleAt(s, i0 + 2, 1), fr);
      outL[i] = l * g * env;
      outR[i] = r * g * env;
      s.pos += s.inc * s.dir;
    }
  }
  for (; i < n; ++i) outL[i] = outR[i] = 0.0f;
}

}  // namespace osc_detail

void Oscillator::process(float* outL, float* outR, int n) { using namespace osc_detail;
  auto& s = s_;
  if (n <= 0) return;
  if (!s.active) {
    // keep fading a pending de-click offset
    for (int i = 0; i < n; ++i) {
      outL[i] = outR[i] = s.declick;
      s.declick = flush(s.declick * s.declickCoef);
    }
    s.lastOut = 0.0f;
    return;
  }
  const OscDef& d = kOsc[s.type];
  bool stereo = false;
  switch (d.model) {
    case M_MEMBRANE: runMembrane(s, kMembrane[d.variant], outL, n); break;
    case M_SNARE: runSnare(s, kSnare[d.variant], outL, n); break;
    case M_METAL: runMetal(s, kMetal[d.variant], outL, n); break;
    case M_CLAP: runClap(s, kClap[d.variant], outL, n); break;
    case M_TONAL: runTonal(s, kTonal[d.variant], outL, n); break;
    case M_NOISEPERC: runNoisePerc(s, kNoisePerc[d.variant], outL, n); break;
    case M_SAMPLE:
      runSample(s, outL, outR, n);
      stereo = true;
      break;
    case M_AUDIOIN:
      if (s.inL) {
        std::memcpy(outL, s.inL, sizeof(float) * static_cast<size_t>(n));
        if (s.inR) std::memcpy(outR, s.inR, sizeof(float) * static_cast<size_t>(n));
        else std::memcpy(outR, s.inL, sizeof(float) * static_cast<size_t>(n));
      } else {
        std::fill(outL, outL + n, 0.0f);
        std::fill(outR, outR + n, 0.0f);
      }
      stereo = true;
      break;
    default:
      if (d.model >= M_V3_FIRST) {
        runV3(s, d, outL, outR, n);
        stereo = s.stereo;
      } else if (d.model >= M_DRUMHEAD) {
        runV21(s, d, outL, n);
      } else {
        runSynth(s, d.model, outL, n);
      }
      break;
  }
  if (s.declick != 0.0f) {
    for (int i = 0; i < n; ++i) {
      outL[i] += s.declick;
      if (stereo) outR[i] += s.declick;
      s.declick = flush(s.declick * s.declickCoef);
    }
  }
  if (!stereo) std::memcpy(outR, outL, sizeof(float) * static_cast<size_t>(n));
  s.lastOut = outL[n - 1];
}

}  // namespace dsp
}  // namespace pe
