// test_voices.cpp — every OSC / FILTER / IFX / MFX / MOD type renders finite,
// bounded audio; chords + poly allocation and stealing (Poly1 / Poly2); mono
// retrigger (Mono1) vs legato + glide (Mono2) incl. live note fallback;
// anti-click on steal / retrigger; drum one-shots; velocity; pattern level.
#include <set>
#include <string>
#include <vector>

#include "engine/engine.h"
#include "engine/test_hooks.h"
#include "test_common.h"
#include "tools/wav_writer.h"

namespace {

constexpr int kSr = 48000;
const pulse::Part& partOf(pe_engine* e, int p) { return pulse::internal::coreOf(e)->part(p); }

int sounding(pe_engine* e, int p) {
  int n = 0;
  for (int i = 0; i < pulse::kVoicesPerPart; ++i) {
    const auto& v = partOf(e, p).voice(i);
    n += (v.active && !v.killing) ? 1 : 0;
  }
  return n;
}
const pulse::Voice* voiceWithNote(pe_engine* e, int p, int note) {
  for (int i = 0; i < pulse::kVoicesPerPart; ++i) {
    const auto& v = partOf(e, p).voice(i);
    if (v.active && !v.killing && v.note == note) return &v;
  }
  return nullptr;
}

void testAllOscTypes() {
  const int n = pe_table_count(PE_TABLE_OSC);
  int audible = 0;
  for (int t = 0; t < n; ++t) {
    pe_engine* e = pe_create(kSr);
    // ROM-based models need their wave generated first (lazy generation).
    const int rom = pe::dsp::oscWaveRomIndex(t, 0);
    if (rom >= 0) pe_rom_generate(e, rom, 1);
    muteAllBut(e, 1u << 9);
    pe_set_part_param(e, 9, PE_P_OSC_TYPE, static_cast<float>(t));
    pe_set_part_param(e, 9, PE_P_FILTER_TYPE, 0.0f);
    pe_note_on(e, 9, 57, 1.0f);
    const auto buf = render(e, kSr / 2);
    pe_note_off(e, 9, 57);
    const auto tail = render(e, kSr * 5);
    const Stats s = analyze(buf);
    const Stats st = analyze(tail, tail.size() - 2 * 4800);
    const int cat = pe_table_category(PE_TABLE_OSC, t);
    CHECK(s.finite && s.peak <= 1.0f, "osc %s finite/bounded (peak %f)", pe_table_name(PE_TABLE_OSC, t), s.peak);
    const bool romMissing = rom >= 0 && pe_rom_state(e, rom) == 0;  // ROM not implemented yet
    if (cat != PE_OSC_CAT_SAMPLE && cat != PE_OSC_CAT_AUDIO_IN && !romMissing) {
      CHECK(s.rms > 1e-3, "osc %s audible (rms %f)", pe_table_name(PE_TABLE_OSC, t), s.rms);
      ++audible;
    } else {
      CHECK(romMissing || s.peak < 1e-6f, "osc %s silent without sample/input", pe_table_name(PE_TABLE_OSC, t));
    }
    CHECK(st.peak < 1e-3f, "osc %s decays after note off (tail %f)", pe_table_name(PE_TABLE_OSC, t), st.peak);
    CHECK(partOf(e, 9).activeVoices() == 0, "osc %s voice freed", pe_table_name(PE_TABLE_OSC, t));
    pe_destroy(e);
  }
  CHECK(audible >= 40, "%d audible models", audible);
}

void testFiltersIfxMfx() {
  for (int f = 0; f < pe_table_count(PE_TABLE_FILTER); ++f) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 1u << 8);
    pe_set_part_param(e, 8, PE_P_FILTER_TYPE, static_cast<float>(f));
    pe_set_part_param(e, 8, PE_P_RESONANCE, 1.0f);
    pe_set_part_param(e, 8, PE_P_EG_INT, 1.0f);
    pe_set_part_param(e, 8, PE_P_CUTOFF, 0.3f);
    pe_set_part_param(e, 8, PE_P_AMP_EG, 0.0f);
    pe_note_on(e, 8, 36, 1.0f);
    const Stats s = analyze(render(e, kSr));
    CHECK(s.finite && s.peak <= 1.0f && s.rms > 1e-4, "filter %s ok (peak %f rms %f)", pe_table_name(PE_TABLE_FILTER, f),
          s.peak, s.rms);
    pe_destroy(e);
  }
  for (int t = 0; t < pe_table_count(PE_TABLE_IFX); ++t) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 1u << 8);
    pe_set_part_param(e, 8, PE_P_IFX_ON, 1.0f);
    pe_set_part_param(e, 8, PE_P_IFX_TYPE, static_cast<float>(t));
    pe_set_part_param(e, 8, PE_P_IFX_EDIT, 0.9f);
    pe_set_part_param(e, 8, PE_P_AMP_EG, 0.0f);
    pe_note_on(e, 8, 40, 1.0f);
    const Stats s = analyze(render(e, kSr));
    CHECK(s.finite && s.peak <= 1.0f && s.rms > 1e-4, "ifx %s ok (peak %f rms %f)", pe_table_name(PE_TABLE_IFX, t), s.peak,
          s.rms);
    pe_destroy(e);
  }
  for (int t = 0; t < pe_table_count(PE_TABLE_MFX); ++t) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 0x1FFu);
    for (int p = 0; p < 9; ++p) pe_set_part_param(e, p, PE_P_MFX_SEND, 1.0f);
    for (int s = 0; s < 16; ++s) step1(e, s % 9, s, 40 + s);
    pe_set_global_param(e, PE_G_MFX_TYPE, static_cast<float>(t));
    pe_set_global_param(e, PE_G_MFX_ON, 1.0f);
    pe_set_global_param(e, PE_G_MFX_X, 0.8f);
    pe_set_global_param(e, PE_G_MFX_Y, 0.8f);
    pe_play(e);
    const Stats s = analyze(render(e, kSr * 2));
    pe_set_global_param(e, PE_G_MFX_ON, 0.0f);
    const Stats s2 = analyze(render(e, kSr));
    CHECK(s.finite && s.peak <= 1.0f && s.rms > 1e-3, "mfx %s ok (peak %f rms %f)", pe_table_name(PE_TABLE_MFX, t), s.peak,
          s.rms);
    CHECK(s2.finite && s2.rms > 1e-3, "mfx %s off passes the bus", pe_table_name(PE_TABLE_MFX, t));
    pe_destroy(e);
  }
}

void testModTypes() {
  for (int m = 0; m < pe_table_count(PE_TABLE_MOD); ++m) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 1u << 9);
    pe_set_part_param(e, 9, PE_P_MOD_TYPE, static_cast<float>(m));
    pe_set_part_param(e, 9, PE_P_MOD_DEPTH, 1.0f);
    pe_set_part_param(e, 9, PE_P_MOD_SPEED, 0.8f);
    pe_set_part_param(e, 9, PE_P_AMP_EG, 0.0f);
    pe_note_on(e, 9, 60, 1.0f);
    pe_play(e);
    std::set<float> freqs;
    float minAmp = 1e9f, maxAmp = 0.0f;
    for (int i = 0; i < 40; ++i) {
      const auto b = render(e, 1200);
      const pulse::Voice* v = voiceWithNote(e, 9, 60);
      if (v) freqs.insert(v->lastFreq);
      const float r = static_cast<float>(analyze(b).rms);
      minAmp = std::min(minAmp, r);
      maxAmp = std::max(maxAmp, r);
    }
    const Stats s = analyze(render(e, kSr));
    const std::string name = pe_table_name(PE_TABLE_MOD, m);
    CHECK(s.finite && s.peak <= 1.0f, "mod %s finite", name.c_str());
    if (name.find("> Pitch") != std::string::npos) CHECK(freqs.size() >= (name.find("Square") != std::string::npos ? 2u : 4u), "mod %s moves the pitch", name.c_str());
    if (name.find("> Amp") != std::string::npos) CHECK(maxAmp > 1.5f * minAmp, "mod %s moves the amplitude", name.c_str());
    if (name == "Off") CHECK(freqs.size() == 1, "mod Off: constant pitch");
    pe_destroy(e);
  }
  // EG > Pitch Up: starts high, settles at the note.
  pe_engine* e = pe_create(kSr);
  int egUp = -1;
  for (int m = 0; m < pe_table_count(PE_TABLE_MOD); ++m)
    if (std::string(pe_table_name(PE_TABLE_MOD, m)) == "EG > Pitch Up") egUp = m;
  pe_set_part_param(e, 9, PE_P_MOD_TYPE, static_cast<float>(egUp));
  pe_set_part_param(e, 9, PE_P_MOD_DEPTH, 1.0f);
  pe_set_part_param(e, 9, PE_P_DECAY, 0.3f);
  pe_set_part_param(e, 9, PE_P_AMP_EG, 0.0f);
  pe_note_on(e, 9, 60, 1.0f);
  render(e, 64);
  const float f0 = voiceWithNote(e, 9, 60)->lastFreq;
  render(e, kSr);
  const float f1 = voiceWithNote(e, 9, 60)->lastFreq;
  CHECK(f0 > 2.0f * f1 && std::fabs(f1 - 261.63f) < 1.0f, "EG > Pitch Up sweeps down to the note (%f -> %f)", f0, f1);
  pe_destroy(e);
}

void testPolyChordsAndStealing() {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << 11);
  pe_set_part_param(e, 11, PE_P_VOICE_ASSIGN, 2.0f);
  pe_set_step(e, 11, 0, 1, 48, 52, 55, 59, 0.9f, 0.9f);
  pe_play(e);
  render(e, 1000);
  CHECK(sounding(e, 11) == 4, "4-note chord -> 4 voices (%d)", sounding(e, 11));
  for (int n : {48, 52, 55, 59}) CHECK(voiceWithNote(e, 11, n) != nullptr, "chord note %d sounding", n);
  pe_stop(e);
  render(e, kSr * 3);
  CHECK(partOf(e, 11).activeVoices() == 0, "voices freed after release");
  // Live Poly1: 5 notes -> oldest stolen; never more than 4 sounding.
  for (int n : {60, 62, 64, 65}) {
    pe_note_on(e, 11, n, 0.8f);
    render(e, 256);
  }
  pe_note_on(e, 11, 67, 0.8f);
  render(e, 64);
  CHECK(sounding(e, 11) == 4, "poly limit 4 (%d)", sounding(e, 11));
  CHECK(voiceWithNote(e, 11, 60) == nullptr && voiceWithNote(e, 11, 67) != nullptr, "oldest note stolen");
  // Released voices are stolen before held ones.
  pe_note_off(e, 11, 64);
  render(e, 64);
  pe_note_on(e, 11, 69, 0.8f);
  render(e, 64);
  CHECK(voiceWithNote(e, 11, 64) == nullptr && voiceWithNote(e, 11, 62) != nullptr, "released voice stolen first");
  // Rapid re-triggering never exceeds the physical pool and stays finite.
  for (int i = 0; i < 200; ++i) {
    pe_note_on(e, 11, 40 + (i * 7) % 40, 1.0f);
    render(e, 16);
  }
  CHECK(partOf(e, 11).activeVoices() <= pulse::kVoicesPerPart && sounding(e, 11) <= 4, "pool bounded");
  pe_all_notes_off(e);
  render(e, kSr * 3);
  CHECK(partOf(e, 11).activeVoices() == 0, "all notes off frees everything");
  // Poly2: the same note re-uses its voice.
  pe_set_part_param(e, 11, PE_P_VOICE_ASSIGN, 3.0f);
  pe_note_on(e, 11, 60, 1.0f);
  render(e, 256);
  pe_note_on(e, 11, 60, 1.0f);
  render(e, 256);
  CHECK(partOf(e, 11).activeVoices() == 1, "Poly2: same note, one voice (%d)", partOf(e, 11).activeVoices());
  pe_set_part_param(e, 11, PE_P_VOICE_ASSIGN, 2.0f);
  pe_note_on(e, 11, 60, 1.0f);
  render(e, 256);
  CHECK(sounding(e, 11) == 2, "Poly1: same note, two voices");
  pe_destroy(e);
}

void testMono() {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << 8);
  // Mono1: overlapping notes retrigger one voice (no glide).
  pe_set_part_param(e, 8, PE_P_VOICE_ASSIGN, 0.0f);
  pe_set_part_param(e, 8, PE_P_GLIDE, 0.0f);
  pe_set_part_param(e, 8, PE_P_AMP_EG, 0.0f);
  pe_note_on(e, 8, 48, 1.0f);
  render(e, 512);
  const uint32_t age0 = voiceWithNote(e, 8, 48)->age;
  pe_note_on(e, 8, 55, 1.0f);
  render(e, 64);
  CHECK(sounding(e, 8) == 1 && voiceWithNote(e, 8, 55) && voiceWithNote(e, 8, 55)->age != age0, "Mono1 retriggers");
  CHECK(voiceWithNote(e, 8, 55)->pitch == 55.0f, "Mono1 without glide jumps");
  pe_note_off(e, 8, 55);  // falls back to the still-held 48 (legato)
  render(e, 64);
  CHECK(voiceWithNote(e, 8, 48) && voiceWithNote(e, 8, 48)->gate, "fallback to held note");
  pe_note_off(e, 8, 48);
  render(e, kSr);
  CHECK(partOf(e, 8).activeVoices() == 0, "released");
  // Mono2: legato + glide.
  pe_set_part_param(e, 8, PE_P_VOICE_ASSIGN, 1.0f);
  pe_set_part_param(e, 8, PE_P_GLIDE, 0.4f);  // 200 ms
  pe_note_on(e, 8, 48, 1.0f);
  render(e, 512);
  const pulse::Voice* v = voiceWithNote(e, 8, 48);
  const uint32_t age1 = v->age;
  pe_note_on(e, 8, 60, 1.0f);
  render(e, 2400);  // 50 ms into a 200 ms glide
  v = voiceWithNote(e, 8, 60);
  CHECK(v && v->age == age1, "Mono2 legato keeps the voice");
  CHECK(v && v->pitch > 49.0f && v->pitch < 59.0f, "gliding (pitch %f)", v ? v->pitch : -1.0f);
  render(e, kSr / 2);
  CHECK(v->pitch == 60.0f, "glide arrives");
  pe_note_off(e, 8, 60);
  pe_note_off(e, 8, 48);
  render(e, kSr);
  // Mono2 without a held note retriggers.
  pe_note_on(e, 8, 50, 1.0f);
  render(e, 256);
  CHECK(voiceWithNote(e, 8, 50) && voiceWithNote(e, 8, 50)->pitch == 50.0f, "new phrase starts at the note");
  pe_destroy(e);
}

/// Steady sine; steals / retriggers must not produce discontinuities.
void testAntiClick() {
  const int sine = findOsc("Sine");
  REQUIRE(sine >= 0, "Sine osc");
  for (int assign = 0; assign < 4; ++assign) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 1u << 12);
    pe_set_part_param(e, 12, PE_P_OSC_TYPE, static_cast<float>(sine));
    pe_set_part_param(e, 12, PE_P_FILTER_TYPE, 0.0f);
    pe_set_part_param(e, 12, PE_P_AMP_EG, 0.0f);
    pe_set_part_param(e, 12, PE_P_ATTACK, 0.0f);
    pe_set_part_param(e, 12, PE_P_VOICE_ASSIGN, static_cast<float>(assign));
    pe_set_part_param(e, 12, PE_P_LEVEL, 1.0f);
    std::vector<float> all;
    for (int i = 0; i < 24; ++i) {
      pe_note_on(e, 12, 45 + (i * 5) % 24, 1.0f);
      const auto b = render(e, 997);
      all.insert(all.end(), b.begin(), b.end());
    }
    // Biggest per-sample step of a full-scale A4..A6 sine is ~0.12; a click is ~1.
    const float d = maxDelta(all, 0, all.size() / 2);
    CHECK(d < 0.25f, "assign %d: no clicks on retrigger/steal (max delta %f)", assign, d);
    pe_destroy(e);
  }
  // Drum retrigger (one-shot restarts): old hit fades.
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << 3);  // open hat
  pe_set_part_param(e, 3, PE_P_LEVEL, 1.0f);
  std::vector<float> all;
  for (int i = 0; i < 20; ++i) {
    pe_note_on(e, 3, 60, 1.0f);
    const auto b = render(e, 1500);
    all.insert(all.end(), b.begin(), b.end());
  }
  CHECK(analyze(all).finite && analyze(all).peak <= 1.0f, "drum retrigger bounded");
  CHECK(partOf(e, 3).activeVoices() <= 2, "mono drum: at most old (fading) + new voice");
  pe_destroy(e);
}

void testVelocityAndLevels() {
  auto rmsFor = [](float vel, float patternLevel, int part) {
    pe_engine* e = pe_create(kSr);
    muteAllBut(e, 1u << part);
    pe_set_global_param(e, PE_G_PATTERN_LEVEL, patternLevel);
    pe_set_part_param(e, part, PE_P_AMP_EG, 0.0f);
    pe_note_on(e, part, 48, vel);
    const double r = analyze(render(e, kSr / 2), 2 * 4800).rms;
    pe_destroy(e);
    return r;
  };
  const double full = rmsFor(1.0f, 0.5f, 9), half = rmsFor(0.5f, 0.5f, 9);
  CHECK(std::fabs(half / full - 0.5) < 0.05, "synth velocity scales loudness (%f)", half / full);
  const double pl = rmsFor(1.0f, 0.25f, 9);
  CHECK(std::fabs(pl / full - 0.5) < 0.05, "pattern level scales the mix (%f)", pl / full);
  const double k1 = rmsFor(1.0f, 0.5f, 0), k2 = rmsFor(0.3f, 0.5f, 0);
  CHECK(k2 < 0.6 * k1, "drum velocity (model internal) %f", k2 / k1);
}

void testPanAndSend() {
  pe_engine* e = pe_create(kSr);
  muteAllBut(e, 1u << 9);
  pe_set_part_param(e, 9, PE_P_PAN, -1.0f);
  pe_set_part_param(e, 9, PE_P_AMP_EG, 0.0f);
  pe_note_on(e, 9, 60, 1.0f);
  const auto b = render(e, kSr / 2);
  double l = 0, r = 0;
  for (size_t i = 4800; i < b.size() / 2; ++i) {
    l += b[2 * i] * b[2 * i];
    r += b[2 * i + 1] * b[2 * i + 1];
  }
  CHECK(r < l * 1e-4, "hard left pan");
  pe_destroy(e);
}

}  // namespace

int main() {
  testAllOscTypes();
  testFiltersIfxMfx();
  testModTypes();
  testPolyChordsAndStealing();
  testMono();
  testAntiClick();
  testVelocityAndLevels();
  testPanAndSend();
  return finish("test_voices");
}
