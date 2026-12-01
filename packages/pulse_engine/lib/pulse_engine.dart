/// Pulsebox audio engine (ABI v2): one C++ core, driven through `dart:ffi` on
/// native platforms and through a WebAssembly AudioWorklet
/// (`dart:js_interop`) on the web.
///
/// This library is platform-neutral (no `dart:ffi`, no `dart:js_interop` in
/// its public API) and compiles everywhere:
///
/// * [createAudioEngine] returns the real engine for the current platform
///   (selected at compile time, see [audioBackend]).
/// * [FakeAudioEngine] is a pure-Dart stand-in for tests / silent mode.
/// * On the web the engine is an [AudioUnlockable] that must be resumed from
///   a user gesture ([audioNeedsUserGesture]).
/// * [createPlatformServices] provides file export/import and MIDI.
///
/// Native-only APIs (`PulseEngine`) are in
/// `package:pulse_engine/pulse_engine_native.dart`.
library;

export 'src/audio_backend.dart';
export 'src/audio_engine.dart';
export 'src/constants.dart';
export 'src/engine_factory.dart';
export 'src/engine_tables.dart';
export 'src/fake_audio_engine.dart';
export 'src/platform_factory.dart';
export 'src/platform_services.dart';
export 'src/recorder_tap.dart';
export 'src/wire.dart';
