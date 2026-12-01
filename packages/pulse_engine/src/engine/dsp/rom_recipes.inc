// rom_recipes.inc — "Pulse ROM" recipe table (v3). Included by dsp_rom.cpp
// inside pe::dsp::rom_detail. Every wave is rendered from Pulsebox's own
// oscillator models (dsp_osc*.cpp) plus the post chain in dsp_rom.cpp; no
// recorded or third-party audio. APPEND ONLY: the ROM index is persisted
// (PE_P_OSC_WAVE of "Drum ROM" / "ROM *"), so never reorder, rename or remove;
// new drum waves go to the END of the drum block only if the drum count is
// allowed to change (it shifts the tonal indices) - prefer appending tonal
// waves, and bump kRomVersion whenever a recipe's sound changes.

// Drum variation presets (applied on top of a family).
struct Var {
  const char* suffix;
  float pitch, decay, drive, lp, hp, room, edit, vel;
  int bits;
};
constexpr Var kVar[] = {
    {"", 0.f, 1.f, 0.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0},              // 0 natural
    {"Short", 0.f, 0.45f, 0.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0},       // 1
    {"Long", 0.f, 1.7f, 0.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0},         // 2
    {"Low", -3.f, 1.1f, 0.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0},         // 3
    {"High", 3.f, 0.85f, 0.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0},        // 4
    {"Dirty", 0.f, 1.f, 0.55f, 0.f, 0.f, 0.f, 0.f, 1.f, 0},       // 5
    {"Room", 0.f, 1.f, 0.f, 0.f, 0.f, 0.35f, 0.f, 1.f, 0},        // 6
    {"Crush", 0.f, 1.f, 0.1f, 9000.f, 0.f, 0.f, 0.f, 1.f, 8},     // 7
    {"Dark", -1.f, 1.f, 0.f, 3200.f, 0.f, 0.f, -0.15f, 1.f, 0},   // 8
    {"Bright", 1.f, 0.9f, 0.f, 0.f, 220.f, 0.f, 0.3f, 1.f, 0},    // 9
    {"Soft", 0.f, 1.f, 0.f, 0.f, 0.f, 0.f, -0.2f, 0.6f, 0},       // 10
    {"Hard", 0.f, 0.9f, 0.3f, 0.f, 0.f, 0.f, 0.2f, 1.f, 0},       // 11
};

// A drum family: source model, ROM category, display stem, max length (s),
// variation list (-1 terminates).
struct Family {
  const char* src;
  int cat;
  const char* stem;
  float len;
  int vars[6];
};
constexpr Family kFamilies[] = {
    // kicks (10 x 4 = 40)
    {"Kick Deep", ROM_KICK, "Kick Deep", 0.7f, {0, 1, 6, 7, -1}},
    {"Kick Punch", ROM_KICK, "Kick Punch", 0.6f, {0, 3, 5, 9, -1}},
    {"Kick Boom", ROM_KICK, "Kick Boom", 1.2f, {0, 1, 4, 8, -1}},
    {"Kick Hard", ROM_KICK, "Kick Hard", 0.5f, {0, 2, 7, 3, -1}},
    {"Kick Lo-Fi", ROM_KICK, "Kick Lo-Fi", 0.6f, {0, 6, 4, 10, -1}},
    {"Kick Distorted", ROM_KICK, "Kick Driven", 0.7f, {0, 1, 3, 8, -1}},
    {"Kick Sub Long", ROM_KICK, "Kick Sub", 1.4f, {0, 1, 4, 5, -1}},
    {"Kick Acoustic", ROM_KICK, "Kick Wood", 0.7f, {0, 6, 9, 10, -1}},
    {"Kick Gabber", ROM_KICK, "Kick Gabba", 0.7f, {0, 1, 4, 6, -1}},
    {"Kick Hardtekk", ROM_KICK, "Kick Tekk", 0.6f, {0, 3, 2, 7, -1}},
    // snares (7 x 5 = 35)
    {"Snare Analog", ROM_SNARE, "Snare Analog", 0.5f, {0, 1, 6, 4, 7, -1}},
    {"Snare Tight", ROM_SNARE, "Snare Tight", 0.4f, {0, 3, 5, 9, 6, -1}},
    {"Snare Fat", ROM_SNARE, "Snare Fat", 0.6f, {0, 1, 6, 8, 11, -1}},
    {"Snare Brush", ROM_SNARE, "Snare Brush", 0.6f, {0, 1, 2, 10, 6, -1}},
    {"Snare Electro", ROM_SNARE, "Snare Electro", 0.5f, {0, 3, 4, 5, 7, -1}},
    {"Snare Rimshot", ROM_SNARE, "Snare Crack", 0.45f, {0, 6, 3, 9, 1, -1}},
    {"Snare Noise Long", ROM_SNARE, "Snare Hiss", 0.9f, {0, 1, 8, 4, 7, -1}},
    // rims (4)
    {"Rim", ROM_RIM, "Rim", 0.25f, {0, 4, 3, 6, -1}},
    // claps (4 + 2)
    {"Clap Classic", ROM_CLAP, "Clap", 0.6f, {0, 6, 4, 7, -1}},
    {"Clap Big", ROM_CLAP, "Clap Big", 0.9f, {0, 2, -1}},
    // hats (25)
    {"Hat Closed Metal", ROM_HAT, "Hat Closed", 0.3f, {0, 1, 4, 7, -1}},
    {"Hat Closed Noise", ROM_HAT, "Hat Closed Hiss", 0.3f, {0, 1, 8, -1}},
    {"Hat Closed Tick", ROM_HAT, "Hat Tick", 0.2f, {0, 9, 7, -1}},
    {"Hat Open Metal", ROM_HAT, "Hat Open", 0.9f, {0, 1, 2, 8, -1}},
    {"Hat Open Noise", ROM_HAT, "Hat Open Hiss", 0.9f, {0, 1, 6, -1}},
    {"Hat Pedal", ROM_HAT, "Hat Pedal", 0.3f, {0, 4, -1}},
    {"Hat Metallic A", ROM_HAT, "Hat Metal A", 0.35f, {0, 3, 7, -1}},
    {"Hat Metallic B", ROM_HAT, "Hat Metal B", 0.8f, {0, 1, 8, -1}},
    // rides (5)
    {"Ride", ROM_RIDE, "Ride", 1.5f, {0, 2, 8, 4, 7, -1}},
    // crashes (4)
    {"Crash", ROM_CRASH, "Crash", 2.0f, {0, 2, 8, 7, -1}},
    // toms (7)
    {"Tom Lo", ROM_TOM, "Tom Low", 0.8f, {0, 6, -1}},
    {"Tom Mid", ROM_TOM, "Tom Mid", 0.7f, {0, -1}},
    {"Tom Hi", ROM_TOM, "Tom High", 0.6f, {0, 6, -1}},
    {"Tom Electronic", ROM_TOM, "Tom Synth", 0.8f, {0, 3, -1}},
    // percussion (12 x 4 = 48)
    {"Cowbell", ROM_PERC, "Cowbell", 0.6f, {0, 3, 7, 8, -1}},
    {"Clave", ROM_PERC, "Clave", 0.3f, {0, 3, 4, 6, -1}},
    {"Shaker", ROM_PERC, "Shaker", 0.3f, {0, 1, 2, 4, -1}},
    {"Conga", ROM_PERC, "Conga", 0.5f, {0, 3, 4, 6, -1}},
    {"Bongo", ROM_PERC, "Bongo", 0.4f, {0, 3, 4, 10, -1}},
    {"Tambourine", ROM_PERC, "Tambourine", 0.6f, {0, 1, 2, 6, -1}},
    {"Triangle Ding", ROM_PERC, "Triangle", 1.6f, {0, 1, 4, 3, -1}},
    {"Agogo", ROM_PERC, "Agogo", 0.6f, {0, 3, 4, 6, -1}},
    {"Perc Metal", ROM_PERC, "Metal Hit", 0.8f, {0, 3, 4, 6, -1}},
    {"Perc Wood", ROM_PERC, "Wood Block", 0.3f, {0, 3, 4, 6, -1}},
    {"Timbale", ROM_PERC, "Timbale", 0.7f, {0, 3, 4, 6, -1}},
    {"Noise Burst", ROM_PERC, "Noise Hit", 0.4f, {0, 1, 8, 9, -1}},
    // synth percussion (5)
    {"Zap", ROM_SYNTH_PERC, "Zap", 0.4f, {0, 3, 7, -1}},
    {"Laser Drop", ROM_SYNTH_PERC, "Laser", 0.6f, {0, 4, -1}},
};

// Layered drums: two models summed (b at level/pitch offset).
struct Layer {
  const char* name;
  int cat;
  const char* a;
  const char* b;
  float levelB, pitchB, len, room;
};
constexpr Layer kLayers[] = {
    {"Kick Sub Click", ROM_KICK, "Kick Sub Long", "Hat Closed Tick", 0.35f, -4.f, 1.0f, 0.f},
    {"Snare Clap Stack", ROM_SNARE, "Snare Analog", "Clap Classic", 0.7f, 0.f, 0.6f, 0.f},
    {"Snare Rim Stack", ROM_SNARE, "Snare Tight", "Rim", 0.6f, 0.f, 0.4f, 0.f},
    {"Snare Fat Burst", ROM_SNARE, "Snare Fat", "Noise Burst", 0.5f, -2.f, 0.6f, 0.15f},
    {"Snare Electro Clap", ROM_SNARE, "Snare Electro", "Clap Big", 0.6f, 0.f, 0.8f, 0.f},
    {"Snare Crack Hat", ROM_SNARE, "Snare Rimshot", "Hat Closed Noise", 0.4f, 0.f, 0.5f, 0.f},
    {"Rim Click Short", ROM_RIM, "Snare Rimshot", "Rim", 0.8f, 2.f, 0.2f, 0.f},
    {"Rim Clave", ROM_RIM, "Rim", "Clave", 0.6f, -5.f, 0.3f, 0.f},
    {"Clap Snap", ROM_CLAP, "Clap Classic", "Rim", 0.5f, 3.f, 0.5f, 0.f},
    {"Hat Shaker Stack", ROM_HAT, "Hat Closed Noise", "Shaker", 0.7f, 0.f, 0.3f, 0.f},
    {"Ride Bell", ROM_RIDE, "Ride", "Perc Metal", 0.45f, 5.f, 1.5f, 0.f},
    {"Conga Bongo", ROM_PERC, "Conga", "Bongo", 0.7f, 0.f, 0.5f, 0.f},
    {"Cowbell Clave", ROM_PERC, "Cowbell", "Clave", 0.6f, 0.f, 0.6f, 0.f},
    {"Tambourine Shake", ROM_PERC, "Tambourine", "Shaker", 0.6f, 2.f, 0.6f, 0.f},
    {"Wood Rim", ROM_PERC, "Perc Wood", "Rim", 0.5f, -2.f, 0.3f, 0.f},
    {"Timbale Bell", ROM_PERC, "Timbale", "Cowbell", 0.4f, 3.f, 0.7f, 0.f},
    {"Agogo Ding", ROM_PERC, "Agogo", "Triangle Ding", 0.5f, 0.f, 1.2f, 0.f},
};

// Tonal / special recipes (synth path: note, WAVE, EDIT 1/2, amp + filter env).
enum : int { T_LOOP = 1, T_ENV = 2, T_SWEEP = 4, T_CHORD = 8, T_STRUM = 16, T_DRUM = 32, T_REVERSE = 64, T_SCRATCH = 128 };
struct Tonal {
  const char* name;
  int cat;
  const char* src;
  int note;
  float edit, edit2;
  int wave;
  float attack;  // s
  float len;     // s (one-shots: render length; loops: sustain length before the loop search)
  float decay;   // T_ENV: amp T60 (s)
  float lp;      // static LP (0 = off)
  float fenv;    // filter envelope: start cutoff multiplier (LP opens from lp*fenv... see render)
  float room;
  int flags;
  int iv[6];     // chord intervals (T_CHORD), terminated by -99
};
constexpr int X = -99;
constexpr Tonal kTonal[] = {
    // ---- synth percussion built from tonal models (category SYNTH_PERC, drums block)
    {"Blip FM", ROM_SYNTH_PERC, "FM 2-Op", 72, 0.7f, 0.5f, 0, 0.0f, 0.4f, 0.18f, 0.f, 0.f, 0.f, T_ENV | T_DRUM, {X}},
    {"Blip Sync", ROM_SYNTH_PERC, "Sync Saw", 64, 0.6f, 0.5f, 0, 0.0f, 0.35f, 0.15f, 0.f, 0.f, 0.f, T_ENV | T_DRUM, {X}},
    {"Blip Bell", ROM_SYNTH_PERC, "Pluck Bell", 76, 0.5f, 0.5f, 0, 0.0f, 0.6f, 0.4f, 0.f, 0.f, 0.f, T_ENV | T_DRUM, {X}},
    {"Blip Noise Tone", ROM_SYNTH_PERC, "Noise Tuned", 69, 0.7f, 0.5f, 0, 0.0f, 0.4f, 0.2f, 0.f, 0.f, 0.f, T_ENV | T_DRUM, {X}},
    // ---- reverse / scratch (drums block)
    {"Reverse Kick", ROM_REVERSE, "Kick Boom", 60, 0.5f, 0.5f, 0, 0.0f, 1.0f, 0.f, 0.f, 0.f, 0.35f, T_DRUM | T_REVERSE, {X}},
    {"Reverse Snare", ROM_REVERSE, "Snare Fat", 60, 0.5f, 0.5f, 0, 0.0f, 0.8f, 0.f, 0.f, 0.f, 0.45f, T_DRUM | T_REVERSE, {X}},
    {"Reverse Crash", ROM_REVERSE, "Crash", 60, 0.5f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, T_DRUM | T_REVERSE, {X}},
    {"Reverse Clap", ROM_REVERSE, "Clap Big", 60, 0.5f, 0.5f, 0, 0.0f, 0.9f, 0.f, 0.f, 0.f, 0.5f, T_DRUM | T_REVERSE, {X}},
    {"Scratch Vox", ROM_SCRATCH, "Formant Vox", 57, 0.3f, 0.5f, 0, 0.01f, 0.8f, 0.f, 0.f, 0.f, 0.f, T_DRUM | T_SCRATCH, {X}},
    {"Scratch Stab", ROM_SCRATCH, "Chord Saw", 57, 0.5f, 0.3f, 1, 0.005f, 0.8f, 0.f, 6000.f, 0.f, 0.f, T_DRUM | T_SCRATCH, {X}},
    {"Scratch Noise", ROM_SCRATCH, "Noise Tuned", 50, 0.5f, 0.5f, 0, 0.005f, 0.8f, 0.f, 0.f, 0.f, 0.f, T_DRUM | T_SCRATCH, {X}},
    // ================= tonal block (indices after all drums)
    {"Grand Piano", ROM_TONAL, "Piano", 60, 0.5f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Bright Piano", ROM_TONAL, "Piano", 60, 0.85f, 0.5f, 0, 0.0f, 1.6f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"E-Piano Soft", ROM_TONAL, "E-Piano FM", 60, 0.3f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"E-Piano Bell", ROM_TONAL, "E-Piano FM", 60, 0.8f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Organ Full", ROM_TONAL, "Organ Drawbar", 60, 0.2f, 0.5f, 0, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Organ Jazz", ROM_TONAL, "Organ Drawbar", 60, 0.5f, 0.5f, 0, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Organ Click", ROM_TONAL, "Organ Drawbar", 60, 0.85f, 0.5f, 0, 0.002f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Organ Pipe", ROM_TONAL, "Organ", 60, 0.2f, 0.5f, 0, 0.03f, 0.7f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Mallet Wood", ROM_TONAL, "Modal Mallet", 60, 0.3f, 0.5f, 0, 0.0f, 1.2f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Mallet Glass", ROM_TONAL, "Modal Mallet", 72, 0.8f, 0.5f, 0, 0.0f, 1.4f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Bell FM", ROM_TONAL, "FM Bell", 72, 0.5f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Pluck Nylon", ROM_TONAL, "Pluck", 60, 0.4f, 0.5f, 0, 0.0f, 1.4f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Pluck Steel", ROM_TONAL, "Pluck", 60, 0.85f, 0.5f, 0, 0.0f, 1.4f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"String Pluck", ROM_TONAL, "String", 60, 0.5f, 0.5f, 0, 0.0f, 1.4f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Pluck Bell", ROM_TONAL, "Pluck Bell", 72, 0.5f, 0.5f, 0, 0.0f, 1.4f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Vox Ah", ROM_TONAL, "Formant Vox", 57, 0.1f, 0.5f, 0, 0.05f, 0.7f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Vox Oh", ROM_TONAL, "Formant Vox", 57, 0.6f, 0.5f, 0, 0.05f, 0.7f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Vox Ee", ROM_TONAL, "Formant Vox", 57, 0.9f, 0.5f, 0, 0.05f, 0.7f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Choir Ah", ROM_TONAL, "Vowel", 57, 0.05f, 0.5f, 0, 0.12f, 0.8f, 0.f, 4500.f, 0.f, 0.f, T_LOOP, {X}},
    {"Strings Ensemble", ROM_TONAL, "Unison", 60, 0.35f, 0.0f, 3, 0.12f, 0.8f, 0.f, 6000.f, 0.f, 0.f, T_LOOP, {X}},
    {"Strings Dark", ROM_TONAL, "Unison", 48, 0.3f, 0.0f, 2, 0.2f, 0.8f, 0.f, 2500.f, 0.f, 0.f, T_LOOP, {X}},
    {"Brass Section", ROM_TONAL, "Analog Shape", 60, 0.1f, 0.53f, 0, 0.03f, 0.7f, 0.f, 3500.f, 0.25f, 0.f, T_LOOP, {X}},
    {"Brass Soft", ROM_TONAL, "Analog Shape", 60, 0.0f, 0.5f, 0, 0.06f, 0.7f, 0.f, 1800.f, 0.5f, 0.f, T_LOOP, {X}},
    {"Flute Soft", ROM_TONAL, "Analog Shape", 72, 0.1f, 0.5f, 2, 0.06f, 0.7f, 0.f, 5000.f, 0.f, 0.f, T_LOOP, {X}},
    {"Reed", ROM_TONAL, "Analog Shape", 60, 0.55f, 0.5f, 1, 0.02f, 0.7f, 0.f, 3000.f, 0.f, 0.f, T_LOOP, {X}},
    {"Clarinet", ROM_TONAL, "Analog Shape", 60, 0.0f, 0.5f, 1, 0.03f, 0.7f, 0.f, 2200.f, 0.f, 0.f, T_LOOP, {X}},
    {"Sub Bass", ROM_TONAL, "Sub Sine Bass", 36, 0.5f, 0.5f, 0, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Acid Bass", ROM_TONAL, "Acid Saw", 36, 0.6f, 0.5f, 0, 0.002f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Reese Bass", ROM_TONAL, "Reese", 36, 0.5f, 0.5f, 0, 0.005f, 0.9f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Saw Bass", ROM_TONAL, "Saw", 36, 0.0f, 0.5f, 0, 0.003f, 0.6f, 0.f, 1200.f, 0.f, 0.f, T_LOOP, {X}},
    {"Pulse Bass", ROM_TONAL, "Pulse", 36, 0.3f, 0.5f, 0, 0.003f, 0.6f, 0.f, 1500.f, 0.f, 0.f, T_LOOP, {X}},
    {"FM Bass", ROM_TONAL, "FM 2-Op", 36, 0.5f, 0.5f, 0, 0.003f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Pick Bass", ROM_TONAL, "Pluck", 36, 0.6f, 0.5f, 0, 0.0f, 1.4f, 0.f, 0.f, 0.f, 0.f, 0, {X}},
    {"Hoover", ROM_TONAL, "Hoover", 48, 0.5f, 0.5f, 0, 0.01f, 0.9f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Hard Lead", ROM_TONAL, "Hard Lead", 60, 0.5f, 0.5f, 0, 0.005f, 0.7f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Supersaw Lead", ROM_TONAL, "Supersaw", 60, 0.6f, 0.5f, 0, 0.005f, 0.8f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Sync Lead", ROM_TONAL, "Sync Duo", 60, 0.2f, 0.4f, 0, 0.005f, 0.7f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Chip Square", ROM_TONAL, "Chip Pulse", 60, 0.5f, 0.5f, 0, 0.0f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Chip Triangle", ROM_TONAL, "Chip Triangle", 60, 0.5f, 0.5f, 0, 0.0f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Wave Basic", ROM_TONAL, "Wavetable Basic", 60, 0.5f, 0.5f, 0, 0.003f, 0.5f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Wave Formant", ROM_TONAL, "Wavetable Formant", 60, 0.5f, 0.5f, 0, 0.003f, 0.5f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Wave Digital", ROM_TONAL, "Wavetable Digital", 60, 0.5f, 0.5f, 0, 0.003f, 0.5f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Wave Glass", ROM_TONAL, "Wavetable Glass", 60, 0.5f, 0.5f, 0, 0.003f, 0.5f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Granular Pad", ROM_TONAL, "Granular Pad", 60, 0.5f, 0.5f, 0, 0.2f, 1.0f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Glass Pad", ROM_TONAL, "Wavetable Glass", 60, 0.8f, 0.5f, 0, 0.25f, 0.9f, 0.f, 7000.f, 0.f, 0.2f, T_LOOP, {X}},
    {"Warm Pad", ROM_TONAL, "Unison", 60, 0.3f, 0.0f, 11, 0.3f, 0.9f, 0.f, 3000.f, 0.f, 0.f, T_LOOP, {X}},
    {"Additive Organ", ROM_TONAL, "Additive 3", 60, 0.22f, 0.3f, 3, 0.01f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Additive Bell", ROM_TONAL, "Additive 3", 72, 0.36f, 0.53f, 3, 0.0f, 1.6f, 1.5f, 0.f, 0.f, 0.f, T_ENV, {X}},
    {"Phase Mod Keys", ROM_TONAL, "Phase Mod", 60, 0.4f, 0.13f, 3, 0.0f, 1.3f, 1.2f, 0.f, 0.f, 0.f, T_ENV, {X}},
    {"Cross Metal", ROM_TONAL, "Cross Mod", 60, 0.5f, 0.62f, 18, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Ring Bell", ROM_TONAL, "Ring Duo", 72, 0.9f, 0.867f, 18, 0.0f, 1.5f, 1.4f, 0.f, 0.f, 0.f, T_ENV, {X}},
    {"Comb Pluck", ROM_TONAL, "Comb Osc", 60, 0.95f, 0.0f, 4, 0.0f, 1.0f, 0.9f, 0.f, 0.f, 0.f, T_ENV, {X}},
    {"Formant Synth", ROM_TONAL, "Formant Duo", 60, 0.5f, 0.5f, 0, 0.01f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Fold Lead", ROM_TONAL, "Shaper", 60, 0.5f, 0.5f, 0, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_LOOP, {X}},
    {"Motion Sweep", ROM_TONAL, "Wavetable Digital", 60, 0.0f, 0.5f, 0, 0.005f, 1.5f, 0.f, 0.f, 0.f, 0.f, T_SWEEP, {X}},
    {"Motion Formant", ROM_TONAL, "Wavetable Formant", 57, 0.0f, 0.5f, 0, 0.02f, 1.5f, 0.f, 0.f, 0.f, 0.f, T_SWEEP, {X}},
    {"Hit Orchestral", ROM_TONAL, "Chord Saw", 60, 0.5f, 0.4f, 0, 0.0f, 0.9f, 0.7f, 5000.f, 0.3f, 0.25f, T_ENV, {X}},
    {"Hit Rave Stab", ROM_TONAL, "Chord Saw", 60, 0.5f, 0.6f, 3, 0.0f, 0.6f, 0.45f, 6000.f, 0.15f, 0.f, T_ENV, {X}},
    {"Hit Brass Stab", ROM_TONAL, "Chord Saw", 60, 0.33f, 0.5f, 4, 0.0f, 0.7f, 0.55f, 4000.f, 0.3f, 0.f, T_ENV, {X}},
    {"Hit Dub Chord", ROM_TONAL, "Chord Soft", 60, 0.5f, 0.3f, 3, 0.0f, 1.0f, 0.8f, 2500.f, 0.f, 0.5f, T_ENV, {X}},
    // ---- chord sets (category CHORD)
    {"Chord Piano Maj", ROM_CHORD, "Piano", 60, 0.5f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, T_CHORD, {0, 4, 7, 12, X}},
    {"Chord Piano Min", ROM_CHORD, "Piano", 60, 0.5f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, T_CHORD, {0, 3, 7, 12, X}},
    {"Chord EP Maj7", ROM_CHORD, "E-Piano FM", 60, 0.4f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, T_CHORD, {0, 4, 7, 11, X}},
    {"Chord EP Min7", ROM_CHORD, "E-Piano FM", 60, 0.4f, 0.5f, 0, 0.0f, 1.8f, 0.f, 0.f, 0.f, 0.f, T_CHORD, {0, 3, 7, 10, X}},
    {"Chord Organ Maj", ROM_CHORD, "Organ Drawbar", 60, 0.3f, 0.5f, 0, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_CHORD | T_LOOP, {0, 4, 7, X}},
    {"Chord Organ Sus4", ROM_CHORD, "Organ Drawbar", 60, 0.3f, 0.5f, 0, 0.005f, 0.6f, 0.f, 0.f, 0.f, 0.f, T_CHORD | T_LOOP, {0, 5, 7, X}},
    {"Chord Strings Min", ROM_CHORD, "Unison", 60, 0.3f, 0.0f, 1, 0.15f, 0.8f, 0.f, 4000.f, 0.f, 0.f, T_CHORD | T_LOOP, {0, 3, 7, X}},
    {"Chord Strings Maj7", ROM_CHORD, "Unison", 60, 0.3f, 0.0f, 1, 0.15f, 0.8f, 0.f, 4000.f, 0.f, 0.f, T_CHORD | T_LOOP, {0, 4, 7, 11, X}},
    {"Chord Guitar Maj", ROM_CHORD, "Pluck", 48, 0.7f, 0.5f, 0, 0.0f, 1.6f, 0.f, 0.f, 0.f, 0.f, T_CHORD | T_STRUM, {0, 7, 12, 16, 19, 24}},
    {"Chord Guitar Min", ROM_CHORD, "Pluck", 48, 0.7f, 0.5f, 0, 0.0f, 1.6f, 0.f, 0.f, 0.f, 0.f, T_CHORD | T_STRUM, {0, 7, 12, 15, 19, 24}},
    {"Chord Pad Min9", ROM_CHORD, "Granular Pad", 60, 0.5f, 0.5f, 0, 0.2f, 1.0f, 0.f, 0.f, 0.f, 0.f, T_CHORD | T_LOOP, {0, 3, 7, 10, 14, X}},
};
