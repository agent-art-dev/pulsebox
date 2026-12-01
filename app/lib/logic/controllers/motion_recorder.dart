import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';

final class _Lane {
  _Lane(this.value);
  double value;
  int stepsWritten = 0;
}

/// Motion sequence recording (part knobs and the MFX touch pad).
///
/// While REC is on and the sequencer plays (not during count-in), the first
/// change of a motion-capable knob starts recording that *lane*: the lane is
/// cleared, the part's MOTION SEQ is switched to Smooth if it was Off, and
/// from then on the knob's current value is written at every step the
/// playhead enters. After one full pattern cycle the lane stops recording
/// automatically and the engine plays it back (Smooth: interpolated,
/// Trigger Hold: latched per step – the part's mode decides).
///
/// The MFX touch pad works the same way for on/X/Y (released = off).
/// One undo checkpoint is created per recording pass.
class MotionRecorder {
  MotionRecorder(this.session) {
    session.addTickListener(_onTick);
  }

  final GrooveboxSession session;

  final Map<(int, PartParam), _Lane> _lanes = <(int, PartParam), _Lane>{};
  _Lane? _mfxLane;
  bool _mfxOn = false;
  double _mfxX = 0.5;
  double _mfxY = 0.5;

  /// Lanes currently recording `(part, param)` (for REC indicators on knobs).
  final ValueNotifier<Set<(int, PartParam)>> recordingLanes =
      ValueNotifier<Set<(int, PartParam)>>(<(int, PartParam)>{});

  /// True while the MFX touch pad motion is recording.
  final ValueNotifier<bool> recordingMfx = ValueNotifier<bool>(false);

  /// FX slots 1/2 whose motion is recording (slot 0 = [recordingMfx]).
  final ValueNotifier<Set<int>> recordingFx = ValueNotifier<Set<int>>(<int>{});

  final Map<int, (_Lane, bool, double, double)> _fxLanes =
      <int, (_Lane, bool, double, double)>{};

  /// Whether knob/touch changes are recorded right now.
  bool get canRecord =>
      session.isRecording &&
      session.isPlaying &&
      !session.countingIn.value &&
      session.readouts.playhead.value >= 0;

  /// Called by the part editor after a knob change was applied.
  void knobChanged(int part, PartParam param, double value) {
    if (!param.motion || !canRecord) return;
    final step = session.readouts.playhead.value;
    final key = (part, param);
    var lane = _lanes[key];
    if (lane == null) {
      _beginPass();
      lane = _Lane(value);
      _lanes[key] = lane;
      var enableSmooth = false;
      session.updatePart(part, (p) {
        var next = p.withMotionCleared(param);
        if (next.motionSeqMode == MotionSeqMode.off) {
          enableSmooth = true;
          next = next.withParam(
            PartParam.motionSeq,
            MotionSeqMode.smooth.value.toDouble(),
          );
        }
        return next;
      });
      for (var s = 0; s < PeConst.maxSteps; s++) {
        session.commands.setMotion(part, param, s, null);
      }
      if (enableSmooth) {
        session.commands.setPartParam(
          part,
          PartParam.motionSeq,
          MotionSeqMode.smooth.value.toDouble(),
        );
      }
      lane.stepsWritten = 1;
      recordingLanes.value = Set<(int, PartParam)>.of(_lanes.keys);
    } else {
      lane.value = value;
    }
    _writePart(part, param, step, value);
  }

  /// Called by the performance controller on MFX touch changes.
  void mfxChanged({required bool on, required double x, required double y}) {
    _mfxOn = on;
    _mfxX = x;
    _mfxY = y;
    if (!canRecord) return;
    final step = session.readouts.playhead.value;
    if (_mfxLane == null) {
      if (!on) return; // recording starts with a touch
      _beginPass();
      _mfxLane = _Lane(0)..stepsWritten = 1;
      session.updateCurrentPattern((p) => p.copyWith(mfxMotion: MfxMotion.empty));
      session.commands.clearMfxMotion();
      recordingMfx.value = true;
    }
    _writeMfx(step);
  }

  /// Called on FX slot changes (touch pad on slot 1/2, FX knobs). Slot 0
  /// is the MFX path ([mfxChanged]).
  void fxChanged(int slot, {required bool on, required double p1, required double p2}) {
    if (slot == 0) {
      mfxChanged(on: on, x: p1, y: p2);
      return;
    }
    if (!canRecord) return;
    final step = session.readouts.playhead.value;
    final cur = _fxLanes[slot];
    if (cur == null) {
      _beginPass();
      _fxLanes[slot] = (_Lane(0)..stepsWritten = 1, on, p1, p2);
      session.updateCurrentPattern(
        (p) => p.updateFx(slot, (f) => f.copyWith(motion: MfxMotion.empty)),
      );
      session.commands.clearFxMotion(slot);
      recordingFx.value = Set<int>.of(_fxLanes.keys);
    } else {
      _fxLanes[slot] = (cur.$1, on, p1, p2);
    }
    _writeFx(slot, step);
  }

  void _writeFx(int slot, int step) {
    final l = _fxLanes[slot];
    if (l == null) return;
    session.updateCurrentPattern(
      (p) => p.updateFx(
        slot,
        (f) => f.copyWith(
          motion: f.motion.withPoint(step, on: l.$2, x: l.$3, y: l.$4),
        ),
      ),
    );
    session.commands.setFxMotion(slot, step, on: l.$2, p1: l.$3, p2: l.$4);
  }

  void _beginPass() {
    if (_lanes.isEmpty && _mfxLane == null && _fxLanes.isEmpty) {
      session.checkpoint('Motion record');
    }
  }

  void _writePart(int part, PartParam param, int step, double value) {
    session.updatePart(part, (p) => p.withMotionPoint(param, step, value));
    session.commands.setMotion(part, param, step, value);
  }

  void _writeMfx(int step) {
    session.updateCurrentPattern(
      (p) => p.copyWith(
        mfxMotion: p.mfxMotion.withPoint(step, on: _mfxOn, x: _mfxX, y: _mfxY),
      ),
    );
    session.commands.setMfxMotion(step, on: _mfxOn, x: _mfxX, y: _mfxY);
  }

  void _onTick(TickInfo info) {
    if (_lanes.isEmpty && _mfxLane == null && _fxLanes.isEmpty) return;
    if (!canRecord) {
      stopAll();
      return;
    }
    final length = info.lengthSteps;
    for (final s in info.enteredSteps) {
      final done = <(int, PartParam)>[];
      for (final e in _lanes.entries) {
        if (e.value.stepsWritten >= length) {
          done.add(e.key);
          continue;
        }
        _writePart(e.key.$1, e.key.$2, s, e.value.value);
        e.value.stepsWritten++;
        if (e.value.stepsWritten >= length) done.add(e.key);
      }
      for (final k in done) {
        _lanes.remove(k);
      }
      for (final slot in List<int>.of(_fxLanes.keys)) {
        final l = _fxLanes[slot]!;
        _writeFx(slot, s);
        l.$1.stepsWritten++;
        if (l.$1.stepsWritten >= length) _fxLanes.remove(slot);
      }
      if (recordingFx.value.length != _fxLanes.length) {
        recordingFx.value = Set<int>.of(_fxLanes.keys);
      }
      final m = _mfxLane;
      if (m != null) {
        _writeMfx(s);
        m.stepsWritten++;
        if (m.stepsWritten >= length) {
          _mfxLane = null;
          recordingMfx.value = false;
        }
      }
    }
    recordingLanes.value = Set<(int, PartParam)>.of(_lanes.keys);
  }

  /// Ends all running lanes (REC off / stop).
  void stopAll() {
    _lanes.clear();
    _mfxLane = null;
    _fxLanes.clear();
    recordingLanes.value = <(int, PartParam)>{};
    recordingMfx.value = false;
    recordingFx.value = <int>{};
  }

  void dispose() {
    session.removeTickListener(_onTick);
    recordingLanes.dispose();
    recordingMfx.dispose();
    recordingFx.dispose();
  }
}
