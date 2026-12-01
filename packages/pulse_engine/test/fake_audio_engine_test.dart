import 'dart:typed_data';

import 'package:pulse_engine/pulse_engine.dart';
import 'package:test/test.dart';

void main() {
  late FakeAudioEngine engine;

  setUp(() => engine = FakeAudioEngine(simulateClock: false));
  tearDown(() => engine.dispose());

  test('records commands and mirrors pattern data', () {
    engine
      ..setPartParam(2, PartParam.cutoff, 0.3)
      ..setGlobalParam(GlobalParam.bpm, 133)
      ..setGlobalParam(GlobalParam.masterLevel, 0.5)
      ..setStep(2, 40, on: true, notes: [60, 63], velocity: 0.7, gate: 1.0);
    expect(engine.commands, hasLength(4));
    expect(engine.active.part(2, PartParam.cutoff), 0.3);
    expect(engine.active.global(GlobalParam.bpm), 133);
    expect(engine.performanceGlobals[GlobalParam.masterLevel.value], 0.5);
    expect(engine.active.steps[2][40]!.notes, [60, 63]);
    engine.setStep(2, 40, on: false);
    expect(engine.active.steps[2][40], isNull);
  });

  test('edit target routes pattern data; commit now copies', () {
    engine
      ..setEditTarget(EditTarget.pending)
      ..setGlobalParam(GlobalParam.bpm, 90)
      ..setGlobalParam(GlobalParam.mfxX, 0.9) // performance: direct
      ..setStep(0, 0, on: true, notes: [36]);
    expect(engine.active.global(GlobalParam.bpm), 120);
    expect(engine.pending.global(GlobalParam.bpm), 90);
    expect(engine.performanceGlobals[GlobalParam.mfxX.value], 0.9);
    engine
      ..setEditTarget(EditTarget.active)
      ..commitPending(CommitMode.now);
    expect(engine.active.global(GlobalParam.bpm), 90);
    expect(engine.active.steps[0][0], isNotNull);
  });

  test('commit at loop end waits while playing', () {
    engine
      ..play()
      ..setEditTarget(EditTarget.pending)
      ..setGlobalParam(GlobalParam.bpm, 100)
      ..setEditTarget(EditTarget.active)
      ..commitPending(CommitMode.atLoopEnd);
    expect(engine.isCommitPending, isTrue);
    expect(engine.active.global(GlobalParam.bpm), 120);
    engine.debugCompleteLoop();
    expect(engine.isCommitPending, isFalse);
    expect(engine.loopCount, 1);
    expect(engine.active.global(GlobalParam.bpm), 100);
  });

  test('motion and mfx motion', () {
    engine
      ..setMotion(1, PartParam.cutoff, 3, 0.25)
      ..setMfxMotion(4, on: true, x: 0.1, y: 0.2);
    expect(engine.active.motion[1][PartParam.cutoff.value][3], 0.25);
    expect(engine.active.mfxMotion[4], (1, 0.1, 0.2));
    engine.setMotion(1, PartParam.cutoff, 3, null);
    expect(engine.active.motion[1][PartParam.cutoff.value][3], isNull);
    engine
      ..setPartParam(1, PartParam.motionSeq, 1)
      ..setMotion(1, PartParam.cutoff, 0, 0.6)
      ..play();
    engine.debugCurrentStep = 0;
    expect(engine.liveParam(1, PartParam.cutoff), 0.6);
  });

  test('queue full is simulated', () {
    engine.failNextCommands = 1;
    expect(
      () => engine.play(),
      throwsA(isA<PulseEngineException>().having((e) => e.isQueueFull, 'q', true)),
    );
    expect(engine.isPlaying, isFalse);
    engine.play();
    expect(engine.isPlaying, isTrue);
    expect(engine.droppedCommands, 1);
  });

  test('samples, capture and offline render', () async {
    final buf = SampleBuffer(
      data: Float32List.fromList(List<double>.filled(200, 0.1)),
      channels: 2,
      sampleRate: 44100,
    );
    expect(buf.frames, 100);
    await engine.loadSample(5, buf, const SamplePoints(start: 0, end: 500));
    expect(engine.samples[5]!.$2.end, 100); // clamped
    engine.startCapture(CaptureSource.resample, channels: 1, maxFrames: 1000);
    expect(engine.captureState, CaptureState.recording);
    final cap = await engine.stopCapture();
    expect(cap!.channels, 1);
    expect(cap.frames, engine.debugCaptureFrames);
    final out = await engine.renderOffline(
      const OfflineRenderJob(commands: [], frames: 10),
    );
    expect(out.length, 20);
    expect(engine.renderJobs, hasLength(1));
  });

  test('step jump mask decodes', () {
    engine.setStepJump([1, 33, 100]);
    expect(engine.stepJump, {1, 33, 100});
  });

  group('v3', () {
    test('accent parts, 128 steps, accent level default 0', () {
      expect(engine.active.part(16, PartParam.level), 0);
      engine
        ..setStep(16, 120, on: true)
        ..setPartParam(17, PartParam.level, 0.6)
        ..setMotion(17, PartParam.level, 3, 0.9);
      expect(engine.active.steps[16][120], isNotNull);
      expect(engine.active.part(17, PartParam.level), 0.6);
      expect(engine.active.motion[17][PartParam.level.value][3], 0.9);
    });

    test('FX slots: pattern data vs performance ON, slot 0 alias', () {
      engine
        ..setEditTarget(EditTarget.pending)
        ..setFxParam(1, FxParam.type, 4)
        ..setFxParam(1, FxParam.p2, 0.7)
        ..setFxParam(2, FxParam.on, 0)
        ..setFxParam(0, FxParam.type, 2)
        ..setFxMotion(2, 9, on: true, p1: 0.3);
      expect(engine.active.fxValue(1, FxParam.type), 0);
      expect(engine.pending.fxValue(1, FxParam.type), 4);
      expect(engine.pending.fxValue(1, FxParam.p2), 0.7);
      expect(engine.pending.global(GlobalParam.mfxType), 2);
      expect(engine.fxOn.take(3), [false, true, false]);
      expect(engine.fxOn, hasLength(PeConst.fxSlotsMax));
      expect(engine.pending.fxMotion[2][9], (1, 0.3, null));
      engine
        ..setEditTarget(EditTarget.active)
        ..commitPending(CommitMode.now);
      expect(engine.active.fxValue(1, FxParam.type), 4);
      engine.clearFxMotion();
      expect(engine.active.fxMotion[2][9], (-1, null, null));
    });

    test('dynamic FX slots: count, inputs, chain alias', () {
      engine
        ..setGlobalParam(GlobalParam.fxSlotCount, 6)
        ..setFxParam(5, FxParam.type, 3)
        ..setFxParam(5, FxParam.input, 2);
      // Input k must be a lower slot (k < slot): the engine rejects it
      // (PE_ERR_INVALID_ARG, pulse_engine.h PE_FX_INPUT), so does the
      // shared command validation.
      expect(
        () => engine.setFxParam(4, FxParam.input, 4),
        throwsA(isA<PulseEngineException>()),
      );
      expect(engine.active.fxSlotCount, 6);
      expect(engine.active.fxInputs, [-1, -1, -1, -1, -1, 2, -1, -1]);
      expect(engine.liveFx(5, FxParam.input), 2);
      engine.setGlobalParam(GlobalParam.fxChain, FxChain.abc.value.toDouble());
      expect(engine.active.fxInputs.take(3), [-1, 0, 1]);
      engine.clearPattern();
      expect(engine.active.fxInputs, List<int>.filled(8, -1));
      expect(engine.active.fxSlotCount, 3);
    });

    test('timed events: sorted, per buffer, copied on commit', () {
      engine
        ..setEditTarget(EditTarget.pending)
        ..addTimedEvent(96, TimedEventType.mute, part: 2, value: 1)
        ..addTimedEvent(0, TimedEventType.globalParam, param: 25, value: 3)
        ..addTimedEvent(96, TimedEventType.noteOn, part: 1, param: 60, value: 0.8)
        ..setEditTarget(EditTarget.active)
        ..commitPending(CommitMode.now);
      expect(engine.active.timedEvents.map((e) => e.tick), [0, 96, 96]);
      expect(engine.active.timedEvents[1].type, TimedEventType.mute);
      engine.clearTimedEvents();
      expect(engine.active.timedEvents, isEmpty);
    });

    test('pause / resume keep the position', () {
      engine.play();
      engine.debugCurrentStep = 5;
      engine.pause();
      expect(engine.isPlaying, isFalse);
      expect(engine.transportState, TransportState.paused);
      expect(engine.currentStep, 5);
      engine.resume();
      expect(engine.transportState, TransportState.playing);
      engine.stop();
      expect(engine.transportState, TransportState.stopped);
    });

    test('output events, ribbon, roll hold, bend, bpm scan, rom', () async {
      engine
        ..play()
        ..ribbon(3, touching: true, position: 0.4, slider: 0.6)
        ..rollHold(1, true)
        ..pitchBend(4, 20)
        ..bpmScanStart(8);
      expect(engine.ribbons[3], (true, 0.4, 0.6, true));
      expect(engine.rollHeld, {1});
      expect(engine.pitchBends[4], 12);
      expect(engine.bpmScanState, BpmScanState.scanning);
      engine.debugEmitNote(3, 62, step: -1, tick: 48);
      engine.debugCompleteLoop();
      engine.debugCompleteBpmScan();
      final ev = engine.pollEvents();
      expect(ev.map((e) => e.type), [
        OutEventType.arpNoteOn,
        OutEventType.loopStart,
        OutEventType.bpmScanDone,
      ]);
      expect(ev.first.isArp, isTrue);
      expect(ev.first.tick, 48);
      expect(engine.pollEvents(), isEmpty);
      expect(engine.bpmScanState, BpmScanState.done);
      expect(engine.bpmScanResult, 120);
      expect(await engine.generateRom(0, 3), 3);
      expect(engine.romReady(2), isTrue);
      expect(engine.romReady(3), isFalse);
    });

    test('current tick skips hidden steps', () {
      engine
        ..setGlobalParam(GlobalParam.lastStep, 12)
        ..play();
      engine.debugCurrentStep = 17; // bar 2, step 2
      expect(engine.currentTick, (12 + 1) * 24);
    });
  });
}
