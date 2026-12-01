// level_probe.cpp — measures the perceived level (BS.1770 K-weighted RMS, LUFS
// scale) of every oscillator model as the engine plays it: part LEVEL 0.8,
// filter off, pattern level / master at defaults, velocity 1, one note
// (drums: first 300 ms; pitched models: 500 ms held in gate mode, MIDI 48),
// metric: loudest 100 ms window (K-weighted).
// Used to derive the core's per-model level trims (engine/tables.cpp) and to
// verify them:  level_probe [--raw]   (--raw: disable the trims)
//                level_probe --pattern  (loudness of a typical full pattern)
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "pulse_engine.h"

namespace {

struct Biquad {
  double b0, b1, b2, a1, a2, z1 = 0, z2 = 0;
  double run(double x) {
    const double y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    return y;
  }
};

/// Peak short-window K-weighted loudness: max over 100 ms windows (10 ms hop)
/// of the BS.1770 K-weighted mean square, in LUFS. Short drum hits and held
/// notes are compared by how loud they "hit", independent of their length.
double kLoudness(const std::vector<float>& st, size_t from, size_t to) {
  const size_t win = 4800, hop = 480;
  Biquad s1[2] = {{1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585},
                  {1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585}};
  Biquad s2[2] = {{1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621},
                  {1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621}};
  std::vector<double> e2(to, 0.0);
  for (size_t i = 0; i < to; ++i)
    for (int c = 0; c < 2; ++c) {
      const double y = s2[c].run(s1[c].run(st[2 * i + c]));
      e2[i] += y * y;
    }
  double best = 0.0;
  for (size_t a = from; a + win <= to; a += hop) {
    double sum = 0.0;
    for (size_t i = a; i < a + win; ++i) sum += e2[i];
    best = std::max(best, sum / static_cast<double>(win));
  }
  return -0.691 + 10.0 * std::log10(best + 1e-20);
}

/// BS.1770-4 integrated loudness (400 ms blocks, 75 % overlap, -70 LUFS
/// absolute and -10 LU relative gates).
double integratedLufs(const std::vector<float>& st) {
  Biquad s1[2] = {{1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585},
                  {1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585}};
  Biquad s2[2] = {{1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621},
                  {1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621}};
  const size_t n = st.size() / 2;
  std::vector<double> e2(n, 0.0);
  for (size_t i = 0; i < n; ++i)
    for (int c = 0; c < 2; ++c) {
      const double y = s2[c].run(s1[c].run(st[2 * i + c]));
      e2[i] += y * y;
    }
  std::vector<double> blocks;
  for (size_t a = 0; a + 19200 <= n; a += 4800) {
    double sum = 0;
    for (size_t i = a; i < a + 19200; ++i) sum += e2[i];
    blocks.push_back(sum / 19200.0);
  }
  auto lufs = [](double ms) { return -0.691 + 10.0 * std::log10(ms + 1e-20); };
  double sum = 0;
  int cnt = 0;
  for (double b : blocks)
    if (lufs(b) > -70.0) sum += b, ++cnt;
  if (!cnt) return -70.0;
  const double rel = lufs(sum / cnt) - 10.0;
  sum = 0;
  cnt = 0;
  for (double b : blocks)
    if (lufs(b) > rel) sum += b, ++cnt;
  return cnt ? lufs(sum / cnt) : -70.0;
}

/// A typical house pattern on the factory kit at default levels (8 bars).
void typicalPattern() {
  const int sr = 48000;
  pe_engine* e = pe_create(sr);
  auto st = [&](int p, int s, int n0, int n1, int n2, int n3, float v, float g) {
    pe_set_step(e, p, s, 1, n0, n1, n2, n3, v, g);
  };
  for (int s = 0; s < 16; s += 4) st(0, s, 60, -1, -1, -1, 1.0f, 0.5f);
  st(4, 4, 60, -1, -1, -1, 0.9f, 0.5f);
  st(4, 12, 60, -1, -1, -1, 0.9f, 0.5f);
  for (int s = 0; s < 16; ++s) st(2, s, 60, -1, -1, -1, s % 2 ? 0.6f : 0.85f, 0.3f);
  for (int s = 2; s < 16; s += 4) st(3, s, 60, -1, -1, -1, 0.8f, 0.5f);
  const int bass[16] = {33, 0, 45, 33, 0, 33, 45, 0, 36, 0, 48, 36, 0, 31, 43, 45};
  for (int s = 0; s < 16; ++s)
    if (bass[s]) st(8, s, bass[s], -1, -1, -1, 0.9f, 0.6f);
  st(10, 0, 57, 60, 64, 67, 0.8f, 1.0f);
  for (int s = 1; s < 16; ++s) st(10, s, 57, 60, 64, 67, 0.8f, s == 15 ? 0.9f : 1.0f);
  for (int s : {3, 6, 11, 14}) st(11, s, 69, 72, 76, -1, 0.8f, 0.25f);
  for (int s : {0, 3, 6, 8, 10, 12}) st(9, s, 72 + (s % 5), -1, -1, -1, 0.85f, 0.5f);
  pe_set_global_param(e, PE_G_BPM, 124.0f);
  pe_play(e);
  const int frames = static_cast<int>(8 * 4 * 60.0 / 124.0 * sr);
  std::vector<float> buf(2 * static_cast<size_t>(frames));
  for (int d = 0; d < frames; d += 128) pe_render(e, nullptr, buf.data() + 2 * d, std::min(128, frames - d));
  float peak = 0;
  size_t knee = 0;
  for (float v : buf) {
    peak = std::max(peak, std::fabs(v));
    if (std::fabs(v) > 0.75f) ++knee;
  }
  std::printf("typical pattern (factory kit, pattern level 0.8, master 0.8): %.1f LUFS integrated, peak %.2f dBFS, "
              "%.2f%% of samples above the limiter knee (-2.5 dBFS)\n",
              integratedLufs(buf), 20 * std::log10(peak), 100.0 * knee / buf.size());
  pe_destroy(e);
}

}  // namespace

extern "C" void pe_debug_disable_level_trims(int);  // test hook (engine/tables.cpp)

const char* const kKitNames[16] = {"kick", "snare", "closed hat", "open hat", "clap", "tom", "perc", "cymbal",
                                   "saw bass", "square lead", "pad (chord)", "saw poly (chord)", "square poly (chord)",
                                   "saw +12 (chord)", "sine poly2 (chord)", "square -12 (chord)"};

int main(int argc, char** argv) {
  const bool raw = argc > 1 && std::strcmp(argv[1], "--raw") == 0;
  if (argc > 1 && std::strcmp(argv[1], "--kit") == 0) {
    // Factory parts with their default sound but LEVEL 0.8: one typical note.
    for (int p = 0; p < PE_NUM_PARTS; ++p) {
      pe_engine* e = pe_create(48000);
      for (int q = 0; q < PE_NUM_PARTS; ++q) pe_set_part_param(e, q, PE_P_MUTE, q == p ? 0.0f : 1.0f);
      pe_set_part_param(e, p, PE_P_LEVEL, 0.8f);
      pe_set_step(e, p, 0, 1, p >= 8 ? 45 : 60, p >= 10 ? 48 : -1, p >= 10 ? 52 : -1, -1, 1.0f, p >= 8 ? 1.0f : 0.5f);
      pe_set_global_param(e, PE_G_BPM, 120.0f);
      pe_play(e);
      std::vector<float> buf(2 * 24000);
      for (int d = 0; d < 24000; d += 128) pe_render(e, nullptr, buf.data() + 2 * d, std::min(128, 24000 - d));
      std::printf("part %2d  %-18s %7.2f LUFS (loudest 100 ms)\n", p + 1,
                  kKitNames[p], kLoudness(buf, 0, 24000));
      pe_destroy(e);
    }
    return 0;
  }
  if (argc > 1 && std::strcmp(argv[1], "--pattern") == 0) {
    typicalPattern();
    return 0;
  }
  pe_debug_disable_level_trims(raw ? 1 : 0);
  const int sr = 48000;
  const int n = pe_table_count(PE_TABLE_OSC);
  std::printf("%-20s %4s %8s\n", "model", "cat", "LUFS");
  for (int t = 0; t < n; ++t) {
    const int cat = pe_table_category(PE_TABLE_OSC, t);
    if (cat == PE_OSC_CAT_SAMPLE || cat == PE_OSC_CAT_AUDIO_IN) continue;
    pe_engine* e = pe_create(sr);
    for (int p = 0; p < PE_NUM_PARTS; ++p) pe_set_part_param(e, p, PE_P_MUTE, p == 9 ? 0.0f : 1.0f);
    pe_set_part_param(e, 9, PE_P_OSC_TYPE, static_cast<float>(t));
    pe_set_part_param(e, 9, PE_P_FILTER_TYPE, 0.0f);
    pe_set_part_param(e, 9, PE_P_LEVEL, 0.8f);
    pe_set_part_param(e, 9, PE_P_OSC_EDIT, 0.5f);
    pe_set_part_param(e, 9, PE_P_AMP_EG, 0.0f);
    pe_set_part_param(e, 9, PE_P_DECAY, 0.5f);
    pe_note_on(e, 9, 48, 1.0f);
    const bool drum = cat <= PE_OSC_CAT_CYMBAL;
    const int frames = drum ? sr * 3 / 10 : sr / 2;
    std::vector<float> buf(2 * static_cast<size_t>(frames));
    for (int d = 0; d < frames; d += 128) pe_render(e, nullptr, buf.data() + 2 * d, std::min(128, frames - d));
    std::printf("%-20s %4d %8.2f\n", pe_table_name(PE_TABLE_OSC, t), cat, kLoudness(buf, 0, frames));
    pe_destroy(e);
  }
  return 0;
}
