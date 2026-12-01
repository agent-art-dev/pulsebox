import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/repository/project_repository_base.dart';
import 'package:pulsebox/data/repository/sample_store_base.dart';
import 'package:pulsebox/logic/groovebox.dart';
import 'package:pulsebox/logic/groovebox_session.dart';

/// Test harness: FakeAudioEngine with a pinned playhead, a manual clock and
/// a Groovebox over an in-memory project.
class TestRig {
  TestRig({
    Project? project,
    MidiService? midi,
    bool patternBlobs = false,
    ProjectRepositoryBase? repository,
  }) {
    engine = FakeAudioEngine(simulateClock: false, patternBlobs: patternBlobs);
    platform = MemoryPlatformServices(midi: midi);
    session = GrooveboxSession(
      engine: engine,
      project: project ?? Project(),
      sampleStore: MemorySampleStore(),
      platform: platform,
      repository: repository,
      clock: () => now,
    );
    gb = Groovebox(session);
  }

  late final FakeAudioEngine engine;
  late final MemoryPlatformServices platform;
  late final GrooveboxSession session;
  late final Groovebox gb;
  Duration now = Duration.zero;

  /// Advances the clock by [ms] and ticks.
  void tick([int ms = 16]) {
    now += Duration(milliseconds: ms);
    session.tick(now);
  }

  /// Moves the fake playhead to [step] and ticks.
  void stepTo(int step, [int ms = 16]) {
    engine.debugCurrentStep = step;
    tick(ms);
  }

  /// Simulates the engine reaching the loop end, then ticks.
  void completeLoop() {
    engine.debugCompleteLoop();
    tick(100);
  }

  void dispose() => gb.dispose();
}
