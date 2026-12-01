// test_fx_slots.cpp — dynamic FX slots (1..PE_FX_SLOTS_MAX, per-slot input
// routing, PE_G_FX_CHAIN alias, blob section 8, watch pseudo-parts, idle
// parking) + a CPU benchmark with 8 active slots.
//
// Render identity of migrated projects: a v3 project (3 slots + PE_G_FX_CHAIN
// mode) and its migration (PE_G_FX_SLOT_COUNT 3 + PE_FX_INPUT per slot) must
// render bit-identically, through commands and through pattern blobs.
#include <chrono>
#include <cstring>
#include <functional>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {

constexpr int kSr = 48000;
const float kNaN = std::numeric_limits<float>::quiet_NaN();

int mfx(const char* name) {
  for (int i = 0; i < pe_table_count(PE_TABLE_MFX); ++i)
    if (std::strcmp(pe_table_name(PE_TABLE_MFX, i), name) == 0) return i;
  std::fprintf(stderr, "no MFX type %s\n", name);
  std::exit(1);
}

bool same(const std::vector<float>& a, const std::vector<float>& b, const char* what) {
  size_t diff = 0;
  float maxd = 0.0f;
  for (size_t i = 0; i < a.size() && i < b.size(); ++i) {
    if (a[i] != b[i]) {  // +0 == -0
      ++diff;
      maxd = std::max(maxd, std::fabs(a[i] - b[i]));
    }
  }
  const bool ok = a.size() == b.size() && diff == 0;
  CHECK(ok, "%s: %zu samples differ (max %g), sizes %zu/%zu", what, diff, maxd, a.size(), b.size());
  if (ok) std::printf("  ok: %s\n", what);
  return ok;
}

float rmsOf(const std::vector<float>& v) { return static_cast<float>(analyze(v).rms); }

// A busy two-bar pattern: drums on slot 0 (MFX), synths on slots 1/2, FX motion.
void scene(pe_engine* e) {
  pe_set_global_param(e, PE_G_LENGTH, 32);
  pe_set_global_param(e, PE_G_BPM, 128);
  for (int s = 0; s < 32; ++s) {
    if (s % 4 == 0) pe_set_step(e, 0, s, 1, 60, -1, -1, -1, 1.0f, 0.5f);
    if (s % 8 == 4) pe_set_step(e, 1, s, 1, 60, -1, -1, -1, 0.9f, 0.5f);
    if (s % 2 == 1) pe_set_step(e, 2, s, 1, 60, -1, -1, -1, 0.7f, 0.3f);
    if (s % 3 == 0) pe_set_step(e, 8, s, 1, 36 + (s % 5), -1, -1, -1, 0.8f, 0.6f);
    if (s % 8 == 0) pe_set_step(e, 10, s, 1, 60, 64, 67, -1, 0.7f, 3.0f);
    if (s % 4 == 2) pe_set_step(e, 9, s, 1, 72 + (s % 7), -1, -1, -1, 0.8f, 0.4f);
  }
  pe_set_part_param(e, 1, PE_P_MFX_SEND, 1);  // snare -> slot 0
  pe_set_part_param(e, 2, PE_P_MFX_SEND, 1);  // hat -> slot 0
  pe_set_part_param(e, 8, PE_P_MFX_SEND, 1);  // bass -> slot 1
  pe_set_part_param(e, 8, PE_P_FX_SELECT, 1);
  pe_set_part_param(e, 10, PE_P_MFX_SEND, 1);  // pad -> slot 2
  pe_set_part_param(e, 10, PE_P_FX_SELECT, 2);
  pe_set_part_param(e, 9, PE_P_MFX_SEND, 1);  // lead -> slot 1, motion to slot 2
  pe_set_part_param(e, 9, PE_P_FX_SELECT, 1);
  pe_set_motion(e, 9, PE_P_FX_SELECT, 16, 2);
  pe_set_motion(e, 9, PE_P_FX_SELECT, 0, 1);
  pe_set_fx_param(e, 0, PE_FX_TYPE, mfx("Ping-Pong Delay"));
  pe_set_fx_param(e, 0, PE_FX_ON, 1);
  pe_set_fx_param(e, 1, PE_FX_TYPE, mfx("Chorus/Flanger"));
  pe_set_fx_param(e, 2, PE_FX_TYPE, mfx("Reverb Hall"));
  pe_set_fx_param(e, 2, PE_FX_P2, 0.4f);
  for (int s = 0; s < 32; s += 8) pe_set_fx_motion(e, 1, s, -1, 0.1f + 0.02f * s, kNaN);
}

// v3 representation vs migrated routing (the Dart migration produces the latter).
void legacyChain(pe_engine* e, int mode) { pe_set_global_param(e, PE_G_FX_CHAIN, mode); }
void migratedChain(pe_engine* e, int mode) {
  pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 3);
  pe_set_fx_param(e, 1, PE_FX_INPUT, (mode == 1 || mode == 3) ? 0 : -1);
  pe_set_fx_param(e, 2, PE_FX_INPUT, (mode == 2 || mode == 3) ? 1 : -1);
}

std::vector<float> renderScene(const std::function<void(pe_engine*)>& setup, int frames, int block = 256,
                               bool parking = true) {
  pe_engine* e = pe_create(kSr);
  pulse::internal::coreOf(e)->setFxParking(parking);
  scene(e);
  setup(e);
  pe_play(e);
  auto out = render(e, frames, block);
  pe_destroy(e);
  return out;
}

void testMigrationIdentity() {
  for (int mode = 0; mode < 4; ++mode) {
    char what[96];
    const auto a = renderScene([&](pe_engine* e) { legacyChain(e, mode); }, kSr * 6);
    const auto b = renderScene([&](pe_engine* e) { migratedChain(e, mode); }, kSr * 6);
    std::snprintf(what, sizeof what, "chain mode %d == migrated slot routing", mode);
    same(a, b, what);
    const auto c = renderScene([&](pe_engine* e) { legacyChain(e, mode); }, kSr * 6, 256, false);
    std::snprintf(what, sizeof what, "chain mode %d: parking on == off (continuously fed)", mode);
    same(a, c, what);
  }
  // Chain mode changed mid-play (timed + live) behaves like the input writes.
  const auto a = renderScene([](pe_engine* e) {
    pe_add_timed_event(e, 24 * 8, PE_EV_GLOBAL_PARAM, 0, PE_G_FX_CHAIN, 3, 0);
  }, kSr * 4);
  const auto b = renderScene([](pe_engine* e) {
    pe_add_timed_event(e, 24 * 8, PE_EV_FX_PARAM, 1, PE_FX_INPUT, 0, 0);
    pe_add_timed_event(e, 24 * 8, PE_EV_FX_PARAM, 2, PE_FX_INPUT, 1, 0);
  }, kSr * 4);
  same(a, b, "timed PE_G_FX_CHAIN event == timed PE_FX_INPUT events");
  // The alias reads back through pe_get_live_fx(INPUT).
  pe_engine* e = pe_create(kSr);
  pe_set_global_param(e, PE_G_FX_CHAIN, 3);
  render(e, 64);
  CHECK(pe_get_live_fx(e, 1, PE_FX_INPUT) == 0.0f && pe_get_live_fx(e, 2, PE_FX_INPUT) == 1.0f &&
            pe_get_live_fx(e, 0, PE_FX_INPUT) == -1.0f && pe_get_live_fx(e, 3, PE_FX_INPUT) == -1.0f,
        "alias -> inputs readout");
  pe_set_global_param(e, PE_G_FX_CHAIN, 0);
  render(e, 64);
  CHECK(pe_get_live_fx(e, 1, PE_FX_INPUT) == -1.0f && pe_get_live_fx(e, 2, PE_FX_INPUT) == -1.0f, "alias 0");
  pe_destroy(e);
}

// Slot index invariance + many slots: moving the effects to other indices
// (unfed slots in between) renders identically.
void testIndexInvarianceAndManySlots() {
  const auto a = renderScene([](pe_engine* e) { legacyChain(e, 3); }, kSr * 4);
  const auto b = renderScene([](pe_engine* e) {
    pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 8);
    // slot 1 content -> slot 4, slot 2 content -> slot 7; chain 0 -> 4 -> 7
    pe_set_fx_param(e, 4, PE_FX_TYPE, mfx("Chorus/Flanger"));
    pe_set_fx_param(e, 7, PE_FX_TYPE, mfx("Reverb Hall"));
    pe_set_fx_param(e, 7, PE_FX_P2, 0.4f);
    pe_set_fx_param(e, 4, PE_FX_INPUT, 0);
    pe_set_fx_param(e, 7, PE_FX_INPUT, 4);
    for (int s = 0; s < 32; s += 8) pe_set_fx_motion(e, 4, s, -1, 0.1f + 0.02f * s, kNaN);
    pe_set_part_param(e, 8, PE_P_FX_SELECT, 4);
    pe_set_part_param(e, 9, PE_P_FX_SELECT, 4);
    pe_clear_motion(e, 9);
    pe_set_motion(e, 9, PE_P_FX_SELECT, 16, 7);
    pe_set_motion(e, 9, PE_P_FX_SELECT, 0, 4);
    pe_set_part_param(e, 10, PE_P_FX_SELECT, 7);
    // other slots: different types, unfed
    pe_set_fx_param(e, 1, PE_FX_TYPE, mfx("Reverb Room"));
    pe_set_fx_param(e, 5, PE_FX_TYPE, mfx("Phaser"));
  }, kSr * 4);
  same(a, b, "3-slot chain 1->2->3 == 8 slots, chain 0->4->7 (unfed slots between)");

  // A part selecting a slot >= count plays dry.
  const auto c = renderScene([](pe_engine* e) { pe_set_part_param(e, 10, PE_P_FX_SELECT, 5); }, kSr * 2);
  const auto d = renderScene([](pe_engine* e) { pe_set_part_param(e, 10, PE_P_MFX_SEND, 0); }, kSr * 2);
  same(c, d, "FX_SELECT >= slot count == send off (dry)");

  // count 2 with slot 1 <- 0 == chain mode 1 when slot 2 has no feeders.
  const auto f = renderScene([](pe_engine* e) {
    pe_set_part_param(e, 10, PE_P_MFX_SEND, 0);
    legacyChain(e, 1);
  }, kSr * 2);
  const auto g = renderScene([](pe_engine* e) {
    pe_set_part_param(e, 10, PE_P_MFX_SEND, 0);
    pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 2);
    pe_set_fx_param(e, 1, PE_FX_INPUT, 0);
  }, kSr * 2);
  same(f, g, "slot count 2 (1 <- 0) == chain mode 1 with unfed slot 2");

  // Fan-out: slots 1 and 2 both take slot 0; output louder than one branch.
  const auto h = renderScene([](pe_engine* e) {
    for (int p : {8, 9, 10}) pe_set_part_param(e, p, PE_P_MFX_SEND, 0);
    pe_set_fx_param(e, 1, PE_FX_INPUT, 0);
    pe_set_fx_param(e, 2, PE_FX_INPUT, 0);
    pe_set_fx_param(e, 1, PE_FX_TYPE, mfx("LPF Sweep"));
    pe_set_fx_param(e, 2, PE_FX_TYPE, mfx("LPF Sweep"));
  }, kSr * 2);
  const auto i = renderScene([](pe_engine* e) {
    for (int p : {8, 9, 10}) pe_set_part_param(e, p, PE_P_MFX_SEND, 0);
    pe_set_fx_param(e, 1, PE_FX_INPUT, 0);
    pe_set_fx_param(e, 1, PE_FX_TYPE, mfx("LPF Sweep"));
  }, kSr * 2);
  std::vector<float> diff(h.size());
  for (size_t k = 0; k < h.size(); ++k) diff[k] = h[k] - i[k];
  CHECK(analyze(h).finite && rmsOf(diff) > 1e-3f, "fan-out adds the second branch (diff rms %g)", rmsOf(diff));

  // 8-slot serial chain stays finite and audible.
  const auto j = renderScene([](pe_engine* e) {
    pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 8);
    const char* types[8] = {"Delay", "Chorus/Flanger", "Phaser", "LPF Sweep", "Reverb Room", "Distortion",
                            "Compressor", "Reverb Hall"};
    for (int s = 0; s < 8; ++s) {
      pe_set_fx_param(e, s, PE_FX_TYPE, mfx(types[s]));
      pe_set_fx_param(e, s, PE_FX_ON, 1);
      if (s > 0) pe_set_fx_param(e, s, PE_FX_INPUT, s - 1);
    }
  }, kSr * 3);
  const Stats st = analyze(j);
  CHECK(st.finite && st.peak <= 1.0f && st.rms > 0.01, "8-slot chain: finite %d peak %g rms %g", st.finite,
        st.peak, st.rms);
}

// Idle parking: unfed slots park (running mask), wake exactly on input,
// identical to parking off until the wake, same level after it.
void testParking() {
  auto setup = [](pe_engine* e) {
    pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 8);
    for (int s = 0; s < 8; ++s) {
      pe_set_fx_param(e, s, PE_FX_TYPE, mfx(s % 2 ? "Reverb Hall" : "Chorus/Flanger"));
      pe_set_fx_param(e, s, PE_FX_ON, 1);
    }
    pe_set_part_param(e, 10, PE_P_FX_SELECT, 5);  // send off: slots unfed
    pe_set_fx_param(e, 6, PE_FX_INPUT, 5);
  };
  std::vector<float> pre[2], post[2];
  for (int park = 1; park >= 0; --park) {
    pe_engine* e = pe_create(kSr);
    pulse::internal::coreOf(e)->setFxParking(park != 0);
    setup(e);
    for (int s = 0; s < 16; ++s) pe_set_step(e, 0, s, 1, 60, -1, -1, -1, 1, 0.5f);
    pe_play(e);
    pre[park] = render(e, kSr * 5);
    const int mask = pe_get_fx_running_mask(e);
    if (park) CHECK(mask == 0, "all 8 unfed slots parked, mask %#x", mask);
    else CHECK(mask == 0xFF, "parking off: all slots run, mask %#x", mask);
    pe_set_part_param(e, 10, PE_P_MFX_SEND, 1);  // route the pad -> slot 5 -> slot 6
    pe_note_on(e, 10, 60, 1.0f);
    post[park] = render(e, kSr * 2);
    if (park) CHECK(pe_get_fx_running_mask(e) == ((1 << 5) | (1 << 6)), "woken slots 5/6, mask %#x",
                    pe_get_fx_running_mask(e));
    pe_note_off(e, 10, -1);
    render(e, kSr * 2);
    if (park) CHECK((pe_get_fx_running_mask(e) & 0x60) == 0x60, "routed slots keep running through silence");
    pe_set_part_param(e, 10, PE_P_MFX_SEND, 0);  // unroute
    render(e, kSr * 40);  // reverb tail decays to exact zero -> parks again
    if (park) CHECK((pe_get_fx_running_mask(e) & 0x60) == 0, "slots 5/6 parked after the tail, mask %#x",
                    pe_get_fx_running_mask(e));
    pe_destroy(e);
  }
  same(pre[1], pre[0], "parking on == off while slots are idle");
  const float r1 = rmsOf(post[1]), r0 = rmsOf(post[0]);
  CHECK(r1 > 0.001f && std::fabs(20.0f * std::log10(r1 / r0)) < 0.5f, "after wake: same level (%g vs %g)", r1, r0);
  // Watch pseudo-parts via the readout block.
  pe_engine* e = pe_create(kSr);
  setup(e);
  const int32_t pairs[] = {PE_WATCH_FX_BASE + 6, PE_FX_INPUT, PE_WATCH_FX_BASE + 6, PE_WATCH_FX_RUNNING,
                           PE_WATCH_FX_BASE + 7, PE_FX_TYPE, 0, PE_P_LEVEL};
  CHECK(pe_set_watch(e, pairs, 4) == PE_OK, "fx watch pairs accepted");
  pe_set_part_param(e, 10, PE_P_MFX_SEND, 1);
  const int32_t bad[] = {PE_WATCH_FX_BASE + 8, 0};
  const int32_t bad2[] = {PE_WATCH_FX_BASE, 6};
  CHECK(pe_set_watch(e, bad, 1) == PE_ERR_INVALID_ARG && pe_set_watch(e, bad2, 1) == PE_ERR_INVALID_ARG,
        "fx watch range");
  pe_note_on(e, 10, 60, 1.0f);
  render(e, 512);
  float ro[PE_READOUT_MAX_WORDS];
  CHECK(pe_read_state(e, ro, PE_READOUT_MAX_WORDS) == PE_READOUT_HEADER_WORDS + 4, "readout words");
  CHECK(ro[64] == 5.0f && ro[65] == 1.0f && ro[66] == static_cast<float>(mfx("Reverb Hall")),
        "watch values %g %g %g", ro[64], ro[65], ro[66]);
  pe_destroy(e);
}

// ---- blob helpers
struct Blob {
  std::vector<uint8_t> b;
  void u32(uint32_t v) { for (int i = 0; i < 4; ++i) b.push_back(static_cast<uint8_t>(v >> (8 * i))); }
  void f32(float f) { uint32_t u; std::memcpy(&u, &f, 4); u32(u); }
  size_t sec(int id) { u32(static_cast<uint32_t>(id)); u32(0); return b.size(); }
  void end(size_t at) { const uint32_t n = static_cast<uint32_t>(b.size() - at); std::memcpy(&b[at - 4], &n, 4); }
  std::vector<uint8_t> finish() {
    std::vector<uint8_t> out;
    Blob h;
    h.u32(PE_PATTERN_BLOB_MAGIC);
    h.u32(1u | (16u << 16));
    h.u32(static_cast<uint32_t>(16 + b.size()));
    h.u32(0);
    out = h.b;
    out.insert(out.end(), b.begin(), b.end());
    return out;
  }
};

void testBlob() {
  CHECK(pe_pattern_blob_version() == 1 && pe_pattern_blob_minor() == 1, "blob version 1.1");
  auto load = [](const std::vector<uint8_t>& blob) {
    pe_engine* e = pe_create(kSr);
    const int r = pe_load_pattern_blob(e, blob.data(), static_cast<int>(blob.size()), PE_TARGET_ACTIVE);
    render(e, 64);
    return std::make_pair(e, r);
  };
  // Old blob (minor 0): GLOBALS with FX_CHAIN 3 -> alias.
  Blob o;
  size_t s = o.sec(PE_BLOB_GLOBALS);
  o.u32(1); o.u32(PE_G_FX_CHAIN); o.f32(3);
  o.end(s);
  auto [e1, r1] = load(o.finish());
  CHECK(r1 == PE_OK && pe_get_live_fx(e1, 1, PE_FX_INPUT) == 0.0f && pe_get_live_fx(e1, 2, PE_FX_INPUT) == 1.0f,
        "old blob chain alias");
  pe_destroy(e1);
  // New blob: 8 FX slots + routing section (overrides the alias).
  Blob n;
  s = n.sec(PE_BLOB_GLOBALS);
  n.u32(1); n.u32(PE_G_FX_CHAIN); n.f32(3);
  n.end(s);
  s = n.sec(PE_BLOB_FX);
  n.u32(8);
  for (int k = 0; k < 8; ++k) { n.u32(1); n.f32(static_cast<float>(k)); n.f32(0); n.f32(0); }
  n.end(s);
  s = n.sec(PE_BLOB_FX_MOTION);
  n.u32(1); n.u32(7u | (3u << 8) | (0xFFu << 16)); n.f32(0.25f); n.f32(kNaN);
  n.end(s);
  s = n.sec(PE_BLOB_FX_ROUTING);
  n.u32(6); n.u32(6);
  for (int32_t in : {-1, -1, -1, 2, 0, 4}) n.u32(static_cast<uint32_t>(in));
  n.end(s);
  auto [e2, r2] = load(n.finish());
  CHECK(r2 == PE_OK, "new blob loads (%d)", r2);
  CHECK(pe_get_live_fx(e2, 1, PE_FX_INPUT) == -1.0f && pe_get_live_fx(e2, 2, PE_FX_INPUT) == -1.0f &&
            pe_get_live_fx(e2, 3, PE_FX_INPUT) == 2.0f && pe_get_live_fx(e2, 5, PE_FX_INPUT) == 4.0f &&
            pe_get_live_fx(e2, 7, PE_FX_TYPE) == 7.0f && pe_get_live_global(e2, PE_G_FX_SLOT_COUNT) == 6.0f,
        "routing section applied");
  pe_destroy(e2);
  // Invalid routing (input >= own index) rejects the whole blob.
  Blob bad;
  s = bad.sec(PE_BLOB_FX_ROUTING);
  bad.u32(3); bad.u32(2); bad.u32(static_cast<uint32_t>(-1)); bad.u32(1);
  bad.end(s);
  auto [e3, r3] = load(bad.finish());
  CHECK(r3 == PE_ERR_INVALID_ARG, "cyclic/self input rejected (%d)", r3);
  pe_destroy(e3);
  Blob bad2;
  s = bad2.sec(PE_BLOB_FX_ROUTING);
  bad2.u32(9); bad2.u32(0);
  bad2.end(s);
  auto [e4, r4] = load(bad2.finish());
  CHECK(r4 == PE_ERR_INVALID_ARG, "slot count 9 rejected");
  pe_destroy(e4);
}

void testCommandValidation() {
  pe_engine* e = pe_create(kSr);
  CHECK(pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 8) == PE_OK, "count");
  CHECK(pe_set_fx_motion(e, 7, 0, 1, 0.5f, 0.5f) == PE_OK && pe_set_fx_motion(e, 8, 0, 1, 0, 0) == PE_ERR_INVALID_ARG,
        "motion slots");
  CHECK(pe_clear_fx_motion(e, 7) == PE_OK && pe_clear_fx_motion(e, 8) == PE_ERR_INVALID_ARG, "clear slots");
  CHECK(pe_add_timed_event(e, 0, PE_EV_FX_PARAM, 7, PE_FX_INPUT, 6, 0) == PE_OK &&
            pe_add_timed_event(e, 0, PE_EV_FX_PARAM, 7, PE_FX_INPUT, 7, 0) == PE_ERR_INVALID_ARG &&
            pe_add_timed_event(e, 0, PE_EV_FX_PARAM, 8, PE_FX_ON, 1, 0) == PE_ERR_INVALID_ARG,
        "timed fx events");
  CHECK(pe_set_part_param(e, 3, PE_P_FX_SELECT, 7) == PE_OK, "fx select 7");
  pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 99);
  render(e, 64);
  CHECK(pe_get_live_global(e, PE_G_FX_SLOT_COUNT) == 8.0f && pe_get_live_param(e, 3, PE_P_FX_SELECT) == 7.0f,
        "clamps %g", pe_get_live_global(e, PE_G_FX_SLOT_COUNT));
  pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 0);
  render(e, 64);
  CHECK(pe_get_live_global(e, PE_G_FX_SLOT_COUNT) == 1.0f, "count >= 1");
  pe_destroy(e);
  pe_engine* d = pe_create(kSr);
  render(d, 64);
  CHECK(pe_get_live_global(d, PE_G_FX_SLOT_COUNT) == 3.0f && pe_get_live_fx(d, 5, PE_FX_ON) == 1.0f,
        "defaults: 3 slots, extra slots ON");
  pe_destroy(d);
}

// CPU: 8 active (fed, heavy) slots vs 3, and 8 idle slots vs 1 slot.
double benchMs(const std::function<void(pe_engine*)>& setup, bool parking, int seconds = 10) {
  pe_engine* e = pe_create(kSr);
  pulse::internal::coreOf(e)->setFxParking(parking);
  for (int s = 0; s < 16; ++s) {
    pe_set_step(e, 0, s, 1, 60, -1, -1, -1, 1, 0.5f);
    pe_set_step(e, 2, s, 1, 60, -1, -1, -1, 0.6f, 0.3f);
    if (s % 4 == 0) pe_set_step(e, 10, s, 1, 60, 64, 67, -1, 0.7f, 2.0f);
  }
  setup(e);
  pe_play(e);
  render(e, kSr * 4, 128);  // warm-up (and let idle slots park)
  std::vector<float> buf(256);
  const auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < seconds * kSr / 128; ++i) pe_render(e, nullptr, buf.data(), 128);
  const auto t1 = std::chrono::steady_clock::now();
  pe_destroy(e);
  return std::chrono::duration<double, std::milli>(t1 - t0).count();
}

void benchCpu() {
  const char* heavy[8] = {"Reverb Hall", "Shimmer", "Chorus/Flanger", "Plate Reverb", "Phaser", "Tape Delay",
                          "Granular Cloud", "Reverb Room"};
  auto fed = [&](int count) {
    return [=](pe_engine* e) {
      pe_set_global_param(e, PE_G_FX_SLOT_COUNT, count);
      for (int s = 0; s < count; ++s) {
        pe_set_fx_param(e, s, PE_FX_TYPE, mfx(heavy[s]));
        pe_set_fx_param(e, s, PE_FX_ON, 1);
      }
      const int parts[3] = {0, 2, 10};
      for (int k = 0; k < count; ++k) {  // every slot fed: parts round-robin + chain
        if (k < 3) {
          pe_set_part_param(e, parts[k], PE_P_MFX_SEND, 1);
          pe_set_part_param(e, parts[k], PE_P_FX_SELECT, k);
        } else {
          pe_set_fx_param(e, k, PE_FX_INPUT, k - 3);
        }
      }
    };
  };
  auto idle = [&](int count) {
    return [=](pe_engine* e) {
      pe_set_global_param(e, PE_G_FX_SLOT_COUNT, count);
      for (int s = 0; s < count; ++s) {
        pe_set_fx_param(e, s, PE_FX_TYPE, mfx(heavy[s]));
        pe_set_fx_param(e, s, PE_FX_ON, 1);
      }
    };
  };
  const int secs = 10;
  const double rt = secs * 1000.0;
  const double base = benchMs([](pe_engine* e) { pe_set_global_param(e, PE_G_FX_SLOT_COUNT, 1); }, true, secs);
  const double a3 = benchMs(fed(3), true, secs), a8 = benchMs(fed(8), true, secs);
  const double i8 = benchMs(idle(8), true, secs), i8off = benchMs(idle(8), false, secs);
  std::printf("  CPU (10 s audio, 128-frame blocks, 48 kHz, 3 parts playing):\n");
  std::printf("    1 slot (unfed)            %7.1f ms  (%.2f %% of real time)\n", base, 100 * base / rt);
  std::printf("    3 slots fed (heavy)       %7.1f ms  (%.2f %%)\n", a3, 100 * a3 / rt);
  std::printf("    8 slots fed (heavy)       %7.1f ms  (%.2f %%)\n", a8, 100 * a8 / rt);
  std::printf("    8 slots idle, parking on  %7.1f ms  (%.2f %%)\n", i8, 100 * i8 / rt);
  std::printf("    8 slots idle, parking off %7.1f ms  (%.2f %%)\n", i8off, 100 * i8off / rt);
  CHECK(i8 < base * 1.5 + 5.0, "8 idle slots cost ~0 (%g ms vs %g ms with 1 slot)", i8, base);
  CHECK(a8 < rt * 0.5, "8 heavy slots well under real time (%g ms per %g ms)", a8, rt);
}

}  // namespace

int main(int argc, char** argv) {
  testCommandValidation();
  testMigrationIdentity();
  testIndexInvarianceAndManySlots();
  testParking();
  testBlob();
  if (!(argc > 1 && std::strcmp(argv[1], "--no-bench") == 0)) benchCpu();
  return finish("test_fx_slots");
}
