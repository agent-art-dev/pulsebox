// test_fuzz.cpp — random (incl. out-of-range / non-finite) parameters, steps,
// motion, notes, transport, arp, step jump, commits, samples, capture and
// input for many blocks of random size: output must stay finite and in
// [-1, 1]; every call returns a documented result code.
#include <cmath>
#include <limits>
#include <random>
#include <vector>

#include "test_common.h"

namespace {

float randomValue(std::mt19937& rng) {
  std::uniform_int_distribution<int> kind(0, 11);
  std::uniform_real_distribution<float> unit(0.0f, 1.0f);
  switch (kind(rng)) {
    case 0: return std::uniform_real_distribution<float>(-1e6f, 1e6f)(rng);
    case 1: return std::numeric_limits<float>::quiet_NaN();
    case 2: return std::numeric_limits<float>::infinity();
    case 3: return -std::numeric_limits<float>::infinity();
    case 4: return unit(rng) < 0.5f ? 0.0f : 1.0f;
    case 5: return std::uniform_real_distribution<float>(-30.0f, 300.0f)(rng);
    case 6: return std::numeric_limits<float>::denorm_min();
    default: return std::uniform_real_distribution<float>(-1.2f, 1.2f)(rng);
  }
}

bool validResult(int r) { return r == PE_OK || r == PE_ERR_INVALID_ARG || r == PE_ERR_QUEUE_FULL || r == PE_ERR_STATE; }

void run(uint32_t seed, int sampleRate, int blocks) {
  std::mt19937 rng(seed);
  pe_engine* e = pe_create(sampleRate);
  REQUIRE(e != nullptr, "pe_create");
  std::vector<float> buf(2 * 4096), in(2 * 4096), cap(2 * 4096);
  std::uniform_int_distribution<int> anyInt(-3, 30), part(-1, 18), stepIdx(-1, 128), note(-2, 128), blockLen(0, 4096);
  std::uniform_real_distribution<float> unit(0.0f, 1.0f);
  // Make sure plenty of interesting things are on.
  for (int p = 0; p < PE_NUM_PARTS; ++p)
    for (int s = 0; s < 16; s += 1 + p % 3) pe_set_step(e, p, s, 1, 36 + p * 3, 40 + p, -1, 50, 1.0f, 0.3f + 0.05f * p);
  pe_play(e);
  long bad = 0, badResult = 0;
  for (int b = 0; b < blocks; ++b) {
    const int cmds = std::uniform_int_distribution<int>(0, 40)(rng);
    for (int c = 0; c < cmds; ++c) {
      const float v = randomValue(rng);
      int r = PE_OK;
      switch (std::uniform_int_distribution<int>(0, 38)(rng)) {
        case 0:
        case 1:
        case 2: r = pe_set_part_param(e, part(rng), anyInt(rng), v); break;
        case 3: {
          // valid ranges more often: exercise real DSP paths
          const int p = std::uniform_int_distribution<int>(0, 15)(rng);
          const int id = std::uniform_int_distribution<int>(0, PE_P_COUNT - 1)(rng);
          r = pe_set_part_param(e, p, id, unit(rng) * (id == PE_P_OSC_TYPE ? 60.0f : 1.0f));
          break;
        }
        case 4: r = pe_set_global_param(e, anyInt(rng), v); break;
        case 5:
          r = pe_set_global_param(e, std::uniform_int_distribution<int>(0, PE_G_COUNT - 1)(rng), unit(rng) * 2.0f);
          break;
        case 6:
          r = pe_set_step(e, part(rng), stepIdx(rng), anyInt(rng) % 2, note(rng), note(rng), note(rng), note(rng), v,
                          randomValue(rng));
          break;
        case 7: r = pe_set_motion(e, part(rng), anyInt(rng), stepIdx(rng), v); break;
        case 8: r = pe_set_mfx_motion(e, stepIdx(rng), anyInt(rng) % 3 - 1, v, randomValue(rng)); break;
        case 9: r = pe_note_on(e, part(rng), note(rng), v); break;
        case 10: r = pe_note_off(e, part(rng), note(rng)); break;
        case 11: r = unit(rng) < 0.5f ? pe_play(e) : pe_stop(e); break;
        case 12: r = pe_set_step_jump(e, static_cast<int32_t>(rng()), unit(rng) < 0.5f ? 0 : static_cast<int32_t>(rng())); break;
        case 13: r = pe_set_edit_target(e, anyInt(rng) % 3); break;
        case 14: r = pe_commit_pending(e, anyInt(rng) % 3); break;
        case 15: r = unit(rng) < 0.1f ? pe_clear_pattern(e) : pe_clear_motion(e, part(rng)); break;
        case 16: r = unit(rng) < 0.5f ? pe_clear_mfx_motion(e) : pe_all_notes_off(e); break;
        case 17: {
          const int slot = std::uniform_int_distribution<int>(-1, 8)(rng);
          const int frames = std::uniform_int_distribution<int>(-5, 20000)(rng);
          const int ch = std::uniform_int_distribution<int>(0, 3)(rng);
          float* d = pe_sample_alloc(e, slot, frames, ch, std::uniform_int_distribution<int>(4000, 96000)(rng));
          if (d) {
            for (int i = 0; i < frames * ch; ++i) d[i] = std::sin(0.01f * i) * unit(rng);
            r = pe_sample_commit(e, slot);
          }
          break;
        }
        case 18: r = pe_sample_set_points(e, anyInt(rng) - 2, anyInt(rng) * 500, anyInt(rng) * 700, anyInt(rng) * 300 - 1, note(rng)); break;
        case 19: r = pe_sample_free(e, anyInt(rng) % 10); break;
        case 20: r = pe_collect_garbage(e); break;
        case 21: r = pe_capture_start(e, anyInt(rng) % 3, anyInt(rng) % 3, anyInt(rng) * 1000); break;
        case 22: r = pe_capture_stop(e); break;
        case 23: {
          const int n = pe_capture_read(e, cap.data(), 2048);
          r = n >= 0 ? PE_OK : n;
          break;
        }
        case 24: r = pe_set_part_param(e, std::uniform_int_distribution<int>(0, 15)(rng), PE_P_OSC_TYPE,
                                       static_cast<float>(firstOscOfCategory(PE_OSC_CAT_SAMPLE)));
          break;
        // ---- v3
        case 25: r = pe_set_fx_param(e, anyInt(rng) % 5 - 1, anyInt(rng) % 6 - 1, v); break;
        case 26: r = pe_set_fx_motion(e, anyInt(rng) % 5 - 1, stepIdx(rng), anyInt(rng) % 4 - 2, v, randomValue(rng)); break;
        case 27: r = unit(rng) < 0.5f ? pe_pause(e) : pe_resume(e); break;
        case 28: r = pe_set_step_jump128(e, unit(rng) < 0.7f ? 0u : rng(), unit(rng) < 0.7f ? 0u : rng(),
                                         unit(rng) < 0.7f ? 0u : rng(), unit(rng) < 0.7f ? 0u : rng());
          break;
        case 29: r = pe_roll_hold(e, part(rng), anyInt(rng) % 2); break;
        case 30: r = pe_ribbon(e, part(rng), anyInt(rng) % 2, v, randomValue(rng), anyInt(rng) % 2); break;
        case 31: r = pe_pitch_bend(e, part(rng), v * 20.0f); break;
        case 32: r = pe_add_timed_event(e, std::uniform_int_distribution<int>(-5, 4200)(rng), anyInt(rng) % 11 - 1,
                                        part(rng), anyInt(rng) * 4 - 8, v, randomValue(rng));
          break;
        case 33: r = unit(rng) < 0.1f ? pe_clear_timed_events(e) : pe_clear_fx_motion(e, anyInt(rng) % 5 - 2); break;
        case 34: {
          pe_out_event ev[64];
          const int n = pe_poll_events(e, ev, 64);
          r = n >= 0 ? PE_OK : n;
          break;
        }
        case 35: r = unit(rng) < 0.5f ? pe_bpm_scan_start(e, v * 20.0f) : pe_bpm_scan_cancel(e); break;
        case 36: {  // valid v3 params / globals often
          const int p = std::uniform_int_distribution<int>(0, 15)(rng);
          const int id = std::uniform_int_distribution<int>(PE_P_OSC_WAVE, PE_P_COUNT - 1)(rng);
          r = pe_set_part_param(e, p, id, unit(rng) * 3.0f - 1.0f);
          if (r == PE_OK) r = pe_set_global_param(e, std::uniform_int_distribution<int>(PE_G_LAST_STEP, PE_G_COUNT - 1)(rng), unit(rng) * 20.0f);
          break;
        }
        case 37: r = pe_set_motion(e, std::uniform_int_distribution<int>(0, 17)(rng),
                                   std::uniform_int_distribution<int>(0, PE_P_COUNT - 1)(rng), stepIdx(rng), unit(rng) * 3.0f);
          break;
        case 38: {
          std::vector<float> o4(4 * 256);
          r = pe_render_multi(e, nullptr, o4.data(), 256);
          for (float x : o4)
            if (!std::isfinite(x) || std::fabs(x) > 1.0f) ++bad;
          break;
        }
      }
      if (!validResult(r)) ++badResult;
    }
    const int n = blockLen(rng);
    const bool withInput = unit(rng) < 0.5f;
    if (withInput)
      for (int i = 0; i < 2 * n; ++i) in[i] = randomValue(rng) * (unit(rng) < 0.99f ? 1.0f : 0.0f);
    CHECK(pe_render(e, withInput ? in.data() : nullptr, buf.data(), n) == PE_OK, "render");
    for (int i = 0; i < 2 * n; ++i)
      if (!std::isfinite(buf[i]) || std::fabs(buf[i]) > 1.0f) ++bad;
    float s = 0;
    for (int p = 0; p < PE_NUM_PARTS; ++p) s += pe_get_part_level(e, p) + pe_get_live_param(e, p, PE_P_CUTOFF);
    for (int sl = 0; sl < PE_FX_SLOTS; ++sl) s += pe_get_live_fx(e, sl, PE_FX_P1);
    s += float(pe_get_current_tick(e) + pe_get_transport_state(e) + pe_get_bpm_scan_state(e));
    CHECK(std::isfinite(s) && std::isfinite(pe_get_master_level(e)) && std::isfinite(pe_get_input_level(e)), "readouts finite");
  }
  CHECK(bad == 0, "seed %u sr %d: %ld bad samples", seed, sampleRate, bad);
  CHECK(badResult == 0, "seed %u: %ld undocumented result codes", seed, badResult);
  pe_destroy(e);
}

}  // namespace

int main() {
#if defined(__SANITIZE_ADDRESS__) || defined(__SANITIZE_THREAD__)
  const int blocks = 600;
#else
  const int blocks = 3000;
#endif
  run(1, 48000, blocks);
  run(2, 44100, blocks);
  run(3, 96000, blocks / 2);
  run(4, 8000, blocks / 2);
  run(5, 22050, blocks);
  return finish("test_fuzz");
}
