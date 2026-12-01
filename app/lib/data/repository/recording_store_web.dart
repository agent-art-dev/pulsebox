import 'dart:convert';

import 'package:pulse_engine/pulse_engine.dart';

import '../models/audio_recording.dart';
import 'idb_media_web.dart';
import 'recording_store_base.dart';

/// Web: IndexedDB (`pulsebox_media`), falls back to memory when IndexedDB is
/// unavailable.
RecordingStore createRecordingStore() => IdbRecordingStore();

class IdbRecordingStore implements RecordingStore {
  final MediaDb _db = MediaDb.instance;
  final MemoryRecordingStore _fallback = MemoryRecordingStore();
  bool? _ok;

  Future<bool> _available() async => _ok ??= await _db.available;

  @override
  bool get persistent => _ok ?? true;

  @override
  Future<List<AudioRecordingMeta>> list() async {
    if (!await _available()) return _fallback.list();
    return <AudioRecordingMeta>[
      for (final s in await _db.allStrings(MediaDb.recordingMeta))
        ?_decode(s),
    ];
  }

  static AudioRecordingMeta? _decode(String s) {
    try {
      return AudioRecordingMeta.fromJson(jsonDecode(s));
    } on Object {
      return null;
    }
  }

  @override
  Future<void> put(AudioRecordingMeta meta, SampleBuffer audio) async {
    if (!await _available()) return _fallback.put(meta, audio);
    await _db.putAudio(MediaDb.recordings, meta.id, audio);
    await putMeta(meta);
  }

  @override
  Future<void> putMeta(AudioRecordingMeta meta) async {
    if (!await _available()) return _fallback.putMeta(meta);
    await _db.putString(MediaDb.recordingMeta, meta.id, jsonEncode(meta.toJson()));
  }

  @override
  Future<SampleBuffer?> audio(String id) async {
    if (!await _available()) return _fallback.audio(id);
    return _db.getAudio(MediaDb.recordings, id);
  }

  @override
  Future<void> delete(String id) async {
    if (!await _available()) return _fallback.delete(id);
    await _db.delete(MediaDb.recordings, id);
    await _db.delete(MediaDb.recordingMeta, id);
  }

  @override
  Future<void> clear() async {
    if (!await _available()) return _fallback.clear();
    await _db.clear(MediaDb.recordings);
    await _db.clear(MediaDb.recordingMeta);
  }
}
