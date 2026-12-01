// test_abi.cpp — C ABI v2: argument validation, error codes, NULL handles,
// tables, factory defaults, queue-full path, device state machine, readouts.
#include <cstring>
#include <limits>
#include <string>
#include <vector>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"

namespace {
const float kNaN = std::numeric_limits<float>::quiet_NaN();
const float kInf = std::numeric_limits<float>::infinity();

void nullHandles() {
  float buf[8] = {};
  CHECK(pe_start_audio(nullptr, 0) == PE_ERR_INVALID_ARG, "start null");
  CHECK(pe_stop_audio(nullptr) == PE_ERR_INVALID_ARG, "stop null");
  CHECK(pe_render(nullptr, nullptr, buf, 4) == PE_ERR_INVALID_ARG, "render null");
  CHECK(pe_set_edit_target(nullptr, 0) == PE_ERR_INVALID_ARG, "edit target null");
  CHECK(pe_commit_pending(nullptr, 0) == PE_ERR_INVALID_ARG, "commit null");
  CHECK(pe_set_part_param(nullptr, 0, 0, 0) == PE_ERR_INVALID_ARG, "param null");
  CHECK(pe_set_global_param(nullptr, 0, 0) == PE_ERR_INVALID_ARG, "global null");
  CHECK(pe_set_step(nullptr, 0, 0, 1, 60, -1, -1, -1, 1, 1) == PE_ERR_INVALID_ARG, "step null");
  CHECK(pe_set_motion(nullptr, 0, PE_P_CUTOFF, 0, 0.5f) == PE_ERR_INVALID_ARG, "motion null");
  CHECK(pe_clear_motion(nullptr, -1) == PE_ERR_INVALID_ARG, "clear motion null");
  CHECK(pe_set_mfx_motion(nullptr, 0, 1, 0, 0) == PE_ERR_INVALID_ARG, "mfx motion null");
  CHECK(pe_clear_mfx_motion(nullptr) == PE_ERR_INVALID_ARG, "clear mfx motion null");
  CHECK(pe_clear_pattern(nullptr) == PE_ERR_INVALID_ARG, "clear null");
  CHECK(pe_play(nullptr) == PE_ERR_INVALID_ARG && pe_stop(nullptr) == PE_ERR_INVALID_ARG, "transport null");
  CHECK(pe_note_on(nullptr, 0, 60, 1) == PE_ERR_INVALID_ARG && pe_note_off(nullptr, 0, 60) == PE_ERR_INVALID_ARG, "notes null");
  CHECK(pe_all_notes_off(nullptr) == PE_ERR_INVALID_ARG, "all notes off null");
  CHECK(pe_set_step_jump(nullptr, 1, 0) == PE_ERR_INVALID_ARG, "jump null");
  CHECK(pe_sample_alloc(nullptr, 0, 10, 1, 48000) == nullptr, "alloc null");
  CHECK(pe_sample_commit(nullptr, 0) == PE_ERR_INVALID_ARG, "commit null");
  CHECK(pe_sample_set_points(nullptr, 0, 0, 0, -1, 60) == PE_ERR_INVALID_ARG, "points null");
  CHECK(pe_sample_free(nullptr, 0) == PE_ERR_INVALID_ARG, "free null");
  CHECK(pe_collect_garbage(nullptr) == PE_ERR_INVALID_ARG, "gc null");
  CHECK(pe_capture_start(nullptr, 0, 1, 10) == PE_ERR_INVALID_ARG, "capture start null");
  CHECK(pe_capture_stop(nullptr) == PE_ERR_INVALID_ARG, "capture stop null");
  CHECK(pe_capture_read(nullptr, buf, 1) == PE_ERR_INVALID_ARG, "capture read null");
  CHECK(pe_is_playing(nullptr) == 0 && pe_get_current_step(nullptr) == -1, "readouts null");
  CHECK(pe_get_loop_count(nullptr) == 0 && pe_get_pending_state(nullptr) == 0, "loop/pending null");
  CHECK(pe_get_part_level(nullptr, 0) == 0.0f && pe_get_master_level(nullptr) == 0.0f, "levels null");
  CHECK(pe_get_input_level(nullptr) == 0.0f, "input level null");
  CHECK(std::isnan(pe_get_live_param(nullptr, 0, PE_P_CUTOFF)) && std::isnan(pe_get_live_global(nullptr, 0)), "live null");
  CHECK(pe_get_capture_frames(nullptr) == 0 && pe_get_capture_state(nullptr) == 0, "capture readouts null");
  CHECK(pe_get_frames_rendered(nullptr) == 0 && pe_get_dropped_commands(nullptr) == 0, "diag null");
  pe_destroy(nullptr);
}

void tables() {
  const int expected[PE_TABLE_COUNT] = {pe::dsp::oscCount(), pe::dsp::filterCount(), pulse::modCount(),
                                        pe::dsp::ifxCount(), pe::dsp::mfxCount(),    pulse::grooveCount(),
                                        pulse::arpCount(),   pe_table_count(PE_TABLE_ROM)};
  for (int t = 0; t < PE_TABLE_COUNT; ++t) {
    const int n = pe_table_count(t);
    CHECK(n == expected[t] && (n > 0 || t == PE_TABLE_ROM), "table %d count %d", t, n);
    for (int i = 0; i < n; ++i) {
      const char* name = pe_table_name(t, i);
      CHECK(name != nullptr && std::strlen(name) > 0, "table %d entry %d has a name", t, i);
      for (int j = 0; j < i; ++j)
        CHECK(std::strcmp(name, pe_table_name(t, j)) != 0, "table %d names unique (%s)", t, name);
      const int cat = pe_table_category(t, i);
      if (t == PE_TABLE_OSC) CHECK(cat >= 0 && cat <= PE_OSC_CAT_DRUM_ROM, "osc category %d", cat);
      else if (t == PE_TABLE_FILTER) CHECK(cat >= 0 && cat <= 3, "filter category %d", cat);
      else if (t == PE_TABLE_ROM) CHECK(cat >= 0 && cat <= PE_ROM_CAT_CHORD, "rom category %d", cat);
      else CHECK(cat == 0, "category 0 for table %d", t);
    }
    CHECK(std::strcmp(pe_table_name(t, -1), "") == 0 && std::strcmp(pe_table_name(t, n), "") == 0, "out of range -> \"\"");
  }
  CHECK(pe_table_count(-1) == 0 && pe_table_count(PE_TABLE_COUNT) == 0, "invalid table count");
  CHECK(std::strcmp(pe_table_name(99, 0), "") == 0, "invalid table name");
  CHECK(std::strcmp(pe_table_name(PE_TABLE_GROOVE, 0), "Off") == 0, "groove 0 = Off");
  CHECK(std::strcmp(pe_table_name(PE_TABLE_MOD, 0), "Off") == 0, "mod 0 = Off");
  CHECK(pe_table_count(PE_TABLE_MOD) >= 20 && pe_table_count(PE_TABLE_GROOVE) >= 12 && pe_table_count(PE_TABLE_ARP) >= 12,
        "table sizes");
  // Each OSC category used by the factory kit exists.
  for (int cat : {PE_OSC_CAT_KICK, PE_OSC_CAT_SNARE, PE_OSC_CAT_HAT, PE_OSC_CAT_CLAP, PE_OSC_CAT_TOM, PE_OSC_CAT_SYNTH,
                  PE_OSC_CAT_SAMPLE, PE_OSC_CAT_AUDIO_IN})
    CHECK(firstOscOfCategory(cat) >= 0, "osc category %d present", cat);
}

void validation(pe_engine* e) {
  CHECK(pe_set_part_param(e, -1, 0, 0) == PE_ERR_INVALID_ARG, "part -1");
  CHECK(pe_set_part_param(e, PE_NUM_PARTS, 0, 0) == PE_ERR_INVALID_ARG, "part 16");
  CHECK(pe_set_part_param(e, 0, PE_P_COUNT, 0) == PE_ERR_INVALID_ARG, "param count");
  CHECK(pe_set_part_param(e, 0, PE_P_LEVEL, kNaN) == PE_ERR_INVALID_ARG, "NaN param");
  CHECK(pe_set_part_param(e, 0, PE_P_LEVEL, kInf) == PE_ERR_INVALID_ARG, "inf param");
  CHECK(pe_set_part_param(e, 15, PE_P_LEVEL, 7.0f) == PE_OK, "out-of-range finite value accepted (clamped)");
  CHECK(pe_set_global_param(e, PE_G_COUNT, 0) == PE_ERR_INVALID_ARG, "global count");
  CHECK(pe_set_global_param(e, -1, 0) == PE_ERR_INVALID_ARG, "global -1");
  CHECK(pe_set_global_param(e, PE_G_BPM, kNaN) == PE_ERR_INVALID_ARG, "NaN global");
  CHECK(pe_set_step(e, 0, PE_MAX_STEPS, 1, 60, -1, -1, -1, 1, 0.5f) == PE_ERR_INVALID_ARG, "step 128");
  CHECK(pe_set_step(e, 0, -1, 1, 60, -1, -1, -1, 1, 0.5f) == PE_ERR_INVALID_ARG, "step -1");
  CHECK(pe_set_step(e, 0, 0, 1, 128, -1, -1, -1, 1, 0.5f) == PE_ERR_INVALID_ARG, "note 128");
  CHECK(pe_set_step(e, 0, 0, 1, 60, -2, -1, -1, 1, 0.5f) == PE_ERR_INVALID_ARG, "note -2");
  CHECK(pe_set_step(e, 0, 0, 1, 60, -1, -1, -1, kNaN, 0.5f) == PE_ERR_INVALID_ARG, "NaN velocity");
  CHECK(pe_set_step(e, 0, 0, 1, 60, -1, -1, -1, 1, kInf) == PE_ERR_INVALID_ARG, "inf gate");
  CHECK(pe_set_step(e, 0, 0, 0, 999, 999, 999, 999, kNaN, kNaN) == PE_OK, "on=0 ignores the rest");
  CHECK(pe_set_step(e, 0, 63, 1, -1, -1, -1, -1, 1, 0.5f) == PE_OK, "all notes unused (drum step)");
  CHECK(pe_set_motion(e, 0, PE_P_OSC_TYPE, 0, 1) == PE_ERR_INVALID_ARG, "motion on non-motion param");
  CHECK(pe_set_motion(e, 0, PE_P_CUTOFF, PE_MAX_STEPS, 1) == PE_ERR_INVALID_ARG, "motion step 128");
  CHECK(pe_set_motion(e, 0, PE_P_CUTOFF, 0, kInf) == PE_ERR_INVALID_ARG, "motion inf");
  CHECK(pe_set_motion(e, 0, PE_P_CUTOFF, 0, kNaN) == PE_OK, "motion NaN clears");
  CHECK(pe_clear_motion(e, -2) == PE_ERR_INVALID_ARG && pe_clear_motion(e, PE_NUM_PART_SLOTS) == PE_ERR_INVALID_ARG, "clear motion range");
  CHECK(pe_clear_motion(e, -1) == PE_OK && pe_clear_motion(e, 3) == PE_OK, "clear motion ok");
  CHECK(pe_set_mfx_motion(e, 0, 2, 0, 0) == PE_ERR_INVALID_ARG, "mfx on 2");
  CHECK(pe_set_mfx_motion(e, 0, -1, kNaN, kNaN) == PE_OK, "mfx motion all-NaN ok");
  CHECK(pe_set_mfx_motion(e, 0, 1, kInf, 0) == PE_ERR_INVALID_ARG, "mfx motion inf");
  CHECK(pe_set_edit_target(e, 2) == PE_ERR_INVALID_ARG && pe_commit_pending(e, 2) == PE_ERR_INVALID_ARG, "target/mode");
  CHECK(pe_note_on(e, 0, 128, 1) == PE_ERR_INVALID_ARG && pe_note_on(e, 0, -1, 1) == PE_ERR_INVALID_ARG, "note on range");
  CHECK(pe_note_on(e, 0, 60, kNaN) == PE_ERR_INVALID_ARG, "note on NaN");
  CHECK(pe_note_off(e, 0, -2) == PE_ERR_INVALID_ARG && pe_note_off(e, 0, -1) == PE_OK, "note off range");
  CHECK(pe_sample_alloc(e, PE_MAX_SAMPLES, 10, 1, 48000) == nullptr, "alloc slot range");
  CHECK(pe_sample_alloc(e, 0, 0, 1, 48000) == nullptr && pe_sample_alloc(e, 0, 10, 3, 48000) == nullptr, "alloc frames/ch");
  CHECK(pe_sample_alloc(e, 0, 10, 1, 1000) == nullptr, "alloc rate");
  CHECK(pe_sample_commit(e, 5) == PE_ERR_STATE, "commit without alloc");
  CHECK(pe_sample_set_points(e, 0, 10, 5, -1, 60) == PE_ERR_INVALID_ARG, "end <= start");
  CHECK(pe_sample_set_points(e, 0, 0, 0, -2, 60) == PE_ERR_INVALID_ARG, "loop -2");
  CHECK(pe_sample_set_points(e, 0, 0, 0, -1, 128) == PE_ERR_INVALID_ARG, "root 128");
  CHECK(pe_sample_set_points(e, 0, 0, 0, -1, 60) == PE_OK, "end 0 = whole sample");
  CHECK(pe_capture_start(e, 2, 1, 10) == PE_ERR_INVALID_ARG && pe_capture_start(e, 0, 3, 10) == PE_ERR_INVALID_ARG, "capture args");
  CHECK(pe_capture_start(e, 0, 1, 0) == PE_ERR_INVALID_ARG, "capture frames");
  float b[4];
  CHECK(pe_capture_read(e, b, 1) == PE_ERR_STATE, "capture read before capture");
  CHECK(pe_capture_stop(e) == PE_OK, "capture stop idle is a no-op");
  CHECK(std::isnan(pe_get_live_param(e, 0, PE_P_OSC_TYPE)) && std::isnan(pe_get_live_param(e, 16, PE_P_LEVEL)), "live param NaN");
  CHECK(std::isnan(pe_get_live_global(e, PE_G_COUNT)), "live global NaN");
  CHECK(pe_render(e, nullptr, nullptr, 4) == PE_ERR_INVALID_ARG && pe_render(e, nullptr, nullptr, 0) == PE_OK, "render args");
  CHECK(pe_render(e, nullptr, b, -1) == PE_ERR_INVALID_ARG, "render frames -1");
}

void defaultsAndReadouts() {
  pe_engine* e = pe_create(48000);
  std::vector<float> out = render(e, 256);
  const pulse::Pattern& a = pulse::internal::coreOf(e)->activePattern();
  CHECK(pe_table_category(PE_TABLE_OSC, (int)a.part[0][PE_P_OSC_TYPE]) == PE_OSC_CAT_KICK, "part 1 kick");
  CHECK(pe_table_category(PE_TABLE_OSC, (int)a.part[1][PE_P_OSC_TYPE]) == PE_OSC_CAT_SNARE, "part 2 snare");
  CHECK(pe_table_category(PE_TABLE_OSC, (int)a.part[2][PE_P_OSC_TYPE]) == PE_OSC_CAT_HAT, "part 3 hat");
  CHECK(pe_table_category(PE_TABLE_OSC, (int)a.part[4][PE_P_OSC_TYPE]) == PE_OSC_CAT_CLAP, "part 5 clap");
  CHECK(pe_table_category(PE_TABLE_OSC, (int)a.part[5][PE_P_OSC_TYPE]) == PE_OSC_CAT_TOM, "part 6 tom");
  for (int p = 8; p < 16; ++p)
    CHECK(pe_table_category(PE_TABLE_OSC, (int)a.part[p][PE_P_OSC_TYPE]) == PE_OSC_CAT_SYNTH, "part %d synth", p + 1);
  CHECK(a.part[8][PE_P_VOICE_ASSIGN] == 1.0f && a.part[8][PE_P_GLIDE] > 0.0f, "part 9 Mono2 + glide");
  CHECK(a.part[10][PE_P_VOICE_ASSIGN] == 2.0f, "part 11 Poly1");
  CHECK(a.global[PE_G_BPM] == 120.0f && a.global[PE_G_LENGTH] == 16.0f && a.global[PE_G_PATTERN_LEVEL] == 0.8f, "globals");
  CHECK(pe_get_live_global(e, PE_G_BPM) == 120.0f && pe_get_live_global(e, PE_G_MASTER_LEVEL) == 0.8f, "live globals");
  CHECK(pe_get_live_global(e, PE_G_MFX_X) == 0.5f, "mfx x default");
  CHECK(pe_get_live_param(e, 0, PE_P_LEVEL) == a.part[0][PE_P_LEVEL], "live param = base when no motion");
  for (float v : out) CHECK(v == 0.0f, "silence before anything is played");
  // Clamping visible through the pattern model.
  pe_set_part_param(e, 0, PE_P_PITCH, 99.0f);
  pe_set_part_param(e, 0, PE_P_VOICE_ASSIGN, 2.7f);
  pe_set_global_param(e, PE_G_BPM, 1000.0f);
  pe_set_global_param(e, PE_G_SWING, -5.0f);
  pe_set_global_param(e, PE_G_LENGTH, 170.0f);
  render(e, 64);
  CHECK(a.part[0][PE_P_PITCH] == 24.0f && a.part[0][PE_P_VOICE_ASSIGN] == 3.0f, "part param clamp/round");
  CHECK(a.global[PE_G_BPM] == 300.0f && a.global[PE_G_SWING] == -0.75f && a.global[PE_G_LENGTH] == 128.0f, "global clamp");
  // Clear pattern restores defaults.
  pe_clear_pattern(e);
  render(e, 64);
  CHECK(a.part[0][PE_P_PITCH] == 0.0f && a.global[PE_G_BPM] == 120.0f, "clear pattern -> defaults");
  pe_destroy(e);
}

void queueFull() {
  pe_engine* e = pe_create(48000);
  int ok = 0, full = 0;
  for (int i = 0; i < 70000; ++i) {
    const int r = pe_set_part_param(e, i % 16, PE_P_PAN, 0.0f);
    if (r == PE_OK) ++ok;
    else if (r == PE_ERR_QUEUE_FULL) ++full;
  }
  CHECK(ok == 65536 && full == 70000 - 65536, "queue capacity 65536 (ok %d, full %d)", ok, full);
  CHECK(pe_get_dropped_commands(e) == full, "dropped counter");
  CHECK(pe_play(e) == PE_ERR_QUEUE_FULL && pe_is_playing(e) == 0, "rejected play does not flip is_playing");
  render(e, 64);
  CHECK(pe_play(e) == PE_OK && pe_is_playing(e) == 1, "queue drained by render");
  pe_destroy(e);
}

void deviceStateMachine() {
  pe_engine* e = pe_create(48000);
  CHECK(pe_stop_audio(e) == PE_ERR_STATE, "stop without start");
  // A device may or may not exist on the test machine; both outcomes are valid.
  const int r = pe_start_audio(e, 1);
  CHECK(r == PE_OK || r == PE_ERR_DEVICE, "start -> OK or DEVICE (%d)", r);
  if (r == PE_OK) {
    float b[8];
    CHECK(pe_render(e, nullptr, b, 4) == PE_ERR_STATE, "render while device runs");
    CHECK(pe_start_audio(e, 0) == PE_ERR_STATE, "double start");
    CHECK(pe_stop_audio(e) == PE_OK, "stop");
  }
  pe_destroy(e);
  pe_engine* e2 = pe_create(1);  // invalid rate falls back to 48 kHz
  CHECK(e2 != nullptr, "invalid sample rate falls back");
  pe_destroy(e2);
}

}  // namespace

int main() {
  CHECK(pe_abi_version() == 3 && PE_ABI_VERSION == 3, "abi version 3");
  nullHandles();
  tables();
  pe_engine* e = pe_create(48000);
  REQUIRE(e != nullptr, "pe_create");
  validation(e);
  pe_destroy(e);
  defaultsAndReadouts();
  queueFull();
  deviceStateMachine();
  return finish("test_abi");
}
