import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../audio/wav_codec.dart';
import 'sample_store_base.dart';

/// Native: float WAV files in `<documents>/Pulsebox/samples/`.
SampleStore createSampleStore({Future<Directory> Function()? baseDirectory}) =>
    FileSampleStore(baseDirectory ?? getApplicationDocumentsDirectory);

class FileSampleStore implements SampleStore {
  FileSampleStore(this._baseDirectory);

  final Future<Directory> Function() _baseDirectory;

  Future<Directory> _dir() async {
    final base = await _baseDirectory();
    final sep = Platform.pathSeparator;
    final dir = Directory('${base.path}${sep}Pulsebox${sep}samples');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  static String _safe(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');

  Future<File> _file(String key) async {
    final dir = await _dir();
    return File('${dir.path}${Platform.pathSeparator}${_safe(key)}.wav');
  }

  @override
  bool get persistent => true;

  @override
  Future<void> put(String key, SampleBuffer audio) async {
    final file = await _file(key);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(
      WavCodec.encode(audio, encoding: WavEncoding.float32),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  @override
  Future<SampleBuffer?> get(String key) async {
    final file = await _file(key);
    if (!file.existsSync()) return null;
    try {
      return WavCodec.decode(await file.readAsBytes());
    } on Object {
      return null;
    }
  }

  @override
  Future<void> delete(String key) async {
    final file = await _file(key);
    if (file.existsSync()) await file.delete();
  }

  @override
  Future<void> clear() async {
    final dir = await _dir();
    for (final e in dir.listSync()) {
      if (e is File) await e.delete();
    }
  }
}
