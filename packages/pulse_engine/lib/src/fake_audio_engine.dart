import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_backend.dart';
import 'audio_engine.dart';
import 'constants.dart';
import 'engine_tables.dart';
import 'recorder_tap.dart';
import 'wire.dart';

/// A step as last written to a [FakePatternBuffer].
final class FakeStep {
  const FakeStep({
    required this.notes,
    required this.velocity,
    required this.gate,
    this.flags = 1,
  });

  final List<int> notes;
  final double velocity;
  final double gate;

  /// v3.1 step flags (chance / condition / micro timing; 1 = plain).
  final int flags;

  @override
  String toString() => 'FakeStep(notes: $notes, vel: $velocity, gate: $gate)';
}

/// A timed event as stored in a [FakePatternBuffer] (`pe_add_timed_event`).
final class FakeTimedEvent {
  const FakeTimedEvent({
    required this.tick,
    required this.type,
    required this.part,
    required this.param,
    required this.value,
    required this.value2,
  });

  final int tick;
  final TimedEventType type;
  final int part;
  final int param;
  final double value;
  final double value2;

  @override
  String toString() =>
      'FakeTimedEvent(@$tick ${type.name} part $part param $param '
      '$value/$value2)';
}

/// The pattern data of one engine buffer (ACTIVE or PENDING) as mirrored by
/// the [FakeAudioEngine].
final class FakePatternBuffer {
  FakePatternBuffer() {
    reset();
  }

  /// `partParams[part][PartParam.value]` for parts 0..17 (accent parts only
  /// use LEVEL).
  final List<List<double>> partParams = List<List<double>>.generate(
    PeConst.numPartSlots,
    (_) => List<double>.filled(PartParam.count, 0),
  );

  /// Pattern-scoped globals by [GlobalParam.value] (performance ones unused).
  final List<double> globals = List<double>.filled(GlobalParam.count, 0);

  /// `steps[part][step]` for parts 0..17, null = off.
  final List<List<FakeStep?>> steps = List<List<FakeStep?>>.generate(
    PeConst.numPartSlots,
    (_) => List<FakeStep?>.filled(PeConst.maxSteps, null),
  );

  /// `motion[part][param.value][step]`, null = no point.
  final List<List<List<double?>>> motion = List<List<List<double?>>>.generate(
    PeConst.numPartSlots,
    (_) => List<List<double?>>.generate(
      PartParam.count,
      (_) => List<double?>.filled(PeConst.maxSteps, null),
    ),
  );

  /// FX slot pattern data: `fx[slot][FxParam.value]` (TYPE, P1, P2, [3]
  /// unused, INPUT; ON is performance and lives in [FakeAudioEngine.fxOn]).
  /// [PeConst.fxSlotsMax] slots; [GlobalParam.fxSlotCount] of them exist.
  final List<List<double>> fx = List<List<double>>.generate(
    PeConst.fxSlotsMax,
    (_) => List<double>.filled(5, 0),
  );

  /// Slot inputs (-1 parts, k = slot k's output).
  List<int> get fxInputs => <int>[for (final f in fx) f[4].round()];

  /// Existing slots ([GlobalParam.fxSlotCount]).
  int get fxSlotCount => global(GlobalParam.fxSlotCount).round();

  /// FX motion per slot and step: (on, p1, p2), null entries = no data.
  final List<List<(int, double?, double?)>> fxMotion =
      List<List<(int, double?, double?)>>.generate(
        PeConst.fxSlotsMax,
        (_) => List<(int, double?, double?)>.filled(
          PeConst.maxSteps,
          (-1, null, null),
        ),
      );

  /// MFX motion = FX slot 0 motion.
  List<(int, double?, double?)> get mfxMotion => fxMotion[0];

  /// Timed events in insertion order.
  final List<FakeTimedEvent> timedEvents = <FakeTimedEvent>[];

  void reset() {
    for (var p = 0; p < partParams.length; p++) {
      for (final q in PartParam.values) {
        partParams[p][q.value] = q.defaultValue;
      }
      // Accent parts: LEVEL default 0 (v3 decision C2).
      if (p >= PeConst.numParts) partParams[p][PartParam.level.value] = 0;
    }
    for (final g in GlobalParam.values) {
      globals[g.value] = g.defaultValue;
    }
    for (final row in steps) {
      row.fillRange(0, row.length, null);
    }
    for (final slot in fx) {
      slot
        ..[0] = 0
        ..[1] = 0.5
        ..[2] = 0.5
        ..[3] = 0
        ..[4] = -1;
    }
    clearMotion(-1);
    clearFxMotion(-1);
    timedEvents.clear();
  }

  void clearMotion(int part) {
    for (var p = 0; p < PeConst.numPartSlots; p++) {
      if (part != -1 && p != part) continue;
      for (final lane in motion[p]) {
        lane.fillRange(0, lane.length, null);
      }
    }
  }

  void clearFxMotion(int slot) {
    for (var s = 0; s < PeConst.fxSlotsMax; s++) {
      if (slot != -1 && s != slot) continue;
      fxMotion[s].fillRange(0, PeConst.maxSteps, (-1, null, null));
    }
  }

  void clearMfxMotion() => clearFxMotion(0);

  void copyFrom(FakePatternBuffer o) {
    for (var p = 0; p < PeConst.numPartSlots; p++) {
      partParams[p].setAll(0, o.partParams[p]);
      steps[p].setAll(0, o.steps[p]);
      for (var q = 0; q < PartParam.count; q++) {
        motion[p][q].setAll(0, o.motion[p][q]);
      }
    }
    for (final g in GlobalParam.values) {
      if (g.isPatternScoped) globals[g.value] = o.globals[g.value];
    }
    for (var s = 0; s < PeConst.fxSlotsMax; s++) {
      fx[s].setAll(0, o.fx[s]);
      fxMotion[s].setAll(0, o.fxMotion[s]);
    }
    timedEvents
      ..clear()
      ..addAll(o.timedEvents);
  }

  double part(int part, PartParam p) => partParams[part][p.value];
  double global(GlobalParam g) => globals[g.value];
  double fxValue(int slot, FxParam p) => fx[slot][p.value];
}

/// Pure-Dart stand-in for the engine (tests, silent mode).
///
/// * Records every command in [commands] (tests assert on them).
/// * Mirrors the pattern data in two buffers ([active], [pending]) with the
///   edit target and commit semantics of the real engine; performance
///   globals in [performanceGlobals], FX ON states in [fxOn].
/// * Simulates the playhead from wall-clock time ([simulateClock]); tests pin
///   it with [debugCurrentStep] / [debugCurrentTick] and drive loops with
///   [debugCompleteLoop].
/// * [debugEmitEvent] queues output events for [pollEvents]; a completed
///   loop emits a loop-start event.
/// * [failNextCommands] simulates a full command queue.
final class FakeAudioEngine
    with EngineCommandEncoder
    implements AudioEngine, EngineWire, RecorderTap, AudioPreviewPlayer {
  FakeAudioEngine({
    this.patternBlobs = false,
    this.simulateClock = true,
    this.failStart = false,
    this.failEnableInput = false,
    this.sampleRate = 48000,
    EngineTables? tables,
  }) : tables = tables ?? EngineTables.fallback;

  /// When true the session pushes patterns as blobs (W2), which this fake
  /// decodes with the reference decoder (float32 rounding like the engine).
  /// Default false: patterns arrive as plain commands (exact doubles).
  final bool patternBlobs;

  @override
  bool get supportsPatternBlobs => patternBlobs;

  @override
  String get transportName => 'fake';

  int _bytes = 0;

  /// Wire-equivalent size of everything sent (W1 record sizes).
  @override
  int get bytesSent => _bytes;

  @override
  ReadoutBlock? get readout => null;

  /// When true, [currentStep] advances with real time while playing.
  final bool simulateClock;

  /// When true, [start] throws like a missing audio device would.
  final bool failStart;

  /// When true, [enableInput] throws (permission denied).
  final bool failEnableInput;

  @override
  final int sampleRate;

  @override
  final EngineTables tables;

  /// Every successfully sent command, in order.
  final List<EngineCommand> commands = <EngineCommand>[];

  final FakePatternBuffer active = FakePatternBuffer();
  final FakePatternBuffer pending = FakePatternBuffer();
  EditTarget editTarget = EditTarget.active;

  /// Performance-scoped globals by [GlobalParam.value].
  final List<double> performanceGlobals = <double>[
    for (final g in GlobalParam.values) g.defaultValue,
  ];

  /// FX slot ON (performance): slot 0 mirrors [GlobalParam.mfxOn].
  final List<bool> fxOn = <bool>[
    false,
    for (var s = 1; s < PeConst.fxSlotsMax; s++) true,
  ];

  /// Loaded samples by slot.
  final Map<int, (SampleBuffer, SamplePoints)> samples =
      <int, (SampleBuffer, SamplePoints)>{};

  /// Held notes `(part, note)`.
  final Set<(int, int)> heldNotes = <(int, int)>{};

  /// Current step-jump mask (step indices).
  Set<int> stepJump = <int>{};

  /// Parts with a held manual roll.
  final Set<int> rollHeld = <int>{};

  /// Last ribbon command per part: (touching, position, slider, retrigger).
  final Map<int, (bool, double, double, bool)> ribbons =
      <int, (bool, double, double, bool)>{};

  /// Pitch bend per part (semitones).
  final Map<int, double> pitchBends = <int, double>{};

  /// ROM waves "generated" by [generateRom].
  final Set<int> romGenerated = <int>{};

  /// Offline jobs received by [renderOffline].
  final List<OfflineRenderJob> renderJobs = <OfflineRenderJob>[];

  /// When non-null (and playing), [currentStep] returns this value.
  int? debugCurrentStep;

  /// When non-null (and playing or paused), [currentTick] returns this.
  int? debugCurrentTick;

  /// The next N commands throw [PeResult.queueFull] (and are not applied).
  int failNextCommands = 0;

  /// Audio returned by the next [stopCapture] (otherwise a synthetic sine of
  /// [debugCaptureFrames] frames).
  SampleBuffer? debugCaptureResult;
  int debugCaptureFrames = 4800;

  double debugInputLevel = 0;

  /// Result of the next BPM scan: (bpm or null = failure, confidence).
  /// The scan completes on [debugCompleteBpmScan].
  (double?, double) debugBpmScanResult = (120, 0.9);

  final Stopwatch _clock = Stopwatch()..start();
  int _playStartMicros = 0;
  bool _playing = false;
  bool _paused = false;
  int _pausedStep = -1;
  bool _audio = false;
  bool _input = false;
  bool _disposed = false;
  bool _commitPending = false;
  int _loopCount = 0;
  int _dropped = 0;
  CaptureState _captureState = CaptureState.idle;
  int _captureChannels = 2;
  final List<double> _liveLevel = List<double>.filled(PeConst.numParts, 0);
  final List<int> _liveAtMicros = List<int>.filled(PeConst.numParts, 0);
  final List<OutEvent> _events = <OutEvent>[];
  BpmScanState _bpmState = BpmScanState.idle;
  double _bpmResult = double.nan;
  double _bpmConfidence = 0;

  /// Commands filtered by C function name.
  Iterable<EngineCommand> commandsNamed(String name) =>
      commands.where((c) => c.name == name);

  void clearCommands() => commands.clear();

  bool get isDisposed => _disposed;

  bool get isPaused => _paused;

  @override
  AudioBackend get backend => AudioBackend.none;

  @override
  bool get producesSound => false;

  bool get audioStarted => _audio;

  // ---- device ----

  @override
  Future<void> start() async {
    if (failStart) {
      throw PulseEngineException('pe_start_audio', PeResult.device.value);
    }
    _audio = true;
  }

  @override
  bool get inputEnabled => _input;

  @override
  Future<void> enableInput() async {
    if (failEnableInput) {
      throw PulseEngineException(
        'pe_start_audio',
        PeResult.device.value,
        'input denied',
      );
    }
    _input = true;
  }

  // ---- commands ----

  FakePatternBuffer get _target =>
      editTarget == EditTarget.active ? active : pending;

  @override
  void send(EngineCommand c) {
    if (_disposed) throw StateError('FakeAudioEngine used after dispose()');
    if (failNextCommands > 0) {
      failNextCommands--;
      _dropped++;
      throw PulseEngineException(
        c.name,
        PeResult.queueFull.value,
        'simulated full queue',
      );
    }
    _bytes += 4 + 4 * c.args.length + (c.data?.length ?? 0);
    if (c.name == 'pe_load_pattern_blob') {
      _loadBlob(c);
      return;
    }
    if (c.name == 'pe_set_watch') {
      watch = c.watchPairs;
      commands.add(c);
      return;
    }
    commands.add(c);
    _apply(c);
  }

  /// Pattern blobs received (`pe_load_pattern_blob`), in order.
  final List<(EditTarget, Uint8List)> blobs = <(EditTarget, Uint8List)>[];

  /// Blobs rejected as invalid.
  int blobsRejected = 0;

  /// Last watch list (`pe_set_watch`) as (part, param value) pairs.
  List<(int, int)> watch = const <(int, int)>[];

  /// Applies a blob like the engine: decoded with the reference decoder
  /// (all-or-nothing) and applied to its target buffer. The decoded
  /// commands are recorded in [commands] (the blob itself in [blobs]).
  void _loadBlob(EngineCommand c) {
    final data = c.data!;
    final target = c.intArg(0) == 1 ? EditTarget.pending : EditTarget.active;
    final List<EngineCommand> decoded;
    try {
      decoded = decodePatternBlob(data);
    } on FormatException {
      blobsRejected++;
      throw PulseEngineException(c.name, PeResult.invalidArg.value, 'blob');
    }
    blobs.add((target, data));
    final saved = editTarget;
    editTarget = target;
    for (final d in decoded) {
      commands.add(d);
      _apply(d);
    }
    editTarget = saved;
  }

  void _setGlobal(GlobalParam g, double v) {
    if (g.isPatternScoped) {
      _target.globals[g.value] = g.clamp(v);
      if (g == GlobalParam.mfxType) _target.fx[0][0] = g.clamp(v);
      if (g == GlobalParam.fxChain) {
        // Legacy alias (engine: PE_G_FX_CHAIN writes slot 1/2 inputs).
        final (a, b) = FxChain.fromValue(g.clamp(v).toInt()).inputs;
        _target.fx[1][4] = a.toDouble();
        _target.fx[2][4] = b.toDouble();
      }
    } else {
      performanceGlobals[g.value] = g.clamp(v);
      if (g == GlobalParam.mfxOn) fxOn[0] = v >= 0.5;
    }
  }

  void _apply(EngineCommand c) {
    int i(int n) => c.intArg(n);
    double d(int n) => c.doubleArg(n);
    switch (c.name) {
      case 'pe_set_edit_target':
        editTarget = i(0) == 1 ? EditTarget.pending : EditTarget.active;
      case 'pe_commit_pending':
        if (i(0) == CommitMode.now.value) {
          active.copyFrom(pending);
          _commitPending = false;
        } else {
          _commitPending = _playing;
          if (!_playing) active.copyFrom(pending);
        }
      case 'pe_set_part_param':
        final p = PartParam.fromValue(i(1));
        if (p != null) _target.partParams[i(0)][p.value] = p.clamp(d(2));
      case 'pe_set_global_param':
        final g = GlobalParam.fromValue(i(0));
        if (g != null) _setGlobal(g, d(1));
      case 'pe_set_step':
        _target.steps[i(0)][i(1)] = i(2) == 0
            ? null
            : FakeStep(
                notes: <int>[
                  for (var n = 3; n <= 6; n++)
                    if (i(n) >= 0) i(n),
                ],
                velocity: d(7),
                gate: d(8),
                flags: i(2) & 0xffff,
              );
      case 'pe_set_motion':
        final v = d(3);
        _target.motion[i(0)][i(1)][i(2)] = v.isNaN ? null : v;
      case 'pe_clear_motion':
        _target.clearMotion(i(0));
      case 'pe_set_mfx_motion':
        final x = d(2);
        final y = d(3);
        _target.fxMotion[0][i(0)] = (i(1), x.isNaN ? null : x, y.isNaN ? null : y);
      case 'pe_clear_mfx_motion':
        _target.clearFxMotion(0);
      case 'pe_clear_pattern':
        _target.reset();
      case 'pe_set_fx_param':
        final slot = i(0);
        final param = FxParam.fromValue(i(1));
        if (param == null) break;
        if (param == FxParam.on) {
          fxOn[slot] = d(2) >= 0.5;
          if (slot == 0) performanceGlobals[GlobalParam.mfxOn.value] = fxOn[0] ? 1 : 0;
        } else if (param == FxParam.input) {
          final r = d(2).round();
          if (r >= -1 && r < slot) _target.fx[slot][4] = r.toDouble();
        } else {
          final v = param == FxParam.type
              ? d(2).roundToDouble().clamp(0, PeConst.maxTableIndex.toDouble()).toDouble()
              : d(2).clamp(0.0, 1.0).toDouble();
          _target.fx[slot][param.value] = v;
          if (slot == 0 && param == FxParam.type) {
            _target.globals[GlobalParam.mfxType.value] = v;
          }
        }
      case 'pe_set_fx_motion':
        final p1 = d(3);
        final p2 = d(4);
        _target.fxMotion[i(0)][i(1)] = (
          i(2),
          p1.isNaN ? null : p1,
          p2.isNaN ? null : p2,
        );
      case 'pe_clear_fx_motion':
        _target.clearFxMotion(i(0));
      case 'pe_add_timed_event':
        final type = TimedEventType.fromValue(i(1));
        if (type == null) break;
        final list = _target.timedEvents;
        final e = FakeTimedEvent(
          tick: i(0),
          type: type,
          part: i(2),
          param: i(3),
          value: d(4),
          value2: d(5),
        );
        // Stable sorted insertion by tick (engine behaviour).
        var at = list.length;
        while (at > 0 && list[at - 1].tick > e.tick) {
          at--;
        }
        list.insert(at, e);
      case 'pe_clear_timed_events':
        _target.timedEvents.clear();
      case 'pe_play':
        _playing = true;
        _paused = false;
        _loopCount = 0;
        _playStartMicros = _clock.elapsedMicroseconds;
      case 'pe_stop':
        _playing = false;
        _paused = false;
        heldNotes.clear();
        rollHeld.clear();
        if (_commitPending) {
          // Real engine: a waiting commit is applied when stopped.
          active.copyFrom(pending);
          _commitPending = false;
        }
      case 'pe_pause':
        if (_playing) {
          _pausedStep = currentStep;
          _playing = false;
          _paused = true;
          heldNotes.clear();
        }
      case 'pe_resume':
        if (_paused) {
          _paused = false;
          _playing = true;
        } else if (!_playing) {
          _playing = true;
          _loopCount = 0;
          _playStartMicros = _clock.elapsedMicroseconds;
        }
      case 'pe_note_on':
        heldNotes.add((i(0), i(1)));
        _liveLevel[i(0)] = d(2).clamp(0.0, 1.0).toDouble();
        _liveAtMicros[i(0)] = _clock.elapsedMicroseconds;
      case 'pe_note_off':
        if (i(1) == -1) {
          heldNotes.removeWhere((n) => n.$1 == i(0));
        } else {
          heldNotes.remove((i(0), i(1)));
        }
      case 'pe_all_notes_off':
        heldNotes.clear();
      case 'pe_set_step_jump':
      case 'pe_set_step_jump128':
        stepJump = c.stepJumpSteps;
      case 'pe_roll_hold':
        if (i(1) != 0) {
          rollHeld.add(i(0));
        } else {
          rollHeld.remove(i(0));
        }
      case 'pe_ribbon':
        ribbons[i(0)] = (i(1) != 0, d(2), d(3), i(4) != 0);
      case 'pe_pitch_bend':
        pitchBends[i(0)] = d(1).clamp(-12.0, 12.0).toDouble();
      case 'pe_bpm_scan_start':
        _bpmState = BpmScanState.scanning;
        _bpmResult = double.nan;
        _bpmConfidence = 0;
      case 'pe_bpm_scan_cancel':
        if (_bpmState == BpmScanState.scanning) _bpmState = BpmScanState.idle;
      case 'pe_sample_set_points':
        final existing = samples[i(0)];
        if (existing != null) {
          samples[i(0)] = (
            existing.$1,
            SamplePoints(start: i(1), end: i(2), loopStart: i(3), rootNote: i(4)),
          );
        }
      case 'pe_sample_free':
        samples.remove(i(0));
    }
  }

  // ---- test drivers ----

  /// Simulates the end of a pattern loop: increments [loopCount], applies a
  /// waiting `commitPending(atLoopEnd)` and emits a loop-start event.
  void debugCompleteLoop() {
    if (!_playing) return;
    _loopCount++;
    if (_commitPending) {
      active.copyFrom(pending);
      _commitPending = false;
    }
    _events.add(
      OutEvent(
        frame: framesRendered,
        tick: 0,
        typeValue: OutEventType.loopStart.value,
        part: 0,
        note: 0,
        velocity: 0,
        step: 0,
        reserved: _loopCount & 0x7fff,
      ),
    );
  }

  /// Queues [event] for the next [pollEvents].
  void debugEmitEvent(OutEvent event) => _events.add(event);

  /// Queues an arp/ribbon (or sequencer) note event.
  void debugEmitNote(
    int part,
    int note, {
    bool on = true,
    bool arp = true,
    int velocity = 100,
    int step = -1,
    int? tick,
  }) {
    final type = arp
        ? (on ? OutEventType.arpNoteOn : OutEventType.arpNoteOff)
        : (on ? OutEventType.noteOn : OutEventType.noteOff);
    _events.add(
      OutEvent(
        frame: framesRendered,
        tick: tick ?? currentTick,
        typeValue: type.value,
        part: part,
        note: note,
        velocity: on ? velocity : 0,
        step: step,
      ),
    );
  }

  /// Completes a running BPM scan with [debugBpmScanResult].
  void debugCompleteBpmScan() {
    if (_bpmState != BpmScanState.scanning) return;
    final (bpm, conf) = debugBpmScanResult;
    _bpmState = bpm == null ? BpmScanState.failed : BpmScanState.done;
    _bpmResult = bpm ?? double.nan;
    _bpmConfidence = conf;
    _events.add(
      OutEvent(
        frame: framesRendered,
        tick: -1,
        typeValue: OutEventType.bpmScanDone.value,
        part: 0,
        note: 0,
        velocity: 0,
        step: -1,
        reserved: bpm == null ? 0 : 1,
      ),
    );
  }

  // ---- samples / capture ----

  @override
  Future<void> loadSample(
    int slot,
    SampleBuffer buffer,
    SamplePoints points,
  ) async {
    if (slot < 0 || slot >= PeConst.maxSamples || buffer.frames <= 0) {
      throw PulseEngineException('pe_sample_alloc', PeResult.invalidArg.value);
    }
    samples[slot] = (buffer, points.clampTo(buffer.frames));
  }

  @override
  void startCapture(
    CaptureSource source, {
    int channels = 2,
    required int maxFrames,
  }) {
    _captureChannels = channels == 1 ? 1 : 2;
    _captureState = CaptureState.recording;
  }

  @override
  Future<SampleBuffer?> stopCapture() async {
    if (_captureState == CaptureState.idle) return null;
    _captureState = CaptureState.done;
    final r = debugCaptureResult;
    if (r != null) {
      debugCaptureResult = null;
      return r;
    }
    final n = debugCaptureFrames;
    final data = Float32List(n * _captureChannels);
    for (var f = 0; f < n; f++) {
      final v = 0.5 * math.sin(2 * math.pi * 440 * f / sampleRate);
      for (var c = 0; c < _captureChannels; c++) {
        data[f * _captureChannels + c] = v;
      }
    }
    return SampleBuffer(
      data: data,
      channels: _captureChannels,
      sampleRate: sampleRate,
    );
  }

  // ---- recorder tap / preview (optional capabilities) ----

  /// Whether [supportsRecorderTap] reports true (default false: the app uses
  /// the engine capture like on native).
  bool debugRecorderTap = false;

  /// Recorder tap state: null idle, else (source, channels, paused).
  (CaptureSource, int, bool)? debugTap;

  /// Frames the next [tapStop] returns (synthetic sine).
  int debugTapFrames = 9600;

  @override
  bool get supportsRecorderTap => debugRecorderTap;

  @override
  void tapStart(CaptureSource source, {int channels = 2}) {
    debugTap = (source, channels == 1 ? 1 : 2, false);
  }

  @override
  void tapPause(bool paused) {
    final t = debugTap;
    if (t != null) debugTap = (t.$1, t.$2, paused);
  }

  @override
  Future<SampleBuffer?> tapStop() async {
    final t = debugTap;
    debugTap = null;
    if (t == null || debugTapFrames <= 0) return null;
    final ch = t.$2;
    final data = Float32List(debugTapFrames * ch);
    for (var f = 0; f < debugTapFrames; f++) {
      final v = 0.25 * math.sin(2 * math.pi * 220 * f / sampleRate);
      for (var c = 0; c < ch; c++) {
        data[f * ch + c] = v;
      }
    }
    return SampleBuffer(data: data, channels: ch, sampleRate: sampleRate);
  }

  /// Whether [supportsPreview] reports true.
  bool debugPreview = true;

  /// The buffer being previewed and its start offset, or null.
  (SampleBuffer, double)? debugPreviewing;

  /// Position reported by [previewPosition] while previewing.
  double debugPreviewPosition = 0;

  @override
  bool get supportsPreview => debugPreview;

  @override
  Future<void> previewPlay(SampleBuffer audio, {double fromSeconds = 0}) async {
    debugPreviewing = (audio, fromSeconds);
    debugPreviewPosition = fromSeconds;
  }

  @override
  void previewStop() => debugPreviewing = null;

  @override
  double get previewPosition => debugPreviewing == null ? -1 : debugPreviewPosition;

  @override
  void collectGarbage() {}

  @override
  bool get supportsScheduledRender => true;

  @override
  Future<Float32List> renderOffline(
    OfflineRenderJob job, {
    void Function(double progress)? onProgress,
  }) async {
    renderJobs.add(job);
    final ch = job.channels == 4 ? 4 : 2;
    final out = Float32List(job.frames * ch);
    // A quiet 220 Hz tone so exported files are not silent.
    for (var f = 0; f < job.frames; f++) {
      final v = 0.1 * math.sin(2 * math.pi * 220 * f / job.sampleRate);
      out[ch * f] = v;
      out[ch * f + 1] = v;
    }
    onProgress?.call(1);
    return out;
  }

  // ---- ROM ----

  @override
  Future<int> generateRom(int first, int count) async {
    final n = tables.count(PeTable.rom);
    var done = 0;
    for (var i = first; i < first + count && i < n; i++) {
      if (i >= 0 && romGenerated.add(i)) done++;
    }
    return done;
  }

  @override
  bool romReady(int index) => romGenerated.contains(index);

  // ---- readouts ----

  @override
  void poll() {}

  @override
  bool get isPlaying => _playing;

  @override
  TransportState get transportState => _playing
      ? TransportState.playing
      : (_paused ? TransportState.paused : TransportState.stopped);

  int get _length => active
      .global(GlobalParam.length)
      .round()
      .clamp(1, PeConst.maxSteps)
      .toInt();

  double get _stepMicros =>
      Beat.fromValue(active.global(GlobalParam.beat).round()).stepSeconds(
        active.global(GlobalParam.bpm).clamp(20.0, 300.0).toDouble(),
      ) *
      1e6;

  @override
  int get currentStep {
    if (_paused) return debugCurrentStep ?? _pausedStep;
    if (!_playing) return -1;
    final pinned = debugCurrentStep;
    if (pinned != null) return pinned;
    if (!simulateClock) return 0;
    final elapsed = _clock.elapsedMicroseconds - _playStartMicros;
    return (elapsed / _stepMicros).floor() % _length;
  }

  @override
  int get currentTick {
    if (!_playing && !_paused) return -1;
    final pinned = debugCurrentTick;
    if (pinned != null) return pinned;
    final step = currentStep;
    if (step < 0) return -1;
    final beat = Beat.fromValue(active.global(GlobalParam.beat).round());
    final last = active.global(GlobalParam.lastStep).round().clamp(1, 16);
    // Played steps before [step] (hidden steps take no time).
    final played = (step ~/ PeConst.stepsPerBar) * last +
        math.min(step % PeConst.stepsPerBar, last);
    return (played * beat.ticksPerStep).round();
  }

  @override
  int get loopCount {
    if (!_playing) return _loopCount;
    if (simulateClock && debugCurrentStep == null) {
      final elapsed = _clock.elapsedMicroseconds - _playStartMicros;
      return (elapsed / _stepMicros / _length).floor();
    }
    return _loopCount;
  }

  @override
  bool get isCommitPending => _commitPending;

  /// Simulated loop count only advances via [debugCompleteLoop] when the
  /// clock is pinned; with [simulateClock] a waiting commit is applied when
  /// the simulated loop count advances (checked on [poll]-time reads).
  int _lastSimLoop = 0;

  void _maybeSimulatedCommit() {
    if (!simulateClock || debugCurrentStep != null || !_playing) return;
    final l = loopCount;
    if (l != _lastSimLoop) {
      _lastSimLoop = l;
      if (_commitPending) {
        active.copyFrom(pending);
        _commitPending = false;
      }
    }
  }

  @override
  double partLevel(int part) {
    if (part < 0 || part >= PeConst.numParts) return 0;
    _maybeSimulatedCommit();
    final now = _clock.elapsedMicroseconds;
    var level = _decay(_liveLevel[part], now - _liveAtMicros[part]);
    if (_playing && simulateClock && debugCurrentStep == null) {
      final muted = active.part(part, PartParam.mute) >= 0.5;
      final step = active.steps[part][currentStep];
      if (!muted && step != null) {
        final elapsed = now - _playStartMicros;
        final intoStep =
            elapsed - (elapsed / _stepMicros).floor() * _stepMicros;
        level = math.max(level, _decay(step.velocity, intoStep.round()));
      }
    }
    return level;
  }

  static double _decay(double peak, int micros) =>
      peak * math.exp(-micros / 150000.0);

  @override
  double get masterLevel {
    var m = 0.0;
    for (var p = 0; p < PeConst.numParts; p++) {
      m = math.max(m, partLevel(p));
    }
    return m * performanceGlobals[GlobalParam.masterLevel.value];
  }

  @override
  double get inputLevel => _input ? debugInputLevel : 0;

  @override
  double liveParam(int part, PartParam param) {
    if (part < 0 || part >= PeConst.numPartSlots || !param.motion) {
      return double.nan;
    }
    if (part >= PeConst.numParts && param != PartParam.level) {
      return double.nan;
    }
    final base = active.part(part, param);
    final step = currentStep;
    if (step < 0) return base;
    final mode = active.part(part, PartParam.motionSeq).round();
    final forced = param.triggerHold &&
        param != PartParam.mfxSend &&
        param != PartParam.ifxOn;
    if (mode == 0 && !forced && part < PeConst.numParts) return base;
    return active.motion[part][param.value][step] ?? base;
  }

  @override
  double liveGlobal(GlobalParam param) => switch (param) {
    GlobalParam.mfxOn ||
    GlobalParam.mfxX ||
    GlobalParam.mfxY => performanceGlobals[param.value],
    _ => double.nan,
  };

  @override
  double liveFx(int slot, FxParam param) {
    if (slot < 0 || slot >= PeConst.fxSlotsMax) return double.nan;
    if (param == FxParam.on) return fxOn[slot] ? 1 : 0;
    if (param == FxParam.input) return active.fx[slot][4];
    if (slot == 0 && param == FxParam.p1) {
      return performanceGlobals[GlobalParam.mfxX.value];
    }
    if (slot == 0 && param == FxParam.p2) {
      return performanceGlobals[GlobalParam.mfxY.value];
    }
    final step = currentStep;
    if (step >= 0 && param != FxParam.type) {
      final m = active.fxMotion[slot][step];
      final v = param == FxParam.p1 ? m.$2 : m.$3;
      if (v != null) return v;
    }
    return active.fxValue(slot, param);
  }

  @override
  List<OutEvent> pollEvents() {
    if (_events.isEmpty) return const <OutEvent>[];
    final out = List<OutEvent>.of(_events);
    _events.clear();
    return out;
  }

  @override
  int get droppedEvents => 0;

  @override
  BpmScanState get bpmScanState => _bpmState;

  @override
  double get bpmScanResult => _bpmResult;

  @override
  double get bpmScanConfidence => _bpmConfidence;

  @override
  int get captureFrames =>
      _captureState == CaptureState.idle ? 0 : debugCaptureFrames;

  @override
  CaptureState get captureState => _captureState;

  @override
  int get framesRendered =>
      _audio ? (_clock.elapsedMicroseconds * sampleRate ~/ 1000000) : 0;

  @override
  int get droppedCommands => _dropped;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _playing = false;
    _paused = false;
    _audio = false;
  }
}
