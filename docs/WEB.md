# Pulsebox Web – Architektur (ADR-002)

`dart:ffi` existiert im Browser nicht. Damit Web dieselbe Engine nutzt (gleicher
Klang, gleiche Tests), wird der C++-Core **ohne miniaudio** nach WebAssembly
(wasm32-wasi, Reactor-Modell, gebaut mit `zig c++`) kompiliert und in einem
**AudioWorklet** ausgeführt. Audio-I/O übernimmt WebAudio.

```
Dart (main thread)                JS main thread                 AudioWorkletGlobalScope
WebPulseEngine ──js_interop──►  window.pulsebox  ──port.postMessage──►  PulseProcessor
  (AudioEngine)                  (pulse_bridge.js)  ◄──state (~60 Hz)──   wasm instance: pe_render(128)
```

## JS-Vertrag: `window.pulsebox` (app/web/pulse/pulse_bridge.js)
| Member | Beschreibung |
|---|---|
| `init(): Promise<void>` | Erzeugt `AudioContext({latencyHint:'interactive'})`, lädt `pulse/pulse_worklet.js` + `pulse/pulse_engine.wasm` (kompiliertes `WebAssembly.Module` wird an den Worklet gepostet), legt `AudioWorkletNode` (stereo out) an. Idempotent. |
| `resume(): Promise<void>` | `audioContext.resume()` – muss aus einer User-Geste aufgerufen werden. |
| `isRunning: boolean` | AudioContext-State === 'running'. |
| `sampleRate: number` | |
| `cmd(name: string, a?, b?, c?, d?, e?, f?): void` | Ruft eine Kommando-Funktion des C-ABI auf (`pe_set_part_param`, `pe_set_global_param`, `pe_set_step`, `pe_clear_pattern`, `pe_play`, `pe_stop`, `pe_note_on`, `pe_note_off`). Wird gepuffert und pro Microtask gebündelt gepostet; der Worklet führt sie vor dem nächsten `pe_render` in Reihenfolge aus. Vor `init()` aufgerufene Kommandos werden gepuffert. |
| `state` | Zuletzt vom Worklet gemeldeter Zustand: `{playing:boolean, step:number, partLevels:number[8], masterLevel:number, framesRendered:number, dropped:number}` |
| `lastError: string|null` | |

Das Feld `playing` wird zusätzlich sofort beim `cmd('pe_play'|'pe_stop')` lokal gesetzt
(gleiche Semantik wie nativ `pe_is_playing`).

## Dart
`package:pulse_engine` exportiert `createAudioEngine()` per Conditional Import:
nativ → `PulseEngine` (FFI), Web → `WebPulseEngine` (js_interop), sonst Fake.
Auf Web zeigt die App ein „Tap to start audio“-Overlay (Autoplay-Policy).

## Build & Tests (Web)
```
packages/pulse_engine/web_build/build_wasm.sh        # -> app/web/pulse/pulse_engine.wasm (~64 KB)
node packages/pulse_engine/web_build/test_wasm.mjs   # Engine-Test, schreibt web_build/out/web_demo.wav
node packages/pulse_engine/web_build/test_worklet.mjs  # Worklet + Bridge mit Mocks
```
- Toolchain: `python3 -m ziglang c++` (pip `ziglang`, zig 0.17.1) mit `-target wasm32-wasi
  -mexec-model=reactor -O3 -msimd128 -fno-exceptions -fno-rtti -DPE_NO_DEVICE`. Kein emscripten.
  Die `.wasm` liegt eingecheckt in `app/web/pulse/`; nach Änderungen an `src/` neu bauen.
- `PE_NO_DEVICE` (src/pulse_engine.cpp, ein geschützter Abschnitt; unity.cpp lässt miniaudio weg):
  `pe_start_audio` → `PE_ERR_DEVICE`, `pe_stop_audio` → `PE_ERR_STATE`, sonst identisch zu nativ.
- Ohne Exceptions (`PE_TRY`/`PE_CATCH_ALL` werden zu normalen Blöcken): ein Allokationsfehler in
  `pe_create` trapt statt `NULL` zu liefern. Nativ unverändert.
- Exporte: alle `pe_*`, `malloc`/`free` (Renderpuffer des Worklets), `memory`, `_initialize`.
  Verbleibende Importe: `wasi_snapshot_preview1.fd_write/fd_seek/fd_close` (nur abort/stdio);
  der Worklet stellt Stubs für diese und generisch für jeden weiteren WASI-Import bereit.
- Denormals: WebAssembly hat kein FTZ/DAZ. Die Software-Guards (`flushDenormal`, Idle-Schwellen)
  reichen: `test_wasm.mjs` prüft, dass sich nach 60 s Ausklang keine Subnormals im Speicher
  ansammeln (ohne Guards: ~28 000 Subnormals, ~17× höhere CPU-Last).
- Messwerte (Node 22, x86-64): Demo-Groove bit-identisch zur nativen Version (16-bit-WAV),
  Worst-Case-Last (8 Parts, Reverb, 128-Frame-Quanta) ~40× Echtzeit (~2.5 % eines Kerns).

### Worklet-Protokoll (pulse_worklet.js ↔ pulse_bridge.js, intern)
- main → worklet: `{type:'init', module}`, `{type:'cmds', seq, cmds:[[name,a..f],…]}`, `{type:'dispose'}`
- worklet → main: `{type:'ready', sampleRate, abiVersion}`, `{type:'error', message}`,
  `{type:'state', playing, step, partLevels, masterLevel, framesRendered, dropped, ackSeq}` (~60 Hz)
- `ackSeq` = zuletzt vollständig angewendeter Batch; bis dahin hält die Bridge den lokal gesetzten
  `playing`-Wert (kein Flackern). Max. 1024 Kommandos pro Quantum (Engine-Queue: 4096).
- `init()` resolved, sobald der Node erzeugt und das Modul gepostet ist (nicht erst nach `ready`,
  damit es bei suspendiertem AudioContext nicht hängt); Fehler danach landen in `lastError`.
- Assets werden relativ zur URL von `pulse_bridge.js` aufgelöst (funktioniert mit `--base-href`).

---

# v2-Vertrag (ABI 2) – ersetzt die Tabelle oben, wo abweichend

`window.pulsebox` (pulse_bridge.js) – alle bisherigen Member bleiben, Erweiterungen:

| Member | Beschreibung |
|---|---|
| `cmd(name, ...args)` | bis zu 10 Argumente. Erlaubt: alle Funktionen der Gruppen *Commands: pattern data*, *Commands: performance* sowie `pe_sample_set_points`, `pe_sample_free` aus `pulse_engine.h` v2. `NaN` ist als Argument zulässig (Motion löschen). |
| `state` | `{playing, step, loopCount, pending, partLevels:number[16], masterLevel, inputLevel, liveParams:number[16*25] (Index part*25+param, nur Motion-Parameter aktuell, sonst NaN), liveGlobals:{mfxOn,mfxX,mfxY}, captureFrames, captureState, framesRendered, dropped}` |
| `tables` | nach `init()`: `{osc:[{name,category}], filter:[{name,category}], mod:[name], ifx:[name], mfx:[name], groove:[name], arp:[name]}` (aus einer Main-Thread-Wasm-Instanz gelesen; vor init: `null`) |
| `enableInput(): Promise<void>` | `getUserMedia({audio:{echoCancellation:false,noiseSuppression:false,autoGainControl:false}})`, an den Worklet-Eingang anschließen. |
| `loadSample(slot, data:Float32Array, frames, channels, sampleRate, start, end, loopStart, rootNote): Promise<void>` | überträgt (transfer) in den Worklet: alloc → copy → commit → set_points. |
| `captureStart(source, channels, maxFrames): void` / `captureStop(): Promise<{data:Float32Array, frames, channels, sampleRate}>` | Sampling/Resampling. |
| `renderOffline(cmds:Array<Array>, samples:Array<{slot,data,frames,channels,sampleRate,start,end,loopStart,rootNote}>, frames, sampleRate): Promise<Float32Array>` | Export: eigene Main-Thread-Wasm-Instanz, rendert in Chunks (UI bleibt flüssig), liefert interleaved Stereo. |
| `midi.requestAccess(): Promise<boolean>`, `midi.inputs`/`midi.outputs` (`[{id,name}]`), `midi.poll(): Array<{data:number[], time:number}>` (seit letztem Poll, max 512), `midi.send(outputId|null=alle, data:number[])` | Web MIDI. |
| `downloadFile(name, bytes:Uint8Array, mime)` / `pickFile(accept): Promise<{name, bytes:Uint8Array}|null>` | Export/Import von `.pulse`- und `.wav`-Dateien. |

## v2-Implementierungsnotizen (E-core)

- **Build:** `web_build/build_wasm.sh` exportiert automatisch jede `PE_API`-Funktion aus
  `pulse_engine.h` (+ `malloc`/`free`). `pulse_engine.wasm` ≈ 155 KB, Importe weiterhin nur
  `wasi_snapshot_preview1.fd_write/fd_seek/fd_close`.
- **Worklet-Protokoll v2** (intern, `pulse_worklet.js` ↔ `pulse_bridge.js`):
  main → worklet `init`, `cmds {seq, cmds}`, `loadSample {id, slot, data(transfer), frames, channels,
  sampleRate, start, end, loopStart, rootNote}`, `captureStart {source, channels, maxFrames}`,
  `captureStop {id}`, `dispose`; worklet → main `ready {sampleRate, abiVersion:2}`, `state` (v2-Felder,
  ~60 Hz), `sampleLoaded {id, ok, error}`, `captured {id, data(transfer), frames, channels, sampleRate}`,
  `error`. `loadSample`/`capture*` laufen durch dieselbe geordnete Queue wie `cmds` (die Bridge flusht
  ausstehende `cmd()`s vorher), Reihenfolge = Aufrufreihenfolge. Max. 8192 Kommandos pro Quantum
  (Engine-Queue: 32768 Einträge à 24 Byte).
- **Eingang:** Node mit `numberOfInputs:1, channelCount:2, channelCountMode:'explicit'`; `process()`
  interleaved `inputs[0]` (Mono wird verdoppelt) in einen festen Wasm-Puffer → `pe_render(e, in, out, n)`.
  Ohne angeschlossenen Eingang wird `NULL` (Stille) übergeben.
- **Capture:** `pe_capture_stop` wirkt im nächsten Engine-Block; `pe_capture_read` liefert bis
  `pe_get_capture_state()==2` `PE_ERR_STATE`. Der Worklet pollt nach `captureStop` und antwortet mit
  `captured` (auch wenn das Maximum vorher erreicht wurde; ohne Aufnahme: leeres Ergebnis).
- **Garbage:** der Worklet ruft `pe_collect_garbage` nach jedem `loadSample` und ~1×/s.
- **Tabellen / renderOffline:** eigene Main-Thread-Instanz desselben `WebAssembly.Module`;
  `renderOffline` rendert in 8192-Frame-Chunks und gibt nach ~30 ms Rechenzeit per `setTimeout` an die
  Event-Loop ab; Ergebnis ist bit-identisch zu einem direkten Render.
- **MIDI:** `midi.poll()` liefert max. 512 Events (älteste werden verworfen), `time` = `event.timeStamp`.
- **Native == Wasm:** `native_test/tools/render_demo` zeichnet die exakte Aufrufsequenz als
  `native_test/out/demo_v2_script.json` auf; `test_wasm.mjs` spielt sie nach → bit-identisch (max |diff| 0).

### Semantik-Klarstellungen (C-ABI v2, für die Dart-Seite)
- `pe_start_audio(e, 1)`: Duplex; schlägt das fehl (kein Eingang/keine Berechtigung), wird ein reines
  Playback-Device geöffnet und trotzdem `PE_OK` geliefert (Eingang still, Input-Level 0).
- `pe_commit_pending(AT_LOOP_END)` bei gestopptem Transport → sofort; `pe_stop` mit wartendem Commit →
  Commit sofort. Loop-Ende = Rücksprung im normalen Ablauf; während Step-Jump zählt kein Loop-Ende
  (Commit wartet bis Step-Jump endet).
- `pe_get_live_param` für nicht-motionfähige Parameter / ungültige Indizes: `NaN`.
  `pe_get_live_global`: MFX_ON/X/Y effektiv (Motion/Touch), alle anderen = aktueller Wert.
- `pe_sample_set_points`: `end == 0` = ganzes Sample (sonst `end > start`); Punkte bleiben über
  Commits erhalten und werden beim Notenstart auf die Sample-Länge geklemmt; `pe_sample_free` setzt sie
  zurück. Ein Commit/Free blendet laufende Stimmen des alten Puffers aus (3 ms) und gibt ihn erst danach
  (≥10 ms, nach Prüfung aller Stimmen) an `pe_collect_garbage` zurück. Max. 512 ausstehende Puffer
  (danach `PE_ERR_QUEUE_FULL` bis zur nächsten Garbage-Collection).
- `pe_set_step` mit Mono-Parts/Drums: nur die erste gültige Note; alle Noten -1 → Note 60.
- Pegel: der Core normiert jedes Oszillator-Modell (Lautheitstrim pro Modell, `engine/level_trims.inc`,
  gemessen mit `native_test/tools/level_probe`) und gibt Poly1/Poly2 −3 dB Headroom pro Stimme. Bei
  LEVEL 0.8 liegen Kick/Snare/Hat/Bass/Pad innerhalb ±1.5 dB; ein typisches volles Pattern der
  Werks-Defaults ≈ −12 LUFS integriert bei Pattern-Level 0.8 / Master 0.8 (Soft-Knee-Limiter ab −2.5 dBFS,
  Ceiling −0.5 dBFS).

---

# v3-Vertrag (ABI 3) – Erweiterungen gegenüber v2

Gilt ab `pulse_engine.wasm` mit `abiVersion: 3` (`ready`-Nachricht). Alles aus dem v2-Vertrag bleibt gültig.
Semantik der C-Funktionen: `pulse_engine.h` v3 + `docs/DESIGN_DECISIONS.md` §3 und „v3 decisions“.

## `window.pulsebox` – neue/erweiterte Member

| Member | Beschreibung |
|---|---|
| `cmd(name, ...args)` | Zusätzlich erlaubt (gleiche Argumentreihenfolge wie im C-ABI, ohne Engine-Handle): `pe_set_fx_param(slot, param, value)`, `pe_set_fx_motion(slot, step, on, p1, p2)`, `pe_clear_fx_motion(slot)`, `pe_pause()`, `pe_resume()`, `pe_set_step_jump128(m0, m1, m2, m3)` (uint32; JS-Zahlen > 2³¹ sind ok), `pe_roll_hold(part, on)`, `pe_ribbon(part, touching, position, slider, retrigger)`, `pe_pitch_bend(part, semitones)`, `pe_add_timed_event(tick, type, part, param, value, value2)`, `pe_clear_timed_events()`, `pe_bpm_scan_start(seconds)`, `pe_bpm_scan_cancel()`. Part-Indizes 16/17 (Akzent-Parts) bei `pe_set_step`, `pe_set_motion`, `pe_set_part_param` (nur `PE_P_LEVEL`), `pe_clear_motion`. |
| `state` (erweitert) | v2-Felder plus `transport` (0 stop, 1 play, 2 pause), `tick` (Loop-Tick, −1 gestoppt), `liveParams: number[18*40]` (Index `part*40+param`; nur motionfähige Parameter, sonst NaN; Parts 16/17 nur LEVEL), `liveFx: number[3*4]` (Index `slot*4+pe_fx_param`: type, p1, p2, on – effektiv), `bpmScan: {state, result, confidence}` (`result` NaN wenn keins), `droppedEvents`, `tubeOn`. `playing` ist während Pause `false`. |
| `onEvents: ((events) => void) \| null` | Callback für den Engine-Event-FIFO (`pe_poll_events`). Wird pro Worklet-Nachricht mit einem Array `[{frame, tick, type, part, note, velocity, step, reserved}]` aufgerufen. `type`: 0 Note-on, 1 Note-off (Sequencer), 2/3 Arp-/Ribbon-Note on/off, 4 Loop-Start, 5 BPM-Scan fertig (`reserved` 1 ok / 0 fehlgeschlagen). |
| `pollEvents(): Array` | Alternative zu `onEvents`: alle seit dem letzten Aufruf eingegangenen Events (max. 4096, älteste werden verworfen). Solange `onEvents` gesetzt ist, bleibt diese Liste leer. |
| `frameToTime(frame): number` | Rechnet einen Engine-Frame (`event.frame`) in `AudioContext.currentTime`-Sekunden um (Anker = letzte Worklet-Nachricht: `frame0`, `time0`), z. B. für zeitgestempelten MIDI-Out: `performanceNow + (frameToTime(f) − ctx.currentTime)*1000 + outputLatency`. |
| `romGenerate(first, count): Promise<number>` | Erzeugt Pulse-ROM-Wellen `[first, first+count)` **im Worklet** (eine Welle pro Render-Quantum, damit kein Dropout entsteht) und zusätzlich lazy in der Main-Thread-Instanz für `renderOffline`. Resolved mit der Anzahl veröffentlichter Wellen. `romState(index)` liefert danach 1. |
| `romState(index): number` | 0 fehlt, 1 bereit (Worklet-Seite, aus `romReady`-Nachrichten gespiegelt). |
| `tables` (erweitert) | zusätzlich `rom: [{name, category}]`, `oscInfo: [{waves: string[], edit1: {name, unit}, edit2: {name, unit}}]` (Index = Osc-Typ), `fxInfo: [{p1: {name, unit}, p2: {name, unit}}]` (Index = MFX-Typ), `chords: string[16]`. |
| `renderOffline(cmds, samples, frames, sampleRate, options?)` | `options.channels` 2 (Default) oder 4 (`pe_render_multi`: main L/R + aux L/R interleaved), `options.rom` = Array der ROM-Indizes, die vorher in der Offline-Instanz erzeugt werden (oder `true` = alle). `cmds` darf alle v3-Kommandos enthalten (inkl. Timed Events). |

## Worklet-Protokoll v3 (intern)

- main → worklet zusätzlich: `{type:'romGenerate', id, first, count}`.
- worklet → main: `ready {sampleRate, abiVersion: 3}`; `state` mit den v3-Feldern; `{type:'events', frame0, time0,
  data: Float64Array}` (8 Werte pro Event: frame, tick, type, part, note, velocity, step, reserved; transferiert),
  gesendet in jedem Quantum, in dem Events anfielen (Latenz ≤ 1 Quantum); `{type:'romReady', id, first, count, done}`.
- Jede `state`-Nachricht trägt `frame0` (= `framesRendered`) und `time0` (= Worklet-`currentTime` am Ende desselben
  Quantums) für `frameToTime`.
- `pe_render_multi` wird im Worklet nicht benutzt (Aux ist im Stereo-Ausgang gemischt).

## v3-Implementierungsnotizen (E-core3)

- **Build:** unverändert `web_build/build_wasm.sh` (exportiert jede `PE_API`-Funktion automatisch, inkl. aller
  v3-Funktionen). `pulse_engine.wasm` ≈ 430 KB (enthält das Pulse-ROM-Rezeptwerk), Importe weiterhin nur
  `fd_write/fd_seek/fd_close`. `pe_abi_version()` = 3; Bridge/Dart müssen auf 3 prüfen.
- **Kommando-Signaturen** (Worklet `COMMANDS`, `'u'` = uint32): `pe_set_fx_param 'iif'`, `pe_set_fx_motion 'iiiff'`,
  `pe_clear_fx_motion 'i'`, `pe_pause ''`, `pe_resume ''`, `pe_set_step_jump128 'uuuu'`, `pe_roll_hold 'ii'`,
  `pe_ribbon 'iiffi'`, `pe_pitch_bend 'if'`, `pe_add_timed_event 'iiiiff'`, `pe_clear_timed_events ''`,
  `pe_bpm_scan_start 'f'`, `pe_bpm_scan_cancel ''`. Max. 8192 Kommandos pro Quantum (Engine-Queue jetzt 65536).
- **Events:** der Worklet ruft nach jedem Quantum `pe_poll_events` (max. 256 pro Quantum in einen festen
  Wasm-Puffer) und postet nur, wenn Events anfielen. `frame` ist der absolute Engine-Frame (gleiche Zeitachse
  wie `framesRendered`); `frame0`/`time0` = Frames bzw. `currentTime` am **Ende** des Quantums. MIDI-Out-Zeitpunkt:
  `frameToTime(ev.frame)` (Kontextzeit) → in `performance.now()`-Zeit umrechnen (`ctx.getOutputTimestamp()`), plus
  `ctx.outputLatency`. Lokaler Puffer der Bridge: 4096 Events (älteste verworfen), Engine-FIFO: 8192
  (`state.droppedEvents` zählt Überläufe).
- **Transport:** `cmd('pe_pause')`/`cmd('pe_resume')` setzen `state.transport`/`state.playing` sofort lokal (wie
  `pe_play`/`pe_stop`), bis der Worklet den Batch bestätigt.
- **ROM:** `romGenerate` erzeugt eine Welle pro Render-Quantum im Worklet (`pe_rom_generate(e, i, 1)`, 278 Wellen ≈
  278 Quanten ≈ 0.75 s). Für `renderOffline` werden die in `options.rom` genannten Wellen synchron in der
  Offline-Instanz erzeugt (vor den Kommandos). Ein Cache (IndexedDB) ist Sache der Dart-Seite (WP11); externe
  ROM-Wellen gehen über `loadSample(PE_ROM_SLOT_BASE + i, …)`.
- **Tabellen:** `tables.rom` (278 Einträge, Kategorien `pe_rom_category`), `oscInfo` (WAVE-Namen + EDIT1/2-Name/Einheit
  aus `pe_osc_*`), `fxInfo` (`pe_fx_param_name/unit`), `chords` (16).
- **Native == Wasm:** `native_test/tools/render_demo_v3` schreibt `out/demo_v3.wav` + `out/demo_v3_script.json`
  (`{sampleRate, segments:[{cmds, frames}]}`); `test_wasm.mjs` spielt das Skript nach → max. 1 LSB (16 bit)
  Abweichung (nur Rundung der WAV-Quantisierung). Das v2-Demo bleibt bit-identisch zur v2-Engine.
- **Tests:** `node web_build/test_wasm.mjs` (592 Checks inkl. v3-Demo und v3-Worst-Case),
  `node web_build/test_worklet.mjs` (117 Checks inkl. Events, Pause/Resume, Step-Jump mit Bit 31, ROM, liveFx).

---

# Wire v1 (ADR-004 R3/R4/R5/R7) – Erweiterungen gegenüber v3

Normative Formate: `docs/PERFORMANCE.md` → „Wire formats“ (W1 Batch, W2 Pattern-Blob, W3 Readout/Events).
Alle v3-Member bleiben (Kompatibilität), `cmd()` wird intern in denselben Binärstrom kodiert.

## `window.pulsebox` – neue Member

| Member | Beschreibung |
|---|---|
| `cmdBatch(u8: Uint8Array)` | Ganze Binär-Records (W1). Wird sofort kopiert und geflusht (Aufrufer darf den Puffer wiederverwenden). Framing wird geprüft: ein kaputter Batch (abgeschnittener Record, Host-Opcode ≥ 0xFF00) wird komplett verworfen (`lastError`), damit er nie den Ring vergiftet. Transport-Ops 11/12/22/23 setzen `state.playing/transport` sofort lokal (wie `cmd`). |
| `loadPatternBlob(u8, target)` | Hängt Op 33 (extended) an den Strom an; `target` 0 ACTIVE / 1 PENDING. Reihenfolge mit allen anderen Kommandos bleibt erhalten. |
| `setWatch(pairs)` | `Int32Array`/`number[]` flach `[part, param, …]`, max. 64 Paare (Op 32). |
| `readState(): number` | Kopiert den neuesten konsistenten Readout-Block (W3, 128 Wörter) nach `readoutI32`/`readoutF32` (persistente Views auf **einem** 512-Byte-`ArrayBuffer`). Rückgabe: Sequenznummer (≥ 0) oder −1 (noch nichts). |
| `readoutI32`, `readoutF32` | s. o., einmal in Dart wrappen. |
| `drainEvents(): number` | Rohe 24-Byte-`pe_out_event`s nach `eventsU8`/`eventsI32` (Kapazität 4096); Rückgabe Anzahl. Ab dem ersten Aufruf werden keine Legacy-Event-Objekte mehr erzeugt. |
| `wire` | `{version: 1, blobVersion: 1, sab: boolean}` (nach `init()`). |
| `perf` | 1-Hz-Zähler: `mode` ('sab'/'transfer'), `cmdsPerSec` (angewendete Records), `bytesPerSec`, `batchesPerSec`, `quanta`, `maxProcessMs`/`avgProcessMs` (Worklet `process()`, 1-s-Fenster), `underrunEstimate` + `audioClockDeficitMs` (Audio-Clock vs. Wanduhr, > 2 Quanten Rückstand pro Sekunde), `ringUsedBytes`, `ringHighWater`, `ringCapacity`, `overflowWaits`, `blobsLoaded`, `blobsRejected`, `recordsRejected`, `droppedCommands`, `droppedEvents`, `eventRingDropped`, `playoutFallbackFrames` (`AudioContext.playoutStats`, falls vorhanden). |
| `romGenerate(first, count)` | **Geändert:** rendert die ROM-Wellen bei **32 kHz** in einem Worker (`pulse_rom_worker.js`, `pe_rom_render`) bzw. ohne Worker in 8-ms-Häppchen auf dem Main-Thread und lädt sie per `romLoad` (Sample-Commit, nur memcpy) in den Worklet. Der Audio-Thread rendert keine ROM-Wellen mehr (vorher bis zu mehrere ms pro Quantum). Klang = Engine-Resampling der 32-kHz-Welle (nativ: Engine-Rate). |

Kompatibilität: `state`, `onEvents`, `pollEvents()` werden aus Readout/Roh-Events synthetisiert;
`state.liveParams` enthält nur die per `setWatch` beobachteten Paare (+ Akzent-LEVEL 16/17), sonst NaN.
Sobald `readState()` benutzt wird (Dart-App), wird `state` nicht mehr gepumpt, sondern beim Zugriff aus dem neuesten Readout-Block synthetisiert (Devtools: `pulsebox.state.liveGlobals`/`liveFx` zeigen den Engine-Zustand; vorher blieben sie auf den Initialwerten stehen).

## Transport (Feature-Detection in `init()`)
- `crossOriginIsolated && SharedArrayBuffer && Atomics` → **SAB**: Kommando-Ring 2 MiB (Bridge = Producer, Worklet =
  Consumer am Quantum-Anfang; Überlauf → Bridge-FIFO, Retry per rAF, nichts geht verloren), Event-Ring 4096×24 B
  (Worklet → Main), Readout-SAB mit Seqlock (jedes Quantum geschrieben). Geordnete Port-Nachrichten (`loadSample`,
  `capture*`, `romLoad`) tragen `fence` und werden exakt an ihrem `FENCE`-Record angewendet.
- sonst **Transfer**: `{type:'bin', seq, buf, len}` (gepoolte, transferierte `ArrayBuffer`, Rückgabe per
  `bufReturn {seq}` = Ack), Readout `ro` ≤ 30 Hz, Events `ev` gebündelt (≤ 3 Quanten), Anker `anchor` 1 Hz.

## Worklet-Protokoll (intern, zusätzlich)
main → worklet: `wire {sab|null}`, `bin`, `roReturn`, `evReturn`, `romLoad {id, index, data, frames, sampleRate,
loopStart, rootNote}`. worklet → main: `ready {…, wireVersion}`, `bufReturn`, `ro`, `ev`, `anchor`,
`romLoaded {id, index, ok}`. Ohne `wire`-Nachricht verhält sich der Worklet exakt wie v3 (Legacy-`state`/`events`).
Der Worklet dekodiert nicht selbst: er kopiert die Bytes in einen festen Wasm-Puffer und ruft `pe_cmd_batch` (C);
kleine Ring-Segmente werden wortweise kopiert (keine Allokation pro Quantum).

## Engine-Neuerungen (C-ABI 3, additiv)
`pe_cmd_batch`, `pe_load_pattern_blob`, `pe_pattern_blob_version`, `pe_wire_version`, `pe_set_watch`,
`pe_read_state`, `pe_rom_max_frames`, `pe_rom_render`, `pe_edit_unit` 7…12 (`PE_UNIT_NOTE_DIV … PE_UNIT_CENTS`,
gespiegelt aus der DSP). `PE_ABI_VERSION` bleibt 3.
- **Idle-Skip (bit-identisch):** FX-Slots der Delay-Familie (Delay, Ping-Pong, Dotted, Multi-Tap, Short, L/R)
  überspringen `process()`, sobald ihr kompletter Zustand exakt 0 ist und der Eingang still ist (oder der Slot aus);
  der Schreibkopf läuft weiter (Interpolations-Rundung). Andere Typen (LFO/Zähler/Rauschen) laufen immer.
  Parts mit Gain exakt 0 (gemutet/Level 0, eingeschwungen) überspringen das Bus-Mixing; Stimmen/IFX laufen weiter,
  bis sie ausklingen (dann kostet der Part ~0, bestehende Früh-Rückkehr), damit Unmute exakt wie vorher klingt.
  Verifiziert in `native_test/test_wire.cpp` (Skip an/aus = bitgleich, Mute ×16, FX idle/wieder gefüttert, Tempo, Chain).
- **Blob-Parser:** stabiler Counting-Sort der Timed Events (statt O(n²)-Einfügen): Worst-Case-Blob 289 KB ≈ 0.5 ms
  (Wasm, Node), typischer Blob 7 KB ≈ 0.09 ms.

## Dev-Server mit Cross-Origin-Isolation
```
cd app && flutter build web --wasm
python3 tools/serve_web.py [port=8080] [--dir app/build/web] [--host 127.0.0.1] [--quiet]
```
Setzt `COOP: same-origin`, `COEP: require-corp`, `CORP: same-origin`, `Cache-Control: no-store`, MIME
`application/wasm` / `text/javascript` (.mjs/.js). Damit `crossOriginIsolated === true` → SAB-Transport + skwasm
multithreaded. Lädt Flutter Ressourcen vom CDN und blockt COEP sie, mit `--no-web-resources-cdn` bauen.

## Tests (Wire v1)
```
cmake --build packages/pulse_engine/native_test/build && ctest --test-dir packages/pulse_engine/native_test/build
node packages/pulse_engine/web_build/test_wire.mjs     # 1550 Checks: SAB + Transfer end-to-end, Fuzz, Benchmarks
node packages/pulse_engine/web_build/test_worklet.mjs  # 117 (v3-Kompatibilität, Bridge jetzt binär)
node packages/pulse_engine/web_build/test_wasm.mjs     # 600 (v3-Demo == nativ, max. 1 LSB)
node packages/pulse_engine/web_build/test_touchpad.mjs # Master-FX-Touchpad end-to-end (Dart-Records, HOLD, Hörbarkeit, Legacy-state)
```

## Aufnahme: Recorder-Tap + Preview (UX v5 §1, additiv)
| Member | Bedeutung |
|---|---|
| `recStart(source, channels): bool` | streamt den hörbaren Ausgang (`source` 1) bzw. den Eingang (0) aus dem Worklet in Chunks (16384 Frames, gepoolte transferierte Puffer). Kein `pe_capture_*`-Puffer (die Engine-Capture alloziert `maxFrames` im Audio-Thread: 600 s Stereo = 230 MB + memset ≈ 170 ms im ersten Quantum, gemessen in Node). Keine Längenbegrenzung. |
| `recPause(paused)` | pausierte Quanten werden übersprungen |
| `recStop(): Promise<{data, frames, channels, sampleRate} \| null>` | Rest-Chunk + `recDone`; Ergebnis = alle aufgenommenen Frames in Reihenfolge |
| `recFrames` | bisher empfangene Frames (chunk-genau) |
| `previewPlay(Float32Array interleaved, channels, sampleRate, offsetSec): Promise<bool>`, `previewStop()`, `previewPosition()` (s, −1) | spielt einen Puffer per `AudioBufferSourceNode` auf demselben AudioContext (Vorhören der Aufnahmen-Bibliothek) |

Worklet-Nachrichten: `recStart {source, channels, paused, bufs}`, `recPause`, `recBuf`, `recStop {id}` →
`recChunk {buf, frames, channels}`, `recDone {id, frames, channels, sampleRate}`.
Dart: `WebPulseEngine` implementiert `RecorderTap` / `AudioPreviewPlayer` (Feature-Detection über
`pulsebox.recStart` / `previewPlay`). Test: `node packages/pulse_engine/web_build/test_recorder.mjs`
(Engine-Capture in Wire-Modus SAB/Transfer, Tap inkl. Pause = hörbarer Ausgang, Mono/Eingang,
Preview, Ribbon-ARP-Events über `drainEvents()` auch nach dem ersten Drain).
Audio-Persistenz: IndexedDB `pulsebox_media` (Stores `samples`, `recordings`, `recording_meta`).

## Dynamische FX-Slots (UX v5 §4, C-ABI 3 additiv, Blob minor 1)
- Engine: 8 vorallozierte `MasterFx`-Slots, `PE_G_FX_SLOT_COUNT` (29, 1..8, Default 3), `PE_FX_INPUT`
  (4: -1 Parts, k < Slot = Ausgang von Slot k), `PE_G_FX_CHAIN` bleibt als Alias (setzt Inputs von Slot 1/2).
  Keine neuen Opcodes: op 4 (`pe_set_global_param`) und op 19 (`pe_set_fx_param`) tragen die neuen Werte;
  ungültige Inputs (Zyklen) werden als Record verworfen (Readout-Wort 17).
- Neue Exporte: `pe_get_fx_running_mask`, `pe_pattern_blob_minor` (= 1).
- Blob: FX-Sektion bis 8 Slots, neue Sektion 8 `FX_ROUTING` (`u32 count (0 = behalten) | u32 n | n × i32 input`),
  angewendet nach den übrigen Sektionen. Header-Version bleibt 1 → alte Blobs laden unverändert.
- Readout: Worte 29–40 unverändert (Slots 0–2). Slots 3–7 und `input` über Watch-Pseudo-Parts
  `(32 + slot, param 0..4 | 5 = läuft)`. Bridge: `state.fxWatch[slot*6+param]` (Legacy-State),
  `pulsebox.wire = {…, blobMinor: 1, fxSlotsMax: 8}`. `WebPulseEngine` hängt P1/P2/ON der Slots 3–7 an jede Watch-Liste.
- Idle-Slots: ein Slot ohne zugeordnete Parts (auch nicht über seine Kette) mit 3,2 s exakter Stille in/out wird
  geparkt (0 CPU) und beim ersten nicht-stillen Input-Frame bzw. beim Routing neu gestartet. Geroutete Slots laufen
  wie v3 weiter → bestehende Projekte bit-identisch (`test_wasm` v3-Demo, nativer Vergleich gegen die alte Engine).
- Tests: `node packages/pulse_engine/web_build/test_wire.mjs` (Abschnitt 1b: Chain-Alias == ops 4/19, 8 Slots,
  Zyklus-Ablehnung, Watch-Pseudo-Parts, Blob-Sektion 8).
