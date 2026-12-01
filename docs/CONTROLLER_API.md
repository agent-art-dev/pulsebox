# Pulsebox – Controller API (view-model contract for the UI)

This is the complete contract between the UI (`app/lib/ui/**`, `app/lib/theme/**`,
`app/lib/app.dart`) and the logic layer (`app/lib/logic/**`, `app/lib/data/**`,
`packages/pulse_engine`). Together with `docs/FEATURES.md` it is the UI engineer's spec.

> **v3 (ABI 3 / schema 3, classic groovebox feature set):** 256 patterns (`Project.patternLabel` → `A01…D64`),
> 8 pattern-set groups, 128 steps / 8 bars, gate in steps, 64 songs. Everything new is listed in
> **§16**; where older sections say 250 / 64 steps / 4 bars / 4 groups, read 256 / 128 / 8 / 8.

**One import for UI code:** `import 'package:pulsebox/logic/logic.dart';`
(re-exports the controllers, the session, the models, the music-theory helpers,
`ParamFormat`, and `package:pulse_engine/pulse_engine.dart` – i.e. `PartParam`,
`GlobalParam`, `Beat`, `VoiceAssign`, `MotionSeqMode`, `EngineTables`, `OscCategory`, …).
Never import `dart:ffi`, `dart:js_interop`, `pulse_engine_native.dart` or anything under
`data/repository/*_io.dart` / `*_web.dart` from UI code.

Architecture: MVVM with `ChangeNotifier` / `ValueNotifier`, no state-management package.
The model (`Project` → `GroovePattern` → `Part` → `SeqStep`) is **immutable**; controllers
replace it and mirror every change to the audio engine. The UI never talks to the engine.

---

## 1. Bootstrap and the `app.dart` contract

`main.dart` (owned by logic, already written):

```dart
final groovebox = await Groovebox.bootstrap();   // engine (or silent fake), project, samples
runApp(SessionScope(groovebox: groovebox, child: PulseboxApp(groovebox: groovebox)));
groovebox.start();                                // frame ticker + save on pause
```

**`app.dart` must export exactly:**

```dart
class PulseboxApp extends StatelessWidget {
  const PulseboxApp({super.key, required this.groovebox});
  final Groovebox groovebox;
  @override
  Widget build(BuildContext context); // MaterialApp(...)
}
```

The current `app.dart` is a placeholder; replace it. (The old v1 widgets under
`lib/ui/` do not compile against v2 – delete or rewrite them.)

Anywhere below `SessionScope`: `final gb = SessionScope.of(context);` (does not register a
dependency; the instance never changes). Then listen to the specific controller/notifier.

### `Groovebox` (root view-model)

| Member | Type | Notes |
|---|---|---|
| `session` | `GrooveboxSession` | shared state, undo, readouts (§2) |
| `transport` | `TransportController` | play/stop/rec, tempo, count-in, undo (§3) |
| `patterns` | `PatternController` | pattern select + pattern settings + library + pattern sets (§4) |
| `partEditor` | `PartEditorController` | sound edit of the selected part, part utility (§5) |
| `sequencer` | `SequencerController` | step grid / step edit (§6) |
| `performance` | `PerformanceController` | pads, pad modes, mute/erase, touch pad (§7) |
| `motion` | `MotionRecorder` | motion-recording indicators (§8) |
| `live` | `LiveRecorder` | realtime note recording (used internally; §8); `lastRecorded` (`ValueListenable<(int part, int step)?>`, cleared after `flashDuration` 250 ms) drives the Steps-tile flash |
| `sampler` | `SamplerController` | sampling, sample library, slicing, WAV (§9) |
| `events` | `EventRecorderController` | event recorder/player (§10) |
| `settings` | `SettingsController` | global settings, factory reset (§11) |
| `export` | `ExportController` | WAV export, `.pulse` import/export (§12) |
| `midi` | `MidiController` | Web MIDI (§13) |
| `needsAudioUnlock` | `bool` | web: AudioContext still suspended |
| `unlockAudio()` | `Future<void>` | call **from a tap handler** (autoplay policy) |
| `bootstrap({engine, repository, sampleStore, platform})` | static | params only for tests |
| `start()`, `dispose()` | | |

**Web audio unlock:** if `gb.needsAudioUnlock`, show a full-screen "Tap to start audio"
overlay whose `onTap` calls `await gb.unlockAudio()` and then hides itself (re-check
`needsAudioUnlock`). Call `unlockAudio()` synchronously at the start of the handler (Safari).

**Banners:** `session.audioWarning` (non-null → silent mode, no real engine) and
`session.storageWarning` (project was reset/migrated) – show once, dismissible.
`session.message` (`ValueNotifier<String?>`) carries transient messages
(errors, "Undo: Edit cutoff", "Factory reset done") → show as snackbar, then set to `null`.

### Rebuild rules (performance)

* Every controller is a `Listenable`; it notifies **only** when the data it exposes changed
  (selected part/pattern identity etc.). Wrap each panel in its own
  `ListenableBuilder(listenable: gb.xyz, ...)`.
* Per-frame data (playhead, levels, live knob values, input level, capture progress,
  count-in) are separate `ValueListenable`s – use `ValueListenableBuilder` on small
  subtrees only. Never rebuild the whole screen per frame.
* `session` itself (`ChangeNotifier`) notifies on *every* model change (knob drags at 60 Hz):
  don't listen to it in big widgets.

---

## 2. `GrooveboxSession` (shared state)

Read-mostly for the UI. Key members:

| Member | Type | Meaning |
|---|---|---|
| `project` | `Project` | whole model (250 patterns, sets, settings, samples, recordings) |
| `pattern` | `GroovePattern` | current (displayed/edited) pattern |
| `currentPatternIndex` | `int` | 0..249 |
| `patternAt(i)` | `GroovePattern` | any slot (INIT slots resolved) |
| `selectedPart` / `part` | `int` / `Part` | selected part 0..15 |
| `selectPart(i)` | | also via `partEditor.selectPart` |
| `tables` | `EngineTables` | engine name tables (osc/filter/mod/ifx/mfx/groove/arp) |
| `settings` | `GlobalSettings` | |
| `isPlaying`, `isRecording` | `bool` | |
| `playingPatternIndex` | `ValueNotifier<int>` | pattern the engine plays |
| `queuedPatternIndex` | `ValueNotifier<int?>` | pattern waiting for the loop end (blink it) |
| `recording` | `ValueNotifier<bool>` | REC lamp |
| `countingIn` | `ValueNotifier<bool>` | count-in running |
| `message` | `ValueNotifier<String?>` | transient messages |
| `readouts` | `EngineReadouts` | per-frame values, see below |
| `canUndo`/`canRedo`, `undoLabel`/`redoLabel`, `undo()`, `redo()` | | also on `transport` |
| `replacePattern(index, pattern, {select=false, commitAtLoopEnd=true, undoLabel='Replace pattern'})` | | replaces a whole pattern atomically as **one undo step** (pattern import, Agent Link/MCP `pattern.put`); table names in `pattern` may be queries; if it's the current pattern (or `select`), the engine gets it at the loop end while playing (or immediately) |
| `audioWarning`, `storageWarning` | `String?` | banners |

`EngineReadouts` (all updated once per frame by the session ticker):

| Member | Type | Use |
|---|---|---|
| `playhead` | `ValueNotifier<int>` | step 0..63 sounding, -1 stopped → step LEDs |
| `playing` | `ValueNotifier<bool>` | PLAY lamp |
| `loopCount` | `ValueNotifier<int>` | loops since play |
| `levels` | `LevelMeters` (`ChangeNotifier`) | `levels[part]`, `levels.master` 0..1 → pad/part meters |
| `inputLevel` | `ValueNotifier<double>` | sampler input meter |
| `captureFrames`, `captureState` | `ValueNotifier<int>`, `ValueNotifier<CaptureState>` | |
| `mfx` | `ValueNotifier<({bool on, double x, double y})>` | effective MFX incl. motion → touch-pad cursor while not touched |
| `liveParam(part, param)` | `ValueListenable<double?>` | motion-applied value for knob animation; `null` → show the model value |
| `droppedCommands` | `ValueNotifier<int>` | diagnostics |

Undo covers patterns and pattern sets (all edits, recording passes, imports via
`replacePattern`). Settings, sample library, event recordings and mutes are not undoable.
Knob drags are coalesced into one undo step (2 s window).

---

## 3. `TransportController`

| Member | Notes |
|---|---|
| `playing`, `recording`, `countingIn` (`ValueListenable<bool>`), `playhead` (`ValueListenable<int>`) | |
| `countInBeats` (`ValueNotifier<int>`) | beats left in count-in (8..1 / 4..1), else 0 → big number overlay |
| `isPlaying`, `isRecording`, `bpm`, `metronomeMode` | |
| `play({minCountInBars})`, `stop()`, `togglePlay()` | stop also ends recording; `minCountInBars` raises the count-in while armed (not in mode Rec 0) |
| `toggleRecord()`, `setRecording(bool)` | low-level REC: while stopped = arm; while playing = overdub on/off; off = checkpoint `Record` (one undo step per take) |
| `toggleTake({minCountInBars = 1})` | **● Rec notes** (Pads tile `pads-rec`, ribbon REC, Shift+R): recording → off (transport keeps playing); playing → overdub at once; paused → resume; stopped → play with ≥ 1 bar count-in (Rec 0: none) |
| `setBpm(double)`, `nudgeBpm(delta)`, `tapTempo()` | tempo of the current pattern (20..300) |
| `undo()`, `redo()`, `canUndo`, `canRedo`, `undoLabel`, `redoLabel` | |

**Recording flow:** REC (armed) → PLAY. With metronome mode Rec 1/Rec 2 a 1/2-bar count-in
plays (clicks), then recording starts. Mode On clicks always while playing; Rec modes click
only while recording/count-in. Pads, chord pads, keyboard, touch scale and MIDI notes are
recorded (quantized); knob moves record motion (§8).

UI: PLAY/STOP buttons in the top bar; note recording is **● Rec notes** in the Pads tile
(`PadsRecButton` key `pads-rec`, filled red while recording, blinking during count-in;
`PadsRecStatus` key `pads-rec-status`: "Count-in 3…" / "● Recording into 03 Bass – play pads or
turn knobs" / motion hint), tempo display + jog/drag (`setBpm`), TAP button (`tapTempo`), UNDO/REDO buttons
(tooltip/label from `undoLabel`).

---

## 4. `PatternController`

Selection
* `currentIndex`, `pattern`, `patternAt(i)`, `nameOf(i)`, `isEmptySlot(i)`
* `playingIndex` (`ValueListenable<int>`), `queuedIndex` (`ValueListenable<int?>`)
* `select(index, {immediate=false})`, `selectNext()`, `selectPrevious()` – while playing,
  the switch happens at the end of the current loop (show `queuedIndex` blinking); the UI
  shows/edits the new pattern immediately.

Pattern settings (each one undoable; continuous ones coalesce):
`rename(name)`, `setSwing(-0.75..0.75)`, `setLengthBars(1..4)`, `setBeat(Beat)`,
`setLevel(0..1)`, `setKey(0..11)`, `setScale(Scale)`, `setChordSet(index 0..7)`,
`setGrooveType(tableIndex)`, `setGrooveDepth(0..1)`, `setMfxType(tableIndex)`,
`setMfxHold(bool)`, `setArpType(tableIndex)`, `setChainTo(int? patternIndex)`,
`setChainRepeat(1..64)`.

Read values from `pattern` (`GroovePattern`): `name, bpm, swing, lengthBars, lengthSteps,
beat, level, key, scale, chordSet, chordSetValue, grooveType, grooveDepth, mfxType, mfxHold,
chainRepeat, chainTo, arpType, parts, mfxMotion, loopSeconds`.
Names for table indices: `session.tables.nameOf(PeTable.mfx, pattern.mfxType)` (or
`session.tables.mfx` for the selector list).

Library: `saveAs(target, {name})` (copy current → target and select it),
`copyPattern(from, to)`, `initPattern(index)`, `swapPatterns(a, b)`,
`replacePattern(index, pattern, {select, commitAtLoopEnd, undoLabel})`.
There is no separate "write": every edit is saved automatically (debounced) and undoable.
"Revert" = `undo`.

Pattern sets: `patternSet(group 0..3, pad 0..15) → int?`,
`assignPatternSet(group, pad, int? patternIndex)`.

UI: pattern display with name/number, prev/next, a 250-slot browser (grid/list:
`nameOf`, `isEmptySlot`, highlight `currentIndex`, mark `playingIndex`/`queuedIndex`),
pattern settings sheet, chain editor, "Save as…/Copy/Init/Rename" dialogs.

---

## 5. `PartEditorController` (edit section, selected part)

| Member | Notes |
|---|---|
| `partIndex`, `part`, `selectPart(i)` | |
| `oscCategory`, `isDrum`, `isSampleOsc`, `filterCategory` | for adaptive labels (TONE vs OSC EDIT, hide ATTACK for drums …) |
| `oscName`, `filterName`, `modName`, `ifxName` | display names |
| `oscCategoryOfPart(i)` | for part selector icons |
| `value(PartParam)` | model value (engine units) |
| `liveValue(PartParam)` | `ValueListenable<double?>` – motion playback; animate the knob with it when non-null |
| `setParam(PartParam, double, {int? part})` | knobs and switches (records motion while REC+PLAY) |
| `setTable(PartParam, index)`, `setOscType(i)`, `setFilterType(i)`, `setModType(i)`, `setIfxType(i)` | selectors |
| `setVoiceAssign(VoiceAssign)`, `setMotionSeqMode(MotionSeqMode)` | |
| `toggleAmpEg()`, `toggleMfxSend()`, `toggleIfx()` | |
| `setMuted(part, bool)`, `toggleMute(part)` | |
| `rename(name, {part})` | |
| `assignSample(slot, {part, setOsc=true})` | |
| `clearSequence({part})`, `clearMotion({part, PartParam? param})`, `clearAllMotion()` | part utility |
| `copyPartFrom(fromPattern, fromPart, {toPart})` | copy part (sound + steps + motion) |
| `initPart({part, keepSteps=true})` | |

Knob list & ranges: `PartParam.values` with `min`, `max`, `defaultValue`, `motion`
(motion-capable), `table` (selector), `discrete`. Display: `ParamFormat.partParamName(p,
isDrum: …)` and `ParamFormat.partParam(p, value, isDrum: …, tables: session.tables)`.

Selector lists: `session.tables.osc` (`TableEntry{index, name, category}`; group by
`entry.oscCategory`: kick, snare, hat, clap, tom, perc, cymbal, synth, noise, sample,
audioIn), `.filter` (`filterCategory`: off/LPF/HPF/BPF), `.mod`, `.ifx`.

UI expectation per hardware control: OSC selector + OSC EDIT, PITCH (shift: GLIDE),
FILTER selector + CUTOFF/RESO/EG INT, MOD selector + DEPTH/SPEED, LEVEL/PAN,
ATTACK/DECAY + AMP EG switch, MFX SEND switch, IFX selector + EDIT + ON switch,
VOICE ASSIGN, MOTION SEQ (Off/Smooth/Trigger Hold), SAMPLE slot + GAIN for sample oscs.
Show a REC dot on knobs whose lane is recording (`gb.motion.recordingLanes`).

---

## 6. `SequencerController` (step grid of the selected part)

| Member | Notes |
|---|---|
| `steps` (`List<SeqStep>` 64), `stepAt(i)`, `isOn(i)` | |
| `lengthBars`, `lengthSteps` | steps ≥ `lengthSteps` exist but don't play (dim them) |
| `selectedBar`, `selectBar(0..3)` | bar shown on the 16 pads in Sequencer mode |
| `followPlayhead` (get/set) | auto-select the playing bar |
| `stepOfPad(pad)` | `selectedBar*16 + pad` |
| `togglePad(pad)`, `toggleStep(step, {part, velocity})` | |
| `setStep(step, SeqStep, …)` | raw write |
| step edit: `setNotes(step, notes)`, `toggleNote(step, note)`, `transposeStep(step, ±n)`, `setVelocity(step, v)`, `setGate(step, v)`, `setTie(step, bool)` | |
| `copyBar(from, to)`, `shiftSteps(±n)` | |
| `defaultNotes` | notes a new step gets (`part.lastNote`) |
| `playhead` | `ValueListenable<int>` |

`SeqStep`: `on, notes (≤4, sorted), velocity 0..1, gate 0..1, tie, isChord`.
Step edit UI: long-press a step → sheet with a mini keyboard (`toggleNote`), velocity and
gate sliders, TIE switch; chord shown with `ParamFormat.notes(step.notes)`.
Bar buttons 1–4 (`selectBar`), LEDs: current bar = `playhead ~/ 16`.

---

## 7. `PerformanceController` (pads & touch pad)

Enums: `PadMode { trigger, sequencer, keyboard, chord, stepJump, patternSet }` (with
`.label`), `TouchPadMode { mfx, touchScale, gateArp }`.

| Member | Notes |
|---|---|
| `padMode`, `setPadMode(PadMode)` | also clears mute/erase overrides |
| `partMute`, `setPartMute(bool)`, `togglePartMute()` | PART MUTE override (pads toggle mutes) |
| `partErase`, `setPartErase(bool)`, `togglePartErase()` | PART ERASE override (hold pad = erase that part's notes as the playhead passes) |
| `effectiveModeLabel` | for the display ("PART MUTE" …) |
| `padDown(pad, {velocity})`, `padUp(pad)` | **call both** (pointer down/up/cancel); velocity 0..1 (default `defaultVelocity` 0.9) |
| `padState(pad)` → `PadState{label, sublabel, lit, held, dimmed}` | everything a pad widget needs for the current mode |
| `heldPads` | `ValueNotifier<Set<int>>` |
| `octave`, `setOctave(-3..3)`, `octaveUp()`, `octaveDown()` | Keyboard/Chord/Touch scale |
| `patternSetGroup`, `setPatternSetGroup(0..3)` | Pattern Set mode (A–D) |
| `assignPatternSetPad(pad, {patternIndex})` | long-press in Pattern Set mode = assign current pattern |
| `keyboardNote(pad)`, `chordNotes(pad)`, `baseNote`, `touchScaleNotes`, `touchScaleNoteAt(x)` | musical mapping (for labels / keyboard drawing) |
| `playNote(part, note, vel)`, `releaseNote(part, note)` | for an on-screen piano etc. (recorded like pads) |
| `touchMode`, `setTouchMode(TouchPadMode)` | |
| `touchDown(x, y)`, `touchMove(x, y)`, `touchUp()` | x, y normalized 0..1, **y = 1 at the top** |
| `touchPosition` | `ValueNotifier<Offset?>` (null = not touched) |
| `touchNote` | `ValueNotifier<int?>` touch-scale note |
| `setMfx({on, x, y})` | direct |
| `clearMfxMotion()` | |

Pad behaviour per mode (handled by `padDown/padUp`): Trigger – plays + selects part n;
Sequencer – toggles step of selected bar; Keyboard – 16 scale notes from KEY at octave;
Chord – diatonic chords (CHORD SET) on degrees I..; Step Jump – held pads loop those steps;
Pattern Set – selects the assigned pattern. Mute/Erase as described.
Mode buttons: TRIGGER / SEQUENCER / KEYBOARD / CHORD / STEP JUMP / PATTERN SET + PART MUTE
and PART ERASE toggles. Step buttons 1–4 act as bar select (Sequencer/Step Jump), octave
(Keyboard/Chord; map e.g. 1..4 → -1..+2 or use ±), or group A–D (Pattern Set).

Touch pad: MFX (X/Y effect params, touch = on; MFX HOLD from `patterns.setMfxHold` keeps it
on), TOUCH SCALE (X = note, Y = cutoff while touching), GATE ARP (X = rate, Y = gate; gates
notes held on the pads). Show the cursor from `touchPosition`, or from
`session.readouts.mfx` (motion playback) when untouched in MFX mode.

---

## 8. Recording

* **Live notes** (`LiveRecorder`, automatic): while REC & playing (not count-in), pad/MIDI
  notes are quantized to the nearest step of the pattern's BEAT grid
  (`settings.recordQuantize`), chords merge on one step, held notes become tied steps.
* **Motion** (`MotionRecorder`): while REC & playing, the first move of a motion-capable knob
  starts a lane (cleared, MOTION SEQ → Smooth if Off); its value is written every step for
  exactly one pattern cycle, then playback takes over. MFX touch pad likewise.
  UI: `gb.motion.recordingLanes` (`ValueNotifier<Set<(int part, PartParam)>>`) and
  `gb.motion.recordingMfx` (`ValueNotifier<bool>`) for indicators. Clear via
  `partEditor.clearMotion(...)` / `performance.clearMfxMotion()`.

---

## 9. `SamplerController`

| Member | Notes |
|---|---|
| `samples` (`List<SampleMeta>`), `sample(slot)`, `isLoaded(slot)` | `SampleMeta{slot, name, audioKey, frames, channels, sampleRate, points, regionDuration}` |
| `persistentStorage` | **false on web**: audio is memory-only, lost on reload → show "not loaded" for `!isLoaded` and offer re-import/export WAV |
| `audioOf(slot)`, `waveform(slot, buckets)` | min/max pairs for a waveform painter |
| `inputEnabled`, `enableInput()`, `inputLevel` | mic permission prompt on web |
| `startSampling({source: CaptureSource.input/resample, channels: 1/2, maxSeconds})`, `stopSampling({slot, name})` | |
| `sampling` (`ValueNotifier<bool>`), `captureProgress` (`ValueNotifier<double>`) | |
| `addSample(buffer, …)`, `setPoints(slot, SamplePoints(start,end,loopStart,rootNote))`, `rename`, `delete` | |
| `assignToPart(slot, {part})` | sets osc to the sample model + slot |
| `slice(slot, count, {assignFromPart})` | equal slices into new slots, optionally onto consecutive parts |
| `pickAndImportWav({slot})` (web picker) / `importStoredWav(name)` (native file list) / `importWavBytes` | |
| `exportWav(slot)`, `encodeWav(slot)` | |

UI: sample list (128 slots), waveform with draggable start/end/loop markers (`setPoints`),
root note picker, SAMPLE / RESAMPLE buttons with mono/stereo, progress bar, input meter
and THRU/GAIN (from `settings`), SLICE dialog (2/4/8/16), ASSIGN TO PART.

---

## 10. `EventRecorderController`

`recordings` (`List<EventRecording>{name, length, events}`), `recording` (`ValueNotifier<bool>`),
`playingIndex` (`ValueNotifier<int?>`), `position` (`ValueNotifier<Duration>`),
`startRecording()`, `stopRecording({name})`, `play(index)`, `stopPlayback()`,
`rename(index, name)`, `delete(index)`.
Records pattern changes, transport, pad notes, knob moves, MFX/arp, tempo, mutes, step jump.
Playback drives the session; knob/tempo changes affect the sound only (the stored pattern is
restored when playback ends).

---

## 11. `SettingsController`

`settings` (`GlobalSettings`): `metronomeMode (MetronomeMode off/on/rec0/rec1/rec2)`,
`metronomeLevel`, `midiChannel 1..16`, `clockMode (ClockMode internal/auto/external)`,
`midiNoteOut`, `touchScaleRange 1..4`, `audioInThru`, `inputGain 0..4`, `masterLevel`,
`recordQuantize`. Setters: `setMetronomeMode`, `setMetronomeLevel`, `setMidiChannel`,
`setClockMode`, `setMidiNoteOut`, `setTouchScaleRange`, `setAudioInThru`, `setInputGain`,
`setMasterLevel`, `setRecordQuantize`. `factoryReset()` (confirm dialog first!).

---

## 12. `ExportController`

`status` (`ValueNotifier<ExportStatus{phase: idle/rendering/saving/done/error, progress,
message, path, busy}>`), `resetStatus()`.

* Audio: `exportPatternAudio(index, {loops=2, tailSeconds=2, encoding: WavEncoding.pcm16})`,
  `exportPatternSetAudio(group, {fromPad, toPad, loopsEach, tailSeconds, encoding})`.
* Pattern files: `exportPattern(index)`, `pickAndImportPattern({into})` (web),
  `importStoredPattern(name, {into})` (native), `importPatternBytes(bytes, {into})`.
* Project files: `exportProject()`, `pickAndImportProject()` / `importStoredProject(name)` /
  `importProjectBytes(bytes)` (replaces everything, clears undo – confirm first).

Platform: web downloads files / opens the browser file chooser. Native writes to
`<documents>/Pulsebox/files/` and returns the path; there is no system picker
(`session.platform.files.hasSystemPicker == false`) → show
`session.platform.files.listFiles(extensions: ['pulse'])` (or `['wav']`) and call the
`importStored…(name)` variant. `storageLocation()` gives the folder for an info line.

---

## 13. `MidiController`

`isSupported` (web with Web MIDI only), `access` (`ValueNotifier<bool>`), `requestAccess()`
(button "Enable MIDI" – browser prompt), `inputs`, `outputs` (`List<MidiPort{id,name}>`),
`lastMessage` (activity LED), `externalBpm` (`ValueNotifier<double?>`, shown when following
clock), `channel`, `clockMode` (set via `settings`). Notes in → selected part; pad notes out;
clock out (24 ppq, frame-timed) / clock in (tempo + start/stop, no phase lock). On native
`isSupported` is false → hide or disable the MIDI section.

---

## 14. Models & helpers (read-only use in the UI)

* `GroovePattern`, `Part` (`name, params, oscType, filterType, …, muted, voiceAssign,
  motionSeqMode, sampleSlot, steps, motion, hasMotion, hasSequence, lastNote`), `SeqStep`,
  `MfxMotion`, `Project`, `GlobalSettings`, `SampleMeta`, `EventRecording`, `PerfEvent`.
* `Scale` (`label`, `intervals`, 18 scales), `ChordSet` (`label`, 8 sets),
  `noteName(midi)`, `isBlackKey(midi)`, `pitchClassNames`, `degreeLabel(scale, degree)`.
* `ParamFormat.partParamName/partParam/globalParamName/globalParam/notes`.
* `Beat.values` (`label`: 1/16, 1/32, 1/8T, 1/16T), `VoiceAssign.values`, `MotionSeqMode.values`.
* `PeConst.numParts` (16), `maxSteps` (64), `stepsPerBar` (16), `maxSamples` (128).

Do not mutate models directly – always call controller methods.

---

## 15. Additions for the v2 tile UI (additive)

* `GroovePattern.activeParts` (`int?`, optional JSON field `activeParts`, 1..16) and
  `GroovePattern.partCount` (parts shown in the UI: `activeParts`, never hiding a part with
  steps/motion, default = parts up to the last one with content, min 1). The engine always gets
  all 16 parts.
* `PatternController.nextFreeSlot`, `usedSlots`, `newPattern({name})` (INIT pattern with one
  part and the current tempo in the next free slot, selected, one undo step),
  `duplicatePattern({name})`.
* `PartEditorController.partCount`, `addPart({OscCategory? category, String? name})` (next part,
  cleared steps, first oscillator of the category, selected; null at 16/16),
  `removePart(part)` (later parts move down, one undo step).
* `SamplerController.startMasterRecording({maxSeconds})`, `stopMasterRecording()`,
  `masterRecording` (`ValueNotifier<bool>`), `masterTake` (`ValueNotifier<SampleBuffer?>`),
  `capturedSeconds`, `saveMasterTakeWav({name, encoding})` (web download / native documents),
  `keepMasterTakeAsSample({name})` – real-time "record performance" of the master output.
* `ExportController.cancel()` – discards a running audio render (status → idle, nothing saved).


---

## 16. v3 additions (classic groovebox feature set) – additive, all existing APIs keep working

Engine contract: `pulse_engine.h` ABI 3 (+ `docs/DESIGN_DECISIONS.md` §3 and "v3 decisions"),
web bridge: `docs/WEB.md` "v3-Vertrag". Schema: `docs/schema/pulse_project.v3.schema.json`.
New controllers on `Groovebox`: **`fx`** (`FxController`), **`ribbon`** (`RibbonController`),
**`songs`** (`SongController`). All new edits are undoable (one step each, knob drags
coalesced) unless noted; settings are not part of undo (as before).

**Compatibility rules for the UI engineer.** These enums are *not* extended on purpose
(exhaustive switches in the current UI keep compiling): `OscCategory` (the Drum-ROM model has
raw category 11 → `TableEntry.isDrumRom`, `EngineTables.isDrumOsc(i)`; `OscCategory.fromValue(11)`
returns `perc`), `MetronomeMode` (aux click = `GlobalSettings.metronomeOnAux`), `PadMode`
(solo = `performance.partSolo`), `TouchPadMode` (ribbon = separate `RibbonController`; add a
`ribbon` mode to the UI's own state). When the UI is rewritten, it may ask for these to be
extended.

### 16.1 Engine package (`package:pulse_engine`, re-exported by `logic.dart`)

| Item | Notes |
|---|---|
| `PeConst` | `maxSteps 128`, `maxBars 8`, `numPartSlots 18`, `accentPartDrum 16`, `accentPartSynth 17`, `fxSlots 3`, `ppqn 96`, `maxTimedEvents 4096`, `maxGateSteps 128`, `romSlotBase 1024`, `oscCatDrumRom 11` |
| `PartParam` (25…39) | `oscWave`, `oscEdit2`, `drive`, `modDest`, `modSync`, `fineTune`, `roll`, `swingSw`, `accentGroup`, `fxSelect`, `chokeGroup`, `outBus`, `glideMode`, `partKind`, `baseNote`; `modDepth` is −1..1; new flag `triggerHold` (filterType, modType, ampEg, mfxSend, ifxOn, modDest, modSync, roll, fxSelect are motion-capable, latched per step); `PartParam.knobMotionParams` = continuous motion params |
| `GlobalParam` (20…28) | pattern: `lastStep`, `rollType`, `fxChain`, `arpScaleMask`, `arpSpan`; performance: `transpose`, `masterTune`, `tubeOn`, `tubeGain`; `metronome` 0/1/2 (2 = aux) |
| enums | `PartKind`, `AccentGroup` (`.accentPart`), `ModDest`, `OutBus`, `FxChain` (`.label` ‖ 1→2 2→3 1→2→3), `FxParam`, `TimedEventType`, `OutEventType`, `TransportState`, `BpmScanState`, `RomCategory`, `EditUnit`; `Beat.isTriplet`, `.defaultLastStep`, `.ticksPerStep` |
| `EngineTables` | `rom` (PE_TABLE_ROM), `oscInfoAt(i)` → `OscInfo{waves, edit1, edit2}`, `oscWaves(i)`, `oscWaveName(i, w)`, `oscEdit(i, 1|2)` → `EditParamInfo{name, unit, isUsed}`, `fxParam(type, 1|2)`, `chordNames`, `chordName(i)`, `tryResolveWave(osc, query)`, `isDrumOsc(i)`. Never hard-code counts – the DSP tables grow. |
| `AudioEngine` | `transportState`, `currentTick`, `liveFx(slot, FxParam)`, `pollEvents()` (session polls once per frame – do not call from the UI), `droppedEvents`, `bpmScanState/Result/Confidence`, `generateRom(first, count)`, `romReady(i)`, `supportsScheduledRender` (native/fake true, web false) |
| `EngineCommands` | `setFxParam`, `setFxMotion`, `clearFxMotion`, `addTimedEvent`, `clearTimedEvents`, `pause`, `resume`, `rollHold`, `ribbon`, `pitchBend`, `bpmScanStart/Cancel`; `setStepJump` covers 128 steps (`pe_set_step_jump128`); accent parts 16/17 accepted by `setStep`, `setMotion`/`setPartParam` (LEVEL only) |
| `OfflineRenderJob` | `schedule: [ScheduledCommands(frame, commands)]` (host-driven render), `channels` 2/4, `rom` (ROM indices to generate first) |
| `OutEvent` | `{frame, tick, type, part, note, velocity 1..127 (accent applied), step, reserved}`, `isNoteOn/Off`, `isArp`, `velocity01` |
| `FakeAudioEngine` | mirrors accent parts, FX slots (`fxValue`, `fxOn`), timed events (`FakeTimedEvent`), pause; test drivers `debugCurrentTick`, `debugEmitEvent`, `debugEmitNote`, `debugCompleteBpmScan`, `debugBpmScanResult`; `rollHeld`, `ribbons`, `pitchBends`, `romGenerated` |

### 16.2 Models

| Model | Additions |
|---|---|
| `Project` | `schemaVersion 3`, `patternCount 256`, `patternsPerBank 64`, `patternSetGroups 8`, `songCount 64`, `songs` (always 64, `Song.empty` for unused), `currentSongIndex`, `currentSong`, `withSong`, `updateSong`, `Project.patternLabel(i)` (A01…D64), `Project.songLabel(i)` (S01…S64), `Project.patternFromJson(json, version:)` |
| `GroovePattern` | `lengthBars` 1…8, `lastStep` 1…16, `rollType` 2…4, `accentDrum` / `accentSynth` (`AccentTrack`), `accent(group)`, `fx` (3 × `FxSlot`), `fxChain`, `arpScale` (`ArpScale`), `arpSpan`; `playedSteps`, `playableSteps`, `isPlayable(step)`, `loopTicks`, `loopSecondsAt(bpm)`; `withFx`, `updateFx`, `withAccent`; `mfxType`/`mfxMotion` are aliases of `fx[0]`; `pushTo(sink, overrides: PushOverrides{mutes, bpm})` |
| `FxSlot` | `type`, `typeName`, `p1`, `p2`, `on` (performance in the engine; slot 0 = master FX), `motion` (`MfxMotion`: on/x=P1/y=P2 lanes, 128 steps) |
| `AccentTrack` | `steps` (128 bools), `level` (0..1, default 0.5), `levelMotion`, `isEmpty`, `engineLevel` (0 while empty → no audible change) |
| `Part` | `kind` (`PartKind`), `waveName`, typed getters `oscWave`, `oscEdit2`, `drive`, `modDest`, `modSync`, `fineTune`, `roll`, `swingSw`, `accentGroup`, `fxSelect`, `chokeGroup`, `outBus`, `glideMode`, `baseNote` (= `lastNote`), `rollAt(step)`; `withWave`, `withKind`, `withSoundOf` (copy sound) |
| `SeqStep` | `gate` in **steps** 0.02…128 (`SeqStep.maxGate`); `tie` = `gate >= 1` (v2 alias; `copyWith(tie: true)` → ≥ 1, `tie: false` → `untieGate` 0.75); `coveredSteps`; `transposed(semis)` |
| `Song` | `name` (≤ 16), `bpm`, `tempoLock`, `muteHold`, `nextSong`, `positions` (≤ 256 `SongPosition{pattern, noteOffset, bpm?, mutes? (16-bit mask)}`), `events` (≤ 20 000 `SongEvent{pos, tick, type, args}`), `eventsAt(pos)`, `insertPosition`, `appendPosition`, `deletePosition`, `movePosition`, `withEventsErased`, `withOverdub`, `cleared()`, `isEmpty`, `isDefault` |
| `SongEventType` | `pad`, `note`, `ribbon`, `param`, `fxParam`, `mute`, `tempo`, `rollHold`, `bend`; `.group` (`SongEventGroup` pads/notes/arp/knobs/mutes/tempo = overdub/erase unit) |
| `GlobalSettings` | `tempoLock`, `masterTune`, `tubeOn`, `tubeGain`, `writeProtect`, `arpControlSwapped`, `metronomeOnAux`, `classicMode` (UI rules: no swing for triplets, beat change resets last step), `midi` (`MidiMap`) |
| `MidiMap` | `partChannels[16]` (0 = off; default drums 10, synths 1–6), `drumNotes[16]`, `ccMap` (CC → `PartParam`), `filter` (`MidiFilter{programChange, controlChange, sysex, notes}`), `bendRange`; `partsOn(ch)`, `ccFor(param)`, `withPartChannel`, `withDrumNote`, `withCc` |
| `ArpScale` | 31 slider scales: `label`, `intervals`, `mask`, `sliderNotes(centre, span)` (engine span rule), `fromMask`, `byName` |
| `PerfEventType` | + `ribbon`, `fxParam`, `rollHold`, `pitchBend`, `transpose` |
| `PushOverrides` | `{mutes, bpm}` used by solo, song positions and tempo lock |
| Migration | `MigrationV2.projectJson/patternJson` (v2 → v3, render-equivalent), `MigrationV1` (→ v3 directly); the writer always emits v3 |

### 16.3 `GrooveboxSession` additions

`paused` (`ValueNotifier<bool>`), `pause()`, `resume()`; `soloParts`, `setSolo(part, on)`,
`clearSolo()`, `effectiveMutes(pattern)`, `pushEffectiveMutes()`; `transpose`
(`ValueNotifier<int>`), `setTranspose`, `sendTranspose`, `songNoteOffset`; `songMode`;
`setTempoLock(on)`, `lockedBpm`, `setLockedBpm`; `pushOverrides(index)`;
`switchPattern(index, {immediate, overrides, extra, tag, silent})` (while `songMode` plays, a queued switch is a *background* switch: `currentPatternIndex` stays on the PLAYING pattern and edits go to ACTIVE; it follows when the switch completes – outside songs the current pattern jumps to the queued one immediately, as before),
`addSwitchListener((index, tag) {})`; `auditionPattern(pattern)` (Compare);
`ensureRom()`, `ensureRomWave(i)`, `romComplete`; undo now also restores **songs**.
`TickInfo` gains `tick` and `outEvents`. Pattern switches re-send the stored FX ON states
(slots 1/2, slot 0 only when stored on).

### 16.4 `TransportController`

`paused`, `isPaused`, `pause()`, `resume()`, `togglePause()`, `restart()`; `tempoLock`,
`setTempoLock(on)` (`bpm` returns the locked tempo; `setBpm` while locked changes only the
locked tempo); `transpose` (listenable), `setTranspose(semis)`; auto BPM scan:
`startBpmScan({seconds})` (opens the input; false if denied), `cancelBpmScan()`,
`bpmScanState` (`ValueNotifier<BpmScanState>`), `bpmScanResult` (`ValueNotifier<double?>`),
`acceptBpmScan()`. Metronome sends 2 when `metronomeOnAux`.

### 16.5 `PatternController`

`setLengthBars(1..8)`, `setLastStep(1..16)`, `setBeat` (classic mode: resets last step to 16/12),
`setRollType(2..4)`, `setArpScale(ArpScale)`, `setArpSpan(1..4)`, `swingActive`,
`labelOf(i)` (A01…), `selectNext/Previous` over 256, `shiftNotes(semis, {parts})`
(all non-drum parts by default), Compare: `comparing`, `setCompare(on, savedPattern:)`.
`setMfxType` now sends `pe_set_fx_param(0, TYPE)`.

### 16.6 `SequencerController`

Steps 0..127, bars 0..7; `lastStep`, `isPlayable(step)`. Gate: `setGate(step, steps)`
(0.02…128). **Accents:** `accentTrack(group)`, `isAccent(group, step)`,
`toggleAccent(group, step)`, `setAccent(group, step, on)`, `setAccentLevel(group, v)`,
`clearAccents(group)`. **Roll lane:** `isRoll(step, {part})`, `setRollStep(step, on|null,
{part})`, `toggleRollStep`. **Utilities:** `repeatSteps(n)`, `randomizePositions({seed})`,
`shiftNotes(semis)`; `copyBar`, `shiftSteps` as before.

### 16.7 `PartEditorController`

Introspection of the selected part's model: `waves`, `waveName`, `edit1Info`, `edit2Info`
(`EditParamInfo` – hide EDIT 2 when `!isUsed`), `editValueText(1|2)`. Setters:
`setOscWave(i)` (generates the ROM wave lazily for Drum-ROM models), `setPartKind`,
`setAccentGroup`, `setChokeGroup(0..8)`, `setFxSelect(0..2)`, `setModDest(ModDest)`,
`setModSync(-1|0|1)`, `setFineTune(cents)`, `setOutBus`, `setGlideMode(0|1)`,
`setSwingSw`, `setRoll`, `toggleRoll()`, `copySoundFrom(pattern, part, {toPart})` (false for
drum↔synth). `setParam(PartParam.oscEdit2 / drive / ...)` works for every continuous param;
`isDrum` is now "drum model or drum kind". Mute changes respect solo.

### 16.8 `PerformanceController`

Solo: `partSolo`, `setPartSolo`, `togglePartSolo` (pad mode override like part mute; pad =
toggle solo), `soloParts`, `isSoloed(p)`, `setSolo`, `toggleSolo`, `clearSolo`.
Manual roll: `rollHeld`, `rollHold(part, on)` (records the roll lane while REC). Bend:
`pitchBend(part, semis)`. Touch pad FX target: `touchFxSlot`, `setTouchFxSlot(0..2)` (slot 0 =
master FX as before; 1/2 drive the slot's P1/P2 live via `FxController.touch`). Touch release
on slot 0 leaves the effect on when `fx[0].on` or MFX HOLD.

### 16.9 `FxController` (`gb.fx`)

`slots`, `slot(i)`, `chain`, `typeName(i)`, `paramInfo(i, 1|2)`, `paramText(i, 1|2)`,
`live(i, FxParam)`, `partsOn(i)`; `setType(i, index)`, `setP1(i, v)`, `setP2(i, v)` (records FX
motion while REC), `setOn(i, on)`, `toggleOn(i)`, `setChain(FxChain)`,
`touch(i, {p1, p2, on})` / `release(i)` (live, not stored), `clearMotion([i])`.
`motion.recordingFx` (`ValueNotifier<Set<int>>`) shows slots recording.

### 16.10 `RibbonController` (`gb.ribbon`)

`touch(position, {slider, retrigger})`, `move(position)`, `setSlider(v)`, `release()`;
`touching`, `part`, `position`, `slider`, `ribbonPosition` (listenable), `swapped` (ARP
CONTROL), `isDrumPart`, `drumResolutions` / `resolutionAt(pos)` (drum labels),
`sliderNotes` / `noteAt(v)` (slider labels from `pattern.arpScale`/`arpSpan` around
`part.lastNote`). While REC is on, ribbon notes reported by the engine are written into the
sequence (`LiveRecorder.recordEngineNote`); ribbon gestures are song events.

### 16.11 `SongController` (`gb.songs`)

State: `playing`, `position`, `playingSong`, `recording`, `queuedSong` (all
`ValueNotifier`s), `songIndex`, `song`, `songs`, `songAt(i)`, `labelOf(i)`, `summary([i])`,
`positionSeconds(pos)`, `songSeconds()`, `pendingEvents`, `arranger` (`SongArranger`).
Editing (undoable): `select(i)` (pending while playing), `rename`, `setBpm`, `setTempoLock`,
`setMuteHold`, `setNextSong(int?)`, `appendPosition(pattern, {noteOffset})`,
`insertPosition(at, [pos])`, `deletePosition(at)`, `movePosition(from, to)`,
`setPositionPattern`, `setPositionNoteOffset`, `setPositionBpm(at, bpm?)`,
`setPositionMutes(at, mutes?)`, `captureMutes(at)`, `clearSong()`,
`eraseEvents({groups, fromPos, fromTick, toPos, toTick})`, `songFromChain(startPattern)`.
Playback: `play({from, index})`, `stop()`, `nextPosition()`, `previousPosition()`,
`jumpTo(pos)`; transport STOP ends the song. Recording: `startRecording({from})` (starts the
song), `stopRecording()` → number of events (overdub per group in the recorded range).
Positions play one loop each; the next position waits in the engine's PENDING buffer. During song playback `session.currentPatternIndex` / `session.pattern` is the pattern of the PLAYING position (UI shows and edits what is heard); edits to a pattern also used by the already-queued next position reach that position from its following loop on (undo/`resyncPattern` during a song drops the queued position: stop and restart the song).

### 16.12 Other controllers

* `SettingsController`: `setTubeOn`, `setTubeGain`, `setMasterTune`, `setTempoLock`,
  `setWriteProtect`, `setArpControlSwapped`, `setMetronomeOnAux`, `setClassicMode`; MIDI map:
  `midiMap`, `setMidiMap`, `setPartChannel(part, ch)`, `setDrumNote(part, note)`,
  `setCc(cc, param?)`, `setMidiFilter`, `setBendRange`, `resetMidiMap()`.
* `MidiController`: `map`, `partForNote(ch, note)`, `outFor(part, note)`; per-part routing
  (see class docs), CC map, pitch bend, program change + bank (LSB 0 → A01–B64, 1 →
  C01–D64), sequencer notes out from the engine FIFO; MIDI Continue → resume, Stop → pause.
  Native MIDI is still unsupported (`isSupported` false).
* `ExportController`: `buildSongJob(i, {tailSeconds})` (host-driven scheduled job),
  `renderSong(i, …)` (web: per-position renders overlap-added), `exportSongAudio(i, …)`
  → `<NAME>_S01.wav`. Imports are refused while `writeProtect` is on.
* `EventRecorderController`: unchanged (free-running ms recordings; independent of songs);
  replays the new event types.
* `MotionRecorder`: `fxChanged(slot, {on, p1, p2})`, `recordingFx`.
* `LiveRecorder`: held notes become one step with gate = held steps; `nextPlayable(step, len)`
  skips hidden steps; `recordEngineNote(OutEvent)`.
* `ParamFormat`: names/values of all new params, `ParamFormat.editUnit(unit, v, chords:)`.
* `SongArranger`: pure helpers shared by player and export (`overrides`, `pushPosition`,
  `pushEvents`, `positionSeconds`, `startTimes`, `summary`).

### 16.13 Factory content

Patterns A07 **ACID LINE** (synth accents, slides, hat rolls, drive → room chain), A08 **ODD
SEVEN** (7/8 via last step 14, 4 bars), A09 **ROLLER** (roll lanes, roll type 3, delay → reverb),
A10 **LONG HAUL** (8 bars, 32-step pad gates); songs S01 **PULSE TOUR** (tempo lock, note
offsets, mute/param events, next song S02) and S02 **ODD JOURNEY** (position tempos, roll and
tempo events). Pattern-set group A pads 1–10.


---

## 17. Performance & reactive slices (ADR-004, `docs/PERFORMANCE.md`)

Everything in §1–§16 keeps working. §17 is the **preferred** way for the rebuilt UI to listen:
small `ValueListenable`s ("slices") that notify only when *their* value changed, a gesture API
for continuous controls, and a perf overlay / benchmark. Import as usual
(`package:pulsebox/logic/logic.dart`).

### 17.1 Rules (UI)

* **Never** listen to `gb.session` (the `ChangeNotifier`) in widgets. Prefer slices over whole
  controllers; wrap the smallest subtree in `ValueListenableBuilder` / `ListenableBuilder`.
* Controllers no longer forward every session change. Each controller listens to the slices
  it exposes and notifies only when its own `selectKey` changes (same rule as before, but it is
  not even evaluated for unrelated changes). Mutes/solo do **not** notify `partEditor`,
  `patterns`, `sequencer` or the session – use `slices.partMuted/partSoloed/partAudible`.
  (`performance` still notifies on mute/solo because `padState` depends on them.)
* Continuous controls (knobs, sliders, BPM drag, touch-pad-like faders, swing, levels, FX
  P1/P2) **must** bracket the drag with `beginGesture` / `endGesture` (17.3).
* Animated widgets (playhead, meters, knobs during motion playback, touch pad) belong in a
  `RepaintBoundary` (R6) and read per-frame notifiers (`session.readouts`, §2).
* Equal values never notify (all slices compare with `==`; models are immutable, so most
  compare by identity).

### 17.2 `SessionSlices` — `gb.slices` (same object as `gb.session.slices`)

| Slice | Type | Notifies when |
|---|---|---|
| `bpm` | `ValueListenable<double>` | effective tempo changes (locked tempo while TEMPO LOCK; updated **immediately** on every gesture tick, ≤ 1 notify per value) |
| `transport` | `ValueListenable<TransportState>` | stopped / playing / paused |
| `currentPatternIndex` | `ValueListenable<int>` | displayed/edited pattern |
| `playingPatternIndex` | `ValueListenable<int>` | = `session.playingPatternIndex` |
| `queuedPatternIndex` | `ValueListenable<int?>` | = `session.queuedPatternIndex` |
| `patternList` | `ValueListenable<PatternListSlice>` | a pattern name or empty/used state changed (not on other edits). `PatternListSlice{names: List<String> (256), used: List<bool> (256), name(i), isUsed(i), label(i)}` |
| `patternSettings` | `ValueListenable<PatternSettingsSlice>` | a pattern-level setting of the current pattern changed (or the pattern switched). Fields: `index, name, bpm, swing, lengthBars, lengthSteps, lastStep, beat, level, key, scale, chordSet, grooveType, grooveDepth, arpType, arpScale, arpSpan, rollType, chainTo, chainRepeat, mfxHold, partCount` (`==` by value). **Tempo changes do not notify it** (`bpm` is a convenience copy) – listen to `bpm` |
| `selectedPart` | `ValueListenable<int>` | part selection |
| `partCount` | `ValueListenable<int>` | `pattern.partCount` |
| `partSound(i)` | `ValueListenable<Part>` | sound of part i changed (params except MUTE, tables, wave, name, kind, sample slot, base note) – **not** on steps, motion or mute. The value is the current `Part`. |
| `partSteps(i)` | `ValueListenable<List<SeqStep>>` | steps of part i (0..15; 128 entries) |
| `partBar(i, bar)` | `ValueListenable<List<SeqStep>>` | the 16 steps of one bar of part i (element-wise identity) – pads in Sequencer mode |
| `partMotion(i)` | `ValueListenable<Map<PartParam, List<double?>>>` | motion lanes of part i |
| `partMuted(i)` | `ValueListenable<bool>` | stored mute of part i |
| `partSoloed(i)` | `ValueListenable<bool>` | solo of part i |
| `partAudible(i)` | `ValueListenable<bool>` | effective (not muted and not excluded by a solo) |
| `effectiveMutes` | `ValueListenable<List<bool>>` | any effective mute (16 entries) |
| `mutes` | `ValueListenable<List<bool>>` | stored mutes (16) |
| `partNames` | `ValueListenable<List<String>>` | part names of the current pattern (16) |
| `songs` / `samples` / `recordings` / `loadedSamples` | lists / `int` | project lists changed (element identity) / sample slots loaded in the engine |
| `soloParts` | `ValueListenable<Set<int>>` | = `session.soloParts` |
| `accent(group)` | `ValueListenable<AccentTrack>` | `AccentGroup.drum` / `.synth` |
| `fxSlot(i)` | `ValueListenable<FxSlot>` | FX slot 0..2 of the current pattern |
| `fxChain` | `ValueListenable<FxChain>` | |
| `tube` | `ValueListenable<TubeSlice>` | `TubeSlice{on, gain}` |
| `settings` | `ValueListenable<GlobalSettings>` | any global setting |
| `patternSets` | `ValueListenable<List<List<int?>>>` | pattern-set assignments |
| `song` | `ValueListenable<Song>` | current song edited (identity) |
| `songIndex` | `ValueListenable<int>` | current song |
| `songPosition` | `ValueListenable<int>` | = `gb.songs.position` (playing position, −1) |
| `undo` | `ValueListenable<UndoSlice>` | `UndoSlice{canUndo, canRedo, undoLabel, redoLabel}` |
| `revision` | `ValueListenable<int>` | bumps on **every** project change (incl. silent mute/solo/gesture commits) – for non-UI observers (Agent Link, persistence); never for widgets |

`soundVersion(i)`, `stepsVersion(i)`, `motionVersion(i)` (ints that bump on notify) are handy in `selectKey`s.
`partSound(i).value` is always the current `Part` (also after a mute change, which does not notify).

Selectors (derive your own; lazy, subscribe only while listened):

```dart
// ValueListenable<T> that notifies only when select() changes (== or custom equals).
final ValueListenable<bool> isOn =
    gb.slices.select(gb.slices.partSteps(part), (steps) => steps[step].on);
final ValueListenable<String> name =
    SliceSelector(gb.slices.patternSettings, (s) => s.name);
```

Create selectors once (e.g. in `initState`), not in `build`.
`SliceSelector<S, T>(ValueListenable<S> source, T Function(S) select, {bool Function(T, T)? equals})`
and `SliceSelector.of(Listenable source, T Function() read, {equals})` (any `Listenable`, e.g. a
controller) are public. Slice getters are cached: `partSteps(3)` always returns the same object.

### 17.3 Gestures (continuous controls)

```dart
// on pointer down:
gb.session.beginGesture(#bpm);                 // any Object id (e.g. (#knob, part, param))
// on every move (60–120 Hz):
gb.transport.setBpm(v);                        // or partEditor.setParam, fx.setP1, patterns.setSwing …
// on pointer up / cancel:
gb.session.endGesture();                       // → exactly ONE undo step + one save
```

| Member (`GrooveboxSession`) | Notes |
|---|---|
| `beginGesture(Object id, {String? label})` | opens a gesture (a second `beginGesture` ends the previous one first). `label` overrides the undo label. |
| `endGesture([Object? id])` | commits the latest value, records **one** undo checkpoint (state before the gesture) and schedules one save. Ignored if `id` is given and differs. Always call it (also on cancel). |
| `gestureActive` | `ValueListenable<bool>` |
| `inGesture` / `gestureId` | |

While a gesture is open every setter still sends the engine command **immediately** (audible
latency ≤ 1 audio block). Model commits of coalescing edits (all knob/slider setters) are
throttled to **≤ 30 Hz** (latest value wins), so slices/controllers rebuild at most 30×/s, no
undo checkpoint and no save is made per tick. `slices.bpm` is the exception: it follows every
tick (the tempo display stays live). Discrete edits made during a gesture (e.g. a pad tap with a
second finger) apply immediately and become part of the gesture's undo step.
Convenience wrappers: `transport.beginBpmGesture()` / `endBpmGesture()`,
`partEditor.beginKnob(PartParam p, {int? part})` / `endKnob()`,
`fx.beginKnob(int slot, int which)` / `endKnob()` – they call the session methods.

### 17.4 Mute / solo

`partEditor.setMuted/toggleMute`, `performance.setSolo/toggleSolo/clearSolo` and
`session.setSolo/clearSolo`: one engine command per changed part + the affected slices
(`partMuted(i)`, `partSoloed(i)`, `partAudible(i)`, `effectiveMutes`) + `performance`. No undo
entry, no session notify; the stored mute is saved with its pattern (debounced, incremental).

### 17.5 Pattern switching, persistence (no UI changes needed)

* `patterns.select(i)` / `session.switchPattern` load the pattern as **one** binary blob into
  the engine's PENDING buffer + one commit (web: one transfer; blob cached per pattern
  revision). Latency click → pending is a few ms; the switch still happens at the loop end.
* Saving is incremental and off the interaction path: only changed patterns / songs / globals
  are encoded (web: IndexedDB, one key per pattern/song/global, written in idle time;
  native: encoded in a background isolate, atomic file write), debounced 1.5 s. A one-time
  migration moves the old `localStorage` project into IndexedDB. `session.flushSave()` as before.
* `ProjectRepositoryBase.lastSaveError` (`ValueListenable<String?>`) as before;
  `lastSaveDuration` (`ValueListenable<Duration?>`) is new.

### 17.6 `PerfStats` — `gb.perf` (overlay / diagnostics)

| Member | Notes |
|---|---|
| `enabled` (get/set) | collection on/off (default: off in release, cheap when on) |
| `snapshot` | `ValueListenable<PerfSnapshot>` – updated ≤ 2×/s while enabled |
| `reset()` | clears the window |
| `PerfStats.countRebuild([String? tag])` | static; call from a widget `build` to count rebuilds (debug overlay) |

`PerfSnapshot`: `frames`, `buildMs` / `rasterMs` (`PerfDist{p50, p95, max, avg}`, from
`SchedulerBinding.addTimingsCallback`), `longTasks` (count, `longTaskMs` total; web only,
`PerformanceObserver` > 50 ms), `commandsPerFrame`, `bytesPerFrame` (`PerfDist`),
`notifiesPerFrame` (`PerfDist`, slices + controllers), `rebuildsPerFrame` (`PerfDist`, from
`countRebuild`), `tickMs` (`PerfDist`, session tick incl. readouts), `saves`, `lastSaveMs`,
`maxSaveMs`, `droppedCommands`, `underruns` (web readout block, if reported), `transport`
(`'sab'`, `'postMessage'`, `'ffi'`, `'fake'`). `toJson()` for copy/paste.

**Benchmark.** `PulseboxBench(gb).run()` → `Future<Map<String, Object?>>` (JSON) with scenarios
`bpmDrag` (2 s at 60 Hz in one gesture), `muteToggles` (16×), `patternSwitches` (10×),
`idle` (5 s): per scenario main-thread ms `p50`/`p95`/`max` per frame/action, `commands`,
`bytes`, `notifies`, `rebuilds`. On the web `main.dart` registers
`globalThis.pulseboxBench.run()` → `Promise<string>` (JSON); run it from the DevTools console.
The project is restored afterwards (benchmark edits are undone, not saved).

### 17.7 Notes for tests / tooling

* `FakeAudioEngine(patternBlobs: true)` makes the session push patterns as blobs (decoded by the
  reference decoder, float32-rounded like the engine); default `false` = plain commands.
* `session.usesPatternBlobs`, `session.patternBlob(pattern, overrides)` (cached per pattern
  revision), `session.lastTickMicros`, `session.previewBpm(v)`.
* `package:pulse_engine` exports the wire codecs: `CommandBatchEncoder`, `decodeCommandBatch`,
  `PatternBlobEncoder`, `decodePatternBlob`, `ReadoutBlock`, `decodeOutEvents`, `WireConst`, and
  the optional engine interface `EngineWire` (`supportsPatternBlobs`, `transportName`,
  `bytesSent`, `readout`).
* Repositories: `ProjectDelta`, `ProjectKeys`, `suspendSaves()` / `resumeSaves()`,
  `lastDelta`, `savesCompleted`, `keysWritten`.

---

## 18. Songs as block playlists (UX v5 §3) – additive

**Model.** A song is still up to 256 positions (one loop each; playback, export and events are
unchanged), now grouped into **blocks** (pattern × repeats). `SongPosition.repeat` (bool, JSON
`"repeat": true`, default false) = "repeats the previous position" (same block); only valid when
pattern / noteOffset / bpm / mutes equal the previous position (`samePlayback`), the `Song`
constructor clears invalid flags. `Song.blocks` → `List<SongBlock{index, start, repeats, end,
pattern, position, contains(pos)}>`, `blockIndexOf(pos)`. Block edits (events move with their
loops): `insertBlock(block, pos, {repeats})`, `appendBlock`, `withBlockRepeats(block, n)`,
`deleteBlock`, `moveBlock(from, to)`, `duplicateBlock` (copy = own block, events copied),
`updateBlock(block, f)`. **JSON / migration:** the writer emits `"blocks": true` per song; a song
without it (older files, agent `song.put`) is read with `Song.groupRepeats` (equal neighbours →
one block). Schema: `docs/schema/pulse_project.v3.schema.json` (`Song.blocks`,
`SongPosition.repeat`). `SongArranger.summary` lists blocks (`"A01 x2, A02(+3)"`),
`SongArranger.blockLabel(b)`, `blockSeconds(song, b)`.

**`SongController` (`gb.songs`)** – each call is one undo step; while the edited song plays the
playing loop is remapped (same loop of the same block) and the next loop re-queued at the loop
end (a deleted playing block finishes its loop, then the block that took its place follows):
`blocks`, `blocksOf([i])`, `playingBlock` (-1 unless the selected song plays; derive from
`position`), `addBlock(pattern, {repeats})`, `insertBlock(at, pattern, {repeats})`,
`setBlockRepeats(block, n)` (coalesced), `deleteBlock`, `moveBlock(from, to)`,
`duplicateBlock`, `setBlockPattern`, `setBlockTranspose(block, semis)`,
`setBlockBpm(block, bpm?)`, `setBlockMutes(block, mutes?)`, `captureBlockMutes(block)`,
`playBlock(block)`. Song list: `usedSongs` (non-default songs + selected), `nextFreeSong`,
`newSong({name})` → index / -1 (selects it), `duplicateSong([i])`, `deleteSong([i])` (slot
becomes empty, `nextSong` links to it cleared, selection moves to another song). Position-level
APIs (§16.11) keep working.

**UI.** Song tile: title (song list sheet), ▶ PLAY SONG / ■ STOP + status, horizontal block
timeline (tap = select, long-press-drag = move, + BLOCK), block editor (−/+, duplicate, delete
with Undo toast), EXPORT WAV, EDITOR…. Song page: vertical playlist + collapsed **Advanced**
(per-block transpose / tempo / mutes, song tempo + lock, mute hold, next song, song event
recording with explanation, tools). Event recording is no longer on the tile.

**Steps tile (UX v5 §5).** Lanes have their own colour (`stepLaneColor`), an explanation line
(`steps-lane-hint`), ACCENT LEVEL slider (`SequencerController.setAccentLevel` in a gesture),
a "join group" action when the selected part is not in that accent group
(`partEditor.setAccentGroup`), roll hit count (`patterns.setRollType`), faint note dots in the
accent / roll lanes, accent bar + roll mark on notes; long-press = step edit in every lane.

---

## 18. Recordings (UX v5 §1/§2) – `gb.recordings` (`RecordingsController`)

Two unambiguous record buttons: **● Rec notes** (Pads tile, `transport.toggleTake`) writes
notes / motion into the pattern; **⏺** (top bar, `AudioRecordButton`) records audio into the
**Recordings library**.

| Member | Notes |
|---|---|
| `state` (`ValueListenable<AudioRecState>`: idle / recording / paused / saving), `isRecording` | ⏺ state |
| `elapsed` (`ValueListenable<Duration>`, ≤ 10 Hz), `source` (`ValueNotifier<RecordingSource>`: master / mic) | timer, source of the next take |
| `start({source})`, `pause()`, `resume()`, `togglePause()`, `stop()` → `AudioRecordingMeta?` | stop saves automatically (no dialog); `lastSaved` fires for the "Recording saved · Open" toast |
| `audio` (`ValueListenable<List<AudioRecordingMeta>>`, newest first), `entries` (`List<RecordingEntry>`: `AudioRecordingEntry` / `EventRecordingEntry`), `entriesListenable` | library (audio + `project.recordings`) |
| `AudioRecordingMeta{id, name, createdAt, source, frames, channels, sampleRate, bpm, pattern, song, duration, wavBytes}` | metadata |
| `play(entry, {fromSeconds})`, `stopPreview()`, `previewing` (`ValueListenable<String?>`), `previewPosition` (`ValueListenable<double>` s), `canPreviewAudio` | audio preview on the output (web: bridge `previewPlay`), event entries replay in the app |
| `loadPeaks(id)` / `peaksOf(id)` | waveform min/max pairs |
| `download(id)` (16-bit WAV), `rename(entry, name)`, `useAsSample(id)` (adds + assigns to the selected part), `delete(entry)` + `undoDelete()` | |
| `persistent` | false only when the browser refuses IndexedDB |

Audio source: the engine's **recorder tap** (`RecorderTap`, web: chunks streamed from the
AudioWorklet – no preallocated capture buffer, no length limit, pausable) or the engine capture
(native) in segments (pause = segment end, roll-over every 300 s). Storage: web IndexedDB
`pulsebox_media` (`recordings`, `recording_meta`; sample audio now also persists there,
store `samples`), native `<documents>/Pulsebox/recordings/<id>.wav|json`. The library is
app-wide (not part of the project or pattern undo). `sampler.startMasterRecording` /
`masterTake` remain as legacy API; the UI no longer uses them.

**Ribbon** (`gb.ribbon`): `toggleRecord()` mirrors ● Rec notes (`transport.toggleTake`) and
starts playback (with count-in) when stopped; `recordStatus` (`RibbonRecordStatus` live / armed /
countIn / recording) + `recordStatusListenables` drive the tile's hint line. Ribbon notes arrive
as engine ARP events and `LiveRecorder` writes them into the selected part of the current
pattern while recording and playing (visible in Steps immediately).

New tile `TileId.recordings` (appended) and page `PulsePage.recordings` (appended). Every tile
menu has **Help** (`tile_help.dart`).

## 18. Dynamic FX slots (UX v5 §4) – additive

1..8 FX slots per pattern (engine `PE_FX_SLOTS_MAX` = 8, default 3); per-slot routing
**input = "Parts" or "Slot k"** (k < slot: no cycles by construction) replaces the global chain
modes; each part picks "FX: off / Slot 1..n". All edits are undoable; the old API keeps working.

### 18.1 Engine package
| Item | Notes |
|---|---|
| `PeConst.fxSlotsMax` (8), `PeConst.fxSlots` (3 = default count), `PeConst.fxWatchBase` (32), `fxWatchRunning` (5) | |
| `GlobalParam.fxSlotCount` (id 29, pattern-scoped, 1..8, default 3), `GlobalParam.count` = 30 | |
| `FxParam.input` (4, pattern data): -1 parts, k = slot k's output | `EngineCommand.setFxParam` validates `-1 ≤ k < slot`; slots 0..7 everywhere |
| `PartParam.fxSelect` max 7 | a slot ≥ count does not exist → the part plays dry |
| `FxChain.inputs` / `FxChain.fromInputs(list)` | legacy mode ↔ slot 1/2 inputs (same mapping as the engine alias) |
| `EngineCommand.setWatchPairs(pairs)` | raw watch pairs incl. FX pseudo-parts `(32 + slot, param)` |
| `AudioEngine.liveFx(slot 0..7, param)` | web: slots ≥ 3 / `input` from watch pseudo-pairs (`WebPulseEngine` appends P1/P2/ON of slots 3..7 to every watch list) |
| `PatternBlobEncoder` / `decodePatternBlob` | blob minor 1: FX section n ≤ 8, section 8 FX_ROUTING (written only after an explicit `FxParam.input`; all 8 inputs) |
| `FakeAudioEngine` | 8 slots, `fx[slot][4]` = input, `fxInputs`, `fxSlotCount`, chain alias |
| bindings | `pe_get_fx_running_mask`, `pe_pattern_blob_minor` |

### 18.2 Models
| Item | Notes |
|---|---|
| `FxSlot.input` (-1 default), `isChained`, `FxSlot.added()` | JSON `"input"` (optional) |
| `GroovePattern.fx` | 1..8 slots; `fxSlotCount`, `fxInputs`, `consumedFxSlots`, `partsFeeding(slot)` |
| `GroovePattern.fxChain` | now a **getter** (legacy view: chain mode equal to the routing, else parallel); constructor/`copyWith(fxChain:)` still accepted = sets the slot 1/2 inputs |
| `withFxSlotAdded([slot])`, `withFxSlotRemoved(i)`, `withFxSlotMoved(from, to)` | remap part targets, FX-select motion and inputs; a link that would point forward after a move is dropped |
| `MigrationFxSlots` (`data/models/migration_fx_slots.dart`) | v3 JSON (3 slots + `fxChain`) → inputs; marker `"fxRouting": "slots"`; `patternJson(map)` |
| JSON | writes `fxRouting`, `fx[i].input`, and `fxChain` (legacy view); schema v3 has both as optional fields |

### 18.3 `FxController` (`gb.fx`) additions
| Member | Notes |
|---|---|
| `slotCount`, `canAddSlot`, `canRemoveSlot`, `slotLabel(i)` | |
| `addSlot([FxSlot]) → int?` | "+ Slot" (Reverb Hall, ON); null at 8 |
| `removeSlot(i)` | parts that fed it → FX off; higher slots shift down; re-push (blob) |
| `moveSlot(from, to)` | drag reorder; parts/inputs/motion follow; re-push. Tails of moved slots restart (DSP state stays with the engine index) |
| `setSlotInput(i, input)`, `inputOf(i)`, `inputChoices(i)`, `isConsumed(i)`, `slotsFedBy(i)` | routing |
| `setPartTarget(part, int? slot)`, `partTarget(part)` | "FX: off / Slot n" in one undo step (send + select) |
| `setChain(FxChain)` | legacy: sends `PE_G_FX_CHAIN` (engine alias sets slot 1/2 inputs) |
| dependencies | `slices.fxSlot(0..7)`, `slices.fxSlotCount`, `slices.fxTargets` (new slices; `fxTargets[part]` = -1 or slot) |

`PerformanceController.touchFxSlot` is clamped to the existing slots; `setTouchFxSlot` accepts any
existing slot. UI: FX slots tile = reorderable slot cards (handle, ON, TYPE, XY, remove, IN row,
P1/P2, part chips, "→ MIX / FX n"), "+ Slot"; Master FX tile: tap = next slot, long-press =
`showFxSlotPicker`; `FxSelectRow` (Sound tile FX tab, part settings) lists FX OFF + n slots.
