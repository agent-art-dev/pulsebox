// test_common.h — tiny assertion helpers (no external framework).
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "pulse_engine.h"

static int g_failures = 0;

#define CHECK(cond, ...)                                                    \
  do {                                                                      \
    if (!(cond)) {                                                          \
      std::fprintf(stderr, "%s:%d: CHECK failed: %s\n    ", __FILE__,      \
                   __LINE__, #cond);                                        \
      std::fprintf(stderr, __VA_ARGS__);                                    \
      std::fprintf(stderr, "\n");                                           \
      ++g_failures;                                                         \
    }                                                                       \
  } while (0)

#define REQUIRE(cond, ...)                                                  \
  do {                                                                      \
    CHECK(cond, __VA_ARGS__);                                               \
    if (!(cond)) std::exit(1);                                              \
  } while (0)

inline int finish(const char* name) {
  if (g_failures == 0) {
    std::printf("[PASS] %s\n", name);
    return 0;
  }
  std::printf("[FAIL] %s: %d check(s) failed\n", name, g_failures);
  return 1;
}

struct Stats {
  float peak = 0.0f;
  double rms = 0.0;
  bool finite = true;
};

inline Stats analyze(const std::vector<float>& buf, size_t begin = 0, size_t end = SIZE_MAX) {
  Stats s;
  if (end > buf.size()) end = buf.size();
  double sum = 0.0;
  for (size_t i = begin; i < end; ++i) {
    const float v = buf[i];
    if (!std::isfinite(v)) s.finite = false;
    const float a = std::fabs(v);
    if (a > s.peak) s.peak = a;
    sum += static_cast<double>(v) * v;
  }
  s.rms = end > begin ? std::sqrt(sum / static_cast<double>(end - begin)) : 0.0;
  return s;
}

/// Renders `frames` stereo frames in chunks of `block` and returns them
/// interleaved. `in` (optional) is interleaved stereo input of >= frames.
inline std::vector<float> render(pe_engine* e, int frames, int block = 256, const float* in = nullptr) {
  std::vector<float> out(static_cast<size_t>(frames) * 2);
  int done = 0;
  while (done < frames) {
    const int n = std::min(block, frames - done);
    pe_render(e, in ? in + 2 * done : nullptr, out.data() + 2 * done, n);
    done += n;
  }
  return out;
}

/// Silences all parts except `keep` (bit mask).
inline void muteAllBut(pe_engine* e, unsigned keep) {
  for (int p = 0; p < PE_NUM_PARTS; ++p) pe_set_part_param(e, p, PE_P_MUTE, (keep >> p) & 1u ? 0.0f : 1.0f);
}

/// Simple step helper: single note.
inline int32_t step1(pe_engine* e, int part, int step, int note, float vel = 1.0f, float gate = 0.5f) {
  return pe_set_step(e, part, step, 1, note, -1, -1, -1, vel, gate);
}

/// Max |x[i] - x[i-1]| over a channel of an interleaved buffer (click proxy).
inline float maxDelta(const std::vector<float>& st, size_t fromFrame, size_t toFrame, int ch = 0) {
  float m = 0.0f;
  for (size_t i = std::max<size_t>(fromFrame, 1); i < toFrame && 2 * i + 1 < st.size(); ++i)
    m = std::max(m, std::fabs(st[2 * i + ch] - st[2 * (i - 1) + ch]));
  return m;
}

inline int findOsc(const char* name) {
  for (int i = 0; i < pe_table_count(PE_TABLE_OSC); ++i)
    if (std::string(pe_table_name(PE_TABLE_OSC, i)) == name) return i;
  return -1;
}
inline int firstOscOfCategory(int cat) {
  for (int i = 0; i < pe_table_count(PE_TABLE_OSC); ++i)
    if (pe_table_category(PE_TABLE_OSC, i) == cat) return i;
  return -1;
}
