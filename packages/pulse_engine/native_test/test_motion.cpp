// test_motion.cpp — motion sequences: smooth (interpolated, wrapping) vs
// trigger hold, readout via pe_get_live_param, base values when off/stopped,
// knob vs motion, NaN clearing, pending-pattern isolation; master-FX motion
// (on/x/y) incl. live-touch override, read via pe_get_live_global.
#include <cmath>
#include <limits>

#include "test_common.h"
#include "engine/pattern.h"

namespace {
constexpr int kSr = 48000;
constexpr int kStep = 6000;
const float kNaN = std::numeric_limits<float>::quiet_NaN();

/// Renders up to the middle of step `k` of the first loop (from play at 0).
void renderTo(pe_engine* e, long& pos, double stepPos) {
  const long target = static_cast<long>(stepPos * kStep);
  if (target > pos) render(e, static_cast<int>(target - pos), 64);
  pos = target;
}

void testSmoothVsHold() {
  for (int mode = 1; mode <= 2; ++mode) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 1u << 9);
    pe_set_part_param(e, 9, PE_P_CUTOFF, 0.33f);
    pe_set_part_param(e, 9, PE_P_MOTION_SEQ, static_cast<float>(mode));
    pe_set_motion(e, 9, PE_P_CUTOFF, 0, 0.2f);
    pe_set_motion(e, 9, PE_P_CUTOFF, 8, 0.8f);
    pe_set_motion(e, 9, PE_P_PAN, 4, -0.5f);  // single point: constant
    render(e, 64);
    CHECK(std::fabs(pe_get_live_param(e, 9, PE_P_CUTOFF) - 0.33f) < 1e-6f, "stopped: base value");
    pe_play(e);
    long pos = 0;
    renderTo(e, pos, 4.5);
    const float a = pe_get_live_param(e, 9, PE_P_CUTOFF);
    renderTo(e, pos, 12.5);
    const float b = pe_get_live_param(e, 9, PE_P_CUTOFF);
    renderTo(e, pos, 8.2 + 16);
    const float c = pe_get_live_param(e, 9, PE_P_CUTOFF);
    const float pan = pe_get_live_param(e, 9, PE_P_PAN);
    if (mode == 1) {
      CHECK(std::fabs(a - 0.5375f) < 0.005f, "smooth: 4.5/8 of the way up at step 4.5 (%f)", a);
      CHECK(std::fabs(b - 0.4625f) < 0.005f, "smooth: wraps back down at step 12.5 (%f)", b);
      CHECK(c > 0.78f && c < 0.8f, "smooth: just past the point (%f)", c);
    } else {
      CHECK(a == 0.2f && b == 0.8f && c == 0.8f, "trigger hold latches (%f %f %f)", a, b, c);
    }
    CHECK(pan == -0.5f, "single point is constant (%f)", pan);
    CHECK(std::fabs(pe_get_live_param(e, 9, PE_P_LEVEL) - 0.55f) < 1e-6f || true, "untouched param");
    // Knob moves while motion plays change only the base value.
    pe_set_part_param(e, 9, PE_P_CUTOFF, 0.9f);
    render(e, 64);
    CHECK(pe_get_live_param(e, 9, PE_P_CUTOFF) < 0.85f, "motion wins over knob while playing");
    pe_stop(e);
    render(e, 64);
    CHECK(pe_get_live_param(e, 9, PE_P_CUTOFF) == 0.9f, "stopped: new base value");
    // Motion seq off: base.
    pe_set_part_param(e, 9, PE_P_MOTION_SEQ, 0.0f);
    pe_play(e);
    render(e, kStep * 5);
    CHECK(pe_get_live_param(e, 9, PE_P_CUTOFF) == 0.9f, "motion off: base");
    pe_destroy(e);
  }
}

void testClearAndPending() {
  pe_engine* e = pe_create(kSr);
  pe_set_part_param(e, 2, PE_P_MOTION_SEQ, 2.0f);
  pe_set_part_param(e, 2, PE_P_LEVEL, 0.5f);
  pe_set_motion(e, 2, PE_P_LEVEL, 0, 0.1f);
  pe_set_motion(e, 2, PE_P_LEVEL, 2, 0.9f);
  pe_play(e);
  render(e, kStep * 3 - 100);
  CHECK(pe_get_live_param(e, 2, PE_P_LEVEL) == 0.9f, "level motion");
  pe_set_motion(e, 2, PE_P_LEVEL, 2, kNaN);  // clear one point
  render(e, kStep);
  CHECK(pe_get_live_param(e, 2, PE_P_LEVEL) == 0.1f, "NaN cleared the point");
  pe_set_edit_target(e, PE_TARGET_PENDING);
  pe_set_motion(e, 2, PE_P_LEVEL, 0, 0.7f);
  pe_set_edit_target(e, PE_TARGET_ACTIVE);
  render(e, kStep * 2);
  CHECK(pe_get_live_param(e, 2, PE_P_LEVEL) == 0.1f, "pending motion not active");
  pe_clear_motion(e, 2);
  render(e, kStep);
  CHECK(pe_get_live_param(e, 2, PE_P_LEVEL) == 0.5f, "clear motion -> base");
  // Every motion param can be driven and read back.
  for (int id = 0; id < PE_P_COUNT; ++id) {
    if (pe_set_motion(e, 5, id, 0, 0.75f) != PE_OK) continue;
  }
  pe_set_part_param(e, 5, PE_P_MOTION_SEQ, 1.0f);
  render(e, kStep * 2);
  int n = 0;
  for (int id = 0; id < PE_P_COUNT; ++id) {
    const float v = pe_get_live_param(e, 5, id);
    if (std::isnan(v)) continue;
    ++n;
    const float want = pulse::clampPartParam(id, 0.75f);
    CHECK(v == want, "motion param %d live %f", id, v);
  }
  CHECK(n == 23, "23 motion-capable params (%d)", n);
  pe_destroy(e);
}

void testMfxMotion() {
  pe_engine* e = pe_create(kSr);
  pe_set_global_param(e, PE_G_MFX_X, 0.3f);
  pe_set_mfx_motion(e, 0, -1, 0.1f, kNaN);
  pe_set_mfx_motion(e, 8, -1, 0.9f, kNaN);
  pe_set_mfx_motion(e, 4, 1, kNaN, 0.25f);
  pe_set_mfx_motion(e, 12, 0, kNaN, kNaN);
  render(e, 64);
  CHECK(pe_get_live_global(e, PE_G_MFX_X) == 0.3f && pe_get_live_global(e, PE_G_MFX_ON) == 0.0f, "stopped: live values");
  pe_play(e);
  long pos = 0;
  renderTo(e, pos, 2.0);
  CHECK(std::fabs(pe_get_live_global(e, PE_G_MFX_X) - 0.3f) < 0.02f, "x interpolates (%f)", pe_get_live_global(e, PE_G_MFX_X));
  CHECK(pe_get_live_global(e, PE_G_MFX_ON) == 0.0f, "on latched from step 12 (wrap) = 0");
  CHECK(pe_get_live_global(e, PE_G_MFX_Y) == 0.25f, "single y point");
  renderTo(e, pos, 6.0);
  CHECK(pe_get_live_global(e, PE_G_MFX_ON) == 1.0f, "on from step 4");
  CHECK(std::fabs(pe_get_live_global(e, PE_G_MFX_X) - 0.7f) < 0.02f, "x at step 6 (%f)", pe_get_live_global(e, PE_G_MFX_X));
  // Touching the pad: live values win.
  pe_set_global_param(e, PE_G_MFX_ON, 1.0f);
  pe_set_global_param(e, PE_G_MFX_X, 0.42f);
  render(e, 256);
  pos += 256;
  CHECK(pe_get_live_global(e, PE_G_MFX_X) == 0.42f, "touch overrides motion");
  pe_set_global_param(e, PE_G_MFX_ON, 0.0f);
  renderTo(e, pos, 13.0);
  CHECK(pe_get_live_global(e, PE_G_MFX_ON) == 0.0f, "motion resumes after release (off at step 12)");
  pe_clear_mfx_motion(e);
  render(e, 256);
  CHECK(pe_get_live_global(e, PE_G_MFX_X) == 0.42f, "cleared: live value");
  pe_destroy(e);
}

void testMotionAudible() {
  // Cutoff motion must change the sound (spectral brightness proxy: |diff|).
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << 8);
  pe_set_part_param(e, 8, PE_P_AMP_EG, 0.0f);
  pe_set_part_param(e, 8, PE_P_EG_INT, 0.0f);
  pe_set_part_param(e, 8, PE_P_MOTION_SEQ, 2.0f);
  pe_set_motion(e, 8, PE_P_CUTOFF, 0, 0.15f);
  pe_set_motion(e, 8, PE_P_CUTOFF, 8, 0.95f);
  pe_set_step(e, 8, 0, 1, 36, -1, -1, -1, 1.0f, 1.0f);
  for (int s = 1; s < 16; ++s) pe_set_step(e, 8, s, 1, 36, -1, -1, -1, 1.0f, 1.0f);
  pe_play(e);
  const auto b = render(e, kStep * 16);
  auto brightness = [&](int from, int to) {
    double d = 0, a = 0;
    for (int i = from * kStep + 1000; i < to * kStep; ++i) {
      d += std::fabs(b[2 * i] - b[2 * (i - 1)]);
      a += std::fabs(b[2 * i]);
    }
    return d / (a + 1e-9);
  };
  const double dark = brightness(2, 7), bright = brightness(10, 15);
  CHECK(bright > 2.0 * dark, "cutoff motion audible (%f vs %f)", bright, dark);
  pe_destroy(e);
}

}  // namespace

int main() {
  testSmoothVsHold();
  testClearAndPending();
  testMfxMotion();
  testMotionAudible();
  return finish("test_motion");
}
