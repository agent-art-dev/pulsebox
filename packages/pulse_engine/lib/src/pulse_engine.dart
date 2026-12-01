import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'audio_backend.dart';
import 'audio_engine.dart';
import 'bindings.dart' as b;
import 'bindings.dart'
    show
        BpmScanState,
        CaptureSource,
        CaptureState,
        EditTarget,
        EditUnit,
        FxParam,
        GlobalParam,
        PartParam,
        PeConst,
        PeEngine,
        PeOutEvent,
        PeResult,
        PeTable,
        TransportState;
import 'engine_tables.dart';
import 'wire.dart';

/// Native implementation of [AudioEngine] backed by the C++ engine (FFI).
///
/// ```dart
/// final engine = PulseEngine();   // headless
/// await engine.start();           // opens the default output device
/// ...
/// engine.dispose();
/// ```
///
/// A `PulseEngine` that is never started is a headless engine for offline
/// rendering ([renderSync], used by [renderOffline]).
final class PulseEngine
    with EngineCommandEncoder
    implements AudioEngine, EngineWire, Finalizable {
  PulseEngine._(this._handle, this.sampleRate);

  /// Creates a headless engine. Call [start] to open the output device.
  ///
  /// Throws [PulseEngineException] if the native library has an incompatible
  /// ABI version or allocation fails. If the native library cannot be loaded
  /// at all, the Dart VM throws an [ArgumentError] on the first call.
  factory PulseEngine({int sampleRate = 48000}) {
    final abi = b.pe_abi_version();
    if (abi != PeConst.abiVersion) {
      throw PulseEngineException(
        'pe_abi_version',
        abi,
        'native ABI v$abi, Dart bindings expect v${PeConst.abiVersion}',
      );
    }
    final handle = b.pe_create(sampleRate);
    if (handle == nullptr) {
      throw PulseEngineException(
        'pe_create',
        PeResult.noMemory.value,
        'returned NULL',
      );
    }
    final engine = PulseEngine._(handle, sampleRate);
    _finalizer.attach(engine, handle.cast(), detach: engine);
    return engine;
  }

  /// Destroys the native engine if the Dart object is garbage collected or
  /// the isolate shuts down (e.g. hot restart) without [dispose].
  static final NativeFinalizer _finalizer = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<PeEngine>)>>(
      b.pe_destroy,
    ).cast(),
  );

  /// Reads the static engine tables (no engine instance needed).
  static EngineTables readTables() {
    final map = <PeTable, List<TableEntry>>{};
    for (final t in PeTable.values) {
      final n = b.pe_table_count(t.value);
      map[t] = <TableEntry>[
        for (var i = 0; i < n; i++)
          TableEntry(
            i,
            _string(b.pe_table_name(t.value, i)),
            b.pe_table_category(t.value, i),
          ),
      ];
    }
    final osc = <OscInfo>[
      for (var i = 0; i < (map[PeTable.osc]?.length ?? 0); i++)
        OscInfo(
          waves: <String>[
            for (var w = 0; w < b.pe_osc_wave_count(i); w++)
              _string(b.pe_osc_wave_name(i, w)),
          ],
          edit1: EditParamInfo(
            _string(b.pe_osc_edit_name(i, 1)),
            EditUnit.fromValue(b.pe_osc_edit_unit(i, 1)),
          ),
          edit2: EditParamInfo(
            _string(b.pe_osc_edit_name(i, 2)),
            EditUnit.fromValue(b.pe_osc_edit_unit(i, 2)),
          ),
        ),
    ];
    final fx = <FxInfo>[
      for (var i = 0; i < (map[PeTable.mfx]?.length ?? 0); i++)
        FxInfo(
          p1: EditParamInfo(
            _string(b.pe_fx_param_name(i, 1)),
            EditUnit.fromValue(b.pe_fx_param_unit(i, 1)),
          ),
          p2: EditParamInfo(
            _string(b.pe_fx_param_name(i, 2)),
            EditUnit.fromValue(b.pe_fx_param_unit(i, 2)),
          ),
        ),
    ];
    final chords = <String>[
      for (var i = 0; i < 16; i++) _string(b.pe_chord_name(i)),
    ];
    return EngineTables(map, oscInfo: osc, fxInfo: fx, chordNames: chords);
  }

  static String _string(Pointer<Utf8> p) =>
      p == nullptr ? '' : p.toDartString();

  Pointer<PeEngine> _handle;
  bool _audioRunning = false;
  bool _inputEnabled = false;
  int _captureChannels = 2;
  EngineTables? _tables;

  @override
  final int sampleRate;

  bool get isDisposed => _handle == nullptr;

  @override
  AudioBackend get backend => AudioBackend.native;

  @override
  bool get producesSound => _audioRunning;

  @override
  EngineTables get tables => _tables ??= readTables();

  Pointer<PeEngine> get _h {
    if (_handle == nullptr) {
      throw StateError('PulseEngine used after dispose()');
    }
    return _handle;
  }

  static void _check(String op, int code) {
    if (code != PeResult.ok.value) throw PulseEngineException(op, code);
  }

  // ---- Device --------------------------------------------------------------

  @override
  Future<void> start() async {
    if (_audioRunning) return;
    _check('pe_start_audio', b.pe_start_audio(_h, _inputEnabled ? 1 : 0));
    _audioRunning = true;
  }

  /// Stops the output device (the engine keeps its state).
  void stopAudio() {
    if (!_audioRunning) return;
    _check('pe_stop_audio', b.pe_stop_audio(_h));
    _audioRunning = false;
  }

  @override
  bool get inputEnabled => _inputEnabled;

  /// Reopens the device in duplex mode. On failure the output is restarted
  /// without input and the error is rethrown.
  @override
  Future<void> enableInput() async {
    if (_inputEnabled) return;
    final wasRunning = _audioRunning;
    if (wasRunning) stopAudio();
    final code = b.pe_start_audio(_h, 1);
    if (code == PeResult.ok.value) {
      _inputEnabled = true;
      _audioRunning = true;
      return;
    }
    if (wasRunning) {
      if (b.pe_start_audio(_h, 0) == PeResult.ok.value) _audioRunning = true;
    }
    throw PulseEngineException('pe_start_audio', code, 'duplex device');
  }

  // ---- Commands ------------------------------------------------------------

  @override
  void send(EngineCommand c) {
    _bytes += 4 + 4 * c.args.length + (c.data?.length ?? 0);
    switch (c.name) {
      case 'pe_load_pattern_blob':
        _loadBlob(c);
        return;
      case 'pe_set_watch':
        _setWatch(c);
        return;
    }
    _check(c.name, _dispatch(_h, c));
  }

  // ---- Wire (W2 blobs, watch list) ------------------------------------------

  static bool? _wireProbe;

  /// Whether the native library exports the wire functions (v1).
  static bool get wireAvailable => _wireProbe ??= () {
    try {
      return b.pe_wire_version() >= 1 && b.pe_pattern_blob_version() == 1;
    } on Object {
      return false; // older native library: symbols missing
    }
  }();

  int _bytes = 0;
  Pointer<Uint8>? _blobBuf;
  int _blobCap = 0;
  Pointer<Int32>? _watchBuf;

  @override
  bool get supportsPatternBlobs => wireAvailable;

  @override
  String get transportName => 'ffi';

  @override
  int get bytesSent => _bytes;

  @override
  ReadoutBlock? get readout => null;

  void _loadBlob(EngineCommand c) {
    final data = c.data!;
    if (!wireAvailable) {
      // Fallback: the same commands one by one (reference decoder).
      final target = c.intArg(0);
      _check('pe_set_edit_target', b.pe_set_edit_target(_h, target));
      try {
        for (final d in decodePatternBlob(data)) {
          _check(d.name, _dispatch(_h, d));
        }
      } finally {
        b.pe_set_edit_target(_h, EditTarget.active.value);
      }
      return;
    }
    if (_blobCap < data.length) {
      final old = _blobBuf;
      if (old != null) malloc.free(old);
      _blobCap = data.length < 65536 ? 65536 : data.length;
      _blobBuf = malloc<Uint8>(_blobCap);
    }
    final buf = _blobBuf!;
    buf.asTypedList(data.length).setAll(0, data);
    _check(c.name, b.pe_load_pattern_blob(_h, buf, data.length, c.intArg(0)));
  }

  void _setWatch(EngineCommand c) {
    if (!wireAvailable) return;
    final n = c.intArg(0).clamp(0, WireConst.maxWatch).toInt();
    final buf = _watchBuf ??= malloc<Int32>(2 * WireConst.maxWatch);
    for (var i = 0; i < 2 * n; i++) {
      buf[i] = c.intArg(1 + i);
    }
    _check(c.name, b.pe_set_watch(_h, buf, n));
  }

  static int _dispatch(Pointer<PeEngine> h, EngineCommand c) {
    int i(int n) => c.intArg(n);
    double d(int n) => c.doubleArg(n);
    switch (c.name) {
      case 'pe_set_edit_target':
        return b.pe_set_edit_target(h, i(0));
      case 'pe_commit_pending':
        return b.pe_commit_pending(h, i(0));
      case 'pe_set_part_param':
        return b.pe_set_part_param(h, i(0), i(1), d(2));
      case 'pe_set_global_param':
        return b.pe_set_global_param(h, i(0), d(1));
      case 'pe_set_step':
        return b.pe_set_step(
          h,
          i(0),
          i(1),
          i(2),
          i(3),
          i(4),
          i(5),
          i(6),
          d(7),
          d(8),
        );
      case 'pe_set_motion':
        return b.pe_set_motion(h, i(0), i(1), i(2), d(3));
      case 'pe_clear_motion':
        return b.pe_clear_motion(h, i(0));
      case 'pe_set_mfx_motion':
        return b.pe_set_mfx_motion(h, i(0), i(1), d(2), d(3));
      case 'pe_clear_mfx_motion':
        return b.pe_clear_mfx_motion(h);
      case 'pe_clear_pattern':
        return b.pe_clear_pattern(h);
      case 'pe_play':
        return b.pe_play(h);
      case 'pe_stop':
        return b.pe_stop(h);
      case 'pe_note_on':
        return b.pe_note_on(h, i(0), i(1), d(2));
      case 'pe_note_off':
        return b.pe_note_off(h, i(0), i(1));
      case 'pe_all_notes_off':
        return b.pe_all_notes_off(h);
      case 'pe_set_step_jump':
        return b.pe_set_step_jump(h, i(0), i(1));
      case 'pe_set_step_jump128':
        return b.pe_set_step_jump128(h, i(0), i(1), i(2), i(3));
      case 'pe_set_fx_param':
        return b.pe_set_fx_param(h, i(0), i(1), d(2));
      case 'pe_set_fx_motion':
        return b.pe_set_fx_motion(h, i(0), i(1), i(2), d(3), d(4));
      case 'pe_clear_fx_motion':
        return b.pe_clear_fx_motion(h, i(0));
      case 'pe_add_timed_event':
        return b.pe_add_timed_event(h, i(0), i(1), i(2), i(3), d(4), d(5));
      case 'pe_clear_timed_events':
        return b.pe_clear_timed_events(h);
      case 'pe_pause':
        return b.pe_pause(h);
      case 'pe_resume':
        return b.pe_resume(h);
      case 'pe_roll_hold':
        return b.pe_roll_hold(h, i(0), i(1));
      case 'pe_ribbon':
        return b.pe_ribbon(h, i(0), i(1), d(2), d(3), i(4));
      case 'pe_pitch_bend':
        return b.pe_pitch_bend(h, i(0), d(1));
      case 'pe_bpm_scan_start':
        return b.pe_bpm_scan_start(h, d(0));
      case 'pe_bpm_scan_cancel':
        return b.pe_bpm_scan_cancel(h);
      case 'pe_sample_set_points':
        return b.pe_sample_set_points(h, i(0), i(1), i(2), i(3), i(4));
      case 'pe_sample_free':
        return b.pe_sample_free(h, i(0));
    }
    return PeResult.invalidArg.value;
  }

  // ---- Samples / capture ---------------------------------------------------

  @override
  Future<void> loadSample(
    int slot,
    SampleBuffer buffer,
    SamplePoints points,
  ) async {
    loadSampleSync(slot, buffer, points);
  }

  /// Synchronous [loadSample] (also used for offline engines).
  void loadSampleSync(int slot, SampleBuffer buffer, SamplePoints points) {
    if (buffer.frames <= 0) {
      throw PulseEngineException(
        'pe_sample_alloc',
        PeResult.invalidArg.value,
        'empty sample',
      );
    }
    final ptr = b.pe_sample_alloc(
      _h,
      slot,
      buffer.frames,
      buffer.channels,
      buffer.sampleRate,
    );
    if (ptr == nullptr) {
      throw PulseEngineException(
        'pe_sample_alloc',
        PeResult.noMemory.value,
        'slot $slot, ${buffer.frames} frames',
      );
    }
    final n = buffer.frames * buffer.channels;
    ptr.asTypedList(n).setRange(0, n, buffer.data);
    _check('pe_sample_commit', b.pe_sample_commit(_h, slot));
    send(EngineCommand.setSamplePoints(slot, points.clampTo(buffer.frames)));
  }

  @override
  void startCapture(
    CaptureSource source, {
    int channels = 2,
    required int maxFrames,
  }) {
    _captureChannels = channels == 1 ? 1 : 2;
    _check(
      'pe_capture_start',
      b.pe_capture_start(_h, source.value, _captureChannels, maxFrames),
    );
  }

  @override
  Future<SampleBuffer?> stopCapture() async {
    final h = _h;
    final stopCode = b.pe_capture_stop(h);
    if (stopCode != PeResult.ok.value && stopCode != PeResult.state.value) {
      throw PulseEngineException('pe_capture_stop', stopCode);
    }
    final frames = b.pe_get_capture_frames(h);
    if (frames <= 0) return null;
    final ch = _captureChannels;
    final buf = malloc<Float>(frames * ch);
    try {
      final got = b.pe_capture_read(h, buf, frames);
      if (got < 0) throw PulseEngineException('pe_capture_read', got);
      if (got == 0) return null;
      return SampleBuffer(
        data: Float32List.fromList(buf.asTypedList(got * ch)),
        channels: ch,
        sampleRate: sampleRate,
      );
    } finally {
      malloc.free(buf);
    }
  }

  @override
  void collectGarbage() => b.pe_collect_garbage(_h);

  // ---- Offline -------------------------------------------------------------

  /// Renders [frames] frames synchronously (interleaved stereo). Must not be
  /// called while the device is running. [input] (interleaved stereo,
  /// `frames * 2`) is optional.
  Float32List renderSync(int frames, {Float32List? input}) {
    if (frames <= 0) return Float32List(0);
    final out = calloc<Float>(frames * 2);
    Pointer<Float> inp = nullptr;
    try {
      if (input != null && input.length >= frames * 2) {
        inp = malloc<Float>(frames * 2);
        inp.asTypedList(frames * 2).setRange(0, frames * 2, input);
      }
      _check('pe_render', b.pe_render(_h, inp, out, frames));
      return Float32List.fromList(out.asTypedList(frames * 2));
    } finally {
      calloc.free(out);
      if (inp != nullptr) malloc.free(inp);
    }
  }

  /// Renders [job] on a new headless engine in chunks of [chunkFrames],
  /// yielding to the event loop between chunks so the UI stays responsive.
  /// [OfflineRenderJob.schedule] entries are applied exactly at their frame
  /// (chunks are split there); [OfflineRenderJob.channels] 4 uses
  /// `pe_render_multi`.
  @override
  Future<Float32List> renderOffline(
    OfflineRenderJob job, {
    void Function(double progress)? onProgress,
    int chunkFrames = 4096,
  }) async {
    final offline = PulseEngine(sampleRate: job.sampleRate);
    final ch = job.channels == 4 ? 4 : 2;
    final out = Float32List(job.frames * ch);
    final buf = calloc<Float>(chunkFrames * 4);
    try {
      for (final s in job.samples) {
        offline.loadSampleSync(s.slot, s.buffer, s.points);
      }
      for (final r in job.rom) {
        b.pe_rom_generate(offline._h, r, 1);
      }
      void apply(List<EngineCommand> cmds) {
        for (final c in cmds) {
          var code = _dispatch(offline._h, c);
          if (code == PeResult.queueFull.value) {
            // Drain the queue with a 0-length render and retry once.
            b.pe_render(offline._h, nullptr, buf, 0);
            code = _dispatch(offline._h, c);
          }
          if (code != PeResult.ok.value) {
            throw PulseEngineException(c.name, code, 'offline render');
          }
        }
      }

      apply(job.commands);
      final schedule = List<ScheduledCommands>.of(job.schedule)
        ..sort((a, x) => a.frame.compareTo(x.frame));
      var next = 0;
      var done = 0;
      var chunkIndex = 0;
      while (done < job.frames) {
        while (next < schedule.length && schedule[next].frame <= done) {
          apply(schedule[next++].commands);
        }
        var n = (job.frames - done) < chunkFrames
            ? job.frames - done
            : chunkFrames;
        if (next < schedule.length && schedule[next].frame - done < n) {
          n = schedule[next].frame - done;
        }
        if (n <= 0) continue;
        _check(
          ch == 4 ? 'pe_render_multi' : 'pe_render',
          ch == 4
              ? b.pe_render_multi(offline._h, nullptr, buf, n)
              : b.pe_render(offline._h, nullptr, buf, n),
        );
        out.setRange(done * ch, (done + n) * ch, buf.asTypedList(n * ch));
        done += n;
        chunkIndex++;
        if (chunkIndex % 4 == 0) {
          onProgress?.call(done / job.frames);
          await Future<void>.delayed(Duration.zero);
        }
      }
      onProgress?.call(1);
      return out;
    } finally {
      calloc.free(buf);
      offline.dispose();
    }
  }

  @override
  bool get supportsScheduledRender => true;

  // ---- ROM ------------------------------------------------------------------

  /// Generates synchronously in chunks of 8 waves, yielding in between.
  @override
  Future<int> generateRom(int first, int count) async {
    var published = 0;
    for (var i = first; i < first + count; i += 8) {
      final n = (first + count - i) < 8 ? first + count - i : 8;
      final r = b.pe_rom_generate(_h, i, n);
      if (r < 0) throw PulseEngineException('pe_rom_generate', r);
      published += r;
      await Future<void>.delayed(Duration.zero);
    }
    return published;
  }

  @override
  bool romReady(int index) => b.pe_rom_state(_h, index) == 1;

  // ---- Readout -------------------------------------------------------------

  @override
  void poll() {}

  @override
  bool get isPlaying => b.pe_is_playing(_h) != 0;

  @override
  int get currentStep => b.pe_get_current_step(_h);

  @override
  int get loopCount => b.pe_get_loop_count(_h);

  @override
  bool get isCommitPending => b.pe_get_pending_state(_h) != 0;

  @override
  double partLevel(int part) =>
      (part < 0 || part >= PeConst.numParts) ? 0 : b.pe_get_part_level(_h, part);

  @override
  double get masterLevel => b.pe_get_master_level(_h);

  @override
  double get inputLevel => b.pe_get_input_level(_h);

  @override
  double liveParam(int part, PartParam param) {
    if (part < 0 || part >= PeConst.numPartSlots || !param.motion) {
      return double.nan;
    }
    return b.pe_get_live_param(_h, part, param.value);
  }

  @override
  TransportState get transportState =>
      TransportState.fromValue(b.pe_get_transport_state(_h));

  @override
  int get currentTick => b.pe_get_current_tick(_h);

  @override
  double liveFx(int slot, FxParam param) =>
      (slot < 0 || slot >= PeConst.fxSlotsMax)
      ? double.nan
      : b.pe_get_live_fx(_h, slot, param.value);

  static const int _eventBatch = 512;
  Pointer<PeOutEvent>? _eventBuf;

  @override
  List<OutEvent> pollEvents() {
    final h = _h;
    final buf = _eventBuf ??= malloc<PeOutEvent>(_eventBatch);
    final out = <OutEvent>[];
    while (true) {
      final n = b.pe_poll_events(h, buf, _eventBatch);
      for (var i = 0; i < n; i++) {
        final e = buf[i];
        out.add(
          OutEvent(
            frame: e.frame,
            tick: e.tick,
            typeValue: e.type,
            part: e.part,
            note: e.note,
            velocity: e.velocity,
            step: e.step,
            reserved: e.reserved,
          ),
        );
      }
      if (n < _eventBatch) break;
    }
    return out;
  }

  @override
  int get droppedEvents => b.pe_get_dropped_events(_h);

  @override
  BpmScanState get bpmScanState =>
      BpmScanState.fromValue(b.pe_get_bpm_scan_state(_h));

  @override
  double get bpmScanResult => b.pe_get_bpm_scan_result(_h);

  @override
  double get bpmScanConfidence => b.pe_get_bpm_scan_confidence(_h);

  @override
  double liveGlobal(GlobalParam param) => b.pe_get_live_global(_h, param.value);

  @override
  int get captureFrames => b.pe_get_capture_frames(_h);

  @override
  CaptureState get captureState =>
      CaptureState.fromValue(b.pe_get_capture_state(_h));

  @override
  int get framesRendered => b.pe_get_frames_rendered(_h);

  @override
  int get droppedCommands => b.pe_get_dropped_commands(_h);

  // ---- Lifecycle -----------------------------------------------------------

  @override
  void dispose() {
    if (_handle == nullptr) return;
    _finalizer.detach(this);
    b.pe_destroy(_handle); // also stops the device if running
    _handle = nullptr;
    final eb = _eventBuf;
    if (eb != null) malloc.free(eb);
    _eventBuf = null;
    final bb = _blobBuf;
    if (bb != null) malloc.free(bb);
    _blobBuf = null;
    _blobCap = 0;
    final wb = _watchBuf;
    if (wb != null) malloc.free(wb);
    _watchBuf = null;
    _audioRunning = false;
  }
}
