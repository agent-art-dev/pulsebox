import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';
import 'session_controller.dart';

/// Event recorder / player: records timestamped performance events
/// (pattern changes, transport, pad notes, knob moves, MFX/arp, tempo,
/// mutes, step jump) and replays them against the session.
///
/// * [startRecording] begins immediately; the current pattern and tempo are
///   stored at t = 0 (and `play` if the transport is running – playback then
///   restarts the pattern from step 1).
/// * [stopRecording] appends an [EventRecording] to the project (persisted;
///   not part of undo).
/// * During [play], knob/tempo/mute events change the *engine* only; the
///   stored pattern is restored ([GrooveboxSession.resyncPattern]) when
///   playback stops.
class EventRecorderController extends SessionController {
  EventRecorderController(super.session, {required this.apply}) {
    session.addEventListener(_onEvent);
    session.addTickListener(_onTick);
  }

  /// Applies one event (wired by `Groovebox` to the other controllers).
  final void Function(PerfEvent event) apply;

  final ValueNotifier<bool> recording = ValueNotifier<bool>(false);

  /// Index of the recording being played, or null.
  final ValueNotifier<int?> playingIndex = ValueNotifier<int?>(null);

  /// Elapsed time of the current recording / playback.
  final ValueNotifier<Duration> position = ValueNotifier<Duration>(Duration.zero);

  final List<PerfEvent> _buffer = <PerfEvent>[];
  int _recStartMs = 0;
  Duration _playStart = Duration.zero;
  int _cursor = 0;
  bool _applying = false;

  @override
  List<Listenable> get dependencies => <Listenable>[session.slices.recordings];

  @override
  Object? selectKey() => session.project.recordings;

  List<EventRecording> get recordings => session.project.recordings;

  // ---- recording ----

  void startRecording() {
    if (recording.value) return;
    stopPlayback();
    _buffer.clear();
    _recStartMs = session.clock().inMilliseconds;
    _buffer
      ..add(PerfEvent(0, PerfEventType.pattern, <num>[session.currentPatternIndex]))
      ..add(PerfEvent(0, PerfEventType.tempo, <num>[session.pattern.bpm]));
    if (session.isPlaying) _buffer.add(const PerfEvent(0, PerfEventType.play));
    recording.value = true;
  }

  /// Stops recording and stores the take. Returns it (null if empty).
  EventRecording? stopRecording({String? name}) {
    if (!recording.value) return null;
    recording.value = false;
    final now = session.clock().inMilliseconds - _recStartMs;
    // Appended in time order already.
    final events = List<PerfEvent>.of(_buffer);
    _buffer.clear();
    position.value = Duration.zero;
    final rec = EventRecording(
      name: name ?? 'EVENT ${(recordings.length + 1).toString().padLeft(2, '0')}',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      events: events,
      lengthMs: now,
    );
    session.updateProject(
      (p) => p.copyWith(recordings: <EventRecording>[...p.recordings, rec]),
    );
    return rec;
  }

  void _onEvent(PerfEvent e) {
    if (!recording.value || _applying) return;
    _buffer.add(e.shifted(-_recStartMs));
  }

  // ---- playback ----

  /// Plays recording [index] from the start.
  void play(int index) {
    if (index < 0 || index >= recordings.length) return;
    if (recording.value) stopRecording();
    stopPlayback();
    _playStart = session.clock();
    _cursor = 0;
    playingIndex.value = index;
  }

  void stopPlayback() {
    if (playingIndex.value == null) return;
    playingIndex.value = null;
    position.value = Duration.zero;
    session.commands
      ..allNotesOff()
      ..setStepJump(const <int>[]);
    session.resyncPattern();
  }

  void _onTick(TickInfo info) {
    if (recording.value) {
      position.value = Duration(
        milliseconds: info.now.inMilliseconds - _recStartMs,
      );
      return;
    }
    final idx = playingIndex.value;
    if (idx == null) return;
    if (idx >= recordings.length) {
      stopPlayback();
      return;
    }
    final rec = recordings[idx];
    final elapsed = info.now - _playStart;
    position.value = elapsed;
    final ms = elapsed.inMilliseconds;
    while (_cursor < rec.events.length && rec.events[_cursor].timeMs <= ms) {
      final e = rec.events[_cursor++];
      _applying = true;
      try {
        apply(e);
      } on Object catch (err) {
        debugPrint('EventRecorder: $e failed: $err');
      } finally {
        _applying = false;
      }
    }
    if (_cursor >= rec.events.length && ms >= rec.lengthMs) stopPlayback();
  }

  // ---- library ----

  void rename(int index, String name) {
    if (index < 0 || index >= recordings.length) return;
    final list = List<EventRecording>.of(recordings);
    list[index] = list[index].copyWith(name: name.trim());
    session.updateProject((p) => p.copyWith(recordings: list));
  }

  void delete(int index) {
    if (index < 0 || index >= recordings.length) return;
    if (playingIndex.value == index) stopPlayback();
    final list = List<EventRecording>.of(recordings)..removeAt(index);
    session.updateProject((p) => p.copyWith(recordings: list));
  }

  /// Default engine-level event application (used by `Groovebox`).
  static void applyToEngine(GrooveboxSession session, PerfEvent e) {
    final c = session.commands;
    switch (e.type) {
      case PerfEventType.partParam:
        final p = PartParam.fromValue(e.intArg(1));
        if (p != null) c.setPartParam(e.intArg(0), p, e.doubleArg(2));
      case PerfEventType.globalParam:
        final g = GlobalParam.fromValue(e.intArg(0));
        if (g != null) c.setGlobalParam(g, e.doubleArg(1));
      case PerfEventType.tempo:
        c.setGlobalParam(GlobalParam.bpm, e.doubleArg(0, 120));
      case PerfEventType.mute:
        c.setPartParam(e.intArg(0), PartParam.mute, e.doubleArg(1));
      case PerfEventType.stepJump:
        c.setStepJump(<int>[for (final a in e.args) a.round()]);
        session.stepJumpActive = e.args.isNotEmpty;
      case PerfEventType.ribbon:
        c.ribbon(
          e.intArg(0),
          touching: e.intArg(1) != 0,
          position: e.doubleArg(2, 0.5),
          slider: e.doubleArg(3, 0.5),
        );
      case PerfEventType.fxParam:
        final f = FxParam.fromValue(e.intArg(1));
        if (f != null) c.setFxParam(e.intArg(0), f, e.doubleArg(2));
      case PerfEventType.rollHold:
        c.rollHold(e.intArg(0), e.intArg(1) != 0);
      case PerfEventType.pitchBend:
        c.pitchBend(e.intArg(0), e.doubleArg(1));
      case PerfEventType.transpose:
        session.setTranspose(e.intArg(0));
      default:
        break;
    }
  }

  @override
  void dispose() {
    session.removeEventListener(_onEvent);
    session.removeTickListener(_onTick);
    recording.dispose();
    playingIndex.dispose();
    position.dispose();
    super.dispose();
  }
}
