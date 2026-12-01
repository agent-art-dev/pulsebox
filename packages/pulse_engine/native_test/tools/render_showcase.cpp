// render_showcase.cpp — v2.1 sound showcase through the public C ABI:
// eight 2-bar sections (128 BPM, ~30 s) walking through the new oscillator
// models, filters, insert FX and master FX. Writes out/showcase_v2_1.wav and
// prints a numeric analysis (peak, clipping, largest sample step, per-section
// loudness).
//
//   render_showcase [outDir]
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "pulse_engine.h"
#include "tools/wav_writer.h"

namespace {

constexpr int kSr = 48000;
constexpr float kBpm = 128.0f;
pe_engine* g_e = nullptr;

int find(int table, const char* name) {
  for (int i = 0; i < pe_table_count(table); ++i)
    if (std::strcmp(pe_table_name(table, i), name) == 0) return i;
  std::fprintf(stderr, "missing table entry: %s\n", name);
  return 0;
}

struct PartSpec {
  const char* osc;
  const char* filter = "Off";
  float cutoff = 1.0f, reso = 0.1f;
  const char* ifx = nullptr;
  float ifxEdit = 0.5f;
  float level = 0.7f, edit = 0.5f, decay = 0.5f, pan = 0.0f;
  bool send = false;
  int poly = 0;  // voice assign
  float egInt = 0.0f, attack = 0.0f;
};

void part(int p, const PartSpec& s) {
  pe_set_part_param(g_e, p, PE_P_MUTE, 0.0f);
  pe_set_part_param(g_e, p, PE_P_OSC_TYPE, static_cast<float>(find(PE_TABLE_OSC, s.osc)));
  pe_set_part_param(g_e, p, PE_P_FILTER_TYPE, static_cast<float>(find(PE_TABLE_FILTER, s.filter)));
  pe_set_part_param(g_e, p, PE_P_CUTOFF, s.cutoff);
  pe_set_part_param(g_e, p, PE_P_RESONANCE, s.reso);
  pe_set_part_param(g_e, p, PE_P_LEVEL, s.level);
  pe_set_part_param(g_e, p, PE_P_OSC_EDIT, s.edit);
  pe_set_part_param(g_e, p, PE_P_DECAY, s.decay);
  pe_set_part_param(g_e, p, PE_P_PAN, s.pan);
  pe_set_part_param(g_e, p, PE_P_MFX_SEND, s.send ? 1.0f : 0.0f);
  pe_set_part_param(g_e, p, PE_P_VOICE_ASSIGN, static_cast<float>(s.poly));
  pe_set_part_param(g_e, p, PE_P_EG_INT, s.egInt);
  pe_set_part_param(g_e, p, PE_P_ATTACK, s.attack);
  if (s.ifx) {
    pe_set_part_param(g_e, p, PE_P_IFX_TYPE, static_cast<float>(find(PE_TABLE_IFX, s.ifx)));
    pe_set_part_param(g_e, p, PE_P_IFX_EDIT, s.ifxEdit);
    pe_set_part_param(g_e, p, PE_P_IFX_ON, 1.0f);
  }
}

// x = hit (vel 1), o = soft hit (vel 0.6)
void beat(int p, const char* pat, int note = 60, float gate = 0.5f) {
  for (int i = 0; i < 16 && pat[i]; ++i)
    if (pat[i] == 'x' || pat[i] == 'o') pe_set_step(g_e, p, i, 1, note, -1, -1, -1, pat[i] == 'x' ? 1.0f : 0.6f, gate);
}
// notes per step (-1 = rest)
void line(int p, const int* notes, float gate = 0.5f, float vel = 0.9f) {
  for (int i = 0; i < 16; ++i)
    if (notes[i] >= 0) pe_set_step(g_e, p, i, 1, notes[i], -1, -1, -1, vel, gate);
}
void chord(int p, int step, int a, int b, int c, int d, float gate) { pe_set_step(g_e, p, step, 1, a, b, c, d, 0.8f, gate); }

void mfx(const char* name, float x, float y) {
  pe_set_global_param(g_e, PE_G_MFX_TYPE, static_cast<float>(find(PE_TABLE_MFX, name)));
  pe_set_global_param(g_e, PE_G_MFX_X, x);
  pe_set_global_param(g_e, PE_G_MFX_Y, y);
}
void pad(bool on) { pe_set_global_param(g_e, PE_G_MFX_ON, on ? 1.0f : 0.0f); }

void reset() {
  pe_clear_pattern(g_e);
  pe_set_global_param(g_e, PE_G_BPM, kBpm);
  pe_set_global_param(g_e, PE_G_LENGTH, 16.0f);
  for (int p = 0; p < PE_NUM_PARTS; ++p) pe_set_part_param(g_e, p, PE_P_MUTE, 1.0f);
}

// ---------------------------------------------------------------- sections
const char* kNames[8] = {"hardtekk", "gabber/hoover", "acoustic", "electro",
                         "mallets", "chip", "vox/granular", "finale"};

void section(int k) {
  reset();
  switch (k) {
    case 0: {  // hardtekk: kick, pedal hat, clap, hard lead through hard clip
      part(0, {"Kick Hardtekk"});
      beat(0, "x...x...x...x...");
      part(1, {"Hat Pedal", "Off", 1, 0.1f, nullptr, 0.5f, 0.5f});
      beat(1, "..x...x...x...x.");
      part(2, {"Clap Classic", "Off", 1, 0.1f, nullptr, 0.5f, 0.55f, 0.5f, 0.5f, 0, true});
      beat(2, "....x.......x...");
      PartSpec lead{"Hard Lead", "LPF Ladder Classic", 0.75f, 0.35f, "Hard Clip", 0.35f, 0.42f, 0.6f, 0.4f, 0.0f, true};
      part(3, lead);
      const int riff[16] = {69, -1, 69, 72, -1, 69, 76, -1, 74, -1, 72, -1, 69, 67, -1, 69};
      line(3, riff, 0.45f);
      mfx("Dotted Delay", 0.4f, 0.35f);
      break;
    }
    case 1: {  // gabber kick, hoover stab, rimshot, beat slicer in bar 2
      part(0, {"Kick Gabber", "Off", 1, 0.1f, nullptr, 0.5f, 0.75f});
      beat(0, "x...x...x...x...");
      part(1, {"Snare Rimshot", "Off", 1, 0.1f, nullptr, 0.5f, 0.6f, 0.5f, 0.5f, 0.1f});
      beat(1, "....x.......x..o");
      part(2, {"Hat Metallic A", "Off", 1, 0.1f, nullptr, 0.5f, 0.5f, 0.5f, 0.5f, -0.3f});
      beat(2, "xoxoxoxoxoxoxoxo");
      PartSpec hv{"Hoover", "LPF 24dB", 0.8f, 0.2f, nullptr, 0.5f, 0.5f, 0.7f, 0.5f, 0.0f, true};
      part(3, hv);
      pe_set_step(g_e, 3, 0, 1, 57, 64, -1, -1, 0.9f, 3.5f);
      pe_set_step(g_e, 3, 8, 1, 55, 62, -1, -1, 0.9f, 3.5f);
      pe_set_part_param(g_e, 3, PE_P_VOICE_ASSIGN, 2.0f);
      mfx("Beat Slicer", 0.4f, 0.45f);
      break;
    }
    case 2: {  // acoustic-ish: kick, long snare, tambourine, timbale, agogo, piano
      part(0, {"Kick Acoustic", "Off", 1, 0.1f, nullptr, 0.5f, 0.85f});
      beat(0, "x.....x.x.......");
      part(1, {"Snare Noise Long", "Off", 1, 0.1f, nullptr, 0.5f, 0.5f, 0.5f, 0.35f, 0, true});
      beat(1, "....x.......x...");
      part(2, {"Tambourine", "Off", 1, 0.1f, nullptr, 0.5f, 0.4f, 0.5f, 0.5f, 0.4f});
      beat(2, "..o...x...o...x.");
      part(4, {"Timbale", "Off", 1, 0.1f, nullptr, 0.5f, 0.45f, 0.5f, 0.5f, -0.4f, true});
      beat(4, "..........x.xx..");
      part(5, {"Agogo", "Off", 1, 0.1f, nullptr, 0.5f, 0.35f, 0.5f, 0.5f, 0.5f});
      beat(5, "x..x..x...x..x..", 60);
      PartSpec pn{"Piano", "Off", 1, 0.1f, nullptr, 0.5f, 0.55f, 0.6f, 0.75f, 0.0f, true, 2};
      part(6, pn);
      chord(6, 0, 57, 60, 64, 67, 3.0f);
      chord(6, 6, 57, 60, 64, 69, 1.5f);
      chord(6, 10, 55, 59, 62, 65, 4.0f);
      mfx("Plate Reverb", 0.5f, 0.45f);
      break;
    }
    case 3: {  // electro: sub kick, reverse clap, metallic hats, reese, wavetable
      part(0, {"Kick Sub Long", "Off", 1, 0.1f, nullptr, 0.5f, 0.8f, 0.5f, 0.35f});
      beat(0, "x.........x.....");
      part(1, {"Clap Reverse", "Off", 1, 0.1f, nullptr, 0.5f, 0.5f, 0.5f, 0.5f, 0, true});
      beat(1, "........x.......");
      part(2, {"Hat Metallic B", "Off", 1, 0.1f, nullptr, 0.5f, 0.35f, 0.5f, 0.3f, 0.3f});
      beat(2, "..x...x...x...x.");
      part(3, {"Reese", "LPF Ladder Classic", 0.45f, 0.5f, "Stereo Widener", 0.8f, 0.6f, 0.55f});
      const int bass[16] = {33, -1, -1, 33, -1, -1, 36, -1, -1, 36, -1, 31, -1, -1, 31, -1};
      line(3, bass, 0.8f);
      PartSpec wt{"Wavetable Basic", "Morph LP-BP-HP", 0.7f, 0.3f, nullptr, 0.5f, 0.45f, 0.2f, 0.5f, 0.2f, true};
      part(4, wt);
      const int arp[16] = {69, 72, 76, 72, 69, 72, 77, 72, 67, 71, 74, 71, 67, 71, 76, 71};
      line(4, arp, 0.4f, 0.8f);
      pe_set_part_param(g_e, 4, PE_P_MOD_TYPE, 1.0f);  // LFO tri > pitch (light vibrato)
      pe_set_part_param(g_e, 4, PE_P_MOD_DEPTH, 0.05f);
      mfx("Tape Stop", 0.55f, 1.0f);
      break;
    }
    case 4: {  // mallets & bells: modal mallet, metal/wood perc, triangle, e-piano
      part(0, {"Perc Wood", "Off", 1, 0.1f, nullptr, 0.5f, 0.45f});
      beat(0, "x..x..x.x..x..x.");
      part(1, {"Perc Metal", "Off", 1, 0.1f, nullptr, 0.5f, 0.35f, 0.5f, 0.5f, 0.3f, true});
      beat(1, "....x.......x...");
      part(2, {"Triangle Ding", "Off", 1, 0.1f, nullptr, 0.5f, 0.25f, 0.5f, 0.5f, 0.5f, true});
      beat(2, "x...............");
      PartSpec ml{"Modal Mallet", "Off", 1, 0.1f, nullptr, 0.5f, 0.55f, 0.3f, 0.8f, -0.2f, true, 2};
      part(3, ml);
      const int mel[16] = {72, -1, 76, 79, 84, -1, 79, 76, 74, -1, 77, 81, 86, -1, 81, 77};
      line(3, mel, 0.9f);
      PartSpec ep{"E-Piano FM", "Off", 1, 0.1f, "Chorus", 0.5f, 0.55f, 0.5f, 0.8f, 0.2f, true, 2};
      part(4, ep);
      chord(4, 0, 60, 64, 67, 71, 7.0f);
      chord(4, 8, 62, 65, 69, 72, 7.0f);
      PartSpec mlb = ml;
      mlb.edit = 0.95f;  // glass
      mlb.level = 0.35f;
      part(5, mlb);
      beat(5, "......x.......x.", 96);
      mfx("Spring Reverb", 0.6f, 0.5f);
      break;
    }
    case 5: {  // chip: pulse lead, chip triangle bass, electronic tom, laser drops
      part(0, {"Kick Punch"});
      beat(0, "x...x...x...x...");
      part(1, {"Tom Electronic", "Off", 1, 0.1f, nullptr, 0.5f, 0.5f, 0.5f, 0.5f, -0.3f});
      beat(1, ".........x.x.xx.");
      part(2, {"Laser Drop", "Off", 1, 0.1f, nullptr, 0.5f, 0.4f, 0.7f, 0.4f, 0.3f, true});
      beat(2, "......x.......x.");
      part(3, {"Chip Pulse", "Off", 1, 0.1f, nullptr, 0.5f, 0.45f, 0.3f, 0.5f, 0.0f, true, 0, 0.0f, 0.03f});
      const int lead[16] = {76, 79, 84, 79, 76, 72, 74, 76, 79, 76, 72, 67, 69, 72, 74, 72};
      line(3, lead, 0.5f);
      part(4, {"Chip Triangle", "Off", 1, 0.1f, nullptr, 0.5f, 0.7f, 0.15f});
      const int b[16] = {36, -1, 48, -1, 36, -1, 48, -1, 41, -1, 53, -1, 43, -1, 55, -1};
      line(4, b, 0.4f);
      mfx("Bit Rush", 0.45f, 0.8f);
      break;
    }
    case 6: {  // voice & textures: formant vox, granular pad, drawbar, string, pluck bell, acid
      part(0, {"Kick Deep"});
      beat(0, "x.......x.......");
      part(1, {"Snare Brush", "Off", 1, 0.1f, nullptr, 0.5f, 0.45f, 0.5f, 0.5f, 0, true});
      beat(1, "....x.......x...");
      PartSpec gp{"Granular Pad", "LPF 12dB", 0.7f, 0.1f, nullptr, 0.5f, 0.4f, 0.6f, 0.9f, 0.0f, true, 2, 0.0f, 0.4f};
      part(2, gp);
      chord(2, 0, 57, 64, 69, 72, 16.0f);
      PartSpec vx{"Formant Vox", "Off", 1, 0.1f, nullptr, 0.5f, 0.5f, 0.2f, 0.7f, -0.2f, true};
      part(3, vx);
      pe_set_step(g_e, 3, 0, 1, 69, -1, -1, -1, 0.9f, 7.5f);
      pe_set_step(g_e, 3, 8, 1, 72, -1, -1, -1, 0.9f, 7.5f);
      pe_set_part_param(g_e, 3, PE_P_MOTION_SEQ, 1.0f);
      PartSpec ac{"Acid Saw", "LPF Scream", 0.35f, 0.75f, nullptr, 0.5f, 0.45f, 0.2f, 0.3f, 0.2f, false, 1, 0.5f};
      part(4, ac);
      const int acid[16] = {45, 45, 57, 45, -1, 45, 48, 45, 45, 57, -1, 45, 50, 45, 52, 57};
      for (int i = 0; i < 16; ++i)
        if (acid[i] >= 0) pe_set_step(g_e, 4, i, 1, acid[i], -1, -1, -1, (i % 4 == 2) ? 1.0f : 0.7f, i == 1 ? 1.0f : 0.5f);
      part(5, {"Pluck Bell", "Off", 1, 0.1f, nullptr, 0.5f, 0.35f, 0.6f, 0.5f, 0.4f, true});
      beat(5, "..x...x..x....x.", 81);
      part(6, {"String", "Off", 1, 0.1f, nullptr, 0.5f, 0.45f, 0.85f, 0.8f, -0.4f, true});
      pe_set_step(g_e, 6, 0, 1, 57, -1, -1, -1, 0.8f, 15.0f);
      part(7, {"Organ Drawbar", "Off", 1, 0.1f, "Tape Saturation", 0.4f, 0.3f, 0.75f, 0.6f, 0.3f});
      chord(7, 4, 69, 72, 76, -1, 0.5f);
      chord(7, 12, 67, 71, 74, -1, 0.5f);
      mfx("Granular Cloud", 0.5f, 0.5f);
      break;
    }
    default: {  // finale: wavetables, vinyl, new filters/FX, vinyl brake at the end
      part(0, {"Kick Hardtekk", "Off", 1, 0.1f, nullptr, 0.5f, 0.75f});
      beat(0, "x...x...x...x...");
      part(1, {"Clap Big", "Off", 1, 0.1f, "Transient Shaper", 0.85f, 0.5f, 0.5f, 0.5f, 0, true});
      beat(1, "....x.......x...");
      part(2, {"Hat Open Metal", "Off", 1, 0.1f, nullptr, 0.5f, 0.3f});
      beat(2, "..x...x...x...x.");
      part(3, {"Sub Sine Bass", "Off", 1, 0.1f, "Octaver", 0.3f, 0.65f, 0.6f});
      const int b[16] = {33, -1, 33, -1, 33, -1, 33, 45, 36, -1, 36, -1, 31, -1, 31, 43};
      line(3, b, 0.45f);
      PartSpec wd{"Wavetable Digital", "Phaser Filter", 0.55f, 0.6f, "Wavefolder", 0.25f, 0.4f, 0.4f, 0.5f, 0.3f, true, 2};
      part(4, wd);
      chord(4, 0, 69, 72, 76, -1, 3.5f);
      chord(4, 8, 67, 71, 74, -1, 3.5f);
      PartSpec wf{"Wavetable Formant", "Formant", 0.4f, 0.6f, "Auto-Wah", 0.6f, 0.4f, 0.6f, 0.5f, -0.3f, true};
      part(5, wf);
      const int m[16] = {81, -1, -1, 79, -1, 76, -1, -1, 74, -1, 76, -1, 79, -1, 76, -1};
      line(5, m, 0.6f);
      part(6, {"Vinyl Crackle", "Off", 1, 0.1f, nullptr, 0.5f, 0.35f, 0.6f});
      pe_set_step(g_e, 6, 0, 1, 60, -1, -1, -1, 0.8f, 16.0f);
      part(7, {"Snare Analog", "Off", 1, 0.1f, "Reverse", 0.4f, 0.5f, 0.5f, 0.5f, 0.2f});
      beat(7, "...............x");
      mfx("Vinyl Brake", 0.6f, 0.0f);
      break;
    }
  }
}

}  // namespace

int main(int argc, char** argv) {
  const std::string dir = argc > 1 ? argv[1] :
#ifdef PE_OUT_DIR
                                   PE_OUT_DIR;
#else
                                   "out";
#endif
  g_e = pe_create(kSr);
  const int bar = static_cast<int>(std::lround(4.0 * 60.0 / kBpm * kSr));
  const int secLen = 2 * bar;
  std::vector<float> out(static_cast<size_t>(8 * secLen) * 2);
  int pos = 0;
  auto render = [&](int frames) {
    for (int d = 0; d < frames; d += 128) {
      const int n = std::min(128, frames - d);
      pe_render(g_e, nullptr, out.data() + 2 * static_cast<size_t>(pos), n);
      pos += n;
    }
  };
  for (int k = 0; k < 8; ++k) {
    section(k);
    if (k == 0) pe_play(g_e);
    switch (k) {
      case 0: pad(true); render(secLen); pad(false); break;  // dotted delay throughout
      case 1: render(bar); pad(true); render(bar); pad(false); break;   // slicer in bar 2
      case 2: pad(true); render(secLen); pad(false); break;             // plate
      case 3: render(secLen - bar / 2); pad(true); render(bar / 2); pad(false); break;  // tape stop at the end
      case 4: pad(true); render(secLen); pad(false); break;             // spring
      case 5: render(bar); pad(true); render(bar); pad(false); break;   // bit rush rising in bar 2
      case 6: pad(true); render(bar); pad(false); render(bar); break;   // cloud, then its tail
      default: render(secLen - bar / 2); pad(true); render(bar / 2); pad(false); break;  // vinyl brake
    }
  }
  pe_destroy(g_e);

  // ---- analysis
  float peak = 0.0f, maxStep = 0.0f;
  long clipped = 0;
  int stepAt = 0;
  for (size_t i = 0; i < out.size(); ++i) {
    peak = std::max(peak, std::fabs(out[i]));
    if (std::fabs(out[i]) >= 0.999f) ++clipped;
    if (i >= 2) {
      const float d = std::fabs(out[i] - out[i - 2]);
      if (d > maxStep) {
        maxStep = d;
        stepAt = static_cast<int>(i / 2);
      }
    }
  }
  bool finite = true;
  for (float v : out) finite = finite && std::isfinite(v);
  std::printf("showcase: %.1f s, peak %.3f (%.2f dBFS), %ld samples >= -0.01 dBFS, largest sample step %.3f at %.2f s, finite %d\n",
              out.size() / 2.0 / kSr, peak, 20 * std::log10(peak + 1e-9), clipped, maxStep, stepAt / double(kSr), finite);
  // click detector: high-passed (2nd difference) spikes far above their local level
  int clicks = 0;
  for (size_t f = 2; f + 1 < out.size() / 2; ++f) {
    const float d2 = std::fabs(out[2 * f] - 2 * out[2 * (f - 1)] + out[2 * (f - 2)]);
    if (d2 > 0.5f) ++clicks;
  }
  std::printf("2nd-difference spikes > 0.5: %d\n", clicks);
  for (int k = 0; k < 8; ++k) {
    double sum = 0.0;
    float pk = 0.0f;
    for (int i = k * secLen; i < (k + 1) * secLen; ++i) {
      sum += 0.5 * (out[2 * i] * out[2 * i] + out[2 * i + 1] * out[2 * i + 1]);
      pk = std::max(pk, std::max(std::fabs(out[2 * i]), std::fabs(out[2 * i + 1])));
    }
    std::printf("  section %d %-14s rms %6.1f dBFS  peak %6.1f dBFS\n", k + 1, kNames[k], 10 * std::log10(sum / secLen + 1e-12),
                20 * std::log10(pk + 1e-9));
  }
  const std::string path = dir + "/showcase_v2_1.wav";
  writeWav16(path.c_str(), out, 2, kSr);
  std::printf("wrote %s\n", path.c_str());
  return (finite && peak <= 1.0f) ? 0 : 1;
}
