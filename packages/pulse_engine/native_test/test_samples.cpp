// test_samples.cpp — user samples (alloc / commit / points / loop / reverse via
// OSC_EDIT / pitch / gain / free / garbage, replacement while playing, retire
// bound), audio input (pe_render input path, INPUT_GAIN, AUDIO_IN_THRU, input
// meter, Audio In oscillator) and capture (input + resample).
#include <cmath>
#include <vector>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {
constexpr int kSr = 48000;
constexpr int kPart = 12;

float* makeSine(pe_engine* e, int slot, int frames, int channels, float hz, float amp = 0.5f) {
  float* d = pe_sample_alloc(e, slot, frames, channels, kSr);
  REQUIRE(d != nullptr, "alloc");
  for (int i = 0; i < frames; ++i)
    for (int c = 0; c < channels; ++c) d[i * channels + c] = amp * std::sin(2.0 * M_PI * hz * i / kSr) * (c ? 0.5f : 1.0f);
  return d;
}

pe_engine* samplerEngine(int slot) {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << kPart);
  pe_set_part_param(e, kPart, PE_P_OSC_TYPE, static_cast<float>(firstOscOfCategory(PE_OSC_CAT_SAMPLE)));
  pe_set_part_param(e, kPart, PE_P_SAMPLE_SLOT, static_cast<float>(slot));
  pe_set_part_param(e, kPart, PE_P_FILTER_TYPE, 0.0f);
  pe_set_part_param(e, kPart, PE_P_OSC_EDIT, 0.5f);  // forward from start
  pe_set_part_param(e, kPart, PE_P_AMP_EG, 0.0f);
  pe_set_part_param(e, kPart, PE_P_LEVEL, 1.0f);
  pe_set_part_param(e, kPart, PE_P_PAN, 0.0f);
  pe_set_part_param(e, kPart, PE_P_VOICE_ASSIGN, 0.0f);  // Mono1: a new note restarts the sample
  return e;
}

int activeFrames(const std::vector<float>& b, float thr = 1e-3f) {
  int last = -1;
  for (size_t i = 0; i < b.size() / 2; ++i)
    if (std::fabs(b[2 * i]) > thr) last = static_cast<int>(i);
  return last + 1;
}

double zeroCrossHz(const std::vector<float>& b, size_t from, size_t to) {
  int zc = 0;
  for (size_t i = from + 1; i < to; ++i) zc += (b[2 * (i - 1)] < 0.0f) != (b[2 * i] < 0.0f) ? 1 : 0;
  return zc / 2.0 / (static_cast<double>(to - from) / kSr);
}

void testPlayback() {
  pe_engine* e = samplerEngine(3);
  makeSine(e, 3, 24000, 1, 440.0f);
  pe_note_on(e, kPart, 60, 1.0f);
  CHECK(analyze(render(e, 4800)).peak < 1e-6f, "uncommitted sample is silent");
  CHECK(pe_sample_commit(e, 3) == PE_OK, "commit");
  pe_note_on(e, kPart, 60, 1.0f);
  auto b = render(e, kSr);
  const int len = activeFrames(b);
  CHECK(std::abs(len - 24000) < 600, "one-shot plays the whole sample once (%d frames)", len);
  CHECK(std::fabs(zeroCrossHz(b, 1000, 20000) - 440.0) < 5.0, "root pitch (%f Hz)", zeroCrossHz(b, 1000, 20000));
  const float pk = analyze(b).peak;
  CHECK(pk > 0.3f && pk < 0.7f, "level (peak %f)", pk);
  CHECK(pulse::internal::coreOf(e)->part(kPart).activeVoices() == 0, "one-shot voice ended");
  // Pitch by note (octave up -> 880 Hz, half the length).
  pe_note_on(e, kPart, 72, 1.0f);
  b = render(e, kSr);
  CHECK(std::fabs(zeroCrossHz(b, 1000, 10000) - 880.0) < 10.0, "note pitch (%f)", zeroCrossHz(b, 1000, 10000));
  CHECK(std::abs(activeFrames(b) - 12000) < 600, "octave up: half length");
  // Gain +12 dB.
  pe_set_part_param(e, kPart, PE_P_SAMPLE_GAIN, 6.0f);
  pe_set_part_param(e, kPart, PE_P_LEVEL, 0.25f);
  pe_note_on(e, kPart, 60, 1.0f);
  b = render(e, 12000);
  CHECK(std::fabs(analyze(b, 2 * 5000, 2 * 11000).peak / (pk * 0.25f) - 2.0f) < 0.15f, "sample gain +6 dB (%f)",
        analyze(b, 2 * 5000, 2 * 11000).peak / (pk * 0.25f));
  pe_set_part_param(e, kPart, PE_P_SAMPLE_GAIN, 0.0f);
  pe_set_part_param(e, kPart, PE_P_LEVEL, 1.0f);
  render(e, kSr);
  // Points: start/end.
  pe_sample_set_points(e, 3, 6000, 12000, -1, 60);
  pe_note_on(e, kPart, 60, 1.0f);
  b = render(e, kSr);
  CHECK(std::abs(activeFrames(b) - 6000) < 300, "start/end points (%d)", activeFrames(b));
  // Loop: sustains while held, stops after note off.
  pe_sample_set_points(e, 3, 0, 24000, 12000, 60);
  pe_note_on(e, kPart, 60, 1.0f);
  b = render(e, kSr * 2);
  CHECK(analyze(b, 2 * 90000, 2 * 96000).peak > 0.3f, "looping beyond the sample length");
  pe_note_off(e, kPart, -1);  // (all held live notes; mono would fall back to an older held one)
  render(e, kSr);
  CHECK(analyze(render(e, 4800)).peak < 1e-4f, "loop ends after note off");
  // Reverse (OSC_EDIT < 0.5): starts near the end, plays backwards.
  pe_sample_set_points(e, 3, 0, 0, -1, 60);
  float* d = makeSine(e, 4, 24000, 2, 440.0f);
  for (int i = 0; i < 24000; ++i) d[2 * i] = d[2 * i + 1] = static_cast<float>(i) / 24000.0f * 0.8f;  // ramp up
  pe_sample_commit(e, 4);
  pe_set_part_param(e, kPart, PE_P_SAMPLE_SLOT, 4.0f);
  pe_set_part_param(e, kPart, PE_P_OSC_EDIT, 0.0f);
  pe_note_on(e, kPart, 60, 1.0f);
  b = render(e, 24000);
  CHECK(std::fabs(b[2 * 1000]) > std::fabs(b[2 * 20000]) * 2.0f, "reverse playback (ramp down %f -> %f)", b[2 * 1000],
        b[2 * 20000]);
  pe_destroy(e);
}

void testReplaceFreeAndGarbage() {
  pe_engine* e = samplerEngine(0);
  pulse::Engine* c = pulse::internal::coreOf(e);
  makeSine(e, 0, kSr * 2, 1, 220.0f);
  pe_sample_commit(e, 0);
  pe_note_on(e, kPart, 60, 1.0f);
  render(e, 4800);
  CHECK(c->part(kPart).activeVoices() == 1, "playing");
  // Replace while playing: old voice fades, buffer retired, freed by GC.
  makeSine(e, 0, kSr, 1, 330.0f);
  CHECK(pe_sample_commit(e, 0) == PE_OK, "replace commit");
  const auto b = render(e, 960);
  CHECK(maxDelta(b, 0, 960) < 0.1f, "replacement fades the old voice (no click)");
  render(e, 960);
  CHECK(c->part(kPart).activeVoices() == 0, "old voice gone");
  CHECK(c->outstandingSampleBuffers() == 2, "two buffers outstanding before GC");
  pe_collect_garbage(e);
  CHECK(c->outstandingSampleBuffers() == 1, "retired buffer freed (%d)", c->outstandingSampleBuffers());
  pe_sample_free(e, 0);
  render(e, 1024);
  pe_collect_garbage(e);
  CHECK(c->outstandingSampleBuffers() == 0, "free + GC releases everything");
  pe_note_on(e, kPart, 60, 1.0f);
  const auto fb = render(e, 4800);  // only the output stage's DC-blocker residue of the faded voice
  CHECK(analyze(fb).peak < 1e-3f && std::fabs(fb[fb.size() - 2]) < 1e-5f, "freed slot is silent");
  // Re-alloc replaces an uncommitted buffer (no leak under ASan).
  makeSine(e, 1, 1000, 1, 100.0f);
  makeSine(e, 1, 2000, 1, 100.0f);
  // Flood: many commits without rendering hit the outstanding bound, never the audio thread.
  int ok = 0, full = 0;
  for (int i = 0; i < 1700; ++i) {
    makeSine(e, i % PE_MAX_SAMPLES, 64, 1, 100.0f);
    const int r = pe_sample_commit(e, i % PE_MAX_SAMPLES);
    if (r == PE_OK) ++ok;
    else if (r == PE_ERR_QUEUE_FULL) ++full;
  }
  CHECK(ok == 1536 && full == 164, "outstanding bound (ok %d full %d)", ok, full);
  for (int i = 0; i < 10; ++i) {
    render(e, 1024);
    pe_collect_garbage(e);
  }
  CHECK(c->outstandingSampleBuffers() == PE_MAX_SAMPLES, "only live slots remain (%d)", c->outstandingSampleBuffers());
  makeSine(e, 5, 64, 1, 100.0f);
  CHECK(pe_sample_commit(e, 5) == PE_OK, "commits work again");
  pe_destroy(e);  // frees live + staged + in-flight buffers (ASan checks)
}

std::vector<float> sineInput(int frames, float hz, float amp) {
  std::vector<float> in(2 * static_cast<size_t>(frames));
  for (int i = 0; i < frames; ++i) in[2 * i] = in[2 * i + 1] = amp * std::sin(2.0 * M_PI * hz * i / kSr);
  return in;
}

void testInput() {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 0);
  const auto in = sineInput(kSr, 1000.0f, 0.5f);
  auto out = render(e, kSr / 2, 128, in.data());
  CHECK(analyze(out).peak < 1e-6f, "input not monitored by default");
  CHECK(std::fabs(pe_get_input_level(e) - 0.5f) < 0.01f, "input meter (%f)", pe_get_input_level(e));
  pe_set_global_param(e, PE_G_AUDIO_IN_THRU, 1.0f);
  pe_set_global_param(e, PE_G_INPUT_GAIN, 1.2f);
  out = render(e, kSr / 2, 128, in.data() + kSr);
  const float pk = analyze(out, 2 * 4800).peak;
  CHECK(std::fabs(pk - 0.6f * 0.92f) < 0.1f, "thru with gain (peak %f)", pk);
  CHECK(std::fabs(pe_get_input_level(e) - 0.6f) < 0.02f, "meter post gain (%f)", pe_get_input_level(e));
  pe_destroy(e);
  // Audio In oscillator.
  e = pe_create(kSr);
  muteAllBut(e, 1u << kPart);
  pe_set_part_param(e, kPart, PE_P_OSC_TYPE, static_cast<float>(firstOscOfCategory(PE_OSC_CAT_AUDIO_IN)));
  pe_set_part_param(e, kPart, PE_P_FILTER_TYPE, 0.0f);
  pe_set_part_param(e, kPart, PE_P_AMP_EG, 0.0f);
  pe_note_on(e, kPart, 60, 1.0f);
  out = render(e, kSr / 2, 128, in.data());
  CHECK(analyze(out, 2 * 4800).rms > 0.05, "audio-in oscillator passes the input (rms %f)", analyze(out, 2 * 4800).rms);
  CHECK(std::fabs(zeroCrossHz(out, 4800, 20000) - 1000.0) < 10.0, "at the input frequency");
  pe_destroy(e);
}

void testCapture() {
  // Input capture, mono + stereo.
  for (int ch = 1; ch <= 2; ++ch) {
    pe_engine* e = pe_create(kSr);
    auto in = sineInput(20000, 500.0f, 0.4f);
    for (int i = 0; i < 20000; ++i) in[2 * i + 1] *= 0.5f;
    CHECK(pe_capture_start(e, PE_CAPTURE_INPUT, ch, 10000) == PE_OK, "capture start");
    CHECK(pe_get_capture_state(e) == 1, "recording");
    CHECK(pe_capture_start(e, PE_CAPTURE_INPUT, ch, 10) == PE_ERR_STATE, "no second capture while recording");
    std::vector<float> tmp(2 * 10000);
    CHECK(pe_capture_read(e, tmp.data(), 10000) == PE_ERR_STATE, "read while recording");
    render(e, 6000, 128, in.data());
    CHECK(pe_get_capture_frames(e) == 6000 && pe_get_capture_state(e) == 1, "frames so far (%d)", pe_get_capture_frames(e));
    render(e, 6000, 128, in.data() + 12000);
    CHECK(pe_get_capture_state(e) == 2 && pe_get_capture_frames(e) == 10000, "stops at max frames");
    const int n = pe_capture_read(e, tmp.data(), 10000);
    CHECK(n == 10000, "read %d", n);
    bool exact = true;
    for (int i = 0; i < n; ++i) {
      const float l = in[2 * i], r = in[2 * i + 1];
      if (ch == 1) exact = exact && std::fabs(tmp[i] - 0.5f * (l + r)) < 1e-6f;
      else exact = exact && tmp[2 * i] == l && tmp[2 * i + 1] == r;
    }
    CHECK(exact, "captured input equals the input (ch %d)", ch);
    CHECK(pe_capture_read(e, tmp.data(), 5) == 5, "partial read");
    pe_destroy(e);
  }
  // Resample: equals the engine output; stop early.
  pe_engine* e = pe_create(kSr);
  step1(e, 0, 0, 60);
  step1(e, 8, 2, 48);
  pe_play(e);
  pe_capture_start(e, PE_CAPTURE_RESAMPLE, 2, kSr);
  const auto out = render(e, 30000, 256);
  pe_capture_stop(e);
  CHECK(pe_get_capture_state(e) == 1, "stop takes effect at the next block");
  render(e, 64);
  CHECK(pe_get_capture_state(e) == 2 && pe_get_capture_frames(e) == 30000, "stopped after 30000 frames (%d)",
        pe_get_capture_frames(e));
  std::vector<float> cap(2 * kSr);
  const int n = pe_capture_read(e, cap.data(), kSr);
  bool same = n == 30000;
  for (int i = 0; i < 2 * n && same; ++i) same = cap[i] == out[i];
  CHECK(same, "resample capture equals the master output");
  CHECK(analyze(out).peak > 0.1f, "something was captured");
  // A new capture replaces the old buffer.
  CHECK(pe_capture_start(e, PE_CAPTURE_RESAMPLE, 1, 100) == PE_OK, "restart");
  render(e, 256);
  CHECK(pe_capture_read(e, cap.data(), 1000) == 100, "second capture");
  pe_destroy(e);
}

}  // namespace

int main() {
  testPlayback();
  testReplaceFreeAndGarbage();
  testInput();
  testCapture();
  return finish("test_samples");
}
