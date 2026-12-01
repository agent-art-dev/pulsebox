import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/audio/wav_codec.dart';
import '../../data/models/models.dart';
import '../../data/repository/recording_store_base.dart';
import '../groovebox_session.dart';
import 'event_recorder_controller.dart';
import 'part_editor_controller.dart';
import 'sampler_controller.dart';
import 'session_controller.dart';

/// State of the top-bar audio recorder (⏺).
enum AudioRecState {
  idle,
  recording,
  paused,

  /// Stop pressed: collecting the audio and writing it to the library.
  saving;

  bool get active => this != idle;
}

/// One entry of the Recordings library: an audio recording or an event
/// recording (performance, `project.recordings`).
@immutable
sealed class RecordingEntry {
  const RecordingEntry();

  String get id;
  String get name;
  DateTime get createdAt;
  RecordingSource get source;
  Duration get duration;
  double? get bpm;
  String? get pattern;
  String? get song;
}

final class AudioRecordingEntry extends RecordingEntry {
  const AudioRecordingEntry(this.meta);

  final AudioRecordingMeta meta;

  @override
  String get id => meta.id;
  @override
  String get name => meta.name;
  @override
  DateTime get createdAt => meta.createdAt;
  @override
  RecordingSource get source => meta.source;
  @override
  Duration get duration => meta.duration;
  @override
  double? get bpm => meta.bpm;
  @override
  String? get pattern => meta.pattern;
  @override
  String? get song => meta.song;

  @override
  bool operator ==(Object other) => other is AudioRecordingEntry && other.meta == meta;
  @override
  int get hashCode => meta.hashCode;
}

final class EventRecordingEntry extends RecordingEntry {
  const EventRecordingEntry(this.index, this.recording);

  /// Index in `project.recordings`.
  final int index;
  final EventRecording recording;

  @override
  String get id => 'events:$index:${recording.createdAtMs}';
  @override
  String get name => recording.name;
  @override
  DateTime get createdAt => DateTime.fromMillisecondsSinceEpoch(recording.createdAtMs);
  @override
  RecordingSource get source => RecordingSource.events;
  @override
  Duration get duration => recording.length;

  int get eventCount => recording.events.length;

  PerfEvent? _first(PerfEventType t) {
    for (final e in recording.events) {
      if (e.type == t) return e;
    }
    return null;
  }

  @override
  double? get bpm => _first(PerfEventType.tempo)?.doubleArg(0, 120);
  @override
  String? get pattern {
    final e = _first(PerfEventType.pattern);
    return e == null ? null : Project.patternLabel(e.intArg(0));
  }

  @override
  String? get song => null;

  @override
  bool operator ==(Object other) =>
      other is EventRecordingEntry && other.index == index && identical(other.recording, recording);
  @override
  int get hashCode => Object.hash(index, recording);
}

/// Recordings (UX v5 §1): the ⏺ audio recorder of the top bar (master output
/// or microphone; start → pause/resume → stop = automatic save) and the
/// Recordings library (audio + event recordings: metadata, preview,
/// download WAV, rename, use as sample, delete with undo).
///
/// Audio comes from the engine's recorder tap where available (web:
/// streamed from the AudioWorklet, no length limit, nothing preallocated)
/// or from the engine capture (native) in segments: pause ends a segment,
/// resume starts the next one, segments reaching [segmentSeconds] roll over.
/// The audio is stored in the [RecordingStore] (web IndexedDB, native WAV
/// files) and survives restarts; the library is app-wide (not in the
/// project, not part of pattern undo).
class RecordingsController extends SessionController {
  RecordingsController(
    super.session, {
    required this.store,
    required this.sampler,
    required this.events,
    required this.partEditor,
  }) {
    session.addTickListener(_onTick);
    unawaited(load());
  }

  final RecordingStore store;
  final SamplerController sampler;
  final EventRecorderController events;
  final PartEditorController partEditor;

  /// Length of one engine-capture segment (native); longer recordings roll
  /// over into the next segment.
  static const double segmentSeconds = 300;

  // ---- recorder state ----

  final ValueNotifier<AudioRecState> state = ValueNotifier<AudioRecState>(AudioRecState.idle);

  /// Recorded time (paused time excluded); updated ≤ 10× per second.
  final ValueNotifier<Duration> elapsed = ValueNotifier<Duration>(Duration.zero);

  /// Source of the next recording (master output or microphone).
  final ValueNotifier<RecordingSource> source = ValueNotifier<RecordingSource>(RecordingSource.master);

  /// The recording just saved (UI: "Recording saved · Open" toast).
  final ValueNotifier<AudioRecordingMeta?> lastSaved = ValueNotifier<AudioRecordingMeta?>(null);

  /// Audio recordings, newest first.
  final ValueNotifier<List<AudioRecordingMeta>> audio =
      ValueNotifier<List<AudioRecordingMeta>>(const <AudioRecordingMeta>[]);

  /// Id of the entry being previewed (audio) / played (events), or null.
  final ValueNotifier<String?> previewing = ValueNotifier<String?>(null);

  /// Preview position in seconds (audio previews).
  final ValueNotifier<double> previewPosition = ValueNotifier<double>(0);

  bool _loaded = false;
  Future<void>? _loading;
  final List<SampleBuffer> _segments = <SampleBuffer>[];
  final Stopwatch _watch = Stopwatch();
  Duration _segmentStartedAt = Duration.zero;
  bool _useTap = false;
  CaptureSource _captureSource = CaptureSource.resample;
  ({int startedAtMs, double bpm, String pattern, String? song, RecordingSource source})? _context;
  int _nextId = 0;

  final Map<String, SampleBuffer> _audioCache = <String, SampleBuffer>{};
  final List<String> _cacheOrder = <String>[];
  final Map<String, Float32List> _peaks = <String, Float32List>{};

  /// Last deleted entry, restorable with [undoDelete].
  _Trash? _trash;

  @override
  List<Listenable> get dependencies => <Listenable>[session.slices.recordings];

  @override
  Object? selectKey() => session.project.recordings;

  bool get loaded => _loaded;

  /// Whether the store survives restarts (false: in-memory fallback).
  bool get persistent => store.persistent;

  bool get isRecording => state.value.active;

  /// Loads the library from the store (called on creation).
  Future<void> load() => _loading ??= () async {
    try {
      final list = await store.list();
      list.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
      if (isDisposed) return;
      // Keep anything saved while loading.
      final ids = list.map((m) => m.id).toSet();
      audio.value = <AudioRecordingMeta>[
        ...audio.value.where((m) => !ids.contains(m.id)),
        ...list,
      ];
    } on Object catch (e) {
      session.message.value = 'Could not load recordings: $e';
    }
    _loaded = true;
    if (!isDisposed) notifyListeners();
  }();

  /// All entries (audio + events), newest first.
  List<RecordingEntry> get entries {
    final out = <RecordingEntry>[
      for (final m in audio.value) AudioRecordingEntry(m),
      for (var i = 0; i < events.recordings.length; i++) EventRecordingEntry(i, events.recordings[i]),
    ];
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  /// Listenable for widgets showing [entries].
  late final Listenable entriesListenable = Listenable.merge(<Listenable>[audio, this]);

  // ---------------------------------------------------------------------------
  // Recorder
  // ---------------------------------------------------------------------------

  CaptureSource get _sourceToCapture =>
      source.value == RecordingSource.mic ? CaptureSource.input : CaptureSource.resample;

  int get _rate => session.engine.sampleRate > 0 ? session.engine.sampleRate : 48000;

  /// Starts recording [source] (default: [this.source]). Returns false (with
  /// `session.message`) when it cannot start.
  Future<bool> start({RecordingSource? source}) async {
    if (state.value != AudioRecState.idle) return false;
    if (source != null && source != RecordingSource.events) this.source.value = source;
    final src = this.source.value == RecordingSource.mic ? RecordingSource.mic : RecordingSource.master;
    if (src == RecordingSource.mic && !session.engine.inputEnabled) {
      if (!await sampler.enableInput()) return false;
    }
    final Object e = session.engine;
    _useTap = e is RecorderTap && e.supportsRecorderTap;
    _captureSource = _sourceToCapture;
    if (!_useTap && sampler.sampling.value) {
      session.message.value = 'The sampler is recording – finish sampling first';
      return false;
    }
    _segments.clear();
    final now = DateTime.now();
    final song = session.slices.songPosition.value >= 0 ? session.slices.song.value.name : null;
    _context = (
      startedAtMs: now.millisecondsSinceEpoch,
      bpm: session.slices.bpm.value,
      pattern: '${Project.patternLabel(session.currentPatternIndex)} ${session.pattern.name}'.trim(),
      song: song,
      source: src,
    );
    try {
      _startSegment();
    } on Object catch (err) {
      session.message.value = 'Recording failed: $err';
      _context = null;
      return false;
    }
    _watch
      ..reset()
      ..start();
    elapsed.value = Duration.zero;
    state.value = AudioRecState.recording;
    return true;
  }

  void _startSegment() {
    final e = session.engine;
    if (_useTap) {
      (e as RecorderTap).tapStart(_captureSource, channels: 2);
    } else {
      e.startCapture(
        _captureSource,
        channels: 2,
        maxFrames: (segmentSeconds * _rate).round(),
      );
      _segmentStartedAt = session.clock();
    }
  }

  Future<void> _endSegment() async {
    if (_useTap) return;
    final seg = await session.engine.stopCapture();
    if (seg != null && seg.frames > 0) _segments.add(seg);
  }

  /// Pauses (the paused time is not recorded).
  Future<void> pause() async {
    if (state.value != AudioRecState.recording) return;
    state.value = AudioRecState.paused;
    _watch.stop();
    if (_useTap) {
      (session.engine as RecorderTap).tapPause(true);
    } else {
      try {
        await _endSegment();
      } on Object catch (e) {
        session.message.value = 'Recording failed: $e';
      }
    }
  }

  /// Continues after [pause].
  Future<void> resume() async {
    if (state.value != AudioRecState.paused) return;
    if (_useTap) {
      (session.engine as RecorderTap).tapPause(false);
    } else {
      try {
        _startSegment();
      } on Object catch (e) {
        session.message.value = 'Recording failed: $e';
        return;
      }
    }
    _watch.start();
    state.value = AudioRecState.recording;
  }

  Future<void> togglePause() =>
      state.value == AudioRecState.paused ? resume() : pause();

  /// Stops and saves the recording to the library (no dialog). Returns the
  /// new entry, or null when nothing was recorded.
  Future<AudioRecordingMeta?> stop() async {
    final was = state.value;
    if (was == AudioRecState.idle || was == AudioRecState.saving) return null;
    state.value = AudioRecState.saving;
    _watch.stop();
    SampleBuffer? result;
    try {
      if (_useTap) {
        result = await (session.engine as RecorderTap).tapStop();
      } else {
        if (was == AudioRecState.recording) await _endSegment();
        result = _concat(_segments);
      }
    } on Object catch (e) {
      session.message.value = 'Recording failed: $e';
    }
    _segments.clear();
    final ctx = _context;
    _context = null;
    if (result == null || result.frames == 0 || ctx == null) {
      state.value = AudioRecState.idle;
      elapsed.value = Duration.zero;
      if (ctx != null) session.message.value = 'Nothing was recorded';
      return null;
    }
    final meta = AudioRecordingMeta(
      id: 'rec_${ctx.startedAtMs}_${_nextId++}',
      name: AudioRecordingMeta.defaultName(DateTime.fromMillisecondsSinceEpoch(ctx.startedAtMs)),
      createdAtMs: ctx.startedAtMs,
      source: ctx.source,
      frames: result.frames,
      channels: result.channels,
      sampleRate: result.sampleRate,
      bpm: ctx.bpm,
      pattern: ctx.pattern,
      song: ctx.song,
    );
    _cache(meta.id, result);
    audio.value = <AudioRecordingMeta>[meta, ...audio.value];
    try {
      await store.put(meta, result);
    } on Object catch (e) {
      session.message.value = 'Recording kept for this session only – could not store it: $e';
    }
    state.value = AudioRecState.idle;
    elapsed.value = Duration.zero;
    lastSaved.value = meta;
    return meta;
  }

  static SampleBuffer? _concat(List<SampleBuffer> parts) {
    if (parts.isEmpty) return null;
    if (parts.length == 1) return parts.single;
    final ch = parts.first.channels;
    final rate = parts.first.sampleRate;
    var n = 0;
    for (final p in parts) {
      n += p.frames * ch;
    }
    final out = Float32List(n);
    var o = 0;
    for (final p in parts) {
      if (p.channels == ch) {
        final len = p.frames * ch;
        out.setRange(o, o + len, p.data);
        o += len;
      } else {
        // Mono segment in a stereo recording (should not happen): duplicate.
        for (var f = 0; f < p.frames; f++) {
          for (var c = 0; c < ch; c++) {
            out[o++] = p.data[f * p.channels + (c % p.channels)];
          }
        }
      }
    }
    return SampleBuffer(data: out, channels: ch, sampleRate: rate);
  }

  void _onTick(TickInfo info) {
    final st = state.value;
    if (st == AudioRecState.recording) {
      final d = _watch.elapsed;
      if (d.inMilliseconds ~/ 100 != elapsed.value.inMilliseconds ~/ 100) {
        elapsed.value = Duration(milliseconds: d.inMilliseconds ~/ 100 * 100);
      }
      // Engine capture segment full: roll over into the next one.
      if (!_useTap &&
          session.readouts.captureState.value == CaptureState.done &&
          info.now - _segmentStartedAt > const Duration(milliseconds: 500)) {
        _segmentStartedAt = info.now;
        unawaited(_roll());
      }
    }
    if (_previewAudio) {
      final Object e = session.engine;
      final pos = e is AudioPreviewPlayer ? e.previewPosition : -1.0;
      if (pos < 0 && _previewStarted) {
        _previewAudio = false;
        previewing.value = null;
        previewPosition.value = 0;
      } else if (pos >= 0) {
        _previewStarted = true;
        if ((pos - previewPosition.value).abs() >= 0.05) previewPosition.value = pos;
      }
    }
    final id = previewing.value;
    if (id != null && id.startsWith('events:') && events.playingIndex.value == null) {
      previewing.value = null;
    }
  }

  Future<void> _roll() async {
    try {
      await _endSegment();
      if (state.value == AudioRecState.recording) _startSegment();
    } on Object catch (e) {
      session.message.value = 'Recording failed: $e';
    }
  }

  // ---------------------------------------------------------------------------
  // Library
  // ---------------------------------------------------------------------------

  AudioRecordingMeta? metaOf(String id) {
    for (final m in audio.value) {
      if (m.id == id) return m;
    }
    return null;
  }

  void _cache(String id, SampleBuffer a) {
    _audioCache[id] = a;
    _cacheOrder
      ..remove(id)
      ..add(id);
    while (_cacheOrder.length > 2) {
      _audioCache.remove(_cacheOrder.removeAt(0));
    }
  }

  /// Audio of recording [id] (from the store, cached).
  Future<SampleBuffer?> audioOf(String id) async {
    final c = _audioCache[id];
    if (c != null) return c;
    final a = await store.audio(id);
    if (a != null) _cache(id, a);
    return a;
  }

  /// Min/max peaks (`[min0, max0, …]`, [buckets] columns) for a waveform;
  /// null until computed ([loadPeaks]).
  Float32List? peaksOf(String id) => _peaks[id];

  /// Computes the waveform of [id] (notifies [audio] listeners when done).
  Future<Float32List?> loadPeaks(String id, {int buckets = 256}) async {
    final have = _peaks[id];
    if (have != null) return have;
    final a = await audioOf(id);
    if (a == null) return null;
    final out = Float32List(buckets * 2);
    if (a.frames > 0) {
      final per = a.frames / buckets;
      // Sparse scan (≤ 64 samples per bucket): fast for long recordings.
      for (var b = 0; b < buckets; b++) {
        final from = (b * per).floor();
        final to = ((b + 1) * per).ceil().clamp(from + 1, a.frames).toInt();
        final stride = ((to - from) / 64).ceil().clamp(1, 1 << 20).toInt();
        var mn = 0.0, mx = 0.0;
        for (var f = from; f < to; f += stride) {
          for (var c = 0; c < a.channels; c++) {
            final v = a.data[f * a.channels + c];
            if (v < mn) mn = v;
            if (v > mx) mx = v;
          }
        }
        out[2 * b] = mn;
        out[2 * b + 1] = mx;
      }
    }
    _peaks[id] = out;
    if (!isDisposed) notifyListeners();
    return out;
  }

  /// Renames an entry.
  Future<void> rename(RecordingEntry entry, String name) async {
    final n = name.trim();
    if (n.isEmpty) return;
    switch (entry) {
      case AudioRecordingEntry(:final meta):
        final next = meta.copyWith(name: n);
        audio.value = <AudioRecordingMeta>[
          for (final m in audio.value) m.id == meta.id ? next : m,
        ];
        try {
          await store.putMeta(next);
        } on Object catch (e) {
          session.message.value = 'Could not rename: $e';
        }
      case EventRecordingEntry(:final index):
        events.rename(index, n);
    }
  }

  /// Deletes an entry; [undoDelete] restores it (until the next delete).
  Future<void> delete(RecordingEntry entry) async {
    if (previewing.value == entry.id) stopPreview();
    switch (entry) {
      case AudioRecordingEntry(:final meta):
        SampleBuffer? a;
        try {
          a = await audioOf(meta.id);
        } on Object {
          a = null;
        }
        _trash = _Trash.audio(meta, a);
        audio.value = <AudioRecordingMeta>[
          for (final m in audio.value)
            if (m.id != meta.id) m,
        ];
        _audioCache.remove(meta.id);
        _cacheOrder.remove(meta.id);
        _peaks.remove(meta.id);
        try {
          await store.delete(meta.id);
        } on Object catch (e) {
          session.message.value = 'Could not delete: $e';
        }
      case EventRecordingEntry(:final index, :final recording):
        _trash = _Trash.events(index, recording);
        events.delete(index);
    }
  }

  bool get canUndoDelete => _trash != null;

  /// Restores the last deleted entry.
  Future<bool> undoDelete() async {
    final t = _trash;
    _trash = null;
    if (t == null) return false;
    final meta = t.meta;
    if (meta != null) {
      final list = <AudioRecordingMeta>[meta, ...audio.value]
        ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
      audio.value = list;
      final a = t.audio;
      if (a != null) {
        _cache(meta.id, a);
        try {
          await store.put(meta, a);
        } on Object catch (e) {
          session.message.value = 'Could not restore: $e';
        }
      }
      return true;
    }
    final rec = t.event;
    if (rec != null) {
      final list = List<EventRecording>.of(session.project.recordings);
      list.insert(t.index.clamp(0, list.length).toInt(), rec);
      session.updateProject((p) => p.copyWith(recordings: list));
      return true;
    }
    return false;
  }

  static String fileNameOf(String name) {
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '-').trim();
    return '${safe.isEmpty ? 'recording' : safe}.wav';
  }

  /// Encodes recording [id] as WAV ([encoding], default 16-bit).
  Future<Uint8List?> wavOf(String id, {WavEncoding encoding = WavEncoding.pcm16}) async {
    final a = await audioOf(id);
    return a == null ? null : WavCodec.encode(a, encoding: encoding);
  }

  /// Downloads (web) / saves (native) recording [id] as WAV. Returns the
  /// path / file name, or null.
  Future<String?> download(String id, {WavEncoding encoding = WavEncoding.pcm16}) async {
    final meta = metaOf(id);
    if (meta == null) return null;
    final bytes = await wavOf(id, encoding: encoding);
    if (bytes == null) {
      session.message.value = 'Audio of "${meta.name}" is not available';
      return null;
    }
    try {
      return await session.platform.files.saveFile(fileNameOf(meta.name), bytes, mime: 'audio/wav');
    } on Object catch (e) {
      session.message.value = 'Download failed: $e';
      return null;
    }
  }

  /// Adds recording [id] to the sample library and assigns it to the
  /// selected part (like the sampler's "Import WAV").
  Future<SampleMeta?> useAsSample(String id) async {
    final meta = metaOf(id);
    final a = await audioOf(id);
    if (meta == null || a == null) return null;
    final name = meta.name.length > 16 ? meta.name.substring(0, 16) : meta.name;
    final s = await sampler.addSample(a, name: name);
    if (s != null) partEditor.assignSample(s.slot);
    return s;
  }

  // ---- preview ----

  bool _previewAudio = false;
  bool _previewStarted = false;

  /// Whether audio previews can play on this platform.
  bool get canPreviewAudio {
    final Object e = session.engine;
    return e is AudioPreviewPlayer && e.supportsPreview;
  }

  /// Plays [entry]: audio previews on the output; event recordings replay in
  /// the app (event player).
  Future<void> play(RecordingEntry entry, {double fromSeconds = 0}) async {
    stopPreview();
    switch (entry) {
      case AudioRecordingEntry(:final meta):
        final e = session.engine;
        if (!canPreviewAudio) {
          session.message.value = 'Preview is not available here – download the WAV to listen';
          return;
        }
        final a = await audioOf(meta.id);
        if (a == null) {
          session.message.value = 'Audio of "${meta.name}" is not available';
          return;
        }
        unawaited(loadPeaks(meta.id));
        previewing.value = meta.id;
        previewPosition.value = fromSeconds;
        _previewAudio = true;
        _previewStarted = false;
        try {
          await (e as AudioPreviewPlayer).previewPlay(a, fromSeconds: fromSeconds);
          // From now on a position of -1 means "ended".
          if (previewing.value == meta.id) _previewStarted = true;
        } on Object catch (err) {
          _previewAudio = false;
          previewing.value = null;
          session.message.value = 'Preview failed: $err';
        }
      case EventRecordingEntry(:final index):
        events.play(index);
        previewing.value = entry.id;
    }
  }

  void stopPreview() {
    final id = previewing.value;
    if (id == null) return;
    if (id.startsWith('events:')) {
      events.stopPlayback();
    } else {
      final Object e = session.engine;
      if (e is AudioPreviewPlayer) e.previewStop();
    }
    _previewAudio = false;
    previewing.value = null;
    previewPosition.value = 0;
  }

  @override
  void dispose() {
    session.removeTickListener(_onTick);
    if (state.value.active && _useTap) {
      final Object e = session.engine;
      if (e is RecorderTap) unawaited(e.tapStop().then<void>((_) {}, onError: (Object _) {}));
    }
    stopPreview();
    state.dispose();
    elapsed.dispose();
    source.dispose();
    lastSaved.dispose();
    audio.dispose();
    previewing.dispose();
    previewPosition.dispose();
    super.dispose();
  }
}

final class _Trash {
  _Trash.audio(AudioRecordingMeta this.meta, this.audio) : index = 0, event = null;
  _Trash.events(this.index, EventRecording this.event) : meta = null, audio = null;

  final AudioRecordingMeta? meta;
  final SampleBuffer? audio;
  final int index;
  final EventRecording? event;
}
