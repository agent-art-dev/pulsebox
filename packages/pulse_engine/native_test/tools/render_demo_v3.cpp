// render_demo_v3.cpp — classic-groovebox-style v3 showcase through the public C ABI, rendered
// offline:
//   out/demo_v3.wav            48 kHz, 16-bit stereo
//   out/demo_v3_script.json    {sampleRate, segments:[{cmds, frames}]} — the exact
//                              call sequence, replayed by web_build/test_wasm.mjs
//
// Content: drum kit (Drum ROM kick, choke-pair hats, accent track, roll fills
// via trigger-hold roll lanes), mono bass with long legato gates, chord pad,
// 3 FX slots (delay -> reverb chain + chorus), tube stage on, a ribbon-arp lead
// phrase in a minor-pentatonic scale, and song-style positions pushed to the
// pending buffer with timed events (mutes/unmutes, tempo change, ribbon moves),
// committed at the loop end.
//
//   render_demo_v3 [outDir]
#include <sys/stat.h>

#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#include "pulse_engine.h"
#include "tools/wav_writer.h"

namespace {

constexpr int kSr = 48000;

struct Rec {
  pe_engine* e;
  std::vector<float> out;
  std::string segs;
  std::string cur;
  bool firstSeg = true, firstCmd = true;
  int notes = 0, ribbonNotes = 0;
  explicit Rec(pe_engine* engine) : e(engine) {}

  static std::string f(double v) {
    if (std::isnan(v)) return "\"NaN\"";
    char b[40];
    std::snprintf(b, sizeof b, "%.9g", v);
    return b;
  }
  void add(const std::string& name, std::initializer_list<double> args) {
    std::string s = "[\"" + name + "\"";
    for (double a : args) s += "," + f(a);
    s += "]";
    cur += (firstCmd ? "\n      " : ",\n      ") + s;
    firstCmd = false;
  }
  void pp(int p, int id, float v) {
    pe_set_part_param(e, p, id, v);
    add("pe_set_part_param", {double(p), double(id), v});
  }
  void gp(int id, float v) {
    pe_set_global_param(e, id, v);
    add("pe_set_global_param", {double(id), v});
  }
  void step(int p, int s, int n0, int n1, int n2, int n3, float vel, float gate) {
    pe_set_step(e, p, s, 1, n0, n1, n2, n3, vel, gate);
    add("pe_set_step", {double(p), double(s), 1, double(n0), double(n1), double(n2), double(n3), vel, gate});
  }
  void note(int p, int s, int n, float vel = 1.0f, float gate = 0.5f) { step(p, s, n, -1, -1, -1, vel, gate); }
  void motion(int p, int id, int s, float v) {
    pe_set_motion(e, p, id, s, v);
    add("pe_set_motion", {double(p), double(id), double(s), v});
  }
  void fx(int slot, int param, float v) {
    pe_set_fx_param(e, slot, param, v);
    add("pe_set_fx_param", {double(slot), double(param), v});
  }
  void fxMotion(int slot, int s, int on, float p1, float p2) {
    pe_set_fx_motion(e, slot, s, on, p1, p2);
    add("pe_set_fx_motion", {double(slot), double(s), double(on), p1, p2});
  }
  void ev(int tick, int type, int part, int param, float v, float v2 = 0.0f) {
    pe_add_timed_event(e, tick, type, part, param, v, v2);
    add("pe_add_timed_event", {double(tick), double(type), double(part), double(param), v, v2});
  }
  void call0(const char* name, int32_t (*fn)(pe_engine*)) {
    fn(e);
    add(name, {});
  }
  void call1(const char* name, int32_t (*fn)(pe_engine*, int32_t), int a) {
    fn(e, a);
    add(name, {double(a)});
  }
  void romGenerate(int first, int count) {
    pe_rom_generate(e, first, count);
    add("pe_rom_generate", {double(first), double(count)});
  }
  void render(int frames) {
    const size_t at = out.size();
    out.resize(at + size_t(frames) * 2);
    for (int done = 0; done < frames; done += 128) {
      const int n = std::min(128, frames - done);
      pe_render(e, nullptr, out.data() + at + size_t(done) * 2, n);
      pe_out_event ev[64];
      int k;
      while ((k = pe_poll_events(e, ev, 64)) > 0)
        for (int i = 0; i < k; ++i) {
          notes += ev[i].type == PE_OUT_NOTE_ON;
          ribbonNotes += ev[i].type == PE_OUT_ARP_NOTE_ON;
        }
    }
    segs += (firstSeg ? "\n    {\"cmds\": [" : ",\n    {\"cmds\": [") + cur + "\n    ], \"frames\": " +
            std::to_string(frames) + "}";
    firstSeg = false;
    cur.clear();
    firstCmd = true;
  }
};

int oscIndex(const char* name) {
  for (int i = 0; i < pe_table_count(PE_TABLE_OSC); ++i)
    if (std::string(pe_table_name(PE_TABLE_OSC, i)) == name) return i;
  return 0;
}
int tableIndex(int t, const char* name) {
  for (int i = 0; i < pe_table_count(t); ++i)
    if (std::string(pe_table_name(t, i)) == name) return i;
  return 0;
}

enum { KICK = 0, SNARE = 1, CHH = 2, OHH = 3, CLAP = 4, TOM = 5, PERC = 6, BASS = 8, LEAD = 9, PAD = 10 };

/// Writes the whole pattern into the current edit target.
void program(Rec& r) {
  r.gp(PE_G_BPM, 128.0f);
  r.gp(PE_G_LENGTH, 32);  // 2 bars
  r.gp(PE_G_SWING, 0.10f);
  r.gp(PE_G_PATTERN_LEVEL, 0.8f);
  r.gp(PE_G_ROLL_TYPE, 3);
  r.gp(PE_G_ARP_SCALE_MASK, float(0x4A9));  // minor pentatonic (0 3 5 7 10)
  r.gp(PE_G_ARP_SPAN, 2);
  // FX slots: 1 = tempo delay -> 2 = hall reverb (chained), 3 = chorus.
  r.fx(0, PE_FX_TYPE, float(tableIndex(PE_TABLE_MFX, "Dotted Delay")));
  r.fx(0, PE_FX_P1, 0.45f);
  r.fx(0, PE_FX_P2, 0.35f);
  r.fx(1, PE_FX_TYPE, float(tableIndex(PE_TABLE_MFX, "Reverb Hall")));
  r.fx(1, PE_FX_P1, 0.55f);
  r.fx(1, PE_FX_P2, 0.35f);
  r.fx(2, PE_FX_TYPE, float(tableIndex(PE_TABLE_MFX, "Chorus/Flanger")));
  r.fx(2, PE_FX_P1, 0.3f);
  r.fx(2, PE_FX_P2, 0.4f);
  r.gp(PE_G_FX_CHAIN, 1);  // slot 1 -> slot 2
  // Slot 3 depth motion (smooth sweep over the 2 bars).
  r.fxMotion(2, 0, -1, 0.2f, 0.2f);
  r.fxMotion(2, 16, -1, 0.7f, 0.7f);

  // ---- drums
  const int drumRom = oscIndex("Drum ROM");
  r.pp(KICK, PE_P_OSC_TYPE, float(drumRom));
  r.pp(KICK, PE_P_OSC_WAVE, 4.0f);  // "Kick Punch"
  r.pp(KICK, PE_P_LEVEL, 0.85f);
  r.pp(SNARE, PE_P_OSC_TYPE, float(oscIndex("Snare Tight")));
  r.pp(SNARE, PE_P_LEVEL, 0.7f);
  r.pp(SNARE, PE_P_MFX_SEND, 1);
  r.pp(SNARE, PE_P_FX_SELECT, 1);  // reverb
  r.pp(CHH, PE_P_OSC_TYPE, float(oscIndex("Hat Closed Metal")));
  r.pp(CHH, PE_P_LEVEL, 0.5f);
  r.pp(OHH, PE_P_OSC_TYPE, float(oscIndex("Hat Open Metal")));
  r.pp(OHH, PE_P_LEVEL, 0.45f);
  r.pp(OHH, PE_P_MFX_SEND, 1);
  r.pp(OHH, PE_P_FX_SELECT, 0);  // delay -> reverb
  r.pp(CHH, PE_P_CHOKE_GROUP, 1);
  r.pp(OHH, PE_P_CHOKE_GROUP, 1);
  r.pp(CLAP, PE_P_OSC_TYPE, float(oscIndex("Clap Classic")));
  r.pp(CLAP, PE_P_LEVEL, 0.55f);
  r.pp(CLAP, PE_P_MFX_SEND, 1);
  r.pp(CLAP, PE_P_FX_SELECT, 0);
  r.pp(TOM, PE_P_OSC_TYPE, float(oscIndex("Tom Electronic")));
  r.pp(TOM, PE_P_LEVEL, 0.6f);
  r.pp(PERC, PE_P_OSC_TYPE, float(oscIndex("Perc Wood")));
  r.pp(PERC, PE_P_LEVEL, 0.4f);
  r.pp(PERC, PE_P_SWING_SW, 0);  // straight percussion against the swung hats
  for (int p : {KICK, SNARE, CHH, OHH, CLAP, TOM, PERC}) {
    r.pp(p, PE_P_PART_KIND, 1);
    r.pp(p, PE_P_ACCENT_GROUP, 1);
  }
  r.pp(PE_ACCENT_PART_DRUM, PE_P_LEVEL, 0.55f);
  for (int b = 0; b < 2; ++b) {
    const int o = b * 16;
    for (int s = 0; s < 16; s += 4) r.note(KICK, o + s, 36, 1.0f, 0.5f);
    r.note(SNARE, o + 4, 38);
    r.note(SNARE, o + 12, 38);
    r.note(CLAP, o + 12, 39, 0.8f);
    for (int s = 0; s < 16; ++s)
      if (s % 4 != 2) r.note(CHH, o + s, 42, s % 2 ? 0.6f : 0.9f);
    for (int s = 2; s < 16; s += 4) r.note(OHH, o + s, 46, 0.8f);
    for (int s : {3, 7, 11, 13}) r.note(PERC, o + s, 60, 0.7f);
    for (int s = 0; s < 16; s += 8) r.step(PE_ACCENT_PART_DRUM, o + s, -1, -1, -1, -1, 1, 0.5f);
  }
  // Roll fills (trigger-hold lanes): snare roll on the last two steps, tom roll.
  r.note(SNARE, 30, 38, 0.8f);
  r.note(SNARE, 31, 38, 0.9f);
  r.motion(SNARE, PE_P_ROLL, 0, 0);
  r.motion(SNARE, PE_P_ROLL, 30, 1);
  r.note(TOM, 27, 45, 0.9f);
  r.note(TOM, 28, 43, 0.9f);
  r.motion(TOM, PE_P_ROLL, 0, 0);
  r.motion(TOM, PE_P_ROLL, 28, 1);
  r.motion(TOM, PE_P_ROLL, 29, 0);

  // ---- bass: mono, long legato gates, filter motion
  r.pp(BASS, PE_P_OSC_TYPE, float(oscIndex("Saw")));
  r.pp(BASS, PE_P_PART_KIND, 2);
  r.pp(BASS, PE_P_VOICE_ASSIGN, 0);  // Mono1: legato only from long gates
  r.pp(BASS, PE_P_LEVEL, 0.7f);
  r.pp(BASS, PE_P_CUTOFF, 0.45f);
  r.pp(BASS, PE_P_RESONANCE, 0.45f);
  r.pp(BASS, PE_P_EG_INT, 0.35f);
  r.pp(BASS, PE_P_DRIVE, 0.3f);
  r.pp(BASS, PE_P_AMP_EG, 0);
  r.pp(BASS, PE_P_GLIDE, 0.25f);
  r.pp(BASS, PE_P_GLIDE_MODE, 1);
  r.pp(BASS, PE_P_MOTION_SEQ, 1);
  r.motion(BASS, PE_P_CUTOFF, 0, 0.35f);
  r.motion(BASS, PE_P_CUTOFF, 24, 0.7f);
  const int bassLine[16] = {36, -1, 36, 48, -1, 36, 39, -1, 36, -1, 43, 41, -1, 39, 36, 34};
  for (int b = 0; b < 2; ++b)
    for (int s = 0; s < 16; ++s)
      if (bassLine[s] >= 0) r.note(BASS, b * 16 + s, bassLine[s], 0.9f, (s == 6 || s == 13) ? 1.5f : 0.45f);
  r.note(BASS, 28, 34, 0.9f, 3.5f);  // long note gliding into the fill (legato over steps 28..31)
  r.note(BASS, 30, 36, 0.9f, 0.5f);

  // ---- pad: chords with gates of 8 steps, to slot 2 (reverb)
  r.pp(PAD, PE_P_OSC_TYPE, float(oscIndex("Chord Soft")));
  r.pp(PAD, PE_P_OSC_WAVE, 4.0f);  // minor chord form
  r.pp(PAD, PE_P_PART_KIND, 2);
  r.pp(PAD, PE_P_VOICE_ASSIGN, 0);
  r.pp(PAD, PE_P_LEVEL, 0.35f);
  r.pp(PAD, PE_P_ATTACK, 0.45f);
  r.pp(PAD, PE_P_AMP_EG, 0);
  r.pp(PAD, PE_P_CUTOFF, 0.62f);
  r.pp(PAD, PE_P_MFX_SEND, 1);
  r.pp(PAD, PE_P_FX_SELECT, 1);
  r.note(PAD, 0, 60, 0.8f, 7.5f);
  r.note(PAD, 8, 63, 0.8f, 7.5f);
  r.note(PAD, 16, 58, 0.8f, 7.5f);
  r.note(PAD, 24, 56, 0.8f, 7.5f);

  // ---- lead: ribbon arp (synth), to the chorus slot
  r.pp(LEAD, PE_P_OSC_TYPE, float(oscIndex("Unison")));
  r.pp(LEAD, PE_P_PART_KIND, 2);
  r.pp(LEAD, PE_P_BASE_NOTE, 72);
  r.pp(LEAD, PE_P_LEVEL, 0.4f);
  r.pp(LEAD, PE_P_CUTOFF, 0.7f);
  r.pp(LEAD, PE_P_AMP_EG, 0);
  r.pp(LEAD, PE_P_DECAY, 0.4f);
  r.pp(LEAD, PE_P_MFX_SEND, 1);
  r.pp(LEAD, PE_P_FX_SELECT, 2);
  r.pp(LEAD, PE_P_MOD_TYPE, float(tableIndex(PE_TABLE_MOD, "Triangle")));
  r.pp(LEAD, PE_P_MOD_DEST, 5);  // cutoff
  r.pp(LEAD, PE_P_MOD_DEPTH, -0.35f);
  r.pp(LEAD, PE_P_MOD_SYNC, 1);
  r.pp(LEAD, PE_P_MOD_SPEED, 0.45f);
  // Everything else silent.
  for (int p : {7, 11, 12, 13, 14, 15}) r.pp(p, PE_P_MUTE, 1);
}

/// Song positions: each pushes timed events to the pending buffer and commits
/// at the loop end. `mutes` = parts muted from tick 0 (others unmuted).
void position(Rec& r, unsigned mutes, int variant) {
  r.call1("pe_set_edit_target", pe_set_edit_target, PE_TARGET_PENDING);
  r.call0("pe_clear_timed_events", pe_clear_timed_events);
  for (int p : {KICK, SNARE, CHH, OHH, CLAP, TOM, PERC, BASS, LEAD, PAD})
    r.ev(0, PE_EV_MUTE, p, 0, (mutes >> p) & 1u ? 1.0f : 0.0f);
  switch (variant) {
    case 2:  // ribbon lead phrase: touch at bar 1, slider moves, release
      r.ev(0, PE_EV_RIBBON, LEAD, 3, 0.35f, 0.5f);
      r.ev(192, PE_EV_RIBBON, LEAD, 1, 0.6f, 0.7f);
      r.ev(384, PE_EV_RIBBON, LEAD, 1, 0.8f, 0.85f);
      r.ev(576, PE_EV_RIBBON, LEAD, 1, 0.3f, 0.6f);
      r.ev(720, PE_EV_RIBBON, LEAD, 0, 0.0f, 0.0f);
      break;
    case 3:  // tempo push + ribbon with the tube driven harder
      r.ev(0, PE_EV_GLOBAL_PARAM, 0, PE_G_BPM, 132.0f);
      r.ev(0, PE_EV_GLOBAL_PARAM, 0, PE_G_TUBE_GAIN, 0.55f);
      r.ev(0, PE_EV_RIBBON, LEAD, 3, 0.9f, 0.3f);
      r.ev(288, PE_EV_RIBBON, LEAD, 1, 0.5f, 0.95f);
      r.ev(384, PE_EV_RIBBON, LEAD, 0, 0.0f, 0.0f);
      r.ev(400, PE_EV_PITCH_BEND, BASS, 0, 2.0f);
      r.ev(560, PE_EV_PITCH_BEND, BASS, 0, 0.0f);
      break;
    case 4:  // breakdown: kick back in at bar 2
      r.ev(384, PE_EV_MUTE, KICK, 0, 0.0f);
      r.ev(384, PE_EV_FX_PARAM, 1, PE_FX_P1, 0.8f);
      break;
    default: break;
  }
  r.call1("pe_set_edit_target", pe_set_edit_target, PE_TARGET_ACTIVE);
  r.call1("pe_commit_pending", pe_commit_pending, PE_COMMIT_AT_LOOP_END);
}

}  // namespace

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : PE_OUT_DIR;
  mkdir(dir.c_str(), 0755);
  pe_engine* e = pe_create(kSr);
  if (!e) return 1;
  Rec r(e);
  r.romGenerate(0, 8);  // the kick uses Drum ROM waves 0..7
  r.gp(PE_G_MASTER_LEVEL, 0.8f);
  r.gp(PE_G_TUBE_ON, 1);
  r.gp(PE_G_TUBE_GAIN, 0.35f);
  program(r);  // active buffer
  r.call1("pe_set_edit_target", pe_set_edit_target, PE_TARGET_PENDING);
  program(r);  // pending buffer gets the same pattern (positions only change events)
  r.call1("pe_set_edit_target", pe_set_edit_target, PE_TARGET_ACTIVE);
  r.render(256);

  // Position 1 (intro: kick + hats + perc) goes live immediately.
  const unsigned all = (1u << KICK) | (1u << SNARE) | (1u << CHH) | (1u << OHH) | (1u << CLAP) | (1u << TOM) |
                       (1u << PERC) | (1u << BASS) | (1u << LEAD) | (1u << PAD);
  const unsigned intro = all & ~((1u << KICK) | (1u << CHH) | (1u << OHH) | (1u << PERC));
  position(r, intro, 0);
  r.call1("pe_commit_pending", pe_commit_pending, PE_COMMIT_NOW);
  r.call0("pe_play", pe_play);
  const double loop128 = 32.0 * kSr * 60.0 / 128.0 / 4.0;  // 2 bars at 128 BPM
  const double loop132 = 32.0 * kSr * 60.0 / 132.0 / 4.0;
  int rendered = 0;
  double target = 0.0;
  auto renderLoop = [&](double frames) {
    target += frames;
    const int n = int(std::ceil(target)) - rendered;
    r.render(n);
    rendered += n;
  };
  // Each position is queued while the previous one plays; it becomes active
  // at the next loop start.
  position(r, (1u << LEAD) | (1u << PAD) | (1u << TOM), 0);  // + bass, snare, clap
  renderLoop(loop128);
  position(r, 0, 2);  // full + ribbon lead
  renderLoop(loop128);
  position(r, 0, 3);  // tempo 132, lead, bend
  renderLoop(loop128);
  position(r, (1u << KICK) | (1u << BASS) | (1u << CHH) | (1u << SNARE) | (1u << CLAP), 4);  // breakdown
  renderLoop(loop132);
  position(r, (1u << LEAD), 0);  // outro groove
  renderLoop(loop132);
  renderLoop(loop132);
  r.call0("pe_stop", pe_stop);
  r.render(kSr * 2);  // tails

  const std::string wav = dir + "/demo_v3.wav";
  writeWav16(wav.c_str(), r.out, 2, kSr);
  const std::string js = dir + "/demo_v3_script.json";
  if (std::FILE* f = std::fopen(js.c_str(), "w")) {
    std::fprintf(f, "{\n  \"sampleRate\": %d,\n  \"segments\": [%s\n  ]\n}\n", kSr, r.segs.c_str());
    std::fclose(f);
  }
  std::printf("wrote %s (%.2f s, %d sequencer + %d ribbon note-ons via the FIFO, %d dropped) and %s\n", wav.c_str(),
              double(r.out.size() / 2) / kSr, r.notes, r.ribbonNotes, pe_get_dropped_events(e), js.c_str());
  pe_destroy(e);
  return 0;
}
