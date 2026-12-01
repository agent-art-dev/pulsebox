# Pulsebox — composition guide for agents

Pulsebox is a software groovebox: **16 parts**, patterns of **1–8 bars × 16 steps**, 256 pattern
slots (A01–D64), a per-part synth/drum voice with filter, modulation and insert FX, **1–8 FX slots**
per pattern (slot 1 = the master effect with the X/Y touch pad) and **songs** (block playlists).
You cannot hear — so **render and read the analysis** after changes.

All tool inputs are **strict**: an unknown field is an error that names the field you probably
meant (`unknown field 'index' — did you mean 'pattern'?`), never silently ignored.

## 1. Conventions

| Thing | Convention |
|---|---|
| Notes | Name + octave, **MIDI 60 = C4** (middle C). `C#3`, `Db3`, `Bb1`, or MIDI numbers. Bass lives around C1–C3 (24–48), chords C3–C5, leads C4–C6. |
| Steps | **0-based**, 0..127. Step 0 = bar 1 beat 1, step 4 = beat 2, step 16 = bar 2. |
| Bars | 1..8 (1-based) in `bar` / `bars` arguments. |
| Pattern slots | 0..255 (0-based; A01 = 0, B01 = 64). Most tools default to the current pattern. |
| Gate | in **steps**: < 1 ends inside the step, ≥ 1 holds the note that long (legato into the next note); `-` in grids = tie. |
| Songs | slots 0..63 (`S01`…`S64`) or by name; files in `songs/<slug>/` of the workspace. |
| Parts | 0..15 or by name/role (`"kick"`, `"hats"`, `"bass"`). Default kit: 0 KICK, 1 SNARE, 2 CLAP, 3 C.HAT, 4 O.HAT, 5 TOM, 6 PERC, 7 CYMBAL, 8 RIM, 9 SHAKER, 10 BASS, 11 LEAD, 12 PAD, 13 CHORD, 14 PLUCK, 15 FX. |
| Names | Sounds/effects/grooves are chosen **by name, fuzzy** (`"kick punch"`, `"lpf 24"`, `"reverb hall"`). Unknown → suggestions. `list_sounds` shows everything. |

## 2. Step notation (`write_steps`, `get_pattern`)

**Character grid** — drums and rhythms, one char per step:

```
X  loud (velocity 1.0)     x  normal (0.8)     o  soft/ghost (0.45)
.  off                     -  tie (previous note keeps sounding)
|  and spaces are ignored — use them to mark bars/beats
```

`"x...x...x...x..."` four-on-the-floor · `"....x.......x..."` backbeat (snare/clap on 2 and 4) ·
`"..x...x...x...x."` off-beat hats · `"x.xxx.xxx.xxx.xx"` busy 16th hats (add `o` for ghosts).
A grid shorter than the pattern is **repeated**; a grid longer than the pattern **extends** it
(up to 8 bars). `bar: 2` starts writing at bar 2. Grid writes replace the covered range unless
`merge: true`.

Melodic parts with a char grid take notes from `notes` (one per hit, cycling) or `note`:
`{part:"bass", grid:"x..x..x.x..x..x.", notes:["A1","A1","C2","G1"]}`.

**Token grid** — melodies and chords, one whitespace-separated token per step:

```
A1  F#2  60        a note             C3+Eb3+G3   a chord (max 4 notes)
A1^ loud  A1_ soft  A1@0.6 explicit velocity
.  off    -  tie    |  bar line (ignored)
```

`"A1 . A1 . C2 - . A1 | G1 . G1 . E1 - . G1"` — `get_pattern` prints melodic parts in exactly
this format, so you can copy, edit and write back.

**Ties**: `x---` = one note held for 4 steps (on a mono part with glide, a tie into a different
note slides). Gate (`gate`, 0.02–1) is the note length as a fraction of one step for non-tied hits.

**Step lists** for surgical edits: `steps:[{step:14, notes:["E2"], velocity:1}, {step:15, on:false}]`.

## 3. Chords (`write_chords`)

`"Am7 | Fmaj7 | C | G"` (one chord per bar) · `"Am7 Em7 | F G"` (two per bar) · `"Dm7 G7 Cmaj7 %"`
(no bars → one per bar, `%` repeats) · slash chords `"C/E"` · roman numerals relative to the
pattern key `"i VI III VII"`. Qualities: maj, m, 7, maj7, m7, m7b5, dim, dim7, aug, sus2, sus4,
7sus4, 6, m6, 9, m9, maj9, add9, madd9, 11, m11, 13, 5. Max 4 notes per step (extensions replace
the 5th). Voiced from `baseNote` (default C3) with voice leading.

`rhythm`: `"sustain"` (default) or a per-bar grid: house stabs `"..x...x...x...x."`, pumping
eighths `"x.x.x.x.x.x.x.x."`, reggae skank `"....x.......x..."`. `bassPart:"bass"` writes the roots
as a bassline (from `bassBaseNote`, default C2) with `bassRhythm`.

## 4. Sound parameters in plain units (`set_part_sound`)

| Param | Meaning | Accepts |
|---|---|---|
| `level` | part volume | 0..1 or `"-6dB"` (0.8 ≈ -1.9 dB default) |
| `pan` | stereo position | -1..1 or `"L30"`, `"R50"`, `"C"` |
| `pitch` | transpose | semitones -24..24 (`"+12st"`) — drums: tune |
| `glide` | portamento (mono parts) | `"60ms"` (0..500 ms) |
| `oscEdit` | timbre knob, model dependent: pulse width, detune (supersaw), FM index, fold amount, drum tone/snap | 0..1 |
| `filter` (name) + `cutoff` | filter type and frequency | `"lpf 24"`; cutoff `"800Hz"`, `"2.5kHz"` (20 Hz..20 kHz) |
| `resonance` | filter peak | 0..1 (0.7+ squelchy, 0.9 self-oscillating) |
| `egInt` | filter envelope amount (uses attack/decay) | -1..1 (0.3–0.6 = classic pluck/acid) |
| `modulation` (name) + `modDepth` / `modSpeed` | LFO/EG modulation (`"lfo tri > cutoff"`, `"sync saw > cutoff"`, `"eg > pitch down"`) | depth 0..1; speed 0..1 or `"2Hz"` (free LFO); synced types: 0 = 4 bars … 1 = 1/32 bar |
| `attack` | amp attack | `"5ms"`…`"2s"` |
| `decay` | synth: decay/release `"5ms"`…`"4s"`; drums: multiple of natural length `"x0.5"`…`"x4"` | |
| `ampEg` | off = organ-style gate (sustain while the gate is open) | true/false |
| `voiceAssign` | `mono1` retrigger, `mono2` legato (glide on ties/overlaps), `poly1`/`poly2` 4 voices — **chords need poly** (set automatically when you write chords) | |
| `insertFx` (name) + `ifxEdit` | per-part effect: distortion/overdrive/fuzz (drive), bitcrusher, compressor/punch, EQ tilt, lo/hi cut, chorus/flanger/phaser, ring mod, tremolo, auto-pan, stutter, talk box | ifxEdit 0..1 |
| `mfxSend` | route part through the master effect | true/false (default kit: synths on, drums off) |
| `mute` | | true/false |

The **master effect** (MFX) is set per pattern: `update_pattern {mfx:"reverb hall", mfxOn:true, mfxX:0.35, mfxY:0.3}`.
It is only audible **while on**: `mfxOn:true` stores "on" in the pattern (MFX motion at step 0).
X/Y meanings (see `list_sounds {category:"mfx"}`): delays X = time (tempo-synced 1/32..1/2), Y = feedback;
reverbs X = decay, Y = wet; filter sweeps X = cutoff, Y = resonance; Lo-Fi X = rate, Y = bits;
Roll X = slice length, Y = mix; Pump X = release, Y = depth (sidechain-style ducking). Only parts
with `mfxSend` on are processed (whole-bus types like filters/lo-fi affect the send bus).

## 5. Motion (`write_motion`)

Per-step automation of: level, pan, pitch, oscEdit, cutoff, resonance, egInt, modDepth, modSpeed,
attack, decay, mfxSend, ifxOn, ifxEdit — or the MFX pad (`target:"mfx"`, param `x`/`y`/`on`).
Curves: `linear`, `exp` (natural for filter opens), `log`, `sine`/`triangle` (`cycles`), `square`, `random`.
`{target:"bass", param:"cutoff", curve:{from:"250Hz", to:"2kHz", shape:"exp", start:0, end:63}}` — a
4-bar filter build. `{target:"mfx", param:"y", points:[{step:0,value:0},{step:60,value:0.7}]}` — delay
feedback rising into a transition. Smooth mode interpolates (wrapping at the loop end); `hold` latches.

## 6. Genre recipes (starting points — then make them yours)

**House / deep house — 120–126 BPM, swing 0.05–0.15, minor keys (A, F, G minor)**
- kick `x...x...x...x...` (Kick Deep/Punch, level 0.9); clap/snare `....x.......x...`;
  closed hat `..x...x...x...x.` (+ ghost `o` 16ths in bar 2); open hat `..x...x...x...x.` *or* on the off-beat with the closed hat on 16ths; shaker 16ths at low level, pan R30.
- bass: saw/sub saw, LPF 24 ~300–500 Hz, res 0.3, egInt 0.4, decay 200 ms, mono2; off-beat or syncopated:
  `{grid:"..x...x...x..x.x"}` roots of the chords.
- chords: `"Am7 | Fmaj7 | Dm7 | Em7"`, rhythm `"..x...x...x...x."` or `"x..x..x...x..x.."`, saw/pulse, LPF 1.5–3 kHz, decay 250 ms, mfxSend on; MFX Reverb Room/Hall X 0.3 Y 0.25 or Delay X 0.6 Y 0.3.
- groove "House Push" depth 0.5 for shuffle.

**Techno — 128–138 BPM, little swing, minor/phrygian, sparse harmony**
- kick `X...x...x...x...` (Kick Hard/Distorted) with Punch/Compressor IFX; hats 16ths with accents
  `x.x.X.x.x.x.X.x.` closed hat decay x0.5; open hat off-beats; rim/perc syncopations `..x..x....x..x..`.
- rumble/bass: sine or saw on 16ths `.xxx.xxx.xxx.xxx` at one note (e.g. F1), LPF 24 200 Hz, decay 120 ms.
- motion: resonant sweep `{param:"cutoff", curve:{from:"200Hz", to:"4kHz", shape:"sine", cycles:1}}` on a stab/acid part (acid: saw, LPF 24, res 0.8, egInt 0.6, decay 150 ms, mono2 with ties + glide 50 ms).
- MFX Delay (X 0.6 ≈ 3/16), Y 0.35; or Pump for ducking.

**Hip-hop / boom bap — 85–95 BPM, swing 0.2–0.35 or groove "Hip-Hop"/"Laid-back"**
- kick `x......x..x.....` / snare `....x.......x...` (Snare Fat, decay x1.2), hats 8ths `x.x.x.x.x.x.x.x.` with `o` ghosts; perc/rim sparse.
- bass: sine/sub saw, long notes with ties, `A1 - - . . . A1 . C2 - - - . . G1 .`; keys/pad: m7/m9 chords sustained, LPF ~1.5 kHz, Lo-Fi IFX (Bitcrusher, edit 0.3) or MFX Lo-Fi.
- trap variant (130–150 BPM half-time feel): hats 16ths with 32nd rolls (`beat:"thirtySecond"` pattern or dense grids), 808-style sine bass with long decay and glide.

**Drum & bass / jungle — 170–176 BPM, 2 bars**
- two-step: kick `x.........x.....|x.........x.....` (bar 2 can add `.......x..`), snare `....x.......x...`;
  hats 16ths at low level with ghosts; shaker 16ths.
- liquid: Reese bass = supersaw or sub saw, LPF 24 ~400 Hz, oscEdit 0.4 (detune), mono2, long ties;
  pads maj7/m9 with attack 300 ms, MFX Reverb Hall X 0.6 Y 0.3.
- motion on bass cutoff (sine, cycles 2) for movement.

**Ambient / downtempo — 60–90 BPM (or no drums), 4 bars**
- pads: supersaw/FM bell/vowel, poly1, attack 0.8–1.5 s, decay 3–4 s, LPF ~1.2 kHz, chords sustained
  `"Cmaj7 | Am9 | Fmaj7 | G6"`; mod "LFO Tri > Cutoff" depth 0.2 speed "0.2Hz".
- sparse pluck melody in pentatonic (`scale:"majorPentatonic"`) with gate 0.3 and MFX Shimmer or Reverb Hall (X 0.8, Y 0.4); noise part with BPF and slow cutoff motion as texture.
- keep peak ≤ -3 dBFS; let reverb tails ring (`tailSeconds: 4` when rendering).

## 7. Mixing tips

- **Gain structure**: drum models (especially kicks) are much louder than synths and hats at the same
  `level`. Measured starting points: kick 0.35–0.5, clap/snare 0.8–1, hats 0.9–1, bass 0.9–1, chords/pads
  0.6–0.9, plucks/leads 0.8–1. Then **balance with solo renders**: `render_audio {solo:["bass"]}` per part,
  compare LUFS to the kick (house/techno targets: bass -3 dB, clap -6, chords -8, lead/pluck -9, hats -12,
  open hat -14, shaker -16). If a part needs more than level 1, turn the kick down instead.
  Aim for **-14 to -9 LUFS** integrated and **peak ≤ -1 dBFS**; raise `update_pattern {level}` for loudness,
  lower it on clipping.
- **Low end**: one owner per register. If kick and bass hit together and `lowPct` > ~70 %, move bass
  off the kick (off-beats), shorten kick decay (`"x0.7"`) or lower the bass cutoff/level.
- **Space**: pan hats/perc/shaker apart (L20…R35); keep kick, bass, snare centred. Width 0.1–0.4 is typical.
- **Brightness**: centroid ~ 1–3 kHz for full mixes. `highPct` > 30 % = harsh → lower hats/noise or close filters.
- **Movement** beats more notes: filter motion, accents (`X`/`o`), open-hat variations, an MFX roll or
  delay throw in the last bar.

## 8. Iterating with `render_audio`

1. `render_audio {loops:2}` — read `summary`: LUFS, peak/true peak, clipping, spectral balance,
   onsets, RMS per bar, and the **Hints** line.
2. `onsetStepsInLoop` should match your grid hits (all parts combined) — missing onsets mean
   inaudible parts (level, mute, filter closed, sample oscillator).
3. Isolate a part with `solo:["bass"]` to judge one sound (centroid: dark < ~800 Hz, bright > ~2.5 kHz).
4. Fix one thing at a time, re-render, compare numbers. Stop when the hints are clean and the
   balance fits the genre (house/techno: low 45–65 %, mid 30–45 %, high 5–15 %).
5. `analyze_pattern` catches symbolic problems (wrong-key notes, chords on mono parts, clashes) without rendering.

## 9. Live vs headless

- **live**: the Pulsebox app is connected (Settings → Agent Link). Every edit is one undo step in
  the app and is heard at the next loop end. `play`/`stop`/`play_notes` control the app. If the user
  edits too (`pulsebox_status` shows "user edited"), re-read the pattern before writing.
- **headless**: edits go to `<workspace>/project.pulse` (schema v3; open it in the app via Import,
  or use `export_project`). `play` is unavailable — use `render_audio`. App samples are not
  available headless; files from the workspace are (`load_sample`).

## 10. FX slots (`set_fx_slots`)

New patterns have 3 slots: **1 Delay** (off until the touch pad / `mfxOn` turns it on), **2 Reverb
Hall**, **3 Delay**. Parts feed ONE slot (`mfxSend` + FX select): default kit = every drum except the
kick and every synth except the bass → slot 1. A slot can take a lower slot's output (`input: k`),
e.g. delay → reverb: `{slots:[{slot:3, input:2}]}`; a slot that feeds another is not mixed directly.
`{count:4, slots:[{slot:4, type:"plate reverb", p1:0.6, p2:0.3}], parts:[{part:"snare", target:4}, {part:"lead", target:2}]}`.
Removing slots switches their parts to "FX off". Motion for slot n: `write_motion {target:"mfx", fxSlot:n, param:"x"}`.

## 11. Songs (`arrange_song` → `render_song` → `render_stems`)

1. Build 2–4 patterns (intro/break, drop, variation): `copy_pattern` + edits keep sounds consistent.
2. `arrange_song {name, blocks:[{pattern, repeats, label, mute?, solo?, transpose?, bpm?, filter?}]}` —
   blocks play pattern × repeats; mute/solo are per block (no pattern copies needed for breakdowns);
   `filter:{part:"master", from:"300Hz", to:"18kHz"}` is a cutoff sweep over the whole block (intro
   build-ups). Typical hardtekk/techno: intro 8–16 bars (drums only, filter up), drop 16–32, break 8
   (no kick), drop 16–32, outro 8.
3. `render_song` renders it in ONE engine pass (tails carry over) to `songs/<slug>/mix.wav` and
   reports LUFS/peak/balance per section — a section > 12 LU quieter than the drop is flagged.
4. `mix_check {song}` (or `{pattern}`) shows every part's solo loudness: key parts (bass, lead/zaag,
   vocal) more than ~15 LU under the kick are buried; kick/bass low-end overlap; concrete level fixes.
5. `render_stems` writes `stems/NN_<part>.wav` (dry, insert FX included) + `stems/NN_mfx.wav`
   (master-FX return) + `stems/manifest.json` (for mixing/mastering in a DAW or another tool). The sum of all
   stems equals the mix.

## 12. Your own audio (`load_sample`)

`load_sample {file:"sources/vox.wav", part:"fx", rootNote:"C4"}` puts a workspace file (wav/aiff;
flac/mp3 with ffmpeg) into a sample slot and the part's oscillator on it; steps at the root note play
it at original pitch (other notes transpose it). The project stores `audioKey: "studio:<path>"`.
