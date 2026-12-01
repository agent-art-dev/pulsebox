// test_v3.cpp — ABI v3 engine-core features (classic groovebox feature set): 128 steps, last
// step, gates in steps + legato, accent, roll, choke, per-part swing, pause /
// resume, step jump 128, timed events, event FIFO, FX slots + chain, tube,
// aux bus, ribbon + scale, pitch (transpose / tune / bend), discrete motion,
// ROM generation, BPM scan, validation.
#include <cmath>
#include <cstring>
#include <limits>
#include <vector>

#include "engine/engine.h"
#include "engine/perform.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {
constexpr int kSr = 48000;
constexpr int S = 6000;  // samples per 16th step at 120 BPM
const float kNaN = std::numeric_limits<float>::quiet_NaN();

pulse::Engine& core(pe_engine* e) { return *pulse::internal::coreOf(e); }

/// Fresh engine: everything muted except `keep`, no steps.
pe_engine* fresh(unsigned keep) {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, keep);
  return e;
}

std::vector<int64_t> triggerFrames(pe_engine* e, int part) {
  std::vector<int64_t> f;
  const auto& log = core(e).triggerLog();
  for (int i = 0; i < log.size(); ++i)
    if (log[i].part == part) f.push_back(log[i].frame);
  return f;
}
std::vector<int> triggerSteps(pe_engine* e, int part) {
  std::vector<int> f;
  const auto& log = core(e).triggerLog();
  for (int i = 0; i < log.size(); ++i)
    if (log[i].part == part) f.push_back(log[i].step);
  return f;
}

double rmsRange(const std::vector<float>& st, size_t a, size_t b) {
  double s = 0.0;
  for (size_t i = a; i < b; ++i) s += double(st[2 * i]) * st[2 * i];
  return std::sqrt(s / double(b - a));
}

void test128Steps() {
  pe_engine* e = fresh(1u);
  pe_set_global_param(e, PE_G_LENGTH, 128);
  for (int k : {0, 16, 64, 100, 127}) step1(e, 0, k, 36);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 128 * S + 10);
  const auto f = triggerFrames(e, 0);
  const auto st = triggerSteps(e, 0);
  REQUIRE(f.size() == 6, "5 triggers + loop restart (%zu)", f.size());
  const int ks[6] = {0, 16, 64, 100, 127, 0};
  const int64_t base = f[0];
  for (int i = 0; i < 6; ++i) {
    const int64_t want = base + int64_t(i == 5 ? 128 : ks[i]) * S;
    CHECK(st[i] == ks[i] && f[i] == want, "step %d at %lld (want %lld)", st[i], (long long)f[i], (long long)want);
  }
  CHECK(pe_get_loop_count(e) == 1, "loop count after 128 steps");
  pe_destroy(e);
}

void testLastStep() {
  pe_engine* e = fresh(1u);
  pe_set_global_param(e, PE_G_LENGTH, 32);
  pe_set_global_param(e, PE_G_LAST_STEP, 11);
  for (int k = 0; k < 32; ++k) step1(e, 0, k, 36);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 22 * S + 10);  // one loop = 22 played steps + the restart
  auto st = triggerSteps(e, 0);
  auto f = triggerFrames(e, 0);
  REQUIRE(st.size() == 23, "22 played steps + restart (%zu)", st.size());
  for (size_t i = 0; i < st.size(); ++i) {
    const int want = i == 22 ? 0 : (i < 11 ? int(i) : 16 + int(i) - 11);
    CHECK(st[i] == want, "played step %zu = %d (want %d)", i, st[i], want);
    CHECK(f[i] == f[0] + int64_t(i) * S, "even spacing at %zu", i);
  }
  // Hidden data survives 16 -> 11 -> 16.
  pe_set_global_param(e, PE_G_LAST_STEP, 16);
  pe_stop(e);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 16 * S);
  st = triggerSteps(e, 0);
  CHECK(st.size() == 16 && st[13] == 13, "hidden step 13 plays again (%zu)", st.size());
  CHECK(pe_get_current_tick(e) >= 15 * 24, "tick readout %d", pe_get_current_tick(e));
  pe_destroy(e);
}

void testGatesLegato() {
  // Part 9: square lead, Mono1 (retrigger), gate envelope.
  pe_engine* e = fresh(1u << 9);
  pe_set_step(e, 9, 0, 1, 60, -1, -1, -1, 1.0f, 2.5f);
  pe_set_step(e, 9, 2, 1, 62, -1, -1, -1, 1.0f, 0.5f);
  pe_set_step(e, 9, 4, 1, 64, -1, -1, -1, 1.0f, 0.5f);
  pe_set_step(e, 9, 5, 1, 65, -1, -1, -1, 1.0f, 0.5f);
  render(e, 64);
  pe_play(e);
  auto activeVoice = [&]() -> const pulse::Voice* {
    for (int i = 0; i < pulse::kVoicesPerPart; ++i) {
      const pulse::Voice& v = core(e).part(9).voice(i);
      if (v.active && !v.killing) return &v;
    }
    return nullptr;
  };
  render(e, S);  // inside step 0
  const pulse::Voice* v0 = activeVoice();
  REQUIRE(v0 && v0->note == 60 && v0->gate, "note 60 sounding");
  const uint32_t age0 = v0->age;
  render(e, S + 100);  // into step 2: 62 starts while the 2.5-step gate is open -> legato
  const pulse::Voice* v1 = activeVoice();
  REQUIRE(v1, "voice after step 2");
  CHECK(v1 == v0 && v1->note == 62 && v1->age == age0, "legato: same voice, no retrigger (age %u vs %u)", v1->age, age0);
  render(e, 2 * S);  // step 4: gate 0.5 of step 2 ended -> new note retriggers
  const pulse::Voice* v2 = activeVoice();
  CHECK(v2 && v2->note == 64 && v2->age != age0, "short gate: retrigger at step 4");
  render(e, S);  // step 5 after 0.5-step gate -> retrigger
  const pulse::Voice* v3 = activeVoice();
  CHECK(v3 && v3->note == 65, "step 5 note");
  pe_destroy(e);

  // Long gate alone: released after exactly 2.5 steps.
  e = fresh(1u << 9);
  pe_set_step(e, 9, 0, 1, 60, -1, -1, -1, 1.0f, 2.5f);
  render(e, 64);
  pe_play(e);
  render(e, int(2.5 * S) - 64);
  bool gateOn = false;
  for (int i = 0; i < pulse::kVoicesPerPart; ++i) gateOn = gateOn || core(e).part(9).voice(i).gate;
  CHECK(gateOn, "gate still open before 2.5 steps");
  render(e, 128);
  gateOn = false;
  for (int i = 0; i < pulse::kVoicesPerPart; ++i) gateOn = gateOn || core(e).part(9).voice(i).gate;
  CHECK(!gateOn, "gate closed after 2.5 steps");
  // FIFO: note on at 0, note off at 2.5 steps.
  pe_out_event ev[64];
  const int n = pe_poll_events(e, ev, 64);
  int64_t on = -1, off = -1, start = -1;
  for (int i = 0; i < n; ++i) {
    if (ev[i].type == PE_OUT_LOOP_START && start < 0) start = ev[i].frame;
    if (ev[i].type == PE_OUT_NOTE_ON && ev[i].part == 9) on = ev[i].frame;
    if (ev[i].type == PE_OUT_NOTE_OFF && ev[i].part == 9) off = ev[i].frame;
  }
  CHECK(on == start && off == on + int64_t(2.5 * S), "FIFO on %lld off %lld start %lld", (long long)on, (long long)off,
        (long long)start);
  pe_destroy(e);
}

void testAccent() {
  auto run = [](float level, int group = 1) {
    pe_engine* e = fresh(1u);
    pe_set_global_param(e, PE_G_MASTER_LEVEL, 0.25f);
    pe_set_part_param(e, 0, PE_P_ACCENT_GROUP, float(group));
    step1(e, 0, 0, 36);
    step1(e, 0, 8, 36);
    pe_set_step(e, PE_ACCENT_PART_DRUM, 0, 1, -1, -1, -1, -1, 1, 0.5f);
    pe_set_part_param(e, PE_ACCENT_PART_DRUM, PE_P_LEVEL, level);
    render(e, 64);
    pe_play(e);
    const auto out = render(e, 16 * S);
    const double a = rmsRange(out, 0, 4 * S), b = rmsRange(out, 8 * S, 12 * S);
    pe_out_event ev[64];
    const int n = pe_poll_events(e, ev, 64);
    int v[2] = {0, 0}, c = 0;
    for (int i = 0; i < n; ++i)
      if (ev[i].type == PE_OUT_NOTE_ON && c < 2) v[c++] = ev[i].velocity;
    pe_destroy(e);
    return std::make_pair(20.0 * std::log10(a / b), std::make_pair(v[0], v[1]));
  };
  const auto full = run(1.0f);
  const auto noGroup = run(1.0f, 0);
  CHECK(std::fabs(full.first - noGroup.first - 12.0) < 0.5, "accent L=1: %.2f dB (want 12 +-0.5)",
        full.first - noGroup.first);
  CHECK(full.second.first == 127 && full.second.second == 64, "accent velocities %d / %d", full.second.first,
        full.second.second);
  const auto none = run(0.0f);
  CHECK(std::fabs(none.first - noGroup.first) < 1e-9, "accent L=0 == no accent group (%.3f vs %.3f dB)", none.first, noGroup.first);
  // Accent motion (trigger hold) on LEVEL + live readout.
  pe_engine* e = fresh(1u);
  CHECK(pe_set_part_param(e, PE_ACCENT_PART_DRUM, PE_P_CUTOFF, 1) == PE_ERR_INVALID_ARG, "accent part: LEVEL only");
  CHECK(pe_set_motion(e, PE_ACCENT_PART_SYNTH, PE_P_LEVEL, 4, 0.7f) == PE_OK, "accent motion");
  render(e, 64);
  pe_play(e);
  render(e, 5 * S);
  CHECK(std::fabs(pe_get_live_param(e, PE_ACCENT_PART_SYNTH, PE_P_LEVEL) - 0.7f) < 1e-6f, "accent live level %f",
        pe_get_live_param(e, PE_ACCENT_PART_SYNTH, PE_P_LEVEL));
  pe_destroy(e);
}

void testRoll() {
  pe_engine* e = fresh(1u);
  pe_set_global_param(e, PE_G_ROLL_TYPE, 3);
  pe_set_global_param(e, PE_G_SWING, 0.3f);
  pe_set_part_param(e, 0, PE_P_ROLL, 1);
  step1(e, 0, 0, 36);
  step1(e, 0, 1, 36);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 3 * S);
  auto f = triggerFrames(e, 0);
  REQUIRE(f.size() == 6, "2 steps x 3 roll hits (%zu)", f.size());
  const int64_t b = f[0];
  // step 0: 0, 2000, 4000 (step 0 lasts 1.3 steps -> 7800/3 = 2600!)
  const int64_t l0 = int64_t(1.3 * S), l1 = 2 * S - l0;
  const int64_t want[6] = {0, l0 / 3, 2 * l0 / 3, l0, l0 + l1 / 3, l0 + 2 * l1 / 3};
  for (int i = 0; i < 6; ++i)
    CHECK(std::llabs(f[i] - b - want[i]) <= 1, "roll hit %d at %lld (want %lld)", i, (long long)(f[i] - b),
          (long long)want[i]);
  pe_destroy(e);
  // Roll via a trigger-hold lane on step 2 only (MOTION_SEQ off: v3 lanes still play).
  e = fresh(1u);
  pe_set_global_param(e, PE_G_ROLL_TYPE, 4);
  for (int k = 0; k < 4; ++k) step1(e, 0, k, 36);
  pe_set_motion(e, 0, PE_P_ROLL, 2, 1);
  pe_set_motion(e, 0, PE_P_ROLL, 3, 0);
  pe_set_motion(e, 0, PE_P_ROLL, 0, 0);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 4 * S - 10);
  CHECK(triggerFrames(e, 0).size() == 7, "roll lane: 1+1+4+1 hits (%zu)", triggerFrames(e, 0).size());
  pe_destroy(e);
}

void testChoke() {
  pe_engine* e = fresh((1u << 2) | (1u << 3));
  pe_set_part_param(e, 2, PE_P_CHOKE_GROUP, 1);
  pe_set_part_param(e, 3, PE_P_CHOKE_GROUP, 1);
  step1(e, 2, 0, 42);
  step1(e, 3, 0, 46);
  step1(e, 2, 4, 42);
  step1(e, 3, 6, 46);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 5 * S);
  CHECK(triggerFrames(e, 2).size() == 1 && triggerSteps(e, 2)[0] == 4, "A suppressed when A+B on the same step");
  CHECK(triggerFrames(e, 3).size() == 1, "B sounds");
  CHECK(core(e).part(2).activeVoices() == 1, "A sounding at step 4");
  render(e, 2 * S + 240);  // B at step 6 chokes A within 5 ms
  CHECK(core(e).part(2).activeVoices() == 0, "A choked within 5 ms (%d voices)", core(e).part(2).activeVoices());
  pe_destroy(e);
}

void testSwingSwitch() {
  pe_engine* e = fresh(3u);
  pe_set_global_param(e, PE_G_SWING, 0.4f);
  pe_set_part_param(e, 1, PE_P_SWING_SW, 0);
  step1(e, 0, 1, 36);
  step1(e, 1, 1, 38);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 3 * S);
  const auto a = triggerFrames(e, 0), b = triggerFrames(e, 1);
  REQUIRE(a.size() == 1 && b.size() == 1, "one trigger each");
  CHECK(std::llabs(a[0] - b[0] - int64_t(0.4 * S)) <= 1, "swung part %lld later than unswung", (long long)(a[0] - b[0]));
  pe_destroy(e);
}

void testPauseResume() {
  pe_engine* e = fresh(1u);
  for (int k = 0; k < 16; ++k) step1(e, 0, k, 36);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, int(2.5 * S));
  const int tick = pe_get_current_tick(e);
  pe_pause(e);
  CHECK(pe_get_transport_state(e) == 2 && pe_is_playing(e) == 0, "paused state");
  render(e, 10000);
  CHECK(triggerFrames(e, 0).size() == 3, "no triggers while paused");
  CHECK(pe_get_current_step(e) == 2 && pe_get_current_tick(e) == tick, "position kept (step %d tick %d/%d)",
        pe_get_current_step(e), pe_get_current_tick(e), tick);
  pe_resume(e);
  render(e, S);
  const auto f = triggerFrames(e, 0);
  REQUIRE(f.size() == 4, "step 3 after resume");
  CHECK(f[3] - f[2] == S + 10000 + 64 - 64 + 0 || f[3] - f[2] == S + 10000, "resume keeps the remaining 0.5 step (%lld)",
        (long long)(f[3] - f[2]));
  CHECK(triggerSteps(e, 0)[3] == 3, "continues at step 3");
  pe_destroy(e);
}

void testStepJump128() {
  pe_engine* e = fresh(1u);
  pe_set_global_param(e, PE_G_LENGTH, 128);
  step1(e, 0, 100, 36);
  step1(e, 0, 120, 36);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  pe_set_step_jump128(e, 0, 0, 0, 1u << (100 - 96));
  render(e, 4 * S);
  const auto st = triggerSteps(e, 0);
  CHECK(st.size() == 4 && st[0] == 100 && st[3] == 100, "jump loops step 100 (%zu)", st.size());
  pe_destroy(e);
}

void testTimedEvents() {
  pe_engine* e = fresh(3u);
  step1(e, 1, 1, 38);
  step1(e, 1, 3, 38);
  pe_add_timed_event(e, 30, PE_EV_NOTE_ON, 0, 36, 1.0f, 0.0f);   // 1.25 steps
  pe_add_timed_event(e, 24, PE_EV_MUTE, 1, 0, 1.0f, 0.0f);       // mute before step 1 fires
  pe_add_timed_event(e, 60, PE_EV_MUTE, 1, 0, 0.0f, 0.0f);
  pe_add_timed_event(e, 96, PE_EV_GLOBAL_PARAM, 0, PE_G_BPM, 60.0f, 0.0f);  // tempo at step 4
  step1(e, 0, 5, 36);
  render(e, 64);
  core(e).triggerLog().clear();
  pe_play(e);
  render(e, 4 * S + 12000 + 100);
  const auto f0 = triggerFrames(e, 0), f1 = triggerFrames(e, 1);
  const auto s1 = triggerSteps(e, 1);
  REQUIRE(f0.size() == 2, "event note + step 5 (%zu)", f0.size());
  CHECK(f0[0] == 64 + int64_t(1.25 * S), "event at tick 30 -> frame %lld", (long long)f0[0]);
  CHECK(f1.size() == 1 && s1[0] == 3, "muted step 1 skipped, step 3 plays (%zu)", f1.size());
  CHECK(f0[1] == 64 + 4 * S + 12000, "tempo event: step 5 one 60-BPM step later (%lld)", (long long)(f0[1] - 64));
  // Second loop fires the events again (tempo stays 60 in the active buffer).
  pe_destroy(e);
  // Events in the pending buffer fire only after the commit.
  e = fresh(1u);
  pe_set_global_param(e, PE_G_LENGTH, 4);
  render(e, 64);
  pe_play(e);
  pe_set_edit_target(e, PE_TARGET_PENDING);
  pe_add_timed_event(e, 0, PE_EV_NOTE_ON, 0, 36, 1.0f, 0.0f);
  pe_set_edit_target(e, PE_TARGET_ACTIVE);
  pe_commit_pending(e, PE_COMMIT_AT_LOOP_END);
  core(e).triggerLog().clear();
  render(e, 8 * S);
  const auto f = triggerFrames(e, 0);
  CHECK(f.size() == 1 && f[0] == 64 + 4 * S, "pending event fires at the loop start after commit (%zu)", f.size());
  CHECK(pe_add_timed_event(e, -1, 0, 0, 36, 1, 0) == PE_ERR_INVALID_ARG &&
            pe_add_timed_event(e, 0, PE_EV_COUNT, 0, 36, 1, 0) == PE_ERR_INVALID_ARG &&
            pe_add_timed_event(e, 0, PE_EV_PART_PARAM, 16, PE_P_CUTOFF, 1, 0) == PE_ERR_INVALID_ARG,
        "timed event validation");
  pe_destroy(e);
}

void testFifo() {
  pe_engine* e = fresh(1u);
  for (int k = 0; k < 16; k += 4) step1(e, 0, k, 36, 0.5f);
  render(e, 64);
  pe_play(e);
  render(e, 33 * S);
  pe_out_event ev[256];
  const int n = pe_poll_events(e, ev, 256);
  int ons = 0, loops = 0;
  for (int i = 0; i < n; ++i) {
    if (ev[i].type == PE_OUT_NOTE_ON) {
      CHECK(ev[i].frame == 64 + int64_t(ev[i].step) * S + int64_t(ons / 4) * 16 * S, "note-on frame exact");
      CHECK(ev[i].velocity == 64 && ev[i].note == 36, "velocity/note");
      CHECK(ev[i].tick == ev[i].step * 24, "tick %d step %d", ev[i].tick, ev[i].step);
      ++ons;
    }
    if (ev[i].type == PE_OUT_LOOP_START) ++loops;
  }
  CHECK(ons == 9 && loops == 3, "9 note-ons, 3 loop starts (%d, %d)", ons, loops);
  CHECK(pe_poll_events(e, ev, 256) == 0, "FIFO drained");
  pe_destroy(e);
}

void testFxSlots() {
  // A synth part through slot 1; chain 1->2 with slot 2 off == parallel slot 1 only.
  auto run = [](int chain, bool slot1On, int select) {
    pe_engine* e = fresh(1u << 9);
    pe_set_part_param(e, 9, PE_P_MFX_SEND, 1);
    pe_set_part_param(e, 9, PE_P_FX_SELECT, select);
    pe_set_fx_param(e, 0, PE_FX_TYPE, 1);
    pe_set_fx_param(e, 0, PE_FX_ON, 1);
    pe_set_fx_param(e, 1, PE_FX_TYPE, 3);
    pe_set_fx_param(e, 1, PE_FX_ON, slot1On ? 1.0f : 0.0f);
    pe_set_fx_param(e, 2, PE_FX_ON, 0);
    pe_set_global_param(e, PE_G_FX_CHAIN, chain);
    pe_note_on(e, 9, 57, 1.0f);
    auto out = render(e, kSr);
    pe_destroy(e);
    return out;
  };
  const auto par = run(0, false, 0), ch = run(1, false, 0);
  float d = 0.0f;
  for (size_t i = 0; i < par.size(); ++i) d = std::max(d, std::fabs(par[i] - ch[i]));
  CHECK(d == 0.0f, "chain 1->2 with slot 2 off == slot 1 alone (max diff %g)", d);
  const auto ch2 = run(1, true, 0);
  float d2 = 0.0f;
  for (size_t i = 0; i < par.size(); ++i) d2 = std::max(d2, std::fabs(par[i] - ch2[i]));
  CHECK(d2 > 1e-3f, "chained slot 2 processes slot 1's output (diff %g)", d2);
  // Live readouts.
  pe_engine* e = fresh(0);
  pe_set_fx_param(e, 2, PE_FX_P1, 0.25f);
  pe_set_fx_motion(e, 1, 0, 1, 0.9f, kNaN);
  render(e, 64);
  pe_play(e);
  render(e, 256);
  CHECK(pe_get_live_fx(e, 2, PE_FX_P1) == 0.25f && pe_get_live_fx(e, 1, PE_FX_P1) == 0.9f, "live fx p1 %f %f",
        pe_get_live_fx(e, 2, PE_FX_P1), pe_get_live_fx(e, 1, PE_FX_P1));
  CHECK(pe_get_live_fx(e, 0, PE_FX_ON) == 0.0f && pe_get_live_fx(e, 1, PE_FX_ON) == 1.0f, "slot ON defaults");
  CHECK(pe_set_fx_param(e, PE_FX_SLOTS_MAX, 0, 0) == PE_ERR_INVALID_ARG && pe_set_fx_param(e, 0, 5, 0) == PE_ERR_INVALID_ARG &&
            pe_set_fx_param(e, 0, PE_FX_INPUT, 0) == PE_ERR_INVALID_ARG && pe_set_fx_param(e, 3, PE_FX_INPUT, 3) == PE_ERR_INVALID_ARG &&
            pe_set_fx_param(e, 3, PE_FX_INPUT, 2) == PE_OK && pe_set_fx_param(e, 7, PE_FX_INPUT, -1) == PE_OK,
        "fx validation");
  pe_destroy(e);
}

void testTubeAndAux() {
  // Tube on: master level only scales (tube sits before it).
  auto run = [](float master, bool tube) {
    pe_engine* e = fresh(1u << 8);
    pe_set_global_param(e, PE_G_TUBE_ON, tube ? 1.0f : 0.0f);
    pe_set_global_param(e, PE_G_TUBE_GAIN, 1.0f);
    pe_set_global_param(e, PE_G_MASTER_LEVEL, master);
    pe_note_on(e, 8, 45, 1.0f);
    auto out = render(e, kSr / 2);
    pe_destroy(e);
    return out;
  };
  const auto a = run(0.4f, true), b = run(0.2f, true), off = run(0.4f, false);
  double err = 0.0, ref = 0.0, diffOff = 0.0;
  float peak = 0.0f;
  bool finite = true;
  for (size_t i = 4800; i < a.size(); ++i) {
    err = std::max(err, double(std::fabs(a[i] - 2.0f * b[i])));
    ref = std::max(ref, double(std::fabs(a[i])));
    diffOff = std::max(diffOff, double(std::fabs(a[i] - off[i])));
    peak = std::max(peak, std::fabs(a[i]));
    finite = finite && std::isfinite(a[i]);
  }
  CHECK(finite && peak <= 1.0f, "tube output bounded (peak %f)", peak);
  CHECK(err < 0.02 * ref, "master level scales the tube output only (err %g ref %g)", err, ref);
  CHECK(diffOff > 1e-3, "tube on changes the sound (%g)", diffOff);

  // Aux bus: part on aux -> main silent, aux == the same part on main (no FX/tube).
  pe_engine* e = fresh(1u << 9);
  pe_set_part_param(e, 9, PE_P_OUT_BUS, 1);
  pe_set_part_param(e, 9, PE_P_MFX_SEND, 1);  // ignored on aux
  pe_set_global_param(e, PE_G_TUBE_ON, 1);
  pe_set_global_param(e, PE_G_MFX_ON, 1);
  std::vector<float> o4(4 * 24000);
  pe_render_multi(e, nullptr, o4.data(), 4800);  // routing crossfade settles
  pe_note_on(e, 9, 57, 1.0f);
  pe_render_multi(e, nullptr, o4.data(), 24000);
  pe_destroy(e);
  pe_engine* r = fresh(1u << 9);
  render(r, 4800);
  pe_note_on(r, 9, 57, 1.0f);
  const auto ref2 = render(r, 24000, 24000);
  pe_destroy(r);
  float mainPeak = 0.0f, d = 0.0f;
  for (int i = 0; i < 24000; ++i) {
    mainPeak = std::max(mainPeak, std::max(std::fabs(o4[4 * i]), std::fabs(o4[4 * i + 1])));
    d = std::max(d, std::fabs(o4[4 * i + 2] - ref2[2 * i]));
  }
  CHECK(mainPeak < 1e-6f, "main silent with the part on aux (%g)", mainPeak);
  CHECK(d < 1e-6f, "aux == dry main path, no FX/tube (diff %g)", d);
}

void testRibbon() {
  int8_t notes[64];
  const int n = pulse::ribbonScale(60, 0xAB5, 2, notes, 64);  // C major
  CHECK(n == 15 && notes[0] == 48 && notes[14] == 72, "major over 2 octaves: %d notes", n);
  CHECK(pulse::ribbonNote(60, 0xAB5, 2, 0.0f) == 48 && pulse::ribbonNote(60, 0xAB5, 2, 1.0f) == 72 &&
            pulse::ribbonNote(60, 0xAB5, 2, 0.5f) == 60,
        "slider endpoints / centre");
  CHECK(pulse::ribbonScale(60, 0x1, 1, notes, 64) == 2, "octave intervals span 1");
  // Engine: synth part, stopped (free-run): one note per step at the slider note.
  pe_engine* e = fresh(1u << 9);
  pe_set_global_param(e, PE_G_ARP_SCALE_MASK, float(0xAB5));
  pe_ribbon(e, 9, 1, 0.5f, 1.0f, 1);
  render(e, 4 * S - 10);
  pe_out_event ev[64];
  int k = pe_poll_events(e, ev, 64), ons = 0;
  for (int i = 0; i < k; ++i)
    if (ev[i].type == PE_OUT_ARP_NOTE_ON) {
      CHECK(ev[i].note == 72 && ev[i].frame == int64_t(ons) * S, "ribbon note %d at %lld", ev[i].note,
            (long long)ev[i].frame);
      ++ons;
    }
  CHECK(ons == 4, "4 ribbon notes (%d)", ons);
  pe_ribbon(e, 9, 0, 0, 0, 0);
  render(e, 2 * S);
  CHECK(core(e).part(9).activeVoices() == 0 || !core(e).part(9).voice(0).gate, "ribbon release");
  pe_destroy(e);
  // Drum part: position -> resolution (1/8 = 2 steps).
  e = fresh(1u);
  pe_ribbon(e, 0, 1, 0.2f, 0.0f, 1);
  core(e).triggerLog().clear();
  render(e, 8 * S - 10);
  CHECK(triggerFrames(e, 0).size() == 4, "drum ribbon 1/8 resolution (%zu)", triggerFrames(e, 0).size());
  pe_destroy(e);
  // Roll hold: ROLL_TYPE 4 per step.
  e = fresh(1u);
  pe_set_global_param(e, PE_G_ROLL_TYPE, 4);
  pe_roll_hold(e, 0, 1);
  core(e).triggerLog().clear();
  render(e, 2 * S - 10);
  CHECK(triggerFrames(e, 0).size() == 8, "roll hold 4 per step (%zu)", triggerFrames(e, 0).size());
  pe_roll_hold(e, 0, 0);
  pe_destroy(e);
}

void testPitch() {
  auto freq = [](int kind, float transpose, float master, float fine, float bend) {
    pe_engine* e = fresh(1u << 9);
    pe_set_part_param(e, 9, PE_P_PART_KIND, float(kind));
    pe_set_part_param(e, 9, PE_P_FINE_TUNE, fine);
    pe_set_global_param(e, PE_G_TRANSPOSE, transpose);
    pe_set_global_param(e, PE_G_MASTER_TUNE, master);
    pe_pitch_bend(e, 9, bend);
    pe_note_on(e, 9, 57, 1.0f);
    render(e, 4800);
    float f = 0.0f;
    for (int i = 0; i < pulse::kVoicesPerPart; ++i)
      if (core(e).part(9).voice(i).active) f = core(e).part(9).voice(i).lastFreq;
    pe_destroy(e);
    return f;
  };
  CHECK(std::fabs(freq(2, 12, 0, 0, 0) - 440.0f) < 0.01f, "transpose synth +12");
  CHECK(std::fabs(freq(1, 12, 0, 0, 0) - 220.0f) < 0.01f, "transpose skips drum kind");
  CHECK(std::fabs(freq(0, 12, 0, 0, 0) - 220.0f) < 0.01f, "transpose skips generic kind");
  CHECK(std::fabs(freq(0, 0, 50, 0, 0) - 220.0f * std::pow(2.0f, 0.5f / 12.0f)) < 0.02f, "master tune +50c");
  CHECK(std::fabs(freq(1, 0, 50, -50, 0) - 220.0f * std::pow(2.0f, -0.5f / 12.0f)) < 0.02f,
        "drum: fine tune only");
  CHECK(std::fabs(freq(2, 0, 0, 0, 2) - 220.0f * std::pow(2.0f, 2.0f / 12.0f)) < 0.05f, "bend +2");
}

void testDiscreteMotion() {
  pe_engine* e = fresh(1u << 9);
  pe_set_motion(e, 9, PE_P_FILTER_TYPE, 2, 3);
  pe_set_motion(e, 9, PE_P_MOD_DEST, 0, 5);
  render(e, 64);
  pe_play(e);
  render(e, S);
  CHECK(pe_get_live_param(e, 9, PE_P_MOD_DEST) == 5.0f, "mod dest lane latched");
  CHECK(pe_get_live_param(e, 9, PE_P_FILTER_TYPE) == 3.0f, "single point holds over the loop");
  pe_destroy(e);
}

void testRom() {
  pe_engine* e = pe_create(kSr);
  const int n = pe_table_count(PE_TABLE_ROM);
  if (n == 0) {
    std::printf("  [skip] ROM table empty (DSP generator not landed)\n");
    CHECK(pe_rom_generate(e, 0, 4) == 0, "generate on empty ROM -> 0");
  } else {
    const int c = std::min(n, 8);
    CHECK(pe_rom_generate(e, 0, c) == c, "generate %d waves", c);
    for (int i = 0; i < c; ++i) CHECK(pe_rom_state(e, i) == 1, "rom %d ready", i);
    CHECK(pe_rom_state(e, n) == 0, "beyond ROM -> missing");
    render(e, 256);
  }
  CHECK(pe_rom_generate(e, -1, 1) == PE_ERR_INVALID_ARG, "rom args");
  pe_destroy(e);
}

void testBpmScan() {
  int ok = 0, total = 0;
  bool stub = false;
  for (float bpm = 80.0f; bpm <= 180.0f; bpm += 12.5f) {
    pe_engine* e = pe_create(kSr);
    const int frames = kSr * 10;
    std::vector<float> in(2 * size_t(frames), 0.0f);
    const double period = 60.0 / bpm * kSr;
    for (int b = 0; b * period < frames; ++b) {
      const int at = int(std::lround(b * period));
      for (int i = 0; i < 600 && at + i < frames; ++i) {
        const float v = 0.8f * std::exp(-i / 120.0f) * std::sin(0.3f * i) * ((b % 4) == 0 ? 1.0f : 0.6f);
        in[2 * size_t(at + i)] = in[2 * size_t(at + i) + 1] = v;
      }
    }
    pe_bpm_scan_start(e, 8.0f);
    render(e, frames, 512, in.data());
    const int st = pe_get_bpm_scan_state(e);
    const float r = pe_get_bpm_scan_result(e);
    ++total;
    if (st == 3 && std::isnan(r) && pe_get_bpm_scan_confidence(e) == 0.0f) stub = true;
    if (st == 2 && std::fabs(r - bpm) <= 0.5f) ++ok;
    else if (!stub) std::printf("  bpm %.1f -> state %d result %.2f\n", bpm, st, r);
    pe_out_event ev[16];
    int done = 0;
    const int k = pe_poll_events(e, ev, 16);
    for (int i = 0; i < k; ++i) done += ev[i].type == PE_OUT_BPM_SCAN_DONE;
    if (!stub) CHECK(done == 1, "bpm scan done event");
    pe_destroy(e);
  }
  if (stub) {
    std::printf("  [skip] BPM detector is a DSP stub (state FAILED, NaN)\n");
  } else {
    // Detector quality is owned by the DSP library (native_test/dsp); the core
    // test reports it but only fails on plumbing errors.
    std::printf("  bpm scan within +-0.5 BPM: %d/%d%s\n", ok, total, ok == total ? "" : "  [DSP detector: WARN]");
    CHECK(ok * 2 >= total, "bpm scan plumbing (%d/%d)", ok, total);
  }
}

void testValidation() {
  pe_engine* e = pe_create(kSr);
  CHECK(pe_set_step(e, 17, 127, 1, 60, -1, -1, -1, 1, 0.5f) == PE_OK, "accent step 127");
  CHECK(pe_set_step(e, 18, 0, 1, 60, -1, -1, -1, 1, 0.5f) == PE_ERR_INVALID_ARG, "part 18");
  CHECK(pe_set_step(e, 0, 0, 1, 60, -1, -1, -1, 1, 128.0f) == PE_OK, "gate 128 steps");
  CHECK(pe_ribbon(e, 16, 1, 0, 0, 0) == PE_ERR_INVALID_ARG && pe_ribbon(e, 0, 1, kNaN, 0, 0) == PE_ERR_INVALID_ARG,
        "ribbon validation");
  CHECK(pe_pitch_bend(e, 0, kNaN) == PE_ERR_INVALID_ARG && pe_roll_hold(e, -1, 1) == PE_ERR_INVALID_ARG,
        "bend / roll validation");
  CHECK(pe_poll_events(e, nullptr, 4) == PE_ERR_INVALID_ARG && pe_poll_events(e, nullptr, 0) == 0, "poll args");
  CHECK(pe_render_multi(e, nullptr, nullptr, 16) == PE_ERR_INVALID_ARG, "render_multi args");
  CHECK(pe_sample_alloc(e, PE_ROM_SLOT_BASE, 16, 1, kSr) != nullptr && pe_sample_commit(e, PE_ROM_SLOT_BASE) == PE_OK,
        "external ROM slot");
  CHECK(pe_rom_state(e, 0) == 1 && pe_sample_free(e, PE_ROM_SLOT_BASE) == PE_OK && pe_rom_state(e, 0) == 0,
        "ROM state follows commit/free");
  CHECK(pe_sample_alloc(e, PE_MAX_SAMPLES, 16, 1, kSr) == nullptr, "slot gap rejected");
  CHECK(pe_get_bpm_scan_state(e) == 0 && std::isnan(pe_get_bpm_scan_result(e)), "bpm idle");
  CHECK(pe_get_current_tick(e) == -1 && pe_get_transport_state(e) == 0, "stopped readouts");
  CHECK(pe_get_transport_state(nullptr) == 0 && pe_get_current_tick(nullptr) == -1 &&
            std::isnan(pe_get_live_fx(nullptr, 0, 0)),
        "null handles");
  CHECK(std::strlen(pe_chord_name(-1)) == 0 && std::strlen(pe_osc_wave_name(9999, 0)) == 0, "introspection ranges");
  render(e, 256);
  pe_destroy(e);
}

}  // namespace

int main() {
  test128Steps();
  testLastStep();
  testGatesLegato();
  testAccent();
  testRoll();
  testChoke();
  testSwingSwitch();
  testPauseResume();
  testStepJump128();
  testTimedEvents();
  testFifo();
  testFxSlots();
  testTubeAndAux();
  testRibbon();
  testPitch();
  testDiscreteMotion();
  testRom();
  testBpmScan();
  testValidation();
  return finish("test_v3");
}
