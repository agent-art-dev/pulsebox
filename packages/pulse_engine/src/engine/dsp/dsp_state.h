// dsp_state.h — PRIVATE state of the dsp_api.h classes. The core embeds the
// classes by value, so the complete types must be visible; nothing in here is
// part of the contract and may change at any time.
#pragma once

#include <cstdint>
#include <vector>

#include "dsp_util.h"

namespace pe {
namespace dsp {
struct SampleView;
namespace detail {

/// 2x halfband decimator history (v3 oversampled models / tube stage).
struct Halfband {
  float h[96] = {};  // doubled ring (contiguous reads)
  int pos = 0;
  void clear() noexcept {
    for (float& v : h) v = 0.0f;
    pos = 0;
  }
};

struct OscState {
  float sr = 48000.0f, invSr = 1.0f / 48000.0f;
  int type = 0, cat = 7;
  bool active = false, oneShot = false, gate = false, started = false;
  float freq = 440.0f, ratio = 1.0f, vel = 1.0f, edit = 0.5f, decay = 1.0f;
  du::Smooth editS;      // smoothed edit (synth models)
  float dt = 0.01f;      // phase increment (pitched models)
  float ph[8] = {};      // oscillator phases
  float z[8] = {};       // misc model state
  float env[4] = {};     // envelopes (meaning per model)
  float envBase[4] = {}; // base T60 (s) of each envelope (scaled by decay)
  float envCoef[4] = {}; // per-sample multipliers
  int64_t t = 0;         // samples since note on
  int64_t hold = 0;      // samples before amp decay starts
  du::Svf f[3];
  du::Noise noise;
  float prevOut = 0.0f;  // one-sample delay for BLEP-corrected sync
  float lastOut = 0.0f, declick = 0.0f, declickCoef = 0.99f;  // retrigger de-click
  int ctl = 0;           // control-rate countdown
  float memoE = -1.0f, memoF = -1.0f;  // edit / pitch the cached control values were derived from
  // v2.1 models: generic per-model memory (modal rotators, grains, formants ...)
  float m[112] = {};
  uint32_t lfsr = 1;
  const float* wt = nullptr;  // wavetable set (shared, built once in prepare)
  // Karplus-Strong delay line (allocated in prepare)
  std::vector<float> ks;
  int ksW = 0;
  float ksLen = 100.0f;
  // Sample playback (copy of the SampleView fields at note on)
  const float* sData = nullptr;
  int32_t sFrames = 0, sCh = 1, sStart = 0, sEnd = 0, sLoop = -1, sRoot = 60;
  float sGain = 1.0f;
  double sRate = 48000.0;
  double pos = 0.0, inc = 1.0;
  int dir = 1;
  float fade = 1.0f, fadeInc = 0.0f;
  // Audio in
  const float* inL = nullptr;
  const float* inR = nullptr;
  // v3
  int wave = 0, waveReq = 0;   // latched / requested WAVE
  float edit2 = 0.5f;
  du::Smooth edit2S;
  const SampleView* rom = nullptr;
  int romN = 0;
  bool stereo = false;         // model wrote distinct L/R this block
  Halfband hb[2];              // 2x oversampling decimators (L, R)
  float v3[96] = {};           // per-model memory of the v3 models
};

struct FilterState {
  float sr = 48000.0f;
  int type = 0;
  float cutHz = 20000.0f, res = 0.0f;
  float g0 = 0.1f, g1 = 0.1f;  // block ramp of the warped cutoff
  float k = 1.4f, kTarget = 1.4f;
  bool fresh = true;
  du::Svf a[2], b[2];          // stage 1 / stage 2, per channel
  float lad[2][4] = {};        // ladder states per channel
  float one[2] = {};           // one-pole states
  std::vector<float> comb[2];
  int combW = 0;
  float combDelay = 100.0f, combDelayTarget = 100.0f, combFb = 0.0f, combDamp[2] = {};
  // v2.1: mono fast path (both channels' states identical -> process one)
  bool mono = true;
  du::Svf c[2];                // stage 3 (LPF 36dB, formant)
  float fg0[3] = {}, fg1[3] = {};  // per-formant warped cutoffs (ramped)
  float p0 = 0.0f, p1 = 0.0f;  // extra ramped parameter (peak gain, phaser coef ...)
  float aux[2][8] = {};        // misc per-channel state (phaser stages, ladder HP ...)
  // v3 drive (pre-filter saturation)
  float drive = 0.0f, driveCur = 0.0f;
  float dX1[2] = {}, dF1[2] = {};  // ADAA state per channel
  float dLp[2] = {};               // post-shaper tone state
};

struct IfxState {
  float sr = 48000.0f;
  int maxBlock = 256;
  int type = 0;
  float bpm = 120.0f;
  du::Smooth edit;
  float z[2][8] = {};          // per-channel misc state
  float g[8] = {};             // shared misc state
  float lfo = 0.0f, lfo2 = 0.0f;
  du::Svf s[2][4];
  du::Noise noise;
  std::vector<float> buf[2];   // modulated delay / stutter / reverse / grain buffer
  int bufSize = 0, w = 0;
  int64_t count = 0;
  // v2.1
  int oldCap = 0;              // v2 stutter slice cap (0.30 s) - keeps its sound
  bool mono = true;            // mono fast path (channel states identical)
  float memoE = -1.0f;         // edit value the memo[] parameters were derived from
  float memo[6] = {};
  float aux[2][16] = {};       // per-channel state of the v2.1 types
  float gx[16] = {};           // shared state of the v2.1 types
};

struct MfxState {
  float sr = 48000.0f;
  int maxBlock = 256;
  int type = 0, pendingType = 0;
  bool on = false;
  float bpm = 120.0f;
  float x = 0.5f, y = 0.5f;
  du::Smooth xs, ys, onMix, typeFade;
  du::Smooth delayT;           // smoothed delay time in samples
  float z[2][8] = {};
  float g[16] = {};
  float lfo = 0.0f, lfo2 = 0.0f;
  du::Svf s[2][4];
  du::Noise noise;
  // big delay line (delays, roll/freeze capture)
  std::vector<float> dl[2];
  int dlSize = 0, dlW = 0;
  // pitch shifter line
  std::vector<float> ps[2];
  int psSize = 0, psW = 0;
  float psPhase = 0.0f;
  // reverb (FDN, 8 lines + input diffusers)
  std::vector<float> rv[8];
  int rvLen[8] = {}, rvW[8] = {};
  float rvLp[8] = {};
  std::vector<float> ap[4];
  int apLen[4] = {}, apW[4] = {};
  float rvMod = 0.0f;
  // roll / freeze
  int64_t rollT = 0;
  int rollStart = 0;
  bool rollActive = false;
  float grainPh[2] = {}, grainPos[2] = {};
  int64_t sinceOnset = 0;
  float duckEnv = 0.0f, detEnv = 0.0f, detPrev = 0.0f;
  float rvGain[8] = {}, rvA = 0.5f, rvT60 = -1.0f;
  int rvMax = 0;
  bool frozen = false, armed = false;
  int freezePoint = 0;
  float grainStart[2] = {};
  float tapeD = 1000.0f;
  int ctl = 0;
  // v2.1
  std::vector<float> sp[2];    // spring reverb lines
  int spSize = 0, spW = 0;
  float ap2[2][12] = {};       // spring dispersion all-pass states
  double tapePos = 0.0;        // tape stop / vinyl brake read head (samples, absolute)
  int64_t tapeWrite = 0;       // absolute write counter for the read head
  float tapeV = 1.0f, tapeT = 0.0f, tapeLp[2] = {};
  float gr[8][6] = {};         // granular cloud grains
  float gateEnv = 0.0f, gateHold = 0.0f;
  // v3
  const float* chainL = nullptr;
  const float* chainR = nullptr;
  float v3[2][16] = {};        // per-channel state of the v3 types
  float v3g[16] = {};          // shared state of the v3 types
  // idle skip (core perf, no sound change): a delay-family slot whose whole
  // state is provably zero skips process() while its input is silent (or it is
  // off). quietRun = consecutive frames whose delay-line writes were all zero.
  bool idleSkip = true;
  bool quiet = false;
  int quietType = -1;
  float quietBpm = 0.0f;
  int64_t quietRun = 0;
  int64_t skippedBlocks = 0;
};

struct TubeState {
  float sr = 48000.0f;
  int maxBlock = 256;
  bool on = false;
  du::Smooth gainS;
  float gain = 0.3f;
  Halfband up1[2], up2[2], dn1[2], dn2[2];  // 4x: two cascaded 2x stages
  float st[2][8] = {};         // per-channel triode stage state (bias caps, tone)
  float env = 0.0f;            // compression envelope (linked)
  float meter = 0.0f;
  float dcX[2] = {}, dcY[2] = {};
  float dcR = 0.999f;
  float mixCur = 0.0f, mixStep = 1.0f / 480.0f;  // linear 10 ms on/off ramp
  float dry[2][64] = {};       // dry path delayed by the resampler latency
  int dryW = 0;
};

struct BpmState {
  float sr = 48000.0f;
  int state = 0;
  float minBpm = 60.0f, maxBpm = 200.0f;
  // front end
  int hop = 256;
  int hopFill = 0;
  du::Svf band[4];
  float bandAcc[4] = {}, bandPrev[4] = {};
  float dcPrev = 0.0f, dcOut = 0.0f;
  // onset envelope
  std::vector<float> onset;
  int maxFrames = 0, frames = 0, target = 0;
  float frameRate = 187.5f;
  // analysis (incremental)
  std::vector<float> acf;      // by lag
  std::vector<float> work;     // normalised onset
  int phase = 0;               // analysis step
  int cursor = 0;
  int minLag = 0, maxLag = 0;
  float resultBpm = 0.0f, conf = 0.0f;
};

}  // namespace detail
}  // namespace dsp
}  // namespace pe
