import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';
import '../tap_tempo.dart';
import 'session_controller.dart';

/// PLAY / STOP / REC, tempo, metronome and count-in.
///
/// * [toggleTake] is the "● Rec notes" button of the Pads tile (also the
///   ribbon REC and Shift+R): starts playback with a count-in when stopped.
/// * [play] while REC is armed and the metronome mode is Rec 1 / Rec 2
///   plays a 1/2-bar count-in first; recording starts afterwards.
/// * The metronome clicks while playing in mode On, and only while
///   recording (incl. count-in) in the Rec modes.
class TransportController extends SessionController {
  TransportController(super.session) {
    session.addTickListener(_onTick);
    session.recording.addListener(_updateMetronome);
    session.countingIn.addListener(_updateMetronome);
    session.readouts.playing.addListener(_updateMetronome);
  }

  final TapTempo _tapTempo = TapTempo();
  int? _metronomeSent;

  /// Auto BPM scan state (polled from the engine every frame).
  final ValueNotifier<BpmScanState> bpmScanState = ValueNotifier<BpmScanState>(
    BpmScanState.idle,
  );

  /// Result of the last successful scan (null = none / failed).
  final ValueNotifier<double?> bpmScanResult = ValueNotifier<double?>(null);

  /// Beats left in the count-in (e.g. 8..1 for two bars), 0 otherwise.
  final ValueNotifier<int> countInBeats = ValueNotifier<int>(0);

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.bpm,
    session.slices.settings,
    session.slices.undo,
  ];

  @override
  Object? selectKey() => (
    slices.bpm.value,
    slices.settings.value.metronomeMode,
    slices.settings.value.metronomeOnAux,
    slices.settings.value.tempoLock,
    slices.undo.value.canUndo,
    slices.undo.value.canRedo,
  );

  /// True while paused (PLAY/RESUME continues at the position).
  ValueListenable<bool> get paused => session.paused;
  bool get isPaused => session.paused.value;

  /// Live transpose (semitones, synth-kind parts).
  ValueListenable<int> get transpose => session.transpose;

  ValueListenable<bool> get playing => session.readouts.playing;
  ValueListenable<bool> get recording => session.recording;
  ValueListenable<bool> get countingIn => session.countingIn;
  ValueListenable<int> get playhead => session.readouts.playhead;

  bool get isPlaying => session.isPlaying;
  bool get isRecording => session.isRecording;

  /// Current tempo (the locked tempo while TEMPO LOCK is on).
  double get bpm => slices.bpm.value;
  bool get tempoLock => session.settings.tempoLock;
  MetronomeMode get metronomeMode => session.settings.metronomeMode;

  /// Starts playback (with count-in when recording is armed and the
  /// metronome mode asks for it; [minCountInBars] raises it, except in
  /// mode Rec 0 = explicitly no count-in).
  void play({int minCountInBars = 0}) {
    if (isPlaying) return;
    var bars = isRecording ? metronomeMode.countInBars : 0;
    if (isRecording && metronomeMode != MetronomeMode.rec0 && bars < minCountInBars) {
      bars = minCountInBars;
    }
    session.play(countInBars: bars);
    _updateMetronome();
  }

  /// Stops playback; also ends recording.
  void stop() {
    session.stop();
    session.recording.value = false;
    countInBeats.value = 0;
    _updateMetronome();
  }

  void togglePlay() => isPlaying ? stop() : play();

  /// PAUSE: stops the clock and keeps the position.
  void pause() {
    session.pause();
    _updateMetronome();
  }

  /// Continues from the paused position (stopped: [play]).
  void resume() {
    if (!isPaused) {
      play();
      return;
    }
    session.resume();
    _updateMetronome();
  }

  /// PLAY/PAUSE button behaviour: playing → pause, paused/stopped → resume.
  void togglePause() => isPlaying ? pause() : resume();

  /// RESET while playing: restart the pattern from step 1.
  void restart() {
    if (!isPlaying && !isPaused) return;
    session.play();
  }

  /// TEMPO LOCK: pattern changes keep the current tempo.
  void setTempoLock(bool on) => session.setTempoLock(on);

  /// TRANSPOSE −24..24 (synth-kind parts, live, not saved).
  void setTranspose(int semitones) {
    session.setTranspose(semitones);
    session.emit(PerfEventType.transpose, <num>[session.transpose.value]);
  }

  // ---- auto BPM scan ----

  /// Starts the engine's BPM detector on the audio input (opens the input
  /// first). Returns false when the input is unavailable.
  Future<bool> startBpmScan({double seconds = 8}) async {
    if (!session.engine.inputEnabled) {
      try {
        await session.engine.enableInput();
      } on Object catch (e) {
        session.message.value = 'Audio input unavailable: $e';
        return false;
      }
    }
    bpmScanResult.value = null;
    session.commands.bpmScanStart(seconds.clamp(4.0, 16.0).toDouble());
    bpmScanState.value = BpmScanState.scanning;
    return true;
  }

  void cancelBpmScan() {
    session.commands.bpmScanCancel();
    bpmScanState.value = BpmScanState.idle;
  }

  /// Applies the detected tempo (rounded to 0.1). Returns it, or null.
  double? acceptBpmScan() {
    final v = bpmScanResult.value;
    if (v == null) return null;
    setBpm((v * 10).roundToDouble() / 10);
    bpmScanState.value = BpmScanState.idle;
    return v;
  }

  /// Low-level REC: arms (stopped) or starts/ends overdub recording
  /// (playing). The UI uses [toggleTake].
  void toggleRecord() => setRecording(!isRecording);

  /// "● Rec notes" (Pads tile, ribbon REC, Shift+R): one take.
  ///
  /// * Recording → stops recording (transport keeps playing; one undo
  ///   step per take via [setRecording]).
  /// * Playing → overdub starts immediately.
  /// * Paused → recording on, playback resumes at the position.
  /// * Stopped → recording on and playback starts with a count-in of at
  ///   least [minCountInBars] bar(s) (metronome mode Rec 1 / Rec 2 decide
  ///   when longer; Rec 0 = no count-in).
  void toggleTake({int minCountInBars = 1}) {
    if (isRecording) {
      setRecording(false);
      return;
    }
    setRecording(true);
    if (isPlaying) return;
    if (isPaused) {
      resume();
    } else {
      play(minCountInBars: minCountInBars);
    }
  }

  void setRecording(bool on) {
    if (session.recording.value == on) return;
    session.recording.value = on;
    if (!on) session.checkpoint('Record');
    _updateMetronome();
  }

  /// Sets the current pattern's tempo (20..300); with TEMPO LOCK on, sets
  /// the locked tempo instead (patterns keep theirs).
  void setBpm(double bpm) {
    final v = GlobalParam.bpm.clamp(bpm);
    if (tempoLock) {
      session.setLockedBpm(v);
      session.emit(PerfEventType.tempo, <num>[v]);
      notifyListeners();
      return;
    }
    session.commands.setGlobalParam(GlobalParam.bpm, v);
    session.previewBpm(v);
    session.updateCurrentPattern(
      (p) => p.copyWith(bpm: v),
      undoLabel: 'Tempo',
      coalesce: #tempo,
    );
    session.emit(PerfEventType.tempo, <num>[v]);
  }

  /// Gesture id of a BPM drag.
  static const Symbol bpmGesture = #bpm;

  /// Starts a BPM drag (§17.3): call [setBpm] on every move, then
  /// [endBpmGesture] (one undo step, one save).
  void beginBpmGesture() => session.beginGesture(bpmGesture, label: 'Tempo');

  void endBpmGesture() => session.endGesture(bpmGesture);

  void nudgeBpm(double delta) => setBpm(bpm + delta);

  /// Registers a tap; sets the tempo once two taps form a measurement.
  /// Returns the new BPM or null.
  double? tapTempo() {
    final v = _tapTempo.tap(session.clock());
    if (v != null) setBpm((v * 10).roundToDouble() / 10);
    return v;
  }

  void undo() => session.undo();
  void redo() => session.redo();
  bool get canUndo => session.canUndo;
  bool get canRedo => session.canRedo;
  String? get undoLabel => session.undoLabel;
  String? get redoLabel => session.redoLabel;

  void _updateMetronome() {
    if (isDisposed) return;
    final mode = metronomeMode;
    final on = switch (mode) {
      MetronomeMode.off => false,
      MetronomeMode.on => true,
      _ => session.isRecording || session.countingIn.value,
    };
    final value = !on ? 0 : (session.settings.metronomeOnAux ? 2 : 1);
    if (_metronomeSent == value) return;
    _metronomeSent = value;
    session.commands.setGlobalParam(GlobalParam.metronome, value.toDouble());
  }

  void _onTick(TickInfo info) {
    if (session.countingIn.value && info.step >= 0) {
      final remainingSteps = info.lengthSteps - info.step;
      countInBeats.value = (remainingSteps + 3) ~/ 4;
    } else if (countInBeats.value != 0) {
      countInBeats.value = 0;
    }
    // Settings may change the metronome mode at any time.
    _updateMetronome();
    if (bpmScanState.value == BpmScanState.scanning) {
      final st = session.engine.bpmScanState;
      if (st == BpmScanState.done || st == BpmScanState.failed) {
        final r = session.engine.bpmScanResult;
        bpmScanResult.value = (st == BpmScanState.done && r.isFinite) ? r : null;
        bpmScanState.value = st;
      }
    }
  }

  @override
  void dispose() {
    session.removeTickListener(_onTick);
    session.recording.removeListener(_updateMetronome);
    session.countingIn.removeListener(_updateMetronome);
    session.readouts.playing.removeListener(_updateMetronome);
    countInBeats.dispose();
    bpmScanState.dispose();
    bpmScanResult.dispose();
    super.dispose();
  }
}
