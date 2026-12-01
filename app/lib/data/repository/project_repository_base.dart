import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../presets/factory_patterns.dart';

/// Result of [ProjectRepositoryBase.load].
final class LoadResult {
  const LoadResult(
    this.project, {
    this.problem,
    this.migratedFrom,
    this.isFactory = false,
  });

  final Project project;

  /// Set when saved data was unreadable (and quarantined) or storage failed.
  final String? problem;

  /// Schema version the data was migrated from (e.g. 1), or null.
  final int? migratedFrom;

  /// True when the factory project was returned (nothing saved, or reset).
  final bool isFactory;
}

/// What changed between two saved projects (identity diff – models are
/// immutable, so an untouched pattern keeps its identity).
@immutable
final class ProjectDelta {
  const ProjectDelta({
    this.full = false,
    this.patterns = const <int>[],
    this.songs = const <int>[],
    this.global = false,
    this.recordings = false,
  });

  /// Everything must be written (first save, after migration / reset).
  static const ProjectDelta all = ProjectDelta(full: true);

  final bool full;

  /// Changed pattern indices.
  final List<int> patterns;

  /// Changed song indices.
  final List<int> songs;

  /// currentPatternIndex / currentSongIndex / pattern sets / settings /
  /// samples changed.
  final bool global;

  /// Event recordings changed.
  final bool recordings;

  bool get isEmpty =>
      !full && patterns.isEmpty && songs.isEmpty && !global && !recordings;

  /// Storage keys this delta touches (see [ProjectKeys]).
  List<String> keys() => full
      ? ProjectKeys.allKeys
      : <String>[
          if (global) ProjectKeys.global,
          if (recordings) ProjectKeys.recordings,
          for (final i in patterns) ProjectKeys.pattern(i),
          for (final i in songs) ProjectKeys.song(i),
        ];

  static ProjectDelta between(Project? before, Project after) {
    if (before == null) return all;
    if (identical(before, after)) return const ProjectDelta();
    final patterns = <int>[];
    if (!identical(before.patterns, after.patterns)) {
      for (var i = 0; i < after.patterns.length; i++) {
        if (!identical(before.patterns[i], after.patterns[i])) patterns.add(i);
      }
    }
    final songs = <int>[];
    if (!identical(before.songs, after.songs)) {
      for (var i = 0; i < after.songs.length; i++) {
        if (!identical(before.songs[i], after.songs[i])) songs.add(i);
      }
    }
    return ProjectDelta(
      patterns: patterns,
      songs: songs,
      global:
          before.currentPatternIndex != after.currentPatternIndex ||
          before.currentSongIndex != after.currentSongIndex ||
          !identical(before.patternSets, after.patternSets) ||
          !identical(before.settings, after.settings) ||
          !identical(before.samples, after.samples),
      recordings: !identical(before.recordings, after.recordings),
    );
  }

  @override
  String toString() => full
      ? 'ProjectDelta(full)'
      : 'ProjectDelta(patterns: $patterns, songs: $songs, global: $global, '
            'recordings: $recordings)';
}

/// Storage keys of the keyed (incremental) project format: one entry per
/// pattern / song, plus the small global part and the event recordings.
/// Each value is the JSON of that part exactly as in [Project.toJson].
abstract final class ProjectKeys {
  static const String global = 'global';
  static const String recordings = 'recordings';
  static String pattern(int i) => 'p${i.toString().padLeft(3, '0')}';
  static String song(int i) => 's${i.toString().padLeft(2, '0')}';

  static final List<String> allKeys = List<String>.unmodifiable(<String>[
    global,
    recordings,
    for (var i = 0; i < Project.patternCount; i++) pattern(i),
    for (var i = 0; i < Project.songCount; i++) song(i),
  ]);

  /// JSON-able value of [key] in [p].
  static Object? valueOf(Project p, String key) {
    if (key == global) return globalJson(p);
    if (key == recordings) {
      return <Object?>[for (final r in p.recordings) r.toJson()];
    }
    final i = int.parse(key.substring(1));
    if (key.startsWith('p')) {
      final pat = p.patterns[i];
      return identical(pat, Project.initPattern) ? null : Project.patternJson(pat);
    }
    final s = p.songs[i];
    return s.isDefault ? null : s.toJson();
  }

  /// The small global part (everything but patterns, songs, recordings).
  static Map<String, Object?> globalJson(Project p) => <String, Object?>{
    'app': 'pulsebox',
    'type': 'project',
    'schemaVersion': Project.schemaVersion,
    'currentPatternIndex': p.currentPatternIndex,
    'patternSets': p.patternSets,
    'settings': p.settings.toJson(),
    'samples': <Object?>[for (final s in p.samples) s.toJson()],
    'currentSongIndex': p.currentSongIndex,
  };

  /// Reassembles a project JSON object from keyed entries (decoded values);
  /// null when [entries] has no global entry.
  static Map<String, Object?>? assemble(Map<String, Object?> entries) {
    final g = entries[global];
    if (g is! Map) return null;
    return <String, Object?>{
      for (final e in g.entries) e.key.toString(): e.value,
      'patterns': <Object?>[
        for (var i = 0; i < Project.patternCount; i++) entries[pattern(i)],
      ],
      'recordings': entries[recordings] ?? const <Object?>[],
      'songs': <Object?>[
        for (var i = 0; i < Project.songCount; i++) entries[song(i)],
      ],
    };
  }
}

/// Platform-independent part of `ProjectRepository`: JSON (de)serialization
/// incl. migrations, corrupt-data quarantine, debouncing, serialized writes
/// and **dirty tracking**: [save] diffs against the last saved project
/// ([ProjectDelta]) and hands only the changed parts to [writeDelta].
/// Subclasses provide the storage primitives.
abstract class ProjectRepositoryBase {
  ProjectRepositoryBase({required this.debounce});

  /// Default debounce of [scheduleSave] (ADR-004 R2).
  static const Duration defaultDebounce = Duration(milliseconds: 1500);

  final Duration debounce;

  Timer? _timer;
  Project? _pending;
  Future<void> _lastWrite = Future<void>.value();

  /// Last project known to be stored (null = unknown → full write).
  Project? _saved;

  /// Set when the last load found a problem (for a UI hint).
  String? lastLoadProblem;

  /// Set when the last save failed (e.g. quota exceeded on the web).
  final ValueNotifier<String?> lastSaveError = ValueNotifier<String?>(null);

  /// Wall time of the last completed save (incl. async storage I/O).
  final ValueNotifier<Duration?> lastSaveDuration = ValueNotifier<Duration?>(
    null,
  );

  /// Number of completed saves / keys written (diagnostics, tests).
  int savesCompleted = 0;
  int keysWritten = 0;

  /// Delta of the last completed save (diagnostics, tests).
  ProjectDelta? lastDelta;

  // ---- Storage primitives ---------------------------------------------------

  @protected
  Future<void> openStorage();

  /// The saved JSON, or null if nothing has been saved yet.
  @protected
  Future<String?> readText();

  /// JSON saved by an older app version under a different key/file, or null.
  @protected
  Future<String?> readLegacyText() async => null;

  /// Replaces the saved JSON (atomically where the platform allows it).
  @protected
  Future<void> writeText(String text);

  /// Moves unreadable saved data aside so the next save starts clean.
  @protected
  Future<void> quarantine();

  /// The saved project JSON object (decoded), or null if none. Default:
  /// [readText] / [readLegacyText] + [decodeJsonObject].
  @protected
  Future<Map<String, Object?>?> readProjectJson() async {
    var text = await readText();
    text ??= await readLegacyText();
    if (text == null) return null;
    return decodeJsonObject(text);
  }

  /// Called after a successful load. Return true if storage already holds
  /// exactly [project] (then the next save is incremental), false to force
  /// a full write (default when [migrated]).
  @protected
  bool didLoad(Project project, {required bool migrated}) => !migrated;

  /// Writes the parts of [project] named by [delta]. Default: the whole
  /// project via [writeText] (never called with an empty delta).
  @protected
  Future<int> writeDelta(Project project, ProjectDelta delta) async {
    await writeText(jsonEncode(project.toJson()));
    return 1;
  }

  // ---- API ------------------------------------------------------------------

  /// Loads the saved project (migrating old schemas), or the factory project
  /// if none exists or the saved data is corrupt.
  Future<LoadResult> load() async {
    lastLoadProblem = null;
    _saved = null;
    try {
      await openStorage();
    } on Object catch (e) {
      lastLoadProblem = 'Storage unavailable: $e';
      return LoadResult(
        FactoryPatterns.project(),
        problem: lastLoadProblem,
        isFactory: true,
      );
    }
    try {
      final json = await readProjectJson();
      if (json == null) {
        return LoadResult(FactoryPatterns.project(), isFactory: true);
      }
      final version = json['schemaVersion'];
      final project = Project.fromJson(json);
      final migrated = !(version is int && version >= Project.schemaVersion);
      if (didLoad(project, migrated: migrated)) _saved = project;
      return LoadResult(
        project,
        migratedFrom: (version is int && version < Project.schemaVersion)
            ? version
            : null,
      );
    } on Object catch (e) {
      lastLoadProblem = 'Saved project was unreadable and has been reset ($e)';
      debugPrint('ProjectRepository: $lastLoadProblem');
      try {
        await quarantine();
      } on Object catch (e) {
        debugPrint('ProjectRepository: could not move corrupt data aside: $e');
      }
      return LoadResult(
        FactoryPatterns.project(),
        problem: lastLoadProblem,
        isFactory: true,
      );
    }
  }

  /// Saves [project] after [debounce]; later calls replace earlier ones.
  /// Cheap (no encoding here): call it as often as you like.
  void scheduleSave(Project project) {
    _pending = project;
    _timer?.cancel();
    _timer = null;
    if (_suspended) return;
    _timer = Timer(debounce, () => unawaited(flush()));
  }

  bool _suspended = false;

  /// While suspended, [scheduleSave] only remembers the latest project
  /// (benchmarks); [resumeSaves] restarts the debounce.
  void suspendSaves() {
    _suspended = true;
    _timer?.cancel();
    _timer = null;
  }

  void resumeSaves() {
    if (!_suspended) return;
    _suspended = false;
    final p = _pending;
    if (p != null) scheduleSave(p);
  }

  /// Writes a pending debounced save immediately (e.g. on app pause).
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    final project = _pending;
    _pending = null;
    if (project != null) await save(project);
    await _lastWrite;
  }

  /// Writes the changes of [project] since the last save now. Writes are
  /// serialized.
  Future<void> save(Project project) {
    final write = _lastWrite.then((_) => _write(project));
    _lastWrite = write.then<void>(
      (_) => lastSaveError.value = null,
      onError: (Object e) {
        debugPrint('ProjectRepository: save failed: $e');
        lastSaveError.value = '$e';
      },
    );
    return _lastWrite;
  }

  Future<void> _write(Project project) async {
    final delta = ProjectDelta.between(_saved, project);
    if (delta.isEmpty) return;
    final sw = Stopwatch()..start();
    try {
      keysWritten += await writeDelta(project, delta);
    } on Object {
      _saved = null; // unknown state → next save writes everything
      rethrow;
    }
    _saved = project;
    lastDelta = delta;
    savesCompleted++;
    lastSaveDuration.value = sw.elapsed;
  }

  bool get hasPendingSave => _pending != null;

  /// Cancels the debounce timer without writing. Call [flush] first if the
  /// pending state should be kept.
  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Decodes [text] and checks that it is a JSON object.
Map<String, Object?> decodeJsonObject(String text) {
  final decoded = jsonDecode(text);
  if (decoded is! Map<Object?, Object?>) {
    throw const FormatException('top-level JSON is not an object');
  }
  return <String, Object?>{
    for (final e in decoded.entries) e.key.toString(): e.value,
  };
}
