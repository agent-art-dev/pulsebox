import 'json_utils.dart';

/// Where a recording in the Recordings library came from (UX v5 §1).
enum RecordingSource {
  master('Master'),
  mic('Microphone'),
  resample('Resampling'),
  events('Events');

  const RecordingSource(this.label);
  final String label;
}

/// Metadata of an audio recording in the Recordings library. The audio
/// itself lives in the `RecordingStore` (web: IndexedDB, native: WAV files)
/// under [id]; recordings are app-wide (not part of the project / undo).
final class AudioRecordingMeta {
  const AudioRecordingMeta({
    required this.id,
    required this.name,
    required this.createdAtMs,
    required this.source,
    required this.frames,
    required this.channels,
    required this.sampleRate,
    this.bpm,
    this.pattern,
    this.song,
  });

  final String id;
  final String name;

  /// Start of the recording, ms since epoch.
  final int createdAtMs;
  final RecordingSource source;
  final int frames;
  final int channels;
  final int sampleRate;

  /// Tempo when the recording started.
  final double? bpm;

  /// Pattern playing at the start (`A01 Name`).
  final String? pattern;

  /// Song playing at the start, if any.
  final String? song;

  DateTime get createdAt => DateTime.fromMillisecondsSinceEpoch(createdAtMs);

  Duration get duration => Duration(
    microseconds: sampleRate <= 0 ? 0 : frames * 1000000 ~/ sampleRate,
  );

  /// Size of the audio as 16-bit WAV (what a download produces).
  int get wavBytes => 44 + frames * channels * 2;

  /// Default name: `Recording 2026-11-30 19:15`.
  static String defaultName(DateTime t) =>
      'Recording ${t.year}-${_2(t.month)}-${_2(t.day)} ${_2(t.hour)}:${_2(t.minute)}';

  static String _2(int v) => v.toString().padLeft(2, '0');

  AudioRecordingMeta copyWith({String? name}) => AudioRecordingMeta(
    id: id,
    name: name ?? this.name,
    createdAtMs: createdAtMs,
    source: source,
    frames: frames,
    channels: channels,
    sampleRate: sampleRate,
    bpm: bpm,
    pattern: pattern,
    song: song,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'createdAt': createdAtMs,
    'source': source.name,
    'frames': frames,
    'channels': channels,
    'sampleRate': sampleRate,
    if (bpm != null) 'bpm': bpm,
    if (pattern != null) 'pattern': pattern,
    if (song != null) 'song': song,
  };

  /// Null when [json] has no id.
  static AudioRecordingMeta? fromJson(Object? raw) {
    final json = asJsonMap(raw);
    final id = json['id'];
    if (id is! String || id.isEmpty) return null;
    final p = json['pattern'];
    final s = json['song'];
    return AudioRecordingMeta(
      id: id,
      name: readString(json, 'name', 'Recording'),
      createdAtMs: readInt(json, 'createdAt', 0, min: 0),
      source: readEnum(json, 'source', RecordingSource.values, RecordingSource.master),
      frames: readInt(json, 'frames', 0, min: 0),
      channels: readInt(json, 'channels', 2, min: 1, max: 2),
      sampleRate: readInt(json, 'sampleRate', 48000, min: 1),
      bpm: asFiniteDouble(json['bpm']),
      pattern: p is String ? p : null,
      song: s is String ? s : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AudioRecordingMeta &&
      other.id == id &&
      other.name == name &&
      other.createdAtMs == createdAtMs &&
      other.source == source &&
      other.frames == frames &&
      other.channels == channels &&
      other.sampleRate == sampleRate &&
      other.bpm == bpm &&
      other.pattern == pattern &&
      other.song == song;

  @override
  int get hashCode => Object.hash(id, name, createdAtMs, source, frames, channels, sampleRate, bpm, pattern, song);
}
