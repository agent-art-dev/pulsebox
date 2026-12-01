import 'package:pulse_engine/pulse_engine.dart';

import 'idb_media_web.dart';
import 'sample_store_base.dart';

/// Web: sample audio in IndexedDB (`pulsebox_media/samples`, survives
/// reloads); memory only when IndexedDB is unavailable.
SampleStore createSampleStore() => IdbSampleStore();

class IdbSampleStore implements SampleStore {
  final MediaDb _db = MediaDb.instance;
  final MemorySampleStore _fallback = MemorySampleStore();
  bool? _ok;

  Future<bool> _available() async => _ok ??= await _db.available;

  @override
  bool get persistent => _ok ?? true;

  @override
  Future<void> put(String key, SampleBuffer audio) async {
    if (!await _available()) return _fallback.put(key, audio);
    await _db.putAudio(MediaDb.samples, key, audio);
  }

  @override
  Future<SampleBuffer?> get(String key) async {
    if (!await _available()) return _fallback.get(key);
    return _db.getAudio(MediaDb.samples, key);
  }

  @override
  Future<void> delete(String key) async {
    if (!await _available()) return _fallback.delete(key);
    await _db.delete(MediaDb.samples, key);
  }

  @override
  Future<void> clear() async {
    if (!await _available()) return _fallback.clear();
    await _db.clear(MediaDb.samples);
  }
}
