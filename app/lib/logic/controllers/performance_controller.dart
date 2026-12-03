import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';
import 'fx_controller.dart';
import 'live_recorder.dart';
import 'motion_recorder.dart';
import 'part_editor_controller.dart';
import 'pattern_controller.dart';
import 'sequencer_controller.dart';
import 'session_controller.dart';

/// What the 16 pads do.
enum PadMode {
  /// Pad n plays (and selects) part n.
  trigger('TRIGGER'),

  /// Pads toggle the steps of the selected part in the selected bar.
  sequencer('SEQUENCER'),

  /// Pads play 16 consecutive notes of KEY/SCALE on the selected part.
  keyboard('KEYBOARD'),

  /// Pads play diatonic chords (CHORD SET) on the selected part.
  chord('CHORD'),

  /// Held pads loop the corresponding steps of the selected bar.
  stepJump('STEP JUMP'),

  /// Pads select patterns from the current pattern-set group.
  patternSet('PATTERN SET');

  const PadMode(this.label);
  final String label;
}

/// What the XY touch pad does.
enum TouchPadMode {
  /// Master effect: X/Y = effect parameters, touch = effect on.
  mfx('MASTER FX'),

  /// X = note of KEY/SCALE over the touch-scale range, Y = cutoff.
  touchScale('TOUCH SCALE'),

  /// Gate arpeggiator for held pad notes: X = rate, Y = gate length.
  gateArp('GATE ARP');

  const TouchPadMode(this.label);
  final String label;
}

/// Display state of one pad (computed for the current mode).
@immutable
final class PadState {
  const PadState({
    required this.label,
    this.sublabel = '',
    this.lit = false,
    this.held = false,
    this.dimmed = false,
  });

  /// Main label (part name, note name, chord degree, step number...).
  final String label;

  /// Secondary label (e.g. chord notes, pattern number).
  final String sublabel;

  /// LED on (step set, part selected, current pattern, unmuted...).
  final bool lit;

  /// Pad currently pressed.
  final bool held;

  /// Pad has no function (empty pattern-set slot, step beyond length).
  final bool dimmed;
}

/// Live performance: pad modes, part mute / part erase, octave, pattern-set
/// group, touch pad (MFX / touch scale / gate arp), live recording of notes.
class PerformanceController extends SessionController {
  PerformanceController(
    super.session, {
    required this.live,
    required this.motion,
    required this.partEditor,
    required this.sequencer,
    required this.patterns,
  }) {
    session.addTickListener(_onTick);
  }

  final LiveRecorder live;
  final MotionRecorder motion;
  final PartEditorController partEditor;
  final SequencerController sequencer;
  final PatternController patterns;

  PadMode _mode = PadMode.trigger;
  TouchPadMode _touchMode = TouchPadMode.mfx;
  bool _partMute = false;
  bool _partErase = false;
  bool _partSolo = false;
  int _touchFxSlot = 0;
  final Set<int> _rollHeld = <int>{};

  /// FX slot controller (wired by `Groovebox`); used when the touch pad
  /// targets FX slot 1/2.
  FxController? fx;
  int _octave = 0;
  int _group = 0;

  /// Velocity used by pads when the UI passes none.
  double defaultVelocity = 0.9;

  /// Pads currently held.
  final ValueNotifier<Set<int>> heldPads = ValueNotifier<Set<int>>(<int>{});

  /// Normalized (0..1, y up = 1) touch position while touched, else null.
  final ValueNotifier<Offset?> touchPosition = ValueNotifier<Offset?>(null);

  /// Note currently sounding from touch scale, else null.
  final ValueNotifier<int?> touchNote = ValueNotifier<int?>(null);

  final Map<int, (int, List<int>)> _padNotes = <int, (int, List<int>)>{};
  final Set<int> _eraseParts = <int>{};
  final Set<int> _jumpSteps = <int>{};

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.selectedPart,
    session.slices.currentPatternIndex,
    session.slices.patternSettings,
    session.slices.partNames,
    session.slices.mutes,
    ...session.slices.allPartSteps,
    session.slices.patternSets,
    session.slices.patternList,
    session.slices.settings,
    session.soloParts,
  ];

  @override
  Object? selectKey() {
    final sel = slices.selectedPart.value;
    return (
      sel,
      slices.currentPatternIndex.value,
      slices.patternSettings.version,
      slices.partNames.version,
      slices.mutes.version,
      slices.stepsVersion(sel),
      slices.patternSets.version,
      slices.patternList.version,
      slices.settings.value.touchScaleRange,
      session.soloParts.value,
    );
  }

  // ---- v3: solo, roll hold, bend, touch FX slot ----

  /// PART SOLO: pads toggle solos (overrides [padMode] while on, like
  /// [partMute]).
  bool get partSolo => _partSolo;

  void setPartSolo(bool on) {
    _releaseAll();
    _partSolo = on;
    if (on) {
      _partMute = false;
      _partErase = false;
    }
    notifyListeners();
  }

  void togglePartSolo() => setPartSolo(!_partSolo);

  /// Soloed parts (multiple solo).
  Set<int> get soloParts => session.soloParts.value;
  bool isSoloed(int part) => session.soloParts.value.contains(part);

  void setSolo(int part, bool on) {
    session.setSolo(part, on);
    _emitMutes();
  }

  void toggleSolo(int part) => setSolo(part, !isSoloed(part));

  /// SOLO release: clears every solo.
  void clearSolo() {
    session.clearSolo();
    _emitMutes();
  }

  void _emitMutes() {
    final m = session.effectiveMutes(session.pattern);
    for (var i = 0; i < m.length; i++) {
      session.emit(PerfEventType.mute, <num>[i, m[i] ? 1 : 0]);
    }
  }

  /// Parts with a held manual roll.
  Set<int> get rollHeld => Set<int>.unmodifiable(_rollHeld);

  /// Manual roll of [part] while held (PE roll hold at the part's base
  /// note). While REC is on, the steps passed are written into the part's
  /// roll lane.
  void rollHold(int part, bool on) {
    if (part < 0 || part >= PeConst.numParts) return;
    if (on ? !_rollHeld.add(part) : !_rollHeld.remove(part)) return;
    session.commands.rollHold(part, on);
    session.emit(PerfEventType.rollHold, <num>[part, on ? 1 : 0]);
    if (on && live.isActive) {
      _writeRoll(part, session.readouts.playhead.value);
    }
    notifyListeners();
  }

  /// FILL (v3.1): while on, steps with the FILL condition play and !FILL
  /// steps rest. Momentary (hold) or latched from the UI.
  final ValueNotifier<bool> fill = ValueNotifier<bool>(false);

  void setFill(bool on) {
    if (fill.value == on) return;
    fill.value = on;
    session.commands.setGlobalParam(GlobalParam.fill, on ? 1 : 0);
  }

  void _writeRoll(int part, int step) {
    if (step < 0) return;
    session.updatePart(part, (x) => x.withMotionPoint(PartParam.roll, step, 1));
    session.commands.setMotion(part, PartParam.roll, step, 1);
  }

  /// Pitch bend of [part] in semitones (−12..12, not drum-kind parts).
  void pitchBend(int part, double semitones) {
    final v = semitones.clamp(-12.0, 12.0).toDouble();
    session.commands.pitchBend(part, v);
    session.emit(PerfEventType.pitchBend, <num>[part, v]);
  }

  /// FX slot the touch pad drives in [TouchPadMode.mfx] (0 = master FX).
  /// Clamped to the current pattern's slots (dynamic FX slots: a removed
  /// slot falls back to the last one).
  int get touchFxSlot => _touchFxSlot.clamp(0, _pattern.fx.length - 1).toInt();

  /// Any existing slot 0..[GroovePattern.fxSlotCount]-1 (dynamic FX slots).
  void setTouchFxSlot(int slot) {
    final s = slot.clamp(0, _pattern.fx.length - 1).toInt();
    if (s == _touchFxSlot) return;
    touchUp();
    _touchFxSlot = s;
    notifyListeners();
  }

  // ---- modes ----

  PadMode get padMode => _mode;
  TouchPadMode get touchMode => _touchMode;

  /// PART MUTE: pads toggle part mutes (overrides [padMode] while on).
  bool get partMute => _partMute;

  /// PART ERASE: holding a pad erases that part's notes as the playhead
  /// passes (overrides [padMode] while on).
  bool get partErase => _partErase;

  void setPadMode(PadMode mode) {
    if (_mode == mode && !_partMute && !_partErase && !_partSolo) return;
    _releaseAll();
    _mode = mode;
    _partMute = false;
    _partErase = false;
    _partSolo = false;
    notifyListeners();
  }

  void setTouchMode(TouchPadMode mode) {
    if (_touchMode == mode) return;
    touchUp();
    _touchMode = mode;
    notifyListeners();
  }

  void setPartMute(bool on) {
    _releaseAll();
    _partMute = on;
    if (on) {
      _partErase = false;
      _partSolo = false;
    }
    notifyListeners();
  }

  void setPartErase(bool on) {
    _releaseAll();
    _partErase = on;
    if (on) {
      _partMute = false;
      _partSolo = false;
    }
    notifyListeners();
  }

  void togglePartMute() => setPartMute(!_partMute);
  void togglePartErase() => setPartErase(!_partErase);

  /// Octave shift for Keyboard/Chord/Touch-scale (-3..+3).
  int get octave => _octave;
  void setOctave(int o) {
    final v = o.clamp(-3, 3).toInt();
    if (v == _octave) return;
    _octave = v;
    notifyListeners();
  }

  void octaveUp() => setOctave(_octave + 1);
  void octaveDown() => setOctave(_octave - 1);

  /// Pattern-set group A..D (0..3) shown in Pattern Set mode.
  int get patternSetGroup => _group;
  void setPatternSetGroup(int g) {
    final v = g.clamp(0, Project.patternSetGroups - 1).toInt();
    if (v == _group) return;
    _group = v;
    notifyListeners();
  }

  // ---- musical mapping ----

  GroovePattern get _pattern => session.pattern;

  /// MIDI note of the key root for the current octave (C3 based).
  int get baseNote => 48 + _pattern.key + 12 * _octave;

  /// Note of keyboard pad [pad].
  int keyboardNote(int pad) =>
      _pattern.scale.noteAt(baseNote, pad).clamp(0, 127).toInt();

  /// Notes of chord pad [pad] (diatonic, chord set of the pattern).
  List<int> chordNotes(int pad) =>
      _pattern.chordSetValue.chordFor(_pattern.scale, baseNote, pad);

  /// Touch-scale notes (left to right) over the configured range.
  List<int> get touchScaleNotes => _pattern.scale.notesOverOctaves(
    baseNote,
    session.settings.touchScaleRange,
  );

  int touchScaleNoteAt(double x) {
    final notes = touchScaleNotes;
    final i = (x.clamp(0.0, 1.0) * notes.length).floor();
    return notes[i.clamp(0, notes.length - 1).toInt()].clamp(0, 127).toInt();
  }

  // ---- pads ----

  /// Effective mode including the mute/erase overrides.
  String get effectiveModeLabel => _partMute
      ? 'PART MUTE'
      : _partErase
      ? 'PART ERASE'
      : _partSolo
      ? 'PART SOLO'
      : _mode.label;

  PadState padState(int pad) {
    final held = heldPads.value.contains(pad);
    final pat = _pattern;
    if (_partMute) {
      final p = pat.parts[pad];
      return PadState(label: p.name, lit: !p.muted, held: held);
    }
    if (_partErase) {
      return PadState(label: pat.parts[pad].name, held: held, lit: held);
    }
    if (_partSolo) {
      return PadState(label: pat.parts[pad].name, held: held, lit: isSoloed(pad));
    }
    switch (_mode) {
      case PadMode.trigger:
        final p = pat.parts[pad];
        return PadState(
          label: p.name,
          lit: pad == session.selectedPart,
          held: held,
          dimmed: p.muted,
        );
      case PadMode.sequencer:
        final step = sequencer.stepOfPad(pad);
        final s = session.part.steps[step];
        return PadState(
          label: '${step + 1}',
          sublabel: s.on && s.notes.isNotEmpty ? noteName(s.notes.first) : '',
          lit: s.on,
          held: held,
          dimmed: step >= pat.lengthSteps,
        );
      case PadMode.keyboard:
        final n = keyboardNote(pad);
        return PadState(
          label: noteName(n),
          lit: (n - pat.key) % 12 == 0,
          held: held,
        );
      case PadMode.chord:
        final notes = chordNotes(pad);
        return PadState(
          label: degreeLabel(pat.scale, pad),
          sublabel: notes.map(noteName).join(' '),
          held: held,
          lit: pad % 7 == 0,
        );
      case PadMode.stepJump:
        final step = sequencer.stepOfPad(pad);
        return PadState(
          label: '${step + 1}',
          lit: _jumpSteps.contains(step),
          held: held,
          dimmed: step >= pat.lengthSteps,
        );
      case PadMode.patternSet:
        final idx = session.project.patternSets[_group][pad];
        return PadState(
          label: idx == null ? '—' : session.project.patterns[idx].name,
          sublabel: idx == null ? '' : '${idx + 1}',
          lit: idx != null && idx == session.currentPatternIndex,
          held: held,
          dimmed: idx == null,
        );
    }
  }

  void _setHeld(int pad, bool down) {
    final next = Set<int>.of(heldPads.value);
    down ? next.add(pad) : next.remove(pad);
    heldPads.value = next;
  }

  /// A pad was pressed. [velocity] 0..1 (default [defaultVelocity]).
  void padDown(int pad, {double? velocity}) {
    if (pad < 0 || pad >= 16) return;
    final vel = (velocity ?? defaultVelocity).clamp(0.0, 1.0).toDouble();
    _setHeld(pad, true);
    if (_partMute) {
      partEditor.toggleMute(pad);
      return;
    }
    if (_partErase) {
      session.selectPart(pad);
      _eraseParts.add(pad);
      return;
    }
    if (_partSolo) {
      toggleSolo(pad);
      return;
    }
    switch (_mode) {
      case PadMode.trigger:
        session.selectPart(pad);
        _playPad(pad, pad, <int>[_pattern.parts[pad].lastNote], vel);
      case PadMode.sequencer:
        sequencer.togglePad(pad);
      case PadMode.keyboard:
        _playPad(pad, session.selectedPart, <int>[keyboardNote(pad)], vel);
      case PadMode.chord:
        _playPad(pad, session.selectedPart, chordNotes(pad), vel);
      case PadMode.stepJump:
        _jumpSteps.add(sequencer.stepOfPad(pad));
        _sendJump();
      case PadMode.patternSet:
        final idx = session.project.patternSets[_group][pad];
        if (idx != null) patterns.select(idx);
    }
  }

  /// A pad was released.
  void padUp(int pad) {
    if (pad < 0 || pad >= 16) return;
    _setHeld(pad, false);
    _eraseParts.remove(pad);
    final notes = _padNotes.remove(pad);
    if (notes != null) {
      for (final n in notes.$2) {
        releaseNote(notes.$1, n);
      }
    }
    if (_mode == PadMode.stepJump && !_partMute && !_partErase && !_partSolo) {
      _jumpSteps.remove(sequencer.stepOfPad(pad));
      _sendJump();
    }
  }

  /// Assigns the current pattern to pattern-set pad [pad] of the current
  /// group (e.g. long-press in Pattern Set mode); null clears.
  void assignPatternSetPad(int pad, {int? patternIndex}) => patterns
      .assignPatternSet(_group, pad, patternIndex ?? session.currentPatternIndex);

  void _playPad(int pad, int part, List<int> notes, double vel) {
    final prev = _padNotes.remove(pad);
    if (prev != null) {
      for (final n in prev.$2) {
        releaseNote(prev.$1, n);
      }
    }
    for (final n in notes) {
      playNote(part, n, vel);
    }
    _padNotes[pad] = (part, notes);
  }

  void _sendJump() {
    session.commands.setStepJump(_jumpSteps);
    session.stepJumpActive = _jumpSteps.isNotEmpty;
    session.emit(PerfEventType.stepJump, <num>[..._jumpSteps]);
    notifyListeners();
  }

  /// Plays [note] on [part] (also used by MIDI in and on-screen keyboards):
  /// engine note-on, live recording, event recorder / MIDI out.
  void playNote(int part, int note, double velocity) {
    if (note < 0 || note > 127) return;
    session.commands.noteOn(part, note, velocity);
    live.noteOn(part, note, velocity);
    session.emit(PerfEventType.noteOn, <num>[part, note, velocity]);
  }

  void releaseNote(int part, int note) {
    if (note < 0 || note > 127) return;
    session.commands.noteOff(part, note);
    live.noteOff(part, note);
    session.emit(PerfEventType.noteOff, <num>[part, note]);
  }

  void _releaseAll() {
    for (final pad in List<int>.of(_padNotes.keys)) {
      padUp(pad);
    }
    if (_jumpSteps.isNotEmpty) {
      _jumpSteps.clear();
      _sendJump();
    }
    _eraseParts.clear();
    for (final part in List<int>.of(_rollHeld)) {
      rollHold(part, false);
    }
    heldPads.value = <int>{};
  }

  // ---- touch pad ----

  /// Touch start at normalized ([x], [y]) (0..1, y = 1 at the top).
  void touchDown(double x, double y) => _touch(x, y, down: true);

  void touchMove(double x, double y) => _touch(x, y, down: false);

  void _touch(double x, double y, {required bool down}) {
    final cx = x.clamp(0.0, 1.0).toDouble();
    final cy = y.clamp(0.0, 1.0).toDouble();
    if (!down && touchPosition.value == null) return;
    touchPosition.value = Offset(cx, cy);
    switch (_touchMode) {
      case TouchPadMode.mfx:
        final f = fx;
        if (touchFxSlot != 0 && f != null) {
          f.touch(touchFxSlot, p1: cx, p2: cy);
        } else {
          setMfx(on: true, x: cx, y: cy);
        }
      case TouchPadMode.touchScale:
        final part = session.selectedPart;
        final note = touchScaleNoteAt(cx);
        if (note != touchNote.value) {
          final old = touchNote.value;
          if (old != null) releaseNote(part, old);
          playNote(part, note, defaultVelocity);
          touchNote.value = note;
        }
        session.commands.setPartParam(part, PartParam.cutoff, cy);
      case TouchPadMode.gateArp:
        final c = session.commands;
        if (down) {
          c
            ..setGlobalParam(GlobalParam.arpType, _pattern.arpType.toDouble())
            ..setGlobalParam(GlobalParam.arpOn, 1);
        }
        c
          ..setGlobalParam(GlobalParam.arpRate, cx)
          ..setGlobalParam(GlobalParam.arpGate, cy);
    }
  }

  /// Touch released.
  void touchUp() {
    if (touchPosition.value == null) return;
    final pos = touchPosition.value!;
    touchPosition.value = null;
    switch (_touchMode) {
      case TouchPadMode.mfx:
        final f = fx;
        if (touchFxSlot != 0 && f != null) {
          f.release(touchFxSlot);
        } else if (!_pattern.mfxHold) {
          setMfx(on: _pattern.fx[0].on, x: pos.dx, y: pos.dy);
        }
      case TouchPadMode.touchScale:
        final part = session.selectedPart;
        final old = touchNote.value;
        if (old != null) releaseNote(part, old);
        touchNote.value = null;
        // Restore the stored cutoff.
        session.commands.setPartParam(
          part,
          PartParam.cutoff,
          session.pattern.parts[part].cutoff,
        );
      case TouchPadMode.gateArp:
        session.commands.setGlobalParam(GlobalParam.arpOn, 0);
    }
  }

  /// Sets the master effect state directly (touch pad, event playback).
  void setMfx({required bool on, required double x, required double y}) {
    session.commands
      ..setGlobalParam(GlobalParam.mfxX, x)
      ..setGlobalParam(GlobalParam.mfxY, y)
      ..setGlobalParam(GlobalParam.mfxOn, on ? 1 : 0);
    session.emit(PerfEventType.globalParam, <num>[GlobalParam.mfxX.value, x]);
    session.emit(PerfEventType.globalParam, <num>[GlobalParam.mfxY.value, y]);
    session.emit(
      PerfEventType.globalParam,
      <num>[GlobalParam.mfxOn.value, on ? 1 : 0],
    );
    motion.mfxChanged(on: on, x: x, y: y);
  }

  /// Clears the master-FX motion of the current pattern.
  void clearMfxMotion() {
    session.updateCurrentPattern(
      (p) => p.copyWith(mfxMotion: MfxMotion.empty),
      undoLabel: 'Clear MFX motion',
    );
    session.commands.clearMfxMotion();
  }

  // ---- tick ----

  void _onTick(TickInfo info) {
    if (_rollHeld.isNotEmpty && info.playing && live.isActive) {
      for (final s in info.enteredSteps) {
        for (final part in _rollHeld) {
          _writeRoll(part, s);
        }
      }
    }
    if (_eraseParts.isEmpty || !info.playing) return;
    for (final s in info.enteredSteps) {
      for (final part in _eraseParts) {
        live.erase(part, s);
      }
    }
  }

  @override
  void dispose() {
    session.removeTickListener(_onTick);
    heldPads.dispose();
    touchPosition.dispose();
    touchNote.dispose();
    fill.dispose();
    super.dispose();
  }
}
