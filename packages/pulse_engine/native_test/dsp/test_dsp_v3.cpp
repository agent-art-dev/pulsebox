// test_dsp_v3.cpp — tests for the DSP v3 additions (model oscillators, filter
// drive / BPF Plus, FX slot types + chaining, TubeStage, BpmDetector, Pulse ROM).
// Compiles the DSP sources directly (dsp_all.cpp). Writes WAVs to PE_DSP_OUT_DIR.
//
//   ./test_dsp_v3              all tests (+ WAVs, analysis printout)
//   ./test_dsp_v3 --bench      also the CPU benchmark of the v3 entries
//   ./test_dsp_v3 --bench-only benchmark + ROM generation time only (used for wasm)
#include "engine/dsp/dsp_all.cpp"
#include "pulse_engine.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#ifndef PE_DSP_OUT_DIR
#define PE_DSP_OUT_DIR "out"
#endif

using namespace pe::dsp;
using pe::dsp::du::midiToHz;

static int g_fail = 0, g_checks = 0;
#define CHECK(cond, ...)                                                                  \
  do {                                                                                    \
    ++g_checks;                                                                           \
    if (!(cond)) {                                                                        \
      ++g_fail;                                                                           \
      std::fprintf(stderr, "%s:%d: CHECK failed: %s\n    ", __FILE__, __LINE__, #cond);  \
      std::fprintf(stderr, __VA_ARGS__);                                                  \
      std::fprintf(stderr, "\n");                                                         \
    }                                                                                     \
  } while (0)

static const double kRates[] = {22050.0, 44100.0, 48000.0, 96000.0, 192000.0};
constexpr int kBlock = 128;
static int g_firstV3 = 0;  // first v3 osc index

// ------------------------------------------------------------------ helpers
static void writeWav(const std::string& path, const std::vector<float>& L, const std::vector<float>& R, int sr) {
  FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) return;
  const uint32_t frames = static_cast<uint32_t>(L.size());
  const uint32_t dataBytes = frames * 4;
  auto u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
  auto u16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
  std::fwrite("RIFF", 1, 4, f);
  u32(36 + dataBytes);
  std::fwrite("WAVEfmt ", 1, 8, f);
  u32(16); u16(1); u16(2); u32(static_cast<uint32_t>(sr)); u32(static_cast<uint32_t>(sr) * 4); u16(4); u16(16);
  std::fwrite("data", 1, 4, f);
  u32(dataBytes);
  for (uint32_t i = 0; i < frames; ++i)
    for (float v : {L[i], R[i]}) {
      const float c = std::max(-1.0f, std::min(1.0f, v));
      int16_t s = static_cast<int16_t>(std::lrint(c * 32767.0f));
      std::fwrite(&s, 2, 1, f);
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
// Power spectrum (Blackman-Harris 4-term, -92 dB side lobes) of x[off..off+N).
static std::vector<double> powerSpec(const std::vector<float>& x, size_t off, size_t N) {
  std::vector<std::complex<double>> a(N);
  for (size_t i = 0; i < N; ++i) {
    const double t = 2.0 * M_PI * static_cast<double>(i) / static_cast<double>(N);
    const double w = 0.35875 - 0.48829 * std::cos(t) + 0.14128 * std::cos(2 * t) - 0.01168 * std::cos(3 * t);
    a[i] = (off + i < x.size() ? x[off + i] : 0.0f) * w;
  }
  fft(a);
  std::vector<double> p(N / 2);
  for (size_t k = 0; k < N / 2; ++k) p[k] = std::norm(a[k]);
  return p;
}
static double db(double p) { return 10.0 * std::log10(p + 1e-30); }

// Worst non-harmonic component (dB re the strongest harmonic) below `topHz`.
// Harmonic windows: +-(4 bins + rel * k f).
static double aliasDbc(const std::vector<float>& x, double sr, double f0, double topHz, double rel = 0.0) {
  const size_t N = 32768;
  const auto p = powerSpec(x, x.size() > N + 4096 ? 4096 : 0, N);
  const double bin = sr / N;
  std::vector<char> harm(p.size(), 0);
  double ref = 0.0;
  for (int k = 1; k * f0 < sr / 2; ++k) {
    const double c = k * f0 / bin;
    const double w = 6.0 + rel * k * f0 / bin;
    for (long b = static_cast<long>(c - w); b <= static_cast<long>(c + w); ++b)
      if (b >= 0 && b < static_cast<long>(p.size())) {
        harm[static_cast<size_t>(b)] = 1;
        ref = std::max(ref, p[static_cast<size_t>(b)]);
      }
  }
  double worst = 0.0;
  for (size_t b = static_cast<size_t>(30.0 / bin); b < p.size() && b * bin < topHz; ++b)
    if (!harm[b]) worst = std::max(worst, p[b]);
  return db(worst) - db(ref);
}
static double rmsOf(const std::vector<float>& x, size_t a = 0, size_t b = 0) {
  if (b == 0 || b > x.size()) b = x.size();
  double s = 0.0;
  for (size_t i = a; i < b; ++i) s += static_cast<double>(x[i]) * x[i];
  return b > a ? std::sqrt(s / static_cast<double>(b - a)) : 0.0;
}
// Harmonic amplitudes (power) of a sine-driven signal: H[k] for k = 1..K.
static std::vector<double> harmonics(const std::vector<float>& x, double sr, double f0, int K) {
  const size_t N = 16384;
  const auto p = powerSpec(x, x.size() - N, N);
  const double bin = sr / N;
  std::vector<double> H(static_cast<size_t>(K) + 1, 0.0);
  for (int k = 1; k <= K && k * f0 < sr / 2; ++k) {
    const long c = std::lround(k * f0 / bin);
    double s = 0.0;
    for (long b = c - 5; b <= c + 5; ++b)
      if (b > 0 && b < static_cast<long>(p.size())) s += p[static_cast<size_t>(b)];
    H[static_cast<size_t>(k)] = s;
  }
  return H;
}
static double thdOf(const std::vector<double>& H) {
  double s = 0.0;
  for (size_t k = 2; k < H.size(); ++k) s += H[k];
  return std::sqrt(s / (H[1] + 1e-30));
}

// The ROM bank used by the ROM oscillators (rendered once at 48 kHz).
struct RomBank {
  std::vector<std::vector<float>> data;
  std::vector<SampleView> views;
  double sr = 48000.0;
  double seconds = 0.0;
  void build(double rate) {
    sr = rate;
    const int n = romCount();
    data.assign(static_cast<size_t>(n), {});
    views.assign(static_cast<size_t>(n), SampleView{});
    const auto t0 = std::chrono::steady_clock::now();
    for (int i = 0; i < n; ++i) {
      std::vector<float>& d = data[static_cast<size_t>(i)];
      d.resize(static_cast<size_t>(romMaxFrames(i, sr)));
      RomWaveInfo info;
      const int fr = romRender(i, d.data(), static_cast<int>(d.size()), sr, &info);
      d.resize(static_cast<size_t>(fr));
      SampleView& v = views[static_cast<size_t>(i)];
      v.data = d.data();
      v.frames = fr;
      v.channels = 1;
      v.sampleRate = sr;
      v.start = 0;
      v.end = fr;
      v.loopStart = info.loopStart;
      v.rootNote = info.rootNote;
    }
    seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  }
};
static RomBank g_rom;

// Render an oscillator note (held `sec`), mono -> L/R.
static void renderOsc(int type, double sr, float note, float e1, float e2, int wave, double sec, std::vector<float>& L,
                      std::vector<float>& R, float vel = 1.0f) {
  auto o = std::make_unique<Oscillator>();
  o->prepare(sr);
  o->setNoiseSeed(1234);
  o->setRomBank(g_rom.views.data(), static_cast<int>(g_rom.views.size()));
  std::vector<float> in(kBlock);
  for (int i = 0; i < kBlock; ++i) in[static_cast<size_t>(i)] = 0.3f * std::sin(0.05f * i);
  o->setAudioInput(in.data(), in.data());
  o->noteOn(type, midiToHz(note), 1.0f, vel, e1, nullptr, wave, e2);
  const size_t n = static_cast<size_t>(sec * sr);
  L.assign(n, 0.0f);
  R.assign(n, 0.0f);
  for (size_t f = 0; f < n; f += kBlock) {
    const int b = static_cast<int>(std::min<size_t>(kBlock, n - f));
    o->process(L.data() + f, R.data() + f, b);
  }
}

// ------------------------------------------------------------------ tests
static void testTables() {
  g_firstV3 = -1;
  for (int t = 0; t < oscCount(); ++t)
    if (std::strcmp(oscName(t), "Analog Shape") == 0) g_firstV3 = t;
  CHECK(g_firstV3 == 90, "v3 oscillators appended at 90 (got %d)", g_firstV3);
  CHECK(std::strcmp(oscName(89), "Pluck Bell") == 0, "v2.1 entries unchanged");
  CHECK(oscCount() == 115, "osc count %d (v3: 109, v3.1: +6)", oscCount());
  CHECK(std::strcmp(oscName(108), "Audio In Comb") == 0 && std::strcmp(oscName(109), "Zaag Bass") == 0, "v3.1 appended at 109");
  CHECK(filterCount() == 22 && std::strcmp(filterName(21), "BPF Plus") == 0, "filter table");
  CHECK(mfxCount() == 38 && std::strcmp(mfxName(28), "Short Delay") == 0 && std::strcmp(mfxName(27), "Granular Cloud") == 0,
        "mfx table");
  CHECK(oscCategory(DefaultOsc::drumRom()) == kOscCatDrumRom, "Drum ROM category");
  for (int t = 0; t < oscCount(); ++t) {
    const int nw = oscWaveCount(t);
    CHECK(std::strlen(oscEditName(t, 1)) > 0, "edit1 name of %s", oscName(t));
    if (t < g_firstV3) {
      CHECK(nw == 0 && oscEditName(t, 2)[0] == 0, "v2.1 entry %s has no WAVE/EDIT2", oscName(t));
      continue;
    }
    CHECK(std::strlen(oscEditName(t, 2)) > 0, "edit2 name of %s", oscName(t));
    std::set<std::string> names;
    for (int w = 0; w < nw; ++w) {
      const char* n = oscWaveName(t, w);
      CHECK(n && n[0], "%s wave %d name", oscName(t), w);
      names.insert(n);
    }
    CHECK(static_cast<int>(names.size()) == nw, "%s wave names unique", oscName(t));
    const int ri = oscWaveRomIndex(t, 0);
    if (ri >= 0) CHECK(ri < romCount(), "rom index");
  }
  CHECK(chordCount() == 16, "chords");
  for (int c = 0; c < 16; ++c) {
    int iv[5];
    const int n = chordIntervals(c, iv, 5);
    CHECK(n >= 3 && n <= 5 && iv[0] == 0 && chordName(c)[0], "chord %d", c);
  }
  CHECK(std::fabs(harmonicRatio(0.0f) - 0.25f) < 1e-6f && std::fabs(harmonicRatio(1.0f) - 32.0f) < 1e-6f, "harmonic map");
  for (int t = 0; t < mfxCount(); ++t)
    CHECK(mfxParamName(t, 1)[0] && mfxParamName(t, 2)[0], "fx %s param names", mfxName(t));
  // ROM table
  std::set<std::string> rn;
  std::map<int, int> perCat;
  for (int i = 0; i < romCount(); ++i) {
    rn.insert(romName(i));
    perCat[romCategory(i)]++;
    CHECK((i < romDrumCount()) == (romCategory(i) <= ROM_SCRATCH), "rom ordering at %d", i);
  }
  CHECK(static_cast<int>(rn.size()) == romCount(), "rom names unique");
  CHECK(romDrumCount() >= 150 && romDrumCount() <= 250, "drum waves %d", romDrumCount());
  CHECK(romTonalCount() >= 60 && romTonalCount() <= 80, "tonal waves %d", romTonalCount());
  for (const auto& f : pe::dsp::rom_detail::kFamilies) CHECK(pe::dsp::rom_detail::findType(f.src) >= 0, "rom src %s", f.src);
  for (const auto& l : pe::dsp::rom_detail::kLayers)
    CHECK(pe::dsp::rom_detail::findType(l.a) >= 0 && pe::dsp::rom_detail::findType(l.b) >= 0, "rom layer %s", l.name);
  for (const auto& t : pe::dsp::rom_detail::kTonal) CHECK(pe::dsp::rom_detail::findType(t.src) >= 0, "rom src %s", t.src);
  std::printf("  ROM: %d waves (%d drum, %d tonal):", romCount(), romDrumCount(), romTonalCount());
  for (auto& kv : perCat) std::printf(" %s %d,", romCategoryName(kv.first), kv.second);
  std::printf("\n  recipe hash %08x\n", romRecipeHash());
}

static void testOscExtremes() {
  std::vector<float> L(kBlock), R(kBlock), in(kBlock);
  for (int i = 0; i < kBlock; ++i) in[static_cast<size_t>(i)] = std::sin(0.1f * i);
  int combos = 0;
  for (double sr : kRates) {
    for (int t = g_firstV3; t < oscCount(); ++t) {
      const int nw = std::max(1, oscWaveCount(t));
      const int step = nw > 24 ? nw / 12 : 1;
      for (int w = 0; w < nw; w += step)
        for (float e1 : {0.0f, 0.5f, 1.0f})
          for (float e2 : {0.0f, 0.5f, 1.0f})
            for (float note : {12.0f, 60.0f, 120.0f}) {
              auto o = std::make_unique<Oscillator>();
              o->prepare(sr);
              o->setRomBank(g_rom.views.data(), static_cast<int>(g_rom.views.size()));
              o->setAudioInput(in.data(), in.data());
              o->noteOn(t, midiToHz(note), 2.0f, 1.0f, e1, nullptr, w, e2);
              float peak = 0.0f;
              bool finite = true;
              for (int b = 0; b < static_cast<int>(0.15 * sr) / kBlock; ++b) {
                if (b == 20) {  // modulate mid-note
                  o->setEdit(1.0f - e1);
                  o->setEdit2(1.0f - e2);
                  o->setFrequency(midiToHz(note + 7.0f), 0.5f);
                }
                o->process(L.data(), R.data(), kBlock);
                for (int i = 0; i < kBlock; ++i) {
                  if (!std::isfinite(L[i]) || !std::isfinite(R[i])) finite = false;
                  peak = std::max(peak, std::max(std::fabs(L[i]), std::fabs(R[i])));
                }
              }
              ++combos;
              CHECK(finite && peak < 3.0f, "%s w%d e1 %.1f e2 %.1f note %.0f sr %.0f: finite %d peak %.2f", oscName(t), w,
                    e1, e2, note, sr, finite, peak);
            }
    }
  }
  std::printf("  %d combinations finite and bounded\n", combos);
  // every WAVE of every model sounds (48 kHz, note 48)
  for (int t = g_firstV3; t < oscCount(); ++t) {
    if (oscCategory(t) == PE_OSC_CAT_AUDIO_IN) continue;
    const int nw = std::max(1, oscWaveCount(t));
    for (int w = 0; w < nw; ++w) {
      std::vector<float> a, b;
      renderOsc(t, 48000.0, 48.0f, 0.5f, 0.5f, w, oscCategory(t) == kOscCatDrumRom ? 2.5 : 0.12, a, b);
      CHECK(rmsOf(a) > 1e-3, "%s wave %d (%s) silent", oscName(t), w, oscWaveName(t, w));
    }
  }
}

// Aliasing of the oversampled models at harmonic settings (worst over 1..8 kHz).
static void testAliasing() {
  struct Case {
    const char* name;
    float e1, e2;
    int wave;
    double rel;
    double limit;
  };
  const Case cases[] = {
      {"Analog Shape", 0.0f, 0.5f, 0, 0.0, -70.0}, {"Analog Shape", 0.7f, 0.5f, 1, 0.0, -70.0},
      {"Analog Shape", 1.0f, 0.5f, 2, 0.0, -70.0}, {"Dual Osc", 0.5f, 0.5f, 6, 0.0, -70.0},
      {"Chord Saw", 0.5f, 0.0f, 14, 0.0, -70.0},  // "5th" - all voices harmonic of f/1 (0,7 approx: tested at octave)
      {"Unison", 0.0f, 0.0f, 3, 0.006, -70.0},    {"Ring Duo", 1.0f, 0.5f, 0, 0.0, -70.0},
      {"Sync Duo", 0.5f, 0.6f, 0, 0.0, -60.0},    {"Sync Duo", 0.5f, 1.0f, 1, 0.0, -50.0},
      {"Cross Mod", 1.0f, 0.5f, 18, 0.0, -60.0},  {"Cross Mod", 0.6f, 0.5f, 0, 0.0, -60.0},
      {"Phase Mod", 1.0f, 0.13f, 3, 0.0, -70.0},  {"Shaper", 1.0f, 0.5f, 0, 0.0, -70.0},
      {"Shaper", 1.0f, 0.5f, 1, 0.0, -70.0},      {"Additive 3", 0.4f, 0.6f, 0, 0.0, -70.0},
      {"Supersaw", 0.0f, 0.5f, 0, 0.006, 0.0},    {"Sync Saw", 0.5f, 0.5f, 0, 0.0, 0.0},  // v2 references
  };
  std::printf("  worst alias (dBc, 1/2/4/8 kHz fundamentals, 48 kHz, below 20 kHz):\n");
  for (const Case& c : cases) {
    int type = -1;
    for (int t = 0; t < oscCount(); ++t)
      if (std::strcmp(oscName(t), c.name) == 0) type = t;
    double worst = -200.0;
    std::printf("    %-13s w%-2d", c.name, c.wave);
    for (double f0 : {1000.0, 2000.0, 4000.0, 8000.0}) {
      std::vector<float> L, R;
      renderOsc(type, 48000.0, static_cast<float>(69.0 + 12.0 * std::log2(f0 / 440.0)), c.e1, c.e2, c.wave, 0.8, L, R);
      const bool isChord5 = std::strcmp(c.name, "Chord Saw") == 0;
      // chord "5th" (0, 7, 12): voice at +7 st is not harmonic; analyse with f0/... -> use the octave form instead
      double a = isChord5 ? 0.0 : aliasDbc(L, 48000.0, f0, 20000.0, c.rel);
      if (isChord5) {
        std::vector<float> L2, R2;
        renderOsc(type, 48000.0, static_cast<float>(69.0 + 12.0 * std::log2(f0 / 440.0)), c.e1, 0.0f, 15, 0.8, L2, R2);
        a = aliasDbc(L2, 48000.0, f0, 20000.0, 0.0);
      }
      worst = std::max(worst, a);
      std::printf(" %7.1f", a);
    }
    std::printf("   worst %.1f%s\n", worst, c.limit == 0.0 ? "  (v2 reference)" : "");
    if (c.limit < 0.0) CHECK(worst <= c.limit, "%s w%d alias %.1f dBc > %.0f", c.name, c.wave, worst, c.limit);
  }
}

static void testChords() {
  int type = -1;
  for (int t = 0; t < oscCount(); ++t)
    if (std::strcmp(oscName(t), "Chord Saw") == 0) type = t;
  const double sr = 48000.0;
  const float note = 48.0f;
  const double f0 = midiToHz(note);
  int ok = 0;
  for (int c = 0; c < 16; ++c) {
    int iv[5];
    const int n = chordIntervals(c, iv, 5);
    for (int inv : {0, 2}) {  // e1 0.5 = root position, ~0.83 = +2 inversions
      const float e1 = inv == 0 ? 0.5f : 5.0f / 6.0f;
      std::vector<float> L, R;
      renderOsc(type, sr, note, e1, 0.0f, c, 1.0, L, R);
      const size_t N = 32768;
      const auto p = powerSpec(L, 4096, N);
      const double bin = sr / N;
      // expected voice fundamentals after `inv` inversions
      std::vector<int> v(iv, iv + n);
      for (int r = 0; r < inv; ++r) {
        auto it = std::min_element(v.begin(), v.end());
        *it += 12;
      }
      double med;
      {
        std::vector<double> q(p.begin() + 20, p.begin() + static_cast<long>(3000.0 / bin));
        std::nth_element(q.begin(), q.begin() + static_cast<long>(q.size() / 2), q.end());
        med = q[q.size() / 2];
      }
      bool all = true;
      for (int s : v) {
        const double hz = f0 * std::pow(2.0, s / 12.0);
        const long b = std::lround(hz / bin);
        double pk = 0.0;
        for (long k = b - 2; k <= b + 2; ++k) pk = std::max(pk, p[static_cast<size_t>(k)]);
        if (db(pk) - db(med) < 30.0) all = false;
      }
      // lowest sounding note: nothing strong below the lowest expected voice
      const int lowest = *std::min_element(v.begin(), v.end());
      const double lowHz = f0 * std::pow(2.0, lowest / 12.0);
      double below = 0.0, at = 0.0;
      for (size_t k = static_cast<size_t>(40.0 / bin); k < static_cast<size_t>(lowHz * 0.95 / bin); ++k) below = std::max(below, p[k]);
      for (long k = std::lround(lowHz / bin) - 2; k <= std::lround(lowHz / bin) + 2; ++k) at = std::max(at, p[static_cast<size_t>(k)]);
      const bool lowOk = db(at) - db(below) > 25.0;
      CHECK(all && lowOk, "chord %s inv %d: voices %d lowest-note %d", chordName(c), inv, all, lowOk);
      if (all && lowOk) ++ok;
    }
  }
  std::printf("  chord pitch analysis: %d / 32 chord+voicing renders correct\n", ok);
}

static void testUnison() {
  int type = -1;
  for (int t = 0; t < oscCount(); ++t)
    if (std::strcmp(oscName(t), "Unison") == 0) type = t;
  const double sr = 48000.0, f0 = 440.0;
  double prev = 0.0;
  std::printf("  unison (Saw x6) spread of the 4th harmonic (Hz, 90 %% energy):");
  for (float e1 : {0.0f, 0.33f, 0.66f, 1.0f}) {
    std::vector<float> L, R;
    renderOsc(type, sr, 69.0f, e1, 0.0f, 3, 2.0, L, R);
    const size_t N = 65536;
    const auto p = powerSpec(L, 8192, N);
    const double bin = sr / N;
    const double c = 4 * f0;
    const long lo = std::lround(c * 0.94 / bin), hi = std::lround(c * 1.06 / bin), cb = std::lround(c / bin);
    double tot = 0.0;
    for (long k = lo; k <= hi; ++k) tot += p[static_cast<size_t>(k)];
    double acc = p[static_cast<size_t>(cb)];
    long w = 0;
    while (acc < 0.9 * tot && w < hi - cb) {
      ++w;
      acc += p[static_cast<size_t>(cb + w)] + p[static_cast<size_t>(cb - w)];
    }
    const double spread = 2.0 * w * bin;
    std::printf(" %.1f", spread);
    CHECK(spread >= prev, "unison spread must grow with detune (%.1f < %.1f)", spread, prev);
    prev = spread;
    // stereo: spread 0 -> identical channels
    CHECK(std::memcmp(L.data(), R.data(), L.size() * sizeof(float)) == 0, "unison spread 0 must be mono");
  }
  std::printf("\n");
  CHECK(prev > 10.0, "max detune spread %.1f Hz", prev);
  std::vector<float> L, R;
  renderOsc(type, sr, 57.0f, 0.6f, 1.0f, 3, 1.0, L, R);
  double sxy = 0, sxx = 0, syy = 0;
  for (size_t i = 0; i < L.size(); ++i) {
    sxy += L[i] * R[i];
    sxx += L[i] * L[i];
    syy += R[i] * R[i];
  }
  const double corr = sxy / std::sqrt(sxx * syy + 1e-30);
  std::printf("  unison stereo spread 1: L/R correlation %.2f, level L %.2f R %.2f\n", corr, std::sqrt(sxx / L.size()),
              std::sqrt(syy / L.size()));
  CHECK(corr < 0.9, "stereo spread decorrelates (%.2f)", corr);
}

static void testDriveAndBpfPlus() {
  const double sr = 48000.0;
  const int n = 48000;
  std::vector<float> src(static_cast<size_t>(n));
  for (int i = 0; i < n; ++i) src[static_cast<size_t>(i)] = 0.5f * std::sin(2.0 * M_PI * 220.0 * i / sr);
  auto run = [&](int type, float cut, float res, float drive, bool setD, std::vector<float>& out) {
    Filter f;
    f.prepare(sr);
    f.setType(type);
    if (setD) f.setDrive(drive);
    out = src;
    std::vector<float> r = src;
    for (int b = 0; b < n; b += 32) {
      f.setParams(cut, res);
      f.process(out.data() + b, r.data() + b, 32);
    }
  };
  // drive 0 bit-identical (every type)
  for (int t = 1; t < filterCount(); ++t) {
    std::vector<float> a, b;
    run(t, 1500.0f, 0.4f, 0.0f, false, a);
    run(t, 1500.0f, 0.4f, 0.0f, true, b);
    CHECK(std::memcmp(a.data(), b.data(), a.size() * 4) == 0, "drive 0 must be identical (%s)", filterName(t));
  }
  // sweep: level within 3 dB of drive 0, THD rising
  std::printf("  drive sweep (LPF 12dB open, 220 Hz sine 0.5): level dB / THD %%:");
  double ref = 0.0, prevThd = -1.0, worstJump = 0.0;
  for (float d = 0.0f; d <= 1.0001f; d += 0.125f) {
    std::vector<float> y;
    run(1, 20000.0f, 0.0f, d, true, y);
    const double lv = 20 * std::log10(rmsOf(y, 8000) + 1e-12);
    if (d == 0.0f) ref = lv;
    const double thd = thdOf(harmonics(y, sr, 220.0, 15)) * 100.0;
    std::printf(" %.1f/%.1f", lv - ref, thd);
    worstJump = std::max(worstJump, std::fabs(lv - ref));
    CHECK(thd >= prevThd - 0.05, "THD must rise with drive (%.2f < %.2f at %.2f)", thd, prevThd, d);
    prevThd = thd;
  }
  std::printf("\n");
  CHECK(worstJump < 3.0, "drive level change %.2f dB", worstJump);
  CHECK(prevThd > 10.0, "full drive THD %.1f %%", prevThd);
  // BPF Plus: res 0 = unity; res 1 = +24 dB at centre, ~unity 3 octaves away
  const int bpp = 21;
  for (double fHz : {100.0, 1000.0, 5000.0}) {
    for (int i = 0; i < n; ++i) src[static_cast<size_t>(i)] = 0.1f * std::sin(2.0 * M_PI * fHz * i / sr);
    std::vector<float> y;
    run(bpp, 1000.0f, 0.0f, 0.0f, false, y);
    const double g0 = 20 * std::log10(rmsOf(y, 8000) / rmsOf(src, 8000));
    run(bpp, 1000.0f, 1.0f, 0.0f, false, y);
    const double g1 = 20 * std::log10(rmsOf(y, 8000) / rmsOf(src, 8000));
    std::printf("  BPF Plus @%.0f Hz (centre 1 kHz): res0 %+.2f dB, res1 %+.2f dB\n", fHz, g0, g1);
    CHECK(std::fabs(g0) < 0.1, "BPF Plus res 0 unity (%.2f)", g0);
    if (fHz == 1000.0) CHECK(std::fabs(g1 - 24.0) < 1.0, "BPF Plus peak %.2f", g1);
    else CHECK(std::fabs(g1) < 2.5, "BPF Plus off-centre %.2f", g1);
  }
}

static void sine(std::vector<float>& x, double sr, double f, float a, size_t n) {
  x.resize(n);
  for (size_t i = 0; i < n; ++i) x[i] = a * static_cast<float>(std::sin(2.0 * M_PI * f * static_cast<double>(i) / sr));
}
static void runTube(TubeStage& t, std::vector<float>& L, std::vector<float>& R) {
  for (size_t f = 0; f < L.size(); f += kBlock) {
    const int b = static_cast<int>(std::min<size_t>(kBlock, L.size() - f));
    t.process(L.data() + f, R.data() + f, b);
  }
}

static void drumLoop(double sr, double bpm, double sec, std::vector<float>& out, int style, uint32_t seed);

static void testTube() {
  const double sr = 48000.0;
  // bypass identity (off from the start, and after an on -> off fade)
  {
    TubeStage t;
    t.prepare(sr, kBlock);
    t.setGain(0.7f);
    std::vector<float> L, R, L0;
    sine(L, sr, 440.0, 0.8f, 48000);
    R = L;
    L0 = L;
    runTube(t, L, R);
    CHECK(std::memcmp(L.data(), L0.data(), L.size() * 4) == 0, "tube off = identity");
    t.setOn(true);
    std::vector<float> A = L0, B = L0;
    runTube(t, A, B);
    t.setOn(false);
    A = L0;
    B = L0;
    runTube(t, A, B);  // fade out (10 ms) then identity
    std::vector<float> C = L0, D = L0;
    runTube(t, C, D);
    CHECK(std::memcmp(C.data(), L0.data(), C.size() * 4) == 0, "tube identity after switching off");
    // smooth switching: max step during the fade-in bounded
    TubeStage t2;
    t2.prepare(sr, kBlock);
    t2.setGain(1.0f);
    std::vector<float> E, F;
    sine(E, sr, 220.0, 0.5f, 24064);
    F = E;
    for (size_t f = 0; f < E.size(); f += kBlock) {
      if (f == 4800) t2.setOn(true);
      if (f == 14400) t2.setOn(false);
      t2.process(E.data() + f, F.data() + f, kBlock);
    }
    float maxStep = 0.0f;
    for (size_t i = 1; i < E.size(); ++i) maxStep = std::max(maxStep, std::fabs(E[i] - E[i - 1]));
    const float sineStep = static_cast<float>(0.5 * 2 * M_PI * 220.0 / sr);
    std::printf("  tube on/off at full gain: max sample step %.4f (sine's own %.4f)\n", maxStep, sineStep);
    CHECK(maxStep < 3.0f * sineStep + 0.02f, "tube switching click %.4f", maxStep);
  }
  // THD vs gain (1 kHz, -12 dBFS RMS sine)
  std::printf("  tube THD vs gain (1 kHz sine 0.35): gain THD%% H2/H3(dB) level(dB)\n");
  double prevThd = -1.0;
  for (float g : {0.0f, 0.1f, 0.2f, 0.3f, 0.4f, 0.5f, 0.6f, 0.7f, 0.8f, 0.9f, 1.0f}) {
    TubeStage t;
    t.prepare(sr, kBlock);
    t.setGain(g);
    t.setOn(true);
    t.reset();
    std::vector<float> L, R;
    sine(L, sr, 1000.0, 0.35f, 48000);
    R = L;
    runTube(t, L, R);
    const auto H = harmonics(L, sr, 1000.0, 12);
    const double thd = thdOf(H) * 100.0;
    const double lvl = 20 * std::log10(rmsOf(L, 24000) / (0.35 / std::sqrt(2.0)));
    std::printf("    %.1f  %7.3f  %+6.1f  %+5.2f\n", g, thd, db(H[2]) - db(H[3]), lvl);
    if (g == 0.0f) CHECK(thd < 0.1, "tube gain 0 THD %.3f %%", thd);
    if (g > 0.0f && g <= 0.5f) CHECK(H[2] > H[3], "2nd harmonic dominant at gain %.1f", g);
    if (thd > 0.1) CHECK(thd >= prevThd * 0.98, "THD rises with gain (%.3f < %.3f)", thd, prevThd);
    CHECK(std::fabs(lvl) < 2.0, "sine level compensation %.2f dB at gain %.1f", lvl, g);
    prevThd = thd;
  }
  CHECK(prevThd > 5.0, "full tube gain saturates (THD %.1f %%)", prevThd);
  // aliasing: 5 kHz sine at max gain
  {
    TubeStage t;
    t.prepare(sr, kBlock);
    t.setGain(1.0f);
    t.setOn(true);
    t.reset();
    std::vector<float> L, R;
    sine(L, sr, 5000.0, 0.5f, 65536);
    R = L;
    runTube(t, L, R);
    const double a = aliasDbc(L, sr, 5000.0, 20000.0);
    std::printf("  tube aliasing, 5 kHz sine 0.5 at gain 1: worst non-harmonic below 20 kHz %.1f dBc\n", a);
    CHECK(a < -80.0, "tube aliasing %.1f dBc", a);
  }
  // loudness compensation on a drum loop (program material)
  {
    std::vector<float> loop;
    drumLoop(sr, 124.0, 6.0, loop, 0, 77);
    double in = rmsOf(loop), lo = 1e9, hi = -1e9;
    std::printf("  tube on a drum loop, level change vs gain (dB):");
    for (float g : {0.0f, 0.25f, 0.5f, 0.75f, 1.0f}) {
      TubeStage t;
      t.prepare(sr, kBlock);
      t.setGain(g);
      t.setOn(true);
      t.reset();
      std::vector<float> L = loop, R = loop;
      runTube(t, L, R);
      const double d = 20 * std::log10(rmsOf(L) / in);
      std::printf(" %+.2f", d);
      lo = std::min(lo, d);
      hi = std::max(hi, d);
      writeWav(std::string(PE_DSP_OUT_DIR) + "/v3_tube_gain_" + std::to_string(static_cast<int>(g * 100)) + ".wav", L, R,
               48000);
    }
    std::printf("  (spread %.2f dB)\n", hi - lo);
    CHECK(hi - lo < 3.0, "tube loudness spread %.2f dB", hi - lo);
  }
}

// ---- synthetic drum loops (for BPM tests and FX renders)
// style 0: four-on-floor + offbeat hats; 1: breakbeat (syncopated kick);
// 2: half-time (snare on 3); 3: rendered with Pulse ROM drums (kick/snare/hat)
static void drumLoop(double sr, double bpm, double sec, std::vector<float>& out, int style, uint32_t seed) {
  const size_t n = static_cast<size_t>(sec * sr);
  out.assign(n, 0.0f);
  const double step = 60.0 / bpm / 4.0;  // 16ths
  uint32_t rng = seed * 2654435761u + 1u;
  auto rnd = [&]() {
    rng = rng * 1664525u + 1013904223u;
    return static_cast<float>(rng >> 8) / 16777216.0f;
  };
  auto addOsc = [&](int type, size_t at, float vel) {
    Oscillator o;
    o.prepare(sr);
    o.setNoiseSeed(rng);
    o.noteOn(type, 220.0f, 1.0f, vel, 0.5f, nullptr);
    float L[256], R[256];
    for (size_t p = at; p < n && o.isActive(); p += 256) {
      const int b = static_cast<int>(std::min<size_t>(256, n - p));
      o.process(L, R, b);
      for (int i = 0; i < b; ++i) out[p + static_cast<size_t>(i)] += 0.5f * L[i];
    }
  };
  auto addRom = [&](int idx, size_t at, float vel) {
    const auto& d = g_rom.data[static_cast<size_t>(idx)];
    for (size_t i = 0; i < d.size() && at + i < n; ++i) out[at + i] += 0.6f * vel * d[i];
  };
  const int kick = DefaultOsc::kick(), snare = DefaultOsc::snare(), hat = DefaultOsc::hatClosed();
  int rk = 0, rs = 0, rh = 0;
  if (style == 3) {
    for (int i = 0; i < romCount(); ++i) {
      if (!rk && romCategory(i) == ROM_KICK && i > 5) rk = i;
      if (!rs && romCategory(i) == ROM_SNARE) rs = i + 3;
      if (!rh && romCategory(i) == ROM_HAT) rh = i + 1;
    }
  }
  for (int s = 0; s * step < sec; ++s) {
    const size_t at = static_cast<size_t>(s * step * sr + (rnd() - 0.5f) * 0.002f * sr + 0.003 * sr);
    const int p = s % 16;
    bool k = false, sn = false, h = false;
    switch (style) {
      case 0: case 3: k = p % 4 == 0; sn = p == 4 || p == 12; h = p % 4 == 2 || (p % 2 == 1 && rnd() < 0.3f); break;
      case 1: k = p == 0 || p == 6 || p == 10 || (p == 15 && rnd() < 0.5f); sn = p == 4 || p == 12; h = p % 2 == 0; break;
      default: k = p == 0 || p == 10; sn = p == 8; h = p % 2 == 0; break;
    }
    const float v = 0.8f + 0.2f * rnd();
    if (style == 3) {
      if (k) addRom(rk, at, v);
      if (sn) addRom(rs, at, v);
      if (h) addRom(rh, at, 0.5f * v);
    } else {
      if (k) addOsc(kick, at, v);
      if (sn) addOsc(snare, at, v);
      if (h) addOsc(hat, at, 0.6f * v);
    }
  }
}

static void testBpm() {
  const double sr = 48000.0;
  int total = 0, okFolded = 0, okRaw = 0, octaveErr = 0, straight = 0;
  double worstErr = 0.0;
  std::printf("  BPM detector (8 s scans, 48 kHz):\n");
  auto scan = [&](const std::vector<float>& x, float secs, BpmDetector& d) {
    d.start(secs);
    size_t f = 0;
    for (; f + kBlock <= x.size() && d.state() == BpmDetector::SCANNING; f += kBlock) d.process(x.data() + f, kBlock);
    std::vector<float> zero(kBlock, 0.0f);
    for (int guard = 0; d.state() == BpmDetector::SCANNING && guard < 4000; ++guard) d.process(zero.data(), kBlock);
  };
  BpmDetector det;
  det.prepare(sr, 16.0f);
  double maxNsBlock = 0.0;
  for (int style = 0; style < 4; ++style) {
    for (int i = 0; i < 10; ++i) {
      const double bpm = (style == 2 ? 70.0 : 72.0) + i * (style == 2 ? 6.3 : 11.7) + style * 1.37;
      std::vector<float> x;
      drumLoop(sr, bpm, 9.0, x, style, static_cast<uint32_t>(i * 31 + style));
      const auto t0 = std::chrono::steady_clock::now();
      scan(x, 8.0f, det);
      const double ns = std::chrono::duration<double, std::nano>(std::chrono::steady_clock::now() - t0).count();
      maxNsBlock = std::max(maxNsBlock, ns / (8.0 * sr / kBlock));
      const float r = det.result();
      ++total;
      bool folded = false, raw = false;
      if (det.state() == BpmDetector::DONE) {
        raw = std::fabs(r - bpm) <= 0.5;
        for (double m : {0.5, 1.0, 2.0})
          if (std::fabs(r - bpm * m) <= 0.5 * m) folded = true;
        if (folded && !raw && (style == 0 || style == 3)) ++octaveErr;
        if (folded) worstErr = std::max(worstErr, std::min({std::fabs(r - bpm), std::fabs(r - 2 * bpm) / 2, std::fabs(r - bpm / 2) * 2}));
      }
      if (style == 0 || style == 3) {  // unambiguous metre (breakbeat / half-time: octave-folded only)
        ++straight;
        if (raw) ++okRaw;
      }
      if (folded) ++okFolded;
      std::printf("    style %d  true %6.2f  got %6.1f  conf %.2f  %s\n", style, bpm, static_cast<double>(r), det.confidence(),
                  raw ? "ok" : (folded ? "octave" : "WRONG"));
    }
  }
  const double octRate = 100.0 * octaveErr / std::max(straight, 1);
  std::printf("  BPM: %d/%d within +-0.5 BPM (octave-folded), %d/%d exact octave on straight loops, octave errors (straight) %.1f %%, "
              "worst folded error %.2f BPM\n",
              okFolded, total, okRaw, straight, octRate, worstErr);
  CHECK(okFolded >= total * 9 / 10, "BPM accuracy %d/%d", okFolded, total);
  CHECK(octRate < 5.0, "octave errors %.1f %% (straight loops)", octRate);
  // failures: silence and white noise
  {
    std::vector<float> z(static_cast<size_t>(9 * sr), 0.0f);
    scan(z, 8.0f, det);
    CHECK(det.state() == BpmDetector::FAILED, "silence -> failed (%d)", det.state());
    uint32_t rng = 5;
    for (float& v : z) {
      rng = rng * 1664525u + 1013904223u;
      v = (static_cast<float>(rng >> 8) / 8388608.0f - 1.0f) * 0.3f;
    }
    scan(z, 8.0f, det);
    std::printf("  white noise: state %d conf %.2f\n", det.state(), det.confidence());
    CHECK(det.state() == BpmDetector::FAILED, "noise -> failed");
  }
  std::printf("  BPM detector cost: worst mean %.0f ns per 128-frame block (incl. analysis)\n", maxNsBlock);
}

static void testRom() {
  const double sr = 48000.0;
  // determinism + level / clipping / DC / loops
  int clipped = 0, dcBad = 0, loopBad = 0;
  std::map<int, std::vector<double>> lev;
  size_t totalFrames = 0;
  for (int i = 0; i < romCount(); ++i) {
    const auto& d = g_rom.data[static_cast<size_t>(i)];
    totalFrames += d.size();
    float pk = 0.0f;
    double mean = 0.0;
    for (float v : d) {
      pk = std::max(pk, std::fabs(v));
      mean += v;
    }
    mean /= std::max<size_t>(1, d.size());
    if (pk > 0.8913f + 1e-4f) ++clipped;
    if (std::fabs(mean) > 0.01) ++dcBad;
    CHECK(pk > 0.05f, "rom %d %s nearly silent (peak %.3f)", i, romName(i), pk);
    CHECK(d.size() >= 64, "rom %d length", i);
    // short-term loudness (max 50 ms RMS)
    lev[romCategory(i)].push_back(20 * std::log10(pe::dsp::rom_detail::shortRms(d, sr) + 1e-9));
    const SampleView& v = g_rom.views[static_cast<size_t>(i)];
    if (v.loopStart >= 0) {
      // wrap discontinuity vs the signal's typical step
      double typ = 0.0;
      for (size_t k = static_cast<size_t>(v.loopStart) + 1; k < d.size(); ++k) typ = std::max(typ, static_cast<double>(std::fabs(d[k] - d[k - 1])));
      const double jump = std::fabs(d.back() - d[static_cast<size_t>(v.loopStart)]);
      if (jump > 1.5 * typ + 1e-3) ++loopBad;
    }
    // first/last samples (no clicks)
    CHECK(std::fabs(d.front()) < 0.01f && (v.loopStart >= 0 || std::fabs(d.back()) < 0.02f), "rom %d %s edges %.3f %.3f", i,
          romName(i), d.front(), d.back());
  }
  CHECK(clipped == 0, "%d ROM waves above -1 dBFS", clipped);
  CHECK(dcBad == 0, "%d ROM waves with DC", dcBad);
  CHECK(loopBad == 0, "%d ROM loops with a wrap click", loopBad);
  std::printf("  ROM: %d waves, %.1f s audio (%.1f MB as float) rendered in %.3f s at 48 kHz\n", romCount(),
              totalFrames / sr, totalFrames * 4.0 / 1048576.0, g_rom.seconds);
  std::printf("  short-term level per category (dBFS, min / median / max):\n");
  for (auto& kv : lev) {
    auto v = kv.second;
    std::sort(v.begin(), v.end());
    std::printf("    %-11s %3zu waves  %6.1f / %6.1f / %6.1f\n", romCategoryName(kv.first), v.size(), v.front(), v[v.size() / 2],
                v.back());
    CHECK(v.back() - v.front() < 16.0, "level spread %s %.1f dB", romCategoryName(kv.first), v.back() - v.front());
  }
  // determinism: render a sample of waves again (and in parallel order) -> same bytes
  int same = 0, checked = 0;
  for (int i = 0; i < romCount(); i += 7) {
    std::vector<float> d(static_cast<size_t>(romMaxFrames(i, sr)));
    const int n = romRender(i, d.data(), static_cast<int>(d.size()), sr);
    ++checked;
    if (n == static_cast<int>(g_rom.data[static_cast<size_t>(i)].size()) &&
        std::memcmp(d.data(), g_rom.data[static_cast<size_t>(i)].data(), static_cast<size_t>(n) * 4) == 0)
      ++same;
  }
  CHECK(same == checked, "ROM determinism %d/%d", same, checked);
  std::printf("  determinism: %d/%d re-rendered waves bit-identical\n", same, checked);
  // 32 kHz generation time (web suggestion)
  {
    const auto t0 = std::chrono::steady_clock::now();
    size_t fr = 0;
    for (int i = 0; i < romCount(); ++i) {
      std::vector<float> d(static_cast<size_t>(romMaxFrames(i, 32000.0)));
      fr += static_cast<size_t>(romRender(i, d.data(), static_cast<int>(d.size()), 32000.0));
    }
    std::printf("  ROM at 32 kHz: %.3f s, %.1f MB float\n",
                std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(), fr * 4.0 / 1048576.0);
  }
  CHECK(g_rom.seconds < 2.5, "ROM generation %.2f s", g_rom.seconds);
  // Drum ROM oscillator: pitch = playback rate, reverse, decay
  {
    int dr = DefaultOsc::drumRom();
    std::vector<float> a, b, c, d2;
    renderOsc(dr, sr, 60.0f, 0.5f, 0.5f, 0, 1.0, a, b);
    auto o = std::make_unique<Oscillator>();
    o->prepare(sr);
    o->setRomBank(g_rom.views.data(), romCount());
    o->noteOn(dr, 440.0f, 2.0f, 1.0f, 0.5f, nullptr, 0, 0.5f);  // PITCH +12 -> twice as fast
    std::vector<float> L(48000), R(48000);
    size_t len2 = 0;
    for (size_t f = 0; f < L.size() && o->isActive(); f += kBlock) {
      o->process(L.data() + f, R.data() + f, kBlock);
      len2 = f + kBlock;
    }
    size_t len1 = g_rom.data[0].size();
    std::printf("  Drum ROM wave 0: %zu frames natural, %zu at +12 st (expected ~%zu)\n", len1, len2, len1 / 2);
    CHECK(std::abs(static_cast<long>(len2) - static_cast<long>(len1 / 2)) < 2 * kBlock, "pitch = playback rate");
    CHECK(o->isOneShot(), "Drum ROM is one-shot");
  }
}

static int findMfx(const char* n) {
  for (int t = 0; t < mfxCount(); ++t)
    if (std::strcmp(mfxName(t), n) == 0) return t;
  return -1;
}

static void testFx() {
  // new types: finite/bounded at all params and rates
  std::vector<float> L(kBlock), R(kBlock);
  for (double sr : kRates) {
    for (int t = 28; t < mfxCount(); ++t)
      for (float x : {0.0f, 0.5f, 1.0f})
        for (float y : {0.0f, 0.5f, 1.0f}) {
          auto fx = std::make_unique<MasterFx>();
          fx->prepare(sr, kBlock);
          fx->setType(t);
          fx->reset();
          fx->setOn(true);
          fx->setXY(x, y);
          fx->setTempo(300.0f);
          float pk = 0.0f;
          bool fin = true;
          for (int b = 0; b < static_cast<int>(sr * 0.5) / kBlock; ++b) {
            for (int i = 0; i < kBlock; ++i) L[i] = R[i] = ((b * kBlock + i) % 400 < 200) ? 0.7f : -0.7f;
            if (b == 40) fx->setTempo(20.0f);
            fx->process(L.data(), R.data(), kBlock);
            for (int i = 0; i < kBlock; ++i) {
              fin = fin && std::isfinite(L[i]) && std::isfinite(R[i]);
              pk = std::max(pk, std::max(std::fabs(L[i]), std::fabs(R[i])));
            }
          }
          CHECK(fin && pk < 8.0f, "%s x%.1f y%.1f sr %.0f peak %.2f", mfxName(t), x, y, sr, pk);
        }
  }
  // chain null test: slot B fed (own bus + slot A output) == manual sum
  {
    const double sr = 48000.0;
    std::vector<float> busA, busB;
    drumLoop(sr, 120.0, 2.0, busA, 0, 3);
    drumLoop(sr, 120.0, 2.0, busB, 1, 4);
    auto mk = [&](const char* n, float x, float y) {
      auto f = std::make_unique<MasterFx>();
      f->prepare(sr, kBlock);
      f->setType(findMfx(n));
      f->reset();
      f->setOn(true);
      f->setXY(x, y);
      return f;
    };
    auto a1 = mk("Short Delay", 0.4f, 0.5f), b1 = mk("Compressor", 0.6f, 0.3f);
    auto a2 = mk("Short Delay", 0.4f, 0.5f), b2 = mk("Compressor", 0.6f, 0.3f);
    std::vector<float> aL = busA, aR = busA, bL = busB, bR = busB;      // chained
    std::vector<float> cL = busA, cR = busA, dL = busB, dR = busB;      // manual
    double diff = 0.0;
    for (size_t f = 0; f < busA.size(); f += kBlock) {
      a1->process(aL.data() + f, aR.data() + f, kBlock);
      b1->setChainInput(aL.data() + f, aR.data() + f);
      b1->process(bL.data() + f, bR.data() + f, kBlock);
      a2->process(cL.data() + f, cR.data() + f, kBlock);
      for (int i = 0; i < kBlock; ++i) {
        dL[f + i] += cL[f + i];
        dR[f + i] += cR[f + i];
      }
      b2->process(dL.data() + f, dR.data() + f, kBlock);
    }
    for (size_t i = 0; i < bL.size(); ++i) diff = std::max(diff, static_cast<double>(std::fabs(bL[i] - dL[i]) + std::fabs(bR[i] - dR[i])));
    CHECK(diff == 0.0, "chain null test diff %g", diff);
    std::printf("  FX chain 1->2 null test: max diff %g\n", diff);
    // three independent instances: same input, same type -> identical; different types don't interact
    auto s1 = mk("Mod Delay", 0.5f, 0.6f), s2 = mk("Mod Delay", 0.5f, 0.6f), s3 = mk("Reverb Hall", 0.5f, 0.6f);
    std::vector<float> x1 = busA, y1 = busA, x2 = busA, y2 = busA, x3 = busA, y3 = busA;
    for (size_t f = 0; f < busA.size(); f += kBlock) {
      s1->process(x1.data() + f, y1.data() + f, kBlock);
      s3->process(x3.data() + f, y3.data() + f, kBlock);
      s2->process(x2.data() + f, y2.data() + f, kBlock);
    }
    CHECK(std::memcmp(x1.data(), x2.data(), x1.size() * 4) == 0, "slot instances independent");
  }
  // pitch shifter accuracy (sine, measured by FFT peak with parabolic interpolation)
  {
    const double sr = 48000.0;
    std::printf("  Pitch Shifter accuracy (440 Hz sine, balance 1):");
    for (double cents : {-2400.0, -1200.0, -500.0, 700.0, 1200.0, 2400.0}) {
      MasterFx fx;
      fx.prepare(sr, kBlock);
      fx.setType(findMfx("Pitch Shifter"));
      fx.reset();
      fx.setOn(true);
      fx.setXY(static_cast<float>(0.5 + cents / 4800.0), 1.0f);
      std::vector<float> a, b;
      sine(a, sr, 440.0, 0.5f, 96000);
      b = a;
      for (size_t f = 0; f < a.size(); f += kBlock) fx.process(a.data() + f, b.data() + f, kBlock);
      const size_t N = 65536;
      const auto p = powerSpec(a, a.size() - N, N);
      size_t k = 1;
      for (size_t i = 2; i + 1 < p.size(); ++i)
        if (p[i] > p[k]) k = i;
      const double l = db(p[k - 1]), c = db(p[k]), r = db(p[k + 1]);
      const double off = 0.5 * (l - r) / (l - 2 * c + r);
      const double hz = (k + off) * sr / N;
      const double got = 1200.0 * std::log2(hz / 440.0);
      std::printf(" %+.0f->%+.1f", cents, got);
      CHECK(std::fabs(got - cents) < 5.0, "pitch shift %.0f cent measured %.1f", cents, got);
    }
    std::printf("\n");
  }
  // EQ / Compressor / Distortion sanity
  {
    const double sr = 48000.0;
    auto gainOf = [&](const char* n, float x, float y, double f, float amp) {
      MasterFx fx;
      fx.prepare(sr, kBlock);
      fx.setType(findMfx(n));
      fx.reset();
      fx.setOn(true);
      fx.setXY(x, y);
      std::vector<float> a, b, ref;
      sine(a, sr, f, amp, 48000);
      ref = a;
      b = a;
      for (size_t s = 0; s < a.size(); s += kBlock) fx.process(a.data() + s, b.data() + s, kBlock);
      return 20 * std::log10(rmsOf(a, 24000) / rmsOf(ref, 24000));
    };
    const double lo = gainOf("EQ 2-Band", 1.0f, 0.5f, 50.0, 0.1f), hi = gainOf("EQ 2-Band", 0.5f, 0.0f, 12000.0, 0.1f);
    const double flat = gainOf("EQ 2-Band", 0.5f, 0.5f, 1000.0, 0.1f);
    std::printf("  EQ 2-Band: low +15 -> %+.1f dB @50 Hz, high -15 -> %+.1f dB @12 kHz, flat %+.2f dB\n", lo, hi, flat);
    CHECK(lo > 12.0 && hi < -11.0 && std::fabs(flat) < 0.1, "EQ response");
    const double c0 = gainOf("Compressor", 0.0f, 0.2f, 200.0, 0.1f), c1 = gainOf("Compressor", 1.0f, 0.2f, 200.0, 0.8f);
    std::printf("  Compressor: quiet signal %+.1f dB, loud signal at max sensitivity %+.1f dB\n", c0, c1);
    CHECK(c1 < c0 - 3.0, "compressor reduces loud signals");
  }
}

// ---- WAV renders + numeric summary
static void renders() {
  const double sr = 48000.0;
  const std::string out = PE_DSP_OUT_DIR;
  std::printf("  rendering WAVs to %s\n", out.c_str());
  // oscillators: a 4-note phrase per model with EDIT sweeps, WAVE 0 / mid / last
  for (int t = g_firstV3; t < oscCount(); ++t) {
    std::vector<float> L, R;
    const int nw = std::max(1, oscWaveCount(t));
    const int waves[3] = {0, nw / 2, nw - 1};
    const float notes[4] = {48, 55, 60, 63};
    for (int wi = 0; wi < 3; ++wi) {
      for (int k = 0; k < 4; ++k) {
        std::vector<float> a, b;
        auto o = std::make_unique<Oscillator>();
        o->prepare(sr);
        o->setRomBank(g_rom.views.data(), romCount());
        std::vector<float> in(kBlock);
        o->noteOn(t, midiToHz(notes[k]), 1.0f, 1.0f, 0.2f, nullptr, waves[wi], 0.5f);
        const size_t n = static_cast<size_t>(0.45 * sr);
        a.resize(n);
        b.resize(n);
        for (size_t f = 0; f < n; f += kBlock) {
          const float ph = static_cast<float>(f) / n;
          o->setEdit(0.2f + 0.7f * ph);
          o->setEdit2(0.5f + 0.25f * std::sin(6.28f * ph));
          for (int i = 0; i < kBlock; ++i) in[static_cast<size_t>(i)] = 0.2f * std::sin(0.01f * (f + i));
          o->setAudioInput(in.data(), in.data());
          o->process(a.data() + f, b.data() + f, static_cast<int>(std::min<size_t>(kBlock, n - f)));
        }
        for (size_t i = 0; i < n; ++i) {
          const float env = std::min(1.0f, (n - i) / (0.02f * static_cast<float>(sr)));
          L.push_back(0.5f * a[i] * env);
          R.push_back(0.5f * b[i] * env);
        }
      }
      if (nw == 1) break;
    }
    writeWav(out + "/v3_osc_" + std::to_string(t) + "_" + safeName(oscName(t)) + ".wav", L, R, 48000);
    double pk = 0;
    for (float v : L) pk = std::max(pk, static_cast<double>(std::fabs(v)));
    std::printf("    osc %-14s rms %.3f peak %.3f\n", oscName(t), rmsOf(L), pk);
  }
  // FX: each v3 type on a drum loop, P1 swept
  std::vector<float> loop;
  drumLoop(sr, 120.0, 4.0, loop, 1, 9);
  for (int t = 28; t < mfxCount(); ++t) {
    MasterFx fx;
    fx.prepare(sr, kBlock);
    fx.setTempo(120.0f);
    fx.setType(t);
    fx.reset();
    fx.setOn(true);
    std::vector<float> L = loop, R = loop;
    for (size_t f = 0; f < L.size(); f += kBlock) {
      fx.setXY(static_cast<float>(f) / L.size(), 0.6f);
      fx.process(L.data() + f, R.data() + f, kBlock);
    }
    writeWav(out + "/v3_fx_" + std::to_string(t) + "_" + safeName(mfxName(t)) + ".wav", L, R, 48000);
    std::printf("    fx  %-14s rms %.3f (dry %.3f)\n", mfxName(t), rmsOf(L), rmsOf(loop));
  }
  // ROM audition: every drum wave (0.35 s slots) then every tonal wave (0.9 s)
  {
    std::vector<float> L;
    for (int i = 0; i < romCount(); ++i) {
      const auto& d = g_rom.data[static_cast<size_t>(i)];
      const size_t slot = static_cast<size_t>((i < romDrumCount() ? 0.35 : 0.9) * sr);
      for (size_t k = 0; k < slot; ++k) {
        float v = 0.0f;
        if (k < d.size()) v = d[k];
        else if (g_rom.views[static_cast<size_t>(i)].loopStart >= 0) {  // keep looping
          const size_t ls = static_cast<size_t>(g_rom.views[static_cast<size_t>(i)].loopStart);
          v = d[ls + (k - d.size()) % (d.size() - ls)];
        }
        const float fade = std::min(1.0f, (slot - k) / (0.01f * static_cast<float>(sr)));
        L.push_back(v * fade);
      }
    }
    writeWav(out + "/v3_rom_audition.wav", L, L, 48000);
    std::printf("    ROM audition: %.1f s\n", L.size() / sr);
  }
}

// ------------------------------------------------------------------ bench
template <typename F>
static double nsPerSample(F&& f, long samples) {
  f();
  const auto t0 = std::chrono::steady_clock::now();
  f();
  return std::chrono::duration<double, std::nano>(std::chrono::steady_clock::now() - t0).count() / static_cast<double>(samples);
}
static void bench() {
  const double sr = 48000.0;
  const long N = 48000 * 2;
  std::vector<float> L(kBlock), R(kBlock), in(kBlock, 0.1f);
  std::printf("\nCPU v3 (ns per sample per instance, 48 kHz, block %d):\n", kBlock);
  int ss = 0;
  for (int t = 0; t < oscCount(); ++t)
    if (std::strcmp(oscName(t), "Supersaw") == 0) ss = t;
  auto oscNs = [&](int t, int wave) {
    auto o = std::make_unique<Oscillator>();
    o->prepare(sr);
    o->setRomBank(g_rom.views.data(), romCount());
    o->setAudioInput(in.data(), in.data());
    return nsPerSample([&] {
      for (long f = 0; f < N; f += kBlock) {
        if (f % 24000 == 0) o->noteOn(t, 220.0f, 1.0f, 1.0f, 0.6f, nullptr, wave, 0.7f);
        o->process(L.data(), R.data(), kBlock);
      }
    }, N);
  };
  const double ssNs = oscNs(ss, 0);
  std::printf("  reference Supersaw %.1f\n", ssNs);
  for (int t = g_firstV3; t < oscCount(); ++t) {
    const int nw = oscWaveCount(t);
    const int w = std::strcmp(oscName(t), "Unison") == 0 ? 3 : (nw > 0 ? nw - 1 : 0);  // heaviest wave
    const double ns = oscNs(t, w);
    std::printf("  %-14s %6.1f  (%.2fx Supersaw)\n", oscName(t), ns, ns / ssNs);
  }
  {
    Filter f;
    f.prepare(sr);
    f.setType(1);
    f.setDrive(0.7f);
    const double ns = nsPerSample([&] {
      for (long s = 0; s < N; s += kBlock) {
        f.setParams(800.0f, 0.5f);
        for (int i = 0; i < kBlock; ++i) L[i] = R[i] = (i & 16) ? 0.3f : -0.3f;
        f.process(L.data(), R.data(), kBlock);
      }
    }, N);
    std::printf("  LPF 12dB + drive (mono path) %.1f\n", ns);
    Filter g;
    g.prepare(sr);
    g.setType(21);
    const double ns2 = nsPerSample([&] {
      for (long s = 0; s < N; s += kBlock) {
        g.setParams(800.0f, 0.5f);
        for (int i = 0; i < kBlock; ++i) L[i] = R[i] = (i & 16) ? 0.3f : -0.3f;
        g.process(L.data(), R.data(), kBlock);
      }
    }, N);
    std::printf("  BPF Plus %.1f\n", ns2);
  }
  for (int t = 28; t < mfxCount(); ++t) {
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
    std::printf("  FX %-14s %6.1f (stereo)\n", mfxName(t), ns);
  }
  {
    TubeStage t;
    t.prepare(sr, kBlock);
    t.setOn(true);
    t.setGain(0.8f);
    const double ns = nsPerSample([&] {
      for (long s = 0; s < N; s += kBlock) {
        for (int i = 0; i < kBlock; ++i) L[i] = R[i] = 0.3f * std::sin(0.03f * i);
        t.process(L.data(), R.data(), kBlock);
      }
    }, N);
    std::printf("  TubeStage (stereo, 4x) %.1f\n", ns);
    BpmDetector d;
    d.prepare(sr);
    const double nb = nsPerSample([&] {
      d.start(16.0f);
      for (long s = 0; s < N; s += kBlock) d.process(in.data(), kBlock);
    }, N);
    std::printf("  BpmDetector front end %.1f\n", nb);
  }
}

int main(int argc, char** argv) {
  const bool doBench = argc > 1 && std::strcmp(argv[1], "--bench") == 0;
  const bool onlyBench = argc > 1 && std::strcmp(argv[1], "--bench-only") == 0;
  g_rom.build(48000.0);
  std::printf("ROM generated: %d waves in %.3f s (48 kHz)\n", romCount(), g_rom.seconds);
  for (int t = 0; t < oscCount(); ++t)
    if (std::strcmp(oscName(t), "Analog Shape") == 0) g_firstV3 = t;
  const char* only = (argc > 2 && std::strcmp(argv[1], "--only") == 0) ? argv[2] : nullptr;
  if (only) {
    testTables();
    const std::string o = only;
    if (o == "bpm") testBpm();
    if (o == "tube") testTube();
    if (o == "rom") testRom();
    if (o == "fx") testFx();
    if (o == "alias") testAliasing();
    std::printf("\n%s: %d checks, %d failed\n", g_fail ? "[FAIL] test_dsp_v3" : "[PASS] test_dsp_v3", g_checks, g_fail);
    return g_fail ? 1 : 0;
  }
  if (!onlyBench) {
    std::printf("tables\n");        testTables();
    std::printf("osc extremes\n");  testOscExtremes();
    std::printf("aliasing\n");      testAliasing();
    std::printf("chords\n");        testChords();
    std::printf("unison\n");        testUnison();
    std::printf("drive / bpf+\n");  testDriveAndBpfPlus();
    std::printf("tube\n");          testTube();
    std::printf("bpm\n");           testBpm();
    std::printf("rom\n");           testRom();
    std::printf("fx\n");            testFx();
    std::printf("renders\n");       renders();
  }
  if (doBench || onlyBench) bench();
  std::printf("\n%s: %d checks, %d failed\n", g_fail ? "[FAIL] test_dsp_v3" : "[PASS] test_dsp_v3", g_checks, g_fail);
  return g_fail ? 1 : 0;
}
