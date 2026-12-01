import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../platform/perf_platform.dart' as platform;
import '../groovebox_session.dart';
import 'perf_counters.dart';

/// Distribution of a per-frame value (ms or counts).
@immutable
final class PerfDist {
  const PerfDist(this.p50, this.p95, this.max, this.avg);

  static const PerfDist zero = PerfDist(0, 0, 0, 0);

  final double p50;
  final double p95;
  final double max;
  final double avg;

  static PerfDist of(Iterable<double> values) {
    final v = values.toList()..sort();
    if (v.isEmpty) return zero;
    double at(double q) => v[math.min(v.length - 1, (q * v.length).floor())];
    final sum = v.fold<double>(0, (a, b) => a + b);
    return PerfDist(at(0.5), at(0.95), v.last, sum / v.length);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'p50': _r(p50),
    'p95': _r(p95),
    'max': _r(max),
    'avg': _r(avg),
  };

  static double _r(double v) => (v * 1000).roundToDouble() / 1000;

  @override
  String toString() =>
      'p50 ${p50.toStringAsFixed(2)} p95 ${p95.toStringAsFixed(2)} '
      'max ${max.toStringAsFixed(2)}';
}

/// One overlay sample (window of the last ~4 s).
@immutable
final class PerfSnapshot {
  const PerfSnapshot({
    this.frames = 0,
    this.buildMs = PerfDist.zero,
    this.rasterMs = PerfDist.zero,
    this.tickMs = PerfDist.zero,
    this.longTasks = 0,
    this.longTaskMs = 0,
    this.commandsPerFrame = PerfDist.zero,
    this.bytesPerFrame = PerfDist.zero,
    this.notifiesPerFrame = PerfDist.zero,
    this.rebuildsPerFrame = PerfDist.zero,
    this.saves = 0,
    this.lastSaveMs = 0,
    this.maxSaveMs = 0,
    this.droppedCommands = 0,
    this.underruns = 0,
    this.workletMaxMs = double.nan,
    this.transport = 'unknown',
  });

  static const PerfSnapshot empty = PerfSnapshot();

  final int frames;
  final PerfDist buildMs;
  final PerfDist rasterMs;
  final PerfDist tickMs;
  final int longTasks;
  final double longTaskMs;
  final PerfDist commandsPerFrame;
  final PerfDist bytesPerFrame;
  final PerfDist notifiesPerFrame;
  final PerfDist rebuildsPerFrame;
  final int saves;
  final double lastSaveMs;
  final double maxSaveMs;
  final int droppedCommands;

  /// Audio underruns reported by the worklet (0 if unknown).
  final int underruns;

  /// Worklet: max `process()` ms in the last second (NaN if unknown).
  final double workletMaxMs;
  final String transport;

  Map<String, Object?> toJson() => <String, Object?>{
    'frames': frames,
    'buildMs': buildMs.toJson(),
    'rasterMs': rasterMs.toJson(),
    'tickMs': tickMs.toJson(),
    'longTasks': longTasks,
    'longTaskMs': longTaskMs,
    'commandsPerFrame': commandsPerFrame.toJson(),
    'bytesPerFrame': bytesPerFrame.toJson(),
    'notifiesPerFrame': notifiesPerFrame.toJson(),
    'rebuildsPerFrame': rebuildsPerFrame.toJson(),
    'saves': saves,
    'lastSaveMs': lastSaveMs,
    'maxSaveMs': maxSaveMs,
    'droppedCommands': droppedCommands,
    'underruns': underruns,
    'workletMaxMs': workletMaxMs.isNaN ? null : workletMaxMs,
    'transport': transport,
  };
}

/// Fixed-size ring of doubles.
final class _Ring {
  _Ring(this.capacity) : _v = Float64List(capacity);
  final int capacity;
  final Float64List _v;
  int _n = 0;
  int _i = 0;

  void add(double x) {
    _v[_i] = x;
    _i = (_i + 1) % capacity;
    if (_n < capacity) _n++;
  }

  Iterable<double> get values sync* {
    for (var k = 0; k < _n; k++) {
      yield _v[k];
    }
  }

  void clear() {
    _n = 0;
    _i = 0;
  }
}

/// Performance instrumentation (ADR-004 R7): frame build/raster times,
/// long tasks (web), commands/bytes/notifies/rebuilds per frame, session
/// tick time and save durations, as a [ValueListenable] for an overlay.
class PerfStats {
  PerfStats(this.session, {bool enabled = false}) {
    this.enabled = enabled;
  }

  final GrooveboxSession session;

  static const int _window = 240;

  final ValueNotifier<PerfSnapshot> _snapshot = ValueNotifier<PerfSnapshot>(
    PerfSnapshot.empty,
  );

  /// Updated ≤ 2×/s while [enabled].
  ValueListenable<PerfSnapshot> get snapshot => _snapshot;

  final _Ring _build = _Ring(_window);
  final _Ring _raster = _Ring(_window);
  final _Ring _tick = _Ring(_window);
  final _Ring _commands = _Ring(_window);
  final _Ring _bytes = _Ring(_window);
  final _Ring _notifies = _Ring(_window);
  final _Ring _rebuilds = _Ring(_window);
  int _frames = 0;
  int _longTasks = 0;
  double _longTaskMs = 0;
  double _maxSaveMs = 0;
  int _sinceSnapshot = 0;
  bool _enabled = false;
  bool _timingsAttached = false;
  bool _longTaskObserver = false;

  /// Counts a widget rebuild (call from `build` in debug overlays).
  static void countRebuild([String? tag]) => PerfCounters.rebuild();

  bool get enabled => _enabled;

  set enabled(bool on) {
    if (on == _enabled) return;
    _enabled = on;
    if (on) {
      PerfCounters.takeFrame();
      session.addTickListener(_onTick);
      try {
        SchedulerBinding.instance.addTimingsCallback(_onTimings);
        _timingsAttached = true;
      } on Object {
        _timingsAttached = false; // no binding (pure VM tests)
      }
      if (!_longTaskObserver) {
        _longTaskObserver = platform.observeLongTasks(_onLongTask);
      }
      session.repository?.lastSaveDuration.addListener(_onSave);
    } else {
      session.removeTickListener(_onTick);
      if (_timingsAttached) {
        SchedulerBinding.instance.removeTimingsCallback(_onTimings);
        _timingsAttached = false;
      }
      session.repository?.lastSaveDuration.removeListener(_onSave);
    }
  }

  void _onLongTask(double ms) {
    if (!_enabled) return;
    _longTasks++;
    _longTaskMs += ms;
  }

  void _onSave() {
    final d = session.repository?.lastSaveDuration.value;
    if (d == null) return;
    final ms = d.inMicroseconds / 1000;
    if (ms > _maxSaveMs) _maxSaveMs = ms;
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _build.add(t.buildDuration.inMicroseconds / 1000);
      _raster.add(t.rasterDuration.inMicroseconds / 1000);
    }
  }

  void _onTick(TickInfo info) => sampleFrame();

  /// Samples the per-frame counters (called once per session tick while
  /// enabled; public for the benchmark).
  void sampleFrame() {
    final (n, r, c, b) = PerfCounters.takeFrame();
    _frames++;
    _notifies.add(n.toDouble());
    _rebuilds.add(r.toDouble());
    _commands.add(c.toDouble());
    _bytes.add(b.toDouble());
    _tick.add(session.lastTickMicros / 1000);
    if (++_sinceSnapshot >= 30) {
      _sinceSnapshot = 0;
      _snapshot.value = take();
    }
  }

  /// Current window as a snapshot.
  PerfSnapshot take() {
    final e = session.engine;
    // EngineWire is not a subtype of AudioEngine, so `is` cannot promote.
    final wire = e is EngineWire ? e as EngineWire : null;
    final ro = wire?.readout;
    final repo = session.repository;
    return PerfSnapshot(
      frames: _frames,
      buildMs: PerfDist.of(_build.values),
      rasterMs: PerfDist.of(_raster.values),
      tickMs: PerfDist.of(_tick.values),
      longTasks: _longTasks,
      longTaskMs: _longTaskMs,
      commandsPerFrame: PerfDist.of(_commands.values),
      bytesPerFrame: PerfDist.of(_bytes.values),
      notifiesPerFrame: PerfDist.of(_notifies.values),
      rebuildsPerFrame: PerfDist.of(_rebuilds.values),
      saves: repo?.savesCompleted ?? 0,
      lastSaveMs: (repo?.lastSaveDuration.value?.inMicroseconds ?? 0) / 1000,
      maxSaveMs: _maxSaveMs,
      droppedCommands: e.droppedCommands,
      workletMaxMs: ro?.hostMaxProcessMs ?? double.nan,
      transport: wire?.transportName ?? 'legacy',
    );
  }

  void reset() {
    for (final r in <_Ring>[
      _build,
      _raster,
      _tick,
      _commands,
      _bytes,
      _notifies,
      _rebuilds,
    ]) {
      r.clear();
    }
    _frames = 0;
    _longTasks = 0;
    _longTaskMs = 0;
    _maxSaveMs = 0;
    PerfCounters.takeFrame();
  }

  /// Long tasks observed so far (web; for the benchmark).
  int get longTaskCount => _longTasks;
  double get longTaskTotalMs => _longTaskMs;

  void dispose() {
    enabled = false;
    _snapshot.dispose();
  }
}
