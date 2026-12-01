// render_demo.cpp — programs the v2 showcase (16 parts, chords, ties, glide,
// motion sequences, insert FX, a generated user sample, pattern double buffer
// with a commit at the loop end, gate arpeggiator, master-FX motion) through
// the public C ABI and renders it offline:
//   out/demo_v2.wav            48 kHz, 16-bit stereo
//   out/demo_v2_script.json    the exact call sequence (replayed by
//                              web_build/test_wasm.mjs to compare wasm/native)
//   out/voices/<osc>.wav       one short file per oscillator model
//
//   render_demo [outDir]
#include <sys/stat.h>

#include <cctype>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#include "pulse_engine.h"
#include "tools/wav_writer.h"

namespace {

constexpr int kSr = 48000;

/// Executes ABI calls and records them as JSON ([name, args...]).
struct Rec {
  pe_engine* e;
  explicit Rec(pe_engine* engine) : e(engine) {}
  std::vector<float> out;
  std::string json = "[";
  bool first = true;

  void add(const std::string& s) {
    json += first ? "\n  " : ",\n  ";
    json += s;
    first = false;
  }
  static std::string f(float v) {
    if (std::isnan(v)) return "\"NaN\"";
    char b[32];
    std::snprintf(b, sizeof b, "%.9g", static_cast<double>(v));
    return b;
  }
  static std::string i(int v) { return std::to_string(v); }

  void pp(int part, int id, float v) {
    pe_set_part_param(e, part, id, v);
    add("[\"pe_set_part_param\"," + i(part) + "," + i(id) + "," + f(v) + "]");
  }
  void gp(int id, float v) {
    pe_set_global_param(e, id, v);
    add("[\"pe_set_global_param\"," + i(id) + "," + f(v) + "]");
  }
  void step(int part, int s, int n0, int n1, int n2, int n3, float vel, float gate) {
    pe_set_step(e, part, s, 1, n0, n1, n2, n3, vel, gate);
    add("[\"pe_set_step\"," + i(part) + "," + i(s) + ",1," + i(n0) + "," + i(n1) + "," + i(n2) + "," + i(n3) + "," +
        f(vel) + "," + f(gate) + "]");
  }
  void note(int part, int s, int n, float vel = 1.0f, float gate = 0.5f) { step(part, s, n, -1, -1, -1, vel, gate); }
  void motion(int part, int id, int s, float v) {
    pe_set_motion(e, part, id, s, v);
    add("[\"pe_set_motion\"," + i(part) + "," + i(id) + "," + i(s) + "," + f(v) + "]");
  }
  void mfxMotion(int s, int on, float x, float y) {
    pe_set_mfx_motion(e, s, on, x, y);
    add("[\"pe_set_mfx_motion\"," + i(s) + "," + i(on) + "," + f(x) + "," + f(y) + "]");
  }
  void call0(const char* name, int32_t (*fn)(pe_engine*)) {
    fn(e);
    add(std::string("[\"") + name + "\"]");
  }
  void call1(const char* name, int32_t (*fn)(pe_engine*, int32_t), int a) {
    fn(e, a);
    add(std::string("[\"") + name + "\"," + i(a) + "]");
  }
  void noteOn(int part, int n, float vel) {
    pe_note_on(e, part, n, vel);
    add("[\"pe_note_on\"," + i(part) + "," + i(n) + "," + f(vel) + "]");
  }
  void noteOff(int part, int n) {
    pe_note_off(e, part, n);
    add("[\"pe_note_off\"," + i(part) + "," + i(n) + "]");
  }
  /// Deterministic generated sample (same formula in test_util.mjs).
  void sample(int slot, int frames) {
    float* d = pe_sample_alloc(e, slot, frames, 1, kSr);
    for (int k = 0; k < frames; ++k) {
      const double t = static_cast<double>(k) / kSr;
      const double env = std::exp(-t * 6.0) * (1.0 - std::exp(-t * 400.0));
      d[k] = static_cast<float>(0.6 * env * std::sin(2.0 * M_PI * (220.0 * t + 300.0 * t * t)) +
                                0.2 * env * std::sin(2.0 * M_PI * 660.0 * t));
    }
    pe_sample_commit(e, slot);
    add("[\"@sample\"," + i(slot) + "," + i(frames) + "]");
  }
  void points(int slot, int start, int end, int loop, int root) {
    pe_sample_set_points(e, slot, start, end, loop, root);
    add("[\"pe_sample_set_points\"," + i(slot) + "," + i(start) + "," + i(end) + "," + i(loop) + "," + i(root) + "]");
  }
  void render(int frames) {
    const size_t old = out.size();
    out.resize(old + static_cast<size_t>(frames) * 2);
    for (int done = 0; done < frames; done += 128) {  // AudioWorklet-sized quanta
      const int n = frames - done < 128 ? frames - done : 128;
      pe_render(e, nullptr, out.data() + old + static_cast<size_t>(done) * 2, n);
    }
    add("[\"@render\"," + i(frames) + "]");
  }
};

int oscIndex(const char* name) {
  for (int k = 0; k < pe_table_count(PE_TABLE_OSC); ++k)
    if (std::string(pe_table_name(PE_TABLE_OSC, k)) == name) return k;
  return 0;
}
int tableIndex(int table, const char* name) {
  for (int k = 0; k < pe_table_count(table); ++k)
    if (std::string(pe_table_name(table, k)) == name) return k;
  return 0;
}

enum { KICK, SNARE, CH, OH, CLAP, TOM, PERC, CYM, BASS, LEAD, PAD, STAB, SAMP, ARP, BELL, SUB };

void soundDesign(Rec& r) {
  r.gp(PE_G_BPM, 124.0f);
  r.gp(PE_G_SWING, 0.08f);
  r.gp(PE_G_LENGTH, 32.0f);
  r.gp(PE_G_GROOVE_TYPE, static_cast<float>(tableIndex(PE_TABLE_GROOVE, "House Push")));
  r.gp(PE_G_GROOVE_DEPTH, 0.6f);
  r.gp(PE_G_PATTERN_LEVEL, 0.9f);
  r.gp(PE_G_MASTER_LEVEL, 0.8f);
  r.gp(PE_G_MFX_TYPE, static_cast<float>(tableIndex(PE_TABLE_MFX, "Ping-Pong Delay")));
  r.gp(PE_G_MFX_ON, 1.0f);
  r.gp(PE_G_MFX_X, 0.45f);
  r.gp(PE_G_MFX_Y, 0.35f);
  r.pp(KICK, PE_P_LEVEL, 0.8f);
  r.pp(SNARE, PE_P_LEVEL, 0.6f);
  r.pp(CH, PE_P_LEVEL, 0.55f);
  r.pp(OH, PE_P_LEVEL, 0.45f);
  r.pp(CLAP, PE_P_LEVEL, 0.5f);
  r.pp(CLAP, PE_P_MFX_SEND, 1.0f);
  r.pp(TOM, PE_P_LEVEL, 0.55f);
  r.pp(PERC, PE_P_LEVEL, 0.4f);
  r.pp(CYM, PE_P_LEVEL, 0.3f);
  // Bass: saw, Mono2 + glide, resonant LP with EG and cutoff motion.
  r.pp(BASS, PE_P_LEVEL, 0.8f);
  r.pp(BASS, PE_P_CUTOFF, 0.3f);
  r.pp(BASS, PE_P_RESONANCE, 0.5f);
  r.pp(BASS, PE_P_EG_INT, 0.35f);
  r.pp(BASS, PE_P_DECAY, 0.4f);
  r.pp(BASS, PE_P_GLIDE, 0.12f);
  r.pp(BASS, PE_P_MOTION_SEQ, 1.0f);
  // Lead: supersaw-ish, IFX chorus, delay send, vibrato.
  r.pp(LEAD, PE_P_OSC_TYPE, static_cast<float>(oscIndex("Supersaw")));
  r.pp(LEAD, PE_P_LEVEL, 0.55f);
  r.pp(LEAD, PE_P_CUTOFF, 0.62f);
  r.pp(LEAD, PE_P_DECAY, 0.6f);
  r.pp(LEAD, PE_P_AMP_EG, 0.0f);
  r.pp(LEAD, PE_P_GLIDE, 0.08f);
  r.pp(LEAD, PE_P_MOD_TYPE, static_cast<float>(tableIndex(PE_TABLE_MOD, "LFO Sine > Pitch")));
  r.pp(LEAD, PE_P_MOD_DEPTH, 0.18f);
  r.pp(LEAD, PE_P_MOD_SPEED, 0.62f);
  r.pp(LEAD, PE_P_MFX_SEND, 1.0f);
  // Pad: Poly1 chords, slow attack, tremolo-ish sync amp mod.
  r.pp(PAD, PE_P_OSC_TYPE, static_cast<float>(oscIndex("PWM")));
  r.pp(PAD, PE_P_LEVEL, 0.5f);
  r.pp(PAD, PE_P_ATTACK, 0.45f);
  r.pp(PAD, PE_P_DECAY, 0.75f);
  r.pp(PAD, PE_P_CUTOFF, 0.55f);
  r.pp(PAD, PE_P_IFX_ON, 1.0f);
  r.pp(PAD, PE_P_IFX_TYPE, static_cast<float>(tableIndex(PE_TABLE_IFX, "Chorus")));
  r.pp(PAD, PE_P_IFX_EDIT, 0.6f);
  // Stabs: Poly1 short chords, phaser, cutoff motion (trigger hold).
  r.pp(STAB, PE_P_LEVEL, 0.55f);
  r.pp(STAB, PE_P_AMP_EG, 1.0f);
  r.pp(STAB, PE_P_DECAY, 0.35f);
  r.pp(STAB, PE_P_IFX_ON, 1.0f);
  r.pp(STAB, PE_P_IFX_TYPE, static_cast<float>(tableIndex(PE_TABLE_IFX, "Phaser")));
  r.pp(STAB, PE_P_MFX_SEND, 1.0f);
  r.pp(STAB, PE_P_MOTION_SEQ, 2.0f);
  // Sampler part (generated chirp).
  r.sample(0, kSr / 2);
  r.points(0, 0, 0, -1, 57);
  r.pp(SAMP, PE_P_OSC_TYPE, static_cast<float>(oscIndex("User Sample")));
  r.pp(SAMP, PE_P_SAMPLE_SLOT, 0.0f);
  r.pp(SAMP, PE_P_FILTER_TYPE, 0.0f);
  r.pp(SAMP, PE_P_LEVEL, 0.6f);
  r.pp(SAMP, PE_P_VOICE_ASSIGN, 0.0f);
  r.pp(SAMP, PE_P_MFX_SEND, 1.0f);
  r.pp(SAMP, PE_P_SAMPLE_GAIN, 3.0f);
  // Arp part: pluck, chords via the gate arp.
  r.pp(ARP, PE_P_OSC_TYPE, static_cast<float>(oscIndex("Pluck")));
  r.pp(ARP, PE_P_LEVEL, 0.6f);
  r.pp(ARP, PE_P_PAN, 0.25f);
  r.pp(ARP, PE_P_VOICE_ASSIGN, 2.0f);
  r.pp(ARP, PE_P_MFX_SEND, 1.0f);
  r.pp(BELL, PE_P_OSC_TYPE, static_cast<float>(oscIndex("FM Bell")));
  r.pp(BELL, PE_P_LEVEL, 0.4f);
  r.pp(BELL, PE_P_PAN, -0.35f);
  r.pp(BELL, PE_P_MFX_SEND, 1.0f);
  r.pp(SUB, PE_P_OSC_TYPE, static_cast<float>(oscIndex("Sine")));
  r.pp(SUB, PE_P_LEVEL, 0.45f);
  r.pp(SUB, PE_P_PITCH, 0.0f);
  r.pp(SUB, PE_P_VOICE_ASSIGN, 0.0f);
}

void drums(Rec& r, bool full) {
  for (int s = 0; s < 32; s += 4) r.note(KICK, s, 60, 1.0f, 0.5f);
  for (int s : {4, 12, 20, 28}) r.note(full ? CLAP : SNARE, s, 60, 0.95f);
  if (full) r.note(SNARE, 28, 60, 0.7f);
  for (int s = 0; s < 32; ++s) {
    const float v = (s % 4 == 0) ? 0.85f : (s % 2 ? 0.45f : 0.65f);
    if (s % 4 != 2) r.note(CH, s, 60, v, 0.3f);
  }
  for (int s = 2; s < 32; s += 4) r.note(OH, s, 60, 0.7f);
  r.note(CYM, 0, 60, 0.8f);
  for (int s : {7, 15, 23}) r.note(PERC, s, 60, 0.6f);
  if (full) {
    r.note(TOM, 29, 45, 0.8f);
    r.note(TOM, 30, 52, 0.85f);
    r.note(TOM, 31, 57, 0.9f);
  }
}

void bassline(Rec& r) {
  const int notes[32] = {33, 0, 45, 33, 0, 33, 45, 0, 36, 0, 48, 36, 0, 0, 43, 45,
                         29, 0, 41, 29, 0, 29, 41, 0, 31, 0, 43, 31, 0, 31, 43, 45};
  for (int s = 0; s < 32; ++s)
    if (notes[s]) r.note(BASS, s, notes[s], s % 4 == 2 ? 1.0f : 0.8f, (s == 14 || s == 30) ? 1.0f : 0.6f);
  for (int s : {0, 8, 16, 24}) r.note(SUB, s, notes[s] - 12 + 12, 0.9f, 0.9f);
  r.motion(BASS, PE_P_CUTOFF, 0, 0.22f);
  r.motion(BASS, PE_P_CUTOFF, 12, 0.5f);
  r.motion(BASS, PE_P_CUTOFF, 24, 0.3f);
}

void chords(Rec& r) {
  // Am9 | Fmaj7 (ties hold the pad across a bar).
  r.step(PAD, 0, 57, 60, 64, 71, 0.8f, 1.0f);
  for (int s = 1; s < 16; ++s) r.step(PAD, s, 57, 60, 64, 71, 0.8f, s == 15 ? 0.9f : 1.0f);
  r.step(PAD, 16, 53, 57, 60, 64, 0.8f, 1.0f);
  for (int s = 17; s < 32; ++s) r.step(PAD, s, 53, 57, 60, 64, 0.8f, s == 31 ? 0.9f : 1.0f);
  for (int s : {3, 6, 11, 19, 22, 27}) {
    const bool a = s < 16;
    r.step(STAB, s, a ? 69 : 65, a ? 72 : 69, a ? 76 : 72, -1, 0.75f, 0.2f);
  }
  r.motion(STAB, PE_P_CUTOFF, 0, 0.45f);
  r.motion(STAB, PE_P_CUTOFF, 16, 0.75f);
  r.motion(STAB, PE_P_IFX_EDIT, 0, 0.2f);
  r.motion(STAB, PE_P_IFX_EDIT, 16, 0.8f);
}

void renderDemo(const std::string& dir) {
  Rec r(pe_create(kSr));
  const int step = static_cast<int>(std::lround(kSr * 60.0 / 124.0 / 4.0));  // ~5806 frames
  const int loop = 32 * kSr * 60 / 124 / 4;                                  // 2 bars (exact: 185806.45)
  soundDesign(r);
  drums(r, false);
  bassline(r);
  r.call0("pe_play", pe_play);
  r.render(loop);  // A1: drums + bass
  chords(r);
  r.note(SAMP, 10, 57, 0.9f);
  r.note(SAMP, 26, 52, 0.9f);
  r.render(loop / 2);
  // Prepare pattern B in the PENDING buffer while A plays; commit at loop end.
  r.call1("pe_set_edit_target", pe_set_edit_target, PE_TARGET_PENDING);
  soundDesign(r);
  drums(r, true);
  bassline(r);
  chords(r);
  r.note(SAMP, 10, 57, 0.9f);
  r.note(SAMP, 26, 52, 0.9f);
  const int lead[][3] = {{0, 76, 6}, {6, 74, 2}, {8, 72, 4}, {12, 69, 4}, {16, 72, 6}, {22, 71, 2}, {24, 67, 8}};
  for (const auto& l : lead) {
    for (int k = 0; k < l[2]; ++k) r.note(LEAD, l[0] + k, l[1], 0.85f, k + 1 < l[2] ? 1.0f : 0.7f);
  }
  for (int s : {2, 9, 18, 25}) r.note(BELL, s, 84 + (s % 3) * 3, 0.6f, 0.3f);
  // Master-FX motion: delay feedback (y) rises, x sweeps.
  r.mfxMotion(0, 1, 0.3f, 0.2f);
  r.mfxMotion(16, -1, 0.7f, 0.55f);
  r.mfxMotion(31, -1, 0.4f, NAN);
  r.call1("pe_set_edit_target", pe_set_edit_target, PE_TARGET_ACTIVE);
  r.call1("pe_commit_pending", pe_commit_pending, PE_COMMIT_AT_LOOP_END);
  r.render(loop - loop / 2);  // -> B starts sample-accurately here
  r.render(loop);             // B1
  // Arp section over B2: Am7 chord, 1/16 "Up 2 Oct" then trance gate.
  r.gp(PE_G_ARP_ON, 1.0f);
  r.gp(PE_G_ARP_TYPE, static_cast<float>(tableIndex(PE_TABLE_ARP, "Up 2 Oct")));
  r.gp(PE_G_ARP_RATE, 3.0f / 7.0f);
  r.gp(PE_G_ARP_GATE, 0.45f);
  for (int n : {57, 60, 64, 67}) r.noteOn(ARP, n, 0.8f);
  r.render(loop / 2);
  r.gp(PE_G_ARP_TYPE, static_cast<float>(tableIndex(PE_TABLE_ARP, "Trance Gate A")));
  r.gp(PE_G_ARP_GATE, 0.6f);
  r.render(loop / 2);
  r.noteOff(ARP, -1);
  r.gp(PE_G_ARP_ON, 0.0f);
  // Outro: MFX touch (live override of the motion), then stop and let tails ring.
  r.gp(PE_G_MFX_X, 0.85f);
  r.gp(PE_G_MFX_Y, 0.7f);
  r.gp(PE_G_MFX_ON, 1.0f);
  r.render(loop / 2);
  r.call0("pe_stop", pe_stop);
  r.render(kSr * 2);
  (void)step;
  r.json += "\n]\n";

  const std::string wav = dir + "/demo_v2.wav";
  if (!writeWav16(wav.c_str(), r.out, 2, kSr)) std::fprintf(stderr, "failed to write %s\n", wav.c_str());
  const std::string js = dir + "/demo_v2_script.json";
  if (std::FILE* f = std::fopen(js.c_str(), "w")) {
    std::fputs(r.json.c_str(), f);
    std::fclose(f);
  }
  std::printf("wrote %s (%.2f s) and %s\n", wav.c_str(), static_cast<double>(r.out.size() / 2) / kSr, js.c_str());
  pe_destroy(r.e);
}

void renderVoices(const std::string& dir) {
  const int n = pe_table_count(PE_TABLE_OSC);
  for (int v = 0; v < n; ++v) {
    const int cat = pe_table_category(PE_TABLE_OSC, v);
    if (cat == PE_OSC_CAT_SAMPLE || cat == PE_OSC_CAT_AUDIO_IN) continue;
    pe_engine* e = pe_create(kSr);
    Rec r(e);
    r.pp(9, PE_P_OSC_TYPE, static_cast<float>(v));
    r.pp(9, PE_P_FILTER_TYPE, 0.0f);
    r.pp(9, PE_P_AMP_EG, 1.0f);
    r.pp(9, PE_P_DECAY, 0.55f);
    r.noteOn(9, 45, 1.0f);
    r.render(kSr * 3 / 10);
    r.noteOn(9, 52, 0.7f);  // retrigger
    r.render(kSr * 4 / 10);
    r.noteOff(9, -1);
    r.render(kSr);
    std::string name = pe_table_name(PE_TABLE_OSC, v);
    for (char& c : name) c = (c == ' ' || c == '/' || c == '&') ? '_' : static_cast<char>(std::tolower(c));
    writeWav16((dir + "/voices/" + name + ".wav").c_str(), r.out, 2, kSr);
    pe_destroy(e);
  }
  std::printf("wrote voice files to %s/voices\n", dir.c_str());
}

}  // namespace

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] : PE_OUT_DIR;
  mkdir(dir.c_str(), 0755);
  mkdir((dir + "/voices").c_str(), 0755);
  renderDemo(dir);
  if (argc <= 2) renderVoices(dir);
  return 0;
}
