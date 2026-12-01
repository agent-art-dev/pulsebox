// Fallback for platforms with neither dart:ffi nor dart:js_interop.
// Must expose the same top-level API as engine_factory_native.dart and
// engine_factory_web.dart.

import 'audio_backend.dart';
import 'audio_engine.dart';

/// The audio backend compiled into this build.
AudioBackend get audioBackend => AudioBackend.none;

/// Whether audio output can only start after a user gesture.
bool get audioNeedsUserGesture => false;

/// Always fails on this platform; callers fall back to a `FakeAudioEngine`.
Future<AudioEngine> createAudioEngine({int sampleRate = 48000}) async {
  throw UnsupportedError(
    'Pulsebox audio is not supported on this platform '
    '(neither dart:ffi nor dart:js_interop is available).',
  );
}
