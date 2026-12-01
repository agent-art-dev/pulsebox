// test_wire.cpp — wire formats v1 (docs/PERFORMANCE.md "Wire formats"):
// pattern blob == command push (render-identical, PENDING + ACTIVE), binary
// batch == direct calls, blob/batch fuzzing (safe rejection, no state change),
// staging back-pressure, watch list + readout block, idle-skip render identity
// (mute/unmute, idle FX slots), ROM render API, BPM scan range.
#include <cstring>
#include <atomic>
#include <random>
#include <thread>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {

constexpr int kSr = 48000;

// ---------------------------------------------------------------- encoders
struct Buf {
  std::vector<uint8_t> b;
  void u8(int v) { b.push_back(static_cast<uint8_t>(v)); }
  void u16(int v) { u8(v & 255); u8((v >> 8) & 255); }
  void u32(uint32_t v) { for (int i = 0; i < 4; ++i) u8((v >> (8 * i)) & 255); }
  void i32(int32_t v) { u32(static_cast<uint32_t>(v)); }
  void f32(float f) { uint32_t u; std::memcpy(&u, &f, 4); u32(u); }
  void patch32(size_t at, uint32_t v) { for (int i = 0; i < 4; ++i) b[at + i] = (v >> (8 * i)) & 255; }
};

// One recorded command (also re-encodable as a binary record).
struct Cmd {
  int op;
  std::vector<uint32_t> w;  // words
};
uint32_t F(float f) { uint32_t u; std::memcpy(&u, &f, 4); return u; }
uint32_t I(int32_t v) { return static_cast<uint32_t>(v); }

// Random pattern, kept as typed data so both a command list and a blob can be made.
struct StepRec { int part, step, on, n[4]; float vel, gate; };
struct LaneRec { int part, param; uint32_t mask[4]; std::vector<float> v; };
struct FxRec { uint32_t flags; float type, p1, p2; };
struct FxmRec { int slot, step, on; float p1, p2; };
struct EvRec { int tick, type, part, param; float v, v2; };
struct Pat {
  std::vector<std::pair<int, float>> globals;
  float pp[PE_NUM_PART_SLOTS][PE_P_COUNT];
  std::vector<StepRec> steps;
  std::vector<LaneRec> lanes;
  std::vector<FxRec> fx;
  std::vector<FxmRec> fxm;
  std::vector<EvRec> ev;
};

const int kMotion[] = {1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 19, 26, 27, 28, 29, 31, 34};

Pat randomPattern(uint32_t seed, bool heavy) {
  std::mt19937 rng(seed);
  auto U = [&](float a, float b) { return std::uniform_real_distribution<float>(a, b)(rng); };
  auto R = [&](int n) { return static_cast<int>(rng() % static_cast<uint32_t>(n)); };
  Pat p;
  p.globals = {{PE_G_BPM, U(90, 160)}, {PE_G_SWING, U(-0.3f, 0.3f)}, {PE_G_LENGTH, static_cast<float>(16 * (1 + R(4)))},
               {PE_G_PATTERN_LEVEL, U(0.5f, 0.9f)}, {PE_G_MFX_TYPE, static_cast<float>(R(pe_table_count(PE_TABLE_MFX)))},
               {PE_G_LAST_STEP, static_cast<float>(12 + R(5))}, {PE_G_ROLL_TYPE, static_cast<float>(2 + R(3))},
               {PE_G_FX_CHAIN, static_cast<float>(R(4))}};
  for (auto& row : p.pp)
    for (float& v : row) v = NAN;
  const int synth = [] { for (int i = 0; i < pe_table_count(PE_TABLE_OSC); ++i) if (pe_table_category(PE_TABLE_OSC, i) == PE_OSC_CAT_SYNTH) return i; return 0; }();
  for (int part = 0; part < PE_NUM_PARTS; ++part) {
    p.pp[part][PE_P_LEVEL] = U(0.3f, 0.8f);
    p.pp[part][PE_P_PAN] = U(-0.5f, 0.5f);
    p.pp[part][PE_P_CUTOFF] = U(0.3f, 1.0f);
    p.pp[part][PE_P_MFX_SEND] = static_cast<float>(R(2));
    p.pp[part][PE_P_FX_SELECT] = static_cast<float>(R(3));
    if (part >= 8) {
      p.pp[part][PE_P_OSC_TYPE] = static_cast<float>(synth + R(6));
      p.pp[part][PE_P_VOICE_ASSIGN] = static_cast<float>(R(4));
    }
    if (R(3) == 0) p.pp[part][PE_P_ACCENT_GROUP] = static_cast<float>(1 + R(2));
    if (R(4) == 0) p.pp[part][PE_P_MOTION_SEQ] = static_cast<float>(1 + R(2));
    if (R(5) == 0) p.pp[part][PE_P_IFX_ON] = 1.0f;
  }
  p.pp[16][PE_P_LEVEL] = U(0, 1);
  p.pp[17][PE_P_LEVEL] = U(0, 1);
  for (int part = 0; part < PE_NUM_PART_SLOTS; ++part)
    for (int s = 0; s < (heavy ? 128 : 32); ++s)
      if (R(heavy ? 2 : 4) == 0) {
        StepRec r{part, s, 1, {36 + R(40), R(3) ? -1 : 40 + R(30), -1, -1}, U(0.3f, 1), U(0.05f, part >= 8 ? 3.0f : 0.9f)};
        p.steps.push_back(r);
      }
  p.steps.push_back(StepRec{3, 5, 0, {60, -1, -1, -1}, 1, 0.5f});  // explicit off record
  for (int part = 0; part < PE_NUM_PART_SLOTS; ++part) {
    const int nl = part >= 16 ? 1 : (heavy ? 23 : R(3));
    for (int k = 0; k < nl; ++k) {
      LaneRec l{};
      l.part = part;
      l.param = part >= 16 ? PE_P_LEVEL : kMotion[heavy ? k : R(23)];
      for (int s = 0; s < 128; ++s)
        if (heavy || R(6) == 0) {
          l.mask[s >> 5] |= 1u << (s & 31);
          l.v.push_back(l.param == PE_P_PITCH ? U(-12, 12) : (l.param == PE_P_PAN || l.param == PE_P_MOD_DEPTH || l.param == PE_P_EG_INT ? U(-1, 1) : U(0, 1)));
        }
      if (!l.v.empty()) p.lanes.push_back(l);
    }
  }
  for (int s = 0; s < 3; ++s) p.fx.push_back(FxRec{static_cast<uint32_t>(R(8)), static_cast<float>(R(pe_table_count(PE_TABLE_MFX))), U(0, 1), U(0, 1)});
  for (int i = 0; i < (heavy ? 384 : 12); ++i)
    p.fxm.push_back(FxmRec{R(3), heavy ? i % 128 : R(128), R(3) - 1, R(4) ? U(0, 1) : NAN, R(4) ? U(0, 1) : NAN});
  for (int i = 0; i < (heavy ? 4096 : 40); ++i) {
    const int type = R(PE_EV_COUNT);
    EvRec e{R(16 * 24), type, R(16), 0, U(0, 1), U(0, 1)};
    if (type == PE_EV_NOTE_ON) e.param = 40 + R(40);
    if (type == PE_EV_NOTE_OFF) e.param = -1;
    if (type == PE_EV_PART_PARAM) { e.param = PE_P_CUTOFF; }
    if (type == PE_EV_GLOBAL_PARAM) { e.param = PE_G_SWING; e.v = U(-0.2f, 0.2f); }
    if (type == PE_EV_FX_PARAM) { e.part = R(3); e.param = 1 + R(2); }
    if (type == PE_EV_RIBBON) e.param = R(4);
    if (type == PE_EV_PITCH_BEND) e.v = U(-2, 2);
    if (type == PE_EV_MUTE) e.v = 0.0f;
    p.ev.push_back(e);
  }
  return p;
}

// Command sequence equivalent to the blob (after pe_clear_pattern on the target).
std::vector<Cmd> patternCommands(const Pat& p) {
  std::vector<Cmd> c;
  for (auto& g : p.globals) c.push_back({PE_OP_SET_GLOBAL_PARAM, {I(g.first), F(g.second)}});
  for (int s = 0; s < PE_NUM_PART_SLOTS; ++s)
    for (int id = 0; id < PE_P_COUNT; ++id)
      if (!std::isnan(p.pp[s][id])) c.push_back({PE_OP_SET_PART_PARAM, {I(s), I(id), F(p.pp[s][id])}});
  for (auto& r : p.steps)
    c.push_back({PE_OP_SET_STEP, {I(r.part), I(r.step), I(r.on), I(r.n[0]), I(r.n[1]), I(r.n[2]), I(r.n[3]), F(r.vel), F(r.gate)}});
  for (auto& l : p.lanes) {
    size_t k = 0;
    for (int s = 0; s < 128; ++s)
      if (l.mask[s >> 5] >> (s & 31) & 1u) c.push_back({PE_OP_SET_MOTION, {I(l.part), I(l.param), I(s), F(l.v[k++])}});
  }
  for (size_t s = 0; s < p.fx.size(); ++s) {
    const FxRec& f = p.fx[s];
    if (f.flags & 1) c.push_back({PE_OP_SET_FX_PARAM, {I(static_cast<int>(s)), I(PE_FX_TYPE), F(f.type)}});
    if (f.flags & 2) c.push_back({PE_OP_SET_FX_PARAM, {I(static_cast<int>(s)), I(PE_FX_P1), F(f.p1)}});
    if (f.flags & 4) c.push_back({PE_OP_SET_FX_PARAM, {I(static_cast<int>(s)), I(PE_FX_P2), F(f.p2)}});
  }
  for (auto& m : p.fxm) c.push_back({PE_OP_SET_FX_MOTION, {I(m.slot), I(m.step), I(m.on), F(m.p1), F(m.p2)}});
  for (auto& e : p.ev) c.push_back({PE_OP_ADD_TIMED_EVENT, {I(e.tick), I(e.type), I(e.part), I(e.param), F(e.v), F(e.v2)}});
  return c;
}

std::vector<uint8_t> patternBlob(const Pat& p) {
  Buf b;
  b.u32(PE_PATTERN_BLOB_MAGIC); b.u16(1); b.u16(16); b.u32(0); b.u32(0);
  auto section = [&](int id, const Buf& body) { b.u16(id); b.u16(0); b.u32(static_cast<uint32_t>(body.b.size())); b.b.insert(b.b.end(), body.b.begin(), body.b.end()); };
  // deliberately not in id order: order must not matter
  Buf ev; ev.u32(static_cast<uint32_t>(p.ev.size()));
  for (auto& e : p.ev) { ev.i32(e.tick); ev.u8(e.type); ev.u8(e.part); ev.u16(e.param & 0xFFFF); ev.f32(e.v); ev.f32(e.v2); }
  section(PE_BLOB_EVENTS, ev);
  Buf g; g.u32(static_cast<uint32_t>(p.globals.size()));
  for (auto& x : p.globals) { g.u32(x.first); g.f32(x.second); }
  section(PE_BLOB_GLOBALS, g);
  Buf pp; pp.u32(PE_NUM_PART_SLOTS); pp.u32(PE_P_COUNT);
  for (auto& row : p.pp) for (float v : row) pp.f32(v);
  section(PE_BLOB_PART_PARAMS, pp);
  Buf st; st.u32(static_cast<uint32_t>(p.steps.size()));
  for (auto& r : p.steps) { st.u8(r.part); st.u8(r.step); st.u8(r.on); st.u8(0); for (int k = 0; k < 4; ++k) st.u8(r.n[k] & 255); st.f32(r.vel); st.f32(r.gate); }
  section(PE_BLOB_STEPS, st);
  Buf mo; mo.u32(static_cast<uint32_t>(p.lanes.size()));
  for (auto& l : p.lanes) { mo.u8(l.part); mo.u8(l.param); mo.u16(0); for (uint32_t m : l.mask) mo.u32(m); for (float v : l.v) mo.f32(v); }
  section(PE_BLOB_MOTION, mo);
  Buf unk; unk.u32(0xDEADBEEF); section(42, unk);  // unknown section: skipped
  Buf fx; fx.u32(static_cast<uint32_t>(p.fx.size()));
  for (auto& f : p.fx) { fx.u32(f.flags); fx.f32(f.type); fx.f32(f.p1); fx.f32(f.p2); }
  section(PE_BLOB_FX, fx);
  Buf fm; fm.u32(static_cast<uint32_t>(p.fxm.size()));
  for (auto& m : p.fxm) { fm.u8(m.slot); fm.u8(m.step); fm.u8(m.on & 255); fm.u8(0); fm.f32(m.p1); fm.f32(m.p2); }
  section(PE_BLOB_FX_MOTION, fm);
  b.patch32(8, static_cast<uint32_t>(b.b.size()));
  return b.b;
}

void encode(Buf& b, const Cmd& c) {
  b.u16(c.op); b.u16(static_cast<int>(c.w.size()));
  for (uint32_t w : c.w) b.u32(w);
}
void blobRecord(Buf& b, const std::vector<uint8_t>& blob, int target) {
  const uint32_t words = 1 + static_cast<uint32_t>((blob.size() + 3) / 4);
  b.u16(PE_OP_PATTERN_BLOB); b.u16(0xFFFF); b.u32(words); b.i32(target);
  b.b.insert(b.b.end(), blob.begin(), blob.end());
  while (b.b.size() % 4) b.u8(0);
}

int32_t batch(pe_engine* e, const Buf& b) {
  int32_t consumed = 0, r;
  size_t off = 0;
  while ((r = pe_cmd_batch(e, b.b.data() + off, static_cast<int32_t>(b.b.size() - off), &consumed)) == PE_ERR_QUEUE_FULL) {
    off += static_cast<size_t>(consumed);
    float dummy[2];
    pe_render(e, nullptr, dummy, 0);  // drain
  }
  return r;
}

void direct(pe_engine* e, const std::vector<Cmd>& cmds) {
  Buf b;
  for (auto& c : cmds) encode(b, c);
  CHECK(batch(e, b) == PE_OK, "batch failed");
}

bool same(const std::vector<float>& a, const std::vector<float>& b, const char* what) {
  size_t diff = 0, first = SIZE_MAX;
  for (size_t i = 0; i < a.size() && i < b.size(); ++i)
    if (!(a[i] == b[i])) { ++diff; if (first == SIZE_MAX) first = i; }
  CHECK(a.size() == b.size() && diff == 0, "%s: %zu samples differ (first at %zu)", what, diff, first);
  return diff == 0;
}

void base(pe_engine* e) {
  pe_rom_generate(e, 0, 4);
  pe_set_global_param(e, PE_G_MFX_ON, 1);
}

// ---------------------------------------------------------------- tests
void testBlobEqualsCommands(uint32_t seed, bool heavy) {
  const Pat p = randomPattern(seed, heavy);
  const auto cmds = patternCommands(p);
  const auto blob = patternBlob(p);
  // PENDING + commit vs. commands into PENDING + commit.
  pe_engine* a = pe_create(kSr);
  pe_engine* b = pe_create(kSr);
  base(a); base(b);
  pe_set_edit_target(a, PE_TARGET_PENDING);
  pe_clear_pattern(a);
  direct(a, cmds);
  pe_set_edit_target(a, PE_TARGET_ACTIVE);
  pe_commit_pending(a, PE_COMMIT_NOW);
  CHECK(pe_load_pattern_blob(b, blob.data(), static_cast<int32_t>(blob.size()), PE_TARGET_PENDING) == PE_OK, "blob rejected (seed %u)", seed);
  pe_commit_pending(b, PE_COMMIT_NOW);
  pe_play(a); pe_play(b);
  same(render(a, kSr * 3), render(b, kSr * 3), heavy ? "blob PENDING (heavy) == commands" : "blob PENDING == commands");
  // Pattern switch at loop end, while playing, to the same (second) pattern.
  const Pat q = randomPattern(seed + 1000, false);
  const auto qb = patternBlob(q);
  pe_set_edit_target(a, PE_TARGET_PENDING);
  pe_clear_pattern(a);
  direct(a, patternCommands(q));
  pe_set_edit_target(a, PE_TARGET_ACTIVE);
  pe_commit_pending(a, PE_COMMIT_AT_LOOP_END);
  Buf rec;
  blobRecord(rec, qb, PE_TARGET_PENDING);
  encode(rec, Cmd{PE_OP_COMMIT_PENDING, {I(PE_COMMIT_AT_LOOP_END)}});
  CHECK(batch(b, rec) == PE_OK, "blob record batch");
  same(render(a, kSr * 6), render(b, kSr * 6), "loop-end switch via blob record == commands");
  pe_destroy(a); pe_destroy(b);

  // ACTIVE target: clear_pattern + commands on ACTIVE vs blob ACTIVE, while playing.
  a = pe_create(kSr); b = pe_create(kSr);
  base(a); base(b);
  pe_play(a); pe_play(b);
  same(render(a, 7000), render(b, 7000), "pre-roll");
  pe_clear_pattern(a);
  direct(a, cmds);
  CHECK(pe_load_pattern_blob(b, blob.data(), static_cast<int32_t>(blob.size()), PE_TARGET_ACTIVE) == PE_OK, "blob ACTIVE");
  // Note: commands on ACTIVE take effect one by one and a COMMIT_NOW-like
  // publish fires events only after the current tick: compare from here.
  same(render(a, kSr * 3), render(b, kSr * 3), "blob ACTIVE == clear + commands");
  pe_destroy(a); pe_destroy(b);
}

void testBatchEqualsDirect() {
  const Pat p = randomPattern(7, false);
  const auto cmds = patternCommands(p);
  pe_engine* a = pe_create(kSr);
  pe_engine* b = pe_create(kSr);
  for (auto& c : cmds) {  // direct C calls
    const auto& w = c.w;
    auto fi = [&](int k) { return static_cast<int32_t>(w[k]); };
    auto ff = [&](int k) { float f; std::memcpy(&f, &w[k], 4); return f; };
    switch (c.op) {
      case PE_OP_SET_GLOBAL_PARAM: pe_set_global_param(a, fi(0), ff(1)); break;
      case PE_OP_SET_PART_PARAM: pe_set_part_param(a, fi(0), fi(1), ff(2)); break;
      case PE_OP_SET_STEP: pe_set_step(a, fi(0), fi(1), fi(2), fi(3), fi(4), fi(5), fi(6), ff(7), ff(8)); break;
      case PE_OP_SET_MOTION: pe_set_motion(a, fi(0), fi(1), fi(2), ff(3)); break;
      case PE_OP_SET_FX_PARAM: pe_set_fx_param(a, fi(0), fi(1), ff(2)); break;
      case PE_OP_SET_FX_MOTION: pe_set_fx_motion(a, fi(0), fi(1), fi(2), ff(3), ff(4)); break;
      case PE_OP_ADD_TIMED_EVENT: pe_add_timed_event(a, fi(0), fi(1), fi(2), fi(3), ff(4), ff(5)); break;
    }
  }
  pe_play(a);
  pe_set_step_jump128(a, 0x80000001u, 0, 0, 0);
  pe_ribbon(a, 9, 1, 0.5f, 0.3f, 1);
  Buf bb;
  for (auto& c : cmds) encode(bb, c);
  encode(bb, Cmd{PE_OP_PLAY, {}});
  encode(bb, Cmd{PE_OP_SET_STEP_JUMP128, {0x80000001u, 0, 0, 0}});
  encode(bb, Cmd{PE_OP_RIBBON, {I(9), I(1), F(0.5f), F(0.3f), I(1)}});
  // junk the decoder must skip: unknown opcode, wrong argc, invalid args, NOP padding
  encode(bb, Cmd{200, {1, 2, 3}});
  encode(bb, Cmd{PE_OP_SET_PART_PARAM, {1, 2}});
  encode(bb, Cmd{PE_OP_SET_PART_PARAM, {I(99), I(1), F(0.5f)}});
  encode(bb, Cmd{PE_OP_NOP, {0, 0}});
  CHECK(batch(b, bb) == PE_OK, "batch");
  same(render(a, kSr * 2), render(b, kSr * 2), "pe_cmd_batch == direct calls");
  uint32_t ro[PE_READOUT_MAX_WORDS];
  pe_read_state(b, ro, PE_READOUT_MAX_WORDS);
  CHECK(ro[17] == 3, "rejected records %u", ro[17]);
  CHECK(ro[16] == cmds.size() + 3, "applied records %u (expected %zu)", ro[16], cmds.size() + 3);
  // host record stop + framing error
  Buf h;
  encode(h, Cmd{PE_OP_PLAY, {}});
  encode(h, Cmd{PE_OP_HOST_SEQ, {I(5)}});
  encode(h, Cmd{PE_OP_STOP, {}});
  int32_t consumed = -1;
  CHECK(pe_cmd_batch(b, h.b.data(), static_cast<int32_t>(h.b.size()), &consumed) == PE_BATCH_HOST_RECORD && consumed == 4,
        "host record stop (consumed %d)", consumed);
  Buf t;
  encode(t, Cmd{PE_OP_PLAY, {}});
  t.u16(PE_OP_SET_STEP); t.u16(9); t.u32(1);  // truncated
  CHECK(pe_cmd_batch(b, t.b.data(), static_cast<int32_t>(t.b.size()), &consumed) == PE_ERR_INVALID_ARG && consumed == 4,
        "truncated record (consumed %d)", consumed);
  pe_destroy(a); pe_destroy(b);
}

void testFuzz() {
  const Pat p = randomPattern(11, false);
  const auto good = patternBlob(p);
  std::mt19937 rng(1234);
  pe_engine* ref = pe_create(kSr);
  pe_engine* e = pe_create(kSr);
  base(ref); base(e);
  pe_play(ref); pe_play(e);
  int accepted = 0, rejected = 0;
  for (int it = 0; it < 4000; ++it) {
    std::vector<uint8_t> b = good;
    const int mode = it % 5;
    if (mode == 0) {
      for (int k = 0; k < 1 + static_cast<int>(rng() % 4); ++k) b[rng() % b.size()] ^= static_cast<uint8_t>(1u << (rng() % 8));
    } else if (mode == 1) {
      b.resize(rng() % b.size());
    } else if (mode == 2) {
      for (int k = 0; k < 8; ++k) b[16 + rng() % (b.size() - 16)] = static_cast<uint8_t>(rng());
    } else if (mode == 3) {
      b.resize(16 + rng() % 200);
      for (size_t k = 16; k < b.size(); ++k) b[k] = static_cast<uint8_t>(rng());
      uint32_t n = static_cast<uint32_t>(b.size());
      std::memcpy(b.data() + 8, &n, 4);
    } else {
      std::vector<uint8_t> junk(rng() % 600);
      for (auto& x : junk) x = static_cast<uint8_t>(rng());
      int32_t consumed;
      const int32_t r = pe_cmd_batch(e, junk.data(), static_cast<int32_t>(junk.size()), &consumed);  // must not crash
      CHECK(consumed >= 0 && consumed <= static_cast<int32_t>(junk.size()), "consumed %d", consumed);
      (void)r;
      pe_stop(e); pe_play(e);
      pe_stop(ref); pe_play(ref);
      continue;
    }
    // Load into PENDING only: a rejected blob must leave the engine untouched,
    // an accepted one only changes PENDING (not audible without commit).
    const int32_t r = pe_load_pattern_blob(e, b.data(), static_cast<int32_t>(b.size()), PE_TARGET_PENDING);
    CHECK(r == PE_OK || r == PE_ERR_INVALID_ARG, "fuzz result %d", r);
    (r == PE_OK ? accepted : rejected)++;
    if (it % 50 == 0) {
      // junk batches may have changed globals: realign both engines
      same(render(ref, 512), render(e, 512), "fuzzed engine still renders like the reference");
    } else {
      float o[2 * 64];
      pe_render(e, nullptr, o, 64);
      pe_render(ref, nullptr, o, 64);
    }
  }
  std::printf("  fuzz: %d accepted (still valid), %d rejected\n", accepted, rejected);
  CHECK(rejected > 2000, "too few rejections");
  // A valid blob is still accepted afterwards.
  CHECK(pe_load_pattern_blob(e, good.data(), static_cast<int32_t>(good.size()), PE_TARGET_PENDING) == PE_OK, "good after fuzz");
  pe_destroy(ref); pe_destroy(e);
}

void testBackPressureAndReadout() {
  const auto blob = patternBlob(randomPattern(3, false));
  pe_engine* e = pe_create(kSr);
  const int32_t n = static_cast<int32_t>(blob.size());
  CHECK(pe_load_pattern_blob(e, blob.data(), n, PE_TARGET_PENDING) == PE_OK, "1st");
  CHECK(pe_load_pattern_blob(e, blob.data(), n, PE_TARGET_ACTIVE) == PE_OK, "2nd");
  CHECK(pe_load_pattern_blob(e, blob.data(), n, PE_TARGET_PENDING) == PE_ERR_QUEUE_FULL, "3rd must wait");
  render(e, 128);
  CHECK(pe_load_pattern_blob(e, blob.data(), n, PE_TARGET_PENDING) == PE_OK, "after render");
  CHECK(pe_load_pattern_blob(e, blob.data(), n, 2) == PE_ERR_INVALID_ARG, "bad target");
  // watch list + readout
  const int32_t pairs[] = {9, PE_P_CUTOFF, 0, PE_P_LEVEL, 16, PE_P_LEVEL, 3, PE_P_MUTE /* not motion: NaN */};
  CHECK(pe_set_watch(e, pairs, 4) == PE_OK, "watch");
  const int32_t bad[] = {18, 1};
  CHECK(pe_set_watch(e, bad, 1) == PE_ERR_INVALID_ARG, "bad watch");
  CHECK(pe_set_watch(e, pairs, PE_MAX_WATCH + 1) == PE_ERR_INVALID_ARG, "too many");
  pe_commit_pending(e, PE_COMMIT_NOW);
  pe_play(e);
  render(e, kSr);
  uint32_t ro[PE_READOUT_MAX_WORDS];
  CHECK(pe_read_state(e, ro, 10) == PE_ERR_INVALID_ARG, "capacity check");
  CHECK(pe_read_state(e, ro, PE_READOUT_MAX_WORDS) == 68, "words");
  float f[PE_READOUT_MAX_WORDS];
  std::memcpy(f, ro, sizeof ro);
  const int64_t frames = static_cast<int64_t>(ro[8]) | (static_cast<int64_t>(static_cast<int32_t>(ro[9])) << 32);
  CHECK(ro[0] == 1 && ro[1] == 68 && ro[2] == 1 && ro[3] == 1, "header");
  CHECK(static_cast<int32_t>(ro[4]) == pe_get_current_step(e) && static_cast<int32_t>(ro[5]) == pe_get_current_tick(e), "step/tick");
  CHECK(frames == pe_get_frames_rendered(e), "frames");
  CHECK(ro[15] == 4 && ro[18] == 3, "watchCount / blobs (%u)", ro[18]);
  CHECK(f[20] == pe_get_live_global(e, PE_G_BPM), "bpm");
  CHECK(f[21] == pe_get_master_level(e), "master");
  for (int pt = 0; pt < 16; ++pt) CHECK(f[41 + pt] == pe_get_part_level(e, pt), "level %d", pt);
  CHECK(f[29 + 4 + 1] == pe_get_live_fx(e, 1, 1), "liveFx");
  CHECK(f[64] == pe_get_live_param(e, 9, PE_P_CUTOFF) && f[65] == pe_get_live_param(e, 0, PE_P_LEVEL) &&
        f[66] == pe_get_live_param(e, 16, PE_P_LEVEL) && std::isnan(f[67]), "watch values");
  CHECK(ro[59] == 0 && ro[63] == 0, "host words zero");
  // watch via batch record
  Buf w; w.u16(PE_OP_SET_WATCH); w.u16(3); w.i32(1); w.i32(2); w.i32(PE_P_PAN);
  CHECK(batch(e, w) == PE_OK && pe_read_state(e, ro, PE_READOUT_MAX_WORDS) == 65, "watch record");
  pe_destroy(e);
}

// Idle skip must be bit-identical: mute/unmute while voices ring, FX slots
// that go idle and come back, chain routing, slot off with input.
void testIdleSkipIdentity() {
  pe_engine* on = pe_create(kSr);
  pe_engine* off = pe_create(kSr);
  pulse::internal::coreOf(off)->setIdleSkip(false);
  auto both = [&](auto&& f) { f(on); f(off); };
  const Pat p = randomPattern(21, false);
  const auto blob = patternBlob(p);
  both([&](pe_engine* e) {
    base(e);
    pe_load_pattern_blob(e, blob.data(), static_cast<int32_t>(blob.size()), PE_TARGET_ACTIVE);
    for (int s = 0; s < 3; ++s) { pe_set_fx_param(e, s, PE_FX_TYPE, static_cast<float>(s == 2 ? 29 : s)); pe_set_fx_param(e, s, PE_FX_ON, 1); }
    pe_set_global_param(e, PE_G_FX_CHAIN, 0);
    for (int pt = 0; pt < 16; ++pt) { pe_set_part_param(e, pt, PE_P_MFX_SEND, pt == 4 ? 1.f : 0.f); pe_set_part_param(e, pt, PE_P_FX_SELECT, 1); }
    pe_play(e);
  });
  std::vector<float> a, b;
  auto run = [&](int frames) {
    auto x = render(on, frames, 128), y = render(off, frames, 128);
    a.insert(a.end(), x.begin(), x.end());
    b.insert(b.end(), y.begin(), y.end());
  };
  run(kSr);
  // mute toggles at odd positions (16x), some parts with IFX / long notes
  for (int k = 0; k < 16; ++k) {
    both([&](pe_engine* e) { pe_set_part_param(e, k, PE_P_MUTE, 1); });
    run(1500 + 333 * k);
    if (k % 2) both([&](pe_engine* e) { pe_set_part_param(e, k, PE_P_MUTE, 0); });
  }
  // stop all sends: slot 1 delay decays to zero and goes idle; slot 0 (Delay) on, no input
  both([&](pe_engine* e) { pe_set_part_param(e, 4, PE_P_MFX_SEND, 0); });
  run(kSr * 8);
  const int64_t skipped = pulse::internal::coreOf(on)->fxSkippedBlocks(1);
  CHECK(skipped > 1000, "slot 1 never went idle (%lld blocks)", static_cast<long long>(skipped));
  CHECK(pulse::internal::coreOf(off)->fxSkippedBlocks(1) == 0, "skip disabled");
  // re-feed slot 1, change tempo while idle, switch slot off with input, chain
  both([&](pe_engine* e) { pe_set_global_param(e, PE_G_BPM, 133); pe_set_part_param(e, 4, PE_P_MFX_SEND, 1); });
  run(kSr * 2);
  both([&](pe_engine* e) { pe_set_fx_param(e, 1, PE_FX_ON, 0); pe_set_global_param(e, PE_G_FX_CHAIN, 3); });
  run(kSr * 6);
  both([&](pe_engine* e) { pe_set_fx_param(e, 1, PE_FX_ON, 1); pe_set_fx_param(e, 1, PE_FX_P1, 0.9f); for (int k = 0; k < 16; ++k) pe_set_part_param(e, k, PE_P_MUTE, 0); });
  run(kSr * 2);
  both([&](pe_engine* e) { pe_stop(e); });
  run(kSr * 6);
  both([&](pe_engine* e) { pe_note_on(e, 4, 60, 1); });
  run(kSr);
  same(a, b, "idle skip on == off (mute/unmute, idle FX, chain, tempo)");
  std::printf("  idle FX blocks skipped: slot0 %lld slot1 %lld slot2 %lld\n",
              static_cast<long long>(pulse::internal::coreOf(on)->fxSkippedBlocks(0)),
              static_cast<long long>(pulse::internal::coreOf(on)->fxSkippedBlocks(1)),
              static_cast<long long>(pulse::internal::coreOf(on)->fxSkippedBlocks(2)));
  pe_destroy(on); pe_destroy(off);
}

// Factory defaults: slots 1/2 (Delay, ON) are never fed, slot 0 off.
void testIdleDefaults() {
  pe_engine* on = pe_create(kSr);
  pe_engine* off = pe_create(kSr);
  pulse::internal::coreOf(off)->setIdleSkip(false);
  for (pe_engine* e : {on, off}) {
    for (int s = 0; s < 16; ++s) pe_set_step(e, s % 3, s, 1, 60, -1, -1, -1, 1, 0.5f);
    pe_set_part_param(e, 1, PE_P_MFX_SEND, 1);  // snare into slot 0 (off: tails only)
    pe_play(e);
  }
  std::vector<float> a = render(on, kSr * 6), b = render(off, kSr * 6);
  for (pe_engine* e : {on, off}) {
    pe_set_global_param(e, PE_G_MFX_ON, 1);
    pe_set_part_param(e, 2, PE_P_MUTE, 1);
  }
  auto a2 = render(on, kSr * 3), b2 = render(off, kSr * 3);
  a.insert(a.end(), a2.begin(), a2.end());
  b.insert(b.end(), b2.begin(), b2.end());
  same(a, b, "idle skip on == off (factory FX slots)");
  pulse::Engine* c = pulse::internal::coreOf(on);
  // Never-fed slots 1/2 are parked by the core after 3.2 s (dynamic FX slots);
  // before that the DSP's delay idle skip already skips them.
  CHECK(c->fxParked(1) && c->fxParked(2) && c->fxSkippedBlocks(1) > 10 && c->fxSkippedBlocks(0) > 300 &&
            (pe_get_fx_running_mask(on) & 6) == 0,
        "skips %lld %lld %lld", (long long)c->fxSkippedBlocks(0), (long long)c->fxSkippedBlocks(1),
        (long long)c->fxSkippedBlocks(2));
  pe_destroy(on); pe_destroy(off);
}

void testRomRender() {
  const int n = pe_table_count(PE_TABLE_ROM);
  REQUIRE(n > 10, "rom table");
  const int idx = n - 1;  // tonal wave (loop)
  const int maxf = pe_rom_max_frames(idx, 32000);
  CHECK(maxf > 0, "max frames");
  std::vector<float> buf(static_cast<size_t>(maxf));
  int32_t info[4] = {};
  const int got = pe_rom_render(idx, 32000, buf.data(), maxf, info);
  CHECK(got > 0 && got <= maxf && info[0] == got && info[1] == 1 && info[3] >= 0, "render %d", got);
  CHECK(pe_rom_render(idx, 1000, buf.data(), maxf, info) == PE_ERR_INVALID_ARG, "bad rate");
  CHECK(pe_rom_render(n, 32000, buf.data(), maxf, info) == PE_ERR_INVALID_ARG, "bad index");
  pe_engine* e = pe_create(kSr);
  float* d = pe_sample_alloc(e, PE_ROM_SLOT_BASE + idx, got, 1, 32000);
  REQUIRE(d, "alloc");
  std::memcpy(d, buf.data(), sizeof(float) * static_cast<size_t>(got));
  CHECK(pe_sample_commit(e, PE_ROM_SLOT_BASE + idx) == PE_OK, "commit");
  CHECK(pe_sample_set_points(e, PE_ROM_SLOT_BASE + idx, 0, 0, info[2], info[3]) == PE_OK, "points");
  CHECK(pe_rom_state(e, idx) == 1, "rom state");
  pe_destroy(e);
}

void testBpmRange() {
  // 4-on-the-floor clicks at 200 BPM must be folded into 70..180 (-> 100).
  pe_engine* e = pe_create(kSr);
  const int frames = kSr * 9;
  std::vector<float> in(static_cast<size_t>(frames) * 2, 0.0f);
  const double period = 60.0 / 200.0 * kSr;
  for (double t = 0; t < frames; t += period)
    for (int k = 0; k < 400 && static_cast<int>(t) + k < frames; ++k) {
      const float v = 0.9f * std::exp(-k / 60.0f) * std::sin(k * 0.3f);
      in[2 * (static_cast<size_t>(t) + k)] = in[2 * (static_cast<size_t>(t) + k) + 1] = v;
    }
  pe_bpm_scan_start(e, 8);
  render(e, frames, 256, in.data());
  render(e, kSr);  // let the analysis finish
  const float bpm = pe_get_bpm_scan_result(e);
  CHECK(pe_get_bpm_scan_state(e) == 2 && bpm >= 70.0f && bpm <= 180.0f, "bpm %.2f state %d", bpm, pe_get_bpm_scan_state(e));
  std::printf("  bpm scan of 200 BPM clicks -> %.2f\n", bpm);
  pe_destroy(e);
}

// Control thread loads blobs / batches while another thread renders (TSan).
void testConcurrentBlobs() {
  pe_engine* e = pe_create(kSr);
  std::atomic<bool> stop{false};
  std::thread audio([&] {
    std::vector<float> out(2 * 128);
    while (!stop.load()) pe_render(e, nullptr, out.data(), 128);
  });
  const auto b1 = patternBlob(randomPattern(31, false)), b2 = patternBlob(randomPattern(32, false));
  int ok = 0, full = 0;
  for (int i = 0; i < 300; ++i) {
    const auto& b = (i & 1) ? b1 : b2;
    int32_t r;
    while ((r = pe_load_pattern_blob(e, b.data(), static_cast<int32_t>(b.size()), (i % 3) ? PE_TARGET_PENDING : PE_TARGET_ACTIVE)) ==
           PE_ERR_QUEUE_FULL) {
      ++full;  // back-pressure: retry after the audio thread took a block
      std::this_thread::yield();
    }
    if (r == PE_OK) ++ok;
    if (i % 7 == 0) pe_commit_pending(e, PE_COMMIT_AT_LOOP_END);
    if (i == 10) pe_play(e);
    uint32_t ro[PE_READOUT_MAX_WORDS];
    pe_read_state(e, ro, PE_READOUT_MAX_WORDS);
  }
  stop.store(true);
  audio.join();
  CHECK(ok == 300, "concurrent blob loads ok %d (queue full %d)", ok, full);
  pe_destroy(e);
}

}  // namespace

int main() {
  CHECK(pe_wire_version() == 1 && pe_pattern_blob_version() == 1, "versions");
  for (uint32_t s = 1; s <= 4; ++s) testBlobEqualsCommands(s, false);
  testBlobEqualsCommands(99, true);
  {
    const auto heavy = patternBlob(randomPattern(99, true));
    std::printf("  heavy blob: %zu bytes, typical blob: %zu bytes\n", heavy.size(), patternBlob(randomPattern(1, false)).size());
  }
  testBatchEqualsDirect();
  testFuzz();
  testBackPressureAndReadout();
  testIdleSkipIdentity();
  testIdleDefaults();
  testConcurrentBlobs();
  testRomRender();
  testBpmRange();
  return finish("test_wire");
}
