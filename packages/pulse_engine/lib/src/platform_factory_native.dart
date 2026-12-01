// Native platform services: files in <documents>/Pulsebox/files, no MIDI.

import 'dart:io';
import 'dart:typed_data';

import 'platform_services.dart';

/// Creates the platform services. [documentsDirectory] returns the app's
/// documents directory (the app passes path_provider's
/// `getApplicationDocumentsDirectory`); defaults to the system temp folder.
PlatformServices createPlatformServices({
  Future<String> Function()? documentsDirectory,
}) => _NativePlatformServices(
  _NativeFileService(
    documentsDirectory ?? () async => Directory.systemTemp.path,
  ),
);

final class _NativePlatformServices implements PlatformServices {
  _NativePlatformServices(this.files);

  @override
  final FileService files;

  @override
  final MidiService midi = const UnsupportedMidiService();
}

final class _NativeFileService implements FileService {
  _NativeFileService(this._documents);

  final Future<String> Function() _documents;

  Future<Directory> _dir() async {
    final base = await _documents();
    final sep = Platform.pathSeparator;
    final dir = Directory('$base${sep}Pulsebox${sep}files');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  static String _safeName(String name) {
    final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_');
    return cleaned.isEmpty ? 'untitled' : cleaned;
  }

  @override
  bool get hasSystemPicker => false;

  @override
  Future<String?> storageLocation() async => (await _dir()).path;

  @override
  Future<String> saveFile(
    String name,
    Uint8List bytes, {
    String mime = 'application/octet-stream',
  }) async {
    final dir = await _dir();
    final file = File('${dir.path}${Platform.pathSeparator}${_safeName(name)}');
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
    return file.path;
  }

  @override
  Future<PickedFile?> pickFile({
    List<String> extensions = const <String>[],
  }) async => null;

  @override
  Future<List<String>> listFiles({
    List<String> extensions = const <String>[],
  }) async {
    final dir = await _dir();
    final files = <File>[
      for (final e in dir.listSync())
        if (e is File &&
            !e.path.endsWith('.tmp') &&
            (extensions.isEmpty ||
                extensions.any(
                  (x) => e.path.toLowerCase().endsWith('.${x.toLowerCase()}'),
                )))
          e,
    ];
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return <String>[
      for (final f in files) f.uri.pathSegments.last,
    ];
  }

  @override
  Future<PickedFile?> readFile(String name) async {
    final dir = await _dir();
    final file = File('${dir.path}${Platform.pathSeparator}${_safeName(name)}');
    if (!file.existsSync()) return null;
    return PickedFile(name, await file.readAsBytes());
  }

  @override
  Future<void> deleteFile(String name) async {
    final dir = await _dir();
    final file = File('${dir.path}${Platform.pathSeparator}${_safeName(name)}');
    if (file.existsSync()) await file.delete();
  }
}
