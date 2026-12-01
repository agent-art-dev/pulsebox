import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/audio/wav_codec.dart';
import '../../data/models/models.dart';
import 'part_editor_controller.dart';
import 'session_controller.dart';

/// Sampler: audio input, sampling / resampling, the sample library
/// (128 slots), sample edit (start/end/loop/root), slicing, assignment to
/// parts and WAV import/export.
///
/// Sample *metadata* is part of the project; the audio is kept in the
/// session's sample store (native: files; web: memory only – see
/// `SampleStore`). [isLoaded] tells whether a slot's audio is available.
class SamplerController extends SessionController {
  SamplerController(super.session, this.partEditor);

  final PartEditorController partEditor;

  int _captureMaxFrames = 0;
  int _nextKey = DateTime.now().millisecondsSinceEpoch;

  /// Sampling in progress.
  final ValueNotifier<bool> sampling = ValueNotifier<bool>(false);

  /// Capture progress 0..1 (frames / max frames) while sampling.
  final ValueNotifier<double> captureProgress = ValueNotifier<double>(0);

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.samples,
    session.slices.loadedSamples,
  ];

  @override
  Object? selectKey() => (session.project.samples, session.loadedSampleSlots.length);

  List<SampleMeta> get samples => session.project.samples;
  SampleMeta? sample(int slot) => session.project.sample(slot);
  bool isLoaded(int slot) => session.loadedSampleSlots.contains(slot);

  /// Whether sample audio survives an app restart on this platform.
  bool get persistentStorage => session.sampleStore.persistent;

  /// Audio of [slot] (whole recording, not only the region), if loaded.
  SampleBuffer? audioOf(int slot) {
    final m = sample(slot);
    return m == null ? null : session.audioCache[m.audioKey];
  }

  /// Min/max peaks of [slot]'s audio in [buckets] columns (waveform view):
  /// `[min0, max0, min1, max1, ...]`.
  Float32List waveform(int slot, int buckets) {
    final audio = audioOf(slot);
    final out = Float32List(buckets * 2);
    if (audio == null || audio.frames == 0 || buckets <= 0) return out;
    final per = audio.frames / buckets;
    for (var b = 0; b < buckets; b++) {
      final from = (b * per).floor();
      final to = ((b + 1) * per).ceil().clamp(from + 1, audio.frames).toInt();
      var mn = 0.0;
      var mx = 0.0;
      for (var f = from; f < to; f++) {
        for (var c = 0; c < audio.channels; c++) {
          final v = audio.data[f * audio.channels + c];
          if (v < mn) mn = v;
          if (v > mx) mx = v;
        }
      }
      out[2 * b] = mn;
      out[2 * b + 1] = mx;
    }
    return out;
  }

  // ---- input ----

  bool get inputEnabled => session.engine.inputEnabled;
  ValueListenable<double> get inputLevel => session.readouts.inputLevel;

  /// Opens the audio input (browser permission prompt on the web). Returns
  /// false (and sets `session.message`) when denied.
  Future<bool> enableInput() async {
    try {
      await session.engine.enableInput();
      notifyListeners();
      return true;
    } on Object catch (e) {
      session.message.value = 'Audio input unavailable: $e';
      return false;
    }
  }

  // ---- capture ----

  /// Starts sampling from the input ([CaptureSource.input]; enables it
  /// first) or resampling the master output ([CaptureSource.resample]).
  Future<bool> startSampling({
    CaptureSource source = CaptureSource.input,
    int channels = 2,
    double maxSeconds = 30,
  }) async {
    if (sampling.value) return false;
    if (source == CaptureSource.input && !inputEnabled) {
      if (!await enableInput()) return false;
    }
    final rate = session.engine.sampleRate > 0 ? session.engine.sampleRate : 48000;
    _captureMaxFrames = (maxSeconds * rate).round();
    try {
      session.engine.startCapture(
        source,
        channels: channels,
        maxFrames: _captureMaxFrames,
      );
    } on Object catch (e) {
      session.message.value = 'Sampling failed: $e';
      return false;
    }
    sampling.value = true;
    captureProgress.value = 0;
    session.readouts.captureFrames.addListener(_onCaptureFrames);
    return true;
  }

  // ---- master recording ("record performance") ----
  // Legacy API (kept for compatibility): the UI records audio with
  // `RecordingsController` (⏺, pause, auto-save into the Recordings library).

  bool _masterCapture = false;

  /// True while [startMasterRecording] captures the master output.
  final ValueNotifier<bool> masterRecording = ValueNotifier<bool>(false);

  /// The last finished master recording (not in the sample library until
  /// [keepMasterTakeAsSample]); null when none.
  final ValueNotifier<SampleBuffer?> masterTake = ValueNotifier<SampleBuffer?>(
    null,
  );

  /// Starts a real-time stereo capture of the master output (up to
  /// [maxSeconds]). Progress: [captureProgress] / `readouts.captureFrames`.
  Future<bool> startMasterRecording({double maxSeconds = 600}) async {
    if (sampling.value) return false;
    _masterCapture = true;
    final ok = await startSampling(
      source: CaptureSource.resample,
      channels: 2,
      maxSeconds: maxSeconds,
    );
    _masterCapture = ok;
    masterRecording.value = ok;
    return ok;
  }

  /// Stops the master capture and stores the result in [masterTake].
  Future<SampleBuffer?> stopMasterRecording() async {
    if (!_masterCapture || !sampling.value) return masterTake.value;
    _masterCapture = false;
    masterRecording.value = false;
    sampling.value = false;
    session.readouts.captureFrames.removeListener(_onCaptureFrames);
    captureProgress.value = 0;
    try {
      final audio = await session.engine.stopCapture();
      if (audio == null || audio.frames == 0) {
        session.message.value = 'Nothing was recorded';
        return null;
      }
      masterTake.value = audio;
      return audio;
    } on Object catch (e) {
      session.message.value = 'Recording failed: $e';
      return null;
    }
  }

  /// Seconds captured so far (any capture).
  double get capturedSeconds {
    final rate = session.engine.sampleRate > 0 ? session.engine.sampleRate : 48000;
    return session.readouts.captureFrames.value / rate;
  }

  /// Saves [masterTake] as a WAV file (web: download; native: documents
  /// folder). Returns the path / file name.
  Future<String?> saveMasterTakeWav({
    String name = 'pulsebox_recording',
    WavEncoding encoding = WavEncoding.pcm16,
  }) async {
    final audio = masterTake.value;
    if (audio == null) return null;
    final bytes = WavCodec.encode(audio, encoding: encoding);
    return session.platform.files.saveFile(
      name.toLowerCase().endsWith('.wav') ? name : '$name.wav',
      bytes,
      mime: 'audio/wav',
    );
  }

  /// Adds [masterTake] to the sample library.
  Future<SampleMeta?> keepMasterTakeAsSample({String? name}) async {
    final audio = masterTake.value;
    if (audio == null) return null;
    return addSample(audio, name: name ?? 'TAKE');
  }

  void _onCaptureFrames() {
    if (_captureMaxFrames <= 0) return;
    captureProgress.value =
        (session.readouts.captureFrames.value / _captureMaxFrames)
            .clamp(0.0, 1.0)
            .toDouble();
    if (session.readouts.captureState.value == CaptureState.done &&
        sampling.value) {
      // Reached max length: finish automatically.
      unawaited(_masterCapture ? stopMasterRecording() : stopSampling());
    }
  }

  /// Stops sampling and stores the result in the first free slot (or
  /// [slot]). Returns the new sample or null.
  Future<SampleMeta?> stopSampling({int? slot, String? name}) async {
    if (!sampling.value) return null;
    if (_masterCapture) {
      await stopMasterRecording();
      return null;
    }
    sampling.value = false;
    session.readouts.captureFrames.removeListener(_onCaptureFrames);
    SampleBuffer? audio;
    try {
      audio = await session.engine.stopCapture();
    } on Object catch (e) {
      session.message.value = 'Sampling failed: $e';
      return null;
    }
    captureProgress.value = 0;
    if (audio == null || audio.frames == 0) {
      session.message.value = 'Nothing was recorded';
      return null;
    }
    return addSample(audio, slot: slot, name: name);
  }

  // ---- library ----

  String _newKey() => 'smp_${_nextKey++}';

  String _defaultName(int slot) =>
      'SMP ${(slot + 1).toString().padLeft(3, '0')}';

  /// Adds [audio] as a new sample (first free slot unless [slot]).
  Future<SampleMeta?> addSample(
    SampleBuffer audio, {
    int? slot,
    String? name,
  }) async {
    final s = slot ?? session.project.freeSampleSlot;
    if (s == null) {
      session.message.value = 'All ${PeConst.maxSamples} sample slots are used';
      return null;
    }
    final key = _newKey();
    session.audioCache[key] = audio;
    try {
      await session.sampleStore.put(key, audio);
    } on Object catch (e) {
      session.message.value = 'Could not store sample: $e';
    }
    final meta = SampleMeta(
      slot: s,
      name: name ?? _defaultName(s),
      audioKey: key,
      frames: audio.frames,
      channels: audio.channels,
      sampleRate: audio.sampleRate,
      points: SamplePoints.whole(audio.frames),
    );
    session.updateProject((p) => p.withSample(meta));
    await session.loadSampleIntoEngine(meta);
    notifyListeners();
    return meta;
  }

  /// Edits start/end/loop/root of [slot] (clamped to the audio).
  void setPoints(int slot, SamplePoints points) {
    final m = sample(slot);
    if (m == null) return;
    final next = m.copyWith(points: points);
    session.updateProject((p) => p.withSample(next));
    if (isLoaded(slot)) {
      session.commands.setSamplePoints(slot, next.points);
    }
  }

  void rename(int slot, String name) {
    final m = sample(slot);
    if (m == null) return;
    session.updateProject((p) => p.withSample(m.copyWith(name: name.trim())));
  }

  /// Deletes [slot] (audio is deleted when no other slot uses it).
  Future<void> delete(int slot) async {
    final m = sample(slot);
    if (m == null) return;
    session.updateProject((p) => p.withoutSample(slot));
    session.commands.freeSample(slot);
    session.loadedSampleSlots.remove(slot);
    session.syncLoadedSamples();
    final stillUsed = session.project.samples.any((s) => s.audioKey == m.audioKey);
    if (!stillUsed) {
      session.audioCache.remove(m.audioKey);
      await session.sampleStore.delete(m.audioKey);
    }
    notifyListeners();
  }

  /// Assigns [slot] to [part] (default: selected part) and switches its
  /// oscillator to the sample model.
  void assignToPart(int slot, {int? part}) =>
      partEditor.assignSample(slot, part: part);

  /// Slices the region of [slot] into [count] equal parts, stored in new
  /// slots (sharing the audio). When [assignFromPart] is given, the slices
  /// are assigned to consecutive parts starting there (max part 16).
  /// Returns the new metas.
  Future<List<SampleMeta>> slice(
    int slot,
    int count, {
    int? assignFromPart,
  }) async {
    final m = sample(slot);
    if (m == null || count < 2) return const <SampleMeta>[];
    final start = m.points.start;
    final len = m.points.end - start;
    if (len < count) return const <SampleMeta>[];
    final result = <SampleMeta>[];
    var project = session.project;
    for (var i = 0; i < count; i++) {
      final free = project.freeSampleSlot;
      if (free == null) break;
      final meta = SampleMeta(
        slot: free,
        name: '${m.name.length > 8 ? m.name.substring(0, 8) : m.name}-${i + 1}',
        audioKey: m.audioKey,
        frames: m.frames,
        channels: m.channels,
        sampleRate: m.sampleRate,
        points: SamplePoints(
          start: start + len * i ~/ count,
          end: start + len * (i + 1) ~/ count,
          rootNote: m.points.rootNote,
        ),
      );
      project = project.withSample(meta);
      result.add(meta);
    }
    session.updateProject((_) => project);
    for (final meta in result) {
      await session.loadSampleIntoEngine(meta);
    }
    if (assignFromPart != null) {
      for (var i = 0; i < result.length; i++) {
        final part = assignFromPart + i;
        if (part >= PeConst.numParts) break;
        assignToPart(result[i].slot, part: part);
      }
    }
    notifyListeners();
    return result;
  }

  // ---- WAV ----

  /// Decodes WAV [bytes] and adds them as a sample. Throws
  /// [WavFormatException] for unsupported files.
  Future<SampleMeta?> importWavBytes(String fileName, Uint8List bytes, {int? slot}) {
    final audio = WavCodec.decode(bytes);
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    return addSample(
      audio,
      slot: slot,
      name: base.length > 16 ? base.substring(0, 16) : base,
    );
  }

  /// Lets the user pick a WAV file (web) and imports it. On native, use
  /// `platform.files.listFiles(extensions: ['wav'])` + [importStoredWav].
  Future<SampleMeta?> pickAndImportWav({int? slot}) async {
    final f = await session.platform.files.pickFile(
      extensions: const <String>['wav'],
    );
    if (f == null) return null;
    try {
      return await importWavBytes(f.name, f.bytes, slot: slot);
    } on Object catch (e) {
      session.message.value = 'Import failed: $e';
      return null;
    }
  }

  /// Imports a WAV from the app's file folder (native).
  Future<SampleMeta?> importStoredWav(String name, {int? slot}) async {
    final f = await session.platform.files.readFile(name);
    if (f == null) return null;
    try {
      return await importWavBytes(f.name, f.bytes, slot: slot);
    } on Object catch (e) {
      session.message.value = 'Import failed: $e';
      return null;
    }
  }

  /// Encodes the region of [slot] as WAV.
  Uint8List? encodeWav(int slot, {WavEncoding encoding = WavEncoding.pcm16}) {
    final m = sample(slot);
    final audio = audioOf(slot);
    if (m == null || audio == null) return null;
    return WavCodec.encode(
      audio.slice(m.points.start, m.points.end),
      encoding: encoding,
    );
  }

  /// Saves/downloads the region of [slot] as `<name>.wav`. Returns the path
  /// or file name.
  Future<String?> exportWav(int slot, {WavEncoding encoding = WavEncoding.pcm16}) async {
    final bytes = encodeWav(slot, encoding: encoding);
    final m = sample(slot);
    if (bytes == null || m == null) return null;
    return session.platform.files.saveFile(
      '${m.name}.wav',
      bytes,
      mime: 'audio/wav',
    );
  }

  @override
  void dispose() {
    session.readouts.captureFrames.removeListener(_onCaptureFrames);
    sampling.dispose();
    captureProgress.dispose();
    masterRecording.dispose();
    masterTake.dispose();
    super.dispose();
  }
}
