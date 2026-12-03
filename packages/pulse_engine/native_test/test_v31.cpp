// test_v31.cpp — v3.1 sequencer features: per-part length (polymeter), step
// chance, step conditions (A:B, 1ST, FILL) and micro timing (late / early).
#include <vector>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {

constexpr int kSr = 48000;
constexpr double kStep = 6000.0;  // 120 BPM, 16th

pe_engine* make() {
  pe_engine* e = pe_create(kSr);
  REQUIRE(e != nullptr, "pe_create failed");
  muteAllBut(e, 1u);
  pe_set_part_param(e, 0, PE_P_DECAY, 0.0f);
  return e;
}

std::vector<pulse::TriggerEvent> trig(pe_engine* e) {
  std::vector<pulse::TriggerEvent> v;
  const pulse::TriggerLog& log = pulse::internal::coreOf(e)->triggerLog();
  for (int i = 0; i < log.size(); ++i)
    if (log[i].part == 0) v.push_back(log[i]);
  return v;
}

int32_t flags(int chance, int cond, int micro) {  // pe_set_step `on` (v3.1)
  return static_cast<int32_t>((chance >= 100 ? 1 : chance + 1) | (cond << 8) | ((micro & 0xf) << 12));
}

void setStep(pe_engine* e, int s, int32_t on) { pe_set_step(e, 0, s, on, 60, -1, -1, -1, 0.9f, 0.5f); }

void testPolymeter() {
  pe_engine* e = make();
  setStep(e, 0, 1);
  pe_set_part_param(e, 0, PE_P_PART_LENGTH, 3.0f);
  pe_play(e);
  render(e, static_cast<int>(kStep * 32));
  const auto t = trig(e);
  CHECK(t.size() >= 10, "3-step part over 32 steps: %zu triggers", t.size());
  for (size_t i = 0; i < t.size() && i < 10; ++i)
    CHECK(std::fabs(static_cast<double>(t[i].frame) - 3.0 * kStep * static_cast<double>(i)) <= 1.0,
          "polymeter trigger %zu at %lld", i, (long long)t[i].frame);
  // back to the pattern length
  pe_destroy(e);
  e = make();
  setStep(e, 0, 1);
  pe_play(e);
  render(e, static_cast<int>(kStep * 32));
  CHECK(trig(e).size() == 2, "length 0 follows the 16-step pattern (%zu)", trig(e).size());
  pe_destroy(e);
}

void testChance() {
  std::vector<long long> first;
  for (int run = 0; run < 2; ++run) {
    pe_engine* e = make();
    for (int s = 0; s < 16; ++s) setStep(e, s, flags(50, 0, 0));
    pe_play(e);
    render(e, static_cast<int>(kStep * 400));
    const auto t = trig(e);
    CHECK(t.size() > 140 && t.size() < 260, "50 %% chance: %zu of 400", t.size());
    std::vector<long long> fr;
    for (const auto& x : t) fr.push_back(x.frame);
    if (run == 0) first = fr;
    else CHECK(fr == first, "chance is deterministic per PLAY");
    pe_destroy(e);
  }
  pe_engine* e = make();
  setStep(e, 0, flags(100, 0, 0));
  pe_play(e);
  render(e, static_cast<int>(kStep * 64));
  CHECK(trig(e).size() == 4, "100 %% always plays");
  pe_destroy(e);
}

void testConditions() {
  struct Case { int cond; std::vector<int> loops; };
  const Case cases[] = {{1, {0, 2, 4}}, {2, {1, 3, 5}}, {3, {0, 3}}, {9, {3}}, {10, {0}}, {11, {1, 2, 3, 4, 5}}};
  for (const Case& c : cases) {
    pe_engine* e = make();
    setStep(e, 0, flags(100, c.cond, 0));
    pe_play(e);
    render(e, static_cast<int>(kStep * 16 * 6 - 10));
    const auto t = trig(e);
    std::vector<int> got;
    for (const auto& x : t) got.push_back(static_cast<int>(std::lround(static_cast<double>(x.frame) / (16 * kStep))));
    CHECK(got == c.loops, "condition %d: %zu loops", c.cond, got.size());
    pe_destroy(e);
  }
  pe_engine* e = make();
  setStep(e, 0, flags(100, 12, 0));  // FILL
  setStep(e, 8, flags(100, 13, 0));  // !FILL
  pe_play(e);
  render(e, static_cast<int>(kStep * 16));
  CHECK(trig(e).size() == 1 && trig(e)[0].step == 8, "fill off: only !FILL");
  pe_set_global_param(e, PE_G_FILL, 1.0f);
  render(e, static_cast<int>(kStep * 16));
  const auto t = trig(e);
  CHECK(t.size() == 2 && t[1].step == 0, "fill on: only FILL");
  pe_destroy(e);
}

void testMicroTiming() {
  pe_engine* e = make();
  setStep(e, 4, flags(100, 0, 4));    // late 1/4 step
  setStep(e, 8, flags(100, 0, -4));   // early 1/4 step
  setStep(e, 12, flags(100, 0, 0));
  pe_play(e);
  render(e, static_cast<int>(kStep * 32), 128);
  const auto t = trig(e);
  CHECK(t.size() == 6, "micro: 6 triggers over 2 loops (%zu)", t.size());
  const double want[6] = {4.25, 7.75, 12.0, 20.25, 23.75, 28.0};
  for (size_t i = 0; i < t.size() && i < 6; ++i)
    CHECK(std::fabs(static_cast<double>(t[i].frame) - want[i] * kStep) <= 1.5, "micro trigger %zu at %.3f steps (want %.2f)",
          i, static_cast<double>(t[i].frame) / kStep, want[i]);
  // step 0 early: fires before the loop restart (not at play start)
  pe_destroy(e);
  e = make();
  setStep(e, 0, flags(100, 0, -8));
  pe_play(e);
  render(e, static_cast<int>(kStep * 32), 64);
  const auto t2 = trig(e);
  CHECK(t2.size() == 3, "early step 0: %zu (0, 15.5, 31.5)", t2.size());
  if (t2.size() == 3)
    CHECK(t2[0].frame == 0 && std::fabs(static_cast<double>(t2[1].frame) - 15.5 * kStep) <= 1.5,
          "early step 0 of loop 2 at %.2f", static_cast<double>(t2[1].frame) / kStep);
  pe_destroy(e);
}

void testFlagsRoundTrip() {
  pulse::StepData s;
  pulse::decodeStepFlags(s, static_cast<uint32_t>(flags(37, 6, -3)));
  CHECK(s.chance == 37 && s.cond == 6 && s.micro == -3, "decode %d %d %d", s.chance, s.cond, s.micro);
  pulse::decodeStepFlags(s, 1u);
  CHECK(s.chance == 100 && s.cond == 0 && s.micro == 0, "v2 on = 1");
}

}  // namespace

int main() {
  testFlagsRoundTrip();
  testPolymeter();
  testChance();
  testConditions();
  testMicroTiming();
  return finish("test_v31");
}
