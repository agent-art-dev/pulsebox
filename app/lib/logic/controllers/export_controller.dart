import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/audio/wav_codec.dart';
import '../../data/models/models.dart';
import '../../data/repository/project_repository_base.dart' show decodeJsonObject;
import '../midi_file.dart';
import '../song_arranger.dart';
import 'session_controller.dart';

/// Phase of an export/import job.
enum ExportPhase { idle, rendering, saving, done, error }

/// Progress/result of the current export job.
@immutable
final class ExportStatus {
  const ExportStatus(this.phase, {this.progress = 0, this.message, this.path});

  static const ExportStatus idle = ExportStatus(ExportPhase.idle);

  final ExportPhase phase;

  /// 0..1 while rendering.
  final double progress;

  /// Error text or a short description.
  final String? message;

  /// Saved path (native) / downloaded file name (web).
  final String? path;

  bool get busy => phase == ExportPhase.rendering || phase == ExportPhase.saving;
}

/// Audio export (offline render -> WAV -> save/download) and file
/// export/import of patterns and whole projects (`.pulse` JSON).
///
/// Offline rendering uses a separate headless engine (native) / a separate
/// main-thread wasm instance (web) – the live engine keeps playing.
/// Sample audio is included in renders when loaded; `.pulse` files contain
/// sample *metadata* only.
class ExportController extends SessionController {
  ExportController(super.session);

  final ValueNotifier<ExportStatus> status = ValueNotifier<ExportStatus>(
    ExportStatus.idle,
  );

  @override
  List<Listenable> get dependencies => const <Listenable>[];

  @override
  Object? selectKey() => null;

  /// Sample rate used for exports.
  int get sampleRate =>
      session.engine.sampleRate > 0 ? session.engine.sampleRate : 48000;

  // ---- audio ----

  /// The offline job for pattern [index]: fresh engine, settings, pattern
  /// pushed to ACTIVE, play; [loops] loops plus [tailSeconds].
  OfflineRenderJob buildPatternJob(
    int index, {
    int loops = 1,
    double tailSeconds = 0,
    int? rate,
  }) {
    final sr = rate ?? sampleRate;
    final p = session.patternAt(index);
    final r = CommandRecorder();
    _pushSettings(r);
    p.pushTo(r, overrides: session.pushOverrides(index));
    r.play();
    final frames = (loops * p.loopSeconds * sr).round() + (tailSeconds * sr).round();
    return OfflineRenderJob(
      commands: r.commands,
      frames: frames,
      samples: _samplesFor(p),
      sampleRate: sr,
      rom: _romFor(),
    );
  }

  /// Commands every offline render starts with (performance settings).
  void _pushSettings(CommandRecorder r) {
    final s = session.settings;
    r
      ..setGlobalParam(GlobalParam.masterLevel, s.masterLevel)
      ..setGlobalParam(GlobalParam.metronome, 0)
      ..setGlobalParam(GlobalParam.masterTune, s.masterTune)
      ..setGlobalParam(GlobalParam.tubeOn, s.tubeOn ? 1 : 0)
      ..setGlobalParam(GlobalParam.tubeGain, s.tubeGain);
  }

  /// ROM waves a render needs (all generated ones, so ROM models sound).
  List<int> _romFor() => <int>[
    for (var i = 0; i < session.tables.count(PeTable.rom); i++)
      if (session.engine.romReady(i)) i,
  ];

  /// Host-driven offline job for song [songIndex] (native / fake engines):
  /// position 0 is pushed to ACTIVE and played; while position k plays, at
  /// half its duration, position k+1 is pushed to PENDING and committed at
  /// the loop end – exactly what the live song player does, so the render
  /// matches live playback (sample-accurate boundaries). After the last
  /// position a silent buffer lets [tailSeconds] of effect tails ring.
  OfflineRenderJob buildSongJob(
    int songIndex, {
    double tailSeconds = 2,
    int? rate,
  }) {
    final sr = rate ?? sampleRate;
    final song = session.project.songs[songIndex];
    if (song.isEmpty) throw StateError('song ${songIndex + 1} is empty');
    final arr = SongArranger(session.patternAt);
    final locked = session.lockedBpm;
    final r = CommandRecorder();
    _pushSettings(r);
    PushOverrides ov(int k) => arr.overrides(song, k, lockedBpm: locked);
    arr.pushPosition(r, song, 0, overrides: ov(0), transpose: session.transpose.value);
    r.play();
    final starts = arr.startTimes(song, lockedBpm: locked);
    final schedule = <ScheduledCommands>[];
    for (var k = 0; k < song.length; k++) {
      final mid = ((starts[k] + starts[k + 1]) / 2 * sr).round();
      final c = CommandRecorder()..setEditTarget(EditTarget.pending);
      if (k + 1 < song.length) {
        arr.pushPosition(c, song, k + 1, overrides: ov(k + 1), transpose: session.transpose.value);
      } else {
        final last = arr.patternOf(song, k);
        c
          ..clearPattern()
          ..setGlobalParam(GlobalParam.bpm, arr.baseBpm(song, k, lockedBpm: locked))
          ..setGlobalParam(GlobalParam.length, last.lengthSteps.toDouble())
          ..setGlobalParam(GlobalParam.beat, last.beat.value.toDouble());
      }
      c
        ..setEditTarget(EditTarget.active)
        ..commitPending(CommitMode.atLoopEnd);
      schedule.add(ScheduledCommands(mid, c.commands));
    }
    final frames = (starts.last * sr).round() + (tailSeconds * sr).round();
    return OfflineRenderJob(
      commands: r.commands,
      frames: frames,
      samples: _samplesForSong(song),
      sampleRate: sr,
      schedule: schedule,
      rom: _romFor(),
    );
  }

  List<OfflineSample> _samplesForSong(Song song) {
    final seen = <int>{};
    final out = <OfflineSample>[];
    for (final pos in song.positions) {
      for (final smp in _samplesFor(session.patternAt(pos.pattern))) {
        if (seen.add(smp.slot)) out.add(smp);
      }
    }
    return out;
  }

  /// Renders song [songIndex] (interleaved stereo). Engines without
  /// scheduled rendering (web) render each position separately and
  /// overlap-add them (tails carry over; voices held across a boundary are
  /// cut).
  Future<Float32List> renderSong(
    int songIndex, {
    double tailSeconds = 2,
    void Function(double)? onProgress,
  }) async {
    final engine = session.engine;
    if (engine.supportsScheduledRender) {
      return engine.renderOffline(
        buildSongJob(songIndex, tailSeconds: tailSeconds),
        onProgress: onProgress,
      );
    }
    final song = session.project.songs[songIndex];
    if (song.isEmpty) throw StateError('song ${songIndex + 1} is empty');
    final sr = sampleRate;
    final arr = SongArranger(session.patternAt);
    final locked = session.lockedBpm;
    final starts = arr.startTimes(song, lockedBpm: locked);
    final tail = (tailSeconds * sr).round();
    final out = Float32List(((starts.last * sr).round() + tail) * 2);
    for (var k = 0; k < song.length; k++) {
      final r = CommandRecorder();
      _pushSettings(r);
      arr.pushPosition(
        r,
        song,
        k,
        overrides: arr.overrides(song, k, lockedBpm: locked),
        transpose: session.transpose.value,
      );
      r.play();
      final len = ((starts[k + 1] - starts[k]) * sr).round();
      final audio = await engine.renderOffline(
        OfflineRenderJob(
          commands: r.commands,
          frames: len + tail,
          samples: _samplesFor(arr.patternOf(song, k)),
          sampleRate: sr,
          rom: _romFor(),
        ),
        onProgress: (v) => onProgress?.call((k + v) / song.length),
      );
      final offset = (starts[k] * sr).round() * 2;
      final n = (out.length - offset) < audio.length ? out.length - offset : audio.length;
      for (var i = 0; i < n; i++) {
        out[offset + i] += audio[i];
      }
    }
    onProgress?.call(1);
    return out;
  }

  /// Exports song [songIndex] as WAV and saves/downloads it. Returns the
  /// path / file name, or null on error (see [status]).
  Future<String?> exportSongAudio(
    int songIndex, {
    double tailSeconds = 2,
    WavEncoding encoding = WavEncoding.pcm16,
  }) async {
    if (status.value.busy) return null;
    _cancelled = false;
    try {
      status.value = const ExportStatus(ExportPhase.rendering);
      final audio = await renderSong(
        songIndex,
        tailSeconds: tailSeconds,
        onProgress: (v) {
          if (!_cancelled) {
            status.value = ExportStatus(ExportPhase.rendering, progress: v);
          }
        },
      );
      if (_checkCancelled()) return null;
      final song = session.project.songs[songIndex];
      final name = '${_safe(song.name)}_${Project.songLabel(songIndex)}.wav';
      return await _saveWav(name, audio, encoding);
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: '$e');
      return null;
    }
  }

  List<OfflineSample> _samplesFor(GroovePattern p) {
    final slots = <int>{
      for (final part in p.parts)
        if (part.sampleSlot >= 0 &&
            session.tables.oscCategoryOf(part.oscType) == OscCategory.sample)
          part.sampleSlot,
    };
    return <OfflineSample>[
      for (final slot in slots)
        if (session.project.sample(slot) case final m?)
          if (session.audioCache[m.audioKey] case final audio?)
            OfflineSample(slot: slot, buffer: audio, points: m.points),
    ];
  }

  /// Renders pattern [index] (interleaved stereo).
  Future<Float32List> renderPattern(
    int index, {
    int loops = 1,
    double tailSeconds = 0,
    void Function(double)? onProgress,
  }) => session.engine.renderOffline(
    buildPatternJob(index, loops: loops, tailSeconds: tailSeconds),
    onProgress: onProgress,
  );

  bool _cancelled = false;

  /// Cancels a running audio export: the render result is discarded and
  /// nothing is saved ([status] returns to idle).
  void cancel() {
    if (status.value.phase == ExportPhase.rendering) _cancelled = true;
  }

  bool _checkCancelled() {
    if (!_cancelled) return false;
    _cancelled = false;
    status.value = const ExportStatus(ExportPhase.idle);
    session.message.value = 'Export cancelled';
    return true;
  }

  /// Exports pattern [index] × [loops] as WAV and saves/downloads it.
  /// Returns the path / file name, or null on error (see [status]).
  Future<String?> exportPatternAudio(
    int index, {
    int loops = 2,
    double tailSeconds = 2,
    WavEncoding encoding = WavEncoding.pcm16,
  }) async {
    if (status.value.busy) return null;
    _cancelled = false;
    try {
      status.value = const ExportStatus(ExportPhase.rendering);
      final audio = await renderPattern(
        index,
        loops: loops,
        tailSeconds: tailSeconds,
        onProgress: (v) {
          if (!_cancelled) {
            status.value = ExportStatus(ExportPhase.rendering, progress: v);
          }
        },
      );
      if (_checkCancelled()) return null;
      final name = '${_safe(session.patternAt(index).name)}.wav';
      return await _saveWav(name, audio, encoding);
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: '$e');
      return null;
    }
  }

  /// Exports the patterns of pattern-set [group], pads [fromPad]..[toPad]
  /// (empty pads skipped), each [loopsEach] loops, as one WAV. Segments are
  /// rendered separately and overlap-added so effect tails carry over.
  Future<String?> exportPatternSetAudio(
    int group, {
    int fromPad = 0,
    int toPad = 15,
    int loopsEach = 1,
    double tailSeconds = 2,
    WavEncoding encoding = WavEncoding.pcm16,
  }) async {
    if (status.value.busy) return null;
    final indices = <int>[
      for (var pad = fromPad; pad <= toPad && pad < 16; pad++)
        if (session.project.patternSets[group][pad] case final i?) i,
    ];
    if (indices.isEmpty) {
      status.value = const ExportStatus(
        ExportPhase.error,
        message: 'The pattern set range is empty',
      );
      return null;
    }
    _cancelled = false;
    try {
      status.value = const ExportStatus(ExportPhase.rendering);
      final sr = sampleRate;
      final tail = (tailSeconds * sr).round();
      final segments = <Float32List>[];
      final lengths = <int>[];
      for (var n = 0; n < indices.length; n++) {
        final job = buildPatternJob(
          indices[n],
          loops: loopsEach,
          tailSeconds: tailSeconds,
          rate: sr,
        );
        final audio = await session.engine.renderOffline(
          job,
          onProgress: (v) {
            if (!_cancelled) {
              status.value = ExportStatus(
                ExportPhase.rendering,
                progress: (n + v) / indices.length,
              );
            }
          },
        );
        if (_checkCancelled()) return null;
        segments.add(audio);
        lengths.add(job.frames - tail);
      }
      final total = lengths.fold<int>(0, (a, b) => a + b) + tail;
      final out = Float32List(total * 2);
      var offset = 0;
      for (var n = 0; n < segments.length; n++) {
        final seg = segments[n];
        final limit = (out.length - offset * 2) < seg.length
            ? out.length - offset * 2
            : seg.length;
        for (var i = 0; i < limit; i++) {
          out[offset * 2 + i] += seg[i];
        }
        offset += lengths[n];
      }
      final name =
          'pattern_set_${String.fromCharCode(65 + group)}_${fromPad + 1}-${toPad + 1}.wav';
      return await _saveWav(name, out, encoding);
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: '$e');
      return null;
    }
  }

  Future<String> _saveWav(
    String name,
    Float32List interleaved,
    WavEncoding encoding,
  ) async {
    status.value = const ExportStatus(ExportPhase.saving, progress: 1);
    final bytes = WavCodec.encodeInterleaved(
      interleaved,
      channels: 2,
      sampleRate: sampleRate,
      encoding: encoding,
    );
    final path = await session.platform.files.saveFile(
      name,
      bytes,
      mime: 'audio/wav',
    );
    status.value = ExportStatus(ExportPhase.done, progress: 1, path: path);
    return path;
  }

  static String _safe(String name) {
    final s = name.trim().replaceAll(RegExp(r'[^A-Za-z0-9 _\-]'), '_');
    return s.isEmpty ? 'pulsebox' : s;
  }

  // ---- MIDI files (.mid, v3.1) ----

  bool _isDrum(Part p) =>
      p.kind == PartKind.drum || (p.kind == PartKind.generic && session.tables.isDrumOsc(p.oscType));

  /// Standard MIDI file of pattern [index] (see [MidiFileWriter.pattern]).
  Uint8List encodePatternMidi(int index, {int? loops}) => MidiFileWriter.pattern(
    session.patternAt(index),
    session.settings.midi,
    loops: loops,
    isDrum: _isDrum,
  );

  /// Standard MIDI file of song [index] (see [MidiFileWriter.song]).
  Uint8List encodeSongMidi(int index) => MidiFileWriter.song(
    session.project.songs[index],
    session.patternAt,
    session.settings.midi,
    lockedBpm: session.lockedBpm,
    isDrum: _isDrum,
  );

  Future<String?> _saveMidi(String name, Uint8List bytes) async {
    try {
      final path = await session.platform.files.saveFile('${_safe(name)}.mid', bytes, mime: 'audio/midi');
      status.value = ExportStatus(ExportPhase.done, path: path);
      return path;
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: '$e');
      return null;
    }
  }

  /// Saves/downloads pattern [index] as `<name>.mid`.
  Future<String?> exportPatternMidi(int index, {int? loops}) =>
      _saveMidi(session.patternAt(index).name, encodePatternMidi(index, loops: loops));

  /// Saves/downloads song [index] as `<name>.mid`.
  Future<String?> exportSongMidi(int index) =>
      _saveMidi(session.project.songs[index].name, encodeSongMidi(index));

  // ---- patterns (.pulse) ----

  /// `.pulse` bytes of pattern [index].
  Uint8List encodePattern(int index) => Uint8List.fromList(
    utf8.encode(
      const JsonEncoder.withIndent(' ').convert(
        Project.patternFileJson(session.patternAt(index)),
      ),
    ),
  );

  /// Saves/downloads pattern [index] as `<name>.pulse`.
  Future<String?> exportPattern(int index) async {
    try {
      final path = await session.platform.files.saveFile(
        '${_safe(session.patternAt(index).name)}.pulse',
        encodePattern(index),
        mime: 'application/json',
      );
      status.value = ExportStatus(ExportPhase.done, path: path);
      return path;
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: '$e');
      return null;
    }
  }

  /// Imports a `.pulse` pattern (or the current pattern of a project file)
  /// into slot [into] (default: current) as one undo step and selects it.
  GroovePattern? importPatternBytes(Uint8List bytes, {int? into}) {
    if (session.settings.writeProtect) {
      status.value = const ExportStatus(
        ExportPhase.error,
        message: 'Import failed: memory protect is on',
      );
      return null;
    }
    try {
      final json = decodeJsonObject(utf8.decode(bytes));
      final p = Project.patternFromFileJson(json);
      session.replacePattern(
        into ?? session.currentPatternIndex,
        p,
        select: true,
        undoLabel: 'Import pattern',
      );
      status.value = ExportStatus(ExportPhase.done, message: 'Imported ${p.name}');
      return p;
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: 'Import failed: $e');
      return null;
    }
  }

  /// Web: file chooser; returns null when cancelled / unsupported.
  Future<GroovePattern?> pickAndImportPattern({int? into}) async {
    final f = await session.platform.files.pickFile(
      extensions: const <String>['pulse', 'json'],
    );
    return f == null ? null : importPatternBytes(f.bytes, into: into);
  }

  /// Native: import a file listed by `platform.files.listFiles`.
  Future<GroovePattern?> importStoredPattern(String name, {int? into}) async {
    final f = await session.platform.files.readFile(name);
    return f == null ? null : importPatternBytes(f.bytes, into: into);
  }

  // ---- project ----

  Uint8List encodeProject() => Uint8List.fromList(
    utf8.encode(jsonEncode(session.project.toJson())),
  );

  /// Saves/downloads the whole project as `pulsebox_project.pulse`.
  Future<String?> exportProject({String name = 'pulsebox_project'}) async {
    try {
      final path = await session.platform.files.saveFile(
        '${_safe(name)}.pulse',
        encodeProject(),
        mime: 'application/json',
      );
      status.value = ExportStatus(ExportPhase.done, path: path);
      return path;
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: '$e');
      return null;
    }
  }

  /// Replaces the whole project (clears undo). Sample audio referenced by
  /// the file is loaded if present in the sample store.
  Future<bool> importProjectBytes(Uint8List bytes) async {
    if (session.settings.writeProtect) {
      status.value = const ExportStatus(
        ExportPhase.error,
        message: 'Import failed: memory protect is on',
      );
      return false;
    }
    try {
      final json = decodeJsonObject(utf8.decode(bytes));
      if (json['type'] == 'pattern') {
        throw const FormatException('this is a pattern file, not a project');
      }
      final p = Project.fromJson(json);
      if (session.isPlaying) session.stop();
      session.replaceProject(p);
      session.loadedSampleSlots.clear();
      session.syncLoadedSamples();
      await session.loadSamples();
      status.value = const ExportStatus(ExportPhase.done, message: 'Project imported');
      return true;
    } on Object catch (e) {
      status.value = ExportStatus(ExportPhase.error, message: 'Import failed: $e');
      return false;
    }
  }

  Future<bool> pickAndImportProject() async {
    final f = await session.platform.files.pickFile(
      extensions: const <String>['pulse', 'json'],
    );
    return f == null ? false : importProjectBytes(f.bytes);
  }

  Future<bool> importStoredProject(String name) async {
    final f = await session.platform.files.readFile(name);
    return f == null ? false : importProjectBytes(f.bytes);
  }

  void resetStatus() => status.value = ExportStatus.idle;

  @override
  void dispose() {
    status.dispose();
    super.dispose();
  }
}
