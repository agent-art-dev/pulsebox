// dsp_bpm.cpp — auto BPM detector (v3).
//
// Front end (per sample, O(1)): 4 bands (LP 150 Hz, BP 600 Hz, BP 2.5 kHz,
// HP 6 kHz); per hop (~5.3 ms, ~190 frames/s) the log band energies are
// differenced and half-wave rectified -> onset strength (spectral-flux-like).
// Analysis (after `seconds` of input, spread over the following blocks, at
// most one bounded slice per process() call):
//   1. detrend (subtract a 0.4 s moving average), rectify, normalise
//   2. autocorrelation for lags up to 4 beat periods of the slowest tempo
//   3. comb score per tempo (0.25 BPM grid): ACF at 1..4 beat multiples plus the
//      half beat, x a log-normal tempo prior (centre 120 BPM, sigma 1.5 oct)
//   4. metre check (3:2): a dotted-rhythm candidate wins only with a close comb
//      score and a >= 15 % stronger beat pulse
//   5. octave decision: from the slowest octave in range, double while the
//      half-beat onsets are >= 60 % of the beat onsets (the pulse is faster)
//   6. refinement: pulse-train correlation over the whole buffer for +-1.2 BPM in
//      0.02 BPM steps (fractional lags, best phase) -> 0.1 BPM resolution
//   7. confidence = normalised ACF at the beat (or 2 beats); < 0.18 or
//      silence -> FAILED
// Known limits: half-time grooves report double time; syncopated breakbeats
// with dense 8th hats at the slow end of the range may report double time.
#include "dsp_api.h"

#include <algorithm>
#include <cmath>
#ifdef PE_BPM_DEBUG
#include <cstdio>
#endif

namespace pe {
namespace dsp {
namespace bpm_detail {

using namespace du;
using detail::BpmState;

enum Phase { P_DETREND = 0, P_ACF = 1, P_SCORE = 2, P_REFINE = 3, P_DONE = 4 };
constexpr int kAcfChunk = 24;     // lags per process() call
constexpr int kScoreChunk = 160;  // tempo candidates per call

inline float acfAt(const BpmState& s, float lag) noexcept {
  const int i = static_cast<int>(lag);
  if (i < 0 || i + 1 >= static_cast<int>(s.acf.size())) return 0.0f;
  const float fr = lag - static_cast<float>(i);
  return s.acf[static_cast<size_t>(i)] + fr * (s.acf[static_cast<size_t>(i + 1)] - s.acf[static_cast<size_t>(i)]);
}
inline float onsetAt(const BpmState& s, float t) noexcept {
  const int i = static_cast<int>(t);
  if (i < 0 || i + 1 >= s.frames) return 0.0f;
  const float fr = t - static_cast<float>(i);
  return s.work[static_cast<size_t>(i)] + fr * (s.work[static_cast<size_t>(i + 1)] - s.work[static_cast<size_t>(i)]);
}
inline float prior(float bpm) noexcept {
  const float o = std::log2(bpm / 120.0f) / 1.5f;
  return std::exp(-0.5f * o * o);
}
// Mean onset strength on the beats (best phase) and on the half beats of that phase.
inline void beatHalf(const BpmState& s, float bpm, float& beat, float& half) noexcept {
  const float T = 60.0f * s.frameRate / bpm;
  constexpr int phases = 24;
  beat = half = 0.0f;
  for (int p = 0; p < phases; ++p) {
    const float ph = T * static_cast<float>(p) / static_cast<float>(phases);
    float a = 0.0f, h = 0.0f;
    int n = 0;
    for (float t = ph; t < static_cast<float>(s.frames - 2); t += T, ++n) {
      a += maxf(onsetAt(s, t - 1.0f), maxf(onsetAt(s, t), onsetAt(s, t + 1.0f)));
      h += maxf(onsetAt(s, t + 0.5f * T - 1.0f), maxf(onsetAt(s, t + 0.5f * T), onsetAt(s, t + 0.5f * T + 1.0f)));
    }
    if (n > 0 && a / n > beat) {
      beat = a / n;
      half = h / n;
    }
  }
}

// comb score of a tempo (lag-domain, ACF based)
inline float combScore(const BpmState& s, float bpm) noexcept {
  const float T = 60.0f * s.frameRate / bpm;
  return acfAt(s, T) + 0.75f * acfAt(s, 2.0f * T) + 0.5f * acfAt(s, 3.0f * T) + 0.5f * acfAt(s, 4.0f * T) +
         0.35f * acfAt(s, 0.5f * T);
}
// pulse-train correlation with the best phase: mean onset strength on the
// beats (+ 1/4 weight on the half beats). Used for the fine refinement and for
// the octave / metre decision between related candidates.
inline float pulseScore(const BpmState& s, float bpm, int phases = 24) noexcept {
  const float T = 60.0f * s.frameRate / bpm;
  float best = 0.0f;
  for (int p = 0; p < phases; ++p) {
    const float ph = T * static_cast<float>(p) / static_cast<float>(phases);
    float acc = 0.0f;
    int beats = 0;
    for (float t = ph; t < static_cast<float>(s.frames - 2); t += T, ++beats) acc += onsetAt(s, t) + 0.25f * onsetAt(s, t + 0.5f * T);
    best = maxf(best, acc / static_cast<float>(beats > 0 ? beats : 1));
  }
  return best;
}

// Score storage reuses s.acf beyond the lag range: scores live in a separate
// region of s.work (after the onset frames) -> see prepare() sizing.
constexpr float kGrid = 0.25f;

void analyseSlice(BpmState& s) noexcept {
  const int F = s.frames;
  switch (s.phase) {
    case P_DETREND: {
      // 0.4 s moving average, rectify; also the total energy (silence check)
      const int W = std::max(4, static_cast<int>(0.4f * s.frameRate));
      double run = 0.0;
      int cnt = 0;
      float energy = 0.0f;
      for (int i = 0; i < F; ++i) {
        run += s.onset[static_cast<size_t>(i)];
        ++cnt;
        if (i >= W) {
          run -= s.onset[static_cast<size_t>(i - W)];
          --cnt;
        }
        const int c = i - W / 2;  // centred average
        if (c >= 0) s.work[static_cast<size_t>(c)] = maxf(0.0f, s.onset[static_cast<size_t>(c)] - static_cast<float>(run / cnt));
      }
      for (int c = std::max(0, F - W / 2); c < F; ++c)
        s.work[static_cast<size_t>(c)] = maxf(0.0f, s.onset[static_cast<size_t>(c)] - static_cast<float>(run / std::max(cnt, 1)));
      for (int i = 0; i < F; ++i) energy += s.work[static_cast<size_t>(i)];
      if (!(energy > 1.0e-3f * static_cast<float>(F) * 0.01f) || energy < 0.05f) {
        s.conf = 0.0f;
        s.state = BpmDetector::FAILED;
        s.phase = P_DONE;
        return;
      }
      const float inv = static_cast<float>(F) / energy;
      for (int i = 0; i < F; ++i) s.work[static_cast<size_t>(i)] *= inv;  // mean 1
      s.cursor = 0;
      s.phase = P_ACF;
      break;
    }
    case P_ACF: {
      const int L = static_cast<int>(s.acf.size());
      const int end = std::min(L, s.cursor + kAcfChunk);
      for (int lag = s.cursor; lag < end; ++lag) {
        float acc = 0.0f;
        for (int i = lag; i < F; ++i) acc += s.work[static_cast<size_t>(i)] * s.work[static_cast<size_t>(i - lag)];
        s.acf[static_cast<size_t>(lag)] = lag < F ? acc / static_cast<float>(F - lag) : 0.0f;
      }
      s.cursor = end;
      if (end >= L) {
        // remove the mean-squared baseline (ACF of a mean-1 signal ~ 1 at large lags)
        float base = 0.0f;
        int nb = 0;
        for (int lag = s.minLag / 2; lag < L; ++lag) {
          base += s.acf[static_cast<size_t>(lag)];
          ++nb;
        }
        base /= static_cast<float>(std::max(nb, 1));
        for (int lag = 0; lag < L; ++lag) s.acf[static_cast<size_t>(lag)] = maxf(0.0f, s.acf[static_cast<size_t>(lag)] - base);
        s.cursor = 0;
        s.phase = P_SCORE;
      }
      break;
    }
    case P_SCORE: {
      // scores stored after the onset frames in s.work
      const int N = static_cast<int>((s.maxBpm - s.minBpm) / kGrid) + 1;
      float* sc = s.work.data() + s.maxFrames;
      const int end = std::min(N, s.cursor + kScoreChunk);
      for (int k = s.cursor; k < end; ++k) sc[k] = combScore(s, s.minBpm + kGrid * static_cast<float>(k));
      s.cursor = end;
      if (end < N) break;
      // best with prior
      int bi = 0;
      float bv = -1.0f, sum = 0.0f;
      for (int k = 0; k < N; ++k) {
        const float bpm = s.minBpm + kGrid * static_cast<float>(k);
        const float v = sc[k] * prior(bpm);
        sum += sc[k];
        if (v > bv) {
          bv = v;
          bi = k;
        }
      }
      float best = s.minBpm + kGrid * static_cast<float>(bi);
      // metre check (3:2): a dotted-rhythm candidate only wins when its comb
      // score is close AND its beat pulse is clearly stronger (half beats at 1/4)
      {
        const float sb = combScore(s, best);
        const float pb = pulseScore(s, best, 16);
        for (float r : {1.5f, 2.0f / 3.0f}) {
          const float c = best * r;
          if (c < s.minBpm || c > s.maxBpm) continue;
          float cc = c, cv = -1.0f;
          for (float b2 = c * 0.98f; b2 <= c * 1.02f; b2 += kGrid) {
            const float v2 = combScore(s, b2);
            if (v2 > cv) {
              cv = v2;
              cc = b2;
            }
          }
#ifdef PE_BPM_DEBUG
          std::fprintf(stderr, "   best %.1f comb %.2f pulse %.2f | cand %.1f comb %.2f pulse %.2f\n", best, sb, pb, cc, cv, pulseScore(s, cc, 16));
#endif
          if (cv * prior(cc) > 0.9f * sb * prior(best) && pulseScore(s, cc, 16) > 1.15f * pb) {
            best = cc;
            break;
          }
        }
      }
      // octave decision: start at the slowest octave in range and double while
      // the half beats are about as strong as the beats (= the pulse is faster)
      {
        float c = best;
        while (c * 0.5f >= s.minBpm) c *= 0.5f;
        for (;;) {
          float bt, hf;
          beatHalf(s, c, bt, hf);
#ifdef PE_BPM_DEBUG
          std::fprintf(stderr, "   oct %.1f beat %.3f half %.3f\n", c, bt, hf);
#endif
          if (c * 2.0f > s.maxBpm || hf < 0.6f * bt) break;
          c *= 2.0f;
        }
        // snap to the local comb maximum of the chosen octave
        float cc = c, cv = -1.0f;
        for (float b2 = c * 0.99f; b2 <= c * 1.01f; b2 += kGrid) {
          const float v2 = combScore(s, b2);
          if (v2 > cv) {
            cv = v2;
            cc = b2;
          }
        }
        best = cc;
      }
      // confidence: normalised autocorrelation at the beat (or 2 beats)
      const float T = 60.0f * s.frameRate / best;
      const float a0 = maxf(s.acf[0], 1.0e-6f);
      const float rho = maxf(acfAt(s, T), acfAt(s, 2.0f * T)) / a0;
      (void)sum;
      s.conf = clampf((rho - 0.08f) / 0.3f, 0.0f, 1.0f);
      s.resultBpm = best;
      s.phase = P_REFINE;
      break;
    }
    case P_REFINE: {
      const float c = s.resultBpm;
      float bb = c, bv = -1.0f;
      for (float b = c - 1.2f; b <= c + 1.2f + 1e-4f; b += 0.02f) {
        if (b < s.minBpm || b > s.maxBpm) continue;
        const float v = pulseScore(s, b);
        if (v > bv) {
          bv = v;
          bb = b;
        }
      }
      s.resultBpm = std::round(bb * 10.0f) / 10.0f;
      s.state = s.conf >= 0.18f ? BpmDetector::DONE : BpmDetector::FAILED;
      s.phase = P_DONE;
      break;
    }
    default:
      break;
  }
}

}  // namespace bpm_detail

void BpmDetector::prepare(double sampleRate, float maxSeconds) { using namespace bpm_detail;
  auto& s = s_;
  s.sr = clampf(static_cast<float>(sampleRate), 8000.0f, 384000.0f);
  s.hop = std::max(16, static_cast<int>(std::lround(s.sr / 190.0f)));
  s.frameRate = s.sr / static_cast<float>(s.hop);
  const float secs = clampf(finiteOr(maxSeconds, 16.0f), 4.0f, 30.0f);
  s.maxFrames = static_cast<int>(secs * s.frameRate) + 8;
  s.onset.assign(static_cast<size_t>(s.maxFrames), 0.0f);
  // work = onset frames + comb scores (40..250 BPM on the 0.25 grid)
  s.work.assign(static_cast<size_t>(s.maxFrames) + 1024, 0.0f);
  // lags up to 4 beats of 40 BPM
  s.acf.assign(static_cast<size_t>(4.0f * 60.0f * s.frameRate / 40.0f) + 4, 0.0f);
  s.band[0].set(150.0f, s.sr, 1.0f);
  s.band[1].set(600.0f, s.sr, 1.2f);
  s.band[2].set(2500.0f, s.sr, 1.2f);
  s.band[3].set(6000.0f, s.sr, 1.0f);
  setRange(60.0f, 200.0f);
  reset();
}

void BpmDetector::reset() {
  auto& s = s_;
  s.state = IDLE;
  s.frames = 0;
  s.hopFill = 0;
  s.phase = 0;
  s.cursor = 0;
  s.resultBpm = 0.0f;
  s.conf = 0.0f;
  for (auto& b : s.band) b.reset();
  for (int k = 0; k < 4; ++k) s.bandAcc[k] = s.bandPrev[k] = 0.0f;
  s.dcPrev = s.dcOut = 0.0f;
}

void BpmDetector::start(float seconds) {
  auto& s = s_;
  if (s.onset.empty()) return;
  reset();
  const float maxS = static_cast<float>(s.maxFrames - 8) / s.frameRate;
  const float secs = du::clampf(du::finiteOr(seconds, 8.0f), 4.0f, maxS);
  s.target = std::min(s.maxFrames - 8, static_cast<int>(secs * s.frameRate));
  for (int k = 0; k < 4; ++k) s.bandPrev[k] = -14.0f;
  s.state = SCANNING;
}

void BpmDetector::cancel() { reset(); }

void BpmDetector::setRange(float minBpm, float maxBpm) {
  auto& s = s_;
  float lo = du::clampf(du::finiteOr(minBpm, 60.0f), 40.0f, 250.0f);
  float hi = du::clampf(du::finiteOr(maxBpm, 200.0f), 40.0f, 250.0f);
  if (hi < lo + 10.0f) hi = std::min(250.0f, lo + 10.0f);
  s.minBpm = lo;
  s.maxBpm = hi;
  s.minLag = static_cast<int>(60.0f * s.frameRate / hi);
  s.maxLag = static_cast<int>(60.0f * s.frameRate / lo) + 1;
}

void BpmDetector::process(const float* mono, int n) { using namespace bpm_detail;
  auto& s = s_;
  if (s.state != SCANNING || n <= 0) return;
  if (s.frames < s.target) {
    if (!mono) return;
    for (int i = 0; i < n; ++i) {
      float x = du::finiteOr(mono[i], 0.0f);
      // DC block
      const float y = x - s.dcPrev + 0.999f * s.dcOut;
      s.dcPrev = x;
      s.dcOut = du::flush(y);
      x = s.dcOut;
      s.band[0].tick(x);
      s.band[1].tick(x);
      s.band[2].tick(x);
      s.band[3].tick(x);
      const float b0 = s.band[0].lp, b1 = s.band[1].bp, b2 = s.band[2].bp, b3 = s.band[3].hp;
      s.bandAcc[0] += b0 * b0;
      s.bandAcc[1] += b1 * b1;
      s.bandAcc[2] += b2 * b2;
      s.bandAcc[3] += b3 * b3;
      if (++s.hopFill >= s.hop) {
        s.hopFill = 0;
        float flux = 0.0f;
        constexpr float kW[4] = {1.0f, 0.7f, 0.35f, 0.2f};  // kick/snare bands dominate the pulse
        for (int k = 0; k < 4; ++k) {
          const float e = du::fastLog2(s.bandAcc[k] / static_cast<float>(s.hop) + 1.0e-9f) * 0.30103f;  // log10
          const float d = e - s.bandPrev[k];
          flux += kW[k] * (d > 0.0f ? d : 0.0f);
          s.bandPrev[k] = e;
          s.bandAcc[k] = 0.0f;
        }
        if (s.frames < s.target) s.onset[static_cast<size_t>(s.frames++)] = flux;
        if (s.frames >= s.target) break;
      }
    }
    for (auto& b : s.band) b.flushState();
    if (s.frames >= s.target) {
      s.phase = P_DETREND;
      s.cursor = 0;
    }
    return;
  }
  analyseSlice(s);
}

int BpmDetector::state() const { return s_.state; }
float BpmDetector::result() const { return s_.state == DONE ? s_.resultBpm : NAN; }
float BpmDetector::confidence() const { return s_.conf; }
float BpmDetector::progress() const {
  const auto& s = s_;
  if (s.state == DONE || s.state == FAILED) return 1.0f;
  if (s.state != SCANNING || s.target <= 0) return 0.0f;
  return 0.95f * static_cast<float>(s.frames) / static_cast<float>(s.target) + (s.frames >= s.target ? 0.05f * s.phase / 4.0f : 0.0f);
}

}  // namespace dsp
}  // namespace pe
