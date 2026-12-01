// dsp_rom.cpp — "Pulse ROM": original procedural sample generator (v3).
//
// Every wave is rendered on demand from a recipe (rom_recipes.inc) with
// Pulsebox's own oscillator models, then post-processed:
//   source (1-2 drum models / a synth model, chord, strum, sweep, amp/filter env)
//   -> drive (tanh) -> bit crush -> LP / HP (12 dB) -> small room (Schroeder)
//   -> reverse / scratch (drums) -> 8 Hz DC high-pass -> tail trim + fades
//   -> sustain-loop search (tonal T_LOOP: loop length = whole periods of the
//      root, ~150 ms, crossfade-baked so the wrap is seamless)
//   -> normalisation: peak -1 dBFS, capped at a short-term (50 ms) RMS of
//      -10 dBFS (drums) / -12 dBFS (tonal) so categories sit at similar levels.
// Deterministic: fixed noise seeds per index; same bytes for the same index and
// sample rate (on one platform/libm; cross-platform differences are ulp-level).
#include "dsp_api.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>

namespace pe {
namespace dsp {
namespace rom_detail {

using namespace du;

constexpr uint32_t kRomVersion = 1;

#include "rom_recipes.inc"

struct Recipe {
  std::string name;
  int cat = 0;
  int kind = 0;  // 0 drum family+variant, 1 layer, 2 tonal-table entry
  int a = 0, b = 0;
};

struct Table {
  std::vector<Recipe> r;
  int drums = 0;
  uint32_t hash = 0;
};

inline void fnv(uint32_t& h, const void* p, size_t n) {
  const unsigned char* c = static_cast<const unsigned char*>(p);
  for (size_t i = 0; i < n; ++i) {
    h ^= c[i];
    h *= 16777619u;
  }
}

inline const Table& table() {
  static const Table t = [] {
    Table tb;
    // drums, grouped by category 0..11
    for (int cat = ROM_KICK; cat <= ROM_SCRATCH; ++cat) {
      int fi = 0;
      for (const Family& f : kFamilies) {
        if (f.cat == cat)
          for (int k = 0; k < 6 && f.vars[k] >= 0; ++k) {
            Recipe r;
            const Var& v = kVar[f.vars[k]];
            r.name = std::string(f.stem) + (v.suffix[0] ? " " : "") + v.suffix;
            r.cat = cat;
            r.kind = 0;
            r.a = fi;
            r.b = f.vars[k];
            tb.r.push_back(r);
          }
        ++fi;
      }
      int li = 0;
      for (const Layer& l : kLayers) {
        if (l.cat == cat) tb.r.push_back(Recipe{l.name, cat, 1, li, 0});
        ++li;
      }
      int ti = 0;
      for (const Tonal& t2 : kTonal) {
        if ((t2.flags & T_DRUM) && t2.cat == cat) tb.r.push_back(Recipe{t2.name, cat, 2, ti, 0});
        ++ti;
      }
    }
    tb.drums = static_cast<int>(tb.r.size());
    int ti = 0;
    for (const Tonal& t2 : kTonal) {
      if (!(t2.flags & T_DRUM)) tb.r.push_back(Recipe{t2.name, t2.cat, 2, ti, 0});
      ++ti;
    }
    uint32_t h = 2166136261u;
    fnv(h, &kRomVersion, sizeof(kRomVersion));
    for (const Var& v : kVar) {
      fnv(h, v.suffix, std::strlen(v.suffix));
      fnv(h, &v.pitch, sizeof(float) * 8);
      fnv(h, &v.bits, sizeof(v.bits));
    }
    for (const Family& f : kFamilies) {
      fnv(h, f.src, std::strlen(f.src));
      fnv(h, &f.cat, sizeof(f.cat));
      fnv(h, &f.len, sizeof(f.len));
      fnv(h, f.vars, sizeof(f.vars));
    }
    for (const Layer& l : kLayers) {
      fnv(h, l.a, std::strlen(l.a));
      fnv(h, l.b, std::strlen(l.b));
      fnv(h, &l.levelB, sizeof(float) * 4);
    }
    for (const Tonal& t2 : kTonal) {
      fnv(h, t2.src, std::strlen(t2.src));
      fnv(h, &t2.cat, sizeof(int));
      fnv(h, &t2.note, sizeof(int));
      fnv(h, &t2.edit, sizeof(float) * 2);
      fnv(h, &t2.wave, sizeof(int));
      fnv(h, &t2.attack, sizeof(float) * 6);
      fnv(h, &t2.flags, sizeof(int));
      fnv(h, t2.iv, sizeof(t2.iv));
    }
    for (const Recipe& r : tb.r) fnv(h, r.name.data(), r.name.size());
    tb.hash = h;
    return tb;
  }();
  return t;
}

inline int findType(const char* name) {
  const int n = oscCount();
  for (int i = 0; i < n; ++i)
    if (std::strcmp(oscName(i), name) == 0) return i;
  return -1;
}

inline bool isDrumCatOsc(int type) {
  const int c = oscCategory(type);
  return c <= 6 || c == kOscCatDrumRom;
}

// Renders `frames` of a model (drum: one-shot until silent; synth: held).
// amp env: attack (s) linear, then T60 decay (0 = sustain).
void renderModel(std::vector<float>& out, size_t offset, int type, float note, float ratio, float vel, float edit,
                 float edit2, int wave, float decayScale, float attack, float t60s, double sr, uint32_t seed,
                 float level, bool sweep) {
  if (type < 0) return;
  Oscillator osc;
  osc.prepare(sr);
  osc.setNoiseSeed(seed);
  osc.setDrumDecay(decayScale);
  osc.noteOn(type, midiToHz(note), ratio, vel, edit, nullptr, wave, edit2);
  osc.setDrumDecay(decayScale);
  const bool drum = isDrumCatOsc(type);
  const size_t total = out.size();
  float L[256], R[256];
  const float fsr = static_cast<float>(sr);
  const float atkN = maxf(attack * fsr, 1.0f);
  const float dec = t60s > 0.0f ? t60(t60s, fsr) : 1.0f;
  float env = 1.0f;
  size_t pos = offset, t = 0;
  while (pos < total) {
    const int n = static_cast<int>(std::min<size_t>(256, total - pos));
    if (sweep) osc.setEdit(static_cast<float>(pos) / static_cast<float>(total));
    osc.process(L, R, n);
    for (int i = 0; i < n; ++i, ++t) {
      float g = level;
      if (!drum) {
        const float a = attack > 0.0f ? minf(static_cast<float>(t) / atkN, 1.0f) : 1.0f;
        g *= a * env;
        env *= dec;
      }
      out[pos + static_cast<size_t>(i)] += g * 0.5f * (L[i] + R[i]);
    }
    pos += static_cast<size_t>(n);
    if ((drum && !osc.isActive()) || (!drum && env < 1.0e-5f)) break;
  }
}

void lowpass(std::vector<float>& x, float hz, double sr) {
  if (hz <= 0.0f) return;
  Svf f;
  f.set(hz, static_cast<float>(sr), 1.41421356f);
  for (float& v : x) v = f.tick(v);
}
void highpass(std::vector<float>& x, float hz, double sr) {
  if (hz <= 0.0f) return;
  Svf f;
  f.set(hz, static_cast<float>(sr), 1.41421356f);
  for (float& v : x) {
    f.tick(v);
    v = f.hp;
  }
}
void room(std::vector<float>& x, float amt, double sr) {
  if (amt <= 0.0f) return;
  constexpr float cms[4] = {23.1f, 27.7f, 31.3f, 36.1f};
  constexpr float ams[2] = {5.0f, 1.7f};
  std::vector<float> cb[4], ab[2];
  int cw[4] = {}, aw[2] = {};
  float lp[4] = {};
  for (int k = 0; k < 4; ++k) cb[k].assign(static_cast<size_t>(cms[k] * 0.001 * sr) + 1, 0.0f);
  for (int k = 0; k < 2; ++k) ab[k].assign(static_cast<size_t>(ams[k] * 0.001 * sr) + 1, 0.0f);
  const float damp = lpAlpha(4500.0f, static_cast<float>(sr));
  for (float& v : x) {
    float wet = 0.0f;
    for (int k = 0; k < 4; ++k) {
      std::vector<float>& b = cb[k];
      const float o = b[static_cast<size_t>(cw[k])];
      lp[k] += (o - lp[k]) * damp;
      b[static_cast<size_t>(cw[k])] = v + 0.72f * lp[k];
      if (++cw[k] >= static_cast<int>(b.size())) cw[k] = 0;
      wet += o;
    }
    wet *= 0.25f;
    for (int k = 0; k < 2; ++k) {
      std::vector<float>& b = ab[k];
      const float o = b[static_cast<size_t>(aw[k])];
      const float u = wet + 0.5f * o;
      b[static_cast<size_t>(aw[k])] = u;
      wet = o - 0.5f * u;
      if (++aw[k] >= static_cast<int>(b.size())) aw[k] = 0;
    }
    v = v + amt * 1.2f * wet;
  }
}
void driveFx(std::vector<float>& x, float d) {
  if (d <= 0.0f) return;
  const float g = 1.0f + 7.0f * d;
  const float norm = 1.0f / std::tanh(g * 0.7f);
  for (float& v : x) v = std::tanh(g * v) * norm * 0.7f;
}
void crush(std::vector<float>& x, int bits, double sr) {
  if (bits <= 0) return;
  const float q = std::ldexp(1.0f, bits - 1);
  const int hold = std::max(1, static_cast<int>(std::lround(sr / 22050.0)));
  float h = 0.0f;
  for (size_t i = 0; i < x.size(); ++i) {
    if (i % static_cast<size_t>(hold) == 0) h = std::round(x[i] * q) / q;
    x[i] = h;
  }
}

float peakOf(const std::vector<float>& x) {
  float p = 0.0f;
  for (float v : x) p = maxf(p, std::fabs(v));
  return p;
}
// max RMS over 50 ms windows (25 ms hop)
float shortRms(const std::vector<float>& x, double sr) {
  const size_t w = std::max<size_t>(16, static_cast<size_t>(0.05 * sr)), hop = w / 2;
  double best = 0.0;
  for (size_t a = 0; a < x.size(); a += hop) {
    const size_t e = std::min(x.size(), a + w);
    double s = 0.0;
    for (size_t i = a; i < e; ++i) s += static_cast<double>(x[i]) * x[i];
    best = std::max(best, s / static_cast<double>(w));
    if (e == x.size()) break;
  }
  return static_cast<float>(std::sqrt(best));
}

// Trim the silent tail (-60 dB re peak) and fade out.
void trimTail(std::vector<float>& x, double sr) {
  const float p = peakOf(x);
  if (p <= 0.0f) {
    x.resize(std::min<size_t>(x.size(), 64));
    return;
  }
  size_t last = 0;
  const float thr = 0.001f * p;
  for (size_t i = x.size(); i-- > 0;)
    if (std::fabs(x[i]) > thr) {
      last = i;
      break;
    }
  const size_t keep = std::min(x.size(), last + 1 + static_cast<size_t>(0.002 * sr));
  x.resize(std::max<size_t>(keep, 64));
  const size_t f = std::min(x.size() / 4, static_cast<size_t>(0.008 * sr));
  for (size_t i = 0; i < f; ++i) x[x.size() - 1 - i] *= static_cast<float>(i) / static_cast<float>(f);
}

struct Rendered {
  std::vector<float> x;
  int loopStart = -1;
  int root = 60;
};

float recipeLen(const Recipe& r) {
  switch (r.kind) {
    case 0: return kFamilies[r.a].len * maxf(1.0f, kVar[r.b].decay) + (kVar[r.b].room > 0 ? 0.5f : 0.0f);
    case 1: return kLayers[r.a].len + (kLayers[r.a].room > 0 ? 0.5f : 0.0f);
    default: {
      const Tonal& t = kTonal[r.a];
      float len = t.attack + t.len + (t.room > 0 ? 0.5f : 0.0f);
      if (t.flags & T_STRUM) len += 0.08f;
      return len;
    }
  }
}

Rendered renderRecipe(int index, double sr) {
  const Table& tb = table();
  const Recipe& r = tb.r[static_cast<size_t>(index)];
  Rendered out;
  const uint32_t seed = (static_cast<uint32_t>(index) + 1u) * 2654435761u ^ (kRomVersion * 0x9E3779B9u);
  const size_t frames = static_cast<size_t>(std::ceil(recipeLen(r) * sr)) + 16;
  std::vector<float>& x = out.x;
  x.assign(frames, 0.0f);
  bool drum = r.cat <= ROM_SCRATCH;
  float roomAmt = 0.0f;
  if (r.kind == 0) {
    const Family& f = kFamilies[r.a];
    const Var& v = kVar[r.b];
    renderModel(x, 0, findType(f.src), 60.0f, semis(v.pitch), v.vel, clampf(0.5f + v.edit, 0.0f, 1.0f), 0.5f, 0,
                clampf(v.decay, 0.25f, 4.0f), 0.0f, 0.0f, sr, seed, 1.0f, false);
    driveFx(x, v.drive);
    crush(x, v.bits, sr);
    lowpass(x, v.lp, sr);
    highpass(x, v.hp, sr);
    roomAmt = v.room;
  } else if (r.kind == 1) {
    const Layer& l = kLayers[r.a];
    renderModel(x, 0, findType(l.a), 60.0f, 1.0f, 1.0f, 0.5f, 0.5f, 0, 1.0f, 0.0f, 0.0f, sr, seed, 1.0f, false);
    renderModel(x, 0, findType(l.b), 60.0f, semis(l.pitchB), 1.0f, 0.5f, 0.5f, 0, 1.0f, 0.0f, 0.0f, sr, seed ^ 0x55AA55AAu,
                l.levelB, false);
    roomAmt = l.room;
  } else {
    const Tonal& t = kTonal[r.a];
    const int type = findType(t.src);
    const bool chord = (t.flags & T_CHORD) != 0;
    int nv = 1, iv[6] = {0, 0, 0, 0, 0, 0};
    if (chord) {
      nv = 0;
      for (int k = 0; k < 6 && t.iv[k] != X; ++k) iv[nv++] = t.iv[k];
    }
    const float lvl = 1.0f / std::sqrt(static_cast<float>(nv));
    const float t60s = (t.flags & T_ENV) ? t.decay : 0.0f;
    for (int k = 0; k < nv; ++k) {
      const size_t off = (t.flags & T_STRUM) ? static_cast<size_t>(0.013 * sr * k) : 0;
      renderModel(x, off, type, static_cast<float>(t.note + iv[k]), 1.0f, 0.85f, t.edit, t.edit2, t.wave, 1.0f, t.attack,
                  t60s, sr, seed + static_cast<uint32_t>(k) * 7919u, lvl, (t.flags & T_SWEEP) != 0);
    }
    // filter (static LP with an optional decaying bright attack)
    if (t.lp > 0.0f) {
      Svf f;
      const float fsr = static_cast<float>(sr);
      const float kDec = std::exp(-1.0f / (0.15f * fsr));
      float e = 1.0f;
      for (size_t i = 0; i < x.size(); ++i) {
        if ((i & 15) == 0) f.set(minf(t.lp * (1.0f + 2.5f * t.fenv * e), 0.45f * fsr), fsr, 1.2f);
        e *= kDec;
        x[i] = f.tick(x[i]);
      }
    }
    roomAmt = t.room;
    out.root = t.note;
    if (t.flags & T_SCRATCH) {
      // two "baby scratch" strokes over the rendered source
      std::vector<float> src = x;
      const float fsr = static_cast<float>(sr);
      const float stroke = 0.16f * fsr, T = 0.26f;
      const size_t n = static_cast<size_t>(4.0f * T * 0.5f * fsr);
      x.assign(n, 0.0f);
      for (size_t i = 0; i < n; ++i) {
        const float tt = static_cast<float>(i) / fsr;
        const float ph = tt / T;
        const float p = stroke * 0.5f * (1.0f - std::cos(kTwoPi * ph)) + 0.02f * fsr;
        const float vel = std::fabs(std::sin(kTwoPi * ph));
        const int i0 = static_cast<int>(p);
        const float fr = p - static_cast<float>(i0);
        auto at = [&](int k) { return src[static_cast<size_t>(clampi(k, 0, static_cast<int>(src.size()) - 1))]; };
        x[i] = hermite(at(i0 - 1), at(i0), at(i0 + 1), at(i0 + 2), fr) * std::sqrt(vel);
      }
    }
  }
  room(x, roomAmt, sr);
  const bool reversed = drum && r.kind == 2 && (kTonal[r.a].flags & T_REVERSE);
  if (reversed) {
    trimTail(x, sr);
    std::reverse(x.begin(), x.end());
    const size_t f = std::min(x.size() / 4, static_cast<size_t>(0.001 * sr) + 1);  // 1 ms end fade
    for (size_t i = 0; i < f; ++i) x[x.size() - 1 - i] *= static_cast<float>(i) / static_cast<float>(f);
  }
  highpass(x, 8.0f, sr);
  const Tonal* tt = r.kind == 2 ? &kTonal[r.a] : nullptr;
  const bool loop = tt && (tt->flags & T_LOOP);
  if (loop) {
    // loop = whole periods of the root (~150 ms) at the end, crossfade-baked
    const double P = sr / static_cast<double>(midiToHz(static_cast<float>(tt->note)));
    const int periods = std::max(1, static_cast<int>(std::ceil(0.15 * sr / P)));
    const int L = static_cast<int>(std::lround(periods * P));
    const int le = static_cast<int>(x.size());
    const int ls = le - L;
    const int Xf = std::min(static_cast<int>(0.45 * L), ls);
    for (int i = 0; i < Xf; ++i) {
      const float w = 0.5f - 0.5f * std::cos(kPi * static_cast<float>(i + 1) / static_cast<float>(Xf + 1));
      const size_t a = static_cast<size_t>(le - Xf + i), b = static_cast<size_t>(ls - Xf + i);
      x[a] = x[a] * (1.0f - w) + x[b] * w;
    }
    out.loopStart = ls;
  } else if (!reversed) {
    trimTail(x, sr);
  }
  // end fade (1 ms) for one-shots (after the DC filter, so the last sample is 0)
  if (!loop) {
    const size_t f = std::min(x.size() / 4, static_cast<size_t>(0.001 * sr) + 1);
    for (size_t i = 0; i < f; ++i) x[x.size() - 1 - i] *= static_cast<float>(i) / static_cast<float>(f);
  }
  // fade-in guard (0.3 ms) so no wave starts with a step
  const size_t fin = std::min(x.size(), static_cast<size_t>(0.0003 * sr) + 1);
  for (size_t i = 0; i < fin; ++i) x[i] *= static_cast<float>(i) / static_cast<float>(fin);
  // normalise: peak -1 dBFS, loudness cap
  const float pk = peakOf(x);
  if (pk > 0.0f) {
    const float rms = shortRms(x, sr);
    const float cap = drum ? 0.316f : 0.251f;  // -10 / -12 dBFS
    const float g = minf(0.891f / pk, rms > 0.0f ? cap / rms : 1e9f);
    for (float& v : x) v *= g;
  }
  return out;
}

}  // namespace rom_detail

int romCount() { return static_cast<int>(rom_detail::table().r.size()); }
int romDrumCount() { return rom_detail::table().drums; }
int romTonalCount() { return romCount() - romDrumCount(); }
const char* romName(int index) {
  const auto& t = rom_detail::table();
  return (index >= 0 && index < static_cast<int>(t.r.size())) ? t.r[static_cast<size_t>(index)].name.c_str() : "";
}
int romCategory(int index) {
  const auto& t = rom_detail::table();
  return (index >= 0 && index < static_cast<int>(t.r.size())) ? t.r[static_cast<size_t>(index)].cat : 0;
}
const char* romCategoryName(int category) {
  static const char* const kN[] = {"Kick", "Snare", "Rim", "Clap", "Hi-Hat", "Ride", "Crash", "Tom",
                                   "Percussion", "Synth Perc", "Reverse", "Scratch"};
  if (category >= 0 && category < 12) return kN[category];
  if (category == ROM_TONAL) return "Tonal";
  if (category == ROM_CHORD) return "Chord";
  return "";
}
int romMaxFrames(int index, double sampleRate) {
  using namespace rom_detail;
  if (index < 0 || index >= romCount() || !(sampleRate > 1000.0 && sampleRate < 1.0e6)) return 0;
  const Recipe& r = table().r[static_cast<size_t>(index)];
  float len = recipeLen(r);
  if (r.kind == 2 && (kTonal[r.a].flags & T_SCRATCH)) len = maxf(len, 0.6f);
  return static_cast<int>(std::ceil(len * sampleRate)) + 16;
}
int romRender(int index, float* out, int maxFrames, double sampleRate, RomWaveInfo* info) {
  using namespace rom_detail;
  if (info) *info = RomWaveInfo{};
  if (!out || maxFrames <= 0 || index < 0 || index >= romCount() || !(sampleRate > 1000.0 && sampleRate < 1.0e6)) return 0;
  Rendered w = renderRecipe(index, sampleRate);
  int n = static_cast<int>(w.x.size());
  int loop = w.loopStart;
  if (n > maxFrames) {  // truncated: short fade, no loop
    n = maxFrames;
    loop = -1;
    const int f = std::min(n / 4, static_cast<int>(0.005 * sampleRate));
    for (int i = 0; i < f; ++i) w.x[static_cast<size_t>(n - 1 - i)] *= static_cast<float>(i) / static_cast<float>(f);
  }
  std::memcpy(out, w.x.data(), sizeof(float) * static_cast<size_t>(n));
  if (info) {
    info->frames = n;
    info->channels = 1;
    info->loopStart = loop;
    info->rootNote = w.root;
  }
  return n;
}
uint32_t romRecipeHash() { return rom_detail::table().hash; }

}  // namespace dsp
}  // namespace pe
