/// Which real audio implementation `createAudioEngine()` uses on the current
/// platform (selected at compile time via conditional imports).
enum AudioBackend {
  /// C++ engine via `dart:ffi` + miniaudio (macOS, iOS, Android, Windows,
  /// Linux).
  native,

  /// C++ engine compiled to WebAssembly, running in an AudioWorklet and
  /// driven through `window.pulsebox` (Flutter web).
  web,

  /// No audio backend on this platform; `createAudioEngine()` throws.
  none,
}

/// Optional capability of an `AudioEngine` whose output can only start after
/// a user gesture (browser autoplay policy).
///
/// The app checks `engine is AudioUnlockable && engine.needsUserGesture` and,
/// if so, shows a "tap to start audio" overlay whose tap calls [resume].
abstract interface class AudioUnlockable {
  /// True while the output is created but not yet running (e.g. the browser
  /// `AudioContext` is still `suspended`).
  bool get needsUserGesture;

  /// Starts / resumes the audio output. Must be called from a user gesture
  /// (tap, click, key press) on the web. Throws `PulseEngineException` on
  /// failure.
  Future<void> resume();
}
