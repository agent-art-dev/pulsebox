// Web (dart:js_interop) implementation of createAudioEngine().
// Must expose the same top-level API as engine_factory_stub.dart.

import 'audio_backend.dart';
import 'audio_engine.dart';
import 'web_pulse_engine.dart';

/// The audio backend compiled into this build.
AudioBackend get audioBackend => AudioBackend.web;

/// Browsers only start an `AudioContext` after a user gesture.
bool get audioNeedsUserGesture => true;

/// Creates a [WebPulseEngine] and initializes the JS bridge
/// (`window.pulsebox.init()`: AudioContext, AudioWorklet, WebAssembly,
/// tables). [sampleRate] is ignored (the AudioContext decides).
///
/// The returned engine usually still `needsUserGesture` (AudioContext
/// suspended): call `resume()` from a tap. Throws [PulseEngineException] if
/// `window.pulsebox` is missing or `init()` fails.
Future<AudioEngine> createAudioEngine({int sampleRate = 48000}) async {
  final engine = WebPulseEngine();
  try {
    await engine.start();
  } on Object {
    engine.dispose();
    rethrow;
  }
  return engine;
}
