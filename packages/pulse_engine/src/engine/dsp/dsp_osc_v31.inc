// dsp_osc_v31.inc — v3.1 oscillator models (bass / lead / kick designs for
// hard techno and urban styles). Included by dsp_osc.cpp inside
// pe::dsp::osc_detail after dsp_osc_v3.inc. All original designs.
//
// Every model runs at 2x the sample rate (band-limited table saws, sines) and
// is decimated with the v3 halfband filter, so the saturators / folders stay
// clean up to high notes.
//
//  model           EDIT 1                         EDIT 2
//  Zaag Bass       zaag (fold + asym. drive)      detune of the 2nd saw
//  Screech Lead    scream (drive + formant peak)  detune (3 saws)
//  808 Bass        drive                          pitch drop at the note start (0..+24 st)
//  FM Growl        growl (FM index + feedback)    formant (band-pass position)
//  Kick Zaag       zaag (saw-buzz tail)           tune +-24 st
//  Kick Hardstyle  distortion                     tail pitch +-24 st

// Shared state layout in s.v3 (indices 0..7 are cleared by initV3 at note on):
//  0 ph1, 1 ph2, 2 ph3, 3 ph sub, 4 dc x1, 5 dc y1, 6 fb, 7 click env
//  16.. model controls (computed every 16 samples)

inline float v31Dc(float* v, float y) noexcept {  // DC blocker (~10 Hz)
  const float hp = y - v[4] + 0.9987f * v[5];
  v[4] = y;
  v[5] = flush(hp);
  return hp;
}

// Note-on part of the v3.1 models (called from initV3).
void initV31(OscState& s, const OscDef& d) noexcept {
  float* v = s.v3;
  const float sr = s.sr;
  s.f[0].reset();
  s.f[1].reset();
  switch (d.model) {
    case M_V31_KICK: {
      // v: 16 amp env, 17 pitch env, 20 base Hz, 21 start mult, 22 click env
      v[16] = 1.0f;
      v[17] = 1.0f;
      v[7] = 1.0f;
      s.envBase[0] = d.variant == 0 ? 0.55f : 0.75f;  // amp T60 (scaled by DECAY)
      s.envCoef[0] = t60(s.envBase[0] * s.decay, sr);
      s.envCoef[1] = tau(d.variant == 0 ? 0.028f : 0.022f, sr);  // pitch sweep
      s.envCoef[2] = tau(0.0016f, sr);                            // click
      s.hold = static_cast<int64_t>((d.variant == 0 ? 0.03f : 0.05f) * sr);
      s.f[0].set(3500.0f, sr, 1.2f);  // click band
      break;
    }
    case M_V31_808:
      v[17] = 1.0f;  // pitch-drop env
      s.envCoef[1] = tau(0.055f, sr);
      v[7] = 1.0f;
      s.envCoef[2] = tau(0.004f, sr);
      break;
    default:
      break;
  }
}

void decayV31(OscState& s) noexcept {
  if (kOsc[clampType(s.type)].model != M_V31_KICK) return;
  s.envCoef[0] = t60(maxf(s.envBase[0], 0.05f) * s.decay, s.sr);
}

void runV31(OscState& s, const OscDef& d, float* __restrict outL, int n) noexcept {
  const float sr = s.sr;
  const float* hc = hbCoefs().c;
  const float f = s.freq;
  const float dto = 0.5f * minf(s.dt, 0.45f);
  float* v = s.v3;
  switch (d.model) {
    // ------------------------------------------------------------ Zaag Bass
    case M_V31_ZAAG: {
      // v: 16 det ratio, 17 mip1, 18 mip2, 19 fold gain limit
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          const float det = 0.0015f + 0.035f * e2 * e2;
          v[16] = 1.0f + det;
          v[17] = static_cast<float>(mipOf(f, sr, 1.4f));
          v[18] = static_cast<float>(mipOf(f * v[16], sr, 1.4f));
          v[19] = maxf(1.0f, 1.3f * sr / (2.5f * maxf(f, 1.0f)));
        }
        const int m1 = static_cast<int>(v[17]), m2 = static_cast<int>(v[18]);
        const float g = minf(1.0f + 9.0f * e1 * (0.75f + 0.25f * s.vel), v[19]);
        const float asym = 0.35f * e1;
        const float d2 = minf(dto * v[16], 0.49f);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          const float saw = 0.5f * (tl(v3Tab(s, V_SAW, m1), v[0]) + tl(v3Tab(s, V_SAW, m2), v[1]));
          const float sub = sin2pi(v[3]);
          const float x = 0.7f * saw + 0.45f * sub;
          const float fold = sin2pi(0.25f * g * x);
          const float drv = fastTanh(2.0f * g * x + asym) - fastTanh(asym);
          o[k] = 0.55f * fold + 0.45f * drv;
          v[0] = wrapP(v[0] + dto);
          v[1] = wrapP(v[1] + d2);
          v[3] = wrapP(v[3] + 0.5f * dto);
        }
        outL[i] = 0.8f * v31Dc(v, hbDecim(s.hb[0], o[0], o[1], hc));
      }
      break;
    }
    // ------------------------------------------------------------ Screech Lead
    case M_V31_SCREECH: {
      // v: 16 det, 17 mip, 18 drive, 19 peak Hz
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          v[16] = 0.001f + 0.022f * e2;
          v[17] = static_cast<float>(mipOf(f * (1.0f + v[16]), sr, 1.4f));
          v[18] = 1.5f + 14.0f * e1 * e1;
          v[19] = minf(f * (2.0f + 9.0f * e1), 0.2f * sr);
          s.f[0].set(v[19], sr, 0.18f);
        }
        const int m = static_cast<int>(v[17]);
        const float* t = v3Tab(s, V_SAW, m);
        const float r[3] = {1.0f, 1.0f + v[16], 1.0f - 0.93f * v[16]};
        float o[2];
        for (int k = 0; k < 2; ++k) {
          const float x = (tl(t, v[0]) + 0.8f * tl(t, v[1]) + 0.8f * tl(t, v[2])) * (1.0f / 2.6f);
          o[k] = fastTanh(v[18] * x);
          for (int j = 0; j < 3; ++j) v[j] = wrapP(v[j] + minf(dto * r[j], 0.49f));
        }
        const float y = hbDecim(s.hb[0], o[0], o[1], hc);
        s.f[0].tick(y);
        outL[i] = 0.55f * y + 0.65f * fastTanh(1.6f * s.f[0].bp);
      }
      break;
    }
    // ------------------------------------------------------------ 808 Bass
    case M_V31_808: {
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        const float drop = 24.0f * e2 * v[17];
        v[17] *= s.envCoef[1];
        const float dd = minf(dto * fastExp2(drop * (1.0f / 12.0f)), 0.2f);
        const float g = 1.0f + 7.0f * e1 * e1;
        const float norm = 1.0f / fastTanh(g);
        float o[2];
        for (int k = 0; k < 2; ++k) {
          const float x = sin2pi(v[0]);
          o[k] = fastTanh(g * x) * norm;
          v[0] = wrapP(v[0] + dd);
        }
        // short knock at the start (helps small speakers)
        const float knock = 0.25f * v[7] * sin2pi(v[2]);
        v[2] = wrapP(v[2] + minf(1800.0f * s.invSr, 0.45f));
        v[7] *= s.envCoef[2];
        outL[i] = 0.85f * hbDecim(s.hb[0], o[0], o[1], hc) + knock;
      }
      v[17] = flush(v[17]);
      v[7] = flush(v[7]);
      break;
    }
    // ------------------------------------------------------------ FM Growl
    case M_V31_GROWL: {
      // v: 16 index, 17 bp Hz
      for (int i = 0; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        if (--s.ctl <= 0) {
          s.ctl = 16;
          // keep the FM sidebands below ~1.3 fs at the 2x rate
          const float imax = maxf(0.2f, 1.3f * sr / (2.0f * maxf(f, 1.0f)) - 1.0f);
          v[16] = minf(0.3f + 5.5f * e1 * (0.8f + 0.2f * s.vel), imax);
          v[17] = minf(f * (1.5f + 10.0f * e2), 0.4f * sr);
          s.f[0].set(v[17], sr, 0.35f);
        }
        const float idx = v[16];
        const float fb = 0.35f * e1;
        float o[2];
        for (int k = 0; k < 2; ++k) {
          const float m = sin2pi(v[1] + fb * v[6]);
          v[6] = m;
          o[k] = sin2pi(v[0] + idx * m * (1.0f / kTwoPi));
          v[0] = wrapP(v[0] + dto);
          v[1] = wrapP(v[1] + dto);  // ratio 1: odd/even sidebands = growl
        }
        const float y = hbDecim(s.hb[0], o[0], o[1], hc);
        s.f[0].tick(y);
        outL[i] = fastTanh(1.4f * (0.55f * y + 1.1f * s.f[0].bp)) * 0.8f;
      }
      break;
    }
    // ------------------------------------------------------------ Kick Zaag / Kick Hardstyle
    case M_V31_KICK: {
      const bool hard = d.variant == 1;
      int i = 0;
      for (; i < n; ++i) {
        const float e1 = s.editS.next(), e2 = s.edit2S.next();
        const float tune = semiR((e2 - 0.5f) * 48.0f) * s.ratio;
        const float base = (hard ? 52.0f : 48.0f) * (hard ? 1.0f : tune);
        const float tail = hard ? 52.0f * tune : base;
        // pitch: start x6 -> base (body), hardstyle glides to the tail pitch
        const float pe = v[17];
        const float hz = (hard ? tail : base) * (1.0f + (hard ? 7.0f : 5.0f) * pe * pe);
        v[17] *= s.envCoef[1];
        const float dd = minf(0.5f * hz * s.invSr, 0.2f);
        const float amp = v[16];
        if (s.t >= s.hold) v[16] *= s.envCoef[0];
        ++s.t;
        float o[2];
        for (int k = 0; k < 2; ++k) {
          const float body = sin2pi(v[0]);
          float y;
          if (hard) {
            // tonal tail through a heavy, slightly asymmetric clipper
            const float g = 2.0f + 26.0f * e1;
            const float x = body + 0.15f * sin2pi(2.0f * v[0]);
            y = (fastTanh(g * x + 0.2f) - fastTanh(0.2f)) * 0.9f;
          } else {
            // body + band-limited saw at the body pitch, folded: zaag buzz
            const int mip = mipOf(hz, sr, 1.4f);
            const float saw = tl(v3Tab(s, V_SAW, mip), v[0]);
            const float z = e1 * e1;
            const float x = body + 0.8f * z * saw;
            const float g = 1.0f + 4.0f * z;
            y = 0.95f * fastTanh(1.6f * body) * (1.0f - 0.5f * e1) + e1 * 0.55f * sin2pi(0.25f * g * x);
          }
          o[k] = y;
          v[0] = wrapP(v[0] + dd);
        }
        float y = hbDecim(s.hb[0], o[0], o[1], hc) * amp;
        // beater click
        const float c = v[7];
        if (c > 1.0e-4f) {
          s.f[0].tick(s.noise.next());
          y += (hard ? 0.55f : 0.4f) * c * s.f[0].bp;
          v[7] *= s.envCoef[2];
        }
        outL[i] = 0.9f * y * (0.35f + 0.65f * s.vel);
        if (amp < kSilent && s.t > s.hold) {
          s.active = false;
          ++i;
          break;
        }
      }
      for (; i < n; ++i) outL[i] = 0.0f;
      v[16] = flush(v[16]);
      v[17] = flush(v[17]);
      v[7] = flush(v[7]);
      break;
    }
    default:
      std::fill(outL, outL + n, 0.0f);
      break;
  }
}
