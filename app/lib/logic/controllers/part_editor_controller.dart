import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../param_format.dart';
import 'motion_recorder.dart';
import 'session_controller.dart';

/// Sound editing of the selected part (edit section): oscillator, filter,
/// modulation, amp/EG, insert FX, MFX send, voice assign, motion-seq mode,
/// sample slot, plus part utilities (clear sequence/motion, copy part).
///
/// Knob changes are written to the model (coalesced into one undo step per
/// drag), sent to the engine, published to the event recorder and – while
/// recording – into the motion sequence ([MotionRecorder]).
class PartEditorController extends SessionController {
  PartEditorController(super.session, this.motion);

  final MotionRecorder motion;

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.selectedPart,
    ...session.slices.allPartSounds,
  ];

  /// Notifies on selection and sound changes of the selected part – not on
  /// steps, motion or mute (§17.1).
  @override
  Object? selectKey() => (
    slices.selectedPart.value,
    slices.soundVersion(slices.selectedPart.value),
  );

  /// Gesture id of a knob drag on [param] of [part].
  static Object knobGesture(PartParam param, int part) => (#knob, part, param);

  /// Starts a knob drag on [param] (§17.3); call [setParam] on every move,
  /// then [endKnob].
  void beginKnob(PartParam param, {int? part}) => session.beginGesture(
    knobGesture(param, part ?? partIndex),
    label: 'Edit ${param.name}',
  );

  void endKnob() => session.endGesture();

  int get partIndex => session.selectedPart;
  Part get part => session.part;
  EngineTables get tables => session.tables;

  void selectPart(int part) => session.selectPart(part);

  // ---- derived info ----

  OscCategory get oscCategory => tables.oscCategoryOf(part.oscType);

  /// Drum model (incl. Drum ROM) or drum-kind part.
  bool get isDrum =>
      tables.isDrumOsc(part.oscType) || part.kind == PartKind.drum;

  // ---- v3 introspection of the selected part's oscillator ----

  /// WAVE names of the oscillator model (empty = no WAVE selector).
  List<String> get waves => tables.oscWaves(part.oscType);
  String get waveName => tables.oscWaveName(part.oscType, part.oscWave);

  /// OSC EDIT 1 / 2 name + unit ('' name = unused by this model).
  EditParamInfo get edit1Info => tables.oscEdit(part.oscType, 1);
  EditParamInfo get edit2Info => tables.oscEdit(part.oscType, 2);

  /// Formatted value of OSC EDIT [which] (1/2) in the model's unit.
  String editValueText(int which) => ParamFormat.editUnit(
    (which == 2 ? edit2Info : edit1Info).unit,
    which == 2 ? part.oscEdit2 : part[PartParam.oscEdit],
    chords: tables.chordNames,
  );
  bool get isSampleOsc => oscCategory == OscCategory.sample;
  FilterCategory get filterCategory => tables.filterCategoryOf(part.filterType);

  String get oscName => tables.nameOf(PeTable.osc, part.oscType);
  String get filterName => tables.nameOf(PeTable.filter, part.filterType);
  String get modName => tables.nameOf(PeTable.mod, part.modType);
  String get ifxName => tables.nameOf(PeTable.ifx, part.ifxType);

  /// OSC category of any part of the current pattern.
  OscCategory oscCategoryOfPart(int part) =>
      tables.oscCategoryOf(session.pattern.parts[part].oscType);

  /// Model value of [param] for the selected part.
  double value(PartParam param) => part[param];

  /// Live (motion-applied) value for knob animation; null = use [value].
  ValueListenable<double?> liveValue(PartParam param) =>
      session.readouts.liveParam(partIndex, param);

  // ---- editing ----

  /// Sets a continuous or discrete (non-table) parameter of [part]
  /// (default: the selected part). Use [setTable] for table params.
  void setParam(PartParam param, double value, {int? part}) {
    final p = part ?? partIndex;
    if (param.table != null) {
      setTable(param, value.round(), part: p);
      return;
    }
    final v = param.clamp(value);
    if (param == PartParam.mute) {
      // §17.4: engine command + mute slices only.
      session.setPartMute(p, v >= 0.5);
      session.emit(PerfEventType.partParam, <num>[p, param.value, v]);
      return;
    }
    if (param == PartParam.baseNote) {
      session.updatePart(
        p,
        (x) => x.copyWith(lastNote: v.round()),
        undoLabel: 'Base note',
      );
      session.commands.setPartParam(p, param, v);
      return;
    }
    session.commands.setPartParam(p, param, v);
    session.updatePart(
      p,
      (x) => x.withParam(param, v),
      undoLabel: 'Edit ${param.name}',
      coalesce: (#param, p, param),
    );
    session.emit(PerfEventType.partParam, <num>[p, param.value, v]);
    motion.knobChanged(p, param, v);
  }

  /// Sets table param [param] ([PartParam.oscType], [PartParam.filterType],
  /// [PartParam.modType], [PartParam.ifxType]) to table [index].
  void setTable(PartParam param, int index, {int? part}) {
    final table = param.table;
    if (table == null) return;
    final p = part ?? partIndex;
    final i = tables.clampIndex(table, index);
    session.updatePart(
      p,
      (x) => x.withTable(param, i, tables.nameOf(table, i)),
      undoLabel: 'Select ${table.name}',
    );
    session.commands.setPartParam(p, param, i.toDouble());
    if (param == PartParam.modType && i != 0) _ensureModAudible(p);
  }

  /// Selects oscillator [index]; the WAVE is clamped to the new model's
  /// wave list.
  void setOscType(int index) {
    setTable(PartParam.oscType, index);
    final w = waves;
    if (w.isNotEmpty) {
      setOscWave(part.oscWave.clamp(0, w.length - 1).toInt());
    }
  }

  /// WAVE sub-selection (index into [waves]). Generates the ROM wave first
  /// when the model plays ROM data (lazily; silence until ready).
  void setOscWave(int wave, {int? part}) {
    final p = part ?? partIndex;
    final osc = session.pattern.parts[p].oscType;
    final list = tables.oscWaves(osc);
    final w = list.isEmpty ? 0 : wave.clamp(0, list.length - 1).toInt();
    session.updatePart(
      p,
      (x) => x.withWave(w, list.isEmpty ? '' : list[w]),
      undoLabel: 'Select wave',
    );
    session.commands.setPartParam(p, PartParam.oscWave, w.toDouble());
    if (tables.categoryOf(PeTable.osc, osc) == PeConst.oscCatDrumRom) {
      session.ensureRomWave(w);
    }
  }

  void setPartKind(PartKind kind, {int? part}) =>
      setParam(PartParam.partKind, kind.value.toDouble(), part: part);
  void setAccentGroup(AccentGroup g, {int? part}) =>
      setParam(PartParam.accentGroup, g.value.toDouble(), part: part);
  void setChokeGroup(int group, {int? part}) =>
      setParam(PartParam.chokeGroup, group.toDouble(), part: part);
  void setFxSelect(int slot, {int? part}) =>
      setParam(PartParam.fxSelect, slot.toDouble(), part: part);
  void setModDest(ModDest d, {int? part}) {
    setParam(PartParam.modDest, d.value.toDouble(), part: part);
    _ensureModAudible(part);
  }

  /// -1 table default, 0 free, 1 tempo sync.
  void setModSync(int sync, {int? part}) {
    setParam(PartParam.modSync, sync.toDouble(), part: part);
    _ensureModAudible(part);
  }

  /// Whether the MOD of [part] currently does something (type not "Off" and
  /// depth not 0).
  bool modActive({int? part}) {
    final x = session.pattern.parts[part ?? partIndex];
    return x.modType != 0 && x[PartParam.modDepth].abs() >= 0.01;
  }

  /// Index of the generic "Triangle" LFO (v3), used when MOD is switched on
  /// from a destination or sync change.
  int get _defaultModType {
    final i = tables.tryResolve(PeTable.mod, 'Triangle');
    return i ?? 1;
  }

  /// Choosing a destination, sync or type while MOD would stay silent (type
  /// "Off" or depth 0) switches it on: generic Triangle LFO, depth 50 %.
  void _ensureModAudible(int? part) {
    final p = part ?? partIndex;
    final x = session.pattern.parts[p];
    if (x.modType == 0) setTable(PartParam.modType, _defaultModType, part: p);
    if (session.pattern.parts[p][PartParam.modDepth].abs() < 0.01) {
      setParam(PartParam.modDepth, 0.5, part: p);
    }
  }
  void setFineTune(double cents, {int? part}) =>
      setParam(PartParam.fineTune, cents, part: part);
  void setOutBus(OutBus bus, {int? part}) =>
      setParam(PartParam.outBus, bus.value.toDouble(), part: part);
  void setGlideMode(int mode, {int? part}) =>
      setParam(PartParam.glideMode, mode.toDouble(), part: part);
  void setSwingSw(bool on, {int? part}) =>
      setParam(PartParam.swingSw, on ? 1 : 0, part: part);
  void setRoll(bool on, {int? part}) =>
      setParam(PartParam.roll, on ? 1 : 0, part: part);
  void toggleRoll() => setRoll(!part.roll);

  /// Copy Sound: sound parameters of [fromPart] of [fromPattern] onto
  /// [toPart] (default: selected); steps, motion and name stay. Drum ↔
  /// synth kinds cannot be copied (returns false).
  bool copySoundFrom(int fromPattern, int fromPart, {int? toPart}) {
    final src = session.patternAt(fromPattern).parts[fromPart];
    final dst = toPart ?? partIndex;
    final cur = session.pattern.parts[dst];
    if ((src.kind == PartKind.drum && cur.kind == PartKind.synth) ||
        (src.kind == PartKind.synth && cur.kind == PartKind.drum)) {
      session.message.value = 'Drum and synth sounds cannot be swapped';
      return false;
    }
    session.updatePart(dst, (x) => x.withSoundOf(src), undoLabel: 'Copy sound');
    session.resyncPattern();
    return true;
  }
  void setFilterType(int index) => setTable(PartParam.filterType, index);
  void setModType(int index) => setTable(PartParam.modType, index);
  void setIfxType(int index) => setTable(PartParam.ifxType, index);

  void setVoiceAssign(VoiceAssign v) =>
      setParam(PartParam.voiceAssign, v.value.toDouble());

  void setMotionSeqMode(MotionSeqMode m) =>
      setParam(PartParam.motionSeq, m.value.toDouble());

  void toggleAmpEg() => setParam(PartParam.ampEg, part.ampEg ? 0 : 1);
  void toggleMfxSend() => setParam(PartParam.mfxSend, part.mfxSend ? 0 : 1);
  void toggleIfx() => setParam(PartParam.ifxOn, part.ifxOn ? 0 : 1);

  /// Mute of [part] (not undoable; saved with the pattern).
  void setMuted(int part, bool muted) {
    setParam(PartParam.mute, muted ? 1 : 0, part: part);
    session.emit(PerfEventType.mute, <num>[part, muted ? 1 : 0]);
  }

  void toggleMute(int part) =>
      setMuted(part, !session.pattern.parts[part].muted);

  void rename(String name, {int? part}) {
    final n = name.trim();
    session.updatePart(
      part ?? partIndex,
      (x) => x.copyWith(name: n.isEmpty ? 'PART' : (n.length > 12 ? n.substring(0, 12) : n)),
      undoLabel: 'Rename part',
    );
  }

  /// Assigns sample [slot] (-1 = none) to [part]; switches the oscillator to
  /// the sample model when [setOsc] is true.
  void assignSample(int slot, {int? part, bool setOsc = true}) {
    final p = part ?? partIndex;
    if (setOsc) {
      final sampleOsc = tables.resolve(
        PeTable.osc,
        'user sample|sample',
        category: OscCategory.sample.value,
        fallback: session.pattern.parts[p].oscType,
      );
      setTable(PartParam.oscType, sampleOsc, part: p);
    }
    setParam(PartParam.sampleSlot, slot.toDouble(), part: p);
  }

  // ---- part utility ----

  /// Clears the steps of [part] (default: selected).
  void clearSequence({int? part}) {
    final p = part ?? partIndex;
    session.updatePart(p, (x) => x.withSequenceCleared(), undoLabel: 'Clear sequence');
    for (var s = 0; s < PeConst.maxSteps; s++) {
      session.commands.setStep(p, s, on: false);
    }
  }

  /// Clears the motion sequence of [part] (all lanes, or only [param]).
  void clearMotion({int? part, PartParam? param}) {
    final p = part ?? partIndex;
    session.updatePart(
      p,
      (x) => x.withMotionCleared(param),
      undoLabel: 'Clear motion',
    );
    if (param == null) {
      session.commands.clearMotion(p);
    } else {
      for (var s = 0; s < PeConst.maxSteps; s++) {
        session.commands.setMotion(p, param, s, null);
      }
    }
  }

  /// Clears the motion of all parts of the current pattern.
  void clearAllMotion() {
    session.updateCurrentPattern(
      (pat) => pat.copyWith(
        parts: <Part>[for (final x in pat.parts) x.withMotionCleared()],
      ),
      undoLabel: 'Clear all motion',
    );
    session.commands.clearMotion(-1);
  }

  /// Copies part [fromPart] of pattern [fromPattern] (sound, steps, motion)
  /// onto [toPart] (default: selected) of the current pattern.
  void copyPartFrom(int fromPattern, int fromPart, {int? toPart}) {
    final src = session.patternAt(fromPattern).parts[fromPart];
    final dst = toPart ?? partIndex;
    session.updatePart(dst, (_) => src, undoLabel: 'Copy part');
    session.resyncPattern();
  }

  /// Resets [part] to the default kit sound (keeps steps when [keepSteps]).
  /// Parts the user works with in the current pattern (see
  /// [GroovePattern.partCount]).
  int get partCount => session.pattern.partCount;

  /// Adds the next part (up to 16): a fresh default-kit part without steps,
  /// optionally with the first oscillator of [category]; selects it. One
  /// undo step. Returns the new part index or null when all 16 are in use.
  int? addPart({OscCategory? category, String? name}) {
    final pat = session.pattern;
    final n = pat.partCount;
    if (n >= PeConst.numParts) return null;
    var part = session.resolver
        .resolvePart(DefaultKit.parts[n])
        .withSequenceCleared()
        .withMotionCleared();
    if (category != null) {
      final first = tables.withCategory(PeTable.osc, category.value);
      if (first.isNotEmpty) {
        part = part.withTable(PartParam.oscType, first.first.index, first.first.name);
      }
      part = part.copyWith(name: name ?? _categoryName(category));
    } else if (name != null) {
      part = part.copyWith(name: name);
    }
    final added = part;
    session.updateCurrentPattern(
      (p) => p.withPart(n, added).copyWith(activeParts: n + 1),
      undoLabel: 'Add part',
    );
    session.resyncPattern();
    session.selectPart(n);
    return n;
  }

  static String _categoryName(OscCategory c) => switch (c) {
    OscCategory.kick => 'KICK',
    OscCategory.snare => 'SNARE',
    OscCategory.hat => 'HAT',
    OscCategory.clap => 'CLAP',
    OscCategory.tom => 'TOM',
    OscCategory.perc => 'PERC',
    OscCategory.cymbal => 'CYMBAL',
    OscCategory.synth => 'SYNTH',
    OscCategory.noise => 'NOISE',
    OscCategory.sample => 'SAMPLE',
    OscCategory.audioIn => 'AUDIO IN',
  };

  /// Removes [part] from the current pattern: later parts move down by one,
  /// a cleared default part fills slot 16, and the part count shrinks. The
  /// only remaining part is cleared instead. One undo step.
  void removePart(int part) {
    final pat = session.pattern;
    final n = pat.partCount;
    final p = part.clamp(0, PeConst.numParts - 1).toInt();
    final parts = List<Part>.of(pat.parts)..removeAt(p);
    parts.add(
      session.resolver
          .resolvePart(DefaultKit.parts[PeConst.numParts - 1])
          .withSequenceCleared()
          .withMotionCleared(),
    );
    if (n <= 1) {
      parts[0] = session.resolver
          .resolvePart(DefaultKit.parts[0])
          .withSequenceCleared()
          .withMotionCleared();
    }
    final count = n <= 1 ? 1 : n - 1;
    session.updateCurrentPattern(
      (x) => x.copyWith(parts: parts, activeParts: count),
      undoLabel: 'Remove part',
    );
    session.resyncPattern();
    session.selectPart(session.selectedPart.clamp(0, count - 1).toInt());
  }

  void initPart({int? part, bool keepSteps = true}) {
    final p = part ?? partIndex;
    final base = session.resolver.resolvePart(DefaultKit.parts[p]);
    session.updatePart(
      p,
      (x) => keepSteps ? base.copyWith(steps: x.steps) : base,
      undoLabel: 'Init part',
    );
    session.resyncPattern();
  }
}
