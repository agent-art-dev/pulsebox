import 'package:pulse_engine/pulse_engine.dart';

/// Storage for sample audio, keyed by `SampleMeta.audioKey`.
///
/// * Native: 32-bit float WAV files in `<documents>/Pulsebox/samples/`
///   ([persistent] = true).
/// * Web: IndexedDB (`IdbSampleStore`, `pulsebox_media`); memory only when
///   IndexedDB is unavailable (then audio is lost on reload; the metadata
///   stays in the project and the UI offers re-import (WAV) for missing
///   samples).
abstract interface class SampleStore {
  bool get persistent;
  Future<void> put(String key, SampleBuffer audio);
  Future<SampleBuffer?> get(String key);
  Future<void> delete(String key);

  /// Removes everything (factory reset).
  Future<void> clear();
}

/// In-memory [SampleStore] (web, tests).
class MemorySampleStore implements SampleStore {
  final Map<String, SampleBuffer> _data = <String, SampleBuffer>{};

  @override
  bool get persistent => false;

  @override
  Future<void> put(String key, SampleBuffer audio) async {
    _data[key] = audio;
  }

  @override
  Future<SampleBuffer?> get(String key) async => _data[key];

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }

  @override
  Future<void> clear() async {
    _data.clear();
  }

  Iterable<String> get keys => _data.keys;
}
