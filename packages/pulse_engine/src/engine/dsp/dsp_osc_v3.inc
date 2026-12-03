// dsp_osc_v3.inc — v3 "model" oscillators (WAVE selector + EDIT 1 + EDIT 2).
// Included inside pe::dsp::osc_detail by dsp_osc.cpp (after dsp_osc_v21.inc).
//
// Anti-aliasing: the waveform models run at 2x the sample rate and read the
// band-limited mip-mapped tables of dsp_wavetable.h (set 0: sine, triangle,
// saw, square). A table's mip is chosen so its highest harmonic stays below
// ~1.4 fs (0.7 fs for products: ring mod); everything between 0.39 fs and
// 1.61 fs (incl. what folds back at the 2x rate) is removed by a 47-tap Kaiser
// halfband decimator (>= 85 dB stop band). Hard sync adds a delayed-BLEP
// correction for the reset steps.
//
//  model           WAVE                         EDIT 1                 EDIT 2
//  Analog Shape    Saw/Square/Triangle/Sine     shape (saw->square, PW, +oct+5th, PM overtones)  osc 2 pitch +-24 st (centre = off)
//  Dual Osc        20 (osc1 x osc2 incl. noise) balance (equal power)  osc 2 pitch +-24 st
//  Chord Saw/Soft  16 chord forms               voicing -3..+3         detune spread
//  Unison          {Saw,Square,Tri,Sine} x 3..6 detune                 stereo spread
//  Ring Duo        20                           ring depth             mod pitch +-24 st
//  Sync Duo        slave Saw/Pulse/Tri/Sine     slave shape            sync pitch 0..+4 oct
//  Cross Mod       20 (carrier x modulator)     through-zero FM depth  mod pitch +-24 st
//  Phase Mod       carrier Saw/Square/Tri/Sine  index                  harmonic 0.25..32
//  Shaper          Fold / Cheby                 depth                  osc 2 pitch +-24 st (centre = off)
//  Additive 3      osc 1 wave                   osc 2 harmonic         osc 3 harmonic
//  Comb Osc        Saw/Square/Tri/Sine/Noise    feedback               comb pitch 0..+4 oct
//  Formant Duo     -                            formant spacing        offset +-
//  Noise Color     -                            S&H hold (0 white .. 1 = note-rate S&H)  colour LP <- -> HP
//  ROM Synth       tonal ROM wave               start offset           tone tilt +-
//  ROM Comb        tonal ROM wave               feedback               comb pitch 0..+4 oct
//  ROM Shaper      tonal ROM wave               shape depth            character (asymmetry)
//  Drum ROM        drum ROM wave (one-shot)     tune +-24 st           start (>0.5) / reverse (<0.5)
//  Audio In Comb   -                            feedback               comb pitch 0..+4 oct

enum : int { V_SAW = 0, V_SQU = 1, V_TRI = 2, V_SIN = 3, V_NOISE = 4 };
constexpr int kV3Frame[4] = {3, 4, 1, 0};  // wt set-0 frame of saw, square, triangle, sine

constexpr const char* kW4[] = {"Saw", "Square", "Triangle", "Sine"};
constexpr const char* kW4p[] = {"Saw", "Pulse", "Triangle", "Sine"};
constexpr const char* kW5[] = {"Saw", "Square", "Triangle", "Sine", "Noise"};
constexpr const char* kW20[] = {
    "Saw+Saw", "Saw+Square", "Saw+Tri", "Saw+Sine", "Saw+Noise",
    "Square+Saw", "Square+Square", "Square+Tri", "Square+Sine", "Square+Noise",
    "Tri+Saw", "Tri+Square", "Tri+Tri", "Tri+Sine", "Tri+Noise",
    "Sine+Saw", "Sine+Square", "Sine+Tri", "Sine+Sine", "Sine+Noise"};
constexpr const char* kUni16[] = {
    "Saw x3", "Saw x4", "Saw x5", "Saw x6", "Square x3", "Square x4", "Square x5", "Square x6",
    "Tri x3", "Tri x4", "Tri x5", "Tri x6", "Sine x3", "Sine x4", "Sine x5", "Sine x6"};
constexpr const char* kShaperW[] = {"Fold", "Cheby"};

struct ChordDef {
  const char* name;
  int n;
  int iv[5];
};
constexpr ChordDef kChords[16] = {
    {"Maj", 3, {0, 4, 7, 0, 0}},     {"Min", 3, {0, 3, 7, 0, 0}},      {"7", 4, {0, 4, 7, 10, 0}},
    {"m7", 4, {0, 3, 7, 10, 0}},     {"Maj7", 4, {0, 4, 7, 11, 0}},    {"Sus4", 3, {0, 5, 7, 0, 0}},
    {"7sus4", 4, {0, 5, 7, 10, 0}},  {"Dim", 3, {0, 3, 6, 0, 0}},      {"m7b5", 4, {0, 3, 6, 10, 0}},
    {"Aug", 3, {0, 4, 8, 0, 0}},     {"6", 4, {0, 4, 7, 9, 0}},        {"m6", 4, {0, 3, 7, 9, 0}},
    {"9", 5, {0, 4, 7, 10, 14}},     {"add9", 4, {0, 4, 7, 14, 0}},    {"5th", 3, {0, 7, 12, 0, 0}},
    {"Octave", 3, {0, 12, 24, 0, 0}}};

constexpr float kHarm[25] = {0.25f, 0.5f, 0.75f, 1.0f, 1.5f, 2.0f, 2.5f, 3.0f, 3.5f, 4.0f, 5.0f, 6.0f, 7.0f,
                             8.0f, 9.0f, 10.0f, 11.0f, 12.0f, 13.0f, 14.0f, 16.0f, 20.0f, 24.0f, 28.0f, 32.0f};
inline float harmQ(float e) noexcept { return kHarm[clampi(static_cast<int>(e * 24.999f), 0, 24)]; }

// Per-model static description (introspection).
struct V3Info {
  int model;
  int waves;                 // -1 = drum ROM count, -2 = tonal ROM count
  const char* const* waveNames;
  const char* e1;
  int u1;
  const char* e2;
  int u2;
};

// ---- halfband decimator (dsp_halfband.h)
inline const hb::Coefs& hbCoefs() { return hb::coefs(); }
inline float hbDecim(detail::Halfband& h, float a, float b, const float* __restrict c) noexcept { return hb::decim(h, a, b, c); }
inline void hbFlush(detail::Halfband& h) noexcept { hb::flushState(h); }

// ---- band-limited table access (wt set 0)
inline const float* v3Tab(const OscState& s, int wave, int mip) noexcept {
  return s.wt + static_cast<size_t>(kV3Frame[wave] * wt::kMips + mip) * wt::kStride;
}
inline const float* v3TabF(const OscState& s, int frame, int mip) noexcept {
  return s.wt + static_cast<size_t>(frame * wt::kMips + mip) * wt::kStride;
}
inline float tl(const float* __restrict t, float ph) noexcept {  // ph in [0, 1]
  const float ip = ph * static_cast<float>(wt::kN);
  const int j0 = static_cast<int>(ip);
  const float fr = ip - static_cast<float>(j0);
  const int j = j0 & (wt::kN - 1);
  return t[j] + fr * (t[j + 1] - t[j]);
}
// Smallest mip whose top harmonic (512 >> m) * hz stays <= limit * sr.
inline int mipOf(float hz, float sr, float limit) noexcept {
  const float need = 512.0f * maxf(hz, 1.0f) / (limit * sr);
  if (need <= 1.0f) return 0;
  return clampi(static_cast<int>(std::ceil(fastLog2(need) - 1.0e-4f)), 0, wt::kMips - 1);
}
inline float wv(const OscState& s, int w, float ph, int mip) noexcept {
  return w == V_SIN ? sin2pi(ph) : tl(v3Tab(s, w, mip), ph);
}
inline float wrapP(float p) noexcept { return p - fastFloor(p); }
inline float smooth01(float x) noexcept {
  x = clampf(x, 0.0f, 1.0f);
  return x * x * (3.0f - 2.0f * x);
}
inline float semiR(float st) noexcept { return fastExp2(st * (1.0f / 12.0f)); }
// EDIT2 "osc 2 pitch" with a dead centre: ratio and level of osc 2.
inline void osc2Of(float e2, float& ratio, float& level) noexcept {
  const float d = e2 - 0.5f;
  ratio = semiR(d * 48.0f);
  level = smooth01(std::fabs(d) * 25.0f);  // fully in beyond +-0.04
}

// Shaped waveform (Analog Shape / Sync Duo slave). mips: base, 2x, 3x.
inline float shaped(const OscState& s, int w, float ph, float e, int m1, int m2, int m3) noexcept {
  switch (w) {
    case V_SAW: {  // saw -> square: saw(p) - a saw(p + 1/2)
      const float a = e;
      const float* t = v3Tab(s, V_SAW, m1);
      return (tl(t, ph) - a * tl(t, wrapP(ph + 0.5f))) / (1.0f + a * (1.0f - a));
    }
    case V_SQU: {  // pulse width 50 % -> 0 (silent) as difference of saws (DC free)
      const float pw = 0.5f * (1.0f - e);
      const float* t = v3Tab(s, V_SAW, m1);
      return 0.85f * (tl(t, ph) - tl(t, wrapP(ph + pw)));
    }
    case V_TRI: {  // triangle + octave + fifth
      const float b = tl(v3Tab(s, V_TRI, m1), ph);
      if (e <= 0.0f) return b;
      const float o = tl(v3Tab(s, V_TRI, m2), wrapP(2.0f * ph));
      const float f = tl(v3Tab(s, V_TRI, m3), wrapP(3.0f * ph));
      return (b + e * (0.6f * o + 0.45f * f)) / (1.0f + 0.55f * e);
    }
    default:  // sine with self phase modulation (overtones)
      return sin2pi(ph + 0.36f * e * sin2pi(ph));
  }
}

// Fractional comb on s.ks (4-point Hermite), damped feedback. Returns the
// comb output (input + feedback). v[0] = damping LP state.
inline float combTick(OscState& s, float x, float delay, float fb, float a, float& lp) noexcept {
  const int size = static_cast<int>(s.ks.size());
  float rp = static_cast<float>(s.ksW) - delay;
  if (rp < 0.0f) rp += static_cast<float>(size);
  const int i0 = static_cast<int>(rp);
  const float fr = rp - static_cast<float>(i0);
  auto at = [&](int k) {
    k = i0 + k;
    if (k < 0) k += size;
    if (k >= size) k -= size;
    return s.ks[static_cast<size_t>(k)];
  };
  const float d = hermite(at(-1), at(0), at(1), at(2), fr);
  lp = lp + (d - lp) * a;
  const float y = x + fb * lp;
  s.ks[static_cast<size_t>(s.ksW)] = clampf(y, -8.0f, 8.0f);
  if (++s.ksW >= size) s.ksW = 0;
  return y;
}

// ---- ROM helpers
inline const SampleView* romView(const OscState& s, int index) noexcept {
  if (!s.rom || index < 0 || index >= s.romN) return nullptr;
  const SampleView* v = s.rom + index;
  if (!v->data || v->frames < 4 || (v->channels != 1 && v->channels != 2)) return nullptr;
  return v;
}
inline float romAt(const OscState& s, int idx) noexcept {
  idx = clampi(idx, s.sStart, s.sEnd - 1);
  return s.sData[static_cast<size_t>(idx) * static_cast<size_t>(s.sCh)];
}
inline float romRead(const OscState& s, double pos) noexcept {
  const int i0 = static_cast<int>(std::floor(pos));
  const float fr = static_cast<float>(pos - i0);
  return hermite(romAt(s, i0 - 1), romAt(s, i0), romAt(s, i0 + 1), romAt(s, i0 + 2), fr);
}
// Load a ROM view into the sample fields; returns false (silent) if missing.
inline bool romLoad(OscState& s, const SampleView* v) noexcept {
  s.sData = nullptr;
  if (!v) return false;
  s.sData = v->data;
  s.sFrames = v->frames;
  s.sCh = v->channels;
  s.sRate = (v->sampleRate > 1000.0 && v->sampleRate < 1.0e6) ? v->sampleRate : 48000.0;
  int end = v->end;
  if (end <= 0 || end > s.sFrames) end = s.sFrames;
  const int start = clampi(v->start, 0, end - 1);
  if (end - start < 4) {
    s.sData = nullptr;
    return false;
  }
  s.sStart = start;
  s.sEnd = end;
  s.sLoop = (v->loopStart >= start && v->loopStart < end - 2) ? v->loopStart : -1;
  s.sRoot = clampi(v->rootNote, 0, 127);
  s.sGain = clampf(finiteOr(v->gain, 1.0f), 0.0f, 8.0f);
  return true;
}

// ----------------------------------------------------------------- init
void initV3(OscState& s, const OscDef& d, bool wasActive, bool wasStarted) noexcept {
  const int nw = oscWaveCount(s.type);
  s.wave = nw > 0 ? clampi(s.waveReq, 0, nw - 1) : 0;
  s.stereo = false;
  if (!wasActive) {
    s.hb[0].clear();
    s.hb[1].clear();
    for (float& v : s.v3) v = 0.0f;
  }
  for (int k = 0; k < 8; ++k) s.v3[k] = 0.0f;  // phases
  s.prevOut = 0.0f;
  switch (d.model) {
    case M_V3_UNISON:
      if (!wasStarted)
        for (int k = 0; k < 6; ++k) s.v3[k] = s.noise.uni();
      else
        for (int k = 0; k < 6; ++k) s.v3[k] = s.ph[k];  // keep free-running phases
      break;
    case M_V3_COMB:
    case M_V3_INCOMB:
    case M_V3_ROM:
      if (!wasActive) {
        std::fill(s.ks.begin(), s.ks.end(), 0.0f);
        s.ksW = 0;
      }
      break;
    default:
      break;
  }
  if (d.model >= M_V31_FIRST) {
    initV31(s, d);
    return;
  }
  if (d.model == M_V3_ROM || d.model == M_V3_DRUMROM) {
    const int idx = d.model == M_V3_DRUMROM ? s.wave : romDrumCount() + s.wave;
    if (!romLoad(s, romView(s, idx))) {
      if (d.model == M_V3_DRUMROM) s.active = false;
      return;
    }
    const float len = static_cast<float>(s.sEnd - s.sStart);
    if (d.model == M_V3_DRUMROM) {
      const float e2 = s.edit2;
      if (e2 >= 0.5f) {
        const float off = clampf((e2 - 0.5f) * 2.0f, 0.0f, 0.95f);
        s.dir = 1;
        s.pos = s.sStart + static_cast<double>(off * len);
        s.fade = off > 0.0f ? 0.0f : 1.0f;
      } else {
        const float off = clampf((0.5f - e2) * 2.0f, 0.0f, 0.95f);
        s.dir = -1;
        s.pos = static_cast<double>(s.sEnd - 1) - static_cast<double>(off * len);
        s.fade = 0.0f;
      }
      s.env[0] = 1.0f;
    } else {
      // ROM Synth start offset (edit 1, latched); never past the loop start
      float off = d.variant == 0 ? clampf(s.edit, 0.0f, 1.0f) * 0.5f * len : 0.0f;
      if (s.sLoop >= 0) off = minf(off, static_cast<float>(s.sLoop - s.sStart));
      s.dir = 1;
      s.pos = s.sStart + static_cast<double>(off);
      s.fade = off > 0.0f ? 0.0f : 1.0f;
    }
    s.fadeInc = 1.0f / maxf(0.002f * s.sr, 1.0f);
  }
}

// Drum ROM decay: DECAY < 1 adds an exponential fade (T60 = scale x length).
void decayV3(OscState& s) noexcept {
  if (kOsc[clampType(s.type)].model != M_V3_DRUMROM || !s.sData) return;
  const float lenS = static_cast<float>(s.sEnd - s.sStart) / static_cast<float>(s.sRate);
  s.envCoef[0] = s.decay < 0.999f ? t60(maxf(lenS * s.decay * 1.3f, 0.01f), s.sr) : 1.0f;
}

// ----------------------------------------------------------------- run
// Writes outL (and outR + s.stereo when the model is stereo).
void runV3(OscState& s, const OscDef& d, float* __restrict outL, float* __restrict outR, int n) noexcept {
  const float sr = s.sr;
  const float* hc = hbCoefs().c;
  const float f = s.freq;
  const float dt = minf(s.dt, 0.45f);
  const float dto = 0.5f * dt;  // 2x-rate phase increment
  float* v = s.v3;
  s.stereo = false;
  switch (d.model) {
    // -------------------------------------------------------------- Analog Shape
    case M_V3_ANALOG: {
      const int w = clampi(s.wave, 0, 3);
      // v: 0 ph1, 1 ph2, 8 r2, 9 g2 target, 10 g2, 11..14 mips, 15 pm limit
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          float r2, g2;
          osc2Of(e2, r2, g2);
          v[8] = r2;
          v[9] = g2;
          v[11] = static_cast<float>(mipOf(f, sr, 1.4f));
          v[12] = static_cast<float>(mipOf(2.0f * f, sr, 1.4f));
          v[13] = static_cast<float>(mipOf(3.0f * f, sr, 1.4f));
          v[14] = static_cast<float>(mipOf(f * r2, sr, 1.4f));
          v[15] = clampf((1.4f * sr / maxf(f, 1.0f) - 1.0f) * 0.25f, 0.0f, 1.0f);  // PM overtone limit
        }
        v[10] += (v[9] - v[10]) * 0.01f;
        const int m1 = static_cast<int>(v[11]), m2 = static_cast<int>(v[12]), m3 = static_cast<int>(v[13]);
        const int mb = static_cast<int>(v[14]);
        const float e = w == V_SIN ? e1 * v[15] : e1;
        const float d2 = minf(dto * v[8], 0.49f);
        const float g2 = v[10];
        float o[2];
        for (int k = 0; k < 2; ++k) {
          float y = shaped(s, w, v[0], e, m1, m2, m3);
          if (g2 > 1.0e-4f) {
            y += g2 * wv(s, w, v[1], mb);
            y *= 1.0f / (1.0f + 0.45f * g2);
          }
          o[k] = y;
          v[0] = wrapP(v[0] + dto);
          v[1] = wrapP(v[1] + d2);
        }
        outL[i] = 0.8f * hbDecim(s.hb[0], o[0], o[1], hc);
      }
      break;
    }
    // -------------------------------------------------------------- Dual Osc / Ring Duo / Cross Mod
    case M_V3_DUAL:
    case M_V3_RING:
    case M_V3_CROSS: {
      const int w1 = clampi(s.wave / 5, 0, 3), w2 = clampi(s.wave % 5, 0, 4);
      const float lim = d.model == M_V3_RING ? 0.7f : 1.4f;
      // v: 0 ph1, 1 ph2, 2 noise LP, 8 r2, 9 m1, 10 m2, 11 noise alpha, 12 max FM depth
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          const float r2 = semiR((e2 - 0.5f) * 48.0f);
          v[8] = r2;
          v[10] = static_cast<float>(mipOf(f * r2, sr, lim));
          v[11] = 1.0f - std::exp(-kTwoPi * minf(f * r2 * 6.0f, 0.9f * sr) / (2.0f * sr));
          if (d.model == M_V3_CROSS) {
            // through-zero FM: carrier instantaneous frequency f (1 + depth*4*m)
            const float dmax = maxf(0.0f, (0.7f * sr / maxf(f, 1.0f) - 1.0f) * 0.25f);
            v[12] = minf(1.0f, dmax);
            v[9] = static_cast<float>(mipOf(f * (1.0f + 4.0f * minf(e1, v[12])), sr, lim));
          } else {
            v[9] = static_cast<float>(mipOf(f, sr, lim));
          }
        }
        const int m1 = static_cast<int>(v[9]), m2 = static_cast<int>(v[10]);
        const float d2 = minf(dto * v[8], 0.49f);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          float b;
          if (w2 == V_NOISE) {
            v[2] += (s.noise.next() - v[2]) * v[11];
            b = 1.7f * v[2];
          } else {
            b = wv(s, w2, v[1], m2);
          }
          float y;
          if (d.model == M_V3_DUAL) {
            const float bal = e1;
            const float ga = sin2pi(0.25f * (1.0f - bal) + 0.0f) , gb = sin2pi(0.25f * bal);
            y = 0.85f * (ga * wv(s, w1, v[0], m1) + gb * b);
            v[0] = wrapP(v[0] + dto);
          } else if (d.model == M_V3_RING) {
            const float a = wv(s, w1, v[0], m1);
            y = a * ((1.0f - e1) + e1 * 1.3f * b);
            v[0] = wrapP(v[0] + dto);
          } else {
            const float depth = minf(e1, v[12]) * 4.0f;
            y = 0.85f * wv(s, w1, v[0], m1);
            v[0] = wrapP(v[0] + dto * (1.0f + depth * b));
          }
          o[k] = y;
          v[1] = wrapP(v[1] + d2);
        }
        outL[i] = hbDecim(s.hb[0], o[0], o[1], hc);
      }
      v[2] = flush(v[2]);
      break;
    }
    // -------------------------------------------------------------- Chord Saw / Chord Soft
    case M_V3_CHORD: {
      const ChordDef& c = kChords[clampi(s.wave, 0, 15)];
      const int frame = d.variant == 0 ? 3 : 2;  // saw / soft saw
      // v: 0..4 phases, 8..12 ratios, 13..17 mips, 18 voices, 19 gain
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          int iv[5] = {c.iv[0], c.iv[1], c.iv[2], c.iv[3], c.iv[4]};
          const int nv = clampi(c.n, 1, 5);
          const int inv = clampi(static_cast<int>(std::lround(e1 * 6.0f)) - 3, -3, 3);
          for (int r = 0; r < (inv > 0 ? inv : -inv); ++r) {
            // + : lowest note up an octave; - : highest note down an octave
            int sel = 0;
            for (int k = 1; k < nv; ++k)
              if (inv > 0 ? iv[k] < iv[sel] : iv[k] > iv[sel]) sel = k;
            iv[sel] += inv > 0 ? 12 : -12;
          }
          constexpr float kDet[5] = {0.0f, 1.0f, -1.0f, 0.62f, -0.62f};
          const float cents = 28.0f * e2 * e2;
          for (int k = 0; k < nv; ++k) {
            const float r = semiR(static_cast<float>(iv[k]) + kDet[k] * cents * 0.01f);
            v[8 + k] = r;
            v[13 + k] = static_cast<float>(mipOf(f * r, sr, 1.4f));
          }
          v[18] = static_cast<float>(nv);
          v[19] = 0.95f / std::sqrt(static_cast<float>(nv));
        }
        const int nv = static_cast<int>(v[18]);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          float y = 0.0f;
          for (int j = 0; j < nv; ++j) {
            y += tl(v3TabF(s, frame, static_cast<int>(v[13 + j])), v[j]);
            v[j] = wrapP(v[j] + minf(dto * v[8 + j], 0.49f));
          }
          o[k] = y * v[19];
        }
        outL[i] = hbDecim(s.hb[0], o[0], o[1], hc);
      }
      break;
    }
    // -------------------------------------------------------------- Unison
    case M_V3_UNISON: {
      const int w = clampi(s.wave / 4, 0, 3);
      const int nv = 3 + clampi(s.wave % 4, 0, 3);
      // v: 0..5 phases, 8..13 ratios, 14..19 gl, 20..25 gr, 26 mip, 27 stereo flag, 28 gain
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          const float spread = 0.03f + 0.55f * e1 * e1;  // semitones (outer voices)
          float maxR = 1.0f;
          const bool st = e2 > 0.002f;
          if (st && v[27] == 0.0f) s.hb[1] = s.hb[0];  // enter stereo: identical history
          v[27] = st ? 1.0f : 0.0f;
          for (int k = 0; k < nv; ++k) {
            const float pos = 2.0f * static_cast<float>(k) / static_cast<float>(nv - 1) - 1.0f;  // -1..1
            const float off = pos * (1.0f + 0.08f * sin2pi(0.37f * static_cast<float>(k)));
            const float r = semiR(off * spread);
            v[8 + k] = r;
            maxR = maxf(maxR, r);
            const float pan = (k & 1 ? -1.0f : 1.0f) * std::fabs(pos) * e2;  // alternate sides
            v[14 + k] = 1.41421356f * cos2pi(0.125f * (pan + 1.0f));
            v[20 + k] = 1.41421356f * sin2pi(0.125f * (pan + 1.0f));
          }
          v[26] = static_cast<float>(mipOf(f * maxR, sr, 1.4f));
          v[28] = 0.9f / std::sqrt(static_cast<float>(nv));
        }
        const int m = static_cast<int>(v[26]);
        const float g = v[28];
        if (v[27] == 0.0f) {
          float o[2];
          for (int k = 0; k < 2; ++k) {
            float y = 0.0f;
            for (int j = 0; j < nv; ++j) {
              y += wv(s, w, v[j], m);
              v[j] = wrapP(v[j] + minf(dto * v[8 + j], 0.49f));
            }
            o[k] = y * g;
          }
          outL[i] = hbDecim(s.hb[0], o[0], o[1], hc);
        } else {
          float l[2], r[2];
          for (int k = 0; k < 2; ++k) {
            float yl = 0.0f, yr = 0.0f;
            for (int j = 0; j < nv; ++j) {
              const float x = wv(s, w, v[j], m);
              yl += x * v[14 + j];
              yr += x * v[20 + j];
              v[j] = wrapP(v[j] + minf(dto * v[8 + j], 0.49f));
            }
            l[k] = yl * g;
            r[k] = yr * g;
          }
          outL[i] = hbDecim(s.hb[0], l[0], l[1], hc);
          outR[i] = hbDecim(s.hb[1], r[0], r[1], hc);
          s.stereo = true;
        }
      }
      if (!s.stereo) s.hb[1] = s.hb[0];
      for (int k = 0; k < 6; ++k) s.ph[k] = v[k];
      break;
    }
    // -------------------------------------------------------------- Sync Duo
    case M_V3_SYNC: {
      const int w = clampi(s.wave, 0, 3);
      // v: 0 master ph, 1 slave ph, 8 ratio, 9..11 mips
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[8] = fastExp2(4.0f * e2);
          const float fs = f * v[8];
          v[9] = static_cast<float>(mipOf(fs, sr, 1.4f));
          v[10] = static_cast<float>(mipOf(2.0f * fs, sr, 1.4f));
          v[11] = static_cast<float>(mipOf(3.0f * fs, sr, 1.4f));
          v[12] = clampf((1.4f * sr / maxf(fs, 1.0f) - 1.0f) * 0.25f, 0.0f, 1.0f);
        }
        const int m1 = static_cast<int>(v[9]), m2 = static_cast<int>(v[10]), m3 = static_cast<int>(v[11]);
        const float e = w == V_SIN ? e1 * v[12] : e1;
        const float sdt = minf(dto * v[8], 0.49f);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          v[0] += dto;
          v[1] += sdt;
          float cur;
          if (v[0] >= 1.0f) {
            v[0] -= 1.0f;
            const float x = minf(v[0] / maxf(dto, 1.0e-9f), 1.0f);  // 2x samples since the reset
            const float before = wrapP(v[1] - x * sdt);
            const float h = shaped(s, w, 0.0f, e, m1, m2, m3) - shaped(s, w, before, e, m1, m2, m3);
            v[1] = x * sdt;
            cur = shaped(s, w, v[1], e, m1, m2, m3);
            blepStep(s.prevOut, cur, h, x);
          } else {
            if (v[1] >= 1.0f) v[1] -= 1.0f;
            cur = shaped(s, w, v[1], e, m1, m2, m3);
          }
          o[k] = s.prevOut;
          s.prevOut = cur;
        }
        outL[i] = 0.8f * hbDecim(s.hb[0], o[0], o[1], hc);
      }
      break;
    }
    // -------------------------------------------------------------- Phase Mod
    case M_V3_PM: {
      const int w = clampi(s.wave, 0, 3);
      // v: 0 carrier ph, 1 mod ph, 8 ratio, 9 index limit, 10 mip
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          const float R = harmQ(e2);
          v[8] = R;
          const float fm = f * R;
          // index (cycles): peak inst. frequency f + 2 pi I fm <= ~0.65 fs
          v[9] = clampf((0.65f * sr - f) / (kTwoPi * maxf(fm, 1.0f)), 0.0f, 1.2f);
          const float I = minf(e1 * 1.2f * (0.75f + 0.25f * s.vel), v[9]);
          v[10] = static_cast<float>(mipOf(f + kTwoPi * I * fm, sr, 1.4f));
        }
        const float I = minf(e1 * 1.2f * (0.75f + 0.25f * s.vel), v[9]);
        const int m = static_cast<int>(v[10]);
        const float dm = minf(dto * v[8], 0.49f);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          o[k] = 0.85f * wv(s, w, wrapP(v[0] + I * sin2pi(v[1])), m);
          v[0] = wrapP(v[0] + dto);
          v[1] = wrapP(v[1] + dm);
        }
        outL[i] = hbDecim(s.hb[0], o[0], o[1], hc);
      }
      break;
    }
    // -------------------------------------------------------------- Shaper
    case M_V3_SHAPER: {
      const bool cheby = s.wave == 1;
      // v: 0 ph1, 1 ph2, 8 r2, 9 g2 target, 10 g2, 11 gmax / cheby limit, 16 dc x1, 17 dc y1
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          float r2, g2;
          osc2Of(e2, r2, g2);
          v[8] = r2;
          v[9] = g2;
          const float top = f * maxf(1.0f, g2 > 0.0f ? r2 : 1.0f);
          // fold: harmonics up to ~1.6 g; cheby: up to 5 (x top)
          v[11] = cheby ? clampf((1.3f * sr / maxf(top, 1.0f) - 1.0f) / 4.0f, 0.0f, 1.0f)
                        : maxf(1.0f, 1.3f * sr / (1.6f * maxf(top, 1.0f)));
        }
        v[10] += (v[9] - v[10]) * 0.01f;
        const float g2 = v[10];
        const float d2 = minf(dto * v[8], 0.49f);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          const float x = (sin2pi(v[0]) + g2 * sin2pi(v[1])) / (1.0f + g2);
          float y;
          if (!cheby) {
            const float g = minf(1.0f + 7.0f * e1 * (0.8f + 0.2f * s.vel), v[11]);
            y = sin2pi(0.25f * g * x);
          } else {
            const float x2 = x * x;
            const float t2 = 2.0f * x2 - 1.0f, t3 = (4.0f * x2 - 3.0f) * x;
            const float t4 = 8.0f * x2 * (x2 - 1.0f) + 1.0f, t5 = ((16.0f * x2 - 20.0f) * x2 + 5.0f) * x;
            const float a = e1 * 4.0f * v[11];
            const float w2 = clampf(a, 0.0f, 1.0f), w3 = clampf(a - 0.75f, 0.0f, 1.0f);
            const float w4 = clampf(a - 1.5f, 0.0f, 1.0f), w5 = clampf(a - 2.25f, 0.0f, 1.0f);
            y = (x + 0.7f * w2 * t2 + 0.6f * w3 * t3 + 0.5f * w4 * t4 + 0.45f * w5 * t5) /
                (1.0f + 0.7f * w2 + 0.6f * w3 + 0.5f * w4 + 0.45f * w5);
          }
          o[k] = 0.85f * y;
          v[0] = wrapP(v[0] + dto);
          v[1] = wrapP(v[1] + d2);
        }
        const float y = hbDecim(s.hb[0], o[0], o[1], hc);
        // DC blocker (even harmonics of a two-sine input)
        const float hp = y - v[16] + 0.9985f * v[17];
        v[16] = y;
        v[17] = flush(hp);
        outL[i] = hp;
      }
      break;
    }
    // -------------------------------------------------------------- Additive 3
    case M_V3_ADD: {
      const int w = clampi(s.wave, 0, 3);
      // v: 0 ph1, 1 ph2, 2 ph3, 8 R2, 9 R3, 10 mip, 11 g2, 12 g3
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[8] = harmQ(e1);
          v[9] = harmQ(e2);
          v[10] = static_cast<float>(mipOf(f, sr, 1.4f));
          // partials fade out between 0.38 and 0.44 fs
          v[11] = 0.75f * (1.0f - smooth01((f * v[8] / sr - 0.38f) / 0.06f));
          v[12] = 0.6f * (1.0f - smooth01((f * v[9] / sr - 0.38f) / 0.06f));
        }
        const int m = static_cast<int>(v[10]);
        const float d2 = minf(dto * v[8], 0.49f), d3 = minf(dto * v[9], 0.49f);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          o[k] = 0.6f * (wv(s, w, v[0], m) + v[11] * sin2pi(v[1]) + v[12] * sin2pi(v[2]));
          v[0] = wrapP(v[0] + dto);
          v[1] = wrapP(v[1] + d2);
          v[2] = wrapP(v[2] + d3);
        }
        outL[i] = hbDecim(s.hb[0], o[0], o[1], hc);
      }
      break;
    }
    // -------------------------------------------------------------- Comb Osc / Audio In Comb
    case M_V3_COMB:
    case M_V3_INCOMB: {
      const int w = clampi(s.wave, 0, 4);
      const float aD = lpAlpha(7500.0f, sr);
      const float maxD = static_cast<float>(s.ks.size()) - 4.0f;
      // v: 0 ph, 2 delay (smoothed), 3 loop LP, 8 mip, 9 target delay
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[8] = static_cast<float>(mipOf(f, sr, 1.4f));
          v[9] = clampf(sr / (f * fastExp2(4.0f * e2)), 2.0f, maxD);
          if (v[2] < 2.0f) v[2] = v[9];
        }
        v[2] += (v[9] - v[2]) * 0.004f;
        float src;
        if (d.model == M_V3_INCOMB) {
          src = s.inL ? 0.5f * (s.inL[i] + (s.inR ? s.inR[i] : s.inL[i])) : 0.0f;
        } else if (w == V_NOISE) {
          src = 0.5f * s.noise.next();
        } else {
          const int m = static_cast<int>(v[8]);
          const float a = wv(s, w, v[0], m);
          v[0] = wrapP(v[0] + dto);
          const float b = wv(s, w, v[0], m);
          v[0] = wrapP(v[0] + dto);
          src = 0.6f * hbDecim(s.hb[0], a, b, hc);
        }
        const float fb = 0.985f * e1;
        const float y = combTick(s, src, v[2], fb, aD, v[3]);
        outL[i] = 1.25f * fastTanh(0.8f * y * (1.0f - 0.8f * fb));  // soft limit at resonance
      }
      v[3] = flush(v[3]);
      break;
    }
    // -------------------------------------------------------------- Formant Duo
    case M_V3_FORMANT: {
      // v: 0 ph, 8 mip
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[8] = static_cast<float>(mipOf(f, sr, 1.4f));
          const float shift = fastExp2(1.3f * (e2 - 0.5f) * 2.0f);
          const float f1 = clampf(480.0f * shift, 80.0f, 0.4f * sr);
          const float f2 = clampf(f1 * (1.25f + 3.5f * e1), 120.0f, 0.45f * sr);
          s.f[0].set(f1, sr, 0.22f);
          s.f[1].set(f2, sr, 0.16f);
        }
        const int m = static_cast<int>(v[8]);
        const float a = tl(v3Tab(s, V_SAW, m), v[0]);
        v[0] = wrapP(v[0] + dto);
        const float b = tl(v3Tab(s, V_SAW, m), v[0]);
        v[0] = wrapP(v[0] + dto);
        const float src = hbDecim(s.hb[0], a, b, hc);
        s.f[0].tick(src);
        s.f[1].tick(src);
        outL[i] = 1.5f * (s.f[0].bp * s.f[0].k + 0.8f * s.f[1].bp * s.f[1].k) + 0.06f * src;
      }
      break;
    }
    // -------------------------------------------------------------- Noise Color
    case M_V3_NOISE: {
      // v: 0 S&H phase, 1 held value, 8 rate (cycles/sample), 9 mode (0 LP, 1 HP)
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[8] = minf(f * fastExp2(7.0f * (1.0f - e1)), sr) / sr;
          if (e2 < 0.5f) {
            v[9] = 0.0f;
            s.f[0].set(150.0f * fastExp2(e2 * 2.0f * 7.0f), sr, 0.9f);
          } else {
            v[9] = 1.0f;
            s.f[0].set(20.0f * fastExp2((e2 - 0.5f) * 2.0f * 9.2f), sr, 0.9f);
          }
        }
        v[0] += v[8];
        if (v[0] >= 1.0f) {
          v[0] -= fastFloor(v[0]);
          v[1] = s.noise.next();
        }
        s.f[0].tick(v[1]);
        // soft-limited (white-noise peaks through a resonant HP near Nyquist)
        outL[i] = 0.75f * fastTanh(0.8f * (v[9] == 0.0f ? s.f[0].lp : s.f[0].hp));
      }
      break;
    }
    // -------------------------------------------------------------- ROM Synth / Comb / Shaper
    case M_V3_ROM: {
      if (!s.sData) {
        std::fill(outL, outL + n, 0.0f);
        break;
      }
      const float aD = lpAlpha(7500.0f, sr);
      const float maxD = static_cast<float>(s.ks.size()) - 4.0f;
      const double end = s.sEnd;
      const double loopLen = s.sLoop >= 0 ? (end - s.sLoop) : 0.0;
      // v: 2 comb delay, 3 comb LP, 8 inc, 9 target delay, 10 tilt LP, 11 tilt, 12 prev x, 16/17 dc
      int i = 0;
      for (; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[8] = clampf(static_cast<float>((f / midiToHz(static_cast<float>(s.sRoot))) * (s.sRate / sr)), 1.0f / 64.0f, 16.0f);
          v[9] = clampf(sr / (f * fastExp2(4.0f * e2)), 2.0f, maxD);
          if (v[2] < 2.0f) v[2] = v[9];
        }
        if (s.pos >= end) {
          if (s.sLoop >= 0) {
            while (s.pos >= end) s.pos -= loopLen;
          } else {
            s.active = false;
            break;
          }
        }
        float env = s.fade;
        if (s.fade < 1.0f) s.fade = minf(1.0f, s.fade + s.fadeInc);
        if (s.sLoop < 0) {
          const double remain = (end - s.pos) / v[8];
          const float fl = maxf(0.0015f * sr, 1.0f);
          if (remain < fl) env *= static_cast<float>(remain) / fl;
        }
        const float x = romRead(s, s.pos) * s.sGain * env;
        s.pos += v[8];
        float y;
        if (d.variant == 0) {  // tone tilt around 1.2 kHz
          v[10] += (x - v[10]) * 0.145f * (48000.0f / sr);
          const float t = (e2 - 0.5f) * 2.0f;
          y = x + (t > 0.0f ? 1.2f * t : 0.95f * t) * (x - v[10]);
        } else if (d.variant == 1) {
          v[2] += (v[9] - v[2]) * 0.004f;
          const float fb = 0.985f * e1;
          y = 1.25f * fastTanh(0.8f * combTick(s, x, v[2], fb, aD, v[3]) * (1.0f - 0.8f * fb));
        } else {  // shaper at 2x (linear upsampling) -> halfband
          const float g = 1.0f + 6.0f * e1;
          const float bias = (e2 - 0.5f) * 0.35f;
          const float xm = 0.5f * (x + v[12]);
          const float a = sin2pi(0.25f * clampf(g * xm + bias, -3.0f, 3.0f)) - sin2pi(0.25f * bias);
          const float b = sin2pi(0.25f * clampf(g * x + bias, -3.0f, 3.0f)) - sin2pi(0.25f * bias);
          v[12] = x;
          const float z = 0.8f * hbDecim(s.hb[0], a, b, hc);
          const float hp = z - v[16] + 0.9985f * v[17];
          v[16] = z;
          v[17] = flush(hp);
          y = hp;
        }
        outL[i] = y;
      }
      for (; i < n; ++i) outL[i] = 0.0f;
      v[3] = flush(v[3]);
      v[10] = flush(v[10]);
      break;
    }
    // -------------------------------------------------------------- Drum ROM
    case M_V3_DRUMROM: {
      int i = 0;
      if (s.sData) {
        const double start = s.sStart, end = s.sEnd;
        const float g = s.sGain * s.vel;
        const float fl = maxf(0.0015f * sr, 1.0f);
        for (; i < n; ++i) {
          const float e1 = s.editS.next();
          if (--s.ctl <= 0) {
            s.ctl = 16;
            s.inc = clampf(static_cast<float>(s.ratio * semiR((e1 - 0.5f) * 48.0f) * (s.sRate / sr)), 1.0f / 64.0f, 16.0f);
          }
          if (s.dir > 0 ? s.pos >= end : s.pos < start) {
            s.active = false;
            break;
          }
          float env = s.fade * s.env[0];
          if (s.fade < 1.0f) s.fade = minf(1.0f, s.fade + s.fadeInc);
          s.env[0] *= s.envCoef[0];
          const double remain = s.dir > 0 ? (end - s.pos) / s.inc : (s.pos - start) / s.inc;
          if (remain < fl) env *= static_cast<float>(remain) / fl;
          outL[i] = romRead(s, s.pos) * g * env;
          s.pos += s.inc * s.dir;
        }
        if (s.env[0] < kSilent) s.active = false;
        s.env[0] = flush(s.env[0]);
      } else {
        s.active = false;
      }
      for (; i < n; ++i) outL[i] = 0.0f;
      break;
    }
    default:
      if (d.model >= M_V31_FIRST) runV31(s, d, outL, n);
      else std::fill(outL, outL + n, 0.0f);
      break;
  }
  hbFlush(s.hb[0]);
  if (s.stereo) hbFlush(s.hb[1]);
}
