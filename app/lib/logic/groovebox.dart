import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';
import '../data/presets/factory_patterns.dart';
import '../data/repository/project_repository.dart';
import '../data/repository/project_repository_base.dart';
import '../data/repository/recording_store.dart';
import '../data/repository/sample_store.dart';
import '../platform/documents_dir.dart';
import 'controllers/event_recorder_controller.dart';
import 'controllers/export_controller.dart';
import 'controllers/fx_controller.dart';
import 'controllers/live_recorder.dart';
import 'controllers/midi_controller.dart';
import 'controllers/motion_recorder.dart';
import 'controllers/part_editor_controller.dart';
import 'controllers/pattern_controller.dart';
import 'controllers/recordings_controller.dart';
import 'controllers/performance_controller.dart';
import 'controllers/ribbon_controller.dart';
import 'controllers/sampler_controller.dart';
import 'controllers/sequencer_controller.dart';
import 'controllers/settings_controller.dart';
import 'controllers/song_controller.dart';
import 'controllers/transport_controller.dart';
import 'groovebox_session.dart';
import 'perf/perf_stats.dart';
import 'slices.dart';
import 'remote/agent_link_controller.dart';
import 'remote/agent_link_store.dart';
import 'remote/agent_link_store_platform.dart';
import 'remote/pcp_socket.dart';

/// The root view-model: one [GrooveboxSession] plus all controllers.
/// Obtain it in widgets with `SessionScope.of(context)`.
class Groovebox {
  /// [agentLinkStore] persists the Agent Link settings (default: in memory;
  /// [bootstrap] passes the platform store). [agentLinkConnector] is for
  /// tests.
  Groovebox(
    this.session, {
    AgentLinkStore? agentLinkStore,
    PcpConnector? agentLinkConnector,
    RecordingStore? recordingStore,
  }) {
    motion = MotionRecorder(session);
    live = LiveRecorder(session);
    transport = TransportController(session);
    patterns = PatternController(session);
    partEditor = PartEditorController(session, motion);
    sequencer = SequencerController(session);
    performance = PerformanceController(
      session,
      live: live,
      motion: motion,
      partEditor: partEditor,
      sequencer: sequencer,
      patterns: patterns,
    );
    sampler = SamplerController(session, partEditor);
    events = EventRecorderController(session, apply: applyEvent);
    settings = SettingsController(session);
    export = ExportController(session);
    fx = FxController(session, motion);
    performance.fx = fx;
    ribbon = RibbonController(session)..transport = transport;
    recordings = RecordingsController(
      session,
      store: recordingStore ?? MemoryRecordingStore(),
      sampler: sampler,
      events: events,
      partEditor: partEditor,
    );
    songs = SongController(session);
    midi = MidiController(
      session,
      performance,
      transport,
      partEditor: partEditor,
      patterns: patterns,
    );
    agentLink = AgentLinkController(
      this,
      store: agentLinkStore,
      connector: agentLinkConnector,
    );
    perf = PerfStats(session);
  }

  final GrooveboxSession session;

  /// Fine-grained listenables (§17) = `session.slices`.
  SessionSlices get slices => session.slices;

  /// Performance overlay data (§17.6; disabled until `perf.enabled = true`).
  late final PerfStats perf;
  late final MotionRecorder motion;
  late final LiveRecorder live;
  late final TransportController transport;
  late final PatternController patterns;
  late final PartEditorController partEditor;
  late final SequencerController sequencer;
  late final PerformanceController performance;
  late final SamplerController sampler;
  late final EventRecorderController events;
  late final SettingsController settings;
  late final ExportController export;
  late final MidiController midi;

  /// FX slots 1–3, chain, FX motion (v3).
  late final FxController fx;

  /// Ribbon arpeggiator + slider (v3).
  late final RibbonController ribbon;

  /// Recordings library + top-bar audio recorder (UX v5 §1).
  late final RecordingsController recordings;

  /// Songs: editing, playback, event recording (v3).
  late final SongController songs;

  /// Agent Link (PCP client to the local MCP server), see docs/MCP.md.
  late final AgentLinkController agentLink;

  AppLifecycleListener? _lifecycle;

  /// Creates the engine (real, or a silent [FakeAudioEngine] with
  /// `session.audioWarning` set), loads the project (migrating v1 data,
  /// quarantining corrupt data), resolves table names against the engine
  /// tables, loads sample audio and wires all controllers.
  static Future<Groovebox> bootstrap({
    AudioEngine? engine,
    ProjectRepositoryBase? repository,
    SampleStore? sampleStore,
    PlatformServices? platform,
    RecordingStore? recordingStore,
  }) async {
    String? audioWarning;
    AudioEngine e;
    if (engine != null) {
      e = engine;
    } else {
      try {
        e = await createAudioEngine();
      } on Object catch (error) {
        debugPrint('Pulsebox: audio unavailable ($audioBackend): $error');
        e = FakeAudioEngine();
        await e.start();
        audioWarning = 'No audio output – running in silent mode. ($error)';
      }
    }
    final repo = repository ?? ProjectRepository();
    final load = await repo.load();
    // Saved projects from before the v3.1 examples get them once, in free
    // slots (A11 on); the factory project already has them.
    final project = FactoryPatterns.seedExamples(load.project);
    final session = GrooveboxSession(
      engine: e,
      project: project,
      repository: repo,
      sampleStore: sampleStore ?? createSampleStore(),
      platform: platform ??
          createPlatformServices(documentsDirectory: documentsDirectoryPath),
      audioWarning: audioWarning,
      storageWarning: load.problem ??
          (load.migratedFrom != null
              ? 'Project migrated from format v${load.migratedFrom}'
              : null),
    );
    // Never block startup on sample loading: on the web the audio engine only
    // starts after the "tap to start audio" gesture, so awaiting here would
    // hang before the first frame whenever the project contains samples.
    unawaited(session.loadSamples().catchError((Object e) {
      debugPrint('Groovebox: loading samples failed: $e');
    }));
    return Groovebox(
      session,
      // Persist Agent Link settings only for the real app storage.
      agentLinkStore: repository == null ? createAgentLinkStore() : null,
      recordingStore: recordingStore ??
          (repository == null ? createRecordingStore() : null),
    );
  }

  /// True when the web audio output still waits for a user gesture
  /// (show a "tap to start audio" overlay that calls [unlockAudio]).
  bool get needsAudioUnlock {
    final e = session.engine;
    return e is AudioUnlockable && (e as AudioUnlockable).needsUserGesture;
  }

  /// Resumes the web audio output; call from a tap handler.
  Future<void> unlockAudio() async {
    final e = session.engine;
    if (e is AudioUnlockable) await (e as AudioUnlockable).resume();
  }

  /// Starts the frame ticker and saves on app pause/exit. Call once after
  /// `runApp`.
  void start() {
    session.startTicker();
    // Pulse ROM waves (ROM oscillators are silent until generated).
    unawaited(session.ensureRom());
    _lifecycle ??= AppLifecycleListener(
      onPause: () => unawaited(session.flushSave()),
      onHide: () => unawaited(session.flushSave()),
      onDetach: () => unawaited(session.flushSave()),
    );
  }

  /// Applies a recorded performance event (event player).
  void applyEvent(PerfEvent e) {
    switch (e.type) {
      case PerfEventType.pattern:
        patterns.select(e.intArg(0));
      case PerfEventType.play:
        transport.play();
      case PerfEventType.stop:
        transport.stop();
      case PerfEventType.noteOn:
        performance.playNote(e.intArg(0), e.intArg(1), e.doubleArg(2, 0.8));
      case PerfEventType.noteOff:
        performance.releaseNote(e.intArg(0), e.intArg(1));
      case PerfEventType.partParam:
      case PerfEventType.globalParam:
      case PerfEventType.tempo:
      case PerfEventType.mute:
      case PerfEventType.stepJump:
      case PerfEventType.ribbon:
      case PerfEventType.fxParam:
      case PerfEventType.rollHold:
      case PerfEventType.pitchBend:
      case PerfEventType.transpose:
        EventRecorderController.applyToEngine(session, e);
    }
  }

  void dispose() {
    perf.dispose();
    agentLink.dispose();
    _lifecycle?.dispose();
    midi.dispose();
    songs.dispose();
    recordings.dispose();
    ribbon.dispose();
    fx.dispose();
    export.dispose();
    settings.dispose();
    events.dispose();
    sampler.dispose();
    performance.dispose();
    sequencer.dispose();
    partEditor.dispose();
    patterns.dispose();
    transport.dispose();
    live.dispose();
    motion.dispose();
    session.dispose();
  }
}
