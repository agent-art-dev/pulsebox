# Pulsebox – Architektur (MVP)

Pulsebox ist eine Software-Groovebox im Geist klassischer Hardware-Grooveboxen
(Parts, 16-Step-Sequencer, Trigger-Pads, XY-Touch-Pad, Master-FX).
Eigenes Design, eigene Klänge, keine Herstellermarken oder -samples.

## ADR-001: Tech-Stack

| Entscheidung | Gewählt | Verworfen | Begründung |
|---|---|---|---|
| UI | Flutter ≥ 3.38 (Dart ≥ 3.10) | – | Eine Codebasis für iOS/Android/macOS/Windows, CustomPainter für Knobs/Pads |
| Audio-Engine | Eigener C++17-Core | DSP in Dart | Dart hat GC-Pausen, keine Echtzeitgarantien, Timer-Jitter |
| Audio-I/O | miniaudio 0.11 (Public Domain/MIT-0, single header) | JUCE (GPL/kommerziell, schwer), flutter_soloud (Sample-Player, kein Synth), Oboe+AVAudioEngine (2 Codebasen) | Alle Zielplattformen, keine Lizenzlast |
| Native Build | Dart Build Hooks (`hooks`, `code_assets`, `native_toolchain_c`) | `plugin_ffi`-Template mit CMake/Podspec/Gradle | Stabil seit Dart 3.10, ein `hook/build.dart` statt 4 Buildsysteme |
| Interop | `dart:ffi` mit `@Native`-Bindings | MethodChannel | Synchron, ~ns Overhead, kein Plattform-Code |
| State Mgmt | MVVM mit `ChangeNotifier` (Flutter Architecture Guide) | Riverpod/Bloc | Keine Zusatzabhängigkeit, ausreichend für eine Screen-App |
| Persistenz | JSON-Dateien (Patterns) via `path_provider` | SQLite | Menschenlesbar, versionierbar, trivial |
| Web | später (WASM + AudioWorklet) | – | FFI läuft nicht im Web |

## Laufzeit-Architektur

```
┌──────────────────────── Flutter (Dart main isolate) ────────────────────────┐
│ Widgets (Panel, Pads, Knobs, StepGrid, TouchPad, Display)                   │
│        │ listen                       ▲ notify                              │
│ ViewModel: GrooveboxController (ChangeNotifier)                             │
│        │ Model: Project/Pattern/PartSound (immutable, JSON)                 │
│        ▼                                                                    │
│ PulseEngine (Dart-Wrapper, Fehler → Exceptions)                             │
│        │ @Native FFI calls (synchron, non-blocking)                         │
└────────┼────────────────────────────────────────────────────────────────────┘
         ▼
┌──────────────────────── C++ Core (libpulse_engine) ─────────────────────────┐
│ C ABI (pulse_engine.h) ──► SPSC lock-free Command Queue ──┐                 │
│                                                          ▼ (Blockanfang)    │
│ Audio-Thread (miniaudio callback):                                          │
│   Sequencer (samplegenau, Swing) → Parts[8] → Voice → SVF-Filter → Amp-EG  │
│   → Pan/Level → Mixbus + FX-Send → Master-FX (Delay|Reverb) → Limiter → Out │
│ Readouts via std::atomic: current step, Pegel, frames rendered              │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Echtzeit-Regeln im Audio-Thread
Keine Allokation, keine Locks, keine Syscalls, kein Logging. Denormals werden
abgeschaltet (FTZ/DAZ bzw. kleine DC-Offsets), alle Puffer werden in `pe_create`
vorallokiert.

### Timing
Der Sequencer läuft im Audio-Callback und zählt Samples. Ein Block wird an
Step-Grenzen in Teilblöcke zerlegt, damit Trigger samplegenau sind.
Die UI pollt `pe_get_current_step` pro Frame (Ticker) – nur zur Anzeige.

### Live-Recording
Erfolgt in Dart: Pad-Anschlag bei laufendem REC → Step = aktueller Step
(quantisiert) → `pe_set_step` + Model-Update.

## Projektstruktur
```
packages/pulse_engine/   Dart-Package: Build-Hook, C++-Core, FFI-Bindings, Dart-API
  src/include/           C-ABI (Vertrag)
  src/engine/            DSP & Sequencer (C++17)
  src/third_party/       miniaudio
  native_test/           CMake + Tests + Offline-Renderer (ohne Flutter testbar)
app/                     Flutter-App (MVVM)
```
