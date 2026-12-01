// bench_cpu.cpp — worst-case-ish CPU load: all 16 parts busy (drums, mono
// synths, 4-note poly chords), resonant modulated filters, LFOs, glide,
// insert FX on every part, reverb master FX. Renders 30 s offline at 48 kHz.
#include <chrono>
#include <vector>

#include "test_common.h"

namespace {

// Same program as web_build/test_util.mjs benchProgram().
void program(pe_engine* e, int mfxType) {
  const int synth = firstOscOfCategory(PE_OSC_CAT_SYNTH);
  for (int p = 0; p < PE_NUM_PARTS; ++p) {
    for (int s = 0; s < 16; ++s) {
      const int root = 36 + (s * 7 + p * 5) % 36;
      if (p < 8)
        pe_set_step(e, p, s, 1, root, -1, -1, -1, 0.6f + 0.4f * (s % 2), 0.5f);
      else
        pe_set_step(e, p, s, 1, root, root + 4, root + 7, root + 11, 0.6f + 0.4f * (s % 2), p >= 12 ? 1.0f : 0.6f);
    }
    if (p >= 8) {
      pe_set_part_param(e, p, PE_P_OSC_TYPE, static_cast<float>(synth + (p % 12)));
      pe_set_part_param(e, p, PE_P_VOICE_ASSIGN, 2.0f);
      pe_set_part_param(e, p, PE_P_FILTER_TYPE, static_cast<float>(1 + p % 4));
    }
    pe_set_part_param(e, p, PE_P_MFX_SEND, p % 2 ? 1.0f : 0.0f);
    pe_set_part_param(e, p, PE_P_CUTOFF, 0.6f);
    pe_set_part_param(e, p, PE_P_RESONANCE, 0.7f);
    pe_set_part_param(e, p, PE_P_EG_INT, 0.4f);
    pe_set_part_param(e, p, PE_P_MOD_TYPE, 2.0f);  // LFO Tri > Cutoff
    pe_set_part_param(e, p, PE_P_MOD_DEPTH, 0.3f);
    pe_set_part_param(e, p, PE_P_MOD_SPEED, 0.6f);
    pe_set_part_param(e, p, PE_P_DECAY, 0.8f);
    pe_set_part_param(e, p, PE_P_GLIDE, 0.2f);
    pe_set_part_param(e, p, PE_P_OSC_EDIT, 0.5f);
    pe_set_part_param(e, p, PE_P_IFX_ON, 1.0f);
    pe_set_part_param(e, p, PE_P_IFX_TYPE, static_cast<float>(p % pe_table_count(PE_TABLE_IFX)));
    pe_set_part_param(e, p, PE_P_LEVEL, 0.4f);
  }
  pe_set_global_param(e, PE_G_MFX_TYPE, static_cast<float>(mfxType));
  pe_set_global_param(e, PE_G_MFX_ON, 1.0f);
  pe_set_global_param(e, PE_G_BPM, 140.0f);
}

double run(int mfx, int block, bool v3 = false) {
  constexpr int kSr = 48000;
  constexpr int kSeconds = 30;
  pe_engine* e = pe_create(kSr);
  program(e, mfx);
  if (v3) {
    // v3 worst case: 3 FX slots of the heaviest type chained 1->2->3, tube on,
    // 8-bar pattern, roll 4 on every drum part at 300 BPM, accent groups.
    for (int sl = 0; sl < PE_FX_SLOTS; ++sl) {
      pe_set_fx_param(e, sl, PE_FX_TYPE, static_cast<float>(mfx));
      pe_set_fx_param(e, sl, PE_FX_ON, 1.0f);
    }
    pe_set_global_param(e, PE_G_FX_CHAIN, 3);
    pe_set_global_param(e, PE_G_TUBE_ON, 1);
    pe_set_global_param(e, PE_G_TUBE_GAIN, 0.8f);
    pe_set_global_param(e, PE_G_BPM, 300.0f);
    pe_set_global_param(e, PE_G_ROLL_TYPE, 4);
    pe_set_global_param(e, PE_G_LENGTH, 128);
    for (int p = 0; p < PE_NUM_PARTS; ++p) {
      pe_set_part_param(e, p, PE_P_FX_SELECT, static_cast<float>(p % 3));
      pe_set_part_param(e, p, PE_P_ACCENT_GROUP, p < 8 ? 1.0f : 2.0f);
      pe_set_part_param(e, p, PE_P_DRIVE, 0.5f);
      if (p < 8) pe_set_part_param(e, p, PE_P_ROLL, 1.0f);
      for (int s = 16; s < 128; ++s) pe_set_step(e, p, s, 1, 36 + (s * 7 + p * 5) % 36, -1, -1, -1, 0.8f, 0.5f);
    }
    pe_set_part_param(e, PE_ACCENT_PART_DRUM, PE_P_LEVEL, 0.5f);
  }
  pe_play(e);
  std::vector<float> buf(2 * static_cast<size_t>(block));
  const int total = kSr * kSeconds;
  const auto t0 = std::chrono::steady_clock::now();
  for (int done = 0; done < total; done += block) pe_render(e, nullptr, buf.data(), block);
  const auto t1 = std::chrono::steady_clock::now();
  const double secs = std::chrono::duration<double>(t1 - t0).count();
  const double rtf = kSeconds / secs;
  pe_out_event ev[1];
  while (pe_poll_events(e, ev, 1) > 0) {
  }
  std::printf("  %s mfx %-16s block %4d: %.3f s for %d s audio -> realtime factor %.1fx (%.2f%% of one core)\n",
              v3 ? "v3 3xFX+tube+roll" : "v2", pe_table_name(PE_TABLE_MFX, mfx), block, secs, kSeconds, rtf, 100.0 / rtf);
  pe_destroy(e);
  return rtf;
}

}  // namespace

int main() {
  int reverb = 0;
  for (int i = 0; i < pe_table_count(PE_TABLE_MFX); ++i)
    if (std::string(pe_table_name(PE_TABLE_MFX, i)).find("Reverb") != std::string::npos) {
      reverb = i;
      break;
    }
  const double rtf = run(reverb, 128);
  run(0, 256);
  run(reverb, 64);
  const double rtf3 = run(reverb, 128, true);
  CHECK(rtf > 5.0, "realtime factor %.1f too low", rtf);
  CHECK(rtf3 > 5.0, "v3 worst-case realtime factor %.1f too low", rtf3);
  return finish("bench_cpu");
}
