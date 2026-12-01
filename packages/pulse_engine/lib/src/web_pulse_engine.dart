// Web implementation of AudioEngine on top of the JS bridge `window.pulsebox`
// (app/web/pulse/pulse_bridge.js, contract: docs/WEB.md, "v2-Vertrag" +
// "v3-Vertrag").
//
// Only reachable through the `dart.library.js_interop` branch of
// engine_factory.dart. Uses dart:js_interop only (no package:web).

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'audio_backend.dart';
import 'audio_engine.dart';
import 'constants.dart';
import 'engine_tables.dart';
import 'recorder_tap.dart';
import 'wire.dart';

// ---------------------------------------------------------------------------
// JS bindings (docs/WEB.md)
// ---------------------------------------------------------------------------

/// `globalThis.pulsebox`, or null if pulse_bridge.js was not loaded.
@JS('pulsebox')
external PulseboxBridge? get pulseboxBridgeOrNull;

/// `window.pulsebox` (shared with platform_services_web.dart).
extension type PulseboxBridge._(JSObject _obj) implements JSObject {
  external JSPromise<JSAny?> init();
  external JSPromise<JSAny?> resume();
  external bool? get isRunning;
  external double? get sampleRate;

  /// Up to 10 numeric arguments. Omitted optional arguments are not passed
  /// to JS; the Dart side always calls with exactly the needed count.
  external void cmd(
    String name, [
    num? a0,
    num? a1,
    num? a2,
    num? a3,
    num? a4,
    num? a5,
    num? a6,
    num? a7,
    num? a8,
    num? a9,
  ]);

  external JsPulseState? get state;
  external JsPulseTables? get tables;
  external String? get lastError;

  external JSPromise<JSAny?> enableInput();

  external JSPromise<JSAny?> loadSample(
    int slot,
    JSFloat32Array data,
    int frames,
    int channels,
    int sampleRate,
    int start,
    int end,
    int loopStart,
    int rootNote,
  );

  external void captureStart(int source, int channels, int maxFrames);
  external JSPromise<JsCaptureResult?> captureStop();

  // Recorder tap / preview (UX v5, optional: older bridges lack them).
  @JS('recStart')
  external JSAny? get recStartRef;
  external bool recStart(int source, int channels);
  external void recPause(bool paused);
  external JSPromise<JsCaptureResult?> recStop();
  @JS('previewPlay')
  external JSAny? get previewPlayRef;
  external JSPromise<JSAny?> previewPlay(
    JSFloat32Array data,
    int channels,
    int sampleRate,
    double offset,
  );
  external void previewStop();
  external double previewPosition();

  external JSPromise<JSFloat32Array> renderOffline(
    JSArray<JSArray<JSAny?>> cmds,
    JSArray<JsSampleInit> samples,
    int frames,
    int sampleRate, [
    JsRenderOptions? options,
  ]);

  /// v3: engine output events since the last call (max 4096).
  external JSArray<JsOutEvent>? pollEvents();

  /// v3: engine frame -> AudioContext.currentTime seconds.
  external double frameToTime(double frame);

  /// v3: Pulse ROM generation in the worklet.
  external JSPromise<JSNumber> romGenerate(int first, int count);
  external double romState(int index);

  external JsMidi? get midi;

  // ---- wire v1 (docs/PERFORMANCE.md W1–W3) ----

  /// `{version, blobVersion, sab}` or undefined (older bridge).
  external JsWire? get wire;

  /// Appends whole W1 records (the bridge copies the bytes immediately).
  external void cmdBatch(JSUint8Array u8);

  /// Copies the newest readout block into [readoutI32]/[readoutF32];
  /// returns its sequence number (-1 = nothing yet).
  external double readState();
  external JSInt32Array? get readoutI32;
  external JSFloat32Array? get readoutF32;

  /// Moves pending raw output events into [eventsU8]; returns the count.
  external double drainEvents();
  external JSUint8Array? get eventsU8;

  external void downloadFile(String name, JSUint8Array bytes, String mime);
  external JSPromise<JsPickedFile?> pickFile(String accept);
}

extension type JsWire._(JSObject _obj) implements JSObject {
  external double? get version;
  external double? get blobVersion;
  external bool? get sab;
}

extension type JsPulseState._(JSObject _obj) implements JSObject {
  external bool? get playing;
  external double? get step;
  external double? get loopCount;
  external JSAny? get pending; // boolean or number
  external JSArray<JSNumber?>? get partLevels;
  external double? get masterLevel;
  external double? get inputLevel;
  external JSArray<JSNumber?>? get liveParams;
  external JsLiveGlobals? get liveGlobals;
  external double? get captureFrames;
  external double? get captureState;
  external double? get framesRendered;
  external double? get dropped;
  // v3
  external double? get transport;
  external double? get tick;
  external JSArray<JSNumber?>? get liveFx;
  external JsBpmScan? get bpmScan;
  external double? get droppedEvents;
}

extension type JsBpmScan._(JSObject _obj) implements JSObject {
  external double? get state;
  external double? get result;
  external double? get confidence;
}

extension type JsOutEvent._(JSObject _obj) implements JSObject {
  external double? get frame;
  external double? get tick;
  external double? get type;
  external double? get part;
  external double? get note;
  external double? get velocity;
  external double? get step;
  external double? get reserved;
}

/// `{channels, rom}` for `renderOffline` (v3).
extension type JsRenderOptions._(JSObject _obj) implements JSObject {
  external factory JsRenderOptions({int channels, JSArray<JSNumber> rom});
}

extension type JsLiveGlobals._(JSObject _obj) implements JSObject {
  external double? get mfxOn;
  external double? get mfxX;
  external double? get mfxY;
}

extension type JsPulseTables._(JSObject _obj) implements JSObject {
  external JSArray<JsTableEntry>? get osc;
  external JSArray<JsTableEntry>? get filter;
  external JSArray<JSString>? get mod;
  external JSArray<JSString>? get ifx;
  external JSArray<JSString>? get mfx;
  external JSArray<JSString>? get groove;
  external JSArray<JSString>? get arp;
  // v3
  external JSArray<JsTableEntry>? get rom;
  external JSArray<JsOscInfo>? get oscInfo;
  external JSArray<JsFxInfo>? get fxInfo;
  external JSArray<JSString>? get chords;
}

extension type JsParamInfo._(JSObject _obj) implements JSObject {
  external String? get name;
  external double? get unit;
}

extension type JsOscInfo._(JSObject _obj) implements JSObject {
  external JSArray<JSString>? get waves;
  external JsParamInfo? get edit1;
  external JsParamInfo? get edit2;
}

extension type JsFxInfo._(JSObject _obj) implements JSObject {
  external JsParamInfo? get p1;
  external JsParamInfo? get p2;
}

extension type JsTableEntry._(JSObject _obj) implements JSObject {
  external String? get name;
  external double? get category;
}

extension type JsCaptureResult._(JSObject _obj) implements JSObject {
  external JSFloat32Array? get data;
  external double? get frames;
  external double? get channels;
  external double? get sampleRate;
}

/// Object literal `{slot, data, frames, channels, sampleRate, start, end,
/// loopStart, rootNote}` for `renderOffline`.
extension type JsSampleInit._(JSObject _obj) implements JSObject {
  external factory JsSampleInit({
    int slot,
    JSFloat32Array data,
    int frames,
    int channels,
    int sampleRate,
    int start,
    int end,
    int loopStart,
    int rootNote,
  });
}

extension type JsMidi._(JSObject _obj) implements JSObject {
  external JSPromise<JSBoolean?> requestAccess();
  external JSArray<JsMidiPort>? get inputs;
  external JSArray<JsMidiPort>? get outputs;
  external JSArray<JsMidiMessage>? poll();
  external void send(String? outputId, JSArray<JSNumber> data);
}

extension type JsMidiPort._(JSObject _obj) implements JSObject {
  external String? get id;
  external String? get name;
}

extension type JsMidiMessage._(JSObject _obj) implements JSObject {
  external JSArray<JSNumber>? get data;
  external double? get time;
}

extension type JsPickedFile._(JSObject _obj) implements JSObject {
  external String? get name;
  external JSUint8Array? get bytes;
}

// ---------------------------------------------------------------------------
// Engine
// ---------------------------------------------------------------------------

/// [AudioEngine] for Flutter web: the same C++ core as `PulseEngine`,
/// compiled to WebAssembly, running in an AudioWorklet, driven through
/// `window.pulsebox`.
///
/// Lifecycle:
/// 1. `WebPulseEngine()` — throws [PulseEngineException] if `window.pulsebox`
///    is missing.
/// 2. [start] — `await pulsebox.init()` (tables become available), then a
///    best-effort `resume()`.
/// 3. While [needsUserGesture] is true, call [resume] from a tap.
///
/// Commands never report [PeResult.queueFull] (the bridge buffers them).
final class WebPulseEngine
    with EngineCommandEncoder
    implements
        AudioEngine,
        AudioUnlockable,
        EngineWire,
        RecorderTap,
        AudioPreviewPlayer {
  WebPulseEngine._(this._js);

  /// Binds to `window.pulsebox`. Like `pe_create`, the engine starts with the
  /// transport stopped and an empty pattern (the bridge may survive a hot
  /// restart with old state).
  factory WebPulseEngine() {
    final js = pulseboxBridgeOrNull;
    if (js == null) {
      throw PulseEngineException(
        'pulsebox',
        PeResult.state.value,
        'window.pulsebox is missing – make sure web/index.html loads '
        'pulse/pulse_bridge.js before flutter_bootstrap.js',
      );
    }
    final engine = WebPulseEngine._(js);
    engine
      ..send(EngineCommand.stop())
      ..send(EngineCommand.setEditTarget(EditTarget.active))
      ..send(EngineCommand.clearPattern());
    return engine;
  }

  /// Whether `window.pulsebox` exists (pulse_bridge.js loaded).
  static bool get isBridgeAvailable => pulseboxBridgeOrNull != null;

  final PulseboxBridge _js;

  Future<void>? _init;
  bool _audioStarted = false;
  bool _disposed = false;
  bool _inputEnabled = false;
  EngineTables? _tables;

  // Snapshot (poll()).
  bool _playing = false;
  int _step = -1;
  int _loopCount = 0;
  bool _pending = false;
  final List<double> _partLevels = List<double>.filled(PeConst.numParts, 0);
  double _master = 0;
  double _input = 0;
  final List<double> _live = List<double>.filled(
    PeConst.numPartSlots * PartParam.count,
    double.nan,
  );
  final List<double> _liveFx = List<double>.filled(
    PeConst.fxSlots * 4,
    double.nan,
  );

  /// Dynamic FX slots: watch pseudo-pair values `[slot * 6 + param]`
  /// (slots 3..7 P1/P2/ON are always appended to the watch list).
  final List<double> _fxWatch = List<double>.filled(
    PeConst.fxSlotsMax * 6,
    double.nan,
  );

  /// Pseudo-pairs appended to every watch list (slots >= 3: not in W3).
  static final List<(int, int)> _fxWatchPairs = <(int, int)>[
    for (var sl = PeConst.fxSlots; sl < PeConst.fxSlotsMax; sl++)
      for (final q in const <FxParam>[FxParam.p1, FxParam.p2, FxParam.on])
        (PeConst.fxWatchBase + sl, q.value),
  ];
  TransportState _transport = TransportState.stopped;
  int _tick = -1;
  BpmScanState _bpmState = BpmScanState.idle;
  double _bpmResult = double.nan;
  double _bpmConfidence = 0;
  int _droppedEvents = 0;
  final Set<int> _romReady = <int>{};
  double _liveMfxOn = double.nan;
  double _liveMfxX = double.nan;
  double _liveMfxY = double.nan;
  int _captureFrames = 0;
  CaptureState _captureState = CaptureState.idle;
  int _framesRendered = 0;
  int _dropped = 0;

  bool get isDisposed => _disposed;

  // ---- wire state ----

  final CommandBatchEncoder _batch = CommandBatchEncoder();
  bool _flushScheduled = false;
  int _bytes = 0;
  int _batches = 0;
  ReadoutBlock? _ro;
  Uint8List? _evU8;
  List<(int, int)> _watchPairs = const <(int, int)>[];

  bool? _wireCached;

  /// Whether the bridge speaks wire v1 (binary batches, readout block).
  bool get wireMode {
    final c = _wireCached;
    if (c != null) return c;
    bool v;
    try {
      v = ((_js.wire?.version) ?? 0) >= 1;
    } on Object {
      v = false;
    }
    // Only cache a positive answer (the bridge may finish init later).
    if (v) _wireCached = true;
    return v;
  }

  @override
  bool get supportsPatternBlobs {
    try {
      return wireMode && ((_js.wire?.blobVersion) ?? 0) >= 1;
    } on Object {
      return false;
    }
  }

  @override
  String get transportName {
    if (!wireMode) return 'legacy';
    try {
      return (_js.wire?.sab ?? false) ? 'sab' : 'postMessage';
    } on Object {
      return 'postMessage';
    }
  }

  @override
  int get bytesSent => _bytes;

  /// Batches handed to `pulsebox.cmdBatch` since create.
  int get batchesSent => _batches;

  @override
  ReadoutBlock? get readout => _ro;

  /// Sends the pending batch now (also done once per microtask and in
  /// [poll]).
  void flush() {
    _flushScheduled = false;
    if (_batch.isEmpty || _disposed) return;
    final bytes = _batch.bytes;
    try {
      _js.cmdBatch(bytes.toJS);
    } on Object catch (e) {
      _batch.clear();
      throw PulseEngineException('pulsebox.cmdBatch', PeResult.state.value, '$e');
    }
    _bytes += bytes.length;
    _batches++;
    _batch.clear();
  }

  void _scheduleFlush() {
    if (_flushScheduled) return;
    _flushScheduled = true;
    scheduleMicrotask(flush);
  }

  PulseboxBridge get _h {
    if (_disposed) throw StateError('WebPulseEngine used after dispose()');
    return _js;
  }

  @override
  AudioBackend get backend => AudioBackend.web;

  /// Whether the browser AudioContext is running (sound can be heard).
  bool get isAudioRunning => !_disposed && (_js.isRunning ?? false);

  @override
  int get sampleRate => (_js.sampleRate ?? 0).round();

  /// The bridge's last error message, if any.
  String? get lastError => _js.lastError;

  @override
  EngineTables get tables => _tables ?? _readTables() ?? EngineTables.fallback;

  EngineTables? _readTables() {
    final t = _js.tables;
    if (t == null) return null;
    List<TableEntry> entries(JSArray<JsTableEntry>? a) {
      if (a == null) return const <TableEntry>[];
      final list = a.toDart;
      return <TableEntry>[
        for (var i = 0; i < list.length; i++)
          TableEntry(
            i,
            list[i].name ?? '',
            (list[i].category ?? 0).round(),
          ),
      ];
    }

    List<TableEntry> names(JSArray<JSString>? a) {
      if (a == null) return const <TableEntry>[];
      final list = a.toDart;
      return <TableEntry>[
        for (var i = 0; i < list.length; i++) TableEntry(i, list[i].toDart),
      ];
    }

    EditParamInfo info(JsParamInfo? p) => p == null
        ? EditParamInfo.unused
        : EditParamInfo(
            p.name ?? '',
            EditUnit.fromValue((p.unit ?? 0).round()),
          );
    final tables = EngineTables(
      <PeTable, List<TableEntry>>{
        PeTable.osc: entries(t.osc),
        PeTable.filter: entries(t.filter),
        PeTable.mod: names(t.mod),
        PeTable.ifx: names(t.ifx),
        PeTable.mfx: names(t.mfx),
        PeTable.groove: names(t.groove),
        PeTable.arp: names(t.arp),
        PeTable.rom: entries(t.rom),
      },
      oscInfo: <OscInfo>[
        for (final o in t.oscInfo?.toDart ?? const <JsOscInfo>[])
          OscInfo(
            waves: <String>[
              for (final w in o.waves?.toDart ?? const <JSString>[]) w.toDart,
            ],
            edit1: info(o.edit1),
            edit2: info(o.edit2),
          ),
      ],
      fxInfo: <FxInfo>[
        for (final f in t.fxInfo?.toDart ?? const <JsFxInfo>[])
          FxInfo(p1: info(f.p1), p2: info(f.p2)),
      ],
      chordNames: <String>[
        for (final c in t.chords?.toDart ?? const <JSString>[]) c.toDart,
      ],
    );
    if (tables.isEmpty) return null;
    return _tables = tables;
  }

  // ---- Lifecycle (async) ---------------------------------------------------

  /// Initializes the bridge (`await pulsebox.init()`) and requests the output
  /// to start (`resume()`, not awaited: without a prior user gesture the
  /// browser keeps the promise pending until one happens).
  @override
  Future<void> start() async {
    _h;
    _audioStarted = true;
    try {
      await _ensureInitialized();
    } on Object {
      _audioStarted = false;
      _init = null; // allow a retry
      rethrow;
    }
    _readTables();
    _resumeQuietly();
  }

  @override
  bool get needsUserGesture => !_disposed && !isAudioRunning;

  /// Resumes the AudioContext. Call from a user gesture (tap/click/key).
  /// `pulsebox.resume()` is invoked before the first `await`, so it runs
  /// inside the gesture's event handler (Safari needs transient activation).
  @override
  Future<void> resume() async {
    final js = _h;
    _audioStarted = true;
    try {
      await js.resume().toDart;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.resume',
        PeResult.device.value,
        _describe(e),
      );
    }
    _init ??= Future<void>.value();
    _readTables();
  }

  Future<void> _ensureInitialized() => _init ??= _runInit();

  Future<void> _runInit() async {
    try {
      await _js.init().toDart;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.init',
        PeResult.device.value,
        _describe(e),
      );
    }
  }

  void _resumeQuietly() {
    try {
      unawaited(
        _js.resume().toDart.then<void>((_) {}, onError: (Object _) {}),
      );
    } on Object {
      // Reported by an explicit resume() from the user gesture.
    }
  }

  String _describe(Object error) {
    final bridgeError = _js.lastError;
    return bridgeError == null || bridgeError.isEmpty
        ? error.toString()
        : '$bridgeError ($error)';
  }

  @override
  bool get producesSound => _audioStarted && isAudioRunning;

  @override
  bool get inputEnabled => _inputEnabled;

  @override
  Future<void> enableInput() async {
    if (_inputEnabled) return;
    try {
      await _h.enableInput().toDart;
      _inputEnabled = true;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.enableInput',
        PeResult.device.value,
        _describe(e),
      );
    }
  }

  // ---- Commands ------------------------------------------------------------

  @override
  void send(EngineCommand c) {
    final js = _h;
    if (wireMode && c.name == 'pe_set_watch') {
      // Reserve room for the FX slot pseudo-pairs (live P1/P2/ON of slots 3..7).
      final parts = c.watchPairs.where((p) => p.$1 < PeConst.fxWatchBase);
      c = EngineCommand.setWatchPairs(<(int, int)>[
        ...parts.take(WireConst.maxWatch - _fxWatchPairs.length),
        ..._fxWatchPairs,
      ]);
    }
    if (wireMode) {
      try {
        _batch.add(c);
      } on ArgumentError catch (e) {
        throw PulseEngineException(c.name, PeResult.invalidArg.value, '$e');
      }
      if (c.name == 'pe_set_watch') _watchPairs = c.watchPairs;
      _scheduleFlush();
      _localTransport(c);
      return;
    }
    if (c.name == 'pe_load_pattern_blob') {
      // Older bridge: the same commands one by one.
      final target = c.intArg(0);
      send(EngineCommand.raw('pe_set_edit_target', <num>[target]));
      for (final d in decodePatternBlob(c.data!)) {
        send(d);
      }
      send(EngineCommand.raw('pe_set_edit_target', <num>[EditTarget.active.value]));
      return;
    }
    if (c.name == 'pe_set_watch') return; // legacy state has all params
    _bytes += 4 + 4 * c.args.length;
    final a = c.args;
    try {
      switch (a.length) {
        case 0:
          js.cmd(c.name);
        case 1:
          js.cmd(c.name, a[0]);
        case 2:
          js.cmd(c.name, a[0], a[1]);
        case 3:
          js.cmd(c.name, a[0], a[1], a[2]);
        case 4:
          js.cmd(c.name, a[0], a[1], a[2], a[3]);
        case 5:
          js.cmd(c.name, a[0], a[1], a[2], a[3], a[4]);
        case 6:
          js.cmd(c.name, a[0], a[1], a[2], a[3], a[4], a[5]);
        case 7:
          js.cmd(c.name, a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
        case 8:
          js.cmd(c.name, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
        case 9:
          js.cmd(c.name, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8]);
        default:
          js.cmd(
            c.name,
            a[0],
            a[1],
            a[2],
            a[3],
            a[4],
            a[5],
            a[6],
            a[7],
            a[8],
            a[9],
          );
      }
    } on Object catch (error) {
      throw PulseEngineException(c.name, PeResult.state.value, '$error');
    }
    _localTransport(c);
  }

  /// Same semantics as native pe_is_playing (the bridge also sets this).
  void _localTransport(EngineCommand c) {
    switch (c.name) {
      case 'pe_play' || 'pe_resume' || 'pe_pause' || 'pe_stop':
        _transportHold = 4; // readouts lag the command by a few polls
    }
    if (c.name == 'pe_play' || c.name == 'pe_resume') {
      _playing = true;
      _transport = TransportState.playing;
    }
    if (c.name == 'pe_pause' && _playing) {
      _playing = false;
      _transport = TransportState.paused;
    }
    if (c.name == 'pe_stop') {
      _playing = false;
      _step = -1;
      _tick = -1;
      _transport = TransportState.stopped;
    }
  }

  // ---- Samples / capture ---------------------------------------------------

  @override
  Future<void> loadSample(
    int slot,
    SampleBuffer buffer,
    SamplePoints points,
  ) async {
    if (slot < 0 || slot >= PeConst.maxSamples || buffer.frames <= 0) {
      throw PulseEngineException('loadSample', PeResult.invalidArg.value);
    }
    final p = points.clampTo(buffer.frames);
    try {
      // The bridge transfers the buffer to the worklet: hand it a copy so the
      // Dart-side sample data is never detached.
      await _h
          .loadSample(
            slot,
            Float32List.fromList(buffer.data).toJS,
            buffer.frames,
            buffer.channels,
            buffer.sampleRate,
            p.start,
            p.end,
            p.loopStart,
            p.rootNote,
          )
          .toDart;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.loadSample',
        PeResult.noMemory.value,
        _describe(e),
      );
    }
  }

  @override
  void startCapture(
    CaptureSource source, {
    int channels = 2,
    required int maxFrames,
  }) {
    try {
      _h.captureStart(source.value, channels == 1 ? 1 : 2, maxFrames);
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.captureStart',
        PeResult.state.value,
        _describe(e),
      );
    }
  }

  @override
  Future<SampleBuffer?> stopCapture() async {
    JsCaptureResult? r;
    try {
      r = await _h.captureStop().toDart;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.captureStop',
        PeResult.state.value,
        _describe(e),
      );
    }
    final data = r?.data;
    if (r == null || data == null) return null;
    final channels = (r.channels ?? 1).round() == 2 ? 2 : 1;
    final frames = (r.frames ?? 0).round();
    if (frames <= 0) return null;
    var samples = data.toDart;
    if (samples.length > frames * channels) {
      samples = Float32List.fromList(samples.sublist(0, frames * channels));
    }
    return SampleBuffer(
      data: samples,
      channels: channels,
      sampleRate: (r.sampleRate ?? sampleRate).round(),
    );
  }

  static SampleBuffer? _captureResult(JsCaptureResult? r, int fallbackRate) {
    final data = r?.data;
    if (r == null || data == null) return null;
    final channels = (r.channels ?? 1).round() == 2 ? 2 : 1;
    final frames = (r.frames ?? 0).round();
    if (frames <= 0) return null;
    var samples = data.toDart;
    if (samples.length > frames * channels) {
      samples = Float32List.fromList(samples.sublist(0, frames * channels));
    }
    return SampleBuffer(
      data: samples,
      channels: channels,
      sampleRate: (r.sampleRate ?? fallbackRate).round(),
    );
  }

  // ---- Recorder tap / preview (RecorderTap, AudioPreviewPlayer) -------------

  @override
  bool get supportsRecorderTap {
    if (_disposed) return false;
    try {
      return _js.recStartRef != null;
    } on Object {
      return false;
    }
  }

  @override
  void tapStart(CaptureSource source, {int channels = 2}) {
    flush();
    bool ok;
    try {
      ok = _h.recStart(source.value, channels == 1 ? 1 : 2);
    } on Object catch (e) {
      throw PulseEngineException('pulsebox.recStart', PeResult.state.value, _describe(e));
    }
    if (!ok) {
      throw PulseEngineException('pulsebox.recStart', PeResult.state.value, _describe('not started'));
    }
  }

  @override
  void tapPause(bool paused) {
    try {
      _h.recPause(paused);
    } on Object {
      // Best effort.
    }
  }

  @override
  Future<SampleBuffer?> tapStop() async {
    JsCaptureResult? r;
    try {
      r = await _h.recStop().toDart;
    } on Object catch (e) {
      throw PulseEngineException('pulsebox.recStop', PeResult.state.value, _describe(e));
    }
    return _captureResult(r, sampleRate);
  }

  @override
  bool get supportsPreview {
    if (_disposed) return false;
    try {
      return _js.previewPlayRef != null;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> previewPlay(SampleBuffer audio, {double fromSeconds = 0}) async {
    try {
      await _h
          .previewPlay(
            audio.data.toJS,
            audio.channels,
            audio.sampleRate,
            fromSeconds,
          )
          .toDart;
    } on Object catch (e) {
      throw PulseEngineException('pulsebox.previewPlay', PeResult.device.value, _describe(e));
    }
  }

  @override
  void previewStop() {
    if (_disposed) return;
    try {
      _js.previewStop();
    } on Object {
      // Older bridge.
    }
  }

  @override
  double get previewPosition {
    if (_disposed) return -1;
    try {
      return _js.previewPosition();
    } on Object {
      return -1;
    }
  }

  /// The worklet frees retired buffers itself.
  @override
  void collectGarbage() {}

  // ---- Offline -------------------------------------------------------------

  /// The bridge renders one command list; host-driven schedules are not
  /// supported (render song positions separately on the web).
  @override
  bool get supportsScheduledRender => false;

  @override
  Future<int> generateRom(int first, int count) async {
    try {
      final n = (await _h.romGenerate(first, count).toDart).toDartDouble.round();
      for (var i = first; i < first + count; i++) {
        if (_js.romState(i) >= 1) _romReady.add(i);
      }
      return n;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.romGenerate',
        PeResult.state.value,
        _describe(e),
      );
    }
  }

  @override
  bool romReady(int index) {
    if (_romReady.contains(index)) return true;
    try {
      if (_js.romState(index) >= 1) {
        _romReady.add(index);
        return true;
      }
    } on Object {
      // Older bridge.
    }
    return false;
  }

  /// Converts an engine frame (e.g. [OutEvent.frame]) to
  /// `AudioContext.currentTime` seconds (NaN when unsupported).
  double frameToTime(int frame) {
    try {
      return _js.frameToTime(frame.toDouble());
    } on Object {
      return double.nan;
    }
  }

  @override
  Future<Float32List> renderOffline(
    OfflineRenderJob job, {
    void Function(double progress)? onProgress,
  }) async {
    if (job.hasSchedule) {
      throw UnsupportedError(
        'WebPulseEngine.renderOffline: scheduled commands are not supported',
      );
    }
    final cmds = <JSArray<JSAny?>>[
      for (final c in job.commands)
        <JSAny?>[c.name.toJS, for (final a in c.args) a.toJS].toJS,
    ].toJS;
    final samples = <JsSampleInit>[
      for (final s in job.samples)
        JsSampleInit(
          slot: s.slot,
          data: Float32List.fromList(s.buffer.data).toJS,
          frames: s.buffer.frames,
          channels: s.buffer.channels,
          sampleRate: s.buffer.sampleRate,
          start: s.points.clampTo(s.buffer.frames).start,
          end: s.points.clampTo(s.buffer.frames).end,
          loopStart: s.points.clampTo(s.buffer.frames).loopStart,
          rootNote: s.points.rootNote,
        ),
    ].toJS;
    try {
      onProgress?.call(0);
      final result = await _h
          .renderOffline(
            cmds,
            samples,
            job.frames,
            job.sampleRate,
            JsRenderOptions(
              channels: job.channels == 4 ? 4 : 2,
              rom: <JSNumber>[for (final r in job.rom) r.toJS].toJS,
            ),
          )
          .toDart;
      onProgress?.call(1);
      return result.toDart;
    } on Object catch (e) {
      throw PulseEngineException(
        'pulsebox.renderOffline',
        PeResult.state.value,
        _describe(e),
      );
    }
  }

  // ---- Readout -------------------------------------------------------------

  static double _d(double? v, double fallback) =>
      (v == null || !v.isFinite) ? fallback : v;

  static int _i(double? v, int fallback) =>
      (v == null || !v.isFinite) ? fallback : v.round();

  @override
  void poll() {
    if (_disposed) return;
    if (wireMode) {
      flush();
      _pollWire();
      return;
    }
    final s = _js.state;
    if (s == null) return;
    _playing = s.playing ?? _playing;
    _step = _playing ? _i(s.step, -1) : -1;
    _loopCount = _i(s.loopCount, 0);
    final pending = s.pending;
    if (pending == null) {
      _pending = false;
    } else if (pending.isA<JSBoolean>()) {
      _pending = (pending as JSBoolean).toDart;
    } else if (pending.isA<JSNumber>()) {
      _pending = (pending as JSNumber).toDartDouble != 0;
    } else {
      _pending = false;
    }
    final levels = s.partLevels?.toDart;
    for (var p = 0; p < PeConst.numParts; p++) {
      _partLevels[p] = (levels != null && p < levels.length)
          ? _d(levels[p]?.toDartDouble, 0)
          : 0;
    }
    _master = _d(s.masterLevel, 0);
    _input = _d(s.inputLevel, 0);
    final live = s.liveParams?.toDart;
    if (live != null) {
      final n = live.length < _live.length ? live.length : _live.length;
      for (var i = 0; i < n; i++) {
        final v = live[i]?.toDartDouble;
        _live[i] = v ?? double.nan;
      }
    }
    final g = s.liveGlobals;
    _liveMfxOn = g?.mfxOn ?? double.nan;
    _liveMfxX = g?.mfxX ?? double.nan;
    _liveMfxY = g?.mfxY ?? double.nan;
    _captureFrames = _i(s.captureFrames, 0);
    _captureState = CaptureState.fromValue(_i(s.captureState, 0));
    _framesRendered = _i(s.framesRendered, 0);
    _dropped = _i(s.dropped, 0);
    final transport = s.transport;
    if (transport != null) {
      _transport = TransportState.fromValue(_i(transport, 0));
    } else {
      _transport = _playing ? TransportState.playing : TransportState.stopped;
    }
    _tick = _i(s.tick, -1);
    final fx = s.liveFx?.toDart;
    if (fx != null) {
      final n = fx.length < _liveFx.length ? fx.length : _liveFx.length;
      for (var i = 0; i < n; i++) {
        _liveFx[i] = fx[i]?.toDartDouble ?? double.nan;
      }
    }
    final scan = s.bpmScan;
    if (scan != null) {
      _bpmState = BpmScanState.fromValue(_i(scan.state, 0));
      _bpmResult = scan.result ?? double.nan;
      _bpmConfidence = _d(scan.confidence, 0);
    }
    _droppedEvents = _i(s.droppedEvents, 0);
  }

  /// Reads the readout block through persistent typed views (W3).
  void _pollWire() {
    final double seq;
    try {
      seq = _js.readState();
    } on Object {
      return;
    }
    if (seq < 0) return;
    var ro = _ro;
    if (ro == null) {
      final i32 = _js.readoutI32;
      final f32 = _js.readoutF32;
      if (i32 == null || f32 == null) return;
      ro = _ro = ReadoutBlock(i32.toDart, f32.toDart);
    }
    if (!ro.isValid) return;
    // Keep the optimistic local transport for a few polls after a
    // transport command (the block lags by up to a frame / quantum).
    if (_transportHold > 0) {
      _transportHold--;
    } else {
      _playing = ro.playing;
      _transport = TransportState.fromValue(ro.transport);
    }
    _step = _playing ? ro.step : -1;
    _tick = ro.tick;
    _loopCount = ro.loopCount;
    _pending = ro.pending;
    for (var p = 0; p < PeConst.numParts; p++) {
      final v = ro.partLevel(p);
      _partLevels[p] = v.isFinite ? v : 0;
    }
    _master = _d(ro.masterLevel, 0);
    _input = _d(ro.inputLevel, 0);
    _liveMfxOn = ro.liveMfxOn;
    _liveMfxX = ro.liveMfxX;
    _liveMfxY = ro.liveMfxY;
    for (var i = 0; i < _liveFx.length; i++) {
      _liveFx[i] = ro.f32[29 + i];
    }
    _captureFrames = ro.captureFrames;
    _captureState = CaptureState.fromValue(ro.captureState);
    _framesRendered = ro.framesRendered;
    _dropped = ro.droppedCommands;
    _droppedEvents = ro.droppedEvents;
    _bpmState = BpmScanState.fromValue(ro.bpmScanState);
    _bpmResult = ro.bpmScanResult;
    _bpmConfidence = _d(ro.bpmScanConfidence, 0);
    // Live params: only the watched pairs are transported.
    final n = ro.watchCount < _watchPairs.length
        ? ro.watchCount
        : _watchPairs.length;
    for (final idx in _liveSet) {
      _live[idx] = double.nan;
    }
    _liveSet.clear();
    for (var k = 0; k < n; k++) {
      final (part, param) = _watchPairs[k];
      if (part >= PeConst.fxWatchBase) {
        final fi = (part - PeConst.fxWatchBase) * 6 + param;
        if (fi >= 0 && fi < _fxWatch.length) _fxWatch[fi] = ro.watch(k);
        continue;
      }
      final idx = part * PartParam.count + param;
      if (idx < 0 || idx >= _live.length) continue;
      _live[idx] = ro.watch(k);
      _liveSet.add(idx);
    }
  }

  final List<int> _liveSet = <int>[];
  int _transportHold = 0;

  @override
  List<OutEvent> pollEvents() {
    if (_disposed) return const <OutEvent>[];
    if (wireMode) {
      final int n;
      try {
        n = _js.drainEvents().round();
      } on Object {
        return const <OutEvent>[];
      }
      if (n <= 0) return const <OutEvent>[];
      var u8 = _evU8;
      if (u8 == null) {
        final js = _js.eventsU8;
        if (js == null) return const <OutEvent>[];
        u8 = _evU8 = js.toDart;
      }
      final len = n * WireConst.outEventBytes;
      if (len > u8.length) return const <OutEvent>[];
      // One bulk copy out of the JS-backed array, then plain Dart reads.
      final copy = Uint8List.fromList(u8.sublist(0, len));
      return decodeOutEvents(ByteData.sublistView(copy), n);
    }
    JSArray<JsOutEvent>? raw;
    try {
      raw = _js.pollEvents();
    } on Object {
      return const <OutEvent>[];
    }
    if (raw == null) return const <OutEvent>[];
    return <OutEvent>[
      for (final e in raw.toDart)
        OutEvent(
          frame: _i(e.frame, 0),
          tick: _i(e.tick, -1),
          typeValue: _i(e.type, 0),
          part: _i(e.part, 0),
          note: _i(e.note, 0),
          velocity: _i(e.velocity, 0),
          step: _i(e.step, -1),
          reserved: _i(e.reserved, 0),
        ),
    ];
  }

  @override
  TransportState get transportState => _transport;

  @override
  int get currentTick => _transport == TransportState.stopped ? -1 : _tick;

  @override
  double liveFx(int slot, FxParam param) {
    if (slot < 0 || slot >= PeConst.fxSlotsMax) return double.nan;
    if (slot < PeConst.fxSlots && param != FxParam.input) {
      return _liveFx[slot * 4 + param.value];
    }
    return _fxWatch[slot * 6 + param.value];
  }

  @override
  int get droppedEvents => _droppedEvents;

  @override
  BpmScanState get bpmScanState => _bpmState;

  @override
  double get bpmScanResult => _bpmResult;

  @override
  double get bpmScanConfidence => _bpmConfidence;

  @override
  bool get isPlaying => _playing;

  @override
  int get currentStep => _playing ? _step : -1;

  @override
  int get loopCount => _loopCount;

  @override
  bool get isCommitPending => _pending;

  @override
  double partLevel(int part) =>
      (part < 0 || part >= PeConst.numParts) ? 0 : _partLevels[part];

  @override
  double get masterLevel => _master;

  @override
  double get inputLevel => _input;

  @override
  double liveParam(int part, PartParam param) {
    if (part < 0 || part >= PeConst.numPartSlots) return double.nan;
    return _live[part * PartParam.count + param.value];
  }

  @override
  double liveGlobal(GlobalParam param) => switch (param) {
    GlobalParam.mfxOn => _liveMfxOn,
    GlobalParam.mfxX => _liveMfxX,
    GlobalParam.mfxY => _liveMfxY,
    _ => double.nan,
  };

  @override
  int get captureFrames => _captureFrames;

  @override
  CaptureState get captureState => _captureState;

  @override
  int get framesRendered => _framesRendered;

  @override
  int get droppedCommands => _dropped;

  // ---- Lifecycle -----------------------------------------------------------

  /// Stops the sequencer and releases all notes. The shared JS bridge (and
  /// its AudioContext) stays alive for the page, so a later engine can reuse
  /// it (e.g. after a hot restart).
  @override
  void dispose() {
    if (_disposed) return;
    try {
      if (wireMode) {
        _batch
          ..add(EngineCommand.stop())
          ..add(EngineCommand.allNotesOff());
        flush();
      }
      _js.cmd('pe_stop');
      _js.cmd('pe_all_notes_off');
    } on Object {
      // Best effort.
    }
    _disposed = true;
    _audioStarted = false;
  }
}
