import 'package:pulse_engine/pulse_engine.dart';

import '../models/audio_recording.dart';

/// Storage of the Recordings library (UX v5 §1): metadata + audio per id.
///
/// * Web: IndexedDB (`pulsebox_media`, survives reloads).
/// * Native: `<documents>/Pulsebox/recordings/<id>.wav` + `<id>.json`.
abstract interface class RecordingStore {
  bool get persistent;

  /// All recordings (any order).
  Future<List<AudioRecordingMeta>> list();

  Future<void> put(AudioRecordingMeta meta, SampleBuffer audio);

  /// Updates the metadata only (rename).
  Future<void> putMeta(AudioRecordingMeta meta);

  Future<SampleBuffer?> audio(String id);

  Future<void> delete(String id);

  Future<void> clear();
}

/// In-memory [RecordingStore] (tests, fallback).
class MemoryRecordingStore implements RecordingStore {
  final Map<String, AudioRecordingMeta> metas = <String, AudioRecordingMeta>{};
  final Map<String, SampleBuffer> audios = <String, SampleBuffer>{};

  @override
  bool get persistent => false;

  @override
  Future<List<AudioRecordingMeta>> list() async =>
      List<AudioRecordingMeta>.of(metas.values);

  @override
  Future<void> put(AudioRecordingMeta meta, SampleBuffer audio) async {
    metas[meta.id] = meta;
    audios[meta.id] = audio;
  }

  @override
  Future<void> putMeta(AudioRecordingMeta meta) async {
    if (metas.containsKey(meta.id)) metas[meta.id] = meta;
  }

  @override
  Future<SampleBuffer?> audio(String id) async => audios[id];

  @override
  Future<void> delete(String id) async {
    metas.remove(id);
    audios.remove(id);
  }

  @override
  Future<void> clear() async {
    metas.clear();
    audios.clear();
  }
}
