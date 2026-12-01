# pulse_engine (ABI v3)

Pulsebox audio engine: one C++17 core (`src/`, C ABI `src/include/pulse_engine.h`)
used through `dart:ffi` (`@Native`, built by `hook/build.dart`) on native platforms and as
WebAssembly in an AudioWorklet behind `window.pulsebox` (`dart:js_interop`) on the web.

```dart
import 'package:pulse_engine/pulse_engine.dart';

final engine = await createAudioEngine();   // PulseEngine | WebPulseEngine
engine.tables.osc;                          // engine name tables
engine
  ..setEditTarget(EditTarget.pending)       // double-buffered pattern data
  ..clearPattern()
  ..setPartParam(0, PartParam.oscType, engine.tables.resolve(PeTable.osc, 'kick').toDouble())
  ..setStep(0, 0, on: true, notes: [60])
  ..setEditTarget(EditTarget.active)
  ..commitPending(CommitMode.now)
  ..play();
engine.poll();                              // once per frame, then read readouts
```

* `AudioEngine` – the interface (commands via `EngineCommands`, readouts, samples,
  capture, `renderOffline`, tables). Every command is an `EngineCommand` value
  (`name` = C function, `args`), validated like the C ABI; `CommandRecorder` collects them
  (offline jobs, tests). Queue-full → `PulseEngineException.isQueueFull` (retry in order).
* `PulseEngine` (native, `pulse_engine_native.dart`), `WebPulseEngine` (web),
  `FakeAudioEngine` (pure Dart: mirrors ACTIVE/PENDING buffers, pinned playhead,
  `debugCompleteLoop()`, simulated queue-full).
* `EngineTables` with fuzzy `resolve(table, 'lpf 24|lpf', category: …)`.
* `createPlatformServices()` – file save/open (web: download/picker via the bridge; native:
  `<documents>/Pulsebox/files`) and MIDI (web only).
* Offline render: native renders on a separate headless engine in 4096-frame chunks,
  yielding between chunks; web uses `pulsebox.renderOffline` (separate wasm instance).

Tests: `dart test` (VM, fake + constants), `dart test --run-skipped -t native` (needs the
built library), `dart test -p chrome test/web_pulse_engine_test.dart`.

### v3 (classic groovebox feature set)

128 steps / 8 bars, accent parts 16/17, FX slots (`setFxParam`, `setFxMotion`), timed events
(`addTimedEvent`), pause/resume, roll hold, ribbon arp, pitch bend, auto BPM scan, Pulse ROM
(`generateRom`, `romReady`), output event FIFO (`pollEvents` → `OutEvent`), transport state and
loop tick readouts, osc/FX introspection in `EngineTables` (`oscWaves`, `oscEdit`, `fxParam`,
`chordNames`, `rom`). Offline jobs support a frame `schedule` (native/fake; web renders one
command list), 4-channel renders (`channels: 4`) and ROM generation. Bindings: hand-written
`@Native` incl. the `pe_out_event` struct (`PeOutEvent`, 24 bytes); web follows
`docs/WEB.md` "v3-Vertrag".
