import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

/// Part and master levels, updated per frame. A single [ChangeNotifier] so a
/// meter row rebuilds once per frame (only when a value moved noticeably).
final class LevelMeters extends ChangeNotifier {
  final List<double> _parts = List<double>.filled(PeConst.numParts, 0);
  double _master = 0;

  static const double _epsilon = 0.01;

  /// Level of part 0..15, 0..1.
  double operator [](int part) => _parts[part];
  double get master => _master;

  void update(AudioEngine engine) {
    var changed = false;
    for (var p = 0; p < PeConst.numParts; p++) {
      final v = engine.partLevel(p);
      if ((v - _parts[p]).abs() > _epsilon || (v == 0 && _parts[p] != 0)) {
        _parts[p] = v;
        changed = true;
      }
    }
    final m = engine.masterLevel;
    if ((m - _master).abs() > _epsilon || (m == 0 && _master != 0)) {
      _master = m;
      changed = true;
    }
    if (changed) notifyListeners();
  }
}

/// Live MFX state as reported by the engine (motion applied).
typedef MfxLive = ({bool on, double x, double y});

/// Fine-grained per-frame readouts. Every member is its own notifier so the
/// UI never rebuilds wholesale; [GrooveboxSession.tick] updates them.
final class EngineReadouts {
  EngineReadouts();

  /// Step currently sounding (0..63), -1 when stopped.
  final ValueNotifier<int> playhead = ValueNotifier<int>(-1);

  /// Engine transport state.
  final ValueNotifier<bool> playing = ValueNotifier<bool>(false);

  /// Completed loops since play.
  final ValueNotifier<int> loopCount = ValueNotifier<int>(0);

  final LevelMeters levels = LevelMeters();

  /// Audio input level 0..1 (when the input is enabled).
  final ValueNotifier<double> inputLevel = ValueNotifier<double>(0);

  /// Frames captured so far while sampling.
  final ValueNotifier<int> captureFrames = ValueNotifier<int>(0);
  final ValueNotifier<CaptureState> captureState = ValueNotifier<CaptureState>(
    CaptureState.idle,
  );

  /// Effective MFX on/X/Y (incl. MFX motion playback).
  final ValueNotifier<MfxLive> mfx = ValueNotifier<MfxLive>((
    on: false,
    x: 0.5,
    y: 0.5,
  ));

  /// Commands dropped by the engine (diagnostics).
  final ValueNotifier<int> droppedCommands = ValueNotifier<int>(0);

  final Map<(int, PartParam), ValueNotifier<double?>> _live =
      <(int, PartParam), ValueNotifier<double?>>{};

  /// Effective (motion-applied) value of a motion-capable [param] of [part],
  /// for knob animation. null = engine reports no value (use the model
  /// value). Notifiers are created lazily and only updated while they have
  /// listeners.
  ValueListenable<double?> liveParam(int part, PartParam param) =>
      _live.putIfAbsent((part, param), () => _LiveNotifier(null));

  /// (part, param) pairs whose [liveParam] notifier has listeners.
  Iterable<(int, PartParam)> listenedLiveParams() sync* {
    for (final e in _live.entries) {
      if ((e.value as _LiveNotifier).hasListenersPublic) yield e.key;
    }
  }

  void update(AudioEngine engine, {required bool playing}) {
    this.playing.value = playing;
    playhead.value = playing ? engine.currentStep : -1;
    loopCount.value = engine.loopCount;
    levels.update(engine);
    final input = engine.inputEnabled ? engine.inputLevel : 0.0;
    if ((input - inputLevel.value).abs() > 0.01 || input == 0) {
      inputLevel.value = input;
    }
    captureState.value = engine.captureState;
    captureFrames.value = engine.captureFrames;
    final on = engine.liveGlobal(GlobalParam.mfxOn);
    final x = engine.liveGlobal(GlobalParam.mfxX);
    final y = engine.liveGlobal(GlobalParam.mfxY);
    if (!on.isNaN || !x.isNaN || !y.isNaN) {
      mfx.value = (
        on: !on.isNaN && on >= 0.5,
        x: x.isNaN ? mfx.value.x : x,
        y: y.isNaN ? mfx.value.y : y,
      );
    }
    droppedCommands.value = engine.droppedCommands;
    for (final e in _live.entries) {
      final n = e.value as _LiveNotifier;
      if (!n.hasListenersPublic) continue;
      final v = engine.liveParam(e.key.$1, e.key.$2);
      n.value = v.isNaN ? null : _quantize(v);
    }
  }

  /// Avoids notifying for sub-visible changes.
  static double _quantize(double v) => (v * 1000).roundToDouble() / 1000;

  void dispose() {
    playhead.dispose();
    playing.dispose();
    loopCount.dispose();
    levels.dispose();
    inputLevel.dispose();
    captureFrames.dispose();
    captureState.dispose();
    mfx.dispose();
    droppedCommands.dispose();
    for (final n in _live.values) {
      n.dispose();
    }
  }
}

final class _LiveNotifier extends ValueNotifier<double?> {
  _LiveNotifier(super.value);

  bool get hasListenersPublic => hasListeners;
}
