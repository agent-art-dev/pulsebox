import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';

final class _Held {
  _Held(this.step, this.at);
  final int step;
  final Duration at;
}

/// Realtime recording of played notes into the sequence.
///
/// Active while REC is on, the sequencer plays and no count-in runs.
/// Note-ons are quantized to the engine step grid (nearest step when
/// `GlobalSettings.recordQuantize`, else the current step) – the grid is the
/// pattern's BEAT (16th, 32nd, 8th/16th triplets) because steps *are* the
/// beat subdivision. Notes landing on the same step in the same loop pass
/// form a chord (max 4); a step recorded in an earlier pass is replaced.
/// Note-offs set the gate (v3: in steps, so a note held for 2.5 steps is
/// one step with gate 2.5 – legato into notes starting while it is held).
/// Drum parts record on/velocity only. Arp / ribbon notes reported by the
/// engine ([recordEngineNote]) are written at the step the engine played.
class LiveRecorder {
  LiveRecorder(this.session) {
    session.recording.addListener(_onRecordingChanged);
    session.addTickListener(_onTick);
  }

  void _onTick(TickInfo info) {
    for (final e in info.outEvents) {
      if (e.isArp) recordEngineNote(e);
    }
    final at = _flashAt;
    if (at != null && session.clock() - at >= flashDuration) _clearFlash();
  }

  /// How long a freshly recorded step stays in [lastRecorded].
  static const Duration flashDuration = Duration(milliseconds: 250);

  /// (part, step) of the note just recorded – the Steps tile flashes that
  /// cell; null again after [flashDuration] (cleared on the tick).
  final ValueNotifier<(int, int)?> lastRecorded = ValueNotifier<(int, int)?>(null);
  Duration? _flashAt;

  /// Notes recorded in the current take (reset when recording starts).
  final ValueNotifier<int> takeNotes = ValueNotifier<int>(0);

  void _flash(int part, int step) {
    _flashAt = session.clock();
    lastRecorded.value = (part, step);
    takeNotes.value++;
    // Trigger mode records each pad into its own part: let the Steps /
    // Sound tiles follow, so the freshly recorded notes are visible.
    if (part != session.selectedPart) session.selectPart(part);
  }

  void _clearFlash() {
    _flashAt = null;
    lastRecorded.value = null;
  }

  final GrooveboxSession session;

  final Map<(int, int), _Held> _held = <(int, int), _Held>{};

  /// (part, step) -> loop count when written (chord merging per pass).
  final Map<(int, int), int> _written = <(int, int), int>{};
  bool _checkpointed = false;

  /// Extra latency compensation in ms (subtracted from note times), for
  /// outputs with noticeable latency. 0 by default.
  int latencyCompensationMs = 0;

  bool get isActive =>
      session.isRecording &&
      session.isPlaying &&
      !session.countingIn.value &&
      session.readouts.playhead.value >= 0;

  void _onRecordingChanged() {
    if (session.isRecording) takeNotes.value = 0;
    if (!session.isRecording) {
      _checkpointed = false;
      _written.clear();
      _held.clear();
      _arpOn.clear();
      _clearFlash();
    }
  }

  /// The step a note played at [now] is recorded on.
  int quantizedStep(Duration now) {
    final step = session.readouts.playhead.value;
    if (step < 0) return 0;
    final len = session.engineLengthSteps;
    final t = now - Duration(milliseconds: latencyCompensationMs);
    final phase = session.stepPhase(t);
    if (session.settings.recordQuantize && phase >= 0.5) {
      return nextPlayable(step, len);
    }
    return step;
  }

  /// The playable step after [step] (skips steps past LAST STEP, wraps).
  int nextPlayable(int step, int len) {
    final l = len <= 0 ? PeConst.maxSteps : len;
    final last = session.countingIn.value ? 16 : session.playingPattern.lastStep;
    var s = step;
    for (var i = 0; i < l; i++) {
      s = (s + 1) % l;
      if (s % PeConst.stepsPerBar < last) return s;
    }
    return (step + 1) % l;
  }

  bool _isDrum(int part) => session.tables
      .oscCategoryOf(session.pattern.parts[part].oscType)
      .isDrum;

  /// Records a note-on. Returns the step written, or null when not
  /// recording.
  int? noteOn(int part, int note, double velocity, {Duration? at}) {
    if (!isActive) return null;
    final now = at ?? session.clock();
    final step = quantizedStep(now);
    if (!_checkpointed) {
      session.checkpoint('Live record');
      _checkpointed = true;
    }
    final loop = session.readouts.loopCount.value;
    final cur = session.pattern.parts[part].steps[step];
    final samePass = _written[(part, step)] == loop && cur.on;
    final SeqStep next;
    if (_isDrum(part) || session.pattern.parts[part].kind == PartKind.drum) {
      next = SeqStep.withNotes(
        const <int>[60],
        velocity: samePass && cur.velocity > velocity ? cur.velocity : velocity,
      );
    } else if (samePass) {
      next = cur.notes.contains(note) || cur.notes.length >= PeConst.notesPerStep
          ? cur
          : cur.copyWith(notes: <int>[...cur.notes, note]);
    } else {
      next = SeqStep.withNotes(<int>[note], velocity: velocity);
    }
    _written[(part, step)] = loop;
    _write(part, step, next);
    _held[(part, note)] = _Held(step, now);
    _flash(part, step);
    return step;
  }

  /// Records a note-off: sets the gate in steps (v3; up to the pattern's
  /// played length).
  void noteOff(int part, int note, {Duration? at}) {
    final held = _held.remove((part, note));
    if (held == null || _isDrum(part)) return;
    final now = at ?? session.clock();
    final stepUs = session.stepDuration.inMicroseconds;
    if (stepUs <= 0) return;
    final steps = (now - held.at).inMicroseconds / stepUs;
    final first = session.pattern.parts[part].steps[held.step];
    if (!first.on) return;
    final maxGate = session.pattern.playedSteps.toDouble();
    final gate = steps < 1.0
        ? steps.clamp(0.1, 0.99).toDouble()
        : steps.clamp(1.0, maxGate < 1 ? 1.0 : maxGate).toDouble();
    _write(part, held.step, first.copyWith(gate: (gate * 100).round() / 100));
  }

  /// Writes an arp / ribbon note reported by the engine (`pe_poll_events`,
  /// types 2/3) into the sequence while recording. The step is derived from
  /// the event's loop tick; the gate is set from the matching note-off.
  void recordEngineNote(OutEvent e) {
    if (!isActive || !e.isArp) return;
    final part = e.part;
    if (part < 0 || part >= PeConst.numParts) return;
    final pat = session.playingPattern;
    if (e.isNoteOn) {
      final step = _stepOfTick(pat, e.tick);
      if (step == null) return;
      if (!_checkpointed) {
        session.checkpoint('Live record');
        _checkpointed = true;
      }
      final drum = _isDrum(part) || pat.parts[part].kind == PartKind.drum;
      final cur = session.pattern.parts[part].steps[step];
      final loop = session.readouts.loopCount.value;
      final samePass = _written[(part, step)] == loop && cur.on && !drum;
      final SeqStep next;
      if (samePass) {
        next = cur.notes.contains(e.note) || cur.notes.length >= PeConst.notesPerStep
            ? cur
            : cur.copyWith(notes: <int>[...cur.notes, e.note]);
      } else {
        next = SeqStep.withNotes(<int>[drum ? 60 : e.note], velocity: e.velocity01);
      }
      _written[(part, step)] = loop;
      _arpOn[(part, e.note)] = (step, e.tick);
      _write(part, step, next);
      _flash(part, step);
    } else {
      final on = _arpOn.remove((part, e.note));
      if (on == null || e.tick < 0) return;
      final ticksPerStep = pat.beat.ticksPerStep;
      var ticks = e.tick - on.$2;
      if (ticks < 0) ticks += pat.loopTicks;
      final gate = (ticks / ticksPerStep).clamp(SeqStep.minGate, 0.99).toDouble();
      final cur = session.pattern.parts[part].steps[on.$1];
      if (cur.on) _write(part, on.$1, cur.copyWith(gate: gate));
    }
  }

  final Map<(int, int), (int, int)> _arpOn = <(int, int), (int, int)>{};

  /// Nearest playable step of loop [tick] in [pat].
  int? _stepOfTick(GroovePattern pat, int tick) {
    if (tick < 0) return null;
    final tps = pat.beat.ticksPerStep;
    final played = pat.playableSteps;
    if (played.isEmpty) return null;
    var idx = (tick / tps).round();
    if (idx >= played.length) idx = 0;
    return played[idx];
  }

  void _write(int part, int step, SeqStep value) {
    session.updatePart(part, (p) {
      var n = p.withStep(step, value);
      if (value.notes.isNotEmpty) n = n.copyWith(lastNote: value.notes.first);
      return n;
    });
    value.sendTo(session.commands, part, step);
  }

  /// Part Erase: clears [part]'s step [step] (used while the erase pad is
  /// held during playback).
  void erase(int part, int step) {
    final cur = session.pattern.parts[part].steps[step];
    if (!cur.on) return;
    if (!_checkpointed) {
      session.checkpoint('Erase');
      _checkpointed = true;
    }
    _write(part, step, SeqStep.off);
  }

  void dispose() {
    session.recording.removeListener(_onRecordingChanged);
    session.removeTickListener(_onTick);
    lastRecorded.dispose();
    takeNotes.dispose();
  }
}
