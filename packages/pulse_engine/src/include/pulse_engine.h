/*
 * pulse_engine.h — C ABI of the Pulsebox audio engine. ABI VERSION 3.
 *
 * v3 (classic groovebox feature set, docs/DESIGN_DECISIONS.md §3 + "v3 decisions"): every v2
 * enum value, default and signature is unchanged; new items are appended and
 * their defaults reproduce v2 behaviour.
 *
 * THIS FILE IS THE CONTRACT between the C++ engine, the WebAssembly build
 * (app/web/pulse/) and the Dart side (packages/pulse_engine/lib).
 * Change it only deliberately and keep all three in sync.
 *
 * Threading model
 * ---------------
 *  - "Command" functions MUST be called from a single producer thread (the Dart
 *    main isolate / the JS worklet message handler). They never block; they
 *    enqueue into a lock-free SPSC ring buffer drained by the audio thread at
 *    the start of each block. On a full queue they return PE_ERR_QUEUE_FULL.
 *  - "Main-thread" functions (sample memory, capture, garbage collection) are
 *    called from the same producer thread; they may allocate.
 *  - "Readout" functions read std::atomic values; callable from any thread.
 *  - Table functions return static data; callable from any thread.
 *
 * Pattern buffers (double buffering)
 * ----------------------------------
 *  The engine holds an ACTIVE pattern (playing) and a PENDING pattern.
 *  pe_set_edit_target(e, PE_TARGET_PENDING) routes all subsequent pattern-data
 *  commands (part params, global pattern params, steps, motion, clear) to the
 *  pending buffer until the target is set back to ACTIVE. pe_commit_pending()
 *  copies PENDING -> ACTIVE either immediately or at the end of the current
 *  pattern loop (sample-accurate, voices keep ringing).
 *  Live/performance commands (play, stop, notes, arp, step jump, MFX X/Y/on,
 *  metronome, input) always act on the engine directly.
 *
 * Units: all parameters use the documented real units; the engine clamps
 * finite out-of-range values; non-finite floats return PE_ERR_INVALID_ARG.
 */
#ifndef PULSE_ENGINE_H
#define PULSE_ENGINE_H

#include <stdint.h>

#if defined(_WIN32)
#define PE_API __declspec(dllexport)
#else
#define PE_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define PE_ABI_VERSION 3
#define PE_NUM_PARTS 16            /* sound parts                                        */
#define PE_ACCENT_PART_DRUM 16     /* virtual accent parts (no sound): pe_set_step (on   */
#define PE_ACCENT_PART_SYNTH 17    /*   only), pe_set_motion/pe_set_part_param(PE_P_LEVEL) */
#define PE_NUM_PART_SLOTS 18       /* sound parts + accent parts                         */
#define PE_MAX_STEPS 128           /* 8 bars x 16 (v2: 64)                               */
#define PE_MAX_BARS 8
#define PE_STEPS_PER_BAR 16
#define PE_NOTES_PER_STEP 4        /* chords */
#define PE_MAX_POLY 4              /* voices per part in Poly modes */
#define PE_MAX_SAMPLES 128         /* user sample slots 0..127 */
#define PE_FX_SLOTS 3              /* default (v3) number of FX slots (slot 0 = legacy MFX);
                                      = PE_G_FX_SLOT_COUNT default                         */
#define PE_FX_SLOTS_MAX 8          /* FX slot indices 0..7 (all preallocated in pe_create) */
#define PE_PPQN 96                 /* tick resolution of timed events / tick readout     */
#define PE_MAX_TIMED_EVENTS 4096   /* per pattern buffer (active / pending)              */
#define PE_MAX_CHOKE_GROUPS 8
#define PE_ROM_SLOT_BASE 1024      /* built-in ROM waves use sample slots 1024..1024+N-1 */
#define PE_MAX_ROM_WAVES 512
#define PE_MAX_GATE_STEPS 128.0f   /* pe_set_step gate is in steps (0..128)              */

/* ---- Result codes ------------------------------------------------------- */
typedef enum {
  PE_OK = 0,
  PE_ERR_INVALID_ARG = -1,
  PE_ERR_DEVICE = -2,
  PE_ERR_QUEUE_FULL = -3,
  PE_ERR_STATE = -4,
  PE_ERR_NO_MEMORY = -5
} pe_result;

/* ---- Tables (names live in the engine: single source of truth) ---------- */
typedef enum {
  PE_TABLE_OSC = 0,     /* oscillator / drum models        -> PE_P_OSC_TYPE   */
  PE_TABLE_FILTER = 1,  /* filter types (incl. "Off")      -> PE_P_FILTER_TYPE*/
  PE_TABLE_MOD = 2,     /* modulation types                -> PE_P_MOD_TYPE   */
  PE_TABLE_IFX = 3,     /* insert effect types             -> PE_P_IFX_TYPE   */
  PE_TABLE_MFX = 4,     /* master effect types             -> PE_G_MFX_TYPE   */
  PE_TABLE_GROOVE = 5,  /* groove templates (0 = "Off")    -> PE_G_GROOVE_TYPE*/
  PE_TABLE_ARP = 6,     /* gate-arp patterns               -> PE_G_ARP_TYPE   */
  PE_TABLE_ROM = 7,     /* built-in ROM waves; category = pe_rom_category      */
  PE_TABLE_COUNT = 8
} pe_table;

/* Oscillator categories (pe_table_category for PE_TABLE_OSC). */
typedef enum {
  PE_OSC_CAT_KICK = 0, PE_OSC_CAT_SNARE = 1, PE_OSC_CAT_HAT = 2, PE_OSC_CAT_CLAP = 3,
  PE_OSC_CAT_TOM = 4, PE_OSC_CAT_PERC = 5, PE_OSC_CAT_CYMBAL = 6,
  PE_OSC_CAT_SYNTH = 7, PE_OSC_CAT_NOISE = 8, PE_OSC_CAT_SAMPLE = 9, PE_OSC_CAT_AUDIO_IN = 10,
  PE_OSC_CAT_DRUM_ROM = 11   /* v3: one-shot ROM drum (treated like the drum categories) */
} pe_osc_category;
/* Categories of PE_TABLE_ROM entries (pe_table_category). */
typedef enum {
  PE_ROM_CAT_KICK = 0, PE_ROM_CAT_SNARE = 1, PE_ROM_CAT_RIM = 2, PE_ROM_CAT_CLAP = 3,
  PE_ROM_CAT_HAT = 4, PE_ROM_CAT_RIDE = 5, PE_ROM_CAT_CRASH = 6, PE_ROM_CAT_TOM = 7,
  PE_ROM_CAT_PERC = 8, PE_ROM_CAT_SYNTH_PERC = 9, PE_ROM_CAT_REVERSE = 10, PE_ROM_CAT_SCRATCH = 11,
  PE_ROM_CAT_TONAL = 16, PE_ROM_CAT_CHORD = 17
} pe_rom_category;
/* Filter categories: 0 = off, 1 = low-pass, 2 = high-pass, 3 = band-pass. */

PE_API int32_t pe_table_count(int32_t table);
/* UTF-8, static storage, never NULL for valid indices ("" otherwise). */
PE_API const char* pe_table_name(int32_t table, int32_t index);
/* Category for OSC, FILTER and ROM tables; 0 for others. */
PE_API int32_t pe_table_category(int32_t table, int32_t index);

/* ---- v3 introspection (static data, any thread) -------------------------- */
/* Units of OSC EDIT 1/2 and FX P1/P2 (how a UI labels / quantizes 0..1). */
typedef enum {
  PE_UNIT_NORM = 0,         /* 0..1 plain                                        */
  PE_UNIT_BIPOLAR = 1,      /* 0..1 shown as -63..+63 (0.5 = centre)             */
  PE_UNIT_SEMITONES24 = 2,  /* 0..1 -> -24..+24 semitones                         */
  PE_UNIT_HARMONIC = 3,     /* 0..1 -> harmonic ratio 0.25..32 (quantized table)  */
  PE_UNIT_CHORD = 4,        /* 0..1 -> chord index 0..15 (pe_chord_name)          */
  PE_UNIT_VOICING = 5,      /* 0..1 -> voicing -3..+3                             */
  PE_UNIT_OCTAVES4 = 6,     /* 0..1 -> 0..+4 octaves                              */
  /* mirrored from the DSP ParamUnit (FX P1/P2 of v2.1/v3 types use these too) */
  PE_UNIT_NOTE_DIV = 7,     /* tempo-synced note division (quantized steps)       */
  PE_UNIT_TIME = 8,         /* free time (ms / s)                                 */
  PE_UNIT_FREQ = 9,         /* frequency (Hz)                                     */
  PE_UNIT_DB = 10,          /* level / gain in dB                                 */
  PE_UNIT_PERCENT = 11,     /* 0..100 %                                           */
  PE_UNIT_CENTS = 12        /* pitch in cents (bipolar)                           */
} pe_edit_unit;
/* Number of WAVE sub-selections of an oscillator model (0 = no WAVE selector;
 * PE_P_OSC_WAVE is then ignored). Drum-ROM models: number of drum ROM waves. */
PE_API int32_t pe_osc_wave_count(int32_t osc_type);
PE_API const char* pe_osc_wave_name(int32_t osc_type, int32_t wave);    /* "" if invalid */
/* Name of OSC EDIT 1 (which = 1, PE_P_OSC_EDIT) / EDIT 2 (which = 2,
 * PE_P_OSC_EDIT2) for a model; "" = unused by that model. */
PE_API const char* pe_osc_edit_name(int32_t osc_type, int32_t which);
PE_API int32_t pe_osc_edit_unit(int32_t osc_type, int32_t which);       /* pe_edit_unit */
PE_API const char* pe_chord_name(int32_t index);                        /* 16 chord forms */
/* Meaning of P1 (which = 1) / P2 (which = 2) of an FX slot type (PE_TABLE_MFX). */
PE_API const char* pe_fx_param_name(int32_t fx_type, int32_t which);
PE_API int32_t pe_fx_param_unit(int32_t fx_type, int32_t which);        /* pe_edit_unit */

/* ---- Part parameters (pe_set_part_param) -------------------------------- */
typedef enum {
  PE_P_OSC_TYPE = 0,      /* index into PE_TABLE_OSC                               */
  PE_P_LEVEL = 1,         /* 0..1   (0.8)                       motion             */
  PE_P_PAN = 2,           /* -1..1  (0)                         motion             */
  PE_P_PITCH = 3,         /* semitones -24..24 (0)              motion             */
  PE_P_GLIDE = 4,         /* 0..1 -> 0..500 ms                                     */
  PE_P_OSC_EDIT = 5,      /* 0..1 model dependent (0.5)         motion             */
  PE_P_FILTER_TYPE = 6,   /* index into PE_TABLE_FILTER                motion (T)  */
  PE_P_CUTOFF = 7,        /* 0..1 -> 20 Hz..20 kHz exp (1)      motion             */
  PE_P_RESONANCE = 8,     /* 0..1 (0.1)                         motion             */
  PE_P_EG_INT = 9,        /* -1..1 filter EG amount (0)         motion             */
  PE_P_MOD_TYPE = 10,     /* index into PE_TABLE_MOD                    motion (T)  */
  PE_P_MOD_DEPTH = 11,    /* -1..1 (v3: negative inverts the modulation) motion     */
  PE_P_MOD_SPEED = 12,    /* 0..1 (free: 0.05..20 Hz exp; synced types: 1/32..4 bars)  motion */
  PE_P_ATTACK = 13,       /* 0..1 -> 0..2 s exp                 motion             */
  PE_P_DECAY = 14,        /* 0..1 -> 5 ms..4 s exp (drums: 0.25x..4x natural)  motion */
  PE_P_AMP_EG = 15,       /* 0 = off (organ gate), 1 = on               motion (T)  */
  PE_P_MFX_SEND = 16,     /* 0 / 1: part feeds FX slot PE_P_FX_SELECT  motion (T)  */
  PE_P_IFX_ON = 17,       /* 0 / 1                                     motion (T)  */
  PE_P_IFX_TYPE = 18,     /* index into PE_TABLE_IFX                               */
  PE_P_IFX_EDIT = 19,     /* 0..1                               motion             */
  PE_P_MUTE = 20,         /* 0 / 1                                                 */
  PE_P_VOICE_ASSIGN = 21, /* 0 Mono1 (retrig), 1 Mono2 (legato), 2 Poly1 (4 voices,
                             oldest stolen), 3 Poly2 (4 voices, same note re-uses voice) */
  PE_P_MOTION_SEQ = 22,   /* 0 off, 1 smooth (interpolated), 2 trigger hold        */
  PE_P_SAMPLE_SLOT = 23,  /* -1 none, 0..PE_MAX_SAMPLES-1 (used by SAMPLE osc types) */
  PE_P_SAMPLE_GAIN = 24,  /* dB 0..12 (0)                                          */
  /* ---- v3 (appended). (T) = motion-capable with forced trigger hold: the value
   *      is latched at each step start whatever PE_P_MOTION_SEQ's mode is. */
  PE_P_OSC_WAVE = 25,     /* int 0..pe_osc_wave_count-1 (0)                        */
  PE_P_OSC_EDIT2 = 26,    /* 0..1 model dependent (0.5)         motion             */
  PE_P_DRIVE = 27,        /* 0..1 filter drive (0)              motion             */
  PE_P_MOD_DEST = 28,     /* -1 table default (v2), 0 pitch, 1 amp, 2 pan, 3 osc edit1,
                             4 osc edit2, 5 cutoff (-1)          motion (T)         */
  PE_P_MOD_SYNC = 29,     /* -1 table default (v2), 0 free, 1 tempo-sync (-1) motion (T) */
  PE_P_FINE_TUNE = 30,    /* cents -50..50 (0)                                     */
  PE_P_ROLL = 31,         /* 0/1 (0): each step plays PE_G_ROLL_TYPE hits motion (T) */
  PE_P_SWING_SW = 32,     /* 0/1 (1): part follows PE_G_SWING                      */
  PE_P_ACCENT_GROUP = 33, /* 0 none (v2), 1 drum accent part (16), 2 synth accent part (17) */
  PE_P_FX_SELECT = 34,    /* 0..PE_FX_SLOTS_MAX-1 (0 = legacy MFX slot): FX slot fed when
                             PE_P_MFX_SEND = 1; a slot >= PE_G_FX_SLOT_COUNT does not
                             exist: the part then plays dry          motion (T)       */
  PE_P_CHOKE_GROUP = 35,  /* 0 none, 1..8: a trigger fast-releases (3 ms) the other
                             members; same-frame triggers: the higher part index wins */
  PE_P_OUT_BUS = 36,      /* 0 main (FX, tube), 1 aux (dry; PAN = aux L/R)         */
  PE_P_GLIDE_MODE = 37,   /* 0 time (v2: GLIDE 0..1 -> 0..500 ms), 1 tempo-relative
                             (GLIDE 0..1 -> 0..2 steps)                              */
  PE_P_PART_KIND = 38,    /* 0 generic (v2), 1 drum, 2 synth: transpose (synth only),
                             master tune and pitch bend (not drum)                    */
  PE_P_BASE_NOTE = 39,    /* MIDI 0..127 (60): ribbon/slider centre note, roll-hold note */
  /* ---- v3.1 (appended) */
  PE_P_PART_LENGTH = 40,  /* 0 = follow the pattern (LENGTH / LAST_STEP), 1..128: the part
                             plays its own steps 0..n-1, one per pattern onset, free-running
                             from PLAY / pattern change (polymeter). Its motion follows. */
  PE_P_COUNT = 41
} pe_part_param;

/* ---- Global parameters (pe_set_global_param) ---------------------------- */
typedef enum {
  /* pattern-scoped (go to the edit target) */
  PE_G_BPM = 0,            /* 20..300 (120)                                        */
  PE_G_SWING = 1,          /* -0.75..0.75 fraction of a step odd steps are shifted  */
  PE_G_LENGTH = 2,         /* 1..PE_MAX_STEPS active steps (16); v3: bars*16        */
  PE_G_BEAT = 3,           /* 0 = 16th, 1 = 32nd, 2 = 8th triplet, 3 = 16th triplet */
  PE_G_PATTERN_LEVEL = 4,  /* 0..1 (0.8)                                           */
  PE_G_GROOVE_TYPE = 5,    /* index into PE_TABLE_GROOVE (0 = off)                 */
  PE_G_GROOVE_DEPTH = 6,   /* 0..1                                                 */
  PE_G_MFX_TYPE = 7,       /* index into PE_TABLE_MFX  (= FX slot 0 type)          */
  /* performance-scoped (always act directly on the engine) */
  PE_G_MFX_ON = 8,         /* 0 / 1  (touch pad engaged or held) (= FX slot 0 ON) */
  PE_G_MFX_X = 9,          /* 0..1                               (= FX slot 0 P1 live) */
  PE_G_MFX_Y = 10,         /* 0..1                               (= FX slot 0 P2 live) */
  PE_G_MASTER_LEVEL = 11,  /* 0..1 (0.8)                                           */
  PE_G_METRONOME = 12,     /* 0 off / 1 on (quarter-note click while playing) /
                              2 on, click on the aux bus only (v3)                  */
  PE_G_METRONOME_LEVEL = 13, /* 0..1 (0.5)                                         */
  PE_G_AUDIO_IN_THRU = 14, /* 0 / 1 monitor the input                              */
  PE_G_INPUT_GAIN = 15,    /* 0..4 linear (1)                                      */
  PE_G_ARP_ON = 16,        /* 0 / 1: live notes are gated by the arpeggiator        */
  PE_G_ARP_TYPE = 17,      /* index into PE_TABLE_ARP                              */
  PE_G_ARP_RATE = 18,      /* 0..1 (touch pad X) -> 1/4 .. 1/64 note, tempo-synced  */
  PE_G_ARP_GATE = 19,      /* 0..1 (touch pad Y) gate length                       */
  /* ---- v3 (appended) */
  /* pattern-scoped (go to the edit target) */
  PE_G_LAST_STEP = 20,     /* 1..16 (16): step s plays iff s < LENGTH && s%16 < LAST_STEP */
  PE_G_ROLL_TYPE = 21,     /* 2..4 hits per step (2)                               */
  PE_G_FX_CHAIN = 22,      /* 0 parallel, 1 slot1->2, 2 slot2->3, 3 slot1->2->3 (0).
                              Legacy alias (FX routing): writing it sets PE_FX_INPUT
                              of slots 1/2 in the same buffer (0: -1/-1, 1: 0/-1,
                              2: -1/1, 3: 0/1); slots 0, 3..7 are not touched. The
                              stored value is the last one written (not derived). */
  PE_G_ARP_SCALE_MASK = 23,/* 12-bit pitch-class mask (bit i = i semitones above the
                              centre note) as float; 4095 = chromatic (4095)        */
  PE_G_ARP_SPAN = 24,      /* slider range in octaves 1..4 (2)                     */
  /* performance-scoped (always act directly on the engine) */
  PE_G_TRANSPOSE = 25,     /* semitones -24..24 (0), parts with PART_KIND synth     */
  PE_G_MASTER_TUNE = 26,   /* cents -50..50 (0), parts with PART_KIND != drum       */
  PE_G_TUBE_ON = 27,       /* 0/1 (0 = bypass, v2 sound)                           */
  PE_G_TUBE_GAIN = 28,     /* 0..1 (0.3) drive into the tube stage (main bus, before
                              PATTERN_LEVEL and MASTER_LEVEL)                       */
  /* ---- dynamic FX slots (appended; ABI 3) */
  /* pattern-scoped (go to the edit target) */
  PE_G_FX_SLOT_COUNT = 29, /* 1..PE_FX_SLOTS_MAX (PE_FX_SLOTS = 3): slots 0..n-1 exist;
                              slots >= n are fully bypassed (not processed, no
                              output, parts selecting them play dry)               */
  /* ---- v3.1 (appended): performance-scoped */
  PE_G_FILL = 30,          /* 0/1 (0): FILL condition true (step conditions FILL / !FILL) */
  PE_G_COUNT = 31
} pe_global_param;

typedef enum { PE_TARGET_ACTIVE = 0, PE_TARGET_PENDING = 1 } pe_edit_target;
typedef enum { PE_COMMIT_NOW = 0, PE_COMMIT_AT_LOOP_END = 1 } pe_commit_mode;
typedef enum { PE_CAPTURE_INPUT = 0, PE_CAPTURE_RESAMPLE = 1 } pe_capture_source;

typedef struct pe_engine pe_engine;

/* ---- Lifecycle ----------------------------------------------------------- */
PE_API int32_t pe_abi_version(void);
PE_API pe_engine* pe_create(int32_t sample_rate);   /* headless; NULL on OOM */
PE_API void pe_destroy(pe_engine* e);
/* Opens + starts the default device. with_input != 0 opens a duplex device
 * (mic/line in for sampling, audio-in oscillator and thru). Builds without a
 * device (PE_NO_DEVICE, e.g. WebAssembly) return PE_ERR_DEVICE. */
PE_API int32_t pe_start_audio(pe_engine* e, int32_t with_input);
PE_API int32_t pe_stop_audio(pe_engine* e);
/* Offline / host-driven rendering. in_interleaved may be NULL (silence).
 * Both buffers are interleaved stereo float. Drains commands first.
 * Returns PE_ERR_STATE while the device is running. */
PE_API int32_t pe_render(pe_engine* e, const float* in_interleaved,
                         float* out_interleaved, int32_t frames);

/* ---- Commands: pattern data (go to the current edit target) -------------- */
PE_API int32_t pe_set_edit_target(pe_engine* e, int32_t target);
PE_API int32_t pe_commit_pending(pe_engine* e, int32_t mode);
PE_API int32_t pe_set_part_param(pe_engine* e, int32_t part, int32_t param, float value);
PE_API int32_t pe_set_global_param(pe_engine* e, int32_t param, float value);
/* Notes n0..n3: MIDI 0..127 or -1 (unused). Drums use only "on" (+ velocity).
 * velocity 0..1; gate in STEPS 0..128 (v3; v2: 0..1, >= 1 = tie):
 *   gate < 1  : notes released gate*step after the onset (v2 identical);
 *   gate >= 1 : notes held for `gate` steps of the playing timeline (hidden
 *               steps past LAST_STEP do not count). A note starting while such a
 *               long gate is still open (end >= onset; exactly 1.0 = up to the
 *               next onset, the v2 tie) plays LEGATO: no osc / EG / LFO
 *               retrigger (mono: pitch change, poly: repeated notes continue).
 * on = 0 clears the step. Accent parts 16/17: only `on` is used.
 * v3.1 step flags packed into `on` (0 = off, any other value = on):
 *   bits 0..7   chance: 1 = 100 %, 2..100 = (value - 1) % (1..99 %)
 *   bits 8..11  condition: 0 none, 1 1:2, 2 2:2, 3 1:3, 4 2:3, 5 3:3, 6 1:4, 7 2:4,
 *               8 3:4, 9 4:4 (A:B = plays in loop A of every B), 10 1ST, 11 !1ST,
 *               12 FILL, 13 !FILL (PE_G_FILL)
 *   bits 12..15 micro timing, signed -8..7 in 1/16 step (late > 0); v2 callers
 *               pass 1 (= 100 %, no condition, on the grid). */
PE_API int32_t pe_set_step(pe_engine* e, int32_t part, int32_t step, int32_t on,
                           int32_t n0, int32_t n1, int32_t n2, int32_t n3,
                           float velocity, float gate);
/* Motion sequence value for a motion-capable part param at a step.
 * value NaN clears that point (the one place where NaN is a valid argument).
 * Accent parts 16/17: PE_P_LEVEL only (always trigger hold = accent strength).
 * (T) params (see the enum) are always trigger hold and play whenever data
 * exists; v2 params keep the v2 rule (PE_P_MOTION_SEQ != 0).
 * Motion-capable params are marked "motion" above.
 * Playback only when the part's PE_P_MOTION_SEQ != 0. Smooth: linear
 * interpolation between consecutive defined points (wrapping); Trigger hold:
 * value latched at each step start. */
PE_API int32_t pe_set_motion(pe_engine* e, int32_t part, int32_t param, int32_t step, float value);
PE_API int32_t pe_clear_motion(pe_engine* e, int32_t part);   /* part -1 = all (0..17) */
/* Master-FX motion: on (-1 = no data, 0, 1), x/y (NaN = no data). Played back
 * (smooth) whenever data exists, overriding the live values unless the user
 * currently touches the pad (PE_G_MFX_ON set live wins while touching). */
PE_API int32_t pe_set_mfx_motion(pe_engine* e, int32_t step, int32_t on, float x, float y);  /* = FX slot 0 */
PE_API int32_t pe_clear_mfx_motion(pe_engine* e);                                          /* = FX slot 0 */
PE_API int32_t pe_clear_pattern(pe_engine* e);  /* steps + motion + defaults */

/* ---- Commands: performance ----------------------------------------------- */
PE_API int32_t pe_play(pe_engine* e);           /* reset + play from step 0 (also when paused) */
PE_API int32_t pe_stop(pe_engine* e);           /* stop + release voices */
PE_API int32_t pe_note_on(pe_engine* e, int32_t part, int32_t note, float velocity);
PE_API int32_t pe_note_off(pe_engine* e, int32_t part, int32_t note); /* -1 = all of part */
PE_API int32_t pe_all_notes_off(pe_engine* e);
/* Step jump: bitmask of held steps (bit i = step i, 64 bits as lo/hi). While
 * non-zero and playing, the sequencer loops over the set steps in ascending
 * order at the normal step rate; 0 resumes normal playback at the next step.
 * v2 form: sets steps 0..63 and clears 64..127. */
PE_API int32_t pe_set_step_jump(pe_engine* e, int32_t mask_lo, int32_t mask_hi);

/* ============================================================================
 * v3 additions
 * ========================================================================== */

/* ---- FX slots (pattern data -> edit target, except PE_FX_ON = performance) --
 * PE_FX_SLOTS_MAX (8) preallocated slots, PE_G_FX_SLOT_COUNT (default 3) of
 * them exist in a pattern; each one master-FX instance (type from
 * PE_TABLE_MFX, P1, P2, on, input).
 * Slot 0 IS the v2 master FX: PE_G_MFX_TYPE = slot 0 type, PE_G_MFX_ON/X/Y =
 * slot 0 ON/P1/P2 (performance values, as in v2), pe_set_mfx_motion = slot 0
 * motion. Defaults: slot 0 type 0, P1/P2 0.5, OFF (v2); slots 1..7 type 0,
 * P1/P2 0.5, ON, input -1. A part with PE_P_MFX_SEND = 1 feeds slot
 * PE_P_FX_SELECT.
 * Routing (PE_FX_INPUT, pattern data): -1 = the slot's input is its own send
 * bus (parts) only; k (0..slot-1) = own send bus + slot k's output (chain).
 * Only LOWER slots can be inputs, so cycles are impossible by construction
 * (a UI reorder maps to index changes). A slot whose output is the input of
 * another existing slot is not summed into the main bus; every other existing
 * slot's output is (fan-out allowed: several slots may take the same input).
 * Slots are processed in index order 0..n-1 each block (no allocation).
 * Idle slots: a slot that no part routes to (PE_P_MFX_SEND + FX_SELECT),
 * directly or through its input chain, and whose input and output have been
 * exactly silent for 3.2 s, is parked (not processed, 0 CPU) until a part
 * routes to it or signal reaches its input again; it then restarts from a
 * clean modulator state (LFO phases, smoothers at their targets). Routed
 * slots always run (v3 behaviour: existing projects render bit-identically). Not for ON slots of the capture types (Roll, Freeze, Pump,
 * Beat Slicer, Bit Rush, Tape Stop, Vinyl Brake). The restart happens exactly at
 * the first non-silent input frame. Legacy PE_G_FX_CHAIN is an alias (see the enum). */
typedef enum {
  PE_FX_TYPE = 0, PE_FX_P1 = 1, PE_FX_P2 = 2, PE_FX_ON = 3,
  PE_FX_INPUT = 4      /* -1 parts, 0..slot-1 slot output (rounded; others rejected) */
} pe_fx_param;
PE_API int32_t pe_set_fx_param(pe_engine* e, int32_t slot, int32_t param, float value);
/* Motion per slot (0..PE_FX_SLOTS_MAX-1): on (-1 = no data, 0, 1), p1/p2 (NaN = no data); always
 * smooth, overrides the slot's values while data exists (slot 0: unless the
 * pad is touched, v2 rule). */
PE_API int32_t pe_set_fx_motion(pe_engine* e, int32_t slot, int32_t step, int32_t on, float p1, float p2);
PE_API int32_t pe_clear_fx_motion(pe_engine* e, int32_t slot);      /* -1 = all slots */
/* Effective (motion-applied) slot value, updated per audio block (any thread).
 * slot 0..PE_FX_SLOTS_MAX-1, param 0..PE_FX_INPUT (INPUT: active pattern's). */
PE_API float   pe_get_live_fx(pe_engine* e, int32_t slot, int32_t param);
/* Bit s = slot s was processed in the last audio block (0 = parked idle slot
 * or slot >= PE_G_FX_SLOT_COUNT). Any thread. */
PE_API int32_t pe_get_fx_running_mask(pe_engine* e);

/* ---- Transport ------------------------------------------------------------- */
PE_API int32_t pe_pause(pe_engine* e);    /* stop the clock, keep position, release voices */
PE_API int32_t pe_resume(pe_engine* e);   /* continue from the paused position (stopped:
                                             same as pe_play)                             */
/* 0 stopped, 1 playing, 2 paused (as last commanded, like pe_is_playing). */
PE_API int32_t pe_get_transport_state(pe_engine* e);
/* Step jump over all 128 steps: m0 = steps 0..31 (bit i = step i), m1 = 32..63,
 * m2 = 64..95, m3 = 96..127. */
PE_API int32_t pe_set_step_jump128(pe_engine* e, uint32_t m0, uint32_t m1, uint32_t m2, uint32_t m3);

/* ---- Performance ------------------------------------------------------------ */
/* Manual roll: while on, the part retriggers PE_G_ROLL_TYPE times per step
 * (grid-aligned while playing, free-running from the press while stopped) at
 * PE_P_BASE_NOTE, velocity 1. */
PE_API int32_t pe_roll_hold(pe_engine* e, int32_t part, int32_t on);
/* Ribbon arpeggiator (one per part, independent of the gate arp):
 *  touching 1 = auto-play the part, 0 = stop (sounding note released).
 *  Synth parts: one note per pattern step (PE_G_BEAT rate); position 0..1 =
 *    gate 5..100 % of a step; slider 0..1 = pitch: index into the notes of
 *    PE_G_ARP_SCALE_MASK over PE_G_ARP_SPAN octaves around PE_P_BASE_NOTE
 *    (span 1: base..base+12, 2: base-12..base+12, 3: -12..+24, 4: -24..+24).
 *  Drum parts (PART_KIND drum, or a drum-category model): position 0..1 picks
 *    the retrigger resolution 1/4, 1/8, 1/8T, 1/16, 1/16T, 1/32; note = base note.
 *  retrigger 1: a touch (0 -> 1 transition) restarts the note clock and plays
 *    at once; 0: the clock stays on the transport grid (next grid point).
 *  Calls while touching only update position / slider. Ribbon notes appear in
 *  the event FIFO as PE_OUT_ARP_NOTE_ON/OFF. */
PE_API int32_t pe_ribbon(pe_engine* e, int32_t part, int32_t touching, float position,
                         float slider, int32_t retrigger);
/* Pitch bend in semitones -12..12 (smoothed, ~5 ms), parts with PART_KIND != drum. */
PE_API int32_t pe_pitch_bend(pe_engine* e, int32_t part, float semitones);

/* ---- Timed events (song events, position note offset / tempo) ---------------
 * Go to the current EDIT TARGET buffer and fire, sample-accurately, while that
 * buffer is the ACTIVE pattern and playing, at loop-relative tick `tick`
 * (PE_PPQN per quarter note on the unswung grid of the PLAYED steps: a 16th
 * step = 24 ticks, 32nd = 12, 8T = 32, 16T = 16; hidden steps take no time).
 * Ticks >= the loop length never fire. Events at the same tick fire in
 * insertion order, BEFORE the step data of that instant (event data wins).
 *   type                 part        param             value        value2
 *   PE_EV_NOTE_ON        0..15       note              velocity     -
 *   PE_EV_NOTE_OFF       0..15       note (-1 = all)   -            -
 *   PE_EV_PART_PARAM     0..17       pe_part_param     value        -
 *   PE_EV_GLOBAL_PARAM   -           pe_global_param   value        -
 *   PE_EV_MUTE           0..15       -                 0/1          -
 *   PE_EV_RIBBON         0..15       bit0 touching,    position     slider
 *                                    bit1 retrigger
 *   PE_EV_FX_PARAM       slot 0..7   pe_fx_param       value        -
 *   PE_EV_ROLL_HOLD      0..15       -                 0/1          -
 *   PE_EV_PITCH_BEND     0..15       -                 semitones    -
 * Param events act like live commands on the ACTIVE pattern (they are not
 * written to the pending buffer). Capacity PE_MAX_TIMED_EVENTS per buffer
 * (PE_ERR_STATE from the engine is not observable: overflowing events are
 * dropped and counted in pe_get_dropped_commands). */
typedef enum {
  PE_EV_NOTE_ON = 0, PE_EV_NOTE_OFF = 1, PE_EV_PART_PARAM = 2, PE_EV_GLOBAL_PARAM = 3,
  PE_EV_MUTE = 4, PE_EV_RIBBON = 5, PE_EV_FX_PARAM = 6, PE_EV_ROLL_HOLD = 7, PE_EV_PITCH_BEND = 8,
  PE_EV_COUNT = 9
} pe_event_type;
PE_API int32_t pe_add_timed_event(pe_engine* e, int32_t tick, int32_t type, int32_t part,
                                  int32_t param, float value, float value2);
PE_API int32_t pe_clear_timed_events(pe_engine* e);   /* edit target buffer */

/* ---- Output event FIFO (audio -> main, lock-free SPSC, 8192 entries) -------
 * For MIDI out and arp/ribbon recording. frame = absolute engine frame
 * (pe_get_frames_rendered timeline) of the event; tick = loop tick at that
 * frame (-1 when not playing); step = sequencer step (-1 live / ribbon / arp).
 * velocity 1..127 with the accent gain applied (0 for note off).
 * Layout (24 bytes, 8-byte aligned, identical in wasm32): frame @0, tick @8,
 * type @12, part @13, note @14, velocity @15, step @16, reserved @18, pad @20. */
typedef enum {
  PE_OUT_NOTE_ON = 0, PE_OUT_NOTE_OFF = 1, PE_OUT_ARP_NOTE_ON = 2, PE_OUT_ARP_NOTE_OFF = 3,
  PE_OUT_LOOP_START = 4, PE_OUT_BPM_SCAN_DONE = 5
} pe_out_event_type;
typedef struct {
  int64_t frame;
  int32_t tick;
  uint8_t type;      /* pe_out_event_type */
  uint8_t part;
  uint8_t note;
  uint8_t velocity;  /* accent applied */
  int16_t step;
  int16_t reserved;  /* LOOP_START: loop count & 0x7fff; BPM_SCAN_DONE: 1 ok, 0 failed */
} pe_out_event;
/* Pops up to max events (oldest first); returns the count. Single consumer. */
PE_API int32_t pe_poll_events(pe_engine* e, pe_out_event* out, int32_t max);
PE_API int32_t pe_get_dropped_events(pe_engine* e);     /* FIFO overflows since create */
PE_API int32_t pe_get_current_tick(pe_engine* e);       /* loop-relative tick, -1 stopped */

/* ---- Auto BPM scan (incremental, audio thread, on the audio input) ---------- */
PE_API int32_t pe_bpm_scan_start(pe_engine* e, float seconds);   /* 4..16 (8)           */
PE_API int32_t pe_bpm_scan_cancel(pe_engine* e);
PE_API int32_t pe_get_bpm_scan_state(pe_engine* e);  /* 0 idle 1 scanning 2 done 3 failed */
PE_API float   pe_get_bpm_scan_result(pe_engine* e); /* BPM (70..180 folded), NaN if none */
PE_API float   pe_get_bpm_scan_confidence(pe_engine* e);         /* 0..1                */

/* ---- Built-in ROM (main thread) --------------------------------------------
 * PE_TABLE_ROM lists the procedural "Pulse ROM" waves (names/categories).
 * pe_rom_generate renders waves [first, first+count) on the calling thread
 * (deterministic; allocates) and publishes them to sample slots
 * PE_ROM_SLOT_BASE+i; returns the number of waves published or a negative
 * pe_result. Externally supplied ROM waves use pe_sample_alloc / commit /
 * set_points / free with slot PE_ROM_SLOT_BASE+i. */
PE_API int32_t pe_rom_generate(pe_engine* e, int32_t first, int32_t count);
PE_API int32_t pe_rom_state(pe_engine* e, int32_t index);     /* 0 missing, 1 ready */

/* ---- Multi-out render ---------------------------------------------------------
 * Like pe_render, but writes 4 interleaved channels: mainL mainR auxL auxR.
 * The aux bus (PE_P_OUT_BUS = 1 parts, metronome mode 2) bypasses FX and tube,
 * gets the master/pattern level and its own limiter. pe_render (stereo) mixes
 * the aux bus into the main output instead. */
PE_API int32_t pe_render_multi(pe_engine* e, const float* in_interleaved, float* out4, int32_t frames);

/* ---- Built-in ROM: stateless render (any thread, reentrant)
 * Not real-time safe (may allocate). For hosts that render ROM waves off the
 * audio/command thread (web: a Worker
 * at 32 kHz) and load them with pe_sample_alloc/commit/set_points into slot
 * PE_ROM_SLOT_BASE+index. info (may be NULL) receives {frames, channels,
 * loop_start (-1 none), root_note}. Returns frames written or a negative
 * pe_result. */
PE_API int32_t pe_rom_max_frames(int32_t index, int32_t sample_rate);
PE_API int32_t pe_rom_render(int32_t index, int32_t sample_rate, float* out, int32_t max_frames, int32_t* info);

/* ============================================================================
 * Wire formats v1 (docs/PERFORMANCE.md "Wire formats"; additive to ABI 3)
 * ========================================================================== */
#define PE_WIRE_VERSION 1
#define PE_PATTERN_BLOB_VERSION 1
#define PE_PATTERN_BLOB_MINOR 1            /* 1: FX n <= 8, section 8 FX_ROUTING (header
                                              version stays 1: older blobs load as is) */
#define PE_PATTERN_BLOB_MAGIC 0x31504250u  /* "PBP1" little-endian              */
#define PE_BLOB_MAX_BYTES (1 << 20)
#define PE_MAX_WATCH 64
#define PE_READOUT_HEADER_WORDS 64
#define PE_READOUT_MAX_WORDS (PE_READOUT_HEADER_WORDS + PE_MAX_WATCH)
/* Watch pseudo-parts (pe_set_watch): part PE_WATCH_FX_BASE + slot (0..7) with
 * param 0..PE_FX_INPUT = pe_get_live_fx(slot, param), PE_WATCH_FX_RUNNING =
 * 1 if the slot was processed in the last block (else 0). */
#define PE_WATCH_FX_BASE 32
#define PE_WATCH_FX_RUNNING 5
#define PE_BATCH_HOST_RECORD 1             /* pe_cmd_batch: stopped at op >= 0xFF00 */

/* Binary command batch opcodes (stable; append only). */
typedef enum {
  PE_OP_NOP = 0, PE_OP_SET_EDIT_TARGET = 1, PE_OP_COMMIT_PENDING = 2, PE_OP_SET_PART_PARAM = 3,
  PE_OP_SET_GLOBAL_PARAM = 4, PE_OP_SET_STEP = 5, PE_OP_SET_MOTION = 6, PE_OP_CLEAR_MOTION = 7,
  PE_OP_SET_MFX_MOTION = 8, PE_OP_CLEAR_MFX_MOTION = 9, PE_OP_CLEAR_PATTERN = 10, PE_OP_PLAY = 11,
  PE_OP_STOP = 12, PE_OP_NOTE_ON = 13, PE_OP_NOTE_OFF = 14, PE_OP_ALL_NOTES_OFF = 15,
  PE_OP_SET_STEP_JUMP = 16, PE_OP_SAMPLE_SET_POINTS = 17, PE_OP_SAMPLE_FREE = 18, PE_OP_SET_FX_PARAM = 19,
  PE_OP_SET_FX_MOTION = 20, PE_OP_CLEAR_FX_MOTION = 21, PE_OP_PAUSE = 22, PE_OP_RESUME = 23,
  PE_OP_SET_STEP_JUMP128 = 24, PE_OP_ROLL_HOLD = 25, PE_OP_RIBBON = 26, PE_OP_PITCH_BEND = 27,
  PE_OP_ADD_TIMED_EVENT = 28, PE_OP_CLEAR_TIMED_EVENTS = 29, PE_OP_BPM_SCAN_START = 30,
  PE_OP_BPM_SCAN_CANCEL = 31, PE_OP_SET_WATCH = 32, PE_OP_PATTERN_BLOB = 33,
  PE_OP_COUNT = 34,
  /* host records (never executed by the engine) */
  PE_OP_HOST_SEQ = 0xFF01, PE_OP_HOST_FENCE = 0xFF02, PE_OP_HOST_WRAP = 0xFF03
} pe_opcode;

/* Pattern blob section ids. */
typedef enum {
  PE_BLOB_GLOBALS = 1, PE_BLOB_PART_PARAMS = 2, PE_BLOB_STEPS = 3, PE_BLOB_MOTION = 4,
  PE_BLOB_FX = 5, PE_BLOB_FX_MOTION = 6, PE_BLOB_EVENTS = 7,
  PE_BLOB_FX_ROUTING = 8   /* minor 1 */
} pe_blob_section;

PE_API int32_t pe_wire_version(void);
PE_API int32_t pe_pattern_blob_version(void);
PE_API int32_t pe_pattern_blob_minor(void);      /* PE_PATTERN_BLOB_MINOR */
/* Executes a batch of binary command records in order (command thread).
 * *consumed (may be NULL) = bytes fully handled. Returns PE_OK (all done),
 * PE_BATCH_HOST_RECORD (stopped in front of a host record at *consumed),
 * PE_ERR_QUEUE_FULL (record at *consumed not applied; retry after the next
 * audio block) or PE_ERR_INVALID_ARG (framing error at *consumed). Records
 * the target function rejects are skipped and counted (readout word 17). */
PE_API int32_t pe_cmd_batch(pe_engine* e, const uint8_t* data, int32_t len, int32_t* consumed);
/* Loads a whole pattern (blob v1) into PE_TARGET_ACTIVE / PE_TARGET_PENDING
 * (independent of pe_set_edit_target), ordered with the other commands.
 * Parsed and validated on the calling (command) thread into a preallocated
 * staging pattern (all-or-nothing); the audio thread swaps it in (PENDING:
 * O(1)) or copies it like PE_COMMIT_NOW (ACTIVE). PE_ERR_QUEUE_FULL: no free
 * staging pattern / queue full, retry after the next audio block. */
PE_API int32_t pe_load_pattern_blob(pe_engine* e, const uint8_t* data, int32_t len, int32_t target);
/* Readout watch list: count (0..PE_MAX_WATCH) pairs {part 0..17, param 0..39}
 * or {PE_WATCH_FX_BASE + slot, 0..PE_WATCH_FX_RUNNING}.
 * Same thread as pe_read_state. */
PE_API int32_t pe_set_watch(pe_engine* e, const int32_t* pairs, int32_t count);
/* Writes the readout block (layout: docs/PERFORMANCE.md W3) as 32-bit words
 * (int32 / float32 per word); returns the words written (64 + watch count) or
 * PE_ERR_INVALID_ARG if capacity_words is too small. */
PE_API int32_t pe_read_state(pe_engine* e, void* out, int32_t capacity_words);

/* ---- Main-thread: samples ------------------------------------------------ */
/* Allocates a buffer for slot (frames * channels floats, channels 1 or 2) and
 * returns a pointer the caller fills (interleaved). The sample is NOT audible
 * until pe_sample_commit. Returns NULL on error. Replaces any previous
 * uncommitted allocation for that slot. */
/* slot: 0..PE_MAX_SAMPLES-1 (user) or PE_ROM_SLOT_BASE..PE_ROM_SLOT_BASE+PE_MAX_ROM_WAVES-1 (ROM, v3);
 * the same slot ranges apply to pe_sample_commit / set_points / free. */
PE_API float* pe_sample_alloc(pe_engine* e, int32_t slot, int32_t frames,
                              int32_t channels, int32_t sample_rate);
/* Publishes the allocated buffer to the audio thread (old one is retired). */
PE_API int32_t pe_sample_commit(pe_engine* e, int32_t slot);
/* Frame positions; loop_start -1 = no loop; root_note MIDI (60). */
PE_API int32_t pe_sample_set_points(pe_engine* e, int32_t slot, int32_t start,
                                    int32_t end, int32_t loop_start, int32_t root_note);
PE_API int32_t pe_sample_free(pe_engine* e, int32_t slot);
/* Frees buffers retired by the audio thread. Call periodically (e.g. 1 Hz). */
PE_API int32_t pe_collect_garbage(pe_engine* e);

/* ---- Main-thread: capture (sampling / resampling) ------------------------ */
/* Starts recording up to max_frames (channels 1 or 2) from the input or the
 * master output. Allocates on the calling thread. */
PE_API int32_t pe_capture_start(pe_engine* e, int32_t source, int32_t channels, int32_t max_frames);
PE_API int32_t pe_capture_stop(pe_engine* e);
/* Copies up to max_frames captured frames (interleaved, channels as started)
 * into out; valid after capture stopped (or reached max). Returns frames copied
 * or a negative pe_result. */
PE_API int32_t pe_capture_read(pe_engine* e, float* out, int32_t max_frames);

/* ---- Readout (any thread, lock-free) ------------------------------------- */
PE_API int32_t pe_is_playing(pe_engine* e);
PE_API int32_t pe_get_current_step(pe_engine* e);        /* -1 when stopped */
PE_API int32_t pe_get_loop_count(pe_engine* e);          /* completed loops since play */
PE_API int32_t pe_get_pending_state(pe_engine* e);       /* 1 = commit waiting for loop end */
PE_API float pe_get_part_level(pe_engine* e, int32_t part);  /* decaying peak 0..1 */
PE_API float pe_get_master_level(pe_engine* e);
PE_API float pe_get_input_level(pe_engine* e);
/* Effective (motion-applied) value of a motion-capable part param; for knob
 * animation. Updated once per audio block. */
PE_API float pe_get_live_param(pe_engine* e, int32_t part, int32_t param);  /* part 0..17 */
PE_API float pe_get_live_global(pe_engine* e, int32_t param);   /* MFX_ON/X/Y effective, others current */
PE_API int32_t pe_get_capture_frames(pe_engine* e);      /* frames captured so far */
PE_API int32_t pe_get_capture_state(pe_engine* e);       /* 0 idle, 1 recording, 2 done */
PE_API int64_t pe_get_frames_rendered(pe_engine* e);
PE_API int32_t pe_get_dropped_commands(pe_engine* e);

#ifdef __cplusplus
}
#endif
#endif /* PULSE_ENGINE_H */
