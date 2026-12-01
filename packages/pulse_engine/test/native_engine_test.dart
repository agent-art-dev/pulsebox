@Tags(['native'])
library;

import 'package:pulse_engine/pulse_engine_native.dart';
import 'package:test/test.dart';

/// Requires the native library built by hook/build.dart.
/// Run with: dart test --run-skipped -t native
void main() {
  test('tables are readable and non-empty', () {
    final t = PulseEngine.readTables();
    expect(t.osc, isNotEmpty);
    expect(t.filter, isNotEmpty);
    expect(t.osc.every((e) => e.name.isNotEmpty), isTrue);
  });

  test('headless engine renders a non-silent buffer', () {
    final engine = PulseEngine(sampleRate: 48000);
    addTearDown(engine.dispose);
    final kick = engine.tables.resolve(
      PeTable.osc,
      'kick',
      category: OscCategory.kick.value,
    );

    engine
      ..setGlobalParam(GlobalParam.bpm, 120)
      ..setPartParam(0, PartParam.oscType, kick.toDouble())
      ..setStep(0, 0, on: true, notes: [60], velocity: 1, gate: 0.5)
      ..play();

    final out = engine.renderSync(9600);
    expect(out.length, 9600 * 2);
    var peak = 0.0;
    for (final s in out) {
      expect(s.isFinite, isTrue);
      if (s.abs() > peak) peak = s.abs();
    }
    expect(peak, greaterThan(0.01));
    expect(engine.isPlaying, isTrue);
    expect(engine.currentStep, inInclusiveRange(0, PeConst.maxSteps - 1));
    expect(engine.droppedCommands, 0);
  });

  test('stopped engine renders silence', () {
    final engine = PulseEngine();
    addTearDown(engine.dispose);
    final out = engine.renderSync(1024);
    expect(out.every((s) => s.abs() < 1e-4), isTrue);
    expect(engine.currentStep, -1);
  });

  test('renderOffline uses a separate engine', () async {
    final live = PulseEngine();
    addTearDown(live.dispose);
    final r = CommandRecorder()
      ..setPartParam(0, PartParam.oscType, 0)
      ..setStep(0, 0, on: true, notes: [60], velocity: 1)
      ..play();
    final out = await live.renderOffline(
      OfflineRenderJob(commands: r.commands, frames: 20000),
    );
    expect(out.length, 40000);
    expect(live.isPlaying, isFalse);
  });

  test('pending buffer commits immediately when requested', () {
    final engine = PulseEngine();
    addTearDown(engine.dispose);
    engine
      ..setEditTarget(EditTarget.pending)
      ..setGlobalParam(GlobalParam.length, 32)
      ..setEditTarget(EditTarget.active)
      ..commitPending(CommitMode.now)
      ..play();
    engine.renderSync(256);
    expect(engine.isCommitPending, isFalse);
  });
}
