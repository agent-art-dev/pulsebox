import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';
import 'perf/perf_counters.dart';

/// A [ValueListenable] that notifies only when the value changes
/// (`==`, or [equals]). [version] counts the notifications, so a controller
/// can use it in a cheap `selectKey`.
class SliceNotifier<T> extends ChangeNotifier implements ValueListenable<T> {
  SliceNotifier(this._value, {this.equals});

  T _value;

  /// Custom equality (default: `==`).
  final bool Function(T a, T b)? equals;

  /// Incremented on every notification.
  int version = 0;

  @override
  T get value => _value;

  set value(T next) {
    final eq = equals;
    if (eq == null ? next == _value : eq(_value, next)) {
      // Keep the freshest object (e.g. a Part whose mute changed but whose
      // sound did not) without notifying.
      _value = next;
      return;
    }
    _value = next;
    version++;
    PerfCounters.notify();
    notifyListeners();
  }

  /// Whether anyone listens (for lazily updated slices).
  bool get isListened => hasListeners;

  @override
  String toString() => '${describeIdentity(this)}($_value)';
}

/// A derived [ValueListenable]: `select(source.value)`, notifying only when
/// the selected value changes. Subscribes to [source] only while it has
/// listeners (safe to create many; dispose is optional).
class SliceSelector<S, T> extends ChangeNotifier implements ValueListenable<T> {
  SliceSelector(ValueListenable<S> source, T Function(S) select, {this.equals})
    : _source = source,
      _read = (() => select(source.value));

  /// Selector over any [Listenable] (e.g. a controller) with a reader.
  SliceSelector.of(Listenable source, T Function() read, {this.equals})
    : _source = source,
      _read = read;

  final Listenable _source;
  final T Function() _read;
  final bool Function(T a, T b)? equals;

  bool _attached = false;
  late T _value;

  @override
  T get value => _attached ? _value : _read();

  @override
  void addListener(VoidCallback listener) {
    if (!_attached) {
      _value = _read();
      _source.addListener(_onSource);
      _attached = true;
    }
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (_attached && !hasListeners) {
      _source.removeListener(_onSource);
      _attached = false;
    }
  }

  void _onSource() {
    final next = _read();
    final eq = equals;
    if (eq == null ? next == _value : eq(_value, next)) {
      _value = next;
      return;
    }
    _value = next;
    PerfCounters.notify();
    notifyListeners();
  }

  @override
  void dispose() {
    if (_attached) {
      _source.removeListener(_onSource);
      _attached = false;
    }
    super.dispose();
  }
}

/// True when [a] and [b] have identical elements (or are identical).
bool sameElements<E>(List<E> a, List<E> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
  }
  return true;
}

bool _sameMotion(Map<PartParam, MotionLane> a, Map<PartParam, MotionLane> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    final o = b[e.key];
    if (o == null || !sameElements(e.value, o)) return false;
  }
  return true;
}

bool _sameSets(List<List<int?>> a, List<List<int?>> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!sameElements(a[i], b[i])) return false;
  }
  return true;
}

/// Sound of a part = everything except steps, motion and MUTE.
bool sameSound(Part a, Part b) {
  if (identical(a, b)) return true;
  if (a.name != b.name ||
      a.waveName != b.waveName ||
      a.lastNote != b.lastNote ||
      !identical(a.tableNames, b.tableNames) &&
          !mapEquals(a.tableNames, b.tableNames)) {
    return false;
  }
  if (identical(a.params, b.params)) return true;
  final mute = PartParam.mute.value;
  for (var i = 0; i < a.params.length; i++) {
    if (i != mute && a.params[i] != b.params[i]) return false;
  }
  return true;
}

/// Names and used-state of the 256 pattern slots.
@immutable
final class PatternListSlice {
  const PatternListSlice(this.names, this.used);

  static PatternListSlice of(Project p) => PatternListSlice(
    List<String>.unmodifiable(<String>[for (final x in p.patterns) x.name]),
    List<bool>.unmodifiable(<bool>[
      for (var i = 0; i < p.patterns.length; i++) !p.isEmptySlot(i),
    ]),
  );

  final List<String> names;
  final List<bool> used;

  String name(int i) => names[i];
  bool isUsed(int i) => used[i];
  String label(int i) => Project.patternLabel(i);

  @override
  bool operator ==(Object other) =>
      other is PatternListSlice &&
      sameElements(other.names, names) &&
      sameElements(other.used, used);

  @override
  int get hashCode => Object.hash(names.length, used.length);
}

/// Pattern-level settings of the current pattern (value equality).
@immutable
final class PatternSettingsSlice {
  PatternSettingsSlice.of(this.index, GroovePattern p)
    : name = p.name,
      bpm = p.bpm,
      swing = p.swing,
      lengthBars = p.lengthBars,
      lastStep = p.lastStep,
      beat = p.beat,
      level = p.level,
      key = p.key,
      scale = p.scale,
      chordSet = p.chordSet,
      grooveType = p.grooveType,
      grooveDepth = p.grooveDepth,
      arpType = p.arpType,
      arpScale = p.arpScale,
      arpSpan = p.arpSpan,
      rollType = p.rollType,
      chainTo = p.chainTo,
      chainRepeat = p.chainRepeat,
      mfxHold = p.mfxHold,
      partCount = p.partCount;

  final int index;
  final String name;

  /// Pattern tempo at the last sync. Tempo changes do **not** notify this
  /// slice – listen to `SessionSlices.bpm`.
  final double bpm;
  final double swing;
  final int lengthBars;
  final int lastStep;
  final Beat beat;
  final double level;
  final int key;
  final Scale scale;
  final int chordSet;
  final int grooveType;
  final double grooveDepth;
  final int arpType;
  final ArpScale arpScale;
  final int arpSpan;
  final int rollType;
  final int? chainTo;
  final int chainRepeat;
  final bool mfxHold;
  final int partCount;

  int get lengthSteps => lengthBars * PeConst.stepsPerBar;

  @override
  bool operator ==(Object other) =>
      other is PatternSettingsSlice &&
      other.index == index &&
      other.name == name &&
      other.swing == swing &&
      other.lengthBars == lengthBars &&
      other.lastStep == lastStep &&
      other.beat == beat &&
      other.level == level &&
      other.key == key &&
      other.scale == scale &&
      other.chordSet == chordSet &&
      other.grooveType == grooveType &&
      other.grooveDepth == grooveDepth &&
      other.arpType == arpType &&
      other.arpScale == arpScale &&
      other.arpSpan == arpSpan &&
      other.rollType == rollType &&
      other.chainTo == chainTo &&
      other.chainRepeat == chainRepeat &&
      other.mfxHold == mfxHold &&
      other.partCount == partCount;

  @override
  int get hashCode => Object.hash(index, name, swing, lengthBars, beat);
}

/// Tube (performance) state.
@immutable
final class TubeSlice {
  const TubeSlice(this.on, this.gain);
  final bool on;
  final double gain;

  @override
  bool operator ==(Object other) =>
      other is TubeSlice && other.on == on && other.gain == gain;

  @override
  int get hashCode => Object.hash(on, gain);
}

/// Undo/redo availability and labels.
@immutable
final class UndoSlice {
  const UndoSlice(this.canUndo, this.canRedo, this.undoLabel, this.redoLabel);
  final bool canUndo;
  final bool canRedo;
  final String? undoLabel;
  final String? redoLabel;

  static const UndoSlice empty = UndoSlice(false, false, null, null);

  @override
  bool operator ==(Object other) =>
      other is UndoSlice &&
      other.canUndo == canUndo &&
      other.canRedo == canRedo &&
      other.undoLabel == undoLabel &&
      other.redoLabel == redoLabel;

  @override
  int get hashCode => Object.hash(canUndo, canRedo, undoLabel, redoLabel);
}

/// Fine-grained view of the session state (§17). Owned and kept in sync by
/// `GrooveboxSession`; every member notifies only when its own value
/// changed.
final class SessionSlices {
  SessionSlices({
    required ValueListenable<int> playingPatternIndex,
    required ValueListenable<int?> queuedPatternIndex,
    required ValueListenable<Set<int>> soloParts,
  }) : playingPatternIndex = playingPatternIndex,
       queuedPatternIndex = queuedPatternIndex,
       soloParts = soloParts;

  static const int _parts = PeConst.numParts;

  // ---- transport / selection ----

  /// Effective tempo (locked tempo while TEMPO LOCK), live during gestures.
  final SliceNotifier<double> bpm = SliceNotifier<double>(120);
  final SliceNotifier<TransportState> transport =
      SliceNotifier<TransportState>(TransportState.stopped);
  final SliceNotifier<int> currentPatternIndex = SliceNotifier<int>(0);
  final ValueListenable<int> playingPatternIndex;
  final ValueListenable<int?> queuedPatternIndex;
  final SliceNotifier<int> selectedPart = SliceNotifier<int>(0);
  final SliceNotifier<int> songPosition = SliceNotifier<int>(-1);

  /// Soloed parts (= `session.soloParts`).
  final ValueListenable<Set<int>> soloParts;

  // ---- project-level ----

  final SliceNotifier<PatternListSlice> patternList =
      SliceNotifier<PatternListSlice>(
        const PatternListSlice(<String>[], <bool>[]),
      );
  late final SliceNotifier<PatternSettingsSlice> patternSettings;
  final SliceNotifier<int> partCount = SliceNotifier<int>(1);
  late final SliceNotifier<GlobalSettings> settings;
  final SliceNotifier<TubeSlice> tube = SliceNotifier<TubeSlice>(
    const TubeSlice(false, 0),
  );
  final SliceNotifier<List<List<int?>>> patternSets =
      SliceNotifier<List<List<int?>>>(const <List<int?>>[], equals: _sameSets);
  late final SliceNotifier<Song> song;
  final SliceNotifier<int> songIndex = SliceNotifier<int>(0);
  final SliceNotifier<List<Song>> songs = SliceNotifier<List<Song>>(
    const <Song>[],
    equals: sameElements,
  );
  final SliceNotifier<List<SampleMeta>> samples =
      SliceNotifier<List<SampleMeta>>(const <SampleMeta>[], equals: sameElements);

  /// Number of sample slots loaded in the engine.
  final SliceNotifier<int> loadedSamples = SliceNotifier<int>(0);
  final SliceNotifier<List<EventRecording>> recordings =
      SliceNotifier<List<EventRecording>>(
        const <EventRecording>[],
        equals: sameElements,
      );
  final SliceNotifier<UndoSlice> undo = SliceNotifier<UndoSlice>(
    UndoSlice.empty,
  );

  /// Bumps on every project change (incl. silent ones). Not for widgets.
  final SliceNotifier<int> revision = SliceNotifier<int>(0);

  // ---- current pattern: parts, accents, FX ----

  final List<SliceNotifier<Part>> _sound = <SliceNotifier<Part>>[];
  final List<SliceNotifier<List<SeqStep>>> _steps =
      <SliceNotifier<List<SeqStep>>>[];
  final List<SliceNotifier<Map<PartParam, MotionLane>>> _motion =
      <SliceNotifier<Map<PartParam, MotionLane>>>[];
  final List<SliceNotifier<bool>> _muted = <SliceNotifier<bool>>[
    for (var i = 0; i < _parts; i++) SliceNotifier<bool>(false),
  ];
  final List<SliceNotifier<bool>> _soloed = <SliceNotifier<bool>>[
    for (var i = 0; i < _parts; i++) SliceNotifier<bool>(false),
  ];
  final List<SliceNotifier<bool>> _audible = <SliceNotifier<bool>>[
    for (var i = 0; i < _parts; i++) SliceNotifier<bool>(true),
  ];

  /// Stored mutes of the 16 parts.
  final SliceNotifier<List<bool>> mutes = SliceNotifier<List<bool>>(
    List<bool>.filled(_parts, false),
    equals: sameElements,
  );

  /// Effective mutes (stored + solo) of the 16 parts.
  final SliceNotifier<List<bool>> effectiveMutes = SliceNotifier<List<bool>>(
    List<bool>.filled(_parts, false),
    equals: sameElements,
  );

  /// Part names of the current pattern (16).
  final SliceNotifier<List<String>> partNames = SliceNotifier<List<String>>(
    const <String>[],
    equals: sameElements,
  );
  late final SliceNotifier<AccentTrack> _accentDrum;
  late final SliceNotifier<AccentTrack> _accentSynth;
  final List<SliceNotifier<FxSlot>> _fx = <SliceNotifier<FxSlot>>[];
  final SliceNotifier<FxChain> fxChain = SliceNotifier<FxChain>(
    FxChain.parallel,
  );

  /// Dynamic FX slots: number of slots of the current pattern (1..8).
  final SliceNotifier<int> fxSlotCount = SliceNotifier<int>(PeConst.fxSlots);

  /// FX target per part (16): -1 = FX off (send off or slot missing), else
  /// the slot index. Changes only when routing changes (not on knob moves).
  final SliceNotifier<List<int>> fxTargets = SliceNotifier<List<int>>(
    const <int>[],
    equals: sameElements,
  );

  final Map<(int, int), SliceSelector<List<SeqStep>, List<SeqStep>>> _bars =
      <(int, int), SliceSelector<List<SeqStep>, List<SeqStep>>>{};

  bool _initialized = false;
  double? _bpmOverride;
  List<GroovePattern>? _lastPatterns;

  ValueListenable<Part> partSound(int part) => _sound[part];
  ValueListenable<List<SeqStep>> partSteps(int part) => _steps[part];
  ValueListenable<Map<PartParam, MotionLane>> partMotion(int part) =>
      _motion[part];
  ValueListenable<bool> partMuted(int part) => _muted[part];
  ValueListenable<bool> partSoloed(int part) => _soloed[part];
  ValueListenable<bool> partAudible(int part) => _audible[part];
  ValueListenable<AccentTrack> accent(AccentGroup group) =>
      group == AccentGroup.synth ? _accentSynth : _accentDrum;
  /// Slot [slot] (0..[PeConst.fxSlotsMax]-1); slots >= [fxSlotCount] hold a
  /// placeholder.
  ValueListenable<FxSlot> fxSlot(int slot) => _fx[slot];

  /// Sound revision of [part] (bumps when [partSound] notifies).
  int soundVersion(int part) => _sound[part].version;

  /// Steps revision of [part] (bumps when [partSteps] notifies).
  int stepsVersion(int part) => _steps[part].version;

  /// Motion revision of [part] (bumps when [partMotion] notifies).
  int motionVersion(int part) => _motion[part].version;

  /// Listenables of all 16 parts' sound / steps / motion (for controllers
  /// that follow the selected part).
  List<Listenable> get allPartSounds => List<Listenable>.of(_sound);
  List<Listenable> get allPartSteps => List<Listenable>.of(_steps);
  List<Listenable> get allPartMotion => List<Listenable>.of(_motion);

  /// The 16 steps of [bar] of [part] (cached).
  ValueListenable<List<SeqStep>> partBar(int part, int bar) =>
      _bars.putIfAbsent(
        (part, bar),
        () => SliceSelector<List<SeqStep>, List<SeqStep>>(
          _steps[part],
          (s) => List<SeqStep>.unmodifiable(
            s.sublist(
              bar * PeConst.stepsPerBar,
              (bar + 1) * PeConst.stepsPerBar,
            ),
          ),
          equals: sameElements,
        ),
      );

  /// Derived listenable of [source] (see [SliceSelector]).
  ValueListenable<T> select<S, T>(
    ValueListenable<S> source,
    T Function(S) selector, {
    bool Function(T a, T b)? equals,
  }) => SliceSelector<S, T>(source, selector, equals: equals);

  // ---------------------------------------------------------------------------
  // Sync (called by the session)
  // ---------------------------------------------------------------------------

  /// Full sync after a project change. [pattern] is the current pattern
  /// (resolved), [bpm] the effective tempo.
  void syncProject(
    Project project,
    GroovePattern pattern, {
    required double effectiveBpm,
    required List<bool> effective,
  }) {
    if (!_initialized) {
      _init(project, pattern);
    }
    revision.value = revision.value + 1;
    currentPatternIndex.value = project.currentPatternIndex;
    patternSettings.value = PatternSettingsSlice.of(
      project.currentPatternIndex,
      pattern,
    );
    partCount.value = pattern.partCount;
    final parts = pattern.parts;
    final muteList = List<bool>.filled(_parts, false);
    for (var i = 0; i < _parts; i++) {
      final p = parts[i];
      _sound[i].value = p;
      _steps[i].value = p.steps;
      _motion[i].value = p.motion;
      muteList[i] = p.muted;
      _muted[i].value = p.muted;
    }
    mutes.value = muteList;
    partNames.value = <String>[for (final p in parts) p.name];
    _accentDrum.value = pattern.accentDrum;
    _accentSynth.value = pattern.accentSynth;
    for (var s = 0; s < _fx.length; s++) {
      if (s < pattern.fx.length) _fx[s].value = pattern.fx[s];
    }
    fxChain.value = pattern.fxChain;
    fxSlotCount.value = pattern.fx.length;
    fxTargets.value = <int>[
      for (final p in parts)
        (p.mfxSend && p.fxSelect < pattern.fx.length) ? p.fxSelect : -1,
    ];
    syncEffective(effective);
    if (!identical(project.patterns, _lastPatterns)) {
      _lastPatterns = project.patterns;
      patternList.value = PatternListSlice.of(project);
    }
    settings.value = project.settings;
    tube.value = TubeSlice(project.settings.tubeOn, project.settings.tubeGain);
    patternSets.value = project.patternSets;
    songIndex.value = project.currentSongIndex;
    songs.value = project.songs;
    song.value = project.currentSong;
    samples.value = project.samples;
    recordings.value = project.recordings;
    bpm.value = _bpmOverride ?? effectiveBpm;
  }

  void _init(Project project, GroovePattern pattern) {
    _initialized = true;
    for (var i = 0; i < _parts; i++) {
      final p = pattern.parts[i];
      _sound.add(SliceNotifier<Part>(p, equals: sameSound));
      _steps.add(SliceNotifier<List<SeqStep>>(p.steps, equals: sameElements));
      _motion.add(
        SliceNotifier<Map<PartParam, MotionLane>>(p.motion, equals: _sameMotion),
      );
    }
    _accentDrum = SliceNotifier<AccentTrack>(pattern.accentDrum);
    _accentSynth = SliceNotifier<AccentTrack>(pattern.accentSynth);
    for (var s = 0; s < PeConst.fxSlotsMax; s++) {
      _fx.add(SliceNotifier<FxSlot>(s < pattern.fx.length ? pattern.fx[s] : FxSlot.added()));
    }
    patternSettings = SliceNotifier<PatternSettingsSlice>(
      PatternSettingsSlice.of(project.currentPatternIndex, pattern),
    );
    settings = SliceNotifier<GlobalSettings>(project.settings);
    song = SliceNotifier<Song>(project.currentSong);
  }

  /// Mute / solo changes only.
  void syncMutes(List<bool> stored, List<bool> effective) {
    for (var i = 0; i < _parts; i++) {
      _muted[i].value = stored[i];
    }
    mutes.value = stored;
    syncEffective(effective);
  }

  void syncEffective(List<bool> effective) {
    final solo = soloParts.value;
    for (var i = 0; i < _parts; i++) {
      _soloed[i].value = solo.contains(i);
      _audible[i].value = !effective[i];
    }
    effectiveMutes.value = List<bool>.unmodifiable(effective);
  }

  /// Tempo shown while a gesture drags it (null = follow the model).
  void setBpmOverride(double? v, double modelBpm) {
    _bpmOverride = v;
    bpm.value = v ?? modelBpm;
  }

  void syncUndo(UndoSlice u) => undo.value = u;

  void dispose() {
    for (final n in <ChangeNotifier>[
      bpm,
      transport,
      currentPatternIndex,
      selectedPart,
      songPosition,
      patternList,
      partCount,
      tube,
      patternSets,
      songIndex,
      songs,
      samples,
      loadedSamples,
      recordings,
      undo,
      revision,
      mutes,
      effectiveMutes,
      partNames,
      fxChain,
      fxSlotCount,
      fxTargets,
      ..._sound,
      ..._steps,
      ..._motion,
      ..._muted,
      ..._soloed,
      ..._audible,
      ..._fx,
      ..._bars.values,
    ]) {
      n.dispose();
    }
    if (_initialized) {
      patternSettings.dispose();
      settings.dispose();
      song.dispose();
      _accentDrum.dispose();
      _accentSynth.dispose();
    }
  }
}
