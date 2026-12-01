import 'dart:convert';
import 'dart:math' as math;

import '../../data/models/models.dart';
import '../groovebox.dart';
import 'perf_counters.dart';
import 'perf_stats.dart';

/// Scripted benchmark (ADR-004 R7): BPM drag (2 s at 60 Hz in one gesture),
/// 16 mute toggles, 10 pattern switches, idle 5 s. Reports main-thread ms
/// per action (p50/p95/max), commands, bytes, notifies and rebuilds per
/// scenario. The project is restored afterwards; no save happens during the
/// run.
///
/// On the web `main.dart` exposes it as `globalThis.pulseboxBench.run()`.
class PulseboxBench {
  PulseboxBench(
    this.gb, {
    Future<void> Function(Duration frame)? waitFrame,
    this.driveTicks = false,
    this.frame = const Duration(milliseconds: 16),
    this.idleFrames = 300,
    this.dragFrames = 120,
  }) : _wait = waitFrame ?? ((d) => Future<void>.delayed(d));

  final Groovebox gb;
  final Future<void> Function(Duration) _wait;

  /// Call `session.tick` per frame (tests without a ticker). In the app the
  /// ticker runs anyway; its time is reported as `tickMs`.
  final bool driveTicks;
  final Duration frame;
  final int idleFrames;
  final int dragFrames;

  bool _running = false;

  /// Runs all scenarios; JSON-able result.
  Future<Map<String, Object?>> run() async {
    if (_running) return <String, Object?>{'error': 'already running'};
    _running = true;
    final session = gb.session;
    final repo = session.repository;
    final before = session.project;
    final selected = session.selectedPart;
    repo?.suspendSaves();
    final perf = PerfStats(session, enabled: true);
    final result = <String, Object?>{
      'engine': session.engine.backend.name,
      'patternBlobs': session.usesPatternBlobs,
    };
    try {
      result['bpmDrag'] = await _scenario(perf, dragFrames, (i) {
        if (i == 0) gb.transport.beginBpmGesture();
        final base = before.patterns[before.currentPatternIndex].bpm;
        gb.transport.setBpm(base + 10 * math.sin(i / 10));
        if (i == dragFrames - 1) gb.transport.endBpmGesture();
      });
      result['muteToggles'] = await _scenario(perf, 16, (i) {
        gb.partEditor.toggleMute(i % 8);
      });
      final targets = <int>[
        for (var i = 0; i < Project.patternCount; i++)
          if (!before.isEmptySlot(i)) i,
      ];
      if (targets.length < 2) targets.addAll(<int>[0, 1]);
      result['patternSwitches'] = await _scenario(perf, 10, (i) {
        gb.patterns.select(targets[(i + 1) % targets.length]);
      });
      result['idle'] = await _scenario(perf, idleFrames, null);
    } finally {
      perf.dispose();
      session.replaceProject(before, keepUndo: true);
      session.selectPart(selected);
      repo?.resumeSaves();
      _running = false;
    }
    return result;
  }

  /// Runs [action] once per frame for [frames] frames (null = idle).
  Future<Map<String, Object?>> _scenario(
    PerfStats perf,
    int frames,
    void Function(int i)? action,
  ) async {
    final session = gb.session;
    perf.reset();
    final c0 = PerfCounters.totalCommands;
    final b0 = PerfCounters.totalBytes;
    final n0 = PerfCounters.totalNotifies;
    final r0 = PerfCounters.totalRebuilds;
    final lt0 = perf.longTaskCount;
    final ltMs0 = perf.longTaskTotalMs;
    final actionMs = <double>[];
    final tickMs = <double>[];
    final sw = Stopwatch();
    for (var i = 0; i < frames; i++) {
      if (action != null) {
        sw
          ..reset()
          ..start();
        action(i);
        sw.stop();
        actionMs.add(sw.elapsedMicroseconds / 1000);
      }
      if (driveTicks) session.tick();
      tickMs.add(session.lastTickMicros / 1000);
      await _wait(frame);
    }
    final snap = perf.take();
    return <String, Object?>{
      'frames': frames,
      if (action != null) 'actionMs': PerfDist.of(actionMs).toJson(),
      'tickMs': PerfDist.of(tickMs).toJson(),
      'buildMs': snap.buildMs.toJson(),
      'rasterMs': snap.rasterMs.toJson(),
      'longTasks': perf.longTaskCount - lt0,
      'longTaskMs': perf.longTaskTotalMs - ltMs0,
      'commands': PerfCounters.totalCommands - c0,
      'bytes': PerfCounters.totalBytes - b0,
      'notifies': PerfCounters.totalNotifies - n0,
      'rebuilds': PerfCounters.totalRebuilds - r0,
    };
  }

  /// [run] as a JSON string.
  Future<String> runJson() async => jsonEncode(await run());
}
