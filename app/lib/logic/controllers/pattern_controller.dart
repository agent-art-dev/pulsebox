import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import 'session_controller.dart';

/// Pattern selection and pattern-level settings (length, beat, swing, key,
/// scale, chord set, groove, MFX type/hold, chain, arp type), pattern
/// library operations (save as / copy / rename / init) and pattern sets.
///
/// Tempo lives in `TransportController`.
class PatternController extends SessionController {
  PatternController(super.session);

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.currentPatternIndex,
    session.slices.patternSettings,
    session.slices.patternList,
    session.slices.patternSets,
    session.slices.fxSlot(0),
  ];

  @override
  Object? selectKey() => (
    slices.currentPatternIndex.value,
    slices.patternSettings.version,
    slices.patternList.version,
    slices.patternSets.version,
    slices.fxSlot(0).value.type,
  );

  // ---- selection ----

  int get currentIndex => session.currentPatternIndex;
  GroovePattern get pattern => session.pattern;

  /// Pattern the engine is playing (differs from [currentIndex] while a
  /// switch waits for the loop end).
  ValueListenable<int> get playingIndex => session.playingPatternIndex;

  /// Pattern waiting for the loop end, or null.
  ValueListenable<int?> get queuedIndex => session.queuedPatternIndex;

  /// Pattern at [index] (INIT slots resolved).
  GroovePattern patternAt(int index) => session.patternAt(index);

  /// Display name of slot [index].
  String nameOf(int index) => session.project.patterns[index].name;

  /// True for slots that were never written (INIT).
  bool isEmptySlot(int index) => session.project.isEmptySlot(index);

  /// Selects [index]; while playing the switch happens at the loop end
  /// (unless [immediate]).
  void select(int index, {bool immediate = false}) {
    if (index == currentIndex && !session.isSwitchPending) return;
    session.switchPattern(index, immediate: immediate);
    session.emit(PerfEventType.pattern, <num>[index]);
  }

  void selectNext() => select((currentIndex + 1) % Project.patternCount);
  void selectPrevious() =>
      select((currentIndex + Project.patternCount - 1) % Project.patternCount);

  /// `A01`…`D64` label of [index].
  String labelOf(int index) => Project.patternLabel(index);

  // ---- pattern settings ----

  void _set(
    GroovePattern Function(GroovePattern) f,
    String label, {
    Object? coalesce,
    List<GlobalParam> send = const <GlobalParam>[],
  }) {
    // Values to send are taken from the edited copy: during a gesture the
    // model commit is throttled (§17.3), the engine is not.
    final p = f(session.pattern);
    session.updateCurrentPattern(f, undoLabel: label, coalesce: coalesce);
    for (final g in send) {
      session.commands.setGlobalParam(g, p.globalValue(g));
    }
  }

  void rename(String name) {
    final n = name.trim().isEmpty ? 'INIT' : name.trim();
    _set((p) => p.copyWith(name: n.length > 24 ? n.substring(0, 24) : n),
        'Rename pattern');
  }

  void setSwing(double v) => _set(
    (p) => p.copyWith(swing: v),
    'Swing',
    coalesce: #swing,
    send: const [GlobalParam.swing],
  );

  /// 1..8 bars. Steps beyond the new length are kept (hidden) like on the
  /// hardware.
  void setLengthBars(int bars) => _set(
    (p) => p.copyWith(lengthBars: bars),
    'Length',
    send: const [GlobalParam.length],
  );

  /// Sets the length to [bars] (1..8). Growing with [repeat] fills the new
  /// bars of every part with the existing loop (steps and per-step motion
  /// repeat cyclically), so the track keeps playing and can be varied bar by
  /// bar. Without [repeat] (or when shrinking) only the length changes;
  /// steps beyond the length stay hidden like on the hardware.
  void resizeBars(int bars, {bool repeat = true}) {
    final old = session.pattern.lengthBars;
    final n = bars.clamp(1, PeConst.maxBars).toInt();
    if (n == old) return;
    if (n < old || !repeat) {
      setLengthBars(n);
      return;
    }
    final from = old * PeConst.stepsPerBar;
    final to = n * PeConst.stepsPerBar;
    session.updateCurrentPattern(
      (p) => p.copyWith(
        lengthBars: n,
        parts: <Part>[for (final part in p.parts) _repeatPart(part, from, to)],
      ),
      undoLabel: 'Extend to $n bars',
    );
    session.resyncPattern();
  }

  static Part _repeatPart(Part part, int loop, int to) {
    final steps = List<SeqStep>.of(part.steps);
    for (var i = loop; i < to; i++) {
      steps[i] = steps[i % loop];
    }
    final motion = <PartParam, MotionLane>{
      for (final e in part.motion.entries)
        e.key: <double?>[
          for (var i = 0; i < e.value.length; i++)
            (i >= loop && i < to) ? e.value[i % loop] : e.value[i],
        ],
    };
    return part.copyWith(steps: steps, motion: motion);
  }

  /// BEAT. In classic mode (`GlobalSettings.classicMode`) the last step is reset to
  /// 16 (12 for triplet beats).
  void setBeat(Beat beat) {
    final classic = session.settings.classicMode;
    _set(
      (p) => p.copyWith(
        beat: beat,
        lastStep: classic ? beat.defaultLastStep : null,
      ),
      'Beat',
      send: <GlobalParam>[
        GlobalParam.beat,
        if (classic) GlobalParam.lastStep,
      ],
    );
  }

  /// LAST STEP 1..16: steps per bar that play (odd meters). Hidden steps
  /// keep their data.
  void setLastStep(int lastStep) => _set(
    (p) => p.copyWith(lastStep: lastStep),
    'Last step',
    send: const [GlobalParam.lastStep],
  );

  /// ROLL TYPE: 2..4 hits per rolled step.
  void setRollType(int hits) => _set(
    (p) => p.copyWith(rollType: hits),
    'Roll type',
    send: const [GlobalParam.rollType],
  );

  /// Slider scale of the ribbon arpeggiator.
  void setArpScale(ArpScale scale) => _set(
    (p) => p.copyWith(arpScale: scale),
    'Arp scale',
    send: const [GlobalParam.arpScaleMask],
  );

  /// Slider span 1..4 octaves.
  void setArpSpan(int octaves) => _set(
    (p) => p.copyWith(arpSpan: octaves),
    'Arp span',
    send: const [GlobalParam.arpSpan],
  );

  /// Whether swing applies to the current beat (classic rule: not for triplets).
  bool get swingActive => !(session.settings.classicMode && pattern.beat.isTriplet);

  void setLevel(double v) => _set(
    (p) => p.copyWith(level: v),
    'Pattern level',
    coalesce: #patternLevel,
    send: const [GlobalParam.patternLevel],
  );

  /// KEY pitch class 0..11.
  void setKey(int key) => _set((p) => p.copyWith(key: key), 'Key');

  void setScale(Scale scale) => _set((p) => p.copyWith(scale: scale), 'Scale');

  void setChordSet(int index) =>
      _set((p) => p.copyWith(chordSet: index), 'Chord set');

  void setGrooveType(int index) {
    final i = session.tables.clampIndex(PeTable.groove, index);
    _set(
      (p) => p.withTable(
        PatternTable.groove,
        i,
        session.tables.nameOf(PeTable.groove, i),
      ),
      'Groove',
      send: const [GlobalParam.grooveType],
    );
  }

  void setGrooveDepth(double v) => _set(
    (p) => p.copyWith(grooveDepth: v),
    'Groove depth',
    coalesce: #grooveDepth,
    send: const [GlobalParam.grooveDepth],
  );

  /// v2 API: FX slot 0's type (see `FxController` for all slots).
  void setMfxType(int index) {
    final i = session.tables.clampIndex(PeTable.mfx, index);
    _set(
      (p) => p.withTable(
        PatternTable.mfx,
        i,
        session.tables.nameOf(PeTable.mfx, i),
      ),
      'MFX type',
    );
    session.commands.setFxParam(0, FxParam.type, i.toDouble());
  }

  /// MFX HOLD (touch pad keeps the effect on after release).
  void setMfxHold(bool hold) {
    _set((p) => p.copyWith(mfxHold: hold), 'MFX hold');
    if (!hold) session.commands.setGlobalParam(GlobalParam.mfxOn, 0);
  }

  void setArpType(int index) {
    final i = session.tables.clampIndex(PeTable.arp, index);
    _set(
      (p) => p.withTable(
        PatternTable.arp,
        i,
        session.tables.nameOf(PeTable.arp, i),
      ),
      'Arp type',
    );
    session.commands.setGlobalParam(GlobalParam.arpType, i.toDouble());
  }

  /// CHAIN TO: pattern index that follows after [GroovePattern.chainRepeat]
  /// loops; null = off (loop forever).
  void setChainTo(int? to) =>
      _set((p) => p.copyWith(chainTo: to), 'Chain to');

  /// CHAIN REPEAT 1..64.
  void setChainRepeat(int repeat) =>
      _set((p) => p.copyWith(chainRepeat: repeat), 'Chain repeat');

  // ---- library ----

  /// First never-written (INIT) slot, or null when all 256 are used.
  int? get nextFreeSlot {
    for (var i = 0; i < Project.patternCount; i++) {
      if (session.project.isEmptySlot(i)) return i;
    }
    return null;
  }

  /// Indices of all written (non-INIT) slots, ascending.
  List<int> get usedSlots => <int>[
    for (var i = 0; i < Project.patternCount; i++)
      if (!session.project.isEmptySlot(i)) i,
  ];

  /// Creates a new, empty pattern (default kit, one part, current tempo) in
  /// the next free slot and selects it. One undo step. Returns the slot, or
  /// null when all slots are used.
  int? newPattern({String? name}) {
    final i = nextFreeSlot;
    if (i == null) {
      session.message.value = 'All ${Project.patternCount} pattern slots are used';
      return null;
    }
    final n = (name == null || name.trim().isEmpty)
        ? 'PATTERN ${i + 1}'
        : name.trim();
    final p = GroovePattern.init(
      name: n.length > 24 ? n.substring(0, 24) : n,
    ).copyWith(bpm: session.pattern.bpm, activeParts: 1);
    session.replacePattern(i, p, select: true, undoLabel: 'New pattern');
    session.emit(PerfEventType.pattern, <num>[i]);
    return i;
  }

  /// Copies the current pattern into the next free slot and selects it.
  int? duplicatePattern({String? name}) {
    final i = nextFreeSlot;
    if (i == null) {
      session.message.value = 'All ${Project.patternCount} pattern slots are used';
      return null;
    }
    saveAs(i, name: name);
    return i;
  }

  /// "Save as": copies the current pattern to [target] and selects it.
  void saveAs(int target, {String? name}) {
    final p = session.pattern;
    session.updateProject(
      (proj) => proj.withPattern(target, name == null ? p : p.copyWith(name: name)),
      undoLabel: 'Save pattern as',
    );
    select(target, immediate: !session.isPlaying);
  }

  /// Copies pattern [from] to [to] (does not change the selection).
  void copyPattern(int from, int to) {
    final p = session.patternAt(from);
    session.updateProject(
      (proj) => proj.withPattern(to, p),
      undoLabel: 'Copy pattern',
    );
    if (to == currentIndex) session.resyncPattern();
  }

  /// Resets slot [index] to INIT.
  void initPattern(int index) {
    session.updateProject(
      (proj) => proj.withPattern(index, Project.initPattern),
      undoLabel: 'Init pattern',
    );
    if (index == currentIndex) session.resyncPattern();
  }

  /// Swaps two slots.
  void swapPatterns(int a, int b) {
    final pa = session.project.patterns[a];
    final pb = session.project.patterns[b];
    session.updateProject(
      (proj) => proj.withPattern(a, pb).withPattern(b, pa),
      undoLabel: 'Swap patterns',
    );
    if (a == currentIndex || b == currentIndex) session.resyncPattern();
  }

  /// Replaces pattern [index] in one undo step (see
  /// `GrooveboxSession.replacePattern`).
  void replacePattern(
    int index,
    GroovePattern pattern, {
    bool select = false,
    bool commitAtLoopEnd = true,
    String undoLabel = 'Replace pattern',
  }) => session.replacePattern(
    index,
    pattern,
    select: select,
    commitAtLoopEnd: commitAtLoopEnd,
    undoLabel: undoLabel,
  );

  // ---- pattern sets ----

  /// Pattern index assigned to pattern-set [group] (0..7) / [pad] (0..15).
  int? patternSet(int group, int pad) => session.project.patternSets[group][pad];

  void assignPatternSet(int group, int pad, int? patternIndex) =>
      session.updateProject(
        (p) => p.withPatternSet(group, pad, patternIndex),
        undoLabel: 'Pattern set',
      );

  // ---- pattern utilities (v3) ----

  /// Shift Note: transposes the notes of [parts] (default: all non-drum
  /// parts) by [semitones] (±24).
  void shiftNotes(int semitones, {Iterable<int>? parts}) {
    final pat = pattern;
    final targets = parts ??
        <int>[
          for (var i = 0; i < PeConst.numParts; i++)
            if (pat.parts[i].kind != PartKind.drum) i,
        ];
    final d = semitones.clamp(-24, 24).toInt();
    if (d == 0) return;
    session.updateCurrentPattern((p) {
      var next = p;
      for (final i in targets) {
        next = next.updatePart(
          i,
          (x) => x.copyWith(
            steps: <SeqStep>[for (final st in x.steps) st.on ? st.transposed(d) : st],
          ),
        );
      }
      return next;
    }, undoLabel: 'Shift notes');
    session.resyncPattern();
  }

  /// Compare: while on, the engine plays the last saved (undo-free) version
  /// [savedPattern] of the current pattern; off restores the edited one.
  bool get comparing => _comparing;
  bool _comparing = false;

  void setCompare(bool on, {required GroovePattern savedPattern}) {
    if (on == _comparing) return;
    _comparing = on;
    if (on) {
      session.auditionPattern(savedPattern);
    } else {
      session.resyncPattern();
    }
    notifyListeners();
  }
}
