import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';
import '../data/repository/project_repository_base.dart';
import '../data/repository/sample_store_base.dart';
import 'perf/perf_counters.dart';
import 'readouts.dart';
import 'slices.dart';
import 'table_resolver.dart';
import 'undo_stack.dart';

/// Monotonic clock used by the session (injectable for tests).
typedef SessionClock = Duration Function();

/// Per-frame information passed to tick listeners.
@immutable
final class TickInfo {
  const TickInfo({
    required this.now,
    required this.playing,
    required this.step,
    required this.enteredSteps,
    required this.loopCount,
    required this.lengthSteps,
    this.tick = -1,
    this.outEvents = const <OutEvent>[],
  });

  final Duration now;
  final bool playing;

  /// Step currently sounding, -1 when stopped.
  final int step;

  /// Steps that started since the previous tick, in order (usually 0 or 1
  /// entries; more after a dropped frame).
  final List<int> enteredSteps;
  final int loopCount;

  /// Length (steps) of the pattern the engine is playing.
  final int lengthSteps;

  /// Loop tick ([PeConst.ppqn]) at this frame, -1 when stopped.
  final int tick;

  /// Engine output events polled this frame (sequencer / arp / ribbon
  /// notes, loop starts, BPM scan done).
  final List<OutEvent> outEvents;
}

/// Completion of a queued pattern switch (see
/// [GrooveboxSession.switchPattern]'s `tag`).
typedef SwitchListener = void Function(int index, Object? tag);

/// State of a pattern switch waiting for the engine's loop end.
final class _PendingSwitch {
  _PendingSwitch(
    this.index,
    this.loopAtRequest,
    this.requestedAt, {
    this.countIn = false,
    this.tag,
    this.background = false,
  });

  /// Song mode: the displayed (current) pattern stays the PLAYING one while
  /// this switch waits; it follows at completion, and edits keep going to
  /// the ACTIVE buffer.
  final bool background;

  final int index;
  final int loopAtRequest;
  final Duration requestedAt;
  final bool countIn;
  final Object? tag;
  bool sawPending = false;

  /// Pattern-data edits sent to PENDING while waiting; replayed to ACTIVE
  /// after the commit (absolute values, so replaying is idempotent).
  final List<EngineCommand> edits = <EngineCommand>[];
}

/// An open continuous-control gesture (see [GrooveboxSession.beginGesture]).
final class _Gesture {
  _Gesture(this.id, this.label, this.start, this.startedAt);

  final Object id;
  String? label;

  /// Project before the gesture (undo checkpoint).
  final Project start;
  final Duration startedAt;
  Duration lastCommit = Duration.zero;
  bool undoable = false;
  bool checkpointed = false;
  bool changed = false;

  /// Throttled model updates by coalesce key (latest wins, first-seen order).
  final Map<Object, Project Function(Project)> pending =
      <Object, Project Function(Project)>{};
}

/// Owns the engine, the immutable [Project], undo/redo, persistence and the
/// per-frame tick. All view-model controllers share one session.
///
/// Model changes go through [updateProject] / [updatePattern] /
/// [updatePart]; engine commands through [send] (pattern data is routed to
/// the PENDING buffer automatically while a pattern switch waits for the
/// loop end). Structural changes call [resyncPattern].
class GrooveboxSession extends ChangeNotifier {
  GrooveboxSession({
    required this.engine,
    required Project project,
    this.repository,
    SampleStore? sampleStore,
    PlatformServices? platform,
    SessionClock? clock,
    this.audioWarning,
    this.storageWarning,
    int undoLimit = 100,
  }) : sampleStore = sampleStore ?? MemorySampleStore(),
       platform = platform ?? MemoryPlatformServices(),
       clock = clock ?? _stopwatchClock(),
       _undo = UndoStack<Project>(limit: undoLimit) {
    tables = engine.tables.isUsable ? engine.tables : EngineTables.fallback;
    resolver = TableResolver(tables);
    _project = resolver.resolveProject(project);
    slices = SessionSlices(
      playingPatternIndex: playingPatternIndex,
      queuedPatternIndex: queuedPatternIndex,
      soloParts: soloParts,
    );
    _syncSlices();
    _syncUndo();
    _sink = _RoutingSink(this);
    _raw = _RawSink(this);
    pushSettings();
    _pushPatternNow(_project.currentPatternIndex);
    playingPatternIndex.value = _project.currentPatternIndex;
  }

  /// Minimum spacing of model commits during a gesture (≤ 30 Hz).
  static const Duration gestureCommitInterval = Duration(milliseconds: 33);

  static SessionClock _stopwatchClock() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  static const int _maxRetryQueue = 16384;

  final AudioEngine engine;
  final ProjectRepositoryBase? repository;
  final SampleStore sampleStore;
  final PlatformServices platform;
  final SessionClock clock;

  /// Non-null when the real audio engine could not be started (silent mode).
  final String? audioWarning;

  /// Non-null when the saved project could not be loaded.
  final String? storageWarning;

  /// Engine tables (fallback tables if the engine reported none).
  late final EngineTables tables;
  late final TableResolver resolver;

  late Project _project;
  late final _RoutingSink _sink;
  late final _RawSink _raw;
  final UndoStack<Project> _undo;
  final Queue<EngineCommand> _retry = ListQueue<EngineCommand>();

  final EngineReadouts readouts = EngineReadouts();

  /// Fine-grained listenables (§17). Prefer these over listening to the
  /// session itself.
  late final SessionSlices slices;

  /// True while a continuous-control gesture is open.
  final ValueNotifier<bool> gestureActive = ValueNotifier<bool>(false);
  _Gesture? _gesture;

  /// Pattern the engine is playing (ACTIVE buffer).
  final ValueNotifier<int> playingPatternIndex = ValueNotifier<int>(0);

  /// Pattern waiting for the loop end, or null.
  final ValueNotifier<int?> queuedPatternIndex = ValueNotifier<int?>(null);

  /// REC armed / recording (owned by `TransportController`, read by the
  /// recorders).
  final ValueNotifier<bool> recording = ValueNotifier<bool>(false);

  /// True while a count-in plays (recording starts afterwards).
  final ValueNotifier<bool> countingIn = ValueNotifier<bool>(false);

  /// Last user-visible message (errors, confirmations). The UI may show it
  /// as a snackbar/toast and clear it.
  final ValueNotifier<String?> message = ValueNotifier<String?>(null);

  /// True while the transport is paused (resume continues at the position).
  final ValueNotifier<bool> paused = ValueNotifier<bool>(false);

  /// Soloed parts (not saved). Non-empty = every other part is muted.
  final ValueNotifier<Set<int>> soloParts = ValueNotifier<Set<int>>(<int>{});

  /// Live transpose in semitones −24..24 (synth-kind parts; not saved).
  final ValueNotifier<int> transpose = ValueNotifier<int>(0);

  /// Note offset of the playing song position (added to [transpose]).
  int songNoteOffset = 0;

  /// Set by the song player while a song plays (disables pattern chains).
  bool songMode = false;

  /// Tempo kept while [GlobalSettings.tempoLock] is on.
  double? _lockedBpm;

  int _selectedPart = 0;
  bool _disposed = false;
  Ticker? _ticker;

  _PendingSwitch? _switch;
  int _activeStartLoop = 0;
  bool _awaitPlayAck = false;
  Duration _playRequestedAt = Duration.zero;
  int _lastStep = -1;
  Duration _stepStartedAt = Duration.zero;
  Duration _lastGc = Duration.zero;
  int _countInLength = 0;

  /// Set by the performance controller while step jump is held (playhead
  /// moves non-sequentially).
  bool stepJumpActive = false;

  final List<void Function(TickInfo)> _tickListeners =
      <void Function(TickInfo)>[];
  final List<void Function(PerfEvent)> _eventListeners =
      <void Function(PerfEvent)>[];
  final List<SwitchListener> _switchListeners = <SwitchListener>[];

  /// Audio of loaded samples by audio key (needed for offline export and
  /// slicing; the web store is memory-only anyway).
  final Map<String, SampleBuffer> audioCache = <String, SampleBuffer>{};

  /// Sample slots whose audio is loaded in the engine. Call
  /// [syncLoadedSamples] after changing it.
  final Set<int> loadedSampleSlots = <int>{};

  /// Publishes [loadedSampleSlots] changes ([SessionSlices.loadedSamples]).
  void syncLoadedSamples() =>
      slices.loadedSamples.value = loadedSampleSlots.length;

  // ---------------------------------------------------------------------------
  // Model access
  // ---------------------------------------------------------------------------

  Project get project => _project;

  int get currentPatternIndex => _project.currentPatternIndex;

  /// The pattern at [index] as the engine sees it (INIT slots resolved).
  GroovePattern patternAt(int index) => resolver.forEngine(_project, index);

  /// The current (displayed / edited) pattern.
  GroovePattern get pattern => patternAt(currentPatternIndex);

  /// The pattern the engine is playing.
  GroovePattern get playingPattern => patternAt(playingPatternIndex.value);

  int get selectedPart => _selectedPart;
  Part get part => pattern.parts[_selectedPart];

  GlobalSettings get settings => _project.settings;

  bool get isPlaying => readouts.playing.value;
  bool get isRecording => recording.value;
  bool get isSwitchPending => _switch != null;

  void selectPart(int part) {
    final p = part.clamp(0, PeConst.numParts - 1).toInt();
    if (p == _selectedPart) return;
    _selectedPart = p;
    slices.selectedPart.value = p;
    _watchCountdown = 0; // refresh the readout watch list next tick
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    PerfCounters.notify();
    super.notifyListeners();
  }

  /// Replaces the project, syncs the slices and (if [notify]) notifies the
  /// legacy session listeners.
  void _commitProject(Project next, {bool notify = true}) {
    _project = next;
    if (_disposed) return;
    _syncSlices();
    if (notify) notifyListeners();
  }

  void _syncSlices() {
    if (_disposed) return;
    final pat = pattern;
    slices.syncProject(
      _project,
      pat,
      effectiveBpm: lockedBpm ?? pat.bpm,
      effective: effectiveMutes(pat),
    );
  }

  void _syncUndo() => slices.syncUndo(
    UndoSlice(_undo.canUndo, _undo.canRedo, _undo.undoLabel, _undo.redoLabel),
  );

  void _syncTransport() {
    slices.transport.value = paused.value
        ? TransportState.paused
        : (readouts.playing.value
              ? TransportState.playing
              : TransportState.stopped);
  }

  // ---------------------------------------------------------------------------
  // Model mutation
  // ---------------------------------------------------------------------------

  /// Replaces the project with `update(project)`.
  ///
  /// [undoLabel] non-null records an undo checkpoint (coalesced by
  /// [coalesce] within 2 s). Does NOT send engine commands – callers send
  /// the matching precise commands or call [resyncPattern].
  ///
  /// While a gesture is open ([beginGesture]) coalescing updates
  /// ([coalesce] non-null) are throttled to [gestureCommitInterval] (latest
  /// wins), make no undo checkpoint and no save of their own; [endGesture]
  /// records one undo step and one save. [notify] false skips the legacy
  /// session notification (slices still update).
  void updateProject(
    Project Function(Project) update, {
    String? undoLabel,
    Object? coalesce,
    bool save = true,
    bool notify = true,
  }) {
    final g = _gesture;
    if (g != null) {
      if (undoLabel != null) {
        g.undoable = true;
        g.label ??= undoLabel;
      }
      if (coalesce != null) {
        g.pending.remove(coalesce);
        g.pending[coalesce] = update;
        if (clock() - g.lastCommit >= gestureCommitInterval) {
          _flushGesture();
        }
        return;
      }
      // Discrete edit inside a gesture: keep order, part of the gesture's
      // undo step.
      _flushGesture(notify: false);
      final next = update(_project);
      if (identical(next, _project)) return;
      _gestureCheckpoint(g);
      g.changed = true;
      _commitProject(next, notify: notify);
      return;
    }
    final next = update(_project);
    if (identical(next, _project)) return;
    if (undoLabel != null) {
      _undo.checkpoint(
        _project,
        undoLabel,
        coalesceKey: coalesce,
        now: clock(),
      );
    }
    _commitProject(next, notify: notify);
    if (undoLabel != null) _syncUndo();
    if (save) repository?.scheduleSave(_project);
  }

  // ---------------------------------------------------------------------------
  // Gestures (continuous controls, §17.3)
  // ---------------------------------------------------------------------------

  /// Whether a gesture is open.
  bool get inGesture => _gesture != null;

  /// Id of the open gesture, or null.
  Object? get gestureId => _gesture?.id;

  /// Opens a continuous-control gesture (knob/slider/BPM drag). Engine
  /// commands still go out immediately; model commits are throttled to
  /// ≤ 30 Hz and the whole gesture becomes ONE undo step ([label] or the
  /// first edit's label) and one save when [endGesture] is called.
  void beginGesture(Object id, {String? label}) {
    if (_disposed) return;
    if (_gesture != null) endGesture();
    _gesture = _Gesture(id, label, _project, clock());
    gestureActive.value = true;
  }

  /// Ends the open gesture (ignored when [id] is given and differs).
  void endGesture([Object? id]) {
    final g = _gesture;
    if (g == null || (id != null && id != g.id)) return;
    _flushGesture();
    _gesture = null;
    slices.setBpmOverride(null, lockedBpm ?? pattern.bpm);
    _undo.breakCoalescing();
    _syncUndo();
    if (g.changed) repository?.scheduleSave(_project);
    gestureActive.value = false;
  }

  void _gestureCheckpoint(_Gesture g) {
    if (g.checkpointed || !g.undoable) return;
    g.checkpointed = true;
    _undo.checkpoint(g.start, g.label ?? 'Edit', now: clock());
    _undo.breakCoalescing();
    _syncUndo();
  }

  /// Applies the throttled updates of the open gesture.
  void _flushGesture({bool notify = true}) {
    final g = _gesture;
    if (g == null || g.pending.isEmpty) return;
    g.lastCommit = clock();
    final updates = List<Project Function(Project)>.of(g.pending.values);
    g.pending.clear();
    final before = _project;
    var next = before;
    for (final u in updates) {
      _project = next; // closures may read session state
      next = u(next);
    }
    _project = before;
    if (identical(next, before)) return;
    _gestureCheckpoint(g);
    g.changed = true;
    _commitProject(next, notify: notify);
  }

  /// Shows [bpm] in [SessionSlices.bpm] immediately during a gesture.
  void previewBpm(double bpm) {
    if (_gesture != null) slices.setBpmOverride(bpm, bpm);
  }

  /// Updates pattern [index] (INIT slots are materialized first).
  void updatePattern(
    int index,
    GroovePattern Function(GroovePattern) update, {
    String? undoLabel,
    Object? coalesce,
    bool save = true,
    bool notify = true,
  }) => updateProject(
    (p) => p.withPattern(index, update(resolver.forEngine(p, index))),
    undoLabel: undoLabel,
    coalesce: coalesce,
    save: save,
    notify: notify,
  );

  /// Updates the current pattern.
  void updateCurrentPattern(
    GroovePattern Function(GroovePattern) update, {
    String? undoLabel,
    Object? coalesce,
    bool save = true,
    bool notify = true,
  }) => updatePattern(
    currentPatternIndex,
    update,
    undoLabel: undoLabel,
    coalesce: coalesce,
    save: save,
    notify: notify,
  );

  /// Updates [part] of the current pattern.
  void updatePart(
    int part,
    Part Function(Part) update, {
    String? undoLabel,
    Object? coalesce,
    bool save = true,
    bool notify = true,
  }) => updateCurrentPattern(
    (p) => p.updatePart(part, update),
    undoLabel: undoLabel,
    coalesce: coalesce,
    save: save,
    notify: notify,
  );

  /// Records an undo checkpoint without changing anything (e.g. before a
  /// motion recording pass that changes the model step by step).
  void checkpoint(String label) {
    _undo.checkpoint(_project, label, now: clock());
    _undo.breakCoalescing();
    _syncUndo();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Undo / redo
  // ---------------------------------------------------------------------------

  bool get canUndo => _undo.canUndo;
  bool get canRedo => _undo.canRedo;
  String? get undoLabel => _undo.undoLabel;
  String? get redoLabel => _undo.redoLabel;

  /// Undo restores patterns, pattern sets and songs (settings, sample
  /// library and event recordings are not part of the undo history).
  void undo() {
    if (_gesture != null) endGesture();
    _restore(_undo.undo(_project), 'Undo');
  }

  void redo() {
    if (_gesture != null) endGesture();
    _restore(_undo.redo(_project), 'Redo');
  }

  void _restore(UndoEntry<Project>? entry, String verb) {
    if (entry == null) return;
    _project = _project.copyWith(
      patterns: entry.state.patterns,
      patternSets: entry.state.patternSets,
      songs: entry.state.songs,
    );
    resyncPattern();
    repository?.scheduleSave(_project);
    message.value = '$verb: ${entry.label}';
    _syncUndo();
    _commitProject(_project);
  }

  // ---------------------------------------------------------------------------
  // Engine commands
  // ---------------------------------------------------------------------------

  /// Typed command sink for controllers. Pattern data goes to PENDING while
  /// a switch waits (see class docs); performance commands go directly.
  EngineCommands get commands => _sink;

  /// Sends [c] with automatic routing (see [commands]).
  void send(EngineCommand c) => _route(c);

  void _route(EngineCommand c) {
    final sw = _switch;
    if (c.isPatternData && sw != null && !sw.background) {
      _sendRaw(EngineCommand.setEditTarget(EditTarget.pending));
      _sendRaw(c);
      _sendRaw(EngineCommand.setEditTarget(EditTarget.active));
      sw.edits.add(c);
    } else {
      _sendRaw(c);
    }
  }

  /// Sends in order; on a full engine queue the command is kept and retried
  /// on the next tick (later commands queue behind it).
  void _sendRaw(EngineCommand c) {
    if (_disposed) return;
    if (_retry.isNotEmpty || !_tryRun(c)) {
      if (_retry.length >= _maxRetryQueue) {
        debugPrint('GrooveboxSession: retry queue overflow, dropping');
        _retry.removeFirst();
      }
      _retry.add(c);
    }
  }

  bool _tryRun(EngineCommand c) {
    try {
      engine.send(c);
      PerfCounters.command(4 + 4 * c.args.length + (c.data?.length ?? 0));
      return true;
    } on PulseEngineException catch (e) {
      if (e.isQueueFull) return false;
      debugPrint('GrooveboxSession: engine error: $e');
      return true;
    } on StateError catch (e) {
      debugPrint('GrooveboxSession: $e');
      return true;
    }
  }

  void _flushRetry() {
    while (_retry.isNotEmpty) {
      if (!_tryRun(_retry.first)) return;
      _retry.removeFirst();
    }
  }

  bool get hasPendingEngineCommands => _retry.isNotEmpty;

  /// Pushes pattern [index] to the PENDING buffer and commits it now.
  void _pushPatternNow(
    int index, {
    PushOverrides? overrides,
    void Function(EngineCommands sink)? extra,
  }) {
    _raw.setEditTarget(EditTarget.pending);
    final o = overrides ?? pushOverrides(index);
    _pushBody(patternAt(index), o, extra);
    _notePushedMutes(patternAt(index), o);
    _raw.setEditTarget(EditTarget.active);
    _raw.commitPending(CommitMode.now);
    _sendFxOn(index);
  }

  /// Whether patterns go to the engine as one binary blob (W2).
  bool get usesPatternBlobs {
    final e = engine;
    return e is EngineWire && (e as EngineWire).supportsPatternBlobs;
  }

  final PatternBlobEncoder _blobEncoder = PatternBlobEncoder();
  static final Expando<_BlobCacheEntry> _blobCache = Expando<_BlobCacheEntry>(
    'patternBlob',
  );

  /// Blob of [p] with overrides [o] (cached per pattern revision = pattern
  /// identity; models are immutable, so an edit invalidates implicitly).
  Uint8List patternBlob(
    GroovePattern p,
    PushOverrides o, {
    void Function(EngineCommands sink)? extra,
    List<EngineCommand>? passthrough,
  }) {
    final key = _BlobCacheEntry.keyOf(o);
    if (extra == null) {
      final hit = _blobCache[p];
      if (hit != null && hit.key == key) {
        passthrough?.addAll(hit.passthrough);
        return hit.bytes;
      }
    }
    final enc = _blobEncoder..reset();
    p.pushTo(enc, overrides: o);
    extra?.call(enc);
    final bytes = enc.build();
    final pass = List<EngineCommand>.of(enc.passthrough);
    passthrough?.addAll(pass);
    if (extra == null) _blobCache[p] = _BlobCacheEntry(key, bytes, pass);
    return bytes;
  }

  /// The pattern data of a full push into the current edit target (PENDING):
  /// one blob when the engine supports it, else the command sequence.
  void _pushBody(
    GroovePattern p,
    PushOverrides o,
    void Function(EngineCommands sink)? extra,
  ) {
    if (!usesPatternBlobs) {
      p.pushTo(_raw, overrides: o);
      extra?.call(_raw);
      return;
    }
    final pass = <EngineCommand>[];
    final blob = patternBlob(p, o, extra: extra, passthrough: pass);
    _sendRaw(EngineCommand.loadPatternBlob(blob, EditTarget.pending));
    pass.forEach(_sendRaw);
  }

  /// Records the mutes a full pattern push leaves in the engine (so
  /// [pushEffectiveMutes] sends only real changes).
  void _notePushedMutes(GroovePattern p, PushOverrides o) {
    _sentMutes = o.mutes != null
        ? List<bool>.of(o.mutes!)
        : <bool>[for (final x in p.parts) x.muted];
  }

  /// Plays [pattern] (not stored in the project) in place of the current
  /// one – e.g. Compare. Committed at the loop end while playing; call
  /// [resyncPattern] to return to the project's pattern.
  void auditionPattern(GroovePattern pattern) {
    _raw.setEditTarget(EditTarget.pending);
    _pushBody(
      resolver.resolvePattern(pattern),
      pushOverrides(currentPatternIndex),
      null,
    );
    _sentMutes = null;
    _raw
      ..setEditTarget(EditTarget.active)
      ..commitPending(isPlaying ? CommitMode.atLoopEnd : CommitMode.now);
  }

  /// Engine overrides for pushing pattern [index]: effective mutes while a
  /// solo is active, the locked tempo while tempo lock is on.
  PushOverrides pushOverrides(int index) {
    final solo = soloParts.value;
    final p = patternAt(index);
    return PushOverrides(
      mutes: solo.isEmpty ? null : effectiveMutes(p),
      bpm: settings.tempoLock ? (_lockedBpm ??= p.bpm) : null,
    );
  }

  /// Mute state the engine should use for [pattern] (stored mutes + solo).
  List<bool> effectiveMutes(GroovePattern pattern) {
    final solo = soloParts.value;
    return <bool>[
      for (var i = 0; i < PeConst.numParts; i++)
        pattern.parts[i].muted || (solo.isNotEmpty && !solo.contains(i)),
    ];
  }

  /// Effective mutes last sent to the engine (null = unknown → send all).
  List<bool>? _sentMutes;

  /// Sends the effective mutes of the displayed pattern to the engine (only
  /// the parts whose effective mute changed since the last call).
  void pushEffectiveMutes() {
    final m = effectiveMutes(pattern);
    final sent = _sentMutes;
    for (var i = 0; i < m.length; i++) {
      if (sent != null && sent[i] == m[i]) continue;
      commands.setPartParam(i, PartParam.mute, m[i] ? 1 : 0);
    }
    _sentMutes = m;
    slices.syncMutes(
      <bool>[for (final p in pattern.parts) p.muted],
      m,
    );
  }

  /// Stored mute of [part] of the current pattern (§17.4): engine command
  /// for the effective state + mute slices only. Not undoable, no session
  /// notification; saved with the pattern.
  void setPartMute(int part, bool muted) {
    if (part < 0 || part >= PeConst.numParts) return;
    if (pattern.parts[part].muted == muted) return;
    updatePart(
      part,
      (x) => x.withParam(PartParam.mute, muted ? 1 : 0),
      notify: false,
    );
    pushEffectiveMutes();
  }

  /// FX ON states (performance) of pattern [index]: slots 1/2 always, slot 0
  /// only when stored on (otherwise the touch pad / MFX hold owns it).
  void _sendFxOn(int index) {
    final p = patternAt(index);
    for (var s = 0; s < p.fx.length; s++) {
      if (s == 0 && !p.fx[0].on) continue;
      _raw.setFxParam(s, FxParam.on, p.fx[s].on ? 1 : 0);
    }
  }

  /// Tempo the locked transport keeps (null when tempo lock is off).
  double? get lockedBpm => settings.tempoLock ? (_lockedBpm ?? pattern.bpm) : null;

  /// Sets the locked tempo (tempo lock on) and sends it.
  void setLockedBpm(double bpm) {
    _lockedBpm = GlobalParam.bpm.clamp(bpm);
    commands.setGlobalParam(GlobalParam.bpm, _lockedBpm!);
    slices.bpm.value = _lockedBpm!;
  }

  /// Turns tempo lock on/off (keeps the current tempo when turned on).
  void setTempoLock(bool on) {
    _lockedBpm = on ? playingPattern.bpm : null;
    updateProject((p) => p.copyWith(settings: p.settings.copyWith(tempoLock: on)));
    if (!on) commands.setGlobalParam(GlobalParam.bpm, pattern.bpm);
  }

  /// Toggles solo of [part] (multiple solo allowed).
  void setSolo(int part, bool on) {
    if (soloParts.value.contains(part) == on) return;
    final next = Set<int>.of(soloParts.value);
    on ? next.add(part) : next.remove(part);
    soloParts.value = next;
    pushEffectiveMutes();
  }

  /// Releases all solos.
  void clearSolo() {
    if (soloParts.value.isEmpty) return;
    soloParts.value = <int>{};
    pushEffectiveMutes();
  }

  /// Sets the live transpose (−24..24) and sends transpose + song offset.
  void setTranspose(int semitones) {
    transpose.value = semitones.clamp(-24, 24).toInt();
    sendTranspose();
  }

  /// Sends PE_G_TRANSPOSE = live transpose + song note offset.
  void sendTranspose() => commands.setGlobalParam(
    GlobalParam.transpose,
    (transpose.value + songNoteOffset).clamp(-24, 24).toDouble(),
  );

  /// Re-sends the whole current pattern atomically (PENDING + commit now).
  /// Use after structural model changes (undo, paste, import, init...).
  /// A switch waiting for the loop end is completed immediately.
  void resyncPattern() {
    _switch = null;
    queuedPatternIndex.value = null;
    countingIn.value = false;
    _pushPatternNow(currentPatternIndex);
    playingPatternIndex.value = currentPatternIndex;
  }

  /// Sends the performance-scoped settings (master, metronome level, input,
  /// master tune, tube).
  void pushSettings() {
    final s = _project.settings;
    _raw
      ..setGlobalParam(GlobalParam.masterLevel, s.masterLevel)
      ..setGlobalParam(GlobalParam.metronomeLevel, s.metronomeLevel)
      ..setGlobalParam(GlobalParam.audioInThru, s.audioInThru ? 1 : 0)
      ..setGlobalParam(GlobalParam.inputGain, s.inputGain)
      ..setGlobalParam(GlobalParam.masterTune, s.masterTune)
      ..setGlobalParam(GlobalParam.tubeOn, s.tubeOn ? 1 : 0)
      ..setGlobalParam(GlobalParam.tubeGain, s.tubeGain);
  }

  // ---------------------------------------------------------------------------
  // Transport & pattern switching (primitives; see TransportController)
  // ---------------------------------------------------------------------------

  /// Selects pattern [index]. While playing, the engine switches at the end
  /// of the current loop (the UI shows the new pattern immediately, edits go
  /// to it); when stopped, immediately.
  ///
  /// [overrides] replace the default [pushOverrides]; [extra] appends
  /// pattern data (e.g. timed events) to the pushed buffer; [tag] is passed
  /// to switch listeners when a queued switch completes (song player).
  /// [silent] pushes an empty pattern of the same length instead (song end).
  /// While [songMode] is on and the transport plays, a queued switch is a
  /// *background* switch: the current (displayed / edited) pattern stays the
  /// playing one until the switch completes.
  void switchPattern(
    int index, {
    bool immediate = false,
    PushOverrides? overrides,
    void Function(EngineCommands sink)? extra,
    Object? tag,
    bool silent = false,
  }) {
    final i = index.clamp(0, Project.patternCount - 1).toInt();
    final background = songMode && isPlaying && !immediate;
    if (_gesture != null) endGesture();
    if (!background) {
      _project = _project.copyWith(currentPatternIndex: i);
      _syncSlices();
      repository?.scheduleSave(_project);
    }
    if (!isPlaying || immediate) {
      _switch = null;
      queuedPatternIndex.value = null;
      _pushPatternNow(i, overrides: overrides, extra: extra);
      playingPatternIndex.value = i;
      _activeStartLoop = engine.loopCount;
    } else {
      _raw.setEditTarget(EditTarget.pending);
      final p = patternAt(i);
      if (silent) {
        _raw
          ..clearPattern()
          ..setGlobalParam(GlobalParam.bpm, overrides?.bpm ?? p.bpm)
          ..setGlobalParam(GlobalParam.length, p.lengthSteps.toDouble())
          ..setGlobalParam(GlobalParam.beat, p.beat.value.toDouble());
        extra?.call(_raw);
      } else {
        final o = overrides ?? pushOverrides(i);
        _pushBody(p, o, extra);
        _notePushedMutes(p, o);
      }
      _raw.setEditTarget(EditTarget.active);
      _raw.commitPending(CommitMode.atLoopEnd);
      _switch = _PendingSwitch(
        i,
        engine.loopCount,
        clock(),
        tag: tag,
        background: background,
      );
      queuedPatternIndex.value = i;
    }
    notifyListeners();
  }

  void addSwitchListener(SwitchListener l) => _switchListeners.add(l);
  void removeSwitchListener(SwitchListener l) => _switchListeners.remove(l);

  /// Replaces pattern [index] with [pattern] as ONE undo step (used by
  /// pattern import and the future Agent Link / MCP `pattern.put`).
  ///
  /// Table names in [pattern] are resolved against the engine tables
  /// (queries allowed). If [index] is the current pattern (or [select] is
  /// true) the engine is updated: while playing and [commitAtLoopEnd], the
  /// new data is committed at the end of the current loop, else immediately.
  void replacePattern(
    int index,
    GroovePattern pattern, {
    bool select = false,
    bool commitAtLoopEnd = true,
    String undoLabel = 'Replace pattern',
  }) {
    final i = index.clamp(0, Project.patternCount - 1).toInt();
    final resolved = resolver.resolvePattern(pattern);
    updateProject((p) => p.withPattern(i, resolved), undoLabel: undoLabel);
    _undo.breakCoalescing();
    if (select || i == currentPatternIndex) {
      if (isPlaying && commitAtLoopEnd) {
        switchPattern(i);
      } else {
        switchPattern(i, immediate: true);
      }
    }
  }

  /// Starts playback from step 0 (optionally after a count-in of
  /// [countInBars] bars with the metronome: the engine plays an empty
  /// pattern of that length, then switches to the real one at its loop end).
  void play({int countInBars = 0}) {
    _switch = null;
    queuedPatternIndex.value = null;
    if (countInBars > 0) {
      final p = pattern;
      _countInLength = countInBars * PeConst.stepsPerBar;
      _raw
        ..setEditTarget(EditTarget.pending)
        ..clearPattern()
        ..setGlobalParam(GlobalParam.bpm, p.bpm)
        ..setGlobalParam(GlobalParam.length, _countInLength.toDouble())
        ..setGlobalParam(GlobalParam.beat, Beat.sixteenth.value.toDouble())
        ..setEditTarget(EditTarget.active)
        ..commitPending(CommitMode.now)
        ..play()
        ..setEditTarget(EditTarget.pending);
      final o = pushOverrides(currentPatternIndex);
      _pushBody(p, o, null);
      _notePushedMutes(p, o);
      _raw
        ..setEditTarget(EditTarget.active)
        ..commitPending(CommitMode.atLoopEnd);
      _switch = _PendingSwitch(
        currentPatternIndex,
        0,
        clock(),
        countIn: true,
      );
      countingIn.value = true;
    } else {
      _raw.play();
      countingIn.value = false;
    }
    playingPatternIndex.value = currentPatternIndex;
    _activeStartLoop = 0;
    _awaitPlayAck = true;
    _playRequestedAt = clock();
    _lastStep = -1;
    readouts.playing.value = true;
    paused.value = false;
    _syncTransport();
    _emit(PerfEventType.play);
    notifyListeners();
  }

  /// PAUSE: stops the clock, keeps the position (voices released).
  void pause() {
    if (!isPlaying) return;
    _raw.pause();
    _awaitPlayAck = false;
    readouts.playing.value = false;
    paused.value = true;
    _syncTransport();
    notifyListeners();
  }

  /// Continues from the paused position (stopped: plays from step 1).
  void resume() {
    if (!paused.value) {
      if (!isPlaying) play();
      return;
    }
    _raw.resume();
    paused.value = false;
    readouts.playing.value = true;
    _awaitPlayAck = false;
    _lastStep = -1;
    _syncTransport();
    notifyListeners();
  }

  /// Stops playback and releases voices. A waiting switch / count-in is
  /// resolved so the engine holds the displayed pattern.
  void stop() {
    _raw
      ..stop()
      ..allNotesOff();
    if (_switch != null) {
      _switch = null;
      queuedPatternIndex.value = null;
      countingIn.value = false;
      _pushPatternNow(currentPatternIndex);
    }
    playingPatternIndex.value = currentPatternIndex;
    readouts.playing.value = false;
    readouts.playhead.value = -1;
    paused.value = false;
    _lastStep = -1;
    _syncTransport();
    _emit(PerfEventType.stop);
    notifyListeners();
  }

  /// Step duration of the playing pattern.
  Duration get stepDuration {
    final p = countingIn.value ? pattern : playingPattern;
    final beat = countingIn.value ? Beat.sixteenth : p.beat;
    return Duration(microseconds: (beat.stepSeconds(p.bpm) * 1e6).round());
  }

  /// Fraction 0..1 of the current step that has elapsed at [now] (estimated
  /// from the tick at which the step started).
  double stepPhase(Duration now) {
    final d = stepDuration.inMicroseconds;
    if (d <= 0) return 0;
    final f = (now - _stepStartedAt).inMicroseconds / d;
    return f.clamp(0.0, 0.999).toDouble();
  }

  /// Length in steps of what the engine is playing.
  int get engineLengthSteps =>
      countingIn.value ? _countInLength : playingPattern.lengthSteps;

  // ---------------------------------------------------------------------------
  // Performance events (event recorder)
  // ---------------------------------------------------------------------------

  void addEventListener(void Function(PerfEvent) l) => _eventListeners.add(l);
  void removeEventListener(void Function(PerfEvent) l) =>
      _eventListeners.remove(l);

  /// Publishes a performance event (absolute time in ms since session
  /// start; the event recorder makes it relative).
  void emit(PerfEventType type, [List<num> args = const <num>[]]) =>
      _emit(type, args);

  void _emit(PerfEventType type, [List<num> args = const <num>[]]) {
    if (_eventListeners.isEmpty) return;
    final e = PerfEvent(clock().inMilliseconds, type, args);
    for (final l in List<void Function(PerfEvent)>.of(_eventListeners)) {
      l(e);
    }
  }

  // ---------------------------------------------------------------------------
  // Samples
  // ---------------------------------------------------------------------------

  /// Loads the audio of every sample in the project into the engine.
  /// Missing audio (e.g. web after reload) is skipped.
  Future<void> loadSamples() async {
    for (final meta in _project.samples) {
      await loadSampleIntoEngine(meta);
    }
  }

  /// Loads [meta]'s audio (from cache or store) into its engine slot.
  Future<bool> loadSampleIntoEngine(SampleMeta meta) async {
    var audio = audioCache[meta.audioKey];
    if (audio == null) {
      try {
        audio = await sampleStore.get(meta.audioKey);
      } on Object catch (e) {
        debugPrint('GrooveboxSession: sample ${meta.audioKey}: $e');
      }
      if (audio == null) {
        loadedSampleSlots.remove(meta.slot);
        syncLoadedSamples();
        return false;
      }
      audioCache[meta.audioKey] = audio;
    }
    try {
      await engine.loadSample(meta.slot, audio, meta.points);
      loadedSampleSlots.add(meta.slot);
      syncLoadedSamples();
      return true;
    } on PulseEngineException catch (e) {
      message.value = 'Could not load sample ${meta.name}: $e';
      loadedSampleSlots.remove(meta.slot);
      syncLoadedSamples();
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Pulse ROM (v3)
  // ---------------------------------------------------------------------------

  bool _romBusy = false;

  /// True once every ROM wave of the engine table is generated.
  bool get romComplete {
    final n = tables.count(PeTable.rom);
    for (var i = 0; i < n; i++) {
      if (!engine.romReady(i)) return false;
    }
    return true;
  }

  /// Generates all missing Pulse ROM waves in chunks of 8 (call after
  /// start; ROM-based oscillators are silent until their wave is ready).
  Future<void> ensureRom() async {
    if (_romBusy || _disposed) return;
    _romBusy = true;
    try {
      final n = tables.count(PeTable.rom);
      for (var i = 0; i < n && !_disposed; i += 8) {
        final count = (n - i) < 8 ? n - i : 8;
        var missing = false;
        for (var k = i; k < i + count; k++) {
          if (!engine.romReady(k)) missing = true;
        }
        if (missing) await engine.generateRom(i, count);
      }
    } on Object catch (e) {
      debugPrint('GrooveboxSession: ROM generation failed: $e');
    } finally {
      _romBusy = false;
    }
  }

  /// Generates ROM wave [index] if it is missing (lazy, fire and forget).
  void ensureRomWave(int index) {
    if (index < 0 || index >= tables.count(PeTable.rom)) return;
    if (engine.romReady(index)) return;
    unawaited(
      engine.generateRom(index, 1).then<void>(
        (_) {},
        onError: (Object e) => debugPrint('GrooveboxSession: ROM $index: $e'),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tick
  // ---------------------------------------------------------------------------

  void addTickListener(void Function(TickInfo) l) => _tickListeners.add(l);
  void removeTickListener(void Function(TickInfo) l) =>
      _tickListeners.remove(l);

  /// Starts the per-frame ticker (call once after the first frame).
  void startTicker() {
    if (_ticker != null || _disposed) return;
    _ticker = Ticker((_) => tick(), debugLabel: 'GrooveboxSession')..start();
  }

  void stopTicker() {
    _ticker?.dispose();
    _ticker = null;
  }

  /// One frame: poll the engine, flush retries, update readouts, advance
  /// switches/chains/count-in, notify tick listeners, GC ~1 Hz.
  void tick([Duration? at]) {
    if (_disposed) return;
    _tickWatch
      ..reset()
      ..start();
    _tick(at);
    _tickWatch.stop();
    lastTickMicros = _tickWatch.elapsedMicroseconds;
  }

  final Stopwatch _tickWatch = Stopwatch();

  /// Duration of the last [tick] (µs), for the perf overlay.
  int lastTickMicros = 0;

  int _watchCountdown = 0;
  List<(int, PartParam)> _watchSent = const <(int, PartParam)>[];

  /// Readout watch list (R5): live params with listeners (visible knobs /
  /// motion lanes) first, then the selected part's knob params; ≤ 64.
  void _updateWatch() {
    if (engine is FakeAudioEngine) return;
    if (--_watchCountdown > 0) return;
    _watchCountdown = 8;
    final pairs = <(int, PartParam)>[...readouts.listenedLiveParams()];
    final seen = pairs.toSet();
    for (final p in PartParam.knobMotionParams) {
      if (pairs.length >= 64) break;
      final k = (_selectedPart, p);
      if (seen.add(k)) pairs.add(k);
    }
    if (pairs.length > 64) pairs.removeRange(64, pairs.length);
    if (sameElements(pairs, _watchSent)) return;
    _watchSent = pairs;
    _sendRaw(EngineCommand.setWatch(pairs));
  }

  void _tick(Duration? at) {
    final now = at ?? clock();
    engine.poll();
    _flushRetry();
    final outEvents = engine.pollEvents();
    _updateWatch();

    final enginePlaying = engine.isPlaying;
    if (paused.value && engine.transportState == TransportState.stopped) {
      paused.value = false;
    }
    if (_awaitPlayAck) {
      // Until the engine acknowledges play (fresh loop count), keep the
      // optimistic "playing" state; give up after 1 s.
      if (enginePlaying && engine.loopCount < 2) {
        _awaitPlayAck = false;
        _activeStartLoop = engine.loopCount;
      } else if (now - _playRequestedAt > const Duration(seconds: 1)) {
        _awaitPlayAck = false;
      }
    }
    readouts.update(engine, playing: _awaitPlayAck || enginePlaying);
    _syncTransport();
    final g = _gesture;
    if (g != null &&
        g.pending.isNotEmpty &&
        now - g.lastCommit >= gestureCommitInterval) {
      _flushGesture();
    }

    final step = enginePlaying ? engine.currentStep : -1;
    final length = engineLengthSteps;
    final entered = <int>[];
    if (enginePlaying && step >= 0) {
      if (_lastStep < 0 || stepJumpActive) {
        if (step != _lastStep) entered.add(step);
      } else if (step != _lastStep) {
        var s = _lastStep;
        var guard = 0;
        do {
          s = (s + 1) % (length <= 0 ? PeConst.maxSteps : length);
          entered.add(s);
        } while (s != step && ++guard < PeConst.maxSteps);
      }
      if (entered.isNotEmpty) _stepStartedAt = now;
    }
    _lastStep = step;

    final loops = engine.loopCount;
    _advanceSwitch(enginePlaying, loops);

    final info = TickInfo(
      now: now,
      playing: enginePlaying,
      step: step,
      enteredSteps: entered,
      loopCount: loops,
      lengthSteps: length,
      tick: enginePlaying ? engine.currentTick : -1,
      outEvents: outEvents,
    );
    for (final l in List<void Function(TickInfo)>.of(_tickListeners)) {
      l(info);
    }

    if (now - _lastGc >= const Duration(seconds: 1)) {
      _lastGc = now;
      try {
        engine.collectGarbage();
      } on Object catch (e) {
        debugPrint('GrooveboxSession: gc: $e');
      }
    }
  }

  void _advanceSwitch(bool enginePlaying, int loops) {
    final sw = _switch;
    if (sw != null && enginePlaying && !_awaitPlayAck) {
      final pending = engine.isCommitPending;
      if (pending) sw.sawPending = true;
      final loopsSince = loops - sw.loopAtRequest;
      // Completed when the engine was seen waiting and no longer is, or a
      // loop ended after the request (the commit command is drained before
      // any later block) and enough time passed for readouts to be fresh
      // (web state lags ~1 frame), or as a safety net after two loops.
      final settled =
          clock() - sw.requestedAt >= const Duration(milliseconds: 60);
      if ((sw.sawPending && !pending) ||
          (!pending && loopsSince >= 1 && settled) ||
          loopsSince >= 2) {
        _completeSwitch(sw, loops);
      }
    }
    // Chains: queue the next pattern at the start of the last repeat.
    if (_switch == null && enginePlaying && !_awaitPlayAck && !songMode) {
      final p = playingPattern;
      final next = p.chainTo;
      if (next != null && loops - _activeStartLoop >= p.chainRepeat - 1) {
        switchPattern(next);
      }
    }
  }

  void _completeSwitch(_PendingSwitch sw, int loops) {
    _switch = null;
    if (sw.background) {
      _project = _project.copyWith(currentPatternIndex: sw.index);
      _syncSlices();
      repository?.scheduleSave(_project);
    }
    for (final c in sw.edits) {
      _sendRaw(c);
    }
    playingPatternIndex.value = sw.index;
    queuedPatternIndex.value = null;
    _activeStartLoop = loops;
    if (sw.countIn) countingIn.value = false;
    _sendFxOn(sw.index);
    for (final l in List<SwitchListener>.of(_switchListeners)) {
      l(sw.index, sw.tag);
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Writes pending saves (call on app pause/exit).
  Future<void> flushSave() async {
    await repository?.flush();
  }

  /// Replaces the whole project (factory reset, project import).
  void replaceProject(Project project, {bool keepUndo = false}) {
    _gesture = null;
    gestureActive.value = false;
    _project = resolver.resolveProject(project);
    if (!keepUndo) _undo.clear();
    _selectedPart = 0;
    slices.selectedPart.value = 0;
    _sentMutes = null;
    pushSettings();
    resyncPattern();
    repository?.scheduleSave(_project);
    _syncUndo();
    _commitProject(_project);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    stopTicker();
    readouts.dispose();
    playingPatternIndex.dispose();
    queuedPatternIndex.dispose();
    recording.dispose();
    countingIn.dispose();
    message.dispose();
    paused.dispose();
    soloParts.dispose();
    transpose.dispose();
    gestureActive.dispose();
    slices.dispose();
    super.dispose();
  }
}

/// Routing sink handed to controllers.
final class _RoutingSink with EngineCommandEncoder {
  _RoutingSink(this._session);
  final GrooveboxSession _session;

  @override
  void send(EngineCommand command) => _session._route(command);
}

/// Direct sink (full pattern pushes, transport).
final class _RawSink with EngineCommandEncoder {
  _RawSink(this._session);
  final GrooveboxSession _session;

  @override
  void send(EngineCommand command) => _session._sendRaw(command);
}

/// Cached blob of one pattern revision (see [GrooveboxSession.patternBlob]).
final class _BlobCacheEntry {
  _BlobCacheEntry(this.key, this.bytes, this.passthrough);

  /// Overrides the blob was built with (mutes bitmask, bpm).
  final (int, double?) key;
  final Uint8List bytes;
  final List<EngineCommand> passthrough;

  static (int, double?) keyOf(PushOverrides o) {
    final m = o.mutes;
    var mask = -1; // no override
    if (m != null) {
      mask = 0;
      for (var i = 0; i < m.length && i < 30; i++) {
        if (m[i]) mask += 1 << i;
      }
    }
    return (mask, o.bpm);
  }
}
