import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../audio/wav_codec.dart';
import '../models/audio_recording.dart';
import 'recording_store_base.dart';

/// Native: `<documents>/Pulsebox/recordings/<id>.wav` (float) + `<id>.json`.
RecordingStore createRecordingStore({Future<Directory> Function()? baseDirectory}) =>
    FileRecordingStore(baseDirectory ?? getApplicationDocumentsDirectory);

class FileRecordingStore implements RecordingStore {
  FileRecordingStore(this._baseDirectory);

  final Future<Directory> Function() _baseDirectory;

  Future<Directory> _dir() async {
    final base = await _baseDirectory();
    final sep = Platform.pathSeparator;
    final dir = Directory('${base.path}${sep}Pulsebox${sep}recordings');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');

  Future<File> _file(String id, String ext) async {
    final dir = await _dir();
    return File('${dir.path}${Platform.pathSeparator}${_safe(id)}.$ext');
  }

  static Future<void> _atomicWrite(File file, List<int> bytes) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
  }

  @override
  bool get persistent => true;

  @override
  Future<List<AudioRecordingMeta>> list() async {
    final dir = await _dir();
    final out = <AudioRecordingMeta>[];
    for (final e in dir.listSync()) {
      if (e is! File || !e.path.endsWith('.json')) continue;
      try {
        final m = AudioRecordingMeta.fromJson(jsonDecode(await e.readAsString()));
        if (m != null) out.add(m);
      } on Object {
        // Skip unreadable entries.
      }
    }
    return out;
  }

  @override
  Future<void> put(AudioRecordingMeta meta, SampleBuffer audio) async {
    await _atomicWrite(
      await _file(meta.id, 'wav'),
      WavCodec.encode(audio, encoding: WavEncoding.float32),
    );
    await putMeta(meta);
  }

  @override
  Future<void> putMeta(AudioRecordingMeta meta) async {
    await _atomicWrite(await _file(meta.id, 'json'), utf8.encode(jsonEncode(meta.toJson())));
  }

  @override
  Future<SampleBuffer?> audio(String id) async {
    final f = await _file(id, 'wav');
    if (!f.existsSync()) return null;
    try {
      return WavCodec.decode(await f.readAsBytes());
    } on Object {
      return null;
    }
  }

  @override
  Future<void> delete(String id) async {
    for (final ext in const <String>['wav', 'json']) {
      final f = await _file(id, ext);
      if (f.existsSync()) await f.delete();
    }
  }

  @override
  Future<void> clear() async {
    final dir = await _dir();
    for (final e in dir.listSync()) {
      if (e is File) await e.delete();
    }
  }
}
