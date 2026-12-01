// dsp_mfx_v3.inc — v3 FX slot types (appended to the MFX table). Included
// inside pe::dsp::mfx_detail by dsp_mfx.cpp. Same output model as the v2.1
// types: time-based types write wet*, whole-bus types write out*.
//
//  #  name            P1 (X)                                    P2 (Y)
// 28  Short Delay     time 1 .. 80 ms (free, cross-fed L<->R)  depth: feedback 0 .. 90 % + wet
// 29  Mod Delay       time 1/64 .. 1/1 (tempo) + slow LFO      depth: feedback 0 .. 85 % + LFO depth
// 30  L/R Delay       time 1/32 .. 1/2 (L), R = 1.5 x L        feedback 0 .. 90 %
// 31  Grain Shifter   grain 1/4, 1/8, 1/16, 1/32, 1/64 (each grain plays twice)  balance dry -> wet
// 32  Talk Mod        formant (vowel sweep a-e-i-o-u)          offset: formants -1 .. +1 octave
// 33  Pitch Shifter   pitch -2400 .. +2400 cent (+-20 cent snap to 0)  balance dry -> wet
// 34  Distortion      gain 0 .. +36 dB (asymmetric, tone-filtered)    output level
// 35  Ring Modulator  carrier 20 Hz .. 5 kHz                   balance dry -> wet
// 36  Compressor      sensitivity: threshold -6 .. -40 dB (4:1, auto makeup)  attack 0.1 .. 50 ms
// 37  EQ 2-Band       low shelf (150 Hz, 12 dB/oct) -15 .. +15 dB   high shelf (5 kHz) -15 .. +15 dB

constexpr float kModDiv[7] = {1.f / 64, 1.f / 32, 1.f / 16, 1.f / 8, 1.f / 4, 1.f / 2, 1.f};
constexpr float kLrDiv[5] = {1.f / 32, 1.f / 16, 1.f / 8, 1.f / 4, 1.f / 2};
constexpr float kGrainDiv[5] = {1.f / 4, 1.f / 8, 1.f / 16, 1.f / 32, 1.f / 64};

// Per-type parameter names / units (all 38 types).
struct FxParamInfo {
  const char* p1;
  int u1;
  const char* p2;
  int u2;
};
constexpr FxParamInfo kFxParams[] = {
    {"Time", UNIT_NOTE_DIV, "Feedback", UNIT_PERCENT},      // Delay
    {"Time", UNIT_NOTE_DIV, "Feedback", UNIT_PERCENT},      // Ping-Pong Delay
    {"Time", UNIT_TIME, "Feedback", UNIT_PERCENT},          // Tape Delay
    {"Decay", UNIT_TIME, "Level", UNIT_PERCENT},            // Reverb Hall
    {"Decay", UNIT_TIME, "Level", UNIT_PERCENT},            // Reverb Room
    {"Decay", UNIT_TIME, "Level", UNIT_PERCENT},            // Shimmer
    {"Cutoff", UNIT_FREQ, "Resonance", UNIT_NORM},          // LPF Sweep
    {"Cutoff", UNIT_FREQ, "Resonance", UNIT_NORM},          // HPF Sweep
    {"Center", UNIT_FREQ, "Resonance", UNIT_NORM},          // BPF Sweep
    {"Sample Rate", UNIT_FREQ, "Bit Depth", UNIT_NORM},     // Lo-Fi
    {"Speed", UNIT_FREQ, "Depth", UNIT_NORM},               // Chorus/Flanger
    {"Speed", UNIT_FREQ, "Depth", UNIT_NORM},               // Phaser
    {"Slice", UNIT_NOTE_DIV, "Mix", UNIT_PERCENT},          // Roll
    {"Pitch", UNIT_BIPOLAR, "Feedback", UNIT_PERCENT},      // Pitch Delay (+-12 st)
    {"Release", UNIT_PERCENT, "Depth", UNIT_PERCENT},       // Pump
    {"Grain Size", UNIT_TIME, "Mix", UNIT_PERCENT},         // Freeze
    {"Time", UNIT_NOTE_DIV, "Feedback", UNIT_PERCENT},      // Dotted Delay
    {"Spacing", UNIT_NOTE_DIV, "Feedback", UNIT_PERCENT},   // Multi-Tap Delay
    {"Chunk", UNIT_NOTE_DIV, "Feedback", UNIT_PERCENT},     // Reverse Delay
    {"Decay", UNIT_TIME, "Level", UNIT_PERCENT},            // Spring Reverb
    {"Gate Time", UNIT_TIME, "Level", UNIT_PERCENT},        // Gated Reverb
    {"Decay", UNIT_TIME, "Level", UNIT_PERCENT},            // Plate Reverb
    {"Stop Time", UNIT_TIME, "End Speed", UNIT_PERCENT},    // Tape Stop
    {"Brake Time", UNIT_TIME, "Scratch", UNIT_NORM},        // Vinyl Brake
    {"Cutoff", UNIT_FREQ, "Feedback", UNIT_PERCENT},        // Filter Delay
    {"Rate", UNIT_NOTE_DIV, "Gate Length", UNIT_PERCENT},   // Beat Slicer
    {"Rise Time", UNIT_NOTE_DIV, "Intensity", UNIT_NORM},   // Bit Rush
    {"Grain Size", UNIT_TIME, "Wet / Spread", UNIT_NORM},   // Granular Cloud
    // v3
    {"Time", UNIT_TIME, "Depth", UNIT_PERCENT},             // Short Delay
    {"Time", UNIT_NOTE_DIV, "Depth", UNIT_PERCENT},         // Mod Delay
    {"Time", UNIT_NOTE_DIV, "Feedback", UNIT_PERCENT},      // L/R Delay
    {"Speed", UNIT_NOTE_DIV, "Balance", UNIT_PERCENT},      // Grain Shifter
    {"Formant", UNIT_NORM, "Offset", UNIT_BIPOLAR},         // Talk Mod
    {"Pitch", UNIT_CENTS, "Balance", UNIT_PERCENT},         // Pitch Shifter
    {"Gain", UNIT_DB, "Level", UNIT_NORM},                  // Distortion
    {"Frequency", UNIT_FREQ, "Balance", UNIT_PERCENT},      // Ring Modulator
    {"Sensitivity", UNIT_NORM, "Attack", UNIT_TIME},        // Compressor
    {"Low Gain", UNIT_DB, "High Gain", UNIT_DB},            // EQ 2-Band
};

constexpr float kTalkF[5][3] = {
    {730.f, 1090.f, 2440.f}, {530.f, 1840.f, 2480.f}, {270.f, 2290.f, 3010.f},
    {570.f, 840.f, 2410.f}, {300.f, 870.f, 2240.f}};

inline float pitchCents(float x) noexcept {
  float c = (x - 0.5f) * 4800.0f;
  if (std::fabs(c) < 20.0f) c = 0.0f;
  return c;
}

// One sample of a v3 type. v3[c][..] per-channel, v3g[..] shared.
void processV3(MfxState& s, int T, float inL, float inR, float feedL, float feedR, float x, float y, float m,
               float& outL, float& outR, float& wetL, float& wetR) noexcept {
  const float sr = s.sr;
  (void)m;
  switch (T) {
    case X_SHORTDLY: {
      s.delayT.target = clampf((0.001f + 0.079f * x * x) * sr, 2.0f, static_cast<float>(s.dlSize - 8));
      const float d = s.delayT.next();
      const float dL = readLin(s.dl[0], s.dlSize, s.dlW, d);
      const float dR = readLin(s.dl[1], s.dlSize, s.dlW, d * 1.07f);
      const float fb = 0.9f * y;
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(clampf(feedL + fb * dR, -4.0f, 4.0f));
      s.dl[1][static_cast<size_t>(s.dlW)] = flush(clampf(feedR + fb * dL, -4.0f, 4.0f));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      const float wet = 0.35f + 0.5f * y;
      wetL = wet * dL;
      wetR = wet * dR;
      break;
    }
    case X_MODDLY: {
      const int idx = clampi(static_cast<int>(x * 6.999f), 0, 6);
      s.delayT.target = clampf(noteSeconds(s.bpm, kModDiv[idx]) * sr, 8.0f, static_cast<float>(s.dlSize) - 0.006f * sr - 8.0f);
      const float d = s.delayT.next();
      s.lfo += 0.45f / sr;
      if (s.lfo >= 1.0f) s.lfo -= 1.0f;
      const float wob = (0.0008f + 0.0035f * y) * sr;
      const float dL = readLin(s.dl[0], s.dlSize, s.dlW, d + wob * (1.0f + sin2pi(s.lfo)));
      const float dR = readLin(s.dl[1], s.dlSize, s.dlW, d + wob * (1.0f + cos2pi(s.lfo)));
      const float fb = 0.85f * y;
      const float a = lpAlpha(5500.0f, sr);
      s.v3[0][0] = flush(s.v3[0][0] + (dL - s.v3[0][0]) * a);
      s.v3[1][0] = flush(s.v3[1][0] + (dR - s.v3[1][0]) * a);
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(clampf(feedL + fb * s.v3[0][0], -4.0f, 4.0f));
      s.dl[1][static_cast<size_t>(s.dlW)] = flush(clampf(feedR + fb * s.v3[1][0], -4.0f, 4.0f));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      wetL = 0.6f * dL;
      wetR = 0.6f * dR;
      break;
    }
    case X_LRDLY: {
      const int idx = clampi(static_cast<int>(x * 4.999f), 0, 4);
      const float lim = static_cast<float>(s.dlSize - 8);
      s.delayT.target = clampf(noteSeconds(s.bpm, kLrDiv[idx]) * sr, 4.0f, lim);
      const float d = s.delayT.next();
      // R time = 1.5 x L, glides with L (same smoother output)
      const float dR = minf(1.5f * d, lim);
      const float oL = readLin(s.dl[0], s.dlSize, s.dlW, d);
      const float oR = readLin(s.dl[1], s.dlSize, s.dlW, dR);
      const float fb = 0.9f * y;
      const float a = lpAlpha(6000.0f, sr);
      s.v3[0][0] = flush(s.v3[0][0] + (oL - s.v3[0][0]) * a);
      s.v3[1][0] = flush(s.v3[1][0] + (oR - s.v3[1][0]) * a);
      s.dl[0][static_cast<size_t>(s.dlW)] = flush(clampf(feedL + fb * s.v3[0][0], -4.0f, 4.0f));
      s.dl[1][static_cast<size_t>(s.dlW)] = flush(clampf(feedR + fb * s.v3[1][0], -4.0f, 4.0f));
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      wetL = 0.7f * oL;
      wetR = 0.7f * oR;
      break;
    }
    case X_GRAIN: {
      // v3g: 0 t (samples into the current grain), 1 grain length, 2 grain start lag,
      //      3 repeat count
      s.dl[0][static_cast<size_t>(s.dlW)] = inL;
      s.dl[1][static_cast<size_t>(s.dlW)] = inR;
      if (++s.dlW >= s.dlSize) s.dlW = 0;
      float& t = s.v3g[0];
      float& L = s.v3g[1];
      if (L <= 0.0f || t >= L) {
        const int idx = clampi(static_cast<int>(x * 4.999f), 0, 4);
        const float newL = clampf(noteSeconds(s.bpm, kGrainDiv[idx]) * sr, 64.0f, 0.45f * static_cast<float>(s.dlSize));
        if (s.v3g[3] >= 1.0f || L <= 0.0f || newL != L) {
          s.v3g[3] = 0.0f;  // capture a new grain: the last L samples
          L = newL;
        } else {
          s.v3g[3] = 1.0f;  // play it once more
        }
        t = 0.0f;
      }
      // first playback = the grain delayed by L, the repeat = the same samples delayed by 2L
      const float lag = s.v3g[3] >= 1.0f ? 2.0f * L : L;
      const float rpL = readLin(s.dl[0], s.dlSize, s.dlW, lag);
      const float rpR = readLin(s.dl[1], s.dlSize, s.dlW, lag);
      // 3 ms raised-cosine edges
      const float edge = minf(0.003f * sr, 0.25f * L);
      const float wv = minf(1.0f, minf(t / edge, (L - t) / edge));
      const float w = wv * wv * (3.0f - 2.0f * wv);
      t += 1.0f;
      const float bal = y;
      outL = inL + bal * (w * rpL - inL);
      outR = inR + bal * (w * rpR - inR);
      break;
    }
    case X_TALK: {
      const float shift = fastExp2((y - 0.5f) * 2.0f);
      if (--s.ctl <= 0) {
        s.ctl = 16;
        const float pos = x * 3.999f;
        const int v0 = static_cast<int>(pos);
        const float fr = pos - static_cast<float>(v0);
        for (int k = 0; k < 3; ++k) {
          const float hz = clampf(lerp(kTalkF[v0][k], kTalkF[v0 + 1][k], fr) * shift, 60.0f, 0.45f * sr);
          for (int c = 0; c < 2; ++c) s.s[c][k].set(hz, sr, k == 0 ? 0.18f : 0.14f);
        }
      }
      const float in[2] = {inL, inR};
      float o[2];
      for (int c = 0; c < 2; ++c) {
        float acc = 0.0f;
        constexpr float g[3] = {1.0f, 0.75f, 0.45f};
        for (int k = 0; k < 3; ++k) {
          s.s[c][k].tick(in[c]);
          acc += g[k] * s.s[c][k].bp * s.s[c][k].k;
        }
        o[c] = 1.6f * acc + 0.08f * in[c];
      }
      outL = o[0];
      outR = o[1];
      break;
    }
    case X_PITCH: {
      const float ratio = fastExp2(pitchCents(x) * (1.0f / 1200.0f));
      float pl, pr;
      pitchShift(s, inL, inR, ratio, 0.05f, pl, pr);
      outL = inL + y * (pl - inL);
      outR = inR + y * (pr - inR);
      break;
    }
    case X_DIST: {
      const float G = fastExp2(x * 6.0f);  // 0 .. +36 dB
      const float lvl = 1.4f * y / (1.0f + 0.12f * x * 6.0f);
      const float a = lpAlpha(5200.0f + 4000.0f * (1.0f - x), sr);
      const float in[2] = {inL, inR};
      float o[2];
      for (int c = 0; c < 2; ++c) {
        float u = G * in[c] + 0.12f;                        // bias -> even harmonics
        u = fastTanh(u) - 0.11942f;                          // tanh(0.12)
        u = u > 0.0f ? u : 0.82f * fastTanh(1.25f * u);      // asymmetric negative half
        float& lp = s.v3[c][0];
        lp = flush(lp + (u - lp) * a);
        float& hx = s.v3[c][1];
        float& hy = s.v3[c][2];
        const float h = lp - hx + 0.9975f * hy;              // DC blocker
        hx = lp;
        hy = flush(h);
        o[c] = lvl * h;
      }
      outL = o[0];
      outR = o[1];
      break;
    }
    case X_RINGMOD: {
      const float hz = 20.0f * fastExp2(x * 7.966f);  // 20 Hz .. 5 kHz
      s.v3g[0] += hz / sr;
      if (s.v3g[0] >= 1.0f) s.v3g[0] -= 1.0f;
      const float c = sin2pi(s.v3g[0]);
      outL = inL + y * (inL * c - inL);
      outR = inR + y * (inR * c - inR);
      break;
    }
    case X_COMP: {
      // linked peak detector (attack from Y, release 120 ms), 4:1 above threshold
      float& env = s.v3g[0];
      if (--s.ctl <= 0) {
        s.ctl = 16;
        s.v3g[1] = 1.0f - tau(0.0001f + 0.05f * y * y, sr);  // attack coef
        s.v3g[2] = 1.0f - tau(0.12f, sr);                   // release coef
        s.v3g[3] = -6.0f - 34.0f * x;                        // threshold dB
      }
      const float pk = maxf(std::fabs(inL), std::fabs(inR));
      env += (pk - env) * (pk > env ? s.v3g[1] : s.v3g[2]);
      env = flush(env);
      const float lvl = 6.0206f * fastLog2(maxf(env, 1.0e-6f));  // dB
      const float over = maxf(0.0f, lvl - s.v3g[3]);
      const float gr = -over * 0.75f;                              // 4:1
      const float makeup = -0.5f * s.v3g[3] * 0.75f * 0.5f;       // partial auto makeup
      const float g = fastExp2((gr + makeup) * 0.166096f);         // dB -> lin
      outL = inL * g;
      outR = inR * g;
      break;
    }
    case X_EQ: {
      // 2nd-order (Simper SVF) shelves, Q 0.707: low 150 Hz, high 5 kHz
      if (--s.ctl <= 0) {
        s.ctl = 16;
        const float Al = fastExp2((x - 0.5f) * 30.0f * 0.0830482f);  // 10^(dB/40)
        const float Ah = fastExp2((y - 0.5f) * 30.0f * 0.0830482f);
        const float k = 1.41421356f;
        const float gl = tanPi(150.0f / sr) / std::sqrt(Al), gh = tanPi(minf(5000.0f / sr, 0.45f)) * std::sqrt(Ah);
        for (int c = 0; c < 2; ++c) {
          s.s[c][0].setG(gl, k);
          s.s[c][1].setG(gh, k);
        }
        s.v3g[0] = k * (Al - 1.0f);        // low m1
        s.v3g[1] = Al * Al - 1.0f;         // low m2
        s.v3g[2] = Ah * Ah;                // high m0
        s.v3g[3] = k * (1.0f - Ah) * Ah;   // high m1
        s.v3g[4] = 1.0f - Ah * Ah;         // high m2
      }
      const float in[2] = {inL, inR};
      float o[2];
      for (int c = 0; c < 2; ++c) {
        Svf& lo = s.s[c][0];
        Svf& hi = s.s[c][1];
        lo.tick(in[c]);
        const float u = in[c] + s.v3g[0] * lo.bp + s.v3g[1] * lo.lp;
        hi.tick(u);
        o[c] = s.v3g[2] * u + s.v3g[3] * hi.bp + s.v3g[4] * hi.lp;
      }
      outL = o[0];
      outR = o[1];
      break;
    }
    default:
      break;
  }
}
