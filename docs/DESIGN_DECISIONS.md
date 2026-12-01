# Pulsebox design decisions (engine ABI v3 / project schema v3)

Status: implemented. Audience: contributors working on the engine, DSP, Dart, UI, MCP or web layers.

This document records **why** Pulsebox v3 works the way it does. v3 extended the v2 groovebox with the
feature set of classic hardware grooveboxes (8-bar patterns, accent tracks, roll, choke pairs, a
ribbon arpeggiator, song mode, FX slots with chaining, a tube-style master stage, a built-in ROM, ...),
implemented from first principles under **original names and original sounds** (see §7). Pulsebox stays a
superset: nothing that existed in v2 was removed.

Section numbers are stable: code comments refer to them (e.g. `pulse_engine.h` → §3, `migration_v2.dart` → §4).
The normative contract is always the header (`packages/pulse_engine/src/include/pulse_engine.h`); the
"v3 decisions" table at the end explains the choices made while landing it.

## 1. Conventions

* Rule for all tables (oscillators, filters, mod types, FX, ROM): **append only**; never reorder, rename or
  remove entries — indices are stored in project files.
* Knob values of the reference workflow (0…127, ±63) map to Pulsebox normalized units (0..1, −1..1).
* ⚠ marks a design assumption (behaviour chosen by us where no single "correct" answer exists).
* Layers: **E** engine core (C ABI, sequencer, part), **DSP** (`src/engine/dsp/*`), **D** Dart logic and models,
  **U** UI, **M** MCP server (TypeScript), **W** web worklet/bridge. Effort: S ≤ 1 day, M 2–5 days, L > 1 week.

---

## 2. Feature design: status before v3 → design

Legend: ✅ existed in v2, 🟡 partial in v2, ❌ missing in v2. Layers and effort: see §1.

### 2.1 Structure and sequencer

| # | Feature | v2 status | Design | Layer | Effort |
|---|---|---|---|---|---|
| S1 | 16 parts, 9 drum + 5 synth | 🟡 16 generic parts | Keep 16 generic sound parts. Add a **part kind** (generic/drum/synth) used for UI, transpose, master tune, MIDI and accent defaults. Ship a "classic layout" init kit: parts 1–9 drum (two choke pairs among them), 10–14 synth (mono), 15–16 bonus (audio in, extra synth) | E D U | S |
| S2 | Drum accent and synth accent parts | ❌ (per-step velocity only) | Two **virtual accent parts** (indices 16, 17) via the existing `pe_set_step` and `pe_set_motion(…, PE_P_LEVEL…)`. Part param `ACCENT_GROUP` (0 off = ACCENT SW off, 1 drum, 2 synth). Gain: accented +L·6 dB, non-accented −L·6 dB (L = accent level 0..1, total difference 0…12 dB ⚠ curve not documented). The accent factor is also multiplied into the velocity seen by velocity-sensitive models | E D U M | M |
| S3 | Exclusive (choke) pairs | ❌ | `PE_P_CHOKE_GROUP` 0…8. A trigger in a group fast-releases (≈3 ms) the other members. Same-sample triggers: the **higher part index wins** (= "B wins") | E | S |
| S4 | 128 steps (8 bars) | ❌ 64 | `PE_MAX_STEPS 128`. Step jump gets a 128-bit mask. Dart lanes 128. Bar selector 1–8 | E D U M W | M |
| S5 | Last step 1…16 per bar | ❌ (`PE_G_LENGTH` = arbitrary step count) | `PE_G_LAST_STEP`: a step plays iff `s < LENGTH && (s % 16) < LAST_STEP`. Storage stays `bar*16+i`, so hidden data survives. Dart sets `LENGTH = bars*16`. Changing beat in the UI resets last step to 16 (12 for triplets) | E D U M | S |
| S6 | Beat 16/32/8T/16T | ✅ | – | | |
| S7 | Gate 0.25…128 steps, legato on overlap | 🟡 gate 0..1, ≥ 1 = tie to next step | Reinterpret `gate` as **steps** (0.02…128). Values ≥ 1 overlap the following step(s): if the next note starts while the gate is open → legato (no osc/EG/mod retrigger). v2 data (0..1 and the `tie` flag) maps 1:1 | E D U M | M |
| S8 | Swing 50–75 % even steps | ✅ (−0.75…0.75 step fraction; classic % → (s−50)/50) | Add `PE_P_SWING_SW` per part (default 1). Swing ignored for triplet beats is a **UI rule** (classic mode), not an engine change | E D U | S |
| S9 | Roll on/off per part, type 2/3/4, manual roll | ❌ (only MFX Roll / IFX Stutter) | `PE_P_ROLL` (motion, trig-hold ⇒ per-step roll), `PE_G_ROLL_TYPE` 2…4. Sub-hits evenly spaced within the (swung) step, same note, same velocity; glide off while rolling. `pe_roll_hold(part,on)` = manual roll (pad held) | E D U M | M |
| S10 | Monophonic synth, glide legato only | ✅ Mono2 legato | Add `PE_P_GLIDE_MODE` 1 = tempo-relative glide (time ∝ step length) ⚠ curve | E | S |
| S11 | Synth tune ±50 cent | ❌ | `PE_P_FINE_TUNE` cents | E D U | S |
| S12 | Transpose ±24 (synth only, live) | ❌ (per-step transpose only) | `PE_G_TRANSPOSE` (performance) applied to kind = synth. Also serves the song note offset (Dart adds both) | E D U | S |
| S13 | Shift Note, Move, Repeat, Random, Copy Sound, Compare | 🟡 shiftSteps ✅, copyPart ✅, transposeStep ✅ | Dart utilities: `shiftNotes(parts, ±24)`, `repeatSteps(n)`, `randomizePositions(parts)` (keeps the multiset of notes), `copySound` (sound only), `compare` (temporarily push the saved pattern; restore on exit) | D U M | M |
| S14 | Mute / **Solo** | 🟡 mute ✅, solo ❌ | Solo in Dart (solo set → effective mute = !soloed; mute state stays stored). Engine unchanged | D U | S |
| S15 | 256 patterns, banks A–D | 🟡 250 | `patternCount 256`, display `A01…D64` | D U M | S |
| S16 | Pattern Set 8×16 + chain play | 🟡 4×16, chains per pattern | 8 groups; hold-mode "chain play" (pad range loop) in Dart, queued with `pe_commit_pending(AT_LOOP_END)` | D U | S |
| S17 | Pause / resume / reset | ❌ (play always from step 0) | `pe_pause`, `pe_resume` (from the current step), `pe_play` = reset+play | E D U W | S |
| S18 | Tempo lock | ❌ | Dart: `settings.tempoLock` (not in the pattern; per song in song mode) | D U | S |
| S19 | Tap tempo | ✅ | – | | |
| S20 | Auto BPM scan (audio in) | ❌ | Engine-side incremental detector on the input: spectral-flux onset envelope at ~172 Hz → autocorrelation + comb-template scoring over 8 s, range 70…180 BPM with octave folding, confidence threshold → failure. API `pe_bpm_scan_*` (§3). Runs identically on native, WASM and headless MCP | E DSP D U M | M |
| S21 | Keyboard mode | ✅ | – | | |
| S22 | Realtime / step recording | ✅ | Record roll and accent: in classic mode, a high pad velocity (≥ 0.9) sets the accent step ⚠ our own convenience | D | S |

### 2.2 Sound engine

| # | Feature | v2 status | Design | Layer | Effort |
|---|---|---|---|---|---|
| O1 | 2 edit params per osc + WAVE sub-select | ❌ (one OSC EDIT) | `PE_P_OSC_WAVE` (int), `PE_P_OSC_EDIT2` (0..1, motion). Introspection API `pe_osc_wave_count/name`, `pe_osc_edit_name/unit`. Existing types ignore WAVE/EDIT2 | E DSP D U M | M |
| O2 | Waveform (morph + osc2 pitch) | 🟡 Saw/Pulse/Tri/Sine/Wavetable | New osc "Shape Duo": WAVE {Saw, Pulse, Tri, Sine}, E1 morph, E2 osc2 ±24 st | DSP | M |
| O3 | Dual OSC (20 combos) | 🟡 Sub Saw | New "Dual Osc": WAVE 20 combos, E1 balance, E2 osc2 pitch | DSP | S |
| O4 | Chord osc (16 chords, voicing) | ❌ (chords only via 4-note poly steps) | New "Chord Osc": 4 band-limited oscillators, E1 = chord (16, quantized), E2 = voicing −3…+3 (inversion/spread) | DSP | M |
| O5 | Unison 3–6 | 🟡 Supersaw (7 fixed) | New "Unison": WAVE {3..6}×{Saw,Squ,Tri,Sin}, E1 detune, E2 osc pitch; random start phases, stereo spread | DSP | S |
| O6 | Ring Mod (20 combos) | 🟡 Ring Mod (1 edit) | New "Ring Duo": WAVE combos, E1 depth, E2 mod pitch | DSP | S |
| O7 | Osc Sync | 🟡 Sync Saw | New "Sync Duo": WAVE slave wave, E1 waveform, E2 sync ratio (minBLEP-corrected) | DSP | S |
| O8 | Cross Mod | ❌ | New "Cross Mod": linear through-zero FM osc2→osc1, E1 depth, E2 pitch | DSP | S |
| O9 | VPM | 🟡 FM 2-Op | New "Phase Mod": WAVE carrier, E1 index, E2 harmonic 0.25…32 (quantized table of ratios) | DSP | S |
| O10 | Waveshape (Type1/2) | 🟡 Wavefold | New "Shaper": WAVE {Fold, Cheby}, E1 depth, E2 osc2 pitch, 2× oversampled | DSP | S |
| O11 | Additive 3 osc | 🟡 Organ | New "Additive 3": E1/E2 harmonic ratios 0.25…32 | DSP | S |
| O12 | Comb osc | 🟡 Comb **filter** exists | New "Comb Osc": WAVE {Saw,Squ,Tri,Sin,Noise}, E1 feedback, E2 comb pitch 0…+4 oct (fractional delay, 4-point interpolation) | DSP | S |
| O13 | Formant (2 formants) | 🟡 Vowel, Formant Vox | New "Formant Duo": E1 spacing, E2 offset | DSP | S |
| O14 | Noise (rate, color) | 🟡 4 noise types | New "Noise Color": E1 S&H rate, E2 LP↔HP tilt | DSP | S |
| O15 | PCM + Comb / PCM + Waveshape | ❌ no built-in tonal ROM | New "ROM + Comb", "ROM + Shaper" over a **synth ROM** (§7.2), WAVE = ROM index | DSP E | M |
| O16 | Audio In + Comb | 🟡 Audio In osc + Comb filter | New "Input + Comb" (E1 feedback, E2 pitch) | DSP | S |
| O17 | Large drum wave set | 🟡 ~50 synthesized drum models | **Drum ROM** (§7.2) + new osc "Drum ROM" (category `DRUM_ROM`, one-shot, pitch = playback rate ±24 st, DECAY = EG time), WAVE = ROM index | DSP E D | L |
| F1 | LPF/HPF/BPF | ✅ (many) | – | | |
| F2 | BPF+ | ❌ (Peak EQ is similar, not equal) | Append filter "BPF Plus": `out = in + k(res)·BP(in)` with resonance-dependent peak, unity DC gain | DSP | S |
| F3 | Drive | 🟡 "LPF Dirty" type only | `PE_P_DRIVE` 0..1 for **every** filter: pre-filter gain 0…+24 dB into an ADAA tanh with level compensation, and feedback-path saturation for ladder/SVF | DSP E | M |
| A1 | Amp EG decay / gate | ✅ `PE_P_AMP_EG` | – | | |
| A2 | Shared decay for amp and filter EG | 🟡 (Pulsebox has A + D) | Superset; no change | | |
| MD1 | Mod TYPE × DEST separate, bipolar depth | 🟡 combined table, unipolar, no OSC EDIT targets | `PE_P_MOD_DEST` (−1 = table default; 0 pitch, 1 amp, 2 pan, 3 edit1, 4 edit2, 5 cutoff), `PE_P_MOD_SYNC` (−1 table default / 0 / 1), depth range −1..1. Append generic mod types "Saw", "Square", "Triangle", "S&H", "Envelope" (dest/sync from params, classic speed mapping: free 0.05…100 Hz, sync 8 bars…1/64) | E D U M | M |
| MD2 | Mod params motion-capable (type, dest, sync) | ❌ | Motion for discrete params, always trig-hold (§3) | E D | S |

### 2.3 Effects, master, I/O

| # | Feature | v2 status | Design | Layer | Effort |
|---|---|---|---|---|---|
| X1 | 3 FX slots per pattern | 🟡 1 MFX (X/Y) + per-part IFX | **3 FX slots** (`PE_FX_SLOTS 3`), each = one `MasterFx` instance (type, P1, P2, on). Slot 0 = legacy MFX (all `PE_G_MFX_*` alias slot 0). The touch pad drives the **selected** slot's P1/P2 | E DSP D U M | L |
| X2 | Per-part FX select + send | 🟡 send on/off to the single MFX | `PE_P_FX_SELECT` 0..2 (motion trig-hold) + existing `PE_P_MFX_SEND` | E D U | S |
| X3 | Chain parallel/1→2/2→3/1→2→3 | ❌ | `PE_G_FX_CHAIN` 0…3; chained slot input = own send bus + upstream output | E | S |
| X4 | FX motion (6 lanes, smooth) | 🟡 MFX motion X/Y/on | `pe_set_fx_motion(slot, step, on, p1, p2)`; old MFX motion = slot 0 | E D | S |
| X5 | 16 FX types | 🟡 | Have: Cho/Flg, Phaser, Decimator (Lo-Fi), LPF/HPF sweep, Reverb, BPM delay, Distortion (IFX only). **Append to MFX table**: "Short Delay" (cross, 1…80 ms), "Mod Delay" (synced + LFO), "Grain Shift" (step-synced grain repeater, balance), "Talk Mod" (formant + offset), "Pitch Shifter" (±24 st, balance; dual-grain crossfade with ≥ 40 ms windows), "Drive" (gain, level), "Ring Mod FX" (freq, balance), "Comp" (sensitivity, attack, stereo-linked), "EQ 2-Band" (low/high shelf ±15 dB) | DSP | M |
| X6 | Tube stage, gain independent of volume | ❌ (DC blocker + limiter only) | DSP `TubeStage` on the **main bus before master level**: 4× oversampled asymmetric triode model (bias → even harmonics), slight level-dependent compression, gentle HF loss, partial make-up so that raising gain gets louder (as on classic hardware), then master level → limiter. `PE_G_TUBE_ON` (default 0 = v2 sound), `PE_G_TUBE_GAIN` | DSP E D U M | M |
| X7 | Out bus L/R vs 3/4 | ❌ stereo only | `PE_P_OUT_BUS` 0 main / 1 aux: aux bypasses FX and tube, pan = 3↔4. `pe_render_multi` (4 ch). Native: 4-ch device if available, else aux mixed into main. Web: second worklet output (optional). Main use: **stem/cue export** | E W D U | M |
| X8 | Audio in thru, level, mic/line | ✅ | – | | |
| X9 | Metronome "On 3/4" | ❌ | `PE_G_METRONOME` value 2 = click on the aux bus | E D | S |
| X10 | Master tune ±50 cent (not drums) | ❌ | `PE_G_MASTER_TUNE` (kind ≠ drum) | E D U | S |

### 2.4 Arpeggiator and ribbon

| # | Feature | v2 status | Design | Layer | Effort |
|---|---|---|---|---|---|
| R1 | Ribbon: touch = play, position = gate (synth) / resolution (drum), retrigger on re-touch | 🟡 gate arp on the touch pad (X rate, Y gate) | Engine **ribbon arp** `pe_ribbon(part, touching, pos, slider, retrig)`. Synth: rate = pattern beat step, gate = 5…100 % from pos. Drum: pos → {1/4, 1/8, 1/8T, 1/16, 1/16T, 1/32} retrigger | E D U | M |
| R2 | Slider: pitch in scale, 2 octaves around the center note | 🟡 touch scale (X note, Y cutoff) | Slider in the same command: index into `PE_G_ARP_SCALE_MASK` (12-bit pitch-class mask) over `PE_G_ARP_SPAN` octaves (2), center = `PE_P_BASE_NOTE` (= part.lastNote) | E D U | S |
| R3 | 31 scales | 🟡 ~20 scales (Dart/TS) | Append the missing ones to `music_theory.dart` and `domain/music.ts` (major/minor blues, combination dim, ragas ×3, spanish 8-tone, gypsy, arabian, egyptian, hawaiian, pelog, miyakobushi, ryukyu, M3/m3/4th/5th/octave intervals). All fit a 12-bit mask | D M | S |
| R4 | ARP CONTROL swap | ❌ | Global setting; UI swaps the two strips | D U | S |
| R5 | Record arp into pattern/song | ❌ (engine arp output not observable) | Output event FIFO `pe_poll_events` (arp notes with step position) → LiveRecorder writes steps; song events record ribbon/slider controls | E D W | M |

### 2.5 Song mode

| # | Feature | v2 status | Design | Layer | Effort |
|---|---|---|---|---|---|
| G1 | 64 songs × 256 positions (pattern + note offset) | 🟡 chainRepeat/chainTo per pattern | `Song` model (§4). **Dart song player**: always keeps the next position in PENDING (pushed right after each commit ⇒ ≥ 1 pattern length of slack) and commits AT_LOOP_END. Note offset → `PE_G_TRANSPOSE` via a timed event at the position start (sample-accurate) | D U | M |
| G2 | Per-song tempo, tempo lock, mute hold, next song | ❌ | Dart (tempo via timed event); mute hold = keep live mutes across positions | D U | S |
| G3 | Event recording (6 types, 20k, overdub per type, erase region) | 🟡 Event Recorder (ms timestamps, Dart timer playback, not song-bound) | Song events stored **per position at tick resolution** (PPQN 96). Playback is **engine-side**: events of the upcoming position are uploaded with the pending pattern (`pe_add_timed_event` to the edit target) and fire sample-accurately. Recording: Dart timestamps from `pe_get_current_tick`. Existing Event Recorder stays as is | E D | L |
| G4 | Insert/delete/clear, FF/RW, pending song select | ❌ | Dart and UI (FF/RW = jump positions; start from a position = commit NOW) | D U | S |
| G5 | Offline song render (export/MCP) | ❌ | Host-driven: render to loop end, push next position, commit NOW, continue. Bit-exact vs live | D M | M |

### 2.6 MIDI and global

| # | Feature | v2 status | Design | Layer | Effort |
|---|---|---|---|---|---|
| I1 | Per-part channels, shared drum channel + note map | 🟡 one global channel | `MidiMap` in settings: channel per part (synth-kind defaults 1–5, drums 10), drum note per part (defaults C2 D2 E2 F2 G2 F#2 A#2 C3 D3) | D U | M |
| I2 | MIDI out of sequence with accent velocity | 🟡 pad notes only | Sequencer note events from `pe_poll_events` (frame-stamped) → Web MIDI with timestamps (latency-compensated) | E D W | M |
| I3 | CC assign per knob, NRPN | ❌ | CC map (default table + MIDI learn); NRPN in/out optional | D U | M |
| I4 | Program change + bank → pattern | ❌ | PC 0…127, LSB 0/1 → A01–B64 / C01–D64 | D | S |
| I5 | Pitch bend ±12 | ❌ | `pe_pitch_bend(part, semitones)` (performance, smoothed) + bend range setting | E D | S |
| I6 | Clock Int/Ext/Auto, Start/Continue/Stop, Song Select | 🟡 clock in/out | Continue/Stop map to `pe_resume`/`pe_pause`; Song Position Pointer; Song Select → song index | D | S |
| I7 | MIDI filter P/C/E/N | ❌ | Settings flags | D U | S |
| I8 | SysEx dump | ❌ | Not replicated: `.pulse` file export/import is the functional equivalent (no vendor SysEx) | – | – |
| I9 | Protect | ❌ | `settings.writeProtect` blocks Write and imports | D U | S |
| I10 | Native MIDI | ❌ (roadmap) | Out of scope here | | |

---

## 3. ABI v3 delta (`pulse_engine.h`)

Principles: v2 numeric values stay valid. All new enums are appended. Defaults of new params reproduce v2 behaviour.
Breaking items are listed in §3.6.

### 3.1 Constants

```c
#define PE_ABI_VERSION 3
#define PE_NUM_PARTS 16            /* sound parts (unchanged)                         */
#define PE_ACCENT_PART_DRUM 16     /* virtual accent parts: pe_set_step(on only),     */
#define PE_ACCENT_PART_SYNTH 17    /*   pe_set_motion(PE_P_LEVEL), pe_set_part_param(PE_P_LEVEL) */
#define PE_NUM_PART_SLOTS 18
#define PE_MAX_STEPS 128           /* 8 bars x 16  (was 64)                           */
#define PE_MAX_BARS 8
#define PE_STEPS_PER_BAR 16
#define PE_FX_SLOTS 3
#define PE_PPQN 96                 /* tick resolution for timed events / readouts     */
#define PE_MAX_TIMED_EVENTS 4096   /* per pattern buffer (active / pending)           */
#define PE_MAX_CHOKE_GROUPS 8
#define PE_ROM_SLOT_BASE 1024      /* built-in ROM uses sample slots 1024..1024+N-1   */
#define PE_MAX_ROM_WAVES 512
```

### 3.2 Tables and categories

```c
typedef enum { /* ... v2 entries 0..6 unchanged ... */
  PE_TABLE_ROM = 7,           /* built-in ROM waves; category = pe_rom_category        */
  PE_TABLE_COUNT = 8
} pe_table;

/* appended osc category */
PE_OSC_CAT_DRUM_ROM = 11      /* one-shot ROM drum; treated like drum categories       */

typedef enum { PE_ROM_CAT_KICK=0, PE_ROM_CAT_SNARE, PE_ROM_CAT_RIM, PE_ROM_CAT_CLAP, PE_ROM_CAT_HAT,
  PE_ROM_CAT_RIDE, PE_ROM_CAT_CRASH, PE_ROM_CAT_TOM, PE_ROM_CAT_PERC, PE_ROM_CAT_SYNTH_PERC,
  PE_ROM_CAT_REVERSE, PE_ROM_CAT_SCRATCH, PE_ROM_CAT_TONAL=16, PE_ROM_CAT_CHORD=17 } pe_rom_category;

/* Osc introspection (static data, any thread) */
PE_API int32_t     pe_osc_wave_count(int32_t osc_type);            /* 0 = no WAVE selector */
PE_API const char* pe_osc_wave_name(int32_t osc_type, int32_t wave);
PE_API const char* pe_osc_edit_name(int32_t osc_type, int32_t which /*1|2*/); /* "" = unused */
typedef enum { PE_UNIT_NORM=0, PE_UNIT_BIPOLAR=1, PE_UNIT_SEMITONES24=2, PE_UNIT_HARMONIC=3,
               PE_UNIT_CHORD=4, PE_UNIT_VOICING=5, PE_UNIT_OCTAVES4=6 } pe_edit_unit;
PE_API int32_t     pe_osc_edit_unit(int32_t osc_type, int32_t which);
PE_API const char* pe_chord_name(int32_t index);                   /* 16 chord forms */
/* FX introspection for slot types (MFX table) */
PE_API const char* pe_fx_param_name(int32_t fx_type, int32_t which /*1|2*/);
PE_API int32_t     pe_fx_param_unit(int32_t fx_type, int32_t which);
```

Drum-ROM waves use `PE_TABLE_ROM` indices as `PE_P_OSC_WAVE`; `pe_osc_wave_count(DrumROM)` returns
`pe_table_count(PE_TABLE_ROM)` restricted to drum categories (the engine keeps a mapping).

### 3.3 Part params (appended; 0…24 unchanged)

```c
  PE_P_OSC_WAVE = 25,      /* int 0..pe_osc_wave_count-1 (0)                                      */
  PE_P_OSC_EDIT2 = 26,     /* 0..1 (0.5)                                   motion                 */
  PE_P_DRIVE = 27,         /* 0..1 filter drive (0)                        motion                 */
  PE_P_MOD_DEST = 28,      /* -1 table default (v2), 0 pitch,1 amp,2 pan,3 edit1,4 edit2,5 cutoff  motion(T) */
  PE_P_MOD_SYNC = 29,      /* -1 table default (v2), 0 free, 1 tempo-sync  motion(T)              */
  PE_P_FINE_TUNE = 30,     /* cents -50..50 (0)                                                   */
  PE_P_ROLL = 31,          /* 0/1 (0)                                      motion(T)              */
  PE_P_SWING_SW = 32,      /* 0/1 (1)                                                             */
  PE_P_ACCENT_GROUP = 33,  /* 0 none (v2), 1 drum accent part, 2 synth accent part                */
  PE_P_FX_SELECT = 34,     /* 0..PE_FX_SLOTS-1 (0 = legacy MFX slot)       motion(T)              */
  PE_P_CHOKE_GROUP = 35,   /* 0 none, 1..8; same-sample triggers: higher part index wins          */
  PE_P_OUT_BUS = 36,       /* 0 main (FX, tube), 1 aux (dry, PAN = aux L/R)                       */
  PE_P_GLIDE_MODE = 37,    /* 0 time (v2: 0..500 ms), 1 tempo-relative                            */
  PE_P_PART_KIND = 38,     /* 0 generic (v2), 1 drum, 2 synth: transpose/master tune/bend skip drums */
  PE_P_BASE_NOTE = 39,     /* MIDI 0..127 (60): ribbon/slider center note                         */
  PE_P_COUNT = 40
```

Changed ranges: `PE_P_MOD_DEPTH` −1..1 (v2 0..1 still valid). `PE_P_MOD_TYPE`, `PE_P_FILTER_TYPE`, `PE_P_AMP_EG`,
`PE_P_MFX_SEND`, `PE_P_IFX_ON`, and the new (T) params are **motion-capable with forced trigger-hold** (classic
groovebox behaviour): the engine latches them at step start regardless of `PE_P_MOTION_SEQ`. Motion on accent parts 16/17
(LEVEL) is always trigger-hold.

### 3.4 Global params (appended; 0…19 unchanged)

```c
  /* pattern-scoped */
  PE_G_LAST_STEP = 20,       /* 1..16 (16): step s plays iff s < LENGTH && s%16 < LAST_STEP      */
  PE_G_ROLL_TYPE = 21,       /* 2..4 hits per step (2)                                             */
  PE_G_FX_CHAIN = 22,        /* 0 parallel, 1 slot1->2, 2 slot2->3, 3 slot1->2->3 (0)              */
  PE_G_ARP_SCALE_MASK = 23,  /* 12-bit pitch-class mask as float (0xFFF chromatic)                 */
  PE_G_ARP_SPAN = 24,        /* octaves 1..4 (2)                                                    */
  /* performance-scoped */
  PE_G_TRANSPOSE = 25,       /* semitones -24..24 (0), parts with PART_KIND synth                   */
  PE_G_MASTER_TUNE = 26,     /* cents -50..50 (0), parts with PART_KIND != drum                     */
  PE_G_TUBE_ON = 27,         /* 0/1 (0 = bypass, v2 sound)                                          */
  PE_G_TUBE_GAIN = 28,       /* 0..1 (0.3) drive into the tube stage, before MASTER_LEVEL          */
  PE_G_COUNT = 29
```

`PE_G_METRONOME` gains value **2** = click on the aux bus only. `PE_G_MFX_TYPE/ON/X/Y` = slot 0 aliases.

### 3.5 New functions

```c
/* FX slots (pattern data -> edit target, except PE_FX_ON = performance) */
typedef enum { PE_FX_TYPE=0, PE_FX_P1=1, PE_FX_P2=2, PE_FX_ON=3 } pe_fx_param;
PE_API int32_t pe_set_fx_param(pe_engine* e, int32_t slot, int32_t param, float value);
PE_API int32_t pe_set_fx_motion(pe_engine* e, int32_t slot, int32_t step, int32_t on, float p1, float p2);
PE_API int32_t pe_clear_fx_motion(pe_engine* e, int32_t slot);          /* -1 = all; MFX = slot 0 */
PE_API float   pe_get_live_fx(pe_engine* e, int32_t slot, int32_t param);

/* Transport */
PE_API int32_t pe_pause(pe_engine* e);    /* stop the clock, keep position, release voices      */
PE_API int32_t pe_resume(pe_engine* e);   /* continue from the paused position                  */
PE_API int32_t pe_set_step_jump128(pe_engine* e, uint32_t m0, uint32_t m1, uint32_t m2, uint32_t m3);
/* pe_set_step_jump(lo, hi) keeps working for steps 0..63 */

/* Performance */
PE_API int32_t pe_roll_hold(pe_engine* e, int32_t part, int32_t on);     /* manual roll while held */
PE_API int32_t pe_ribbon(pe_engine* e, int32_t part, int32_t touching, float position,
                         float slider, int32_t retrigger);
PE_API int32_t pe_pitch_bend(pe_engine* e, int32_t part, float semitones); /* -12..12 */

/* Timed events (song events, position note offset/tempo); go to the edit target and
 * fire when that buffer is the ACTIVE pattern, at tick = loop-relative PE_PPQN tick. */
typedef enum { PE_EV_NOTE_ON=0, PE_EV_NOTE_OFF=1, PE_EV_PART_PARAM=2, PE_EV_GLOBAL_PARAM=3,
               PE_EV_MUTE=4, PE_EV_RIBBON=5, PE_EV_FX_PARAM=6 } pe_event_type;
PE_API int32_t pe_add_timed_event(pe_engine* e, int32_t tick, int32_t type, int32_t part,
                                  int32_t param, float value, float value2);
PE_API int32_t pe_clear_timed_events(pe_engine* e);

/* Output event FIFO (audio -> main, lock-free), for MIDI out and arp recording */
typedef struct { int64_t frame; int32_t tick; uint8_t type; uint8_t part; uint8_t note;
                 uint8_t velocity; /* accent applied */ int16_t step; int16_t reserved; } pe_out_event;
/* type: 0 note on, 1 note off, 2 arp/ribbon note on, 3 arp/ribbon note off, 4 loop start, 5 bpm scan done */
PE_API int32_t pe_poll_events(pe_engine* e, pe_out_event* out, int32_t max);   /* returns count */
PE_API int32_t pe_get_current_tick(pe_engine* e);    /* loop-relative tick, -1 stopped           */

/* Auto BPM scan (incremental, runs in the audio thread on the input signal) */
PE_API int32_t pe_bpm_scan_start(pe_engine* e, float seconds);   /* 4..16 (8)                    */
PE_API int32_t pe_bpm_scan_cancel(pe_engine* e);
PE_API int32_t pe_get_bpm_scan_state(pe_engine* e);              /* 0 idle 1 scanning 2 done 3 failed */
PE_API float   pe_get_bpm_scan_result(pe_engine* e);             /* BPM, NaN if none             */
PE_API float   pe_get_bpm_scan_confidence(pe_engine* e);         /* 0..1                         */

/* Built-in ROM (main thread) */
PE_API int32_t pe_rom_generate(pe_engine* e, int32_t first, int32_t count); /* procedural waves -> ROM slots */
PE_API int32_t pe_rom_state(pe_engine* e, int32_t index);       /* 0 missing, 1 ready            */
/* Externally supplied ROM waves use pe_sample_alloc/commit/set_points with slot PE_ROM_SLOT_BASE+i. */

/* Multi-out render (main + aux, interleaved 4 ch: mainL mainR auxL auxR) */
PE_API int32_t pe_render_multi(pe_engine* e, const float* in_interleaved, float* out4, int32_t frames);
```

DSP header (`dsp_api.h`; its public signatures were frozen in v2 and are **unfrozen for v3**):
`Oscillator::setWave(int)`, `Oscillator::setEdit2(float)`, `noteOn(..., int wave, float edit2)`,
`Oscillator::setRomBank(const SampleView* rom, int count)`, `Filter::setDrive(float)`, `MasterFx` × 3 instances
(+ `setChainInput`), new `TubeStage {prepare, setGain, process}`, new `BpmDetector {prepare, process(mono), state}`.

### 3.6 What breaks (exactly)

| Change | Impact | Mitigation |
|---|---|---|
| `PE_ABI_VERSION` 2 → 3 | Dart/JS/TS check it and refuse a mismatch | rebuild all three together (wasm in `app/web/pulse/`, MCP loads the same wasm) |
| `PE_MAX_STEPS` 64 → 128 | Every compile-time array, lane serialization and step loop in Dart/TS; `steps` arrays become 128 | v2 JSON uses sparse step maps (`"steps":{"3":…}`), so loading is unaffected |
| Pattern buffer memory | motion lanes double (≈ 18 slots × ~30 params × 128 × 4 B × 2 buffers ≈ 0.55 MB) | acceptable; preallocated in `pe_create` |
| Command queue | a full pattern push grows (128 steps, more params, timed events) | raise `kCommandQueueCapacity` to 65536 and add a bulk path `pe_set_steps_bulk` ⚠ if pushes exceed one callback |
| `gate` semantics | v2 "≥ 1 = tie to next step" becomes "steps 0.02…128, overlap = legato". Identical for 0..1 and exactly 1.0; v2 callers passing > 1 now get longer notes | Dart/TS clamp v2 data on load |
| `PE_P_MOD_DEPTH` negative values | v2 clamped them to 0; v3 inverts | v2 files never contain negative values |
| Discrete params latched via motion | v2 ignored motion on them | none needed (no v2 data) |
| `dsp_api.h` public signatures | DSP and core agents must change them together | one PR, owned by DSP (§8) |
| Unchanged | all v2 enum values, defaults, function signatures, `pe_set_step_jump(lo,hi)`, MFX functions (now slot-0 aliases) | – |

---

## 4. Dart model and schema v3 delta

`Project.schemaVersion = 3`. File: `docs/schema/pulse_project.v3.schema.json` (new) and `example_*.v3.json`.

| Model | Change |
|---|---|
| `Project` | `patternCount 256` (A01…D64); `patternSetGroups 8`; **`songs: List<Song>` (64)**; `currentSongIndex` |
| `Song` (new) | `name` (≤ 16, UI shows 8), `bpm`, `tempoLock` (bool), `muteHold` (bool), `nextSong` (int?), `positions: List<SongPosition>` (≤ 256), `events: List<SongEvent>` (≤ 20000) |
| `SongPosition` (new) | `pattern` (0…255), `noteOffset` (−24…24) |
| `SongEvent` (new) | `pos` (index), `tick` (PPQN 96 within the position), `type` (note/pad, keyboard, ribbon, param, mute/solo, tempo), `args` (list). Overdub replaces the same type in the recorded range |
| `GroovePattern` | `lengthBars` 1…8; `lastStep` 1…16 (16); `rollType` 2…4 (2); **`accent: {drum: AccentTrack, synth: AccentTrack}`** with `steps` (sparse bool), `level` (0..1), `levelMotion` (lane); **`fx: List<FxSlot>` (3)** with `type` (name), `p1`, `p2`, `motion` (on/p1/p2 lanes); `fxChain` enum {parallel, a2b, b2c, abc}; `arpScale` (name), `arpSpan`. `mfxType`/`mfxMotion` are read into `fx[0]` and no longer written |
| `Part` | `kind` enum {generic, drum, synth}; new `PartParam`s mirror §3.3 (oscWave, oscEdit2, drive, modDest, modSync, fineTune, roll, swingSw, accentGroup, fxSelect, chokeGroup, outBus, glideMode, baseNote = `lastNote`); `tableNames` gain `oscWave` (name) for ROM/sub-wave robustness; steps and lanes 128 |
| `SeqStep` | `gate` in steps (0.02…128); `tie` kept as an alias (`tie` ⇔ gate ≥ 1) for v2 round-trips |
| `GlobalSettings` | `tempoLock`, `masterTune`, `tubeOn`, `tubeGain`, `writeProtect`, `arpControlSwapped`, `metronome` += `onAux`, **`midi: MidiMap`** {`partChannels[16]`, `drumNotes[16]`, `ccMap`, `filter{pc,cc,sysex,notes}`, `bendRange`, `clock` (existing)} |
| PCP / MCP domain (TS) | same schema in `packages/pulse_mcp/src/domain/model.ts` |

Migration v2 → v3 (`app/lib/data/models/migration_v2.dart`, mirrored in TS `domain/model.ts`):

| Step | Rule |
|---|---|
| 1 | patterns: pad 250 → 256 with INIT; `patternSets`: pad 4 → 8 groups with `null` |
| 2 | `mfxType`, `mfxMotion`, `mfxHold` → `fx[0]`; `fx[1]`, `fx[2]` = INIT (Reverb Hall 0.5/0.3, Delay 0.5/0.4), `fxChain = parallel`; all parts `fxSelect = 0` |
| 3 | `part.kind`: osc category kick…cymbal → drum; synth/noise/sample → synth; audio in → generic. `accentGroup` = 1/2 by kind, but accent tracks stay empty ⇒ no audible change |
| 4 | `lastStep = 16`, `rollType = 2`, all `roll = 0`, `swingSw = 1`, `chokeGroup = 0`, `outBus = 0`, `modDest = −1`, `modSync = −1`, `oscWave = 0`, `oscEdit2 = 0.5`, `drive = 0`, `glideMode = 0` |
| 5 | `SeqStep`: `tie == true` → `gate = 1.0`; otherwise keep `gate` |
| 6 | settings: `tubeOn = false` (v2 sound), MIDI map from the old global channel (all parts on that channel, drum notes default) |
| 7 | `songs`: 64 empty; optionally convert existing `chainTo` chains into song 1 (offered in the UI, not automatic) |
| 8 | Writer always emits v3; reader accepts v1 (existing `migration_v1.dart`) → v2 → v3 |

Invariant test: render(v2 file in v2 engine) ≡ render(migrated v3 file in v3 engine) within −90 dBFS for all factory patterns.

---

## 5. UI delta (mobile-first; tiles and pages in `app/lib/ui`)

| Element | Proposal | Files |
|---|---|---|
| Part strip | kind icons (drum/synth), choke badge (A/B), accent and swing dots, solo state, FX slot badge (1/2/3) | `panels/part_strip.dart` |
| Accent lanes | two extra rows in the step grid ("ACC DRUM", "ACC SYNTH") plus an accent level knob; in sequencer pad mode, accent parts are selectable like parts 17/18 | `panels/pad_section.dart`, `pages/step_edit_*` |
| Step grid 128 | bar selector 1–8 (2 rows of 4 on phones), last-step marker (steps ≥ last step dimmed), gate drag up to 128 steps (long notes drawn as bars across steps/bars) | `panels/pad_section.dart`, `pages/step_edit_page.dart` |
| Edit section | WAVE selector (shown when `pe_osc_wave_count > 0`), **EDIT 2** knob with the engine-provided name/unit, DRIVE knob, MOD DEST selector + SYNC toggle, bipolar depth knob, ROLL toggle, FINE TUNE (part settings page), FX SELECT 1/2/3 segmented control | `panels/edit_section.dart`, `widgets/param_controls.dart`, `pages/part_settings_page.dart` |
| FX slots tile | 3 compact slot cards (type, P1, P2, on), chain selector with diagram (∥, 1→2, 2→3, 1→2→3); the touch pad targets the selected slot | new `tiles/fx_slots_tile.dart`, `panels/touch_section.dart` |
| Tube control | "TUBE" knob + on switch next to master level, with a glow and drive meter | `panels/transport_panel.dart` |
| Ribbon + slider | new touch section mode "RIBBON": a horizontal ribbon (gate/resolution) above a stepped slider (scale notes labelled), swap per ARP CONTROL; ≥ 48 dp hit height; works with multi-touch (ribbon + pad) | `panels/touch_section.dart`, new `widgets/ribbon.dart` |
| Transport | PAUSE (play button long-press or separate button), TEMPO LOCK, AUTO BPM (lit while scanning; shows result; tap to accept), TRANSPOSE (hold + dial or ±), SOLO mode | `panels/transport_panel.dart`, `panels/pattern_panel.dart` |
| Roll | per-part ROLL toggle; roll type in pattern settings; in trigger pad mode, a ROLL modifier key = manual roll while holding pads | `panels/pad_section.dart`, `pages/pattern_settings_page.dart` |
| Song screen | new `pages/song_page.dart`: position list (pattern, note offset; drag to reorder; insert/delete), song settings (tempo, lock, mute hold, next song), event lanes summary + erase region, play from position, REC events; replaces/extends `chains_page.dart` | new |
| Pattern bank | A–D bank tabs × 64; pattern sets 8 groups | `pages/pattern_bank_page.dart`, `pages/pattern_sets_page.dart` |
| MIDI page | channel map, drum note map, CC map + learn, filters, bend range, PC | `pages/settings_page.dart` (+ new section) |
| Utilities | Repeat, Random, Shift Note, Copy Sound, Compare (blinking header while active) | `pages/part_utility_page.dart`, `pages/pattern_settings_page.dart` |

All new strings use original names (§7). The layout must not imitate any hardware panel (trade dress).

---

## 6. MCP delta (`packages/pulse_mcp`)

| Tool / item | Change |
|---|---|
| `list_sounds` | add osc **waves** and **edit1/edit2 names and units** per osc, ROM waves with categories, FX slot types with P1/P2 meaning, chord names, 31 scales |
| `create_pattern` / `update_pattern` | `bars` 1…8, `lastStep`, `rollType`, `fxChain`, `fx: [{type, p1, p2}×3]`, `arpScale` |
| `set_part_sound` | `wave`, `edit2`, `drive`, `modDest`, `modSync`, bipolar `modDepth`, `fineTune`, `fxSlot`, `roll`, `chokeGroup`, `accent` (none/drum/synth), `swing` (bool), `outBus`, `kind` |
| `write_steps` | bars 1–8; gate in steps (`{gate: 2.5}`; grid `-` ties extend gate); grid strings up to 128 chars |
| **`write_accents`** (new) | `{group: "drum"|"synth", grid: "X...X...", level?}` |
| **`write_rolls`** (new) | grid per part → roll motion lane (trig-hold) |
| **`set_fx_slots`** (new) | types/params/chain for the 3 slots; `write_motion` accepts `target: "fx1.p1"` etc. |
| **`set_master`** (new) | tube on/gain, master tune, tempo lock (live) |
| **Song tools** (new) | `list_songs`, `get_song` (positions as `"A01 x2, A02, B05(+5)"`), `create_song`/`update_song` (positions, tempo, tempoLock, muteHold, nextSong), `write_song_events` (tempo ramps, mutes, param automation at bar:beat:tick), `delete_song` (destructiveHint) |
| `render_audio` | `song` option (bit-exact host-driven render), `stems: true` (main + aux bus) |
| **`detect_bpm`** (new) | analyse a WAV in the workspace with the engine detector (headless) |
| `analyze_pattern` | report roll density, accent coverage, choke conflicts (A and B on the same step) |
| PCP | `song.get/put/select`, `transport.pause/resume`, `schemaVersion: 3` in `hello`; the server accepts v2 apps with downgrade warnings |
| Resources and prompts | `pulsebox://songs/{index}`; guide additions (accent, roll, FX slots, classic layout kit); prompt `arrange_song {style, bars}` |

---

## 7. Originality rules

Pulsebox is an independent project. It is inspired by the workflow of classic hardware grooveboxes but is not
affiliated with any manufacturer and contains no third-party content.

| Topic | Rule for Pulsebox |
|---|---|
| Names | No manufacturer names, product/model names or branded feature names in UI, store text, factory content, MCP output or docs. Use neutral, descriptive terms: "Tube Drive" (valve-style stage), "model oscillators", "Motion", "Accent track", "Ribbon arp", "FX chain", "classic mode" |
| Sound data | No sampled or resampled hardware output, no extraction from firmware or dumps. That covers drum waves, synth waves, chord sets and factory patterns. All built-in sounds are generated by our own DSP (§7.2) |
| Factory content | Do not copy preset patterns, demo songs, pattern names or their note data from any product. Write original patterns |
| Text | Do not copy manual text or tables (scale names, chord names and musical terms are generic and fine; our wording is original) |
| Panel / trade dress | Own visual design (ADR-001); no imitation of any hardware layout, colours or knob arrangement |
| Protocols | No vendor-specific SysEx or dump formats. Standard MIDI CC/NRPN/PC/clock behaviour is functional and fine |
| Functional equivalence | Algorithms (sync, ring mod, phase mod, comb, chord osc, BPF+), parameter ranges and workflows are implemented from first principles; no reverse-engineered firmware code |

### 7.2 Original built-in ROM ("Pulse ROM")

| Part | Plan |
|---|---|
| Drum ROM (target ≈ 200 waves, categories kick, snare, rim, clap, hat, ride, crash, tom, perc, synth perc, reverse, scratch) | **Procedurally rendered from our own DSP models**: for each existing drum model (v2.1 has ~50), render 3–6 curated variations (edit, decay, pitch, velocity, IFX like tape/clip/bitcrush) plus reverse and "scratch" variants (pitch-envelope + vinyl model). Recipes are an open, versioned table `dsp/rom_recipes.inc` (`{name, category, model, edit, decay, pitch, vel, fx, fxEdit, length}`), rendered by `pe_rom_generate` (deterministic, no assets to ship) |
| Synth ROM (target 76) | Rendered from our tonal models: piano, e-piano FM, organ drawbar, modal mallet, string, formant vox (choir), pluck, hoover/reese/hard lead, sub bass, granular pad, hits (stacked chords + noise), "motion" (wavetable sweeps). Each = a short looped multisample (1 root, loop found by zero-crossing and autocorrelation). **Chord sets**: our piano/organ/strings models rendered as maj/min/maj7/min7/sus4/oct chords |
| Generation cost | ≈ 280 waves × avg 0.6 s × 48 kHz ≈ 8 M samples. Native: < 1 s background. Web: chunked `pe_rom_generate(first, 8)` per worklet message (≤ 5 ms per chunk) and lazily on first select; cache as 16-bit in IndexedDB / app support dir keyed by a recipe hash |
| CC0 supplements (optional) | Only packs with a verified CC0 licence and per-file provenance (no "sampled from hardware X"). Import via an offline script into a separate `rom_cc0.pack` (16-bit, 32 kHz, mono), with a `CREDITS.md` and SHA-256 manifest. Never mix unvetted files in. Not shipped today |
| Quality bar | Peak-normalized to −1 dBFS, 5 ms fade-in guard only where clicks occur, no DC (> 5 Hz HP), loop points click-free (discontinuity < −60 dB), spectral review per category (§8 tests) |

---

## 8. Phased work plan (historical)

### 8.1 File ownership (one owner per file set; others submit change requests)

| Agent | Owns |
|---|---|
| **CORE** (engine core) | `src/include/pulse_engine.h`, `src/engine/{engine,part,sequencer,pattern,arp,commands,constants,output_stage,tables}.*`, `native_test/` (core tests) |
| **DSP** | `src/engine/dsp/**` (incl. `dsp_api.h`, new `dsp_tube.cpp`, `dsp_bpm.cpp`, `rom_recipes.inc`), DSP quality tests |
| **DART-LOGIC** | `app/lib/data/models/**`, `app/lib/logic/**`, `packages/pulse_engine/lib/**` (FFI bindings, constants), `docs/schema/*v3*`, `docs/CONTROLLER_API.md` |
| **UI** | `app/lib/ui/**` |
| **WEB** | `app/web/pulse/{pulse_bridge.js,pulse_worklet.js}`, wasm build script, exports list |
| **MCP** | `packages/pulse_mcp/**`, `docs/MCP.md` |
| **DOCS/QA** | `docs/FEATURES.md` (incl. sound tables), golden renders, cross-layer integration tests |

### 8.2 Phases (packages in one phase run in parallel; a phase starts when the ABI it needs is merged)

| Phase | WP | Owner | Content | Depends on | Effort |
|---|---|---|---|---|---|
| **P0 Contract** | WP0 | CORE (+ review by all) | Land `pulse_engine.h` v3 as stubs (all new enums/functions return `PE_OK`/defaults), `dsp_api.h` v3 signatures, Dart bindings and TS constants regenerated, wasm exports | – | S |
| **P1 Sequencer and structure** | WP1 | CORE | 128 steps, last step, gate-in-steps + legato, swing SW, roll + roll type + roll hold, choke groups, accent parts 16/17 + accent group + gain law, part kind, transpose, master/fine tune, pause/resume, step jump 128, discrete-param trig-hold motion, `pe_get_current_tick`, output event FIFO | WP0 | L |
| | WP2 | DART-LOGIC | Schema v3 + migration v2→v3 + TS mirror spec, 256 patterns, 8 pattern-set groups, solo, tempo lock, shift note/repeat/random/copy sound/compare, PartKind, classic layout kit | WP0 | M |
| | WP3 | WEB | exports, `pe_poll_events` transfer via `MessagePort` (batched per block), pause/resume wiring | WP0 | S |
| **P2 Sound** | WP4 | DSP | WAVE/EDIT2 plumbing, 15 new model oscillators (O2–O14, O16), BPF Plus, Drive on all filters, generic mod types, osc introspection data | WP0 | L |
| | WP5 | CORE | mod dest/sync/bipolar depth routing (incl. edit1/edit2 targets), new param plumbing to DSP | WP0, WP4 API | M |
| | WP6 | UI | edit section (wave, edit2, drive, mod dest/sync, bipolar, roll, fx select), accent lanes, 8-bar grid, last step, solo/transpose/pause/tempo lock | WP2 | L |
| **P3 FX and master** | WP7 | DSP | 3 MasterFx instances safe (memory audit), 9 new FX types (X5), TubeStage, BpmDetector | WP0 | L |
| | WP8 | CORE | FX slots, chain, FX motion, slot-0 aliases, aux bus + `pe_render_multi`, tube in the output stage, metronome on aux, BPM scan plumbing | WP7 API | M |
| | WP9 | UI | FX slots tile, chain selector, tube control, auto BPM button, MIDI page skeleton | WP8 stubs | M |
| **P4 ROM** | WP10 | DSP | `rom_recipes.inc` (≈ 208 drum + 76 synth incl. chord sets), `pe_rom_generate`, Drum ROM / ROM+Comb / ROM+Shaper oscillators | WP4 | L |
| | WP11 | DART-LOGIC + WEB | ROM generation scheduling, cache (IndexedDB / files), optional CC0 pack loader + licence manifest | WP10 | M |
| **P5 Performance and song** | WP12 | CORE | ribbon arp (synth gate, drum resolution, slider scale/span), timed events in pattern buffers, pitch bend | P1 | M |
| | WP13 | DART-LOGIC | song model/player (pending-ahead), note offset/tempo via timed events, event recording per type with overdub/erase, next song, mute hold, arp recording from FIFO, MIDI map/PC/bend/continue/SPP/sequence MIDI out with accent velocity | WP12, WP3 | L |
| | WP14 | UI | song page, ribbon/slider widget, pattern banks A–D, utilities | WP13 | M |
| **P6 Agents and docs** | WP15 | MCP | §6 tools, song render (host-driven), stems, detect_bpm, schema v3 + migration in TS, PCP v3 | WP2 schema, P3, P5 | M |
| | WP16 | DOCS/QA | FEATURES.md (v3 section + new sound tables), golden renders, release checklist | all | M |

Critical path: WP0 → WP1 → WP12 → WP13 → WP15. WP4/WP7/WP10 (DSP) run in parallel from P0 on.

### 8.3 Acceptance tests per package

| WP | Functional tests | Audio-quality / performance tests |
|---|---|---|
| WP1 | Offline render: triggers sample-exact on steps 0…127 at bars 1–8; last step 11 plays 11 steps per bar and hidden data survives a 16→11→16 round trip; gate 2.5 holds 2.5 steps, overlap = no retrigger (osc phase continuous); roll type 3 = 3 onsets per step equally spaced (± 1 sample), honours swing; choke: A+B same sample → only B; A then B → A released within 5 ms; accent L=1 → accented vs non-accented RMS difference 12 ± 0.5 dB; L=0 → 0 dB; transpose skips drum-kind parts; pause/resume continues at the same step and tick; FIFO delivers every note with correct frame ± 0 | No clicks on choke/roll (max sample-to-sample jump < −40 dBFS beyond the signal), CPU: 16 parts × roll 4 at 300 BPM renders ≥ 30× realtime native |
| WP2 | Migration golden: every v2 example and factory pattern → v3 → JSON round trip lossless; v2→v3 render equivalence (−90 dBFS); 256/8-group padding; random/shift/repeat unit tests (multiset of notes preserved) | – |
| WP3 | Same render hash in the browser worklet as native for 10 golden patterns; event FIFO latency ≤ 1 block | No dropouts at 128-frame blocks in Chrome/Safari/Firefox |
| WP4 | Every new osc: all WAVE values produce sound; EDIT1/EDIT2 sweep 0→1 monotonic in the named property; introspection names non-empty | Aliasing: 1–8 kHz fundamentals, aliases ≤ −70 dBc (Unison, Sync, Cross Mod, Shaper at max); DC < −60 dBFS; denormal-free tails; CPU per voice ≤ 2× the v2.1 Supersaw; BPF Plus at res 0 = unity (± 0.1 dB); Drive: no level jump > 3 dB over the sweep (compensated), THD rises monotonically |
| WP5 | Mod dest = edit2/cutoff audibly modulates; −1 depth inverts the LFO; sync 8 bars…1/64 phase-locked to the step clock; v2 mod table entries render identically | Zipper-free mod of edit params (smoothing ≥ control block) |
| WP6 | Widget tests: all new controls bound to controllers; 8-bar grid usable at 360×640 dp; touch targets ≥ 44 dp | Frame time < 8 ms on mid-range Android with the grid animating |
| WP7 | Each new FX type: P1/P2 sweep audible and documented; pitch shifter ±2400 cent accurate within 5 cent (sine test); BPM detector: 30 test loops 70–180 BPM (incl. syncopated and half-time) → ≥ 90 % within ± 0.5 BPM (octave-folded), failure on noise/silence | Tube: 2nd harmonic dominant at low gain, aliasing ≤ −80 dBc for a 5 kHz sine at max gain (4× OS), gain 0 = THD < 0.1 %; reverb/delay tails denormal-free; 3 slots of the heaviest type + 16 parts ≥ 10× realtime in WASM |
| WP8 | Chain modes: 1→2 equals manual serial processing (null test); FX motion on all 6 lanes; aux bus excludes FX and tube (null test); MFX slot-0 alias renders v2 patterns identically | Master level change at fixed tube gain changes level only (spectral shape constant within 0.2 dB) |
| WP9 | Golden screenshots (light/dark), touch pad targets the selected slot | – |
| WP10 | `pe_rom_generate` deterministic (same hash across native/WASM); 280 waves ready; Drum ROM pitch ±24 st = playback rate | Per wave: peak −1 dBFS ± 0.2, DC < −60 dBFS, no clicks at start/end, loops discontinuity < −60 dB; listening panel sign-off per category; total generation < 1 s native, < 4 s web (chunked, no audio glitches) |
| WP11 | Cache hit on second start; CC0 pack refuses files missing from the licence manifest | – |
| WP12 | Ribbon: gate tracks position (5…100 %), drum resolution steps exact, retrigger flag, slider covers exactly the mask notes over span; timed events fire at the exact tick (± 0 samples offline) | – |
| WP13 | Song: 256 positions with mixed lengths/beat render without gaps (sample-exact boundaries); note offset only on synth parts; tempo lock per song; next song chaining; event overdub replaces only the same type; erase range; 20,000 events load ≤ 200 ms; MIDI out timestamps jitter ≤ 1 ms | Song render == concatenated pattern renders (bit-exact) |
| WP14 | Song page CRUD on phone; ribbon multi-touch with pads | – |
| WP15 | Tool schema tests (zod), headless song render, `detect_bpm` on fixtures, v2 project import auto-migrates, live mode PCP v3 handshake and v2 fallback | Render limits respected (64 bars / 10 min) |
| WP16 | FEATURES.md sound tables match `pe_table_name` output (script check); no third-party product names in `app/`, `packages/`, factory content (CI grep) | – |

---

## 9. Biggest gaps closed by v3 (summary)

1. **Song mode** (64 × 256 positions, note offset, tempo lock, next song, 20k sample-accurate events): missing. Needs timed engine events plus a Dart player.
2. **FX architecture**: classic grooveboxes have 3 pattern FX slots with per-part select and a chain; Pulsebox = 1 master FX plus per-part inserts. Needs 3 slots, a chain, slot motion and 9 new FX types.
3. **Sequencer structure**: 128 steps / 8 bars, last step (odd meters), gate up to 128 steps with legato, **accent tracks**, **roll**, **choke pairs**, per-part swing switch, pause/resume.
4. **Oscillator model**: second edit param and WAVE sub-select; Chord, Unison 3–6, Dual, Cross Mod, Additive 3, Comb osc, PCM+Comb/Shaper, Input+Comb; filter **Drive** and **BPF+**; mod type/destination split with bipolar depth and OSC EDIT targets.
5. **Built-in ROM** (≈ 200 drum + 76 synth waves): no tonal/drum ROM. Proposed original procedural "Pulse ROM" with optional vetted CC0 packs.
6. **Tube Drive** master stage, **Auto BPM** detection, **ribbon/slider arpeggiator** with 31 scales and arp recording, MIDI per-part channels / drum note map / PC / bend / CC map.

---

## DSP API v3 (`src/engine/dsp/dsp_api.h`)

Owner: DSP. Status: implemented (WP4/WP7/WP10).
All v2 signatures still exist with unchanged behaviour; everything below is additive.

| Area | API | Semantics for the core |
|---|---|---|
| Osc WAVE / EDIT2 | `Oscillator::noteOn(type, freq, ratio, vel, edit, sample, int wave, float edit2)`; `setWave(int)` (latched at the next note on), `setEdit2(float)` (smoothed, motion-capable); `wave()` | The v2 `noteOn` overload uses the last `setWave`/`setEdit2` values. Models without WAVE ignore it; v2.1 models ignore EDIT2 |
| ROM bank | `Oscillator::setRomBank(const SampleView* rom, int count)` | Array indexed by **ROM index** (`romName(i)`), owned by the core, must outlive playing voices. `data == nullptr` = not generated yet → silence |
| Determinism | `Oscillator::setNoiseSeed(uint32_t)` | Offline renders (ROM generator) |
| Osc introspection | `oscWaveCount/oscWaveName(type, wave)`, `oscEditName/oscEditUnit(type, 1|2)`, `oscEdit2Default`, `oscWaveRomIndex(type, wave)` (→ ROM index or −1, for lazy generation), `chordCount/chordName/chordIntervals`, `harmonicRatio(norm)` | `ParamUnit` 0…6 = `pe_edit_unit`; 7 NOTE_DIV, 8 TIME, 9 FREQ, 10 DB, 11 PERCENT, 12 CENTS appended |
| Category | `kOscCatDrumRom = 11` (`PE_OSC_CAT_DRUM_ROM`) | One-shot like drums 0…6: velocity applied **inside** the model (core must not apply core velocity), DECAY via `setDrumDecay`, PITCH via `pitchRatio` (= playback rate) |
| Filter drive | `Filter::setDrive(0..1)` | 0 = bit-identical v2.1; all types except "Off" |
| FX slots | 3 × `MasterFx`; `setParams(p1,p2)` (= `setXY`), `setChainInput(l, r)`, `isOn()`; `mfxParamName/mfxParamUnit(type, 1|2)` | Chained slot: call `setChainInput(upstreamOut)` every block before `process()`; input = own send bus + upstream; only the chain's last slot goes to the mix |
| Tube | `TubeStage {prepare(sr, maxBlock), reset, setGain(0..1), setOn, process(l, r, n), isOn, meter}` | Main bus, before master level / limiter; off = exact identity after a 10 ms fade |
| BPM | `BpmDetector {prepare(sr, maxSeconds), reset, start(seconds), cancel, setRange, process(mono, n), state, result, confidence, progress}` | States 0 idle / 1 scanning / 2 done / 3 failed (= `pe_get_bpm_scan_state`); RT-safe, incremental |
| Pulse ROM | `romCount/romDrumCount/romTonalCount/romName/romCategory/romCategoryName/romMaxFrames(i, sr)/romRender(i, out, maxFrames, sr, RomWaveInfo*)/romRecipeHash()` | Drums first, then tonal (`ROM_TONAL` 16 / `ROM_CHORD` 17). Mono float, −1 dBFS peak, `RomWaveInfo{frames, channels, loopStart, rootNote}`. Not RT-safe, reentrant → render lazily / in chunks on a worker; cache keyed by `romRecipeHash()` |

---

## v3 decisions (engine core, `pulse_engine.h` ABI 3)

Owner: CORE (E-core3). Status: implemented. These refine §3 where the plan was
ambiguous or had a real problem. The header comments are normative; this table explains the why.

| # | Topic | Decision |
|---|---|---|
| C1 | Extra API | Added `pe_get_transport_state` (0 stopped / 1 playing / 2 paused), `pe_get_dropped_events` (FIFO overflow counter), `PE_EV_ROLL_HOLD = 7`, `PE_EV_PITCH_BEND = 8`, `PE_EV_COUNT`, `pe_out_event_type` enum (`PE_OUT_*`), `PE_MAX_GATE_STEPS`, `pe_rom_category` values in the header. `pe_get_live_param` accepts parts 0…17 |
| C2 | Accent | Default `PE_P_LEVEL` of accent parts 16/17 = **0** (no audible accent until the level is raised; guarantees the "migrated v2 = identical" invariant even with `ACCENT_GROUP` set). Gain law exactly as §2 S2: accented ×10^(+6L/20), non-accented ×10^(−6L/20), L = accent part's effective LEVEL **latched at the step** (motion = trigger hold). Applied as a per-voice gain to sequencer notes and their roll sub-hits only (live/ribbon/arp notes are unaccented); it is NOT fed into the model's velocity (would double-count loudness). FIFO note-on velocity = round(clamp(vel·gain)·127). Only `PE_P_LEVEL` is valid on parts 16/17 (other params → `PE_ERR_INVALID_ARG`); `pe_set_step(16|17, s, on, …)` ignores notes/velocity/gate |
| C3 | Pattern-scoped globals | `PE_G_LAST_STEP … PE_G_ARP_SPAN` (20…24) are pattern data (edit target) although numerically after the performance block; `PE_G_TRANSPOSE … PE_G_TUBE_GAIN` (25…28) are performance |
| C4 | Gate / legato | Gate is in steps (0…128). Legato happens only when the previous note's gate was ≥ 1 and is still open at the new onset (end ≥ onset). Gates < 1 never overlap (v2 behaviour, also under negative swing). Long gates count **played** onsets (hidden steps past LAST_STEP take no time); the fractional remainder runs as nominal step time after the last counted onset. A long note continues across empty steps; the sequencer releases it when its gate ends |
| C5 | Per-part swing | Default `SWING_SW = 1` everywhere ⇒ v2 timing. If any part has `SWING_SW = 0`, odd-step onsets happen at the earlier of the swung / unswung time and the other parts are deferred sample-accurately (negative swing works too). Triplet beats still swing in the engine; "no swing for triplets" is a UI rule |
| C6 | Discrete motion (T) | New (T) params (`MOD_TYPE`, `FILTER_TYPE`, `AMP_EG`, `MOD_DEST`, `MOD_SYNC`, `ROLL`, `FX_SELECT`) play whenever lane data exists, independent of `PE_P_MOTION_SEQ`, always latched at the step start (roll / FX select are read by the sequencer at the onset). v2's `MFX_SEND`/`IFX_ON` lanes keep the v2 rule (only with `MOTION_SEQ != 0`) so v2 projects render identically |
| C7 | Roll | Roll on at a step (`PE_P_ROLL` base or lane) → `ROLL_TYPE` hits evenly spaced over the **actual** (swung) step duration, same notes/velocity/accent, glide suppressed, each hit's gate = min(gate, 1) · sub-step. Roll ignores legato. `pe_roll_hold`: hits at BASE_NOTE, velocity 1, on the step/ROLL_TYPE grid (aligned to the transport while playing, free-running from the press while stopped) |
| C8 | Choke | Any trigger (sequencer, roll, live, arp, ribbon, timed events) kills (3 ms fade) all voices of the other parts in the same choke group. Sequencer triggers at the same instant: only the highest part index of each group fires |
| C9 | Pause | `pe_pause` stops the clock, keeps step/tick/gate counters, releases voices (sequencer, arp, ribbon, roll hold). `pe_resume` continues exactly where it stopped (same step & tick, remaining time to the next onset preserved); when stopped it equals `pe_play`. `pe_play` always resets. `pe_is_playing` = 0 while paused; `pe_get_current_step`/`pe_get_current_tick` keep the paused position |
| C10 | Timed events | Tick = position on the unswung grid of the **played** steps, `PE_PPQN` per quarter (16th = 24 ticks). The grid is reset at every loop start; an event fires at the first frame ≥ its exact time, before the step data of that frame. Events of a buffer that becomes active via `PE_COMMIT_NOW` mid-loop only fire for ticks after the current position. Sorted insertion (stable). Overflow (> 4096) = dropped + counted in `pe_get_dropped_commands` |
| C11 | Output FIFO | 8192 entries. Emitted: sequencer note on/off (incl. roll hits; mono legato = on(new) then off(old)), gate-arp and ribbon notes (types 2/3), loop start (type 4, `reserved` = loop count), BPM scan finished (type 5, `reserved` = 1 ok / 0 failed). Live `pe_note_on` notes are not echoed (the host knows them). `pe_poll_events` is single-consumer (the command thread) |
| C12 | FX slots | Slot 0 = v2 MFX. Its ON/P1/P2 stay **performance** values (`PE_G_MFX_ON/X/Y`, unchanged v2 behaviour across commits); `pe_set_fx_param(0, P1/P2)` writes the edit target's slot-0 values and, when the target is active, the live values too; a commit copies slot-0 P1/P2 to the live values only if that buffer set them explicitly. Slots 1/2: TYPE/P1/P2 are pattern data, ON is performance (default ON). Slot motion: always smooth; slot 0 motion is suppressed while the pad is touched (v2). Chain routing uses `MasterFx::setChainInput` |
| C13 | Tube | `TubeStage` sits on the main bus (dry parts + FX returns) **before** pattern level and master level, then the limiter. Off = DSP identity ⇒ v2 bit-exact |
| C14 | Aux bus | `OUT_BUS = 1` parts bypass FX slots and tube; `PAN` pans aux L/R. Aux gets pattern × master level and its own DC-blocker/limiter. `pe_render` (stereo) and the native device mix aux into main before the main limiter (one limiter for both); `pe_render_multi` keeps it separate. Metronome 2 = click on aux only |
| C15 | Pitch | Per voice: note + PITCH + mod + fine tune (all parts) + master tune (kind ≠ drum) + transpose (kind = synth) + bend (kind ≠ drum). Applied to both the pitched frequency and the drum `pitchRatio`. Transpose/bend/master tune change sounding notes immediately (smoothed bend) |
| C16 | Mod | `MOD_DEPTH < 0` inverts the modulation signal (pitch keeps the v2 depth² curve with the sign). `MOD_DEST`/`MOD_SYNC` = −1 keep the table entry's target/sync. Appended mod types "Saw", "Square", "Triangle", "S&H", "Envelope" (default dest pitch, free). Speed mapping: v2 table types with `MOD_SYNC = −1` keep the v2 curve; the new types or an explicit `MOD_SYNC` use the classic curve (free 0.05…100 Hz exp; sync 8/1, 4/1, 2/1, 1/1, 1/2, 1/4, 1/8, 1/16, 1/32, 1/64 note). Edit1/edit2 targets: ±0.5 normalized at depth 1, per control block |
| C17 | Glide mode | `GLIDE_MODE = 1`: glide time = GLIDE × 2 steps (tempo-relative); 0 = v2 (GLIDE × 500 ms). Glide is suppressed during rolls |
| C18 | Ribbon | Independent of the gate arp (`PE_G_ARP_ON`). Clock = pattern step length (synth) or the chosen resolution (drum); aligned to the transport while playing, free-running while stopped. Pitch changes from the slider take effect at the next ribbon note |
| C19 | ROM | `pe_rom_generate` renders synchronously on the calling (command) thread and publishes each wave like a sample commit (ROM slot = `PE_ROM_SLOT_BASE + i`). `PE_P_OSC_WAVE` of a ROM model is a wave index; the engine maps it with `oscWaveRomIndex` (drum ROM waves = ROM indices 0…romDrumCount−1). Selecting a wave that is not generated plays silence (host should generate first / lazily) |
| C20 | Queue | `kCommandQueueCapacity` 65536 (32-byte commands). No bulk step path: a full 18 × 128-step push + params + lanes + 4096 events fits in one drain |
| C21 | BPM scan | Detector range set to 70…180 BPM (octave folding by the DSP resolver); input = (L+R)/2 after input gain; result/confidence/state are atomics; completion also posts `PE_OUT_BPM_SCAN_DONE` |
| C22 | Determinism | The DSP seeds oscillator noise from a process-wide counter (instance creation order). The core now seeds every voice from a per-engine LCG with the same start value, so **every engine instance renders identically** (MCP headless renders, offline export vs. live, several engines per process); the first engine of a process is bit-identical to v2 renders |
| C23 | Step jump | Timed events do not fire while a step jump is held (no loop timeline); the tick readout follows the jumped step |
| C24 | Roll hold / ribbon in the FIFO | `pe_roll_hold` hits are reported as `PE_OUT_ARP_NOTE_ON/OFF` like ribbon notes (performance generators); timed-event notes behave like live notes (not echoed) |
| C25 | Routing changes | `OUT_BUS`, `FX_SELECT`, `MFX_SEND` changes crossfade over 8 ms (no clicks); a part switched to aux at note-on time therefore needs ~8 ms to be fully on aux |
| C26 | Dynamic FX slots (UX v5 §4) | 8 preallocated slots, `PE_G_FX_SLOT_COUNT` 1…8 (default 3 = v3). Per-slot `PE_FX_INPUT` (−1 parts / k < slot) replaces the chain modes; `PE_G_FX_CHAIN` stays as an alias writing slot 1/2 inputs. Mix order keeps the v3 float sequence (slot 0 added, subtracted when consumed, then the unconsumed slots in order) ⇒ migrated projects bit-identical. Unrouted silent slots park after 3.2 s (0 CPU) and restart (modulators reset) when routed / fed again; routed slots never park. Parts selecting a slot ≥ count play dry |

Implementation status (DSP, 2026-11-29): all of the above implemented (no stubs left). Oscillator default
noise seed is now deterministic per instance (no process-wide counter); the core's per-voice
`setNoiseSeed` keeps engine renders unchanged. Level trims: v2.1 entries kept verbatim, v3 entries appended
(`native_test/dsp/tools/level_probe_v3.cpp`, same metric as `level_probe --raw`, median over WAVEs).
Tests: `native_test/dsp/test_dsp_v3.cpp` (29 199 checks; plain, ASan+UBSan, wasm bench).
