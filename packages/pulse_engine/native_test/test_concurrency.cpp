// test_concurrency.cpp — producer thread (commands + sample alloc/commit/free
// + garbage collection + capture start/stop/read) while an audio thread
// renders (with input) and a UI thread polls every readout. Run under TSan.
#include <atomic>
#include <random>
#include <thread>
#include <vector>

#include "test_common.h"

int main() {
  pe_engine* e = pe_create(48000);
  REQUIRE(e != nullptr, "pe_create");
#if defined(__SANITIZE_THREAD__) || defined(__SANITIZE_ADDRESS__)
  constexpr int kCommands = 200000;
#else
  constexpr int kCommands = 2000000;
#endif
  std::atomic<bool> done{false};
  std::atomic<long> renderErrors{0};
  long queueFull = 0, timedAdds = 0;
  for (int p = 8; p < 16; ++p) pe_set_part_param(e, p, PE_P_OSC_TYPE, static_cast<float>(firstOscOfCategory(PE_OSC_CAT_SAMPLE)));

  std::thread audio([&] {
    std::vector<float> buf(2 * 512), in(2 * 512);
    for (size_t i = 0; i < in.size(); ++i) in[i] = 0.3f * std::sin(0.05f * static_cast<float>(i));
    while (!done.load(std::memory_order_acquire)) {
      if (pe_render(e, in.data(), buf.data(), 512) != PE_OK) renderErrors.fetch_add(1);
      for (float v : buf)
        if (!std::isfinite(v) || std::fabs(v) > 1.0f) renderErrors.fetch_add(1);
    }
  });
  std::thread ui([&] {
    double sink = 0.0;
    while (!done.load(std::memory_order_acquire)) {
      sink += pe_is_playing(e) + pe_get_current_step(e) + pe_get_master_level(e) + pe_get_input_level(e) +
              static_cast<double>(pe_get_frames_rendered(e)) + pe_get_dropped_commands(e) + pe_get_loop_count(e) +
              pe_get_pending_state(e) + pe_get_capture_frames(e) + pe_get_capture_state(e);
      for (int p = 0; p < PE_NUM_PARTS; ++p) {
        sink += pe_get_part_level(e, p);
        for (int id = 0; id < PE_P_COUNT; ++id) {
          const float v = pe_get_live_param(e, p, id);
          if (!std::isnan(v)) sink += v;
        }
      }
      for (int g = 0; g < PE_G_COUNT; ++g) sink += pe_get_live_global(e, g);
      for (int sl = 0; sl < PE_FX_SLOTS; ++sl)
        for (int q = 0; q < 4; ++q) sink += pe_get_live_fx(e, sl, q);
      sink += pe_get_current_tick(e) + pe_get_transport_state(e) + pe_get_bpm_scan_state(e) + pe_get_dropped_events(e) +
              pe_get_bpm_scan_confidence(e) + pe_rom_state(e, 0);
      for (int a = 16; a < 18; ++a) sink += pe_get_live_param(e, a, PE_P_LEVEL);
      for (int t = 0; t < PE_TABLE_COUNT; ++t) sink += pe_table_count(t) + pe_table_name(t, 0)[0];
    }
    (void)sink;
  });

  std::mt19937 rng(42);
  std::uniform_real_distribution<float> unit(0.0f, 1.0f);
  std::vector<float> cap(2 * 48000);
  pe_play(e);
  int i = 0;
  long samples = 0, captures = 0;
  for (; i < kCommands || pe_get_frames_rendered(e) < 5 * 48000; ++i) {
    int r = PE_OK;
    switch (i % 16) {
      case 0: r = pe_set_part_param(e, i % 16, (i / 16) % PE_P_COUNT, unit(rng)); break;
      case 1: r = pe_set_step(e, i % 16, (i / 3) % 64, rng() & 1, 36 + i % 24, 40 + i % 20, -1, -1, unit(rng), unit(rng) * 1.2f); break;
      case 2: r = pe_note_on(e, i % 16, 40 + i % 30, unit(rng)); break;
      case 3: r = pe_note_off(e, i % 16, -1); break;
      case 4: r = pe_set_global_param(e, i % PE_G_COUNT, unit(rng) * (i % PE_G_COUNT == 0 ? 200.0f : 1.0f)); break;
      case 5: r = (i % 600 == 5) ? pe_stop(e) : (i % 600 == 11 ? pe_play(e) : PE_OK); break;
      case 6: r = pe_set_motion(e, i % 16, PE_P_CUTOFF, i % 64, unit(rng)); break;
      case 7: r = (i % 120 == 7) ? pe_commit_pending(e, (i / 120) % 2) : pe_set_edit_target(e, (i / 7) % 2); break;
      case 8:
        if (i % 240 == 8) {
          const int slot = (i / 240) % 8;
          float* d = pe_sample_alloc(e, slot, 2000 + i % 3000, 1 + (i / 240) % 2, 48000);
          if (d) {
            for (int k = 0; k < 2000; ++k) d[k] = 0.5f * std::sin(0.03f * k);
            r = pe_sample_commit(e, slot);
            if (r == PE_OK) ++samples;
          }
          if (r == PE_OK) r = pe_set_part_param(e, 8 + slot, PE_P_SAMPLE_SLOT, static_cast<float>(slot));
        } else if (i % 240 == 128) {
          r = pe_sample_free(e, (i / 240) % 8);
        }
        break;
      case 9: if (i % 60 == 9) r = pe_collect_garbage(e); break;
      case 10:
        if (i % 3000 == 10) {
          r = pe_capture_start(e, (i / 3000) % 2, 1 + (i / 6000) % 2, 4800);
          if (r == PE_OK) ++captures;
          if (r == PE_ERR_STATE) r = PE_OK;  // previous capture still recording
        } else if (i % 3000 == 1510) {
          r = pe_capture_stop(e);
        } else if (i % 3000 == 2500) {
          const int n = pe_capture_read(e, cap.data(), 48000);
          CHECK(n >= 0 || n == PE_ERR_STATE, "capture read %d", n);
        }
        break;
      case 11: r = pe_set_step_jump(e, (i % 1000 < 100) ? 0x0F0F : 0, 0); break;
      case 12: r = pe_set_step(e, 16 + i % 2, (i / 5) % 128, rng() & 1, 60, -1, -1, -1, 1, unit(rng) * 4.0f); break;
      case 13: r = (i % 400 == 13) ? pe_pause(e) : (i % 400 == 113 ? pe_resume(e) : pe_ribbon(e, i % 16, (i / 13) % 2, unit(rng), unit(rng), 1)); break;
      case 14: timedAdds += (i % 50 == 14);
        r = (i % 50 == 14) ? pe_add_timed_event(e, i % 384, i % 9, (i % 9 == 6) ? i % 3 : i % 16, (i % 9 == 3) ? PE_G_SWING : (i % 9 == 2 ? PE_P_CUTOFF : ((i % 9 == 5 || i % 9 == 6) ? i % 3 : 60)), unit(rng), unit(rng))
                                  : pe_set_fx_param(e, i % 3, i % 4, unit(rng));
        break;
      case 15: {
        pe_out_event ev[32];
        const int n = pe_poll_events(e, ev, 32);
        CHECK(n >= 0, "poll %d", n);
        if (i % 3000 == 15) r = pe_clear_timed_events(e);
        if (i % 5000 == 15) r = pe_bpm_scan_start(e, 4.0f);
        break;
      }
    }
    if (r == PE_ERR_QUEUE_FULL) {
      ++queueFull;
      std::this_thread::yield();  // a real UI would retry on the next frame
    } else {
      CHECK(r == PE_OK, "command %d returned %d", i, r);
    }
  }
  done.store(true, std::memory_order_release);
  audio.join();
  ui.join();
  pe_collect_garbage(e);

  CHECK(renderErrors.load() == 0, "%ld render errors / bad samples", renderErrors.load());
  // Every rejected enqueue is counted; the sample-commit bound (outstanding
  // buffers) also returns QUEUE_FULL without touching the command queue.
  // Every rejected enqueue is counted; timed events beyond PE_MAX_TIMED_EVENTS
  // per buffer are dropped on the audio thread and counted too.
  CHECK(pe_get_dropped_commands(e) <= queueFull + timedAdds,
        "dropped counter %d vs observed QUEUE_FULL %ld (+%ld timed events)", pe_get_dropped_commands(e), queueFull,
        timedAdds);
  std::printf("  %d commands, %ld queue-full, %ld sample commits, %ld captures, %lld frames rendered\n", i, queueFull,
              samples, captures, (long long)pe_get_frames_rendered(e));
  pe_destroy(e);
  return finish("test_concurrency");
}
