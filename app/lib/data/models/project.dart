import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'event_recording.dart';
import 'global_settings.dart';
import 'json_utils.dart';
import 'migration_v1.dart';
import 'migration_v2.dart';
import 'pattern.dart';
import 'sample_meta.dart';
import 'song.dart';

/// Thrown when a project file cannot be interpreted at all.
final class ProjectFormatException implements Exception {
  ProjectFormatException(this.message);
  final String message;

  @override
  String toString() => 'ProjectFormatException: $message';
}

/// The whole persisted state (schema v3): 256 patterns (banks A–D × 64),
/// 8 pattern-set groups, 64 songs, global settings, sample library metadata
/// and event recordings.
@immutable
final class Project {
  factory Project({
    List<GroovePattern>? patterns,
    int currentPatternIndex = 0,
    List<List<int?>>? patternSets,
    GlobalSettings settings = const GlobalSettings(),
    List<SampleMeta>? samples,
    List<EventRecording>? recordings,
    List<Song?>? songs,
    int currentSongIndex = 0,
  }) => Project._(
    _normPatterns(patterns),
    currentPatternIndex.clamp(0, patternCount - 1).toInt(),
    _normSets(patternSets),
    settings,
    _normSamples(samples),
    _normRecordings(recordings),
    _normSongs(songs),
    currentSongIndex.clamp(0, songCount - 1).toInt(),
  );

  /// Trusted constructor (all lists already normalized). [copyWith] keeps
  /// unchanged lists – and their identity – as they are, so observers can
  /// compare by identity (slices, incremental persistence).
  Project._(
    this.patterns,
    this.currentPatternIndex,
    this.patternSets,
    this.settings,
    this.samples,
    this.recordings,
    this.songs,
    this.currentSongIndex,
  );

  static List<GroovePattern> _normPatterns(List<GroovePattern>? patterns) =>
      List<GroovePattern>.unmodifiable(<GroovePattern>[
        for (var i = 0; i < patternCount; i++)
          (patterns != null && i < patterns.length) ? patterns[i] : initPattern,
      ]);

  static List<List<int?>> _normSets(List<List<int?>>? patternSets) =>
      List<List<int?>>.unmodifiable(<List<int?>>[
        for (var g = 0; g < patternSetGroups; g++)
          List<int?>.unmodifiable(<int?>[
            for (var p = 0; p < patternSetPads; p++)
              _validIndex(
                (patternSets != null &&
                        g < patternSets.length &&
                        p < patternSets[g].length)
                    ? patternSets[g][p]
                    : null,
              ),
          ]),
      ]);

  static List<SampleMeta> _normSamples(List<SampleMeta>? samples) =>
      List<SampleMeta>.unmodifiable(_uniqueSlots(samples));

  static List<EventRecording> _normRecordings(List<EventRecording>? r) =>
      List<EventRecording>.unmodifiable(r ?? const <EventRecording>[]);

  static List<Song> _normSongs(List<Song?>? songs) =>
      List<Song>.unmodifiable(<Song>[
        for (var i = 0; i < songCount; i++)
          (songs != null && i < songs.length && songs[i] != null)
              ? songs[i]!
              : Song.empty,
      ]);

  static const int schemaVersion = 3;
  static const int patternCount = 256;
  static const int patternsPerBank = 64;
  static const int patternSetGroups = 8;
  static const int patternSetPads = 16;
  static const int songCount = 64;

  /// `A01`…`D64` label of pattern [index].
  static String patternLabel(int index) {
    final i = index.clamp(0, patternCount - 1).toInt();
    final bank = String.fromCharCode(65 + i ~/ patternsPerBank);
    return '$bank${(i % patternsPerBank + 1).toString().padLeft(2, '0')}';
  }

  /// `S01`…`S64` label of song [index].
  static String songLabel(int index) =>
      'S${(index.clamp(0, songCount - 1) + 1).toString().padLeft(2, '0')}';

  /// Shared INIT pattern for empty slots (identity is used to elide empty
  /// slots in JSON).
  static final GroovePattern initPattern = GroovePattern.init();

  static int? _validIndex(int? i) =>
      (i == null || i < 0 || i >= patternCount) ? null : i;

  static List<SampleMeta> _uniqueSlots(List<SampleMeta>? input) {
    final bySlot = <int, SampleMeta>{
      for (final s in input ?? const <SampleMeta>[]) s.slot: s,
    };
    return bySlot.values.toList()..sort((a, b) => a.slot.compareTo(b.slot));
  }

  final List<GroovePattern> patterns;
  final int currentPatternIndex;

  /// `patternSets[group][pad]` = pattern index or null.
  final List<List<int?>> patternSets;
  final GlobalSettings settings;

  /// Sorted by slot, unique slots.
  final List<SampleMeta> samples;
  final List<EventRecording> recordings;

  /// Exactly [songCount] songs ([Song.empty] for unused slots).
  final List<Song> songs;
  final int currentSongIndex;

  GroovePattern get currentPattern => patterns[currentPatternIndex];
  Song get currentSong => songs[currentSongIndex];

  SampleMeta? sample(int slot) {
    for (final s in samples) {
      if (s.slot == slot) return s;
    }
    return null;
  }

  /// First unused sample slot, or null when all 128 are used.
  int? get freeSampleSlot {
    final used = <int>{for (final s in samples) s.slot};
    for (var i = 0; i < PeConst.maxSamples; i++) {
      if (!used.contains(i)) return i;
    }
    return null;
  }

  bool isEmptySlot(int index) => identical(patterns[index], initPattern);

  Project copyWith({
    List<GroovePattern>? patterns,
    int? currentPatternIndex,
    List<List<int?>>? patternSets,
    GlobalSettings? settings,
    List<SampleMeta>? samples,
    List<EventRecording>? recordings,
    List<Song>? songs,
    int? currentSongIndex,
  }) => Project._(
    patterns == null || identical(patterns, this.patterns)
        ? this.patterns
        : _normPatterns(patterns),
    currentPatternIndex == null
        ? this.currentPatternIndex
        : currentPatternIndex.clamp(0, patternCount - 1).toInt(),
    patternSets == null || identical(patternSets, this.patternSets)
        ? this.patternSets
        : _normSets(patternSets),
    settings ?? this.settings,
    samples == null || identical(samples, this.samples)
        ? this.samples
        : _normSamples(samples),
    recordings == null || identical(recordings, this.recordings)
        ? this.recordings
        : _normRecordings(recordings),
    songs == null || identical(songs, this.songs)
        ? this.songs
        : _normSongs(songs),
    currentSongIndex == null
        ? this.currentSongIndex
        : currentSongIndex.clamp(0, songCount - 1).toInt(),
  );

  Project withSong(int index, Song song) {
    final next = List<Song>.of(songs);
    next[index] = song;
    return copyWith(songs: next);
  }

  Project updateSong(int index, Song Function(Song) f) =>
      withSong(index, f(songs[index]));

  Project withPattern(int index, GroovePattern pattern) {
    final next = List<GroovePattern>.of(patterns);
    next[index] = pattern;
    return copyWith(patterns: next);
  }

  Project updatePattern(int index, GroovePattern Function(GroovePattern) f) =>
      withPattern(index, f(patterns[index]));

  Project withCurrentPattern(GroovePattern pattern) =>
      withPattern(currentPatternIndex, pattern);

  Project withPatternSet(int group, int pad, int? patternIndex) {
    final next = <List<int?>>[
      for (final g in patternSets) List<int?>.of(g),
    ];
    next[group][pad] = patternIndex;
    return copyWith(patternSets: next);
  }

  Project withSample(SampleMeta meta) => copyWith(
    samples: <SampleMeta>[
      for (final s in samples)
        if (s.slot != meta.slot) s,
      meta,
    ],
  );

  Project withoutSample(int slot) => copyWith(
    samples: <SampleMeta>[
      for (final s in samples)
        if (s.slot != slot) s,
    ],
  );

  // ---- JSON ----

  static final Expando<Map<String, Object?>> _patternJsonCache =
      Expando<Map<String, Object?>>('patternJson');

  /// Pattern JSON, memoized per (immutable) pattern instance.
  static Map<String, Object?> patternJson(GroovePattern p) =>
      _patternJsonCache[p] ??= p.toJson();

  Map<String, Object?> toJson() => <String, Object?>{
    'app': 'pulsebox',
    'type': 'project',
    'schemaVersion': schemaVersion,
    'currentPatternIndex': currentPatternIndex,
    // Empty (INIT) slots are written as null.
    'patterns': <Object?>[
      for (final p in patterns) identical(p, initPattern) ? null : patternJson(p),
    ],
    'patternSets': patternSets,
    'settings': settings.toJson(),
    'samples': <Object?>[for (final s in samples) s.toJson()],
    'recordings': <Object?>[for (final r in recordings) r.toJson()],
    'currentSongIndex': currentSongIndex,
    // Empty songs are written as null.
    'songs': <Object?>[
      for (final s in songs) s.isDefault ? null : s.toJson(),
    ],
  };

  /// Throws [ProjectFormatException] when [json] is not a Pulsebox project
  /// or comes from a newer, unknown schema. Version 1 and 2 files are
  /// migrated (v1 → v3 directly, v2 → v3 via `MigrationV2`).
  factory Project.fromJson(Map<String, Object?> raw) {
    final version = raw['schemaVersion'];
    if (version is! int) {
      throw ProjectFormatException('missing schemaVersion');
    }
    if (version > schemaVersion) {
      throw ProjectFormatException(
        'schemaVersion $version is newer than supported ($schemaVersion)',
      );
    }
    if (version < 2) return MigrationV1.project(raw);
    final json = version == 2 ? MigrationV2.projectJson(raw) : raw;
    final rawPatterns = asJsonList(json['patterns']);
    if (rawPatterns.isEmpty) throw ProjectFormatException('no patterns');
    return Project(
      patterns: <GroovePattern>[
        for (final p in rawPatterns)
          p == null ? initPattern : GroovePattern.fromJson(asJsonMap(p)),
      ],
      currentPatternIndex: readInt(json, 'currentPatternIndex', 0),
      patternSets: <List<int?>>[
        for (final g in asJsonList(json['patternSets']))
          <int?>[for (final v in asJsonList(g)) asInt(v)],
      ],
      settings: GlobalSettings.fromJson(asJsonMap(json['settings'])),
      samples: <SampleMeta>[
        for (final s in asJsonList(json['samples']))
          if (SampleMeta.tryFromJson(asJsonMap(s)) != null)
            SampleMeta.tryFromJson(asJsonMap(s))!,
      ],
      recordings: <EventRecording>[
        for (final r in asJsonList(json['recordings']))
          EventRecording.fromJson(asJsonMap(r)),
      ],
      songs: <Song?>[
        for (final s in asJsonList(json['songs']))
          s == null ? null : Song.fromJson(asJsonMap(s)),
      ],
      currentSongIndex: readInt(json, 'currentSongIndex', 0),
    );
  }

  /// Reads a pattern object of schema [version] (2 = migrated first).
  static GroovePattern patternFromJson(
    Map<String, Object?> json, {
    int version = schemaVersion,
  }) => GroovePattern.fromJson(
    version < 3 ? MigrationV2.patternJson(json) : json,
  );

  /// `.pulse` file for a single pattern.
  static Map<String, Object?> patternFileJson(GroovePattern p) =>
      <String, Object?>{
        'app': 'pulsebox',
        'type': 'pattern',
        'schemaVersion': schemaVersion,
        'pattern': p.toJson(),
      };

  /// Parses a `.pulse` pattern file (v3, v2, v1, or a project's current
  /// pattern).
  static GroovePattern patternFromFileJson(Map<String, Object?> json) {
    final version = json['schemaVersion'];
    if (version is! int) throw ProjectFormatException('missing schemaVersion');
    if (version > schemaVersion) {
      throw ProjectFormatException('schemaVersion $version is too new');
    }
    if (json['type'] == 'pattern' && json['pattern'] is Map) {
      if (version < 2) {
        return MigrationV1.pattern(asJsonMap(json['pattern']));
      }
      return patternFromJson(asJsonMap(json['pattern']), version: version);
    }
    if (json['patterns'] is List) {
      final p = Project.fromJson(json);
      return p.currentPattern;
    }
    throw ProjectFormatException('not a pattern file');
  }
}
