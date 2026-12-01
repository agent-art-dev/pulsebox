// Native (dart:ffi) implementation of createAudioEngine().
// Must expose the same top-level API as engine_factory_stub.dart.

import 'audio_backend.dart';
import 'audio_engine.dart';
import 'pulse_engine.dart';

/// The audio backend compiled into this build.
AudioBackend get audioBackend => AudioBackend.native;

/// Native audio devices start without a user gesture.
bool get audioNeedsUserGesture => false;

/// Creates the native [PulseEngine] and opens the default output device
/// (output only; `enableInput()` reopens it in duplex mode).
///
/// Throws if the native library is missing (`ArgumentError` from the Dart VM
/// on the first FFI call), has the wrong ABI version, or no device can be
/// opened ([PulseEngineException]). The engine is disposed on failure.
Future<AudioEngine> createAudioEngine({int sampleRate = 48000}) async {
  final engine = PulseEngine(sampleRate: sampleRate);
  try {
    await engine.start();
  } on Object {
    engine.dispose();
    rethrow;
  }
  return engine;
}
