// test_sequencer.cpp — sample-accurate timing: beats (16th/32nd/triplets),
// swing (+/-), groove templates (timing + velocity), 64-step length wrap,
// gates and ties, step jump order, pattern double buffer (commit at loop end,
// sample-accurate), loop count / pending readouts, tempo changes, metronome.
#include <vector>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {

constexpr int kSr = 48000;

pe_engine* make(unsigned keepMask = 1u) {
  pe_engine* e = pe_create(kSr);
  REQUIRE(e != nullptr, "pe_create failed");
  muteAllBut(e, keepMask);
  return e;
}

std::vector<pulse::TriggerEvent> triggersOf(pe_engine* e, int part) {
  std::vector<pulse::TriggerEvent> v;
  const pulse::TriggerLog& log = pulse::internal::coreOf(e)->triggerLog();
  for (int i = 0; i < log.size(); ++i)
    if (log[i].part == part) v.push_back(log[i]);
  return v;
}

/// Onsets = first frame with |x| > thr after >= minGap quiet frames.
std::vector<long> detectOnsets(const std::vector<float>& st, long minGap, float thr = 1e-3f) {
  std::vector<long> on;
  long quiet = minGap;
  const long frames = static_cast<long>(st.size() / 2);
  for (long i = 0; i < frames; ++i) {
    const float a = std::max(std::fabs(st[2 * i]), std::fabs(st[2 * i + 1]));
    if (a > thr && quiet >= minGap) on.push_back(i);
    quiet = a < thr ? quiet + 1 : 0;
  }
  return on;
}

void expectFrames(pe_engine* e, int part, const std::vector<double>& want, const char* what) {
  const auto t = triggersOf(e, part);
  CHECK(t.size() >= want.size(), "%s: %zu triggers, want >= %zu", what, t.size(), want.size());
  for (size_t i = 0; i < want.size() && i < t.size(); ++i) {
    const double w = std::ceil(want[i] - 1e-9);
    CHECK(std::fabs(static_cast<double>(t[i].frame) - w) <= 1.0, "%s: trigger %zu at %lld, want %.1f", what, i,
          (long long)t[i].frame, want[i]);
  }
}

void testFourOnTheFloor(int block) {
  pe_engine* e = make();
  pe_set_part_param(e, 0, PE_P_DECAY, 0.0f);  // short kick so the gaps are silent
  for (int s : {0, 4, 8, 12}) step1(e, 0, s, 60);
  pe_play(e);
  const auto buf = render(e, 2 * 96000, block);
  std::vector<double> want;
  for (int i = 0; i < 8; ++i) want.push_back(i * 24000.0);
  expectFrames(e, 0, want, "four on the floor");
  const auto t = triggersOf(e, 0);
  for (size_t i = 0; i < t.size() && i < 8; ++i) CHECK(t[i].step == static_cast<int>((i % 4) * 4), "step index");
  const auto on = detectOnsets(buf, 4000);
  CHECK(on.size() == 8, "block=%d: 8 audible onsets, got %zu", block, on.size());
  for (size_t i = 0; i < on.size() && i < 8; ++i)
    CHECK(std::labs(on[i] - static_cast<long>(i) * 24000) <= 8, "block=%d onset %zu at %ld", block, i, on[i]);
  pe_destroy(e);
}

void testBeats() {
  const double quarter = 24000.0;  // 120 BPM @ 48 kHz
  const double div[4] = {4, 8, 3, 6};
  for (int beat = 0; beat < 4; ++beat) {
    pe_engine* e = make();
    pe_set_global_param(e, PE_G_BEAT, static_cast<float>(beat));
    for (int s = 0; s < 16; ++s) step1(e, 0, s, 60);
    pe_play(e);
    render(e, 100000, 128);
    std::vector<double> want;
    const double S = quarter / div[beat];
    for (int i = 0; i < 12; ++i) want.push_back(i * S);
    expectFrames(e, 0, want, "beat");
    pe_destroy(e);
  }
}

void testSwing(float swing) {
  pe_engine* e = make();
  pe_set_global_param(e, PE_G_SWING, swing);
  for (int s = 0; s < 16; ++s) step1(e, 0, s, 60);
  pe_play(e);
  render(e, 2 * 96000, 200);
  std::vector<double> want;
  for (int k = 0; k < 32; ++k) want.push_back(k * 6000.0 + ((k & 1) ? swing * 6000.0 : 0.0));
  expectFrames(e, 0, want, swing > 0 ? "swing +" : "swing -");
  pe_destroy(e);
}

void testGroove() {
  // Template 1 = "Shuffle": odd steps +0.33 of a step, velocity 1 / .8 / .95 / .8.
  pe_engine* e = make();
  pe_set_global_param(e, PE_G_GROOVE_TYPE, 1.0f);
  pe_set_global_param(e, PE_G_GROOVE_DEPTH, 1.0f);
  for (int s = 0; s < 16; ++s) step1(e, 0, s, 60, 1.0f);
  pe_play(e);
  render(e, 96000, 256);
  const auto& g = pulse::grooveTemplate(1);
  std::vector<double> want;
  for (int k = 0; k < 16; ++k) want.push_back(k * 6000.0 + g.offset[k] * 6000.0);
  expectFrames(e, 0, want, "groove timing");
  const auto t = triggersOf(e, 0);
  for (int k = 0; k < 16 && k < static_cast<int>(t.size()); ++k)
    CHECK(std::fabs(t[k].velocity - g.velocity[k]) < 1e-5f, "groove velocity step %d: %f vs %f", k, t[k].velocity,
          g.velocity[k]);
  pe_destroy(e);
  // Depth 0.5 halves offsets; groove + swing add up.
  e = make();
  pe_set_global_param(e, PE_G_GROOVE_TYPE, 1.0f);
  pe_set_global_param(e, PE_G_GROOVE_DEPTH, 0.5f);
  pe_set_global_param(e, PE_G_SWING, 0.1f);
  for (int s = 0; s < 4; ++s) step1(e, 0, s, 60);
  pe_play(e);
  render(e, 30000, 256);
  expectFrames(e, 0, {0.0, 6000.0 + (0.5 * 0.33 + 0.1) * 6000.0, 12000.0, 18000.0 + (0.5 * 0.33 + 0.1) * 6000.0},
               "groove depth + swing");
  pe_destroy(e);
}

void testLength() {
  pe_engine* e = make();
  pe_set_global_param(e, PE_G_LENGTH, 64.0f);
  step1(e, 0, 0, 60);
  step1(e, 0, 63, 60);
  pe_play(e);
  render(e, 2 * 64 * 6000 + 100, 256);
  expectFrames(e, 0, {0.0, 63 * 6000.0, 64 * 6000.0, 127 * 6000.0, 128 * 6000.0}, "64-step wrap");
  CHECK(pe_get_loop_count(e) == 2, "loop count after two 64-step loops: %d", pe_get_loop_count(e));
  pe_destroy(e);
  e = make();
  pe_set_global_param(e, PE_G_LENGTH, 5.0f);
  step1(e, 0, 0, 60);
  step1(e, 0, 7, 60);  // beyond length: never plays
  pe_play(e);
  render(e, 3 * 5 * 6000 + 10, 256);
  expectFrames(e, 0, {0.0, 30000.0, 60000.0, 90000.0}, "length 5");
  CHECK(triggersOf(e, 0).size() == 4, "steps beyond length never fire");
  CHECK(pe_get_loop_count(e) == 3, "loop count 3: %d", pe_get_loop_count(e));
  pe_destroy(e);
}

void testGatesAndTies() {
  pe_engine* e = make(1u << 8);  // saw bass
  pe_set_part_param(e, 8, PE_P_AMP_EG, 0.0f);  // gate envelope
  pe_set_part_param(e, 8, PE_P_GLIDE, 0.0f);
  step1(e, 8, 0, 48, 1.0f, 0.25f);   // released after 1500 samples
  step1(e, 8, 2, 50, 1.0f, 1.0f);    // tie into step 3
  step1(e, 8, 3, 50, 1.0f, 0.5f);    // same note: continues legato
  pulse::Engine* c = pulse::internal::coreOf(e);
  pe_play(e);
  render(e, 1400, 100);
  auto heldVoices = [&] {
    int n = 0;
    for (int i = 0; i < pulse::kVoicesPerPart; ++i) n += (c->part(8).voice(i).active && c->part(8).voice(i).gate) ? 1 : 0;
    return n;
  };
  CHECK(heldVoices() == 1, "gate open at 1400");
  render(e, 200, 100);
  CHECK(heldVoices() == 0, "gate closed after 0.25 step");
  render(e, 12000 - 1600 + 100, 100);  // into step 2
  uint32_t age = 0;
  for (int i = 0; i < pulse::kVoicesPerPart; ++i)
    if (c->part(8).voice(i).gate) age = c->part(8).voice(i).age;
  render(e, 6000, 100);  // step 3 (tied, same note)
  int held = 0;
  for (int i = 0; i < pulse::kVoicesPerPart; ++i)
    if (c->part(8).voice(i).gate) {
      ++held;
      CHECK(c->part(8).voice(i).age == age, "tied note continues without retrigger");
    }
  CHECK(held == 1, "one held voice during tie");
  render(e, 3100, 100);
  CHECK(heldVoices() == 0, "released after step 3 gate");
  pe_destroy(e);
}

void testStepJump() {
  pe_engine* e = make();
  for (int s = 0; s < 16; ++s) step1(e, 0, s, 60);
  pe_play(e);
  render(e, 6000 * 3 + 10, 128);  // steps 0,1,2,3 fired
  pe_set_step_jump(e, (1 << 5) | (1 << 9) | (1 << 2), 0);
  render(e, 6000 * 6, 128);
  pe_set_step_jump(e, 0, 0);
  render(e, 6000 * 3, 128);
  const auto t = triggersOf(e, 0);
  std::vector<int> steps;
  for (const auto& x : t) steps.push_back(x.step);
  const std::vector<int> want = {0, 1, 2, 3, 5, 9, 2, 5, 9, 2, 3, 4, 5};
  CHECK(steps.size() >= want.size(), "jump: %zu triggers", steps.size());
  for (size_t i = 0; i < want.size() && i < steps.size(); ++i)
    CHECK(steps[i] == want[i], "jump order [%zu] = %d, want %d", i, steps[i], want[i]);
  for (size_t i = 0; i < want.size() && i < t.size(); ++i)
    CHECK(std::llabs(t[i].frame - static_cast<long long>(i) * 6000) <= 1, "jump keeps the step rate (%zu)", i);
  // Upper 32 bits.
  pe_destroy(e);
  e = make();
  pe_set_global_param(e, PE_G_LENGTH, 64.0f);
  step1(e, 0, 40, 60);
  step1(e, 0, 50, 60);
  pe_set_step_jump(e, 0, (1 << 8) | (1 << 18));
  pe_play(e);
  render(e, 6000 * 3, 128);
  const auto t2 = triggersOf(e, 0);
  CHECK(t2.size() == 3 && t2[0].step == 40 && t2[1].step == 50 && t2[2].step == 40, "jump high mask (steps 40,50)");
  pe_destroy(e);
}

void testCommitAtLoopEnd(int block) {
  pe_engine* e = make(0x3u);
  step1(e, 0, 0, 60);  // active: kick on 0 only
  pe_play(e);
  render(e, 30000, block);  // mid-loop
  pe_set_edit_target(e, PE_TARGET_PENDING);
  pe_clear_pattern(e);
  pe_set_part_param(e, 0, PE_P_MUTE, 1.0f);
  pe_set_part_param(e, 1, PE_P_MUTE, 0.0f);
  for (int p = 2; p < 16; ++p) pe_set_part_param(e, p, PE_P_MUTE, 1.0f);
  step1(e, 1, 0, 60);  // pending: snare on 0, length 8, 132 BPM
  step1(e, 1, 4, 60);
  pe_set_global_param(e, PE_G_LENGTH, 8.0f);
  pe_set_global_param(e, PE_G_BPM, 132.0f);
  pe_set_edit_target(e, PE_TARGET_ACTIVE);
  pe_commit_pending(e, PE_COMMIT_AT_LOOP_END);
  render(e, block, block);
  CHECK(pe_get_pending_state(e) == 1, "pending state while waiting");
  CHECK(triggersOf(e, 1).empty(), "pending pattern not audible before the loop end");
  render(e, 96000 - 30000 - block + 100, block);
  CHECK(pe_get_pending_state(e) == 0, "pending cleared after commit");
  const auto snare = triggersOf(e, 1);
  CHECK(!snare.empty() && snare[0].frame == 96000, "block=%d: first pending step exactly at loop end (frame %lld)", block,
        snare.empty() ? -1LL : (long long)snare[0].frame);
  CHECK(triggersOf(e, 0).size() == 1, "old pattern's kick did not fire again");
  CHECK(pe_get_loop_count(e) == 1, "loop count 1");
  // New tempo + length from the committed pattern.
  render(e, 60000, block);
  const auto s2 = triggersOf(e, 1);
  const double S = 48000.0 * 60.0 / 132.0 / 4.0;
  CHECK(s2.size() >= 3 && std::fabs(static_cast<double>(s2[1].frame - 96000) - 4 * S) <= 1.0, "new tempo applies");
  CHECK(s2.size() >= 3 && std::fabs(static_cast<double>(s2[2].frame - 96000) - 8 * S) <= 1.0, "new length 8 applies");
  pe_destroy(e);
}

void testCommitNowAndEditIsolation() {
  pe_engine* e = make(0x3u);
  step1(e, 0, 0, 60);
  pe_play(e);
  render(e, 1000);
  pe_set_edit_target(e, PE_TARGET_PENDING);
  step1(e, 1, 2, 60);
  pe_set_part_param(e, 0, PE_P_LEVEL, 0.1f);
  pe_set_edit_target(e, PE_TARGET_ACTIVE);
  render(e, 20000);
  CHECK(triggersOf(e, 1).empty(), "edits to PENDING do not play");
  const pulse::Engine* c = pulse::internal::coreOf(e);
  CHECK(c->activePattern().part[0][PE_P_LEVEL] != 0.1f && c->pendingPattern().part[0][PE_P_LEVEL] == 0.1f,
        "pending param stored separately");
  pe_commit_pending(e, PE_COMMIT_NOW);
  render(e, 100);
  CHECK(c->activePattern().part[0][PE_P_LEVEL] == 0.1f, "commit now copies pending -> active");
  CHECK(c->pendingPattern().steps[1][2].on, "pending keeps its content after commit");
  render(e, 96000);
  CHECK(!triggersOf(e, 1).empty(), "committed step plays");
  // Stopped: loop-end commit applies immediately.
  pe_stop(e);
  pe_set_edit_target(e, PE_TARGET_PENDING);
  pe_set_global_param(e, PE_G_BPM, 90.0f);
  pe_set_edit_target(e, PE_TARGET_ACTIVE);
  pe_commit_pending(e, PE_COMMIT_AT_LOOP_END);
  render(e, 64);
  CHECK(c->activePattern().global[PE_G_BPM] == 90.0f && pe_get_pending_state(e) == 0, "stopped: commit immediately");
  pe_destroy(e);
}

void testTempoChange() {
  pe_engine* e = make();
  for (int s = 0; s < 16; ++s) step1(e, 0, s, 60);
  pe_play(e);
  render(e, 3000, 1000);  // half-way into step 0
  pe_set_global_param(e, PE_G_BPM, 60.0f);  // step = 12000: remaining half -> 6000
  render(e, 30000, 1000);
  expectFrames(e, 0, {0.0, 3000.0 + 6000.0, 9000.0 + 12000.0}, "tempo change keeps proportion");
  pe_destroy(e);
}

void testMetronome() {
  pe_engine* e = make(0u);
  pe_set_global_param(e, PE_G_METRONOME, 1.0f);
  pe_set_global_param(e, PE_G_METRONOME_LEVEL, 1.0f);
  pe_play(e);
  const auto buf = render(e, 24000 * 5, 333);
  const auto on = detectOnsets(buf, 4000, 1e-3f);
  CHECK(on.size() == 5, "5 clicks in 5 quarters (%zu)", on.size());
  for (size_t i = 0; i < on.size() && i < 5; ++i)
    CHECK(std::labs(on[i] - static_cast<long>(i) * 24000) <= 2, "click %zu at %ld", i, on[i]);
  auto peakAt = [&](long f) {
    float p = 0;
    for (long i = f; i < f + 1500; ++i) p = std::max(p, std::fabs(buf[2 * i]));
    return p;
  };
  if (on.size() == 5) CHECK(peakAt(on[0]) > peakAt(on[1]) * 1.2f && peakAt(on[4]) > peakAt(on[3]) * 1.2f, "accent on bar start");
  CHECK(peakAt(on.empty() ? 0 : on[0]) <= 0.51f, "click level bounded");
  pe_set_global_param(e, PE_G_METRONOME, 0.0f);
  const auto quiet = render(e, 48000);
  CHECK(analyze(quiet).peak < 1e-4f, "metronome off");
  pe_stop(e);
  pe_set_global_param(e, PE_G_METRONOME, 1.0f);
  CHECK(analyze(render(e, 48000)).peak < 1e-3f, "no click while stopped");
  pe_destroy(e);
}

void testMuteAndStop() {
  pe_engine* e = make(0x1u);
  for (int s = 0; s < 16; ++s) step1(e, 0, s, 60);
  pe_play(e);
  render(e, 12000);
  CHECK(pe_get_current_step(e) == 1, "current step 1 (%d)", pe_get_current_step(e));
  pe_set_part_param(e, 0, PE_P_MUTE, 1.0f);
  const size_t before = triggersOf(e, 0).size();
  render(e, 30000);
  CHECK(triggersOf(e, 0).size() == before, "muted part does not trigger");
  pe_stop(e);
  render(e, 64);
  CHECK(pe_get_current_step(e) == -1 && pe_is_playing(e) == 0, "stopped");
  pe_destroy(e);
}

}  // namespace

int main() {
  for (int block : {64, 256, 1000}) testFourOnTheFloor(block);
  testBeats();
  testSwing(0.5f);
  testSwing(-0.5f);
  testGroove();
  testLength();
  testGatesAndTies();
  testStepJump();
  for (int block : {128, 256, 999}) testCommitAtLoopEnd(block);
  testCommitNowAndEditIsolation();
  testTempoChange();
  testMetronome();
  testMuteAndStop();
  return finish("test_sequencer");
}
