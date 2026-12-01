// test_dsp.cpp — standalone tests for the pe::dsp library (engine/dsp/**).
// Compiles the DSP sources directly (dsp_all.cpp) so it does not depend on the
// core engine build. Writes WAV renders to PE_DSP_OUT_DIR (default ./out).
//
//   ./test_dsp            all tests (+ WAVs)
//   ./test_dsp --bench    also run the CPU benchmark
#include "engine/dsp/dsp_all.cpp"
#include "pulse_engine.h"

#include <chrono>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#ifndef PE_DSP_OUT_DIR
#define PE_DSP_OUT_DIR "out"
#endif

using namespace pe::dsp;

static int g_fail = 0, g_checks = 0;
#define CHECK(cond, ...)                                                   \
  do {                                                                     \
    ++g_checks;                                                            \
    if (!(cond)) {                                                         \
      ++g_fail;                                                            \
      std::fprintf(stderr, "%s:%d: CHECK failed: %s\n    ", __FILE__, __LINE__, #cond); \
      std::fprintf(stderr, __VA_ARGS__);                                   \
      std::fprintf(stderr, "\n");                                          \
    }                                                                      \
  } while (0)

static const double kRates[] = {22050.0, 44100.0, 48000.0, 96000.0, 192000.0};
constexpr int kBlock = 128;

// ------------------------------------------------------------------ helpers
struct Stats {
  float peak = 0.0f;
  double sumSq = 0.0;
  long n = 0;
  bool finite = true;
  void add(float v) {
    if (!std::isfinite(v)) finite = false;
    peak = std::max(peak, std::fabs(v));
    sumSq += static_cast<double>(v) * v;
    ++n;
  }
  double rms() const { return n ? std::sqrt(sumSq / static_cast<double>(n)) : 0.0; }
};

static void writeWav(const std::string& path, const std::vector<float>& L, const std::vector<float>& R, int sr) {
  FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) return;
  const uint32_t frames = static_cast<uint32_t>(L.size());
  const uint32_t dataBytes = frames * 2 * 2;
  auto u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
  auto u16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
  std::fwrite("RIFF", 1, 4, f);
  u32(36 + dataBytes);
  std::fwrite("WAVEfmt ", 1, 8, f);
  u32(16); u16(1); u16(2); u32(static_cast<uint32_t>(sr)); u32(static_cast<uint32_t>(sr) * 4); u16(4); u16(16);
  std::fwrite("data", 1, 4, f);
  u32(dataBytes);
  for (uint32_t i = 0; i < frames; ++i) {
    for (float v : {L[i], R[i]}) {
      const float c = std::max(-1.0f, std::min(1.0f, v));
      int16_t s = static_cast<int16_t>(std::lrint(c * 32767.0f));
      std::fwrite(&s, 2, 1, f);
    }
  }
  std::fclose(f);
}

static std::string safeName(const char* n) {
  std::string s;
  for (const char* p = n; *p; ++p) {
    const char c = *p;
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) s += c;
    else if (!s.empty() && s.back() != '_') s += '_';
  }
  return s;
}

// Magnitude spectrum analysis (Hann, 4096 points, averaged).
struct Spectrum {
  double centroid = 0.0;
  double lowFrac = 0.0;   // energy fraction below `split` Hz
  double energy = 0.0;
};
static void fft(std::vector<std::complex<double>>& a) {
  const size_t n = a.size();
  for (size_t i = 1, j = 0; i < n; ++i) {
    size_t bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) std::swap(a[i], a[j]);
  }
  for (size_t len = 2; len <= n; len <<= 1) {
    const double ang = -2.0 * M_PI / static_cast<double>(len);
    const std::complex<double> wl(std::cos(ang), std::sin(ang));
    for (size_t i = 0; i < n; i += len) {
      std::complex<double> w(1.0);
      for (size_t j = 0; j < len / 2; ++j) {
        const auto u = a[i + j], v = a[i + j + len / 2] * w;
        a[i + j] = u + v;
        a[i + j + len / 2] = u - v;
        w *= wl;
      }
    }
  }
}
static Spectrum analyze(const std::vector<float>& x, double sr, double split) {
  const size_t N = 4096;
  Spectrum sp;
  double wsum = 0.0, csum = 0.0, low = 0.0;
  for (size_t off = 0; off + N <= x.size(); off += N / 2) {
    std::vector<std::complex<double>> a(N);
    for (size_t i = 0; i < N; ++i) a[i] = x[off + i] * (0.5 - 0.5 * std::cos(2.0 * M_PI * static_cast<double>(i) / N));
    fft(a);
    for (size_t k = 1; k < N / 2; ++k) {
      const double p = std::norm(a[k]);
      const double hz = static_cast<double>(k) * sr / N;
      wsum += p;
      csum += p * hz;
      if (hz < split) low += p;
    }
  }
  if (wsum > 0.0) {
    sp.centroid = csum / wsum;
    sp.lowFrac = low / wsum;
  }
  sp.energy = wsum;
  return sp;
}

static std::unique_ptr<Oscillator> makeOsc(double sr) {
  auto o = std::make_unique<Oscillator>();
  o->prepare(sr);
  return o;
}

static bool isDrumCat(int c) { return c <= PE_OSC_CAT_CYMBAL || c == kOscCatDrumRom; }
// v3 ROM-based models need a ROM bank (covered by test_dsp_v3).
static bool needsRom(int t) { return oscWaveRomIndex(t, 0) >= 0; }

// ------------------------------------------------------------------ tests
static void testTables() {
  CHECK(oscCount() >= 45 && oscCount() <= 128, "oscCount %d", oscCount());
  CHECK(filterCount() >= 8, "filterCount %d", filterCount());
  CHECK(ifxCount() >= 12, "ifxCount %d", ifxCount());
  CHECK(mfxCount() >= 14, "mfxCount %d", mfxCount());
  for (int i = 0; i < oscCount(); ++i) {
    CHECK(oscName(i) && oscName(i)[0], "osc %d name", i);
    CHECK(oscCategory(i) >= 0 && (oscCategory(i) <= PE_OSC_CAT_AUDIO_IN || oscCategory(i) == kOscCatDrumRom), "osc %d cat", i);
  }
  for (int i = 0; i < filterCount(); ++i) CHECK(filterName(i)[0] && filterCategory(i) >= 0 && filterCategory(i) <= 3, "filter %d", i);
  for (int i = 0; i < ifxCount(); ++i) CHECK(ifxName(i)[0], "ifx %d", i);
  for (int i = 0; i < mfxCount(); ++i) CHECK(mfxName(i)[0], "mfx %d", i);
  CHECK(oscName(-1)[0] == 0 && oscName(9999)[0] == 0, "out-of-range name");
  CHECK(oscCategory(-5) >= 0 && filterCategory(999) >= 0, "out-of-range category clamps");
  CHECK(filterCategory(0) == 0, "filter 0 is Off");
  CHECK(oscCategory(DefaultOsc::kick()) == PE_OSC_CAT_KICK, "default kick");
  CHECK(oscCategory(DefaultOsc::snare()) == PE_OSC_CAT_SNARE, "default snare");
  CHECK(oscCategory(DefaultOsc::hatClosed()) == PE_OSC_CAT_HAT, "default hat");
  CHECK(oscCategory(DefaultOsc::hatOpen()) == PE_OSC_CAT_HAT, "default open hat");
  CHECK(oscCategory(DefaultOsc::clap()) == PE_OSC_CAT_CLAP, "default clap");
  CHECK(oscCategory(DefaultOsc::tom()) == PE_OSC_CAT_TOM, "default tom");
  CHECK(oscCategory(DefaultOsc::saw()) == PE_OSC_CAT_SYNTH, "default saw");
  CHECK(oscCategory(DefaultOsc::square()) == PE_OSC_CAT_SYNTH, "default square");
  CHECK(oscCategory(DefaultOsc::sine()) == PE_OSC_CAT_SYNTH, "default sine");
  CHECK(oscCategory(DefaultOsc::userSample()) == PE_OSC_CAT_SAMPLE, "default sample");
  CHECK(oscCategory(DefaultOsc::audioIn()) == PE_OSC_CAT_AUDIO_IN, "default audio in");
}

// Every osc type at every rate with extreme params: finite and bounded.
static void testOscExtremes() {
  struct Combo { float freq, ratio, vel, edit, decay; };
  const Combo combos[] = {
      {20.0f, 0.125f, 1.0f, 0.0f, 4.0f}, {30000.0f, 8.0f, 1.0f, 1.0f, 0.25f},
      {440.0f, 1.0f, 0.01f, 0.5f, 1.0f}, {5000.0f, 2.0f, 1.0f, 1.0f, 1.0f}};
  std::vector<float> L(kBlock), R(kBlock), in(kBlock, 0.3f);
  float worst = 0.0f;
  int worstType = -1;
  for (double sr : kRates) {
    for (int t = 0; t < oscCount(); ++t) {
      for (const Combo& c : combos) {
        auto o = makeOsc(sr);
        o->setAudioInput(in.data(), in.data());
        o->noteOn(t, c.freq, c.ratio, c.vel, c.edit, nullptr);
        o->setDrumDecay(c.decay);
        Stats st;
        const long frames = static_cast<long>(sr * 0.6);
        for (long f = 0; f < frames; f += kBlock) {
          if (f == kBlock * 20) { o->setEdit(1.0f - c.edit); o->setFrequency(c.freq * 0.5f, c.ratio); }
          o->process(L.data(), R.data(), kBlock);
          for (int i = 0; i < kBlock; ++i) { st.add(L[i]); st.add(R[i]); }
        }
        CHECK(st.finite, "osc %s sr %.0f non-finite", oscName(t), sr);
        CHECK(st.peak < 2.0f, "osc %s sr %.0f peak %.2f", oscName(t), sr, st.peak);
        if (st.peak > worst) { worst = st.peak; worstType = t; }
      }
    }
  }
  std::printf("  osc extremes: max peak %.3f (%s)\n", worst, worstType >= 0 ? oscName(worstType) : "-");
}

// Drums finish (isActive false), scaled by setDrumDecay; synths stay active.
static void testDrumDecay() {
  const double sr = 48000.0;
  std::vector<float> L(kBlock), R(kBlock);
  std::printf("  drum lengths (decay x1 / x4, seconds):\n");
  for (int t = 0; t < oscCount(); ++t) {
    const int cat = oscCategory(t);
    if (needsRom(t)) continue;
    auto o = makeOsc(sr);
    if (!isDrumCat(cat)) {
      if (cat == PE_OSC_CAT_SAMPLE) continue;
      o->noteOn(t, 220.0f, 1.0f, 1.0f, 0.5f, nullptr);
      for (int b = 0; b < 400; ++b) o->process(L.data(), R.data(), kBlock);
      CHECK(o->isActive() && !o->isOneShot(), "%s should be sustained", oscName(t));
      continue;
    }
    o->noteOn(t, 440.0f, 1.0f, 1.0f, 0.5f, nullptr);
    CHECK(o->isOneShot(), "%s one-shot", oscName(t));
    double len[2] = {0, 0};
    const float scales[2] = {1.0f, 4.0f};
    for (int k = 0; k < 2; ++k) {
      o->reset();
      o->noteOn(t, 440.0f, 0.5f, 1.0f, 0.5f, nullptr);
      o->setDrumDecay(scales[k]);
      long f = 0;
      const long maxF = static_cast<long>(sr * 40);
      while (o->isActive() && f < maxF) {
        o->process(L.data(), R.data(), kBlock);
        f += kBlock;
      }
      len[k] = static_cast<double>(f) / sr;
    }
    std::printf("    %-18s %5.2f / %5.2f\n", oscName(t), len[0], len[1]);
    const double limit = cat == PE_OSC_CAT_CYMBAL ? 6.0 : 3.5;
    CHECK(len[0] < limit, "%s natural length %.2f", oscName(t), len[0]);
    CHECK(len[1] < 4.0 * limit + 1.0, "%s x4 length %.2f", oscName(t), len[1]);
    CHECK(len[1] > len[0] * 1.5, "%s decay scaling has effect (%.2f vs %.2f)", oscName(t), len[0], len[1]);
  }
}

static void testSample() {
  const double sr = 48000.0;
  const int frames = 4800;
  std::vector<float> mono(frames), stereo(frames * 2);
  for (int i = 0; i < frames; ++i) {
    mono[i] = static_cast<float>(i) / frames;
    stereo[2 * i] = static_cast<float>(i) / frames;
    stereo[2 * i + 1] = -static_cast<float>(i) / frames;
  }
  const int st = DefaultOsc::userSample();
  const float rootHz = 261.6255653f;
  std::vector<float> L(kBlock), R(kBlock);
  auto render = [&](Oscillator& o, int count, std::vector<float>& outL, std::vector<float>& outR) {
    outL.clear(); outR.clear();
    for (int f = 0; f < count; f += kBlock) {
      o.process(L.data(), R.data(), kBlock);
      outL.insert(outL.end(), L.begin(), L.end());
      outR.insert(outR.end(), R.begin(), R.end());
    }
  };
  std::vector<float> oL, oR;
  // forward, full
  {
    SampleView v; v.data = mono.data(); v.frames = frames; v.channels = 1; v.sampleRate = sr;
    v.start = 1000; v.end = 3000; v.loopStart = -1; v.rootNote = 60; v.gain = 1.0f;
    auto o = makeOsc(sr);
    o->noteOn(st, rootHz, 1.0f, 1.0f, 0.5f, &v);
    CHECK(o->isOneShot(), "sample without loop is one-shot");
    render(*o, 2200, oL, oR);
    float maxErr = 0.0f;
    for (int k = 2; k < 1900; ++k) maxErr = std::max(maxErr, std::fabs(oL[k] - (1000.0f + k) / frames));
    CHECK(maxErr < 1e-4f, "forward positions err %g", maxErr);
    CHECK(oL[2050] == 0.0f && !o->isActive(), "forward ends at end point (active=%d)", o->isActive());
  }
  // forward with start offset 50 % (edit 0.75)
  {
    SampleView v; v.data = mono.data(); v.frames = frames; v.sampleRate = sr; v.start = 1000; v.end = 3000;
    auto o = makeOsc(sr);
    o->noteOn(st, rootHz, 1.0f, 1.0f, 0.75f, &v);
    render(*o, 1200, oL, oR);
    CHECK(std::fabs(oL[200] - (2000.0f + 200.0f) / frames) < 1e-3f, "offset start: got %f", oL[200]);
    CHECK(!o->isActive(), "offset play finished after 1000 frames");
  }
  // reverse (edit 0.5-eps) from the end, and reverse with 50% offset (edit 0.25)
  {
    SampleView v; v.data = mono.data(); v.frames = frames; v.sampleRate = sr; v.start = 1000; v.end = 3000;
    auto o = makeOsc(sr);
    o->noteOn(st, rootHz, 1.0f, 1.0f, 0.4999f, &v);
    render(*o, 2200, oL, oR);
    CHECK(std::fabs(oL[300] - (2999.0f - 300.0f) / frames) < 2e-3f, "reverse pos: got %f want %f", oL[300], (2999.0f - 300.0f) / frames);
    CHECK(oL[400] < oL[300], "reverse decreasing");
    CHECK(!o->isActive(), "reverse finished");
    auto o2 = makeOsc(sr);
    o2->noteOn(st, rootHz, 1.0f, 1.0f, 0.25f, &v);
    render(*o2, 1200, oL, oR);
    CHECK(std::fabs(oL[300] - (1999.0f - 300.0f) / frames) < 2e-3f, "reverse offset pos: got %f", oL[300]);
    CHECK(!o2->isActive(), "reverse offset finished");
  }
  // loop + noteOff, stereo, pitch and sample-rate conversion
  {
    SampleView v; v.data = stereo.data(); v.frames = frames; v.channels = 2; v.sampleRate = sr;
    v.start = 0; v.end = 2000; v.loopStart = 1000; v.gain = 2.0f;
    auto o = makeOsc(sr);
    o->noteOn(st, rootHz, 1.0f, 0.5f, 0.5f, &v);
    CHECK(!o->isOneShot(), "looped sample is not one-shot");
    render(*o, 8000, oL, oR);
    CHECK(o->isActive(), "loop keeps playing");
    // frame 2500 -> position 1500 (looped), gain 2 * vel 0.5 = 1
    CHECK(std::fabs(oL[2500] - 1500.0f / frames) < 1e-3f, "loop pos L %f", oL[2500]);
    CHECK(std::fabs(oR[2500] + 1500.0f / frames) < 1e-3f, "stereo R %f", oR[2500]);
    o->noteOff();
    render(*o, 2200, oL, oR);
    CHECK(!o->isActive(), "loop released -> plays to end and stops");
    // octave up: increment 2
    auto o2 = makeOsc(sr);
    SampleView m; m.data = mono.data(); m.frames = frames; m.sampleRate = sr;
    o2->noteOn(st, rootHz * 2.0f, 1.0f, 1.0f, 0.5f, &m);
    render(*o2, 1000, oL, oR);
    CHECK(std::fabs(oL[100] - 200.0f / frames) < 1e-3f, "pitch x2: %f", oL[100]);
    // sample recorded at 24 kHz plays at half speed on a 48 kHz engine
    auto o3 = makeOsc(sr);
    m.sampleRate = 24000.0;
    o3->noteOn(st, rootHz, 1.0f, 1.0f, 0.5f, &m);
    render(*o3, 1000, oL, oR);
    CHECK(std::fabs(oL[200] - 100.0f / frames) < 1e-3f, "src 24k: %f", oL[200]);
  }
  // degenerate views -> silence, inactive, no crash
  {
    auto o = makeOsc(sr);
    o->noteOn(st, rootHz, 1.0f, 1.0f, 0.5f, nullptr);
    o->process(L.data(), R.data(), kBlock);
    CHECK(!o->isActive() && L[5] == 0.0f, "null sample silent");
    SampleView v; v.data = mono.data(); v.frames = frames; v.start = 5000; v.end = 99999; v.loopStart = 77777;
    o->noteOn(st, rootHz, 1.0f, 1.0f, 0.0f, &v);
    for (int b = 0; b < 100; ++b) o->process(L.data(), R.data(), kBlock);
    CHECK(std::isfinite(L[0]), "clamped points finite");
  }
}

static void testAudioIn() {
  auto o = makeOsc(48000.0);
  std::vector<float> inL(kBlock), inR(kBlock), L(kBlock), R(kBlock);
  for (int i = 0; i < kBlock; ++i) { inL[i] = 0.01f * i; inR[i] = -0.01f * i; }
  o->setAudioInput(inL.data(), inR.data());
  o->noteOn(DefaultOsc::audioIn(), 440.0f, 1.0f, 1.0f, 0.5f, nullptr);
  o->process(L.data(), R.data(), kBlock);
  CHECK(L[10] == inL[10] && R[10] == inR[10], "audio in passes input");
  o->setAudioInput(nullptr, nullptr);
  o->process(L.data(), R.data(), kBlock);
  CHECK(L[10] == 0.0f, "audio in null -> silence");
}

static void testOscSpectra() {
  const double sr = 48000.0;
  std::vector<float> L(kBlock), R(kBlock);
  std::printf("  spectra (centroid Hz, low<200Hz fraction):\n");
  for (int t = 0; t < oscCount(); ++t) {
    const int cat = oscCategory(t);
    if (cat == PE_OSC_CAT_SAMPLE || cat == PE_OSC_CAT_AUDIO_IN || needsRom(t)) continue;
    auto o = makeOsc(sr);
    o->noteOn(t, isDrumCat(cat) ? 440.0f : 130.81f, 1.0f, 0.9f, 0.5f, nullptr);
    std::vector<float> outL, outR;
    const long frames = static_cast<long>(sr * 1.0);
    for (long f = 0; f < frames; f += kBlock) {
      if (!isDrumCat(cat) && f == static_cast<long>(sr * 0.5)) o->noteOn(t, 196.0f, 1.0f, 0.6f, 0.5f, nullptr);
      o->process(L.data(), R.data(), kBlock);
      outL.insert(outL.end(), L.begin(), L.end());
      outR.insert(outR.end(), R.begin(), R.end());
    }
    writeWav(std::string(PE_DSP_OUT_DIR) + "/osc_" + std::to_string(t) + "_" + safeName(oscName(t)) + ".wav", outL, outR, static_cast<int>(sr));
    const Spectrum sp = analyze(outL, sr, 200.0);
    Stats st;
    for (float v : outL) st.add(v);
    std::printf("    %2d %-18s centroid %7.0f  low %.2f  peak %.2f rms %.3f\n", t, oscName(t), sp.centroid, sp.lowFrac, st.peak, st.rms());
    CHECK(st.peak > 0.05f, "%s audible (peak %.3f)", oscName(t), st.peak);
    switch (cat) {
      case PE_OSC_CAT_KICK:
        CHECK(sp.lowFrac > 0.5, "%s kick mostly low: %.2f", oscName(t), sp.lowFrac);
        break;
      case PE_OSC_CAT_HAT:
        CHECK(sp.centroid > 5000.0, "%s hat bright: %.0f", oscName(t), sp.centroid);
        break;
      case PE_OSC_CAT_CYMBAL:
        CHECK(sp.centroid > 3000.0, "%s cymbal bright: %.0f", oscName(t), sp.centroid);
        break;
      case PE_OSC_CAT_SNARE:
        CHECK(sp.centroid > 250.0 && sp.centroid < 8000.0, "%s snare mid: %.0f", oscName(t), sp.centroid);
        break;
      case PE_OSC_CAT_TOM:
        CHECK(sp.centroid < 1200.0, "%s tom low-mid: %.0f", oscName(t), sp.centroid);
        break;
      default: break;
    }
  }
  // tom tuning follows pitchRatio
  {
    const int tom = DefaultOsc::tom();
    double c[2];
    for (int k = 0; k < 2; ++k) {
      auto o = makeOsc(sr);
      o->noteOn(tom, 440.0f, k ? 2.0f : 1.0f, 1.0f, 0.5f, nullptr);
      std::vector<float> out;
      for (int f = 0; f < 24000; f += kBlock) { o->process(L.data(), R.data(), kBlock); out.insert(out.end(), L.begin(), L.end()); }
      c[k] = analyze(out, sr, 200.0).centroid;
    }
    CHECK(c[1] > 1.5 * c[0], "tom pitchRatio raises pitch %.0f -> %.0f", c[0], c[1]);
  }
  // band-limiting: saw at 5 kHz - alias energy below the fundamental is small
  {
    auto o = makeOsc(sr);
    o->noteOn(DefaultOsc::saw(), 4987.0f, 1.0f, 1.0f, 0.0f, nullptr);
    std::vector<float> out;
    for (int f = 0; f < 16384; f += kBlock) { o->process(L.data(), R.data(), kBlock); out.insert(out.end(), L.begin(), L.end()); }
    const Spectrum sp = analyze(out, sr, 4000.0);
    std::printf("  saw 5kHz: energy below 4 kHz (aliasing) = %.4f\n", sp.lowFrac);
    CHECK(sp.lowFrac < 0.01, "saw aliasing %.4f", sp.lowFrac);
    for (const char* nm : {"Sync Saw", "FM 2-Op", "Wavefold", "Supersaw"}) {
      int idx = -1;
      for (int i = 0; i < oscCount(); ++i) if (std::strcmp(oscName(i), nm) == 0) idx = i;
      auto o2 = makeOsc(sr);
      o2->noteOn(idx, 3001.0f, 1.0f, 1.0f, 1.0f, nullptr);
      std::vector<float> out2;
      for (int f = 0; f < 16384; f += kBlock) { o2->process(L.data(), R.data(), kBlock); out2.insert(out2.end(), L.begin(), L.end()); }
      const Spectrum s2 = analyze(out2, sr, 2500.0);
      std::printf("  %s 3kHz edit=1: energy below 2.5 kHz (aliasing) = %.4f\n", nm, s2.lowFrac);
      CHECK(s2.lowFrac < (std::strcmp(nm, "Supersaw") == 0 ? 0.08 : 0.03), "%s aliasing %.4f", nm, s2.lowFrac);
    }
  }
}

static void testFilters() {
  std::vector<float> L(kBlock), R(kBlock);
  uint32_t rng = 12345;
  auto rnd = [&]() { rng = rng * 1664525u + 1013904223u; return static_cast<float>(rng >> 8) / 8388608.0f - 1.0f; };
  for (double sr : kRates) {
    for (int t = 0; t < filterCount(); ++t) {
      Filter f;
      f.prepare(sr);
      f.setType(t);
      Stats st;
      const int blocks = static_cast<int>(sr * 1.0 / kBlock);
      for (int b = 0; b < blocks; ++b) {
        // abrupt params every block, including the extremes
        const float cut = (b % 7 == 0) ? 20.0f : (b % 7 == 1 ? 20000.0f : 20.0f * std::pow(1000.0f, 0.5f + 0.5f * rnd()));
        const float res = (b % 3 == 0) ? 1.0f : 0.5f + 0.5f * rnd();
        f.setParams(cut, res);
        for (int i = 0; i < kBlock; ++i) {
          const float sq = ((b * kBlock + i) / 40) % 2 ? 4.0f : -4.0f;  // +12 dB square
          L[i] = (b % 4 < 2) ? sq : rnd();
          R[i] = rnd() * 2.0f;
        }
        f.process(L.data(), R.data(), kBlock);
        for (int i = 0; i < kBlock; ++i) { st.add(L[i]); st.add(R[i]); }
      }
      CHECK(st.finite && st.peak < 64.0f, "filter %s sr %.0f peak %.1f finite %d", filterName(t), sr, st.peak, st.finite);
      // stability: max resonance, silence in -> decays (no runaway)
      f.setParams(1000.0f, 1.0f);
      for (int i = 0; i < kBlock; ++i) L[i] = R[i] = (i == 0) ? 1.0f : 0.0f;
      f.process(L.data(), R.data(), kBlock);
      float tail = 0.0f;
      for (int b = 0; b < static_cast<int>(sr * 4.0 / kBlock); ++b) {
        std::fill(L.begin(), L.end(), 0.0f);
        std::fill(R.begin(), R.end(), 0.0f);
        f.process(L.data(), R.data(), kBlock);
        tail = std::max(std::fabs(L[kBlock - 1]), std::fabs(R[kBlock - 1]));
      }
      CHECK(tail < 1e-3f, "filter %s sr %.0f rings after 4 s: %g", filterName(t), sr, tail);
      f.reset();
      std::fill(L.begin(), L.end(), 0.0f);
      std::fill(R.begin(), R.end(), 0.0f);
      f.process(L.data(), R.data(), kBlock);
      CHECK(L[10] == 0.0f && R[10] == 0.0f, "filter %s reset clears", filterName(t));
    }
  }
  // response sanity at 48 kHz, cutoff 1 kHz, res 0
  auto gainAt = [&](int type, float hz, float cut) {
    Filter f;
    f.prepare(48000.0);
    f.setType(type);
    f.setParams(cut, 0.0f);
    double ph = 0.0, peak = 0.0;
    for (int b = 0; b < 300; ++b) {
      for (int i = 0; i < kBlock; ++i) { L[i] = R[i] = static_cast<float>(std::sin(ph)); ph += 2.0 * M_PI * hz / 48000.0; }
      f.process(L.data(), R.data(), kBlock);
      if (b > 200) for (int i = 0; i < kBlock; ++i) peak = std::max(peak, static_cast<double>(std::fabs(L[i])));
    }
    return peak;
  };
  auto idx = [](const char* n) { for (int i = 0; i < filterCount(); ++i) if (!std::strcmp(filterName(i), n)) return i; return 0; };
  const int lp12 = idx("LPF 12dB"), lp24 = idx("LPF 24dB"), hp12 = idx("HPF 12dB"), hp24 = idx("HPF 24dB"), bpw = idx("BPF Wide"), notch = idx("Notch");
  CHECK(gainAt(lp12, 100, 1000) > 0.9 && gainAt(lp12, 10000, 1000) < 0.03, "LP12 response");
  CHECK(gainAt(lp24, 100, 1000) > 0.7 && gainAt(lp24, 10000, 1000) < 0.002, "LP24 response %f %f", gainAt(lp24, 100, 1000), gainAt(lp24, 10000, 1000));
  CHECK(gainAt(hp12, 10000, 1000) > 0.9 && gainAt(hp12, 100, 1000) < 0.03, "HP12 response");
  CHECK(gainAt(hp24, 10000, 1000) > 0.9 && gainAt(hp24, 100, 1000) < 0.002, "HP24 response");
  CHECK(gainAt(bpw, 1000, 1000) > 0.8 && gainAt(bpw, 50, 1000) < 0.2, "BP response");
  CHECK(gainAt(notch, 1000, 1000) < 0.1 && gainAt(notch, 100, 1000) > 0.9, "notch response");
  CHECK(gainAt(0, 1234, 100) > 0.99, "Off passes");
  // v2.1 filters
  const int lp36 = idx("LPF 36dB"), lad = idx("LPF Ladder Classic"), scr = idx("LPF Scream"), hpl = idx("HPF Ladder"),
            bp24 = idx("BPF 24dB"), peak = idx("Peak EQ"), morph = idx("Morph LP-BP-HP");
  CHECK(gainAt(lp36, 100, 1000) > 0.9 && gainAt(lp36, 10000, 1000) < 0.0005, "LP36 response %f %f", gainAt(lp36, 100, 1000), gainAt(lp36, 10000, 1000));
  CHECK(gainAt(lad, 100, 1000) > 0.7 && gainAt(lad, 10000, 1000) < 0.003, "Ladder response %f %f", gainAt(lad, 100, 1000), gainAt(lad, 10000, 1000));
  CHECK(gainAt(scr, 100, 1000) > 0.5 && gainAt(scr, 10000, 1000) < 0.05, "Scream response %f %f", gainAt(scr, 100, 1000), gainAt(scr, 10000, 1000));
  CHECK(gainAt(hpl, 10000, 1000) > 0.7 && gainAt(hpl, 100, 1000) < 0.003, "HP ladder response %f %f", gainAt(hpl, 10000, 1000), gainAt(hpl, 100, 1000));
  CHECK(gainAt(bp24, 1000, 1000) > 0.7 && gainAt(bp24, 50, 1000) < 0.05 && gainAt(bp24, 15000, 1000) < 0.08, "BP24 response");
  CHECK(std::fabs(gainAt(peak, 1000, 1000) - 1.0) < 0.05 && std::fabs(gainAt(peak, 100, 3000) - 1.0) < 0.05, "Peak EQ flat at gain 0");
  CHECK(gainAt(morph, 100, 1000) > 0.9 && gainAt(morph, 10000, 1000) < 0.03, "Morph at 0 = LP");
  // WAV per filter: saw bass sweep (cutoff up/down, resonance 0.8)
  {
    const double sr = 48000.0;
    for (int t = 1; t < filterCount(); ++t) {
      auto o = makeOsc(sr);
      Filter f;
      f.prepare(sr);
      f.setType(t);
      std::vector<float> oL, oR;
      o->noteOn(DefaultOsc::saw(), 55.0f, 1.0f, 1.0f, 0.3f, nullptr);
      Stats st;
      for (int b = 0; b < 375; ++b) {  // 1 s
        const float ph = static_cast<float>(b) / 375.0f;
        f.setParams(60.0f * std::pow(200.0f, 1.0f - std::fabs(2.0f * ph - 1.0f)), 0.8f);
        o->process(L.data(), R.data(), kBlock);
        f.process(L.data(), R.data(), kBlock);
        for (int i = 0; i < kBlock; ++i) { oL.push_back(0.5f * L[i]); oR.push_back(0.5f * R[i]); st.add(L[i]); }
      }
      writeWav(std::string(PE_DSP_OUT_DIR) + "/flt_" + std::to_string(t) + "_" + safeName(filterName(t)) + ".wav", oL, oR, static_cast<int>(sr));
      CHECK(st.finite && st.peak < 6.0f && st.rms() > 0.01, "filter %s render peak %.2f rms %.3f", filterName(t), st.peak, st.rms());
    }
  }
}

static void noiseBurst(std::vector<float>& L, std::vector<float>& R, uint32_t& rng, float amp) {
  for (size_t i = 0; i < L.size(); ++i) {
    rng = rng * 1664525u + 1013904223u;
    L[i] = amp * (static_cast<float>(rng >> 8) / 8388608.0f - 1.0f);
    rng = rng * 1664525u + 1013904223u;
    R[i] = amp * (static_cast<float>(rng >> 8) / 8388608.0f - 1.0f);
  }
}

// A short synthetic drum loop rendered with the oscillators (input for FX).
static void drumLoop(double sr, double seconds, std::vector<float>& outL, std::vector<float>& outR) {
  auto kick = makeOsc(sr), hat = makeOsc(sr), sn = makeOsc(sr), bass = makeOsc(sr);
  std::vector<float> a(kBlock), b(kBlock), c(kBlock), d(kBlock);
  const long frames = static_cast<long>(sr * seconds);
  const long step = static_cast<long>(sr * 0.125);  // 8ths at 120 BPM
  outL.assign(static_cast<size_t>(frames), 0.0f);
  outR.assign(static_cast<size_t>(frames), 0.0f);
  for (long f = 0; f < frames; f += kBlock) {
    if (f % step < kBlock) {
      const long s = f / step;
      if (s % 4 == 0) kick->noteOn(DefaultOsc::kick(), 0, 1, 1.0f, 0.5f, nullptr);
      if (s % 4 == 2) sn->noteOn(DefaultOsc::snare(), 0, 1, 0.9f, 0.5f, nullptr);
      hat->noteOn(DefaultOsc::hatClosed(), 0, 1, 0.6f, 0.5f, nullptr);
      bass->noteOn(DefaultOsc::saw(), (s % 8 < 4) ? 55.0f : 82.4f, 1, 1.0f, 0.3f, nullptr);
    }
    kick->process(a.data(), a.data(), kBlock);
    hat->process(b.data(), b.data(), kBlock);
    sn->process(c.data(), c.data(), kBlock);
    bass->process(d.data(), d.data(), kBlock);
    for (int i = 0; i < kBlock && f + i < frames; ++i) {
      const float v = 0.5f * a[i] + 0.25f * b[i] + 0.4f * c[i] + 0.15f * d[i];
      outL[static_cast<size_t>(f + i)] = v;
      outR[static_cast<size_t>(f + i)] = v;
    }
  }
}

static void testIfx() {
  std::vector<float> L(kBlock), R(kBlock);
  uint32_t rng = 777;
  for (double sr : kRates) {
    for (int t = 0; t < ifxCount(); ++t) {
      for (float e : {0.0f, 0.5f, 1.0f}) {
        InsertFx fx;
        fx.prepare(sr, kBlock);
        fx.setType(t);
        fx.setTempo(e < 0.5f ? 20.0f : 300.0f);
        fx.setEdit(e);
        Stats st;
        const int blocks = static_cast<int>(sr * 0.8 / kBlock);
        for (int b = 0; b < blocks; ++b) {
          noiseBurst(L, R, rng, b % 5 == 0 ? 2.0f : 0.5f);
          if (b % 11 == 0) fx.setEdit(1.0f - e);
          if (b % 11 == 5) fx.setEdit(e);
          fx.process(L.data(), R.data(), kBlock);
          for (int i = 0; i < kBlock; ++i) { st.add(L[i]); st.add(R[i]); }
        }
        CHECK(st.finite && st.peak < 8.0f, "ifx %s sr %.0f e %.1f peak %.2f", ifxName(t), sr, e, st.peak);
        // tail decays
        float tail = 1.0f;
        for (int b = 0; b < static_cast<int>(sr * 3.0 / kBlock); ++b) {
          std::fill(L.begin(), L.end(), 0.0f);
          std::fill(R.begin(), R.end(), 0.0f);
          fx.process(L.data(), R.data(), kBlock);
          tail = 0.0f;
          for (int i = 0; i < kBlock; ++i) tail = std::max(tail, std::max(std::fabs(L[i]), std::fabs(R[i])));
        }
        CHECK(tail < 1e-4f, "ifx %s sr %.0f e %.1f tail %g", ifxName(t), sr, e, tail);
        fx.reset();
        std::fill(L.begin(), L.end(), 0.0f);
        std::fill(R.begin(), R.end(), 0.0f);
        fx.process(L.data(), R.data(), kBlock);
        CHECK(std::isfinite(L[0]) && std::fabs(L[kBlock - 1]) < 1e-6f, "ifx %s reset", ifxName(t));
      }
    }
  }
  // WAV per IFX (drum loop, edit sweep 0 -> 1)
  const double sr = 48000.0;
  std::vector<float> inL, inR;
  drumLoop(sr, 4.0, inL, inR);
  for (int t = 0; t < ifxCount(); ++t) {
    InsertFx fx;
    fx.prepare(sr, kBlock);
    fx.setType(t);
    fx.setTempo(120.0f);
    std::vector<float> oL = inL, oR = inR;
    float maxDelta = 0.0f, prev = 0.0f;
    for (size_t f = 0; f + kBlock <= oL.size(); f += kBlock) {
      fx.setEdit(static_cast<float>(f) / static_cast<float>(oL.size()));
      fx.process(oL.data() + f, oR.data() + f, kBlock);
      for (int i = 0; i < kBlock; ++i) { maxDelta = std::max(maxDelta, std::fabs(oL[f + i] - prev)); prev = oL[f + i]; }
    }
    writeWav(std::string(PE_DSP_OUT_DIR) + "/ifx_" + std::to_string(t) + "_" + safeName(ifxName(t)) + ".wav", oL, oR, static_cast<int>(sr));
    Stats so, si;
    for (size_t i = 0; i < oL.size(); ++i) { so.add(oL[i]); si.add(inL[i]); }
    std::printf("  ifx %-12s rms in %.3f out %.3f peak %.2f\n", ifxName(t), si.rms(), so.rms(), so.peak);
    CHECK(so.rms() > 0.2 * si.rms() && so.rms() < 4.0 * si.rms(), "ifx %s level sane (%.3f vs %.3f)", ifxName(t), so.rms(), si.rms());
  }
}

static void testMfx() {
  std::vector<float> L(kBlock), R(kBlock), inL(kBlock), inR(kBlock);
  uint32_t rng = 4242;
  for (double sr : kRates) {
    for (int t = 0; t < mfxCount(); ++t) {
      for (int corner = 0; corner < 4; ++corner) {
        const float x = (corner & 1) ? 1.0f : 0.0f, y = (corner & 2) ? 1.0f : 0.0f;
        MasterFx fx;
        fx.prepare(sr, kBlock);
        fx.setType(t);
        fx.reset();
        fx.setTempo(corner == 0 ? 20.0f : (corner == 3 ? 300.0f : 120.0f));
        fx.setXY(x, y);
        fx.setOn(true);
        Stats st;
        const int blocks = static_cast<int>(sr * 1.0 / kBlock);
        for (int b = 0; b < blocks; ++b) {
          noiseBurst(L, R, rng, b % 6 == 0 ? 1.0f : 0.3f);
          if (b % 13 == 0) fx.setXY(1.0f - x, 1.0f - y);
          if (b % 13 == 6) fx.setXY(x, y);
          fx.process(L.data(), R.data(), kBlock);
          for (int i = 0; i < kBlock; ++i) { st.add(L[i]); st.add(R[i]); }
        }
        CHECK(st.finite && st.peak < 8.0f, "mfx %s sr %.0f xy %.0f/%.0f peak %.2f", mfxName(t), sr, x, y, st.peak);
        // release the pad: bus passes, tails die out
        fx.setOn(false);
        float tail = 1.0f;
        int b = 0;
        const int maxBlocks = static_cast<int>(sr * 60.0 / kBlock);
        const int minBlocks = static_cast<int>(sr * 0.2 / kBlock);  // let the on/off crossfade settle
        // done after 3.5 s of consecutive silence (> the longest delay line:
        // multi-tap / reverse delays legitimately have silent gaps in a tail)
        const int quietNeeded = static_cast<int>(sr * 3.5 / kBlock);
        int quiet = 0, lastLoud = 0;
        for (; b < maxBlocks && (quiet < quietNeeded || b < minBlocks); ++b) {
          std::fill(L.begin(), L.end(), 0.0f);
          std::fill(R.begin(), R.end(), 0.0f);
          fx.process(L.data(), R.data(), kBlock);
          tail = 0.0f;
          for (int i = 0; i < kBlock; ++i) tail = std::max(tail, std::max(std::fabs(L[i]), std::fabs(R[i])));
          if (tail > 1e-5f) { quiet = 0; lastLoud = b; } else ++quiet;
        }
        if (quiet >= quietNeeded) b = lastLoud + 1;
        CHECK(tail <= 1e-5f, "mfx %s sr %.0f xy %.0f/%.0f tail %g after 60 s", mfxName(t), sr, x, y, tail);
        if (sr == 48000.0 && corner == 3) std::printf("  mfx %-16s tail -100 dB after %.2f s (x=y=1)\n", mfxName(t), b * kBlock / sr);
        // now off & silent tail: exact passthrough
        noiseBurst(L, R, rng, 0.5f);
        inL = L; inR = R;
        fx.process(L.data(), R.data(), kBlock);
        float diff = 0.0f;
        for (int i = 0; i < kBlock; ++i) diff = std::max(diff, std::max(std::fabs(L[i] - inL[i]), std::fabs(R[i] - inR[i])));
        CHECK(diff < 1e-4f, "mfx %s off passthrough diff %g", mfxName(t), diff);
        fx.reset();
        std::fill(L.begin(), L.end(), 0.0f);
        std::fill(R.begin(), R.end(), 0.0f);
        fx.process(L.data(), R.data(), kBlock);
        CHECK(std::fabs(L[kBlock - 1]) < 1e-6f, "mfx %s reset silent", mfxName(t));
      }
    }
  }
}

// Toggle on/off and jump X/Y on a sine: the largest sample step must stay
// small (no clicks). Reference: the sine's own max step.
static void testMfxClicks() {
  const double sr = 48000.0;
  std::printf("  mfx click test (max sample delta, sine 110 Hz @0.5, own delta %.4f):\n", 0.5 * 2 * M_PI * 110 / sr);
  for (int t = 0; t < mfxCount(); ++t) {
    MasterFx fx;
    fx.prepare(sr, kBlock);
    fx.setType(t);
    fx.reset();
    fx.setTempo(120.0f);
    fx.setXY(0.5f, 0.5f);
    std::vector<float> L(kBlock), R(kBlock);
    double ph = 0.0;
    float prev = 0.0f, maxD = 0.0f;
    const int blocks = static_cast<int>(sr * 4.0 / kBlock);
    for (int b = 0; b < blocks; ++b) {
      if (b % 94 == 10) fx.setOn(true);
      if (b % 94 == 60) fx.setOn(false);
      if (b % 94 == 30) fx.setXY(0.7f, 0.3f);
      if (b % 94 == 45) fx.setXY(0.5f, 0.5f);
      for (int i = 0; i < kBlock; ++i) { L[i] = R[i] = static_cast<float>(0.5 * std::sin(ph)); ph += 2 * M_PI * 110 / sr; }
      fx.process(L.data(), R.data(), kBlock);
      for (int i = 0; i < kBlock; ++i) {
        if (b > 2) maxD = std::max(maxD, std::fabs(L[i] - prev));
        prev = L[i];
      }
    }
    std::printf("    %-16s %.4f\n", mfxName(t), maxD);
    CHECK(maxD < 0.12f, "mfx %s click delta %.4f", mfxName(t), maxD);
  }
  // type change while on: no click
  {
    MasterFx fx;
    fx.prepare(sr, kBlock);
    fx.setOn(true);
    std::vector<float> L(kBlock), R(kBlock);
    double ph = 0.0;
    float prev = 0.0f, maxD = 0.0f;
    for (int b = 0; b < 2000; ++b) {
      if (b % 100 == 50) fx.setType((b / 100) % mfxCount());
      for (int i = 0; i < kBlock; ++i) { L[i] = R[i] = static_cast<float>(0.5 * std::sin(ph)); ph += 2 * M_PI * 110 / sr; }
      fx.process(L.data(), R.data(), kBlock);
      for (int i = 0; i < kBlock; ++i) { if (b > 2) maxD = std::max(maxD, std::fabs(L[i] - prev)); prev = L[i]; }
    }
    std::printf("  mfx type switching while on: max delta %.4f\n", maxD);
    CHECK(maxD < 0.2f, "mfx type switch delta %.4f", maxD);
  }
  // WAVs: drum loop through each MFX, pad pressed 1..3 s with an X sweep
  std::vector<float> inL, inR;
  drumLoop(sr, 5.0, inL, inR);
  for (int t = 0; t < mfxCount(); ++t) {
    MasterFx fx;
    fx.prepare(sr, kBlock);
    fx.setType(t);
    fx.reset();
    fx.setTempo(120.0f);
    std::vector<float> oL = inL, oR = inR;
    for (size_t f = 0; f + kBlock <= oL.size(); f += kBlock) {
      const double sec = static_cast<double>(f) / sr;
      fx.setOn(sec >= 1.0 && sec < 3.0);
      fx.setXY(static_cast<float>(std::min(1.0, std::max(0.0, (sec - 1.0) / 2.0))), 0.6f);
      fx.process(oL.data() + f, oR.data() + f, kBlock);
    }
    writeWav(std::string(PE_DSP_OUT_DIR) + "/mfx_" + std::to_string(t) + "_" + safeName(mfxName(t)) + ".wav", oL, oR, static_cast<int>(sr));
  }
}

// Drum retrigger while sounding: internal de-click keeps the step small.
static void testRetrigger() {
  const double sr = 48000.0;
  auto o = makeOsc(sr);
  std::vector<float> L(kBlock), R(kBlock);
  int boom = 0;
  for (int i = 0; i < oscCount(); ++i) if (!std::strcmp(oscName(i), "Kick Boom")) boom = i;
  float prev = 0.0f, maxD = 0.0f;
  for (int b = 0; b < 400; ++b) {
    if (b % 37 == 0) o->noteOn(boom, 0, 1, 1.0f, 0.0f, nullptr);
    o->process(L.data(), R.data(), kBlock);
    for (int i = 0; i < kBlock; ++i) { if (b) maxD = std::max(maxD, std::fabs(L[i] - prev)); prev = L[i]; }
  }
  std::printf("  kick boom retrigger max delta %.4f\n", maxD);
  CHECK(maxD < 0.15f, "retrigger click %.4f", maxD);
}

// ------------------------------------------------------------------ bench
template <typename F>
static double nsPerSample(F&& f, long samples) {
  f();  // warm-up (JIT in wasm, caches)
  const auto t0 = std::chrono::steady_clock::now();
  f();
  const auto t1 = std::chrono::steady_clock::now();
  return std::chrono::duration<double, std::nano>(t1 - t0).count() / static_cast<double>(samples);
}

static void bench() {
  const double sr = 48000.0;
  const long N = 48000 * 4;
  std::vector<float> L(kBlock), R(kBlock), in(kBlock, 0.1f);
  std::vector<float> smp(48000);
  for (size_t i = 0; i < smp.size(); ++i) smp[i] = std::sin(0.05f * i);
  SampleView v; v.data = smp.data(); v.frames = 48000; v.sampleRate = sr; v.loopStart = 100;
  double worst = 0.0, sum = 0.0;
  std::printf("\nCPU (ns per sample per instance, 48 kHz, block %d):\n  oscillators:\n", kBlock);
  for (int t = 0; t < oscCount(); ++t) {
    auto o = makeOsc(sr);
    o->setAudioInput(in.data(), in.data());
    const double ns = nsPerSample([&] {
      for (long f = 0; f < N; f += kBlock) {
        if (f % 24000 == 0) o->noteOn(t, 220.0f, 1.0f, 1.0f, 0.6f, &v);
        o->setDrumDecay(4.0f);
        o->process(L.data(), R.data(), kBlock);
      }
    }, N);
    worst = std::max(worst, ns);
    sum += ns;
    std::printf("    %-18s %6.1f\n", oscName(t), ns);
  }
  std::printf("  osc mean %.1f, worst %.1f\n  filters (stereo):\n", sum / oscCount(), worst);
  double fworst = 0.0;
  for (int t = 0; t < filterCount(); ++t) {
    Filter f;
    f.prepare(sr);
    f.setType(t);
    const double ns = nsPerSample([&] {
      for (long s = 0; s < N; s += kBlock) {
        f.setParams(200.0f + static_cast<float>(s % 9000), 0.7f);
        for (int i = 0; i < kBlock; ++i) L[i] = R[i] = (i & 16) ? 0.3f : -0.3f;
        f.process(L.data(), R.data(), kBlock);
      }
    }, N);
    fworst = std::max(fworst, ns);
    std::printf("    %-12s %6.1f\n", filterName(t), ns);
  }
  std::printf("  insert FX (stereo):\n");
  double iworst = 0.0;
  for (int t = 0; t < ifxCount(); ++t) {
    InsertFx fx;
    fx.prepare(sr, kBlock);
    fx.setType(t);
    fx.setEdit(0.6f);
    const double ns = nsPerSample([&] {
      for (long s = 0; s < N; s += kBlock) {
        for (int i = 0; i < kBlock; ++i) L[i] = R[i] = (i & 16) ? 0.3f : -0.3f;
        fx.process(L.data(), R.data(), kBlock);
      }
    }, N);
    iworst = std::max(iworst, ns);
    std::printf("    %-12s %6.1f\n", ifxName(t), ns);
  }
  std::printf("  master FX (stereo, on):\n");
  for (int t = 0; t < mfxCount(); ++t) {
    MasterFx fx;
    fx.prepare(sr, kBlock);
    fx.setType(t);
    fx.reset();
    fx.setOn(true);
    fx.setXY(0.6f, 0.6f);
    const double ns = nsPerSample([&] {
      for (long s = 0; s < N; s += kBlock) {
        for (int i = 0; i < kBlock; ++i) L[i] = R[i] = (i & 16) ? 0.3f : -0.3f;
        fx.process(L.data(), R.data(), kBlock);
      }
    }, N);
    std::printf("    %-16s %6.1f\n", mfxName(t), ns);
  }
  const double voice = worst + fworst;
  std::printf("  worst-case voice (worst osc + worst filter) %.1f ns/sample -> 64 voices = %.1f%% of one core at 48 kHz\n",
              voice, voice * 64.0 * 48000.0 / 1e9 * 100.0);
  std::printf("  + 16 worst IFX %.1f%%\n", iworst * 16.0 * 48000.0 / 1e9 * 100.0);
}

int main(int argc, char** argv) {
  const bool doBench = argc > 1 && std::strcmp(argv[1], "--bench") == 0;
  const bool onlyBench = argc > 1 && std::strcmp(argv[1], "--bench-only") == 0;
  if (!onlyBench) {
    std::printf("tables\n");        testTables();
    std::printf("osc extremes\n");  testOscExtremes();
    std::printf("drum decay\n");    testDrumDecay();
    std::printf("sample\n");        testSample();
    std::printf("audio in\n");      testAudioIn();
    std::printf("spectra\n");       testOscSpectra();
    std::printf("retrigger\n");     testRetrigger();
    std::printf("filters\n");       testFilters();
    std::printf("ifx\n");           testIfx();
    std::printf("mfx\n");           testMfx();
    std::printf("mfx clicks\n");    testMfxClicks();
  }
  if (doBench || onlyBench) bench();
  std::printf("\n%s: %d checks, %d failed\n", g_fail ? "[FAIL] test_dsp" : "[PASS] test_dsp", g_checks, g_fail);
  return g_fail ? 1 : 0;
}
