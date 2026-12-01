// dsp_osc_v21.inc — oscillator / drum models added in v2.1 (included by
// dsp_osc.cpp inside namespace pe::dsp::osc_detail). All original designs.
//
// Shared techniques:
//  * modal models use quadrature "rotators" (x,y) -> (c x - s y, s x + c y) * r
//    (4 mults per mode, exact pitch, exponential decay r per sample);
//  * envelopes / filter states are denormal-flushed once per block;
//  * band-limiting: partials above 0.45 fs are dropped, oscillators are PolyBLEP
//    or mip-mapped wavetables, FM indices are capped by the pitch.

// ----------------------------------------------------------------- tables
struct DrumheadP {
  float baseHz, bend, bendTau;
  float ratio[5], amp[5], t60[5];
  float click, clickHz, clickT, drive, gain;
};
constexpr DrumheadP kDrumhead[] = {
    // Kick Acoustic: felt beater on a big resonant head (circular-membrane modes)
    {58.f, 0.55f, 0.030f, {1.0f, 1.59f, 2.14f, 2.30f, 2.65f}, {1.0f, 0.32f, 0.18f, 0.11f, 0.07f},
     {0.42f, 0.17f, 0.11f, 0.09f, 0.07f}, 0.55f, 2600.f, 0.006f, 1.5f, 0.95f},
    // Timbale: small tight head with a bright metallic shell ring
    {335.f, 0.06f, 0.012f, {1.0f, 1.59f, 2.14f, 2.92f, 4.10f}, {1.0f, 0.55f, 0.42f, 0.30f, 0.22f},
     {0.42f, 0.30f, 0.26f, 0.32f, 0.38f}, 0.6f, 7500.f, 0.004f, 1.0f, 0.7f},
};

struct ModalP {
  float baseHz;
  float ratio[6], amp[6], t60[6];
  float click, clickHz, gain;
};
constexpr ModalP kModal[] = {
    // Perc Metal: free metal bar / plate
    {520.f, {1.0f, 2.756f, 5.404f, 8.933f, 13.34f, 18.64f}, {1.0f, 0.7f, 0.5f, 0.35f, 0.25f, 0.15f},
     {1.10f, 0.80f, 0.60f, 0.45f, 0.35f, 0.25f}, 0.30f, 9000.f, 0.42f},
    // Perc Wood: hollow wood block
    {720.f, {1.0f, 2.58f, 4.23f, 6.10f, 0.0f, 0.0f}, {1.0f, 0.5f, 0.25f, 0.1f, 0.0f, 0.0f},
     {0.12f, 0.07f, 0.05f, 0.04f, 0.1f, 0.1f}, 0.70f, 5000.f, 0.75f},
    // Triangle Ding: thin steel rod, dense high partials, long ring
    {1150.f, {1.0f, 2.92f, 5.37f, 7.85f, 10.6f, 13.5f}, {0.6f, 1.0f, 0.8f, 0.6f, 0.5f, 0.4f},
     {2.2f, 2.0f, 1.8f, 1.6f, 1.4f, 1.2f}, 0.15f, 12000.f, 0.32f},
    // Agogo: conical bell
    {820.f, {1.0f, 2.31f, 3.71f, 5.43f, 0.0f, 0.0f}, {1.0f, 0.45f, 0.30f, 0.15f, 0.0f, 0.0f},
     {0.45f, 0.30f, 0.22f, 0.15f, 0.1f, 0.1f}, 0.40f, 8000.f, 0.6f},
};

// Wavetable sets (variant = set index into wt::tables()).
// Drawbar registrations (footages 16, 5 1/3, 8, 4, 2 2/3, 2, 1 3/5, 1 1/3, 1).
constexpr float kDrawReg[5][9] = {
    {8, 8, 8, 0, 0, 0, 0, 0, 0}, {8, 6, 8, 8, 0, 0, 0, 0, 0}, {6, 8, 8, 6, 0, 0, 0, 0, 4},
    {8, 8, 8, 8, 8, 8, 0, 0, 0}, {8, 8, 8, 8, 8, 8, 8, 8, 8}};
// harmonic multiple of theta (phase runs at f/2) for each drawbar
constexpr float kDrawMul[9] = {1, 3, 2, 4, 6, 8, 10, 12, 16};

// Mallet materials: wood (marimba-like bar), metal (vibraphone-like), glass (bell-like).
struct MalletMat {
  float ratio[4], amp[4], t60[4];
};
constexpr MalletMat kMallet[3] = {
    {{1.0f, 3.98f, 9.38f, 15.8f}, {1.0f, 0.45f, 0.18f, 0.08f}, {0.8f, 0.25f, 0.08f, 0.05f}},
    {{1.0f, 3.99f, 10.1f, 16.5f}, {1.0f, 0.35f, 0.25f, 0.10f}, {3.0f, 1.1f, 0.4f, 0.2f}},
    {{1.0f, 2.76f, 5.40f, 8.93f}, {1.0f, 0.55f, 0.35f, 0.22f}, {3.5f, 2.0f, 1.2f, 0.8f}},
};

// Vox formants: a e i o u  x  4 formants (Hz, amplitude), damping per formant.
constexpr float kVoxF[5][4] = {{800, 1150, 2800, 3500}, {400, 1700, 2600, 3500}, {300, 2200, 3000, 3700},
                                {450, 800, 2830, 3500},  {325, 700, 2530, 3500}};
constexpr float kVoxA[5][4] = {{1.0f, 0.50f, 0.25f, 0.10f}, {1.0f, 0.35f, 0.30f, 0.10f}, {1.0f, 0.25f, 0.30f, 0.12f},
                                {1.0f, 0.60f, 0.10f, 0.08f}, {1.0f, 0.30f, 0.08f, 0.05f}};
constexpr float kVoxK[4] = {0.13f, 0.10f, 0.08f, 0.07f};

// ----------------------------------------------------------------- helpers
// Rotator bank in s.m: base index b, count N:
//   x[b..b+N), y[b+N..), c[b+2N..), s[b+3N..), r[b+4N..)
inline void rotSet(OscState& s, int b, int N, int k, float hz, float r) noexcept {
  const float f = hz * s.invSr;
  const bool ok = f < 0.45f && hz > 0.0f;
  s.m[b + 2 * N + k] = ok ? cos2pi(f) : 1.0f;
  s.m[b + 3 * N + k] = ok ? sin2pi(f) : 0.0f;
  s.m[b + 4 * N + k] = ok ? r : 0.0f;
}
inline void rotExcite(OscState& s, int b, int N, int k, float amp) noexcept {
  s.m[b + k] = s.m[b + 4 * N + k] > 0.0f ? amp : 0.0f;  // sine starting at phase 0: y = amp sin
  s.m[b + N + k] = 0.0f;
}
// One sample of N rotators; returns sum of y.
template <int N>
inline float rotTick(float* m) noexcept {
  float sum = 0.0f;
  for (int k = 0; k < N; ++k) {
    const float x = m[k], y = m[N + k], c = m[2 * N + k], sn = m[3 * N + k], r = m[4 * N + k];
    const float xn = (c * x - sn * y) * r;
    const float yn = (sn * x + c * y) * r;
    m[k] = xn;
    m[N + k] = yn;
    sum += yn;
  }
  return sum;
}
template <int N>
inline float rotEnergy(const float* m) noexcept {
  float e = 0.0f;
  for (int k = 0; k < N; ++k) e += m[k] * m[k] + m[N + k] * m[N + k];
  return e;
}
template <int N>
inline void rotFlush(float* m) noexcept {
  for (int k = 0; k < 2 * N; ++k) m[k] = flush(m[k]);
}

inline float t60r(float seconds, float sr) noexcept { return t60(maxf(seconds, 1.0e-3f), sr); }

// ADAA (first order) tanh-like saturator based on fastTanh's rational form:
// f(x) = x/9 + 24x/(9x^2+27) for |x| <= 3, sign(x) beyond; F = its antiderivative.
inline float satF1(float x) noexcept {
  const float a = std::fabs(x);
  if (a >= 3.0f) return a - 3.0f + 2.34839f;  // continuous at 3: F(3) = 1/2 + 4/3 (ln 108 - ln 27)
  return x * x * (1.0f / 18.0f) + (4.0f / 3.0f) * 0.693147181f * fastLog2(9.0f * x * x + 27.0f) - 4.39445f;
}
inline float satAdaa(float x, float& x1, float& f1) noexcept {
  const float F = satF1(x);
  const float d = x - x1;
  float y;
  if (std::fabs(d) > 2.0e-3f) y = (F - f1) / d;
  else y = fastTanh(0.5f * (x + x1));
  x1 = x;
  f1 = F;
  return y;
}

// ----------------------------------------------------------------- noteOn
void decayV21(OscState& s) noexcept;

void initV21(OscState& s, const OscDef& d, float vel, float tone, float ratio, bool wasStarted) noexcept {
  const float sr = s.sr;
  for (float& v : s.m) v = 0.0f;
  switch (d.model) {
    case M_DRUMHEAD: {
      const DrumheadP& p = kDrumhead[d.variant];
      for (int k = 0; k < 5; ++k) {
        s.ph[k] = 0.0f;
        s.m[k] = p.amp[k] * (k == 0 ? 1.0f : (0.55f + 0.45f * vel) * (0.6f + 0.8f * tone));  // mode env
      }
      s.m[15] = 1.0f;                       // bend env
      s.m[16] = tau(p.bendTau, sr);
      s.m[17] = p.click * (0.5f + 0.5f * vel) * (0.6f + 0.8f * tone);  // click env
      s.m[18] = tau(p.clickT, sr);
      s.m[20] = lpAlpha(p.clickHz * (0.7f + 0.6f * tone), sr);
      s.m[21] = p.bend * (0.7f + 0.6f * vel);
      break;
    }
    case M_REVCLAP: {
      s.f[0].set(1250.0f * ratio * std::exp2(tone - 0.5f), sr, 0.8f);
      s.f[1].set(2600.0f * ratio * std::exp2(tone - 0.5f), sr, 1.1f);
      s.f[0].reset();
      s.f[1].reset();
      s.m[0] = 0.0f;   // samples since note on
      s.m[2] = 1.0f;   // exp curve value
      s.m[4] = 0.0f;   // release env
      s.m[5] = 0.0f;   // final clap burst env
      s.m[6] = 0.0f;   // phase: 0 swell, 1 release
      s.m[7] = tau(0.003f, sr);
      s.m[8] = tau(0.030f, sr);
      break;
    }
    case M_MODAL: {
      const ModalP& p = kModal[d.variant];
      const float base = p.baseHz * ratio * std::exp2((tone - 0.5f) * 0.5f);
      for (int k = 0; k < 6; ++k) {
        s.m[30 + k] = p.t60[k];
        rotSet(s, 0, 6, k, p.ratio[k] > 0.0f ? base * p.ratio[k] : 0.0f, 1.0f);
        const float bright = k == 0 ? 1.0f : (0.45f + 0.55f * vel) * (0.6f + 0.8f * tone);
        rotExcite(s, 0, 6, k, p.amp[k] * bright);
      }
      s.m[36] = p.click * (0.5f + 0.5f * vel);
      s.m[37] = 0.0f;
      s.m[38] = lpAlpha(p.clickHz, sr);
      s.m[39] = tau(0.0015f, sr);
      break;
    }
    case M_TAMB: {
      const float tr = ratio * std::exp2((tone - 0.5f) * 0.8f);
      s.f[0].set(5400.0f * tr, sr, 0.10f);
      s.f[1].set(7600.0f * tr, sr, 0.08f);
      s.f[2].set(10200.0f * tr, sr, 0.07f);
      for (auto& f : s.f) f.reset();
      s.m[0] = 1.0f;                  // burst env
      s.m[1] = tau(0.006f, sr);
      s.m[3] = 1.0f;                  // next burst index
      s.m[4] = 0.0f;                  // time (samples)
      s.m[5] = lpAlpha(3000.0f * tr, sr);
      s.env[0] = 1.0f;                // sizzle (T60 scaled by decay)
      s.envBase[0] = 0.32f;
      break;
    }
    case M_LASER: {
      s.ph[0] = 0.0f;
      s.z[0] = 0.0f;
      s.m[0] = 3500.0f * ratio * std::exp2((tone - 0.5f) * 1.5f);  // start Hz
      s.m[1] = 55.0f * ratio;                                       // end Hz
      s.m[2] = minf(1.0f, 0.2f + 0.9f * tone);                      // feedback (buzz)
      s.env[0] = 1.0f;
      s.envBase[0] = 0.55f;  // amp
      s.env[1] = 1.0f;
      s.envBase[1] = 0.22f;  // pitch sweep
      break;
    }
    case M_CRACKLE:
      s.f[0].set(2800.0f, sr, 0.9f);
      s.f[0].reset();
      break;
    case M_WAVETABLE:
      if (!wasStarted) s.ph[0] = 0.0f;
      break;
    case M_DRAWBAR:
      s.m[9] = 0.5f + 0.5f * vel;  // percussion env
      s.m[10] = t60(0.35f, sr);
      s.m[11] = 1.0f;              // key click env
      s.m[12] = 0.0f;
      s.m[13] = tau(0.0015f, sr);
      break;
    case M_GRAIN: {
      // 6 grains, staggered entries (negative window phase = waiting)
      for (int k = 0; k < 6; ++k) {
        float* g = s.m + 8 * k;
        g[4] = -static_cast<float>(k) / 6.0f;
        g[5] = 0.0f;  // spawn on first use
      }
      break;
    }
    case M_MALLET: {
      s.memoE = s.memoF = -1.0f;
      s.m[24] = 0.5f + 0.5f * vel;  // click env
      s.m[25] = 0.0f;
      s.m[26] = vel;
      break;
    }
    case M_STRING: {
      const float bright = clampf((1.0f - 0.6f * tone) * (0.55f + 0.45f * vel), 0.05f, 1.0f);
      s.z[1] = 0.2f + 0.75f * bright;  // loop LP coefficient
      const float pluck = 1.0f - tone;
      const int size = static_cast<int>(s.ks.size());
      {
        const float c = s.z[1];
        s.ksLen = clampf(s.sr / s.freq - (1.0f - c) / c, 2.0f, static_cast<float>(size) - 4.0f);
      }
      const int len = static_cast<int>(s.ksLen) + 2;
      for (int i = 0; i < size; ++i) s.ks[static_cast<size_t>(i)] = 0.0f;
      float lp = 0.0f, mean = 0.0f;
      const float a = 0.05f + 0.9f * bright * bright;
      for (int i = 0; i < len && i < size; ++i) {
        lp += (s.noise.next() - lp) * a;
        s.ks[static_cast<size_t>(i)] = lp;
        mean += lp;
      }
      mean /= static_cast<float>(len);
      for (int i = 0; i < len && i < size; ++i) s.ks[static_cast<size_t>(i)] = (s.ks[static_cast<size_t>(i)] - mean) * 1.2f * pluck;
      s.ksW = len % (size > 0 ? size : 1);
      s.z[0] = 0.0f;
      s.m[0] = 0.0f;  // bow env
      s.m[1] = 0.0f;  // bow noise LP
      s.m[2] = 0.0f;  // DC blocker x1
      s.m[3] = 0.0f;  // DC blocker y1
      s.f[0].set(280.0f, sr, 0.7f);
      s.f[1].set(1100.0f, sr, 0.9f);
      s.f[0].reset();
      s.f[1].reset();
      break;
    }
    case M_CHIPTRI:
      if (!wasStarted) {  // first note: start at the waveform's zero crossing; later notes keep the phase
        s.ph[0] = 0.25f;
        s.prevOut = -1.0f / 15.0f;
        s.lfsr = 1;
      }
      break;
    case M_ACID:
      s.ph[0] = 0.0f;
      s.z[0] = s.z[1] = 0.0f;
      break;
    case M_HOOVER:
    case M_REESE:
    case M_HARDLEAD:
      if (!wasStarted)
        for (int i = 0; i < 8; ++i) s.ph[i] = s.noise.uni();
      s.m[1] = 1.0f;  // pitch multiplier
      s.m[2] = 0.5f;  // PWM offset
      s.m[3] = s.m[4] = s.m[5] = 0.0f;
      s.m[6] = lpAlpha(minf(9000.0f, 0.4f * sr), sr);
      break;
    case M_VOX:
      s.memoE = -1.0f;
      for (auto& f : s.f) f.reset();
      s.m[20] = 0.0f;  // fourth formant SVF states (ic1, ic2)
      s.m[21] = 0.0f;
      s.m[31] = 1.0f;  // vibrato pitch multiplier
      break;
    case M_PIANO:
      s.memoF = -1.0f;
      s.m[100] = vel;
      s.m[101] = 1.0f;  // hammer thump env
      s.m[102] = 0.0f;
      s.m[103] = tone;
      break;
    case M_EPIANO:
      s.ph[0] = s.ph[1] = s.ph[2] = s.ph[3] = 0.0f;
      s.m[0] = 1.0f;  // body index env
      s.m[1] = 1.0f;  // tine index env
      s.m[2] = 1.0f;  // tine amp env
      s.m[3] = 1.0f;  // amp env
      s.m[8] = vel;
      break;
    case M_SUBBASS:
    case M_CHIPPULSE:
      break;
    case M_PLUCKBELL:
      s.ph[0] = s.ph[1] = s.ph[2] = 0.0f;
      s.m[0] = 1.0f;  // index env
      s.m[1] = 1.0f;  // partial env
      s.m[2] = 1.0f;  // amp env
      s.m[8] = vel;
      break;
    default:
      break;
  }
  decayV21(s);
}

// Pitch-dependent / decay-dependent coefficients.
void decayV21(OscState& s) noexcept {
  const OscDef& d = kOsc[clampType(s.type)];
  const float sr = s.sr;
  switch (d.model) {
    case M_DRUMHEAD: {
      const DrumheadP& p = kDrumhead[d.variant];
      for (int k = 0; k < 5; ++k) s.m[5 + k] = t60r(p.t60[k] * s.decay, sr);
      break;
    }
    case M_MODAL:
      // modes above Nyquist stay silent (their x/y were never excited)
      for (int k = 0; k < 6; ++k) s.m[24 + k] = t60r(s.m[30 + k] * s.decay, sr);
      break;
    case M_REVCLAP: {
      const float D = maxf(0.36f * s.decay * sr, 64.0f);
      s.m[1] = D;
      s.m[3] = std::exp(4.0f / D);  // swell multiplier per sample
      break;
    }
    default:
      break;
  }
}

// ----------------------------------------------------------------- process
void runDrumhead(OscState& s, const DrumheadP& p, float* __restrict out, int n) noexcept {
  const float base = p.baseHz * s.ratio;
  const float gain = p.gain * s.vel;
  const float norm = 1.0f / fastTanh(p.drive);
  float dts[5];
  for (int k = 0; k < 5; ++k) dts[k] = base * p.ratio[k] * s.invSr;
  const float bendAmt = s.m[21];
  for (int i = 0; i < n; ++i) {
    const float bend = 1.0f + bendAmt * s.m[15];
    s.m[15] *= s.m[16];
    float y = 0.0f;
    for (int k = 0; k < 5; ++k) {
      const float dk = minf(dts[k] * bend, 0.45f);
      const float on = dts[k] * bend < 0.45f ? 1.0f : 0.0f;
      y += on * s.m[k] * sin2pi(s.ph[k]);
      s.m[k] *= s.m[5 + k];
      s.ph[k] += dk;
      s.ph[k] -= s.ph[k] >= 1.0f ? 1.0f : 0.0f;
    }
    y = fastTanh(p.drive * y) * norm;
    // beater click: low-passed noise burst
    s.m[19] += (s.noise.next() - s.m[19]) * s.m[20];
    y += 1.5f * s.m[19] * s.m[17];
    s.m[17] *= s.m[18];
    out[i] = y * gain;
    ++s.t;
  }
  float sum = 0.0f;
  for (int k = 0; k < 5; ++k) {
    s.m[k] = flush(s.m[k]);
    sum += s.m[k];
  }
  s.m[15] = flush(s.m[15]);
  s.m[17] = flush(s.m[17]);
  s.m[19] = flush(s.m[19]);
  if (sum < kSilent && s.m[17] < kSilent) s.active = false;
}

void runRevClap(OscState& s, float* __restrict out, int n) noexcept {
  const float gain = 1.1f * s.vel;
  const float D = s.m[1];
  const float norm = 1.0f / (std::exp(4.0f) - 1.0f);
  for (int i = 0; i < n; ++i) {
    float env;
    if (s.m[6] == 0.0f) {
      s.m[2] *= s.m[3];
      env = (s.m[2] - 1.0f) * norm;
      s.m[0] += 1.0f;
      if (s.m[0] >= D) {
        s.m[6] = 1.0f;
        s.m[4] = minf(env, 1.0f);
        s.m[5] = 1.0f;  // the "clap" it swells into
      }
      env = minf(env, 1.0f);
    } else {
      s.m[4] *= s.m[7];
      s.m[5] *= s.m[8];
      env = s.m[4] + 0.7f * s.m[5];
    }
    const float nz = s.noise.next();
    s.f[0].tickNF(nz);
    s.f[1].tickNF(nz);
    out[i] = gain * (s.f[0].bp + 0.35f * s.f[1].bp) * env;
    ++s.t;
  }
  s.f[0].flushState();
  s.f[1].flushState();
  s.m[4] = flush(s.m[4]);
  s.m[5] = flush(s.m[5]);
  if (s.m[6] != 0.0f && s.m[4] < kSilent && s.m[5] < kSilent) s.active = false;
}

void runModal(OscState& s, const ModalP& p, float* __restrict out, int n) noexcept {
  const float gain = p.gain * s.vel;
  for (int i = 0; i < n; ++i) {
    float y = rotTick<6>(s.m);
    s.m[37] += (s.noise.next() - s.m[37]) * s.m[38];
    y += 2.0f * s.m[37] * s.m[36];
    s.m[36] *= s.m[39];
    out[i] = y * gain;
    ++s.t;
  }
  rotFlush<6>(s.m);
  s.m[36] = flush(s.m[36]);
  s.m[37] = flush(s.m[37]);
  if (rotEnergy<6>(s.m) < kSilent * kSilent && s.m[36] < kSilent) s.active = false;
}

void runTamb(OscState& s, float* __restrict out, int n) noexcept {
  const float gain = 1.6f * s.vel;
  constexpr float kBurstMs[3] = {0.0f, 0.013f, 0.029f};
  for (int i = 0; i < n; ++i) {
    const int next = static_cast<int>(s.m[3]);
    if (next < 3 && s.m[4] >= kBurstMs[next] * s.sr) {
      s.m[0] = next == 1 ? 0.6f : 0.4f;
      s.m[3] = static_cast<float>(next + 1);
    }
    s.m[4] += 1.0f;
    const float nz = s.noise.next();
    const float ex = nz * s.m[0];
    s.m[0] *= s.m[1];
    s.f[0].tickNF(ex);
    s.f[1].tickNF(ex);
    s.f[2].tickNF(ex);
    const float jingle = 6.0f * (s.f[0].k * s.f[0].bp + 0.8f * s.f[1].k * s.f[1].bp + 0.6f * s.f[2].k * s.f[2].bp);
    // sizzle: high-passed noise with the (decay-scaled) envelope
    s.m[6] += (nz - s.m[6]) * s.m[5];
    const float sizzle = (nz - s.m[6]) * s.env[0];
    s.env[0] *= s.envCoef[0];
    out[i] = fastTanh(gain * (0.9f * jingle + 0.22f * sizzle));  // bounded at extreme pitch/rate
    ++s.t;
  }
  for (auto& f : s.f) f.flushState();
  s.m[0] = flush(s.m[0]);
  s.m[6] = flush(s.m[6]);
  s.env[0] = flush(s.env[0]);
  if (static_cast<int>(s.m[3]) >= 3 && s.env[0] < kSilent && s.m[0] < kSilent && s.t > static_cast<int64_t>(0.05f * s.sr))
    s.active = false;
}

void runLaser(OscState& s, float* __restrict out, int n) noexcept {
  const float gain = 0.75f * s.vel;
  const float f0 = s.m[0], f1 = s.m[1];
  for (int i = 0; i < n; ++i) {
    const float hz = f1 + (f0 - f1) * s.env[1];
    s.env[1] *= s.envCoef[1];
    const float dt = minf(hz * s.invSr, 0.45f);
    const float fb = s.m[2] * minf(1.0f, 0.02f / maxf(dt, 1.0e-6f));
    const float v = sin2pi(s.ph[0] + 0.3f * fb * s.z[0]);
    s.z[0] = 0.5f * (s.z[0] + v);
    s.ph[0] += dt;
    s.ph[0] -= s.ph[0] >= 1.0f ? 1.0f : 0.0f;
    out[i] = gain * v * s.env[0];
    s.env[0] *= s.envCoef[0];
    ++s.t;
  }
  s.env[0] = flush(s.env[0]);
  s.env[1] = flush(s.env[1]);
  if (s.env[0] < kSilent) s.active = false;
}

void runCrackle(OscState& s, float* __restrict out, int n, float e) noexcept {
  const float density = (30.0f + 900.0f * e * e) * s.invSr;  // clicks per sample
  const float aRumble = lpAlpha(28.0f, s.sr);
  for (int i = 0; i < n; ++i) {
    const float u = s.noise.uni();
    if (u < density) s.m[0] = (s.noise.next() > 0.0f ? 1.0f : -1.0f) * (0.25f + 0.75f * s.noise.uni() * s.noise.uni());
    const float click = s.m[0];
    s.m[0] *= 0.55f;
    s.f[0].tickNF(click);
    const float w = s.noise.next();
    s.m[1] += (w - s.m[1]) * aRumble;
    out[i] = 0.9f * s.f[0].bp * s.f[0].k * 2.0f + 0.7f * click * 0.3f + (0.4f + 0.6f * e) * 1.2f * s.m[1] + 0.004f * w;
  }
  s.f[0].flushState();
  s.m[0] = flush(s.m[0]);
  s.m[1] = flush(s.m[1]);
}

// Wavetable: frame morph by edit, octave mip-maps crossfaded by pitch.
void runWavetable(OscState& s, int set, float* __restrict out, int n, const float* edits, float dt) noexcept {
  if (!s.wt) {
    for (int i = 0; i < n; ++i) out[i] = 0.0f;
    return;
  }
  using namespace wt;
  // mip: harmonics allowed ~0.42/dt; mip m holds 512 >> m harmonics
  const float x = fastLog2(maxf(dt * 512.0f / 0.42f, 1.0e-6f));
  const float xm = clampf(x, 0.0f, static_cast<float>(kMips - 1) - 0.001f);
  const int m0 = static_cast<int>(xm);
  const float mw = xm - static_cast<float>(m0);  // weight of the next (duller) mip
  const int m1 = m0 + 1 < kMips ? m0 + 1 : m0;
  const float* base = s.wt + static_cast<size_t>(set * kFrames * kMips) * kStride;
  for (int i = 0; i < n; ++i) {
    const float pos = edits[i] * (kFrames - 1.001f);
    const int f0 = static_cast<int>(pos);
    const float fw = pos - static_cast<float>(f0);
    const float* a0 = base + static_cast<size_t>(f0 * kMips + m0) * kStride;
    const float* a1 = base + static_cast<size_t>(f0 * kMips + m1) * kStride;
    const float* b0 = a0 + static_cast<size_t>(kMips) * kStride;
    const float* b1 = a1 + static_cast<size_t>(kMips) * kStride;
    const float ip = s.ph[0] * static_cast<float>(kN);
    const int j = static_cast<int>(ip) & (kN - 1);
    const float fr = ip - static_cast<float>(static_cast<int>(ip));
    const float va0 = a0[j] + fr * (a0[j + 1] - a0[j]);
    const float va1 = a1[j] + fr * (a1[j + 1] - a1[j]);
    const float vb0 = b0[j] + fr * (b0[j + 1] - b0[j]);
    const float vb1 = b1[j] + fr * (b1[j + 1] - b1[j]);
    const float va = va0 + mw * (va1 - va0), vb = vb0 + mw * (vb1 - vb0);
    out[i] = 0.75f * (va + fw * (vb - va));
    adv(s.ph[0], dt);
  }
}

void runDrawbar(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  // weights (memo on edit / pitch): -3 dB per drawbar step, 0 = off
  const float e0 = edits[0];
  if (e0 != s.memoE || s.freq != s.memoF) {
    s.memoE = e0;
    s.memoF = s.freq;
    const float pos = e0 * 3.999f;
    const int r0 = static_cast<int>(pos);
    const float fr = pos - static_cast<float>(r0);
    float sq = 0.0f;
    for (int k = 0; k < 9; ++k) {
      const float lv = lerp(kDrawReg[r0][k], kDrawReg[r0 + 1][k], fr);
      float w = lv > 0.05f ? fastExp2((lv - 8.0f) * 0.4983f) * minf(lv, 1.0f) : 0.0f;
      if (kDrawMul[k] * 0.5f * dt > 0.45f) w = 0.0f;  // band limit
      s.m[k] = w;
      sq += w * w;
    }
    s.m[14] = 0.5f / std::sqrt(maxf(sq, 0.05f));
  }
  const float hd = 0.5f * dt;
  const float percOk = 3.0f * dt < 0.45f ? 1.0f : 0.0f;
  const float g = s.m[14];
  for (int i = 0; i < n; ++i) {
    const float s1 = sin2pi(s.ph[0]), c1 = cos2pi(s.ph[0]);
    const float c2 = c1 * c1 - s1 * s1, s2 = 2.0f * s1 * c1;
    const float s3 = s2 * c1 + c2 * s1, c3 = c2 * c1 - s2 * s1;
    const float c4 = c2 * c2 - s2 * s2, s4 = 2.0f * s2 * c2;
    const float s6 = 2.0f * s3 * c3, c6 = c3 * c3 - s3 * s3;
    const float c8 = c4 * c4 - s4 * s4, s8 = 2.0f * s4 * c4;
    const float s10 = s8 * c2 + c8 * s2;
    const float s12 = 2.0f * s6 * c6;
    const float s16 = 2.0f * s8 * c8;
    float sum = s.m[0] * s1 + s.m[1] * s3 + s.m[2] * s2 + s.m[3] * s4 + s.m[4] * s6 + s.m[5] * s8 + s.m[6] * s10 +
                s.m[7] * s12 + s.m[8] * s16;
    sum *= g;
    sum += 0.35f * percOk * s.m[9] * s6;  // percussion (2 2/3')
    s.m[9] *= s.m[10];
    s.m[12] += (s.noise.next() - s.m[12]) * 0.3f;
    sum += 0.25f * s.m[12] * s.m[11];  // key click
    s.m[11] *= s.m[13];
    out[i] = fastTanh(1.3f * sum) * 0.85f;
    s.ph[0] += hd;
    s.ph[0] -= s.ph[0] >= 1.0f ? 1.0f : 0.0f;
  }
  s.m[9] = flush(s.m[9]);
  s.m[11] = flush(s.m[11]);
  s.m[12] = flush(s.m[12]);
}

void runGrain(OscState& s, float* __restrict out, int n, const float* edits) noexcept {
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    float sum = 0.0f;
    for (int k = 0; k < 6; ++k) {
      float* g = s.m + 8 * k;
      if (g[4] < 0.0f) {  // waiting to enter
        g[4] += 1.0f / (0.20f * s.sr);
        if (g[4] < 0.0f) continue;
        g[5] = 0.0f;
      }
      if (g[5] <= 0.0f || g[4] >= 1.0f) {  // spawn a new grain
        const float u = s.noise.uni(), v = s.noise.uni();
        float ratio = semis((s.noise.next()) * (0.08f + 0.25f * e));  // +- 8 .. 33 cents
        if (u < 0.45f * e) ratio *= 2.0f;
        else if (u < 0.65f * e) ratio *= 1.5f;
        else if (u > 1.0f - 0.12f * (1.0f - e)) ratio *= 0.5f;
        const float hz = s.freq * ratio;
        const float f = hz * s.invSr;
        const bool ok = f < 0.45f;
        g[0] = 0.0f;
        g[1] = 0.0f;
        g[2] = ok ? cos2pi(f) : 1.0f;
        g[3] = ok ? sin2pi(f) : 0.0f;
        const float dur = (0.26f - 0.19f * e) * (0.7f + 0.6f * v);
        g[5] = 1.0f / maxf(dur * s.sr, 16.0f);
        g[4] = 0.0f;
        g[6] = ok ? (0.7f + 0.3f * s.noise.uni()) : 0.0f;
        g[0] = g[6];  // start the rotator at amplitude g[6] (y = sin)
      }
      // rotator (unit amplitude preserved; window applied on output)
      const float x = g[0], y = g[1], c = g[2], sn = g[3];
      g[0] = c * x - sn * y;
      g[1] = sn * x + c * y;
      const float p = g[4];
      float w = 4.0f * p * (1.0f - p);
      w *= w;
      sum += w * g[1];
      g[4] += g[5];
    }
    out[i] = 0.42f * sum;
  }
}

void runMallet(OscState& s, float* __restrict out, int n, float e) noexcept {
  if (e != s.memoE || s.freq != s.memoF) {
    const bool first = s.memoE < 0.0f;
    s.memoE = e;
    s.memoF = s.freq;
    const float pos = e * 1.999f;
    const int a = static_cast<int>(pos);
    const float fr = pos - static_cast<float>(a);
    const float pitchScale = clampf(std::sqrt(261.6f / maxf(s.freq, 20.0f)), 0.3f, 2.0f);
    for (int k = 0; k < 4; ++k) {
      const float ratio = lerp(kMallet[a].ratio[k], kMallet[a + 1].ratio[k], fr);
      const float t60s = lerp(kMallet[a].t60[k], kMallet[a + 1].t60[k], fr) * pitchScale;
      rotSet(s, 0, 4, k, s.freq * ratio, t60r(t60s, s.sr));
      if (first) {
        const float amp = lerp(kMallet[a].amp[k], kMallet[a + 1].amp[k], fr);
        const float vel = s.m[26];
        rotExcite(s, 0, 4, k, amp * (k == 0 ? 1.0f : 0.35f + 0.65f * vel));
      }
    }
  }
  const float clickA = lpAlpha(4000.0f, s.sr), clickC = tau(0.0012f, s.sr);
  for (int i = 0; i < n; ++i) {
    float y = rotTick<4>(s.m);
    s.m[25] += (s.noise.next() - s.m[25]) * clickA;
    y += 0.8f * s.m[25] * s.m[24];
    s.m[24] *= clickC;
    out[i] = 0.6f * y;
  }
  rotFlush<4>(s.m);
  s.m[24] = flush(s.m[24]);
  s.m[25] = flush(s.m[25]);
}

void runString(OscState& s, float* __restrict out, int n, float e) noexcept {
  const int size = static_cast<int>(s.ks.size());
  if (size < 8) {
    for (int i = 0; i < n; ++i) out[i] = 0.0f;
    return;
  }
  const float c = s.z[1];
  const float bow = e;
  const float fb = 0.9975f - 0.004f * bow * (1.0f - e * 0.5f);
  const float bowTarget = s.gate ? bow : 0.0f;
  const float bowA = 1.0f - tau(s.gate ? 0.08f : 0.15f, s.sr);
  const float nA = lpAlpha(1800.0f, s.sr);
  const float bodyMix = 0.45f * bow;
  for (int i = 0; i < n; ++i) {
    s.m[0] += (bowTarget - s.m[0]) * bowA;
    s.m[1] += (s.noise.next() - s.m[1]) * nA;
    float rp = static_cast<float>(s.ksW) - s.ksLen;
    if (rp < 0.0f) rp += static_cast<float>(size);
    const int i0r = static_cast<int>(rp);
    const float fr = rp - static_cast<float>(i0r);
    const int i0 = i0r >= size ? i0r - size : i0r;  // rp may round up to exactly size
    const int i1 = (i0 + 1 >= size) ? 0 : i0 + 1;
    const float y = s.ks[static_cast<size_t>(i0)] + fr * (s.ks[static_cast<size_t>(i1)] - s.ks[static_cast<size_t>(i0)]);
    s.z[0] += (y - s.z[0]) * c;
    const float excite = 0.012f * s.m[0] * s.m[1];
    s.ks[static_cast<size_t>(s.ksW)] = fastTanh(s.z[0] * fb + excite);
    if (++s.ksW >= size) s.ksW = 0;
    s.f[0].tickNF(y);
    s.f[1].tickNF(y);
    float v = y + bodyMix * (s.f[0].bp + s.f[1].bp);
    // DC blocker
    const float dc = v - s.m[2] + 0.995f * s.m[3];
    s.m[2] = v;
    s.m[3] = dc;
    out[i] = 0.7f * dc;
  }
  s.z[0] = flush(s.z[0]);
  s.m[0] = flush(s.m[0]);
  s.m[1] = flush(s.m[1]);
  s.m[3] = flush(s.m[3]);
  s.f[0].flushState();
  s.f[1].flushState();
}

void runChipTri(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  const float steps = 32.0f;
  const float w = clampf((dt * steps - 0.5f) * 2.0f, 0.0f, 1.0f);  // high notes: blend to a plain triangle
  const float nRate = minf(s.freq * 16.0f * s.invSr, 1.0f);
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    const float p0 = s.ph[0];
    s.ph[0] += dt;
    if (s.ph[0] >= 1.0f) s.ph[0] -= 1.0f;
    const float p = s.ph[0];
    // 4-bit stepped triangle 15..0 0..15
    const float q = std::floor(p * steps);
    const float lvl = q < 16.0f ? 15.0f - q : q - 16.0f;
    float cur = lvl * (2.0f / 15.0f) - 1.0f;
    if (w < 1.0f) {
      const float q0 = std::floor(p0 * steps);
      if (q0 != q) {  // a step happened during this sample (delayed BLEP)
        const float l0 = q0 < 16.0f ? 15.0f - q0 : q0 - 16.0f;
        const float h = (lvl - l0) * (2.0f / 15.0f);
        float x = (p * steps - q) / maxf(dt * steps, 1.0e-6f);
        x = clampf(x, 0.0f, 1.0f);
        blepStep(s.prevOut, cur, h, x);
      }
    }
    const float tri = 1.0f - 4.0f * std::fabs(p - 0.5f);
    const float stepped = s.prevOut;
    s.prevOut = cur;
    float y = stepped + w * (tri - stepped);
    // pitch-tracked periodic LFSR noise ("short" mode), blended by edit
    s.z[0] += nRate;
    while (s.z[0] >= 1.0f) {
      s.z[0] -= 1.0f;
      uint32_t r = s.lfsr ? s.lfsr : 1u;
      const uint32_t bit = (r ^ (r >> 6)) & 1u;
      r = (r >> 1) | (bit << 14);
      s.lfsr = r;
      s.z[1] = (r & 1u) ? 0.6f : -0.6f;
    }
    out[i] = 0.8f * (y * (1.0f - 0.55f * e) + e * s.z[1] * 0.6f);
  }
}

void runAcid(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  const float accent = clampf((s.vel - 0.8f) * 5.0f, 0.0f, 1.0f);
  const float drive = 1.0f + 2.2f * accent;
  const float norm = 1.0f / fastTanh(0.9f * drive);
  const float hpA = lpAlpha(70.0f, s.sr);
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    const float saw = sawBlep(s.ph[0], dt);
    const float sq = pulseBlep(s.ph[0], dt, 0.5f);
    adv(s.ph[0], dt);
    float x = saw + e * (sq - saw);
    x = fastTanh(0.9f * drive * x) * norm;
    s.z[0] += (x - s.z[0]) * hpA;  // thin the very low end a little
    out[i] = 0.75f * (x - 0.6f * s.z[0]);
  }
  s.z[0] = flush(s.z[0]);
}

void runDetunedSaws(OscState& s, int model, float* __restrict out, int n, const float* edits, float dt) noexcept {
  // M_HOOVER: 3 PWM-saws + sub square, pitch dip at note on
  // M_REESE: 3 detuned saws + sub sine
  // M_HARDLEAD: 7-saw stack driven through an anti-aliased saturator
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    if (model == M_HOOVER && (s.t & 15) == 0) {
      const float t = static_cast<float>(minf(static_cast<float>(s.t), 1.0e6f)) * s.invSr;
      const float tau1 = 0.07f;
      const float shape = (t / tau1) * fastExp2((1.0f - t / tau1) * 1.442695f);
      const float dip = (1.0f + 5.0f * e) * shape;  // semitones down
      s.m[1] = fastExp2(-dip * (1.0f / 12.0f));
    }
    ++s.t;
    float y = 0.0f;
    switch (model) {
      case M_HOOVER: {
        const float d = 0.008f + 0.022f * e;  // octaves of detune (10 .. 36 cents)
        s.ph[7] += 0.6f * s.invSr;
        if (s.ph[7] >= 1.0f) s.ph[7] -= 1.0f;
        if ((s.t & 15) == 1) s.m[2] = 0.5f + 0.32f * sin2pi(s.ph[7]);
        const float pw = s.m[2];
        const float base = minf(dt * s.m[1], 0.2f);
        const float r[3] = {1.0f, 1.0f + 0.6931f * d, 1.0f - 0.6931f * d};
        for (int k = 0; k < 3; ++k) {
          const float dk = minf(base * r[k], 0.45f);
          float p2 = s.ph[k] + pw;
          p2 -= p2 >= 1.0f ? 1.0f : 0.0f;
          y += sawBlep(s.ph[k], dk) - sawBlep(p2, dk);
          adv(s.ph[k], dk);
        }
        const float ds = 0.5f * base;
        y = 0.28f * y + 0.35f * pulseBlep(s.ph[3], ds, 0.5f);
        adv(s.ph[3], ds);
        break;
      }
      case M_REESE: {
        const float d = 0.0003f + 0.024f * e * e;  // up to ~40 cents
        const float r[3] = {1.0f, 1.0f + 0.6931f * d, 1.0f - 0.6931f * d};
        for (int k = 0; k < 3; ++k) {
          const float dk = minf(dt * r[k], 0.45f);
          y += sawBlep(s.ph[k], dk);
          adv(s.ph[k], dk);
        }
        y = 0.33f * y + 0.35f * sin2pi(s.ph[3]);
        adv(s.ph[3], dt);
        break;
      }
      default: {  // M_HARDLEAD
        constexpr float kOff[7] = {-1.0f, -0.62f, -0.31f, 0.0f, 0.29f, 0.6f, 0.97f};
        for (int k = 0; k < 7; ++k) {
          const float dk = minf(dt * (1.0f + 0.0144f * kOff[k]), 0.45f);  // ~ +-25 cents
          y += (k == 3 ? 1.0f : 0.62f) * sawBlep(s.ph[k], dk);
          adv(s.ph[k], dk);
        }
        const float drive = 0.6f + 2.4f * e;
        y = satAdaa(drive * y * 0.22f, s.m[3], s.m[4]) / fastTanh(maxf(drive * 0.6f, 0.3f));
        s.m[5] += (y - s.m[5]) * s.m[6];  // tame the fizz
        y = 0.7f * s.m[5];
        break;
      }
    }
    out[i] = y;
  }
}

void runVox(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  const float e0 = edits[n - 1];
  if (e0 != s.memoE) {
    s.memoE = e0;
    const float pos = e0 * 3.999f;
    const int v = static_cast<int>(pos);
    const float fr = pos - static_cast<float>(v);
    for (int k = 0; k < 4; ++k) {
      const float hz = lerp(kVoxF[v][k], kVoxF[v + 1][k], fr);
      s.m[10 + k] = Svf::gFor(hz, s.sr);
      s.m[14 + k] = lerp(kVoxA[v][k], kVoxA[v + 1][k], fr);
    }
    for (int k = 0; k < 3; ++k) s.f[k].setG(s.m[10 + k], kVoxK[k]);
  }
  Svf f4;
  f4.setG(s.m[13], kVoxK[3]);
  f4.ic1 = s.m[20];
  f4.ic2 = s.m[21];
  for (int i = 0; i < n; ++i) {
    // vibrato fades in after ~0.3 s
    if ((s.t & 15) == 0) {
      const float t = minf(static_cast<float>(s.t), 1.0e6f) * s.invSr;
      const float depth = clampf((t - 0.25f) * 2.5f, 0.0f, 1.0f) * 0.22f;
      s.ph[2] += 16.0f * 5.3f * s.invSr;
      if (s.ph[2] >= 1.0f) s.ph[2] -= 1.0f;
      s.m[31] = fastExp2(depth * sin2pi(s.ph[2]) * (1.0f / 12.0f));
    }
    ++s.t;
    const float d = minf(dt * s.m[31], 0.45f);
    const float src = sawBlep(s.ph[0], d) + 0.03f * s.noise.next();
    adv(s.ph[0], d);
    s.f[0].tickNF(src);
    s.f[1].tickNF(src);
    s.f[2].tickNF(src);
    f4.tickNF(src);
    const float y = s.m[14] * kVoxK[0] * s.f[0].bp + s.m[15] * kVoxK[1] * s.f[1].bp + s.m[16] * kVoxK[2] * s.f[2].bp +
                    s.m[17] * kVoxK[3] * f4.bp;
    out[i] = 2.4f * y + 0.03f * src;
  }
  for (int k = 0; k < 3; ++k) s.f[k].flushState();
  f4.flushState();
  s.m[20] = f4.ic1;
  s.m[21] = f4.ic2;
}

// Piano-ish: inharmonic partial bank (rotators) struck by a velocity/hardness
// dependent hammer; partials 1-3 are doubled (slightly detuned, slower decay)
// for beating and the two-stage decay of real strings; hammer thump on top.
constexpr int kPianoN = 13;
void runPiano(OscState& s, float* __restrict out, int n) noexcept {
  if (s.freq != s.memoF) {
    const bool first = s.memoF < 0.0f;
    s.memoF = s.freq;
    const float f = s.freq;
    const float B = clampf(0.00012f * std::pow(f / 130.0f, 1.2f), 0.00002f, 0.004f);
    const float t601 = clampf(9.0f * std::pow(65.0f / maxf(f, 20.0f), 0.55f), 1.2f, 12.0f);
    const float vel = s.m[100], hard = s.m[103];
    const float bright = clampf(0.25f + 0.55f * vel + 0.35f * hard, 0.1f, 1.2f);
    for (int k = 0; k < kPianoN; ++k) {
      const int nn = k < 10 ? k + 1 : k - 9;  // 1..10, then doubles of 1..3
      const float hz = f * static_cast<float>(nn) * std::sqrt(1.0f + B * nn * nn) * (k < 10 ? 1.0f : 1.00025f);
      float t = t601 / (1.0f + 0.35f * static_cast<float>(nn - 1));
      if (k < 3) t *= 0.45f;          // prompt sound of the main partials
      if (k >= 10) t *= 1.6f;         // after-sound of the doubles
      rotSet(s, 0, kPianoN, k, hz, t60r(t, s.sr));
      if (first) {
        const float pos = std::fabs(sin2pi(0.5f * 0.12f * static_cast<float>(nn))) / 0.3681f;  // strike point ~1/8
        float a = pos / std::pow(static_cast<float>(nn), 1.45f - 0.8f * bright);
        if (k >= 10) a *= 0.45f;
        rotExcite(s, 0, kPianoN, k, a * (0.6f + 0.4f * vel));
      }
    }
  }
  const float thA = lpAlpha(900.0f, s.sr), thC = tau(0.004f, s.sr);
  for (int i = 0; i < n; ++i) {
    float y = rotTick<kPianoN>(s.m);
    s.m[102] += (s.noise.next() - s.m[102]) * thA;
    y += 0.5f * s.m[100] * s.m[102] * s.m[101];
    s.m[101] *= thC;
    out[i] = fastTanh(0.3f * y);  // gentle: only the loudest chords touch it
  }
  rotFlush<kPianoN>(s.m);
  s.m[101] = flush(s.m[101]);
  s.m[102] = flush(s.m[102]);
}

void runEPiano(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  const float vel = s.m[8];
  const float cBody = t60(1.3f, s.sr), cTine = t60(0.09f, s.sr), cTineA = t60(0.7f, s.sr);
  const float tAmp = clampf(5.0f * std::pow(110.0f / maxf(s.freq, 20.0f), 0.4f), 1.0f, 8.0f);
  const float cAmp = t60(tAmp, s.sr);
  const float imax1 = maxf(0.0f, 0.42f / maxf(dt, 1.0e-6f) - 1.0f);
  const bool tineOk = 14.0f * dt < 0.45f;
  const float d14 = minf(14.0f * dt, 0.45f);
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    const float i1 = minf((0.25f + (0.6f + 2.2f * vel * (0.4f + 0.6f * e)) * s.m[0]), imax1);
    const float i2 = tineOk ? (1.5f + 2.0f * e) * vel * s.m[1] : 0.0f;
    const float m1 = sin2pi(s.ph[1]);
    const float m2 = sin2pi(s.ph[3]);
    const float c1 = sin2pi(s.ph[0] + i1 * m1 * (1.0f / kTwoPi));
    const float c2 = sin2pi(s.ph[0] + i2 * m2 * (1.0f / kTwoPi));
    s.m[0] *= cBody;
    s.m[1] *= cTine;
    s.m[2] *= cTineA;
    const float y = (c1 + (0.25f + 0.25f * e) * c2 * s.m[2]) * s.m[3];
    s.m[3] *= cAmp;
    out[i] = 0.62f * fastTanh(y * (1.0f + 0.8f * vel)) / fastTanh(1.0f + 0.8f * vel);
    adv(s.ph[0], dt);
    adv(s.ph[1], dt);
    adv(s.ph[3], d14);
  }
  for (int k = 0; k < 4; ++k) s.m[k] = flush(s.m[k]);
}

void runSubBass(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  const float limit = clampf(1.0f - dt * 25.0f, 0.0f, 1.0f);  // less drive on high notes (aliasing)
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    const float drive = 1.0f + 4.0f * e * e * limit;
    const float v = sin2pi(s.ph[0]);
    const float h2 = 2.0f * dt < 0.45f ? sin2pi(2.0f * s.ph[0]) : 0.0f;
    const float x = v + 0.2f * e * limit * h2;
    out[i] = 0.85f * fastTanh(drive * x) / fastTanh(drive);
    adv(s.ph[0], dt);
  }
}

void runChipPulse(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  constexpr float kDuty[4] = {0.125f, 0.25f, 0.5f, 0.75f};
  for (int i = 0; i < n; ++i) {
    const int idx = clampi(static_cast<int>(edits[i] * 3.999f), 0, 3);
    out[i] = 0.6f * pulseBlep(s.ph[0], dt, kDuty[idx]);
    adv(s.ph[0], dt);
  }
}

void runPluckBell(OscState& s, float* __restrict out, int n, const float* edits, float dt) noexcept {
  const float vel = s.m[8];
  const float cI = t60(0.28f, s.sr), cP = t60(0.7f, s.sr);
  const float tAmp = clampf(1.8f * std::pow(220.0f / maxf(s.freq, 20.0f), 0.35f), 0.4f, 4.0f);
  const float cA = t60(tAmp, s.sr);
  const float d3 = minf(2.76f * dt, 0.45f);
  const bool pOk = 2.76f * dt < 0.45f;
  for (int i = 0; i < n; ++i) {
    const float e = edits[i];
    const float ratio = 2.0f + 1.5f * e;
    const float dm = minf(dt * ratio, 0.45f);
    const float imax = maxf(0.0f, 0.42f / maxf(dt, 1.0e-6f) - ratio) / ratio;
    const float index = minf(0.15f + 3.2f * vel * s.m[0], imax);
    const float m = sin2pi(s.ph[1]);
    const float c = sin2pi(s.ph[0] + index * m * (1.0f / kTwoPi));
    const float p = pOk ? 0.3f * sin2pi(s.ph[2]) * s.m[1] : 0.0f;
    out[i] = 0.7f * (c + p) * s.m[2];
    s.m[0] *= cI;
    s.m[1] *= cP;
    s.m[2] *= cA;
    adv(s.ph[0], dt);
    adv(s.ph[1], dm);
    adv(s.ph[2], d3);
  }
  for (int k = 0; k < 3; ++k) s.m[k] = flush(s.m[k]);
}

void runV21(OscState& s, const OscDef& d, float* __restrict out, int n) noexcept {
  const float dt = minf(s.dt, 0.45f);
  switch (d.model) {  // drums: edit only matters at note on
    case M_DRUMHEAD: runDrumhead(s, kDrumhead[d.variant], out, n); return;
    case M_REVCLAP: runRevClap(s, out, n); return;
    case M_MODAL: runModal(s, kModal[d.variant], out, n); return;
    case M_TAMB: runTamb(s, out, n); return;
    case M_LASER: runLaser(s, out, n); return;
    default: break;
  }
  // synth / noise models: smoothed edit per sample, in chunks of <= 64
  float edits[64];
  int done = 0;
  while (done < n) {
    const int len = (n - done) < 64 ? (n - done) : 64;
    for (int i = 0; i < len; ++i) edits[i] = s.editS.next();
    float* o = out + done;
    switch (d.model) {
      case M_CRACKLE: runCrackle(s, o, len, edits[0]); break;
      case M_WAVETABLE: runWavetable(s, d.variant, o, len, edits, dt); break;
      case M_DRAWBAR: runDrawbar(s, o, len, edits, dt); break;
      case M_GRAIN: runGrain(s, o, len, edits); break;
      case M_MALLET: runMallet(s, o, len, edits[0]); break;
      case M_STRING: runString(s, o, len, edits[0]); break;
      case M_CHIPPULSE: runChipPulse(s, o, len, edits, dt); break;
      case M_CHIPTRI: runChipTri(s, o, len, edits, dt); break;
      case M_ACID: runAcid(s, o, len, edits, dt); break;
      case M_HOOVER:
      case M_REESE:
      case M_HARDLEAD: runDetunedSaws(s, d.model, o, len, edits, dt); break;
      case M_VOX: runVox(s, o, len, edits, dt); break;
      case M_PIANO: runPiano(s, o, len); break;
      case M_EPIANO: runEPiano(s, o, len, edits, dt); break;
      case M_SUBBASS: runSubBass(s, o, len, edits, dt); break;
      case M_PLUCKBELL: runPluckBell(s, o, len, edits, dt); break;
      default:
        for (int i = 0; i < len; ++i) o[i] = 0.0f;
        break;
    }
    done += len;
  }
}
