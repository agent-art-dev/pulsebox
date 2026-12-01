import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import 'project_repository_base.dart';

/// Loads and saves the project as JSON in the app's documents directory
/// (`<documents>/Pulsebox/project.json`). The v1 app used the same file;
/// schema-1 content is migrated on load.
///
/// * Incremental: the JSON of every pattern / song (and the recordings) is
///   cached as a string per model revision; a save encodes only the changed
///   parts – in a background isolate (`Isolate.run`) – and streams the
///   cached fragments into the file, so the UI thread never encodes the
///   whole project.
/// * Saves are atomic (write to a temp file, then rename).
/// * Reading + decoding happens in a background isolate too.
/// * A corrupt or unreadable file is moved aside (`project.corrupt-<ts>.json`)
///   and the factory project is returned, so the app always starts.
class ProjectRepository extends ProjectRepositoryBase {
  ProjectRepository({
    Future<Directory> Function()? baseDirectory,
    super.debounce = ProjectRepositoryBase.defaultDebounce,
  }) : _baseDirectory = baseDirectory ?? getApplicationDocumentsDirectory;

  static const String folderName = 'Pulsebox';
  static const String fileName = 'project.json';

  final Future<Directory> Function() _baseDirectory;

  // Fragment cache: JSON text of pattern/song i as of model object _xFor[i].
  final List<GroovePattern?> _patFor = List<GroovePattern?>.filled(
    Project.patternCount,
    null,
  );
  final List<String?> _patJson = List<String?>.filled(Project.patternCount, null);
  final List<Song?> _songFor = List<Song?>.filled(Project.songCount, null);
  final List<String?> _songJson = List<String?>.filled(Project.songCount, null);
  List<EventRecording>? _recFor;
  String? _recJson;

  // Fragments of the last load (raw JSON re-encoded in the isolate).
  _Loaded? _loaded;

  /// `<documents>/Pulsebox`.
  Future<Directory> folder() async {
    final base = await _baseDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}$folderName');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _file() async {
    final dir = await folder();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  @override
  Future<void> openStorage() => _file();

  @override
  Future<String?> readText() async {
    final file = await _file();
    if (!file.existsSync()) return null;
    return file.readAsString();
  }

  /// Reads + decodes in a background isolate; also keeps the per-pattern
  /// JSON fragments of a current-schema file for incremental saves.
  @override
  Future<Map<String, Object?>?> readProjectJson() async {
    final file = await _file();
    if (!file.existsSync()) return null;
    final loaded = await _readInIsolate(file.path);
    _loaded = loaded;
    return loaded.json;
  }

  @override
  bool didLoad(Project project, {required bool migrated}) {
    final l = _loaded;
    _loaded = null;
    _clearCache();
    if (migrated || l == null || l.patterns == null) return false;
    for (var i = 0; i < Project.patternCount; i++) {
      _patFor[i] = project.patterns[i];
      _patJson[i] = l.patterns![i];
    }
    for (var i = 0; i < Project.songCount; i++) {
      _songFor[i] = project.songs[i];
      _songJson[i] = l.songs![i];
    }
    _recFor = project.recordings;
    _recJson = l.recordings;
    return true;
  }

  void _clearCache() {
    _patFor.fillRange(0, _patFor.length, null);
    _patJson.fillRange(0, _patJson.length, null);
    _songFor.fillRange(0, _songFor.length, null);
    _songJson.fillRange(0, _songJson.length, null);
    _recFor = null;
    _recJson = null;
  }

  @override
  Future<int> writeDelta(Project project, ProjectDelta delta) async {
    // 1. Collect parts whose cached fragment is stale.
    final dirtyPat = <int, GroovePattern>{};
    for (var i = 0; i < Project.patternCount; i++) {
      final p = project.patterns[i];
      if (_patJson[i] != null && identical(_patFor[i], p)) continue;
      if (identical(p, Project.initPattern)) {
        // Empty slot (identity only exists in this isolate).
        _patFor[i] = p;
        _patJson[i] = 'null';
      } else {
        dirtyPat[i] = p;
      }
    }
    final dirtySong = <int, Song>{};
    for (var i = 0; i < Project.songCount; i++) {
      final s = project.songs[i];
      if (_songJson[i] == null || !identical(_songFor[i], s)) dirtySong[i] = s;
    }
    final recDirty = _recJson == null || !identical(_recFor, project.recordings);

    // 2. Encode only those, off the UI thread.
    final encoded = await _encodeInIsolate(
      dirtyPat,
      dirtySong,
      recDirty ? project.recordings : null,
    );
    for (final e in encoded.patterns.entries) {
      _patFor[e.key] = project.patterns[e.key];
      _patJson[e.key] = e.value;
    }
    for (final e in encoded.songs.entries) {
      _songFor[e.key] = project.songs[e.key];
      _songJson[e.key] = e.value;
    }
    if (recDirty) {
      _recFor = project.recordings;
      _recJson = encoded.recordings;
    }

    // 3. Stream the fragments into a temp file (same key order as
    //    Project.toJson), then rename atomically.
    final file = await _file();
    final tmp = File('${file.path}.tmp');
    final sink = tmp.openWrite();
    try {
      final g = ProjectKeys.globalJson(project);
      sink
        ..write('{"app":"pulsebox","type":"project","schemaVersion":')
        ..write(Project.schemaVersion)
        ..write(',"currentPatternIndex":')
        ..write(project.currentPatternIndex)
        ..write(',"patterns":[');
      for (var i = 0; i < Project.patternCount; i++) {
        if (i > 0) sink.write(',');
        sink.write(_patJson[i]);
        if (i % 32 == 31) await sink.flush(); // yield between chunks
      }
      sink
        ..write('],"patternSets":')
        ..write(jsonEncode(g['patternSets']))
        ..write(',"settings":')
        ..write(jsonEncode(g['settings']))
        ..write(',"samples":')
        ..write(jsonEncode(g['samples']))
        ..write(',"recordings":')
        ..write(_recJson)
        ..write(',"currentSongIndex":')
        ..write(project.currentSongIndex)
        ..write(',"songs":[');
      for (var i = 0; i < Project.songCount; i++) {
        if (i > 0) sink.write(',');
        sink.write(_songJson[i]);
      }
      sink.write(']}');
      await sink.flush();
    } finally {
      await sink.close();
    }
    await tmp.rename(file.path);
    return 1 + encoded.patterns.length + encoded.songs.length;
  }

  @override
  Future<void> writeText(String text) async {
    final file = await _file();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(file.path);
  }

  @override
  Future<void> quarantine() async {
    final file = await _file();
    if (!file.existsSync()) return;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final target = file.path.replaceFirst(
      RegExp(r'\.json$'),
      '.corrupt-$stamp.json',
    );
    await file.rename(target);
  }
}

// ---------------------------------------------------------------------------
// Isolate jobs (top-level so the closures capture only their arguments)
// ---------------------------------------------------------------------------

final class _Loaded {
  _Loaded(this.json, this.patterns, this.songs, this.recordings);
  final Map<String, Object?> json;

  /// JSON text per pattern / song slot (null lists: not a current-schema
  /// file → no incremental cache).
  final List<String>? patterns;
  final List<String>? songs;
  final String? recordings;
}

Future<_Loaded> _readInIsolate(String path) => Isolate.run(() {
  final text = File(path).readAsStringSync();
  final json = decodeJsonObject(text);
  final version = json['schemaVersion'];
  final pats = json['patterns'];
  final songs = json['songs'];
  if (version != Project.schemaVersion ||
      pats is! List ||
      pats.length != Project.patternCount ||
      (songs != null && songs is! List)) {
    return _Loaded(json, null, null, null);
  }
  final songList = (songs as List<Object?>?) ?? const <Object?>[];
  return _Loaded(
    json,
    <String>[for (final p in pats) jsonEncode(p)],
    <String>[
      for (var i = 0; i < Project.songCount; i++)
        jsonEncode(i < songList.length ? songList[i] : null),
    ],
    jsonEncode(json['recordings'] ?? const <Object?>[]),
  );
});

final class _Encoded {
  _Encoded(this.patterns, this.songs, this.recordings);
  final Map<int, String> patterns;
  final Map<int, String> songs;
  final String? recordings;
}

Future<_Encoded> _encodeInIsolate(
  Map<int, GroovePattern> patterns,
  Map<int, Song> songs,
  List<EventRecording>? recordings,
) {
  if (patterns.isEmpty && songs.isEmpty && recordings == null) {
    return Future<_Encoded>.value(
      _Encoded(const <int, String>{}, const <int, String>{}, null),
    );
  }
  return Isolate.run(
    () => _Encoded(
      <int, String>{
        for (final e in patterns.entries) e.key: jsonEncode(e.value.toJson()),
      },
      <int, String>{
        for (final e in songs.entries)
          e.key: e.value.isDefault ? 'null' : jsonEncode(e.value.toJson()),
      },
      recordings == null
          ? null
          : jsonEncode(<Object?>[for (final r in recordings) r.toJson()]),
    ),
  );
}
