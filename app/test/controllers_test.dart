import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/audio/wav_codec.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/logic/controllers/performance_controller.dart';

import 'test_rig.dart';

void main() {
  late TestRig rig;

  setUp(() => rig = TestRig());
  tearDown(() => rig.dispose());

  group('sequencer', () {
    test('toggle step writes model and engine', () {
      final seq = rig.gb.sequencer;
      rig.session.selectPart(10);
      seq.selectBar(0);
      seq.togglePad(4);
      expect(rig.session.pattern.parts[10].steps[4].on, isTrue);
      expect(rig.engine.active.steps[10][4], isNotNull);
      expect(rig.engine.active.steps[10][4]!.notes, [rig.session.part.lastNote]);
      seq.togglePad(4);
      expect(rig.session.pattern.parts[10].steps[4].on, isFalse);
      expect(rig.engine.active.steps[10][4], isNull);
    });

    test('step edit: chord notes, velocity, tie', () {
      final seq = rig.gb.sequencer;
      rig.session.selectPart(13);
      seq.setNotes(8, [60, 64, 67]);
      seq.toggleNote(8, 71);
      seq.setVelocity(8, 0.5);
      seq.setTie(8, true);
      final s = rig.session.part.steps[8];
      expect(s.notes, [60, 64, 67, 71]);
      expect(s.velocity, 0.5);
      final e = rig.engine.active.steps[13][8]!;
      expect(e.notes, [60, 64, 67, 71]);
      expect(e.gate, 1.0);
    });
  });

  group('undo / redo', () {
    test('step toggle undo restores model and engine', () {
      rig.gb.sequencer.togglePad(0);
      expect(rig.session.canUndo, isTrue);
      rig.session.undo();
      expect(rig.session.part.steps[0].on, isFalse);
      expect(rig.engine.active.steps[0][0], isNull);
      rig.session.redo();
      expect(rig.session.part.steps[0].on, isTrue);
      expect(rig.engine.active.steps[0][0], isNotNull);
    });

    test('knob drag is coalesced into one undo step', () {
      final ed = rig.gb.partEditor;
      for (var i = 0; i < 10; i++) {
        ed.setParam(PartParam.cutoff, i / 10);
        rig.now += const Duration(milliseconds: 50);
      }
      expect(rig.engine.active.part(0, PartParam.cutoff), closeTo(0.9, 1e-9));
      rig.session.undo();
      expect(rig.session.part.cutoff, PartParam.cutoff.defaultValue);
      expect(rig.session.canUndo, isFalse);
    });
  });

  group('pattern switching', () {
    test('stopped: immediate commit', () {
      rig.engine.clearCommands();
      rig.gb.patterns.select(5);
      expect(rig.session.currentPatternIndex, 5);
      expect(rig.session.playingPatternIndex.value, 5);
      expect(
        rig.engine.commandsNamed('pe_commit_pending').last.args,
        [CommitMode.now.value],
      );
    });

    test('playing: pending + commit at loop end, edits replayed', () {
      rig.session.updatePattern(3, (p) => p.copyWith(bpm: 140));
      rig.gb.transport.play();
      rig.stepTo(0);
      rig.engine.clearCommands();
      rig.gb.patterns.select(3);
      final names = rig.engine.commands.map((c) => c.name).toList();
      expect(names.first, 'pe_set_edit_target');
      expect(rig.engine.commands.first.args, [EditTarget.pending.value]);
      expect(names, contains('pe_clear_pattern'));
      expect(rig.engine.commands.last, EngineCommand.commitPending(CommitMode.atLoopEnd));
      expect(rig.session.queuedPatternIndex.value, 3);
      expect(rig.session.playingPatternIndex.value, 0);
      expect(rig.engine.active.global(GlobalParam.bpm), 120);

      // Edit the (displayed) new pattern while the switch waits.
      rig.stepTo(1);
      rig.gb.sequencer.togglePad(2);
      expect(rig.engine.pending.steps[0][2], isNotNull);
      expect(rig.engine.active.steps[0][2], isNull);

      rig.completeLoop();
      expect(rig.session.playingPatternIndex.value, 3);
      expect(rig.session.queuedPatternIndex.value, isNull);
      expect(rig.engine.active.global(GlobalParam.bpm), 140);
      expect(rig.engine.active.steps[0][2], isNotNull);
    });

    test('chain progression with loop count', () {
      rig.session.updatePattern(0, (p) => p.copyWith(chainTo: 1, chainRepeat: 2));
      rig.session.updatePattern(1, (p) => p.copyWith(name: 'B', chainTo: 2));
      rig.gb.transport.play();
      rig.stepTo(0);
      expect(rig.session.queuedPatternIndex.value, isNull);
      rig.completeLoop(); // loop 1 of 2 done -> queue next
      expect(rig.session.queuedPatternIndex.value, 1);
      rig.completeLoop();
      expect(rig.session.playingPatternIndex.value, 1);
      // Pattern 1 repeats once -> immediately queues 2.
      rig.tick();
      expect(rig.session.queuedPatternIndex.value, 2);
      rig.completeLoop();
      expect(rig.session.playingPatternIndex.value, 2);
      rig.tick();
      expect(rig.session.queuedPatternIndex.value, isNull);
    });

    test('stop during a pending switch commits the displayed pattern', () {
      rig.gb.transport.play();
      rig.stepTo(0);
      rig.gb.patterns.select(4);
      rig.gb.transport.stop();
      expect(rig.session.playingPatternIndex.value, 4);
      expect(rig.session.isSwitchPending, isFalse);
    });

    test('replacePattern is one undo step and reaches the engine', () {
      final p = GroovePattern(name: 'AGENT', bpm: 133);
      rig.session.replacePattern(0, p, undoLabel: 'Agent');
      expect(rig.session.pattern.name, 'AGENT');
      expect(rig.engine.active.global(GlobalParam.bpm), 133);
      expect(rig.session.undoLabel, 'Agent');
      rig.session.undo();
      expect(rig.session.pattern.name, 'INIT');
    });
  });

  group('pattern sets', () {
    test('pad selects assigned pattern', () {
      final perf = rig.gb.performance;
      rig.gb.patterns.assignPatternSet(1, 3, 7);
      perf.setPadMode(PadMode.patternSet);
      perf.setPatternSetGroup(1);
      expect(perf.padState(3).dimmed, isFalse);
      expect(perf.padState(4).dimmed, isTrue);
      perf.padDown(3);
      perf.padUp(3);
      expect(rig.session.currentPatternIndex, 7);
    });
  });

  group('performance', () {
    test('chord pad plays the chord set on the selected part', () {
      final perf = rig.gb.performance;
      rig.session.updateCurrentPattern(
        (p) => p.copyWith(key: 9, scale: Scale.minor, chordSet: ChordSet.seventh.index),
      );
      rig.session.selectPart(13);
      perf.setPadMode(PadMode.chord);
      perf.padDown(0);
      expect(rig.engine.heldNotes, {(13, 57), (13, 60), (13, 64), (13, 67)});
      perf.padUp(0);
      expect(rig.engine.heldNotes, isEmpty);
    });

    test('live recording of a chord merges notes on one step', () {
      final perf = rig.gb.performance;
      rig.session.selectPart(13);
      perf.setPadMode(PadMode.chord);
      rig.gb.transport.toggleRecord();
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
      );
      rig.gb.transport.play();
      rig.stepTo(2);
      perf.padDown(0);
      final step = rig.session.part.steps[2];
      expect(step.on, isTrue);
      expect(step.notes.length, 3);
    });

    test('part mute mode toggles mute', () {
      final perf = rig.gb.performance..setPartMute(true);
      perf.padDown(2);
      expect(rig.session.pattern.parts[2].muted, isTrue);
      expect(rig.engine.active.part(2, PartParam.mute), 1);
      expect(perf.padState(2).lit, isFalse);
    });

    test('part erase clears steps as the playhead passes', () {
      rig.gb.sequencer
        ..toggleStep(3, part: 1)
        ..toggleStep(4, part: 1);
      final perf = rig.gb.performance..setPartErase(true);
      rig.gb.transport.play();
      rig.stepTo(2);
      perf.padDown(1);
      rig.stepTo(3);
      rig.stepTo(4);
      perf.padUp(1);
      expect(rig.session.pattern.parts[1].steps[3].on, isFalse);
      expect(rig.session.pattern.parts[1].steps[4].on, isFalse);
    });

    test('step jump sends held steps', () {
      final perf = rig.gb.performance..setPadMode(PadMode.stepJump);
      perf.padDown(2);
      perf.padDown(5);
      expect(rig.engine.stepJump, {2, 5});
      perf.padUp(2);
      perf.padUp(5);
      expect(rig.engine.stepJump, isEmpty);
    });

    test('MFX touch pad with hold', () {
      final perf = rig.gb.performance;
      perf.touchDown(0.2, 0.7);
      expect(rig.engine.performanceGlobals[GlobalParam.mfxOn.value], 1);
      expect(rig.engine.performanceGlobals[GlobalParam.mfxX.value], closeTo(0.2, 1e-9));
      perf.touchUp();
      expect(rig.engine.performanceGlobals[GlobalParam.mfxOn.value], 0);
      rig.gb.patterns.setMfxHold(true);
      perf.touchDown(0.5, 0.5);
      perf.touchUp();
      expect(rig.engine.performanceGlobals[GlobalParam.mfxOn.value], 1);
    });

    test('touch scale plays scale notes', () {
      final perf = rig.gb.performance..setTouchMode(TouchPadMode.touchScale);
      rig.session.selectPart(11);
      perf.touchDown(0, 0.5);
      expect(rig.engine.heldNotes, {(11, 48)});
      perf.touchMove(0.99, 0.5);
      expect(rig.engine.heldNotes.single.$2, perf.touchScaleNotes.last);
      perf.touchUp();
      expect(rig.engine.heldNotes, isEmpty);
    });
  });

  group('live record quantisation', () {
    for (final beat in Beat.values) {
      test('beat ${beat.label}', () {
        rig.gb.patterns.setBeat(beat);
        rig.gb.transport.setRecording(true);
        rig.session.updateProject(
          (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
        );
        rig.gb.transport.play();
        rig.stepTo(4);
        final stepUs = rig.session.stepDuration.inMicroseconds;
        expect(stepUs, (beat.stepSeconds(120) * 1e6).round());
        final early = rig.now + Duration(microseconds: (stepUs * 0.3).round());
        final late = rig.now + Duration(microseconds: (stepUs * 0.7).round());
        expect(rig.gb.live.noteOn(10, 40, 0.8, at: early), 4);
        expect(rig.gb.live.noteOn(11, 52, 0.8, at: late), 5);
        // Held for 2.5 steps -> one step with gate 2.5 (v3: gate in steps).
        rig.gb.live.noteOff(
          11,
          52,
          at: late + Duration(microseconds: (stepUs * 2.5).round()),
        );
        final steps = rig.session.pattern.parts[11].steps;
        expect(steps[5].gate, closeTo(2.5, 0.01));
        expect(steps[5].tie, isTrue);
        expect(steps[6].on, isFalse);
        expect(rig.engine.active.steps[11][5]!.gate, closeTo(2.5, 0.01));
      });
    }
  });

  group('count-in', () {
    test('rec1: one bar of clicks, then recording starts', () {
      final t = rig.gb.transport;
      t.toggleRecord(); // armed while stopped (default mode rec1)
      expect(rig.session.settings.metronomeMode, MetronomeMode.rec1);
      t.play();
      expect(rig.session.countingIn.value, isTrue);
      expect(rig.engine.active.global(GlobalParam.length), 16);
      expect(rig.engine.performanceGlobals[GlobalParam.metronome.value], 1);
      rig.stepTo(0);
      expect(t.countInBeats.value, 4);
      expect(rig.gb.live.isActive, isFalse);
      rig.stepTo(12);
      expect(t.countInBeats.value, 1);
      rig.completeLoop();
      expect(rig.session.countingIn.value, isFalse);
      rig.stepTo(0);
      expect(rig.gb.live.isActive, isTrue);
      t.setRecording(false);
      expect(rig.engine.performanceGlobals[GlobalParam.metronome.value], 0);
    });
  });

  group('motion recording', () {
    test('smooth: lane records one cycle then stops', () {
      final ed = rig.gb.partEditor;
      rig.session.selectPart(10);
      rig.gb.transport.setRecording(true);
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
      );
      rig.gb.transport.play();
      rig.stepTo(4);
      ed.setParam(PartParam.cutoff, 0.2);
      expect(rig.session.part.motionSeqMode, MotionSeqMode.smooth);
      expect(rig.gb.motion.recordingLanes.value, {(10, PartParam.cutoff)});
      for (var s = 5; s < 12; s++) {
        rig.stepTo(s);
      }
      ed.setParam(PartParam.cutoff, 0.6);
      for (var s = 12; s < 16; s++) {
        rig.stepTo(s);
      }
      for (var s = 0; s < 4; s++) {
        rig.stepTo(s);
      }
      expect(rig.gb.motion.recordingLanes.value, isEmpty);
      final lane = rig.session.part.motion[PartParam.cutoff]!;
      expect(lane[4], closeTo(0.2, 1e-9));
      expect(lane[11], closeTo(0.6, 1e-9));
      expect(lane[3], closeTo(0.6, 1e-9));
      expect(lane.take(16).every((v) => v != null), isTrue);
      expect(rig.engine.active.motion[10][PartParam.cutoff.value][11], closeTo(0.6, 1e-9));
      // Moving the knob again starts a new recording pass.
      rig.stepTo(4);
      ed.setParam(PartParam.cutoff, 0.9);
      expect(rig.gb.motion.recordingLanes.value, {(10, PartParam.cutoff)});
    });

    test('trigger hold mode is kept and clear motion works', () {
      final ed = rig.gb.partEditor..setMotionSeqMode(MotionSeqMode.triggerHold);
      rig.gb.transport.setRecording(true);
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
      );
      rig.gb.transport.play();
      rig.stepTo(0);
      ed.setParam(PartParam.level, 0.3);
      expect(rig.session.part.motionSeqMode, MotionSeqMode.triggerHold);
      expect(rig.session.part.motion[PartParam.level]![0], closeTo(0.3, 1e-9));
      ed.clearMotion();
      expect(rig.session.part.hasMotion, isFalse);
      expect(rig.engine.commandsNamed('pe_clear_motion'), isNotEmpty);
    });

    test('MFX motion records while touching', () {
      final perf = rig.gb.performance;
      rig.gb.transport.setRecording(true);
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
      );
      rig.gb.transport.play();
      rig.stepTo(0);
      perf.touchDown(0.3, 0.4);
      rig.stepTo(1);
      perf.touchUp();
      rig.stepTo(2);
      final m = rig.session.pattern.mfxMotion;
      expect(m.on[0], isTrue);
      expect(m.on[2], isFalse); // released
      expect(m.x[0], closeTo(0.3, 1e-9));
      expect(m.x[2], closeTo(0.3, 1e-9));
      perf.clearMfxMotion();
      expect(rig.session.pattern.mfxMotion.isEmpty, isTrue);
    });
  });

  group('part utility', () {
    test('copy part from another pattern', () {
      rig.session.updatePattern(
        9,
        (p) => p.updatePart(2, (x) => x.copyWith(name: 'SRC').withStep(5, SeqStep.withNotes([60]))),
      );
      rig.gb.partEditor.copyPartFrom(9, 2, toPart: 6);
      expect(rig.session.pattern.parts[6].name, 'SRC');
      expect(rig.engine.active.steps[6][5], isNotNull);
    });

    test('clear sequence', () {
      rig.gb.sequencer.togglePad(1);
      rig.gb.partEditor.clearSequence();
      expect(rig.session.part.hasSequence, isFalse);
      expect(rig.engine.active.steps[0][1], isNull);
    });
  });

  group('sampler', () {
    SampleBuffer buf(int frames) => SampleBuffer(
      data: Float32List.fromList(List<double>.generate(frames, (i) => (i % 100) / 100)),
      channels: 1,
      sampleRate: 48000,
    );

    test('capture -> library -> slice and assign', () async {
      final s = rig.gb.sampler;
      expect(await s.startSampling(source: CaptureSource.resample), isTrue);
      final meta = await s.stopSampling();
      expect(meta, isNotNull);
      expect(meta!.slot, 0);
      expect(s.isLoaded(0), isTrue);
      final slices = await s.slice(0, 4, assignFromPart: 0);
      expect(slices.map((m) => m.slot), [1, 2, 3, 4]);
      expect(slices[1].points.start, meta.frames ~/ 4);
      expect(rig.session.pattern.parts[2].sampleSlot, 3);
      final osc = rig.session.pattern.parts[2].oscType;
      expect(rig.session.tables.oscCategoryOf(osc), OscCategory.sample);
      expect(rig.engine.samples.keys.toSet(), {0, 1, 2, 3, 4});
    });

    test('import/export WAV and edit points', () async {
      final s = rig.gb.sampler;
      final wav = WavCodec.encode(buf(1000));
      final meta = await s.importWavBytes('loop.wav', wav);
      expect(meta!.name, 'loop');
      s.setPoints(meta.slot, const SamplePoints(start: 100, end: 600, loopStart: 200));
      expect(rig.engine.samples[meta.slot]!.$2.start, 100);
      final path = await s.exportWav(meta.slot);
      expect(path, 'loop.wav');
      final back = WavCodec.decode(rig.platform.files.saved['loop.wav']!);
      expect(back.frames, 500);
      await s.delete(meta.slot);
      expect(s.samples, isEmpty);
    });
  });

  group('event recorder', () {
    test('records and replays with timing', () {
      final ev = rig.gb.events;
      final perf = rig.gb.performance;
      rig.now = const Duration(seconds: 1);
      ev.startRecording();
      rig.now = const Duration(milliseconds: 1500);
      perf.playNote(3, 62, 0.9);
      rig.now = const Duration(milliseconds: 1700);
      perf.releaseNote(3, 62);
      rig.now = const Duration(seconds: 2);
      final rec = ev.stopRecording(name: 'TAKE')!;
      expect(rec.lengthMs, 1000);
      expect(rec.events.map((e) => (e.timeMs, e.type)), [
        (0, PerfEventType.pattern),
        (0, PerfEventType.tempo),
        (500, PerfEventType.noteOn),
        (700, PerfEventType.noteOff),
      ]);
      expect(rig.session.project.recordings.single.name, 'TAKE');

      rig.now = const Duration(seconds: 5);
      ev.play(0);
      rig.tick(400); // 5.4 s
      expect(rig.engine.heldNotes, isEmpty);
      rig.tick(100); // 5.5 s
      expect(rig.engine.heldNotes, {(3, 62)});
      rig.tick(200); // 5.7 s
      expect(rig.engine.heldNotes, isEmpty);
      rig.tick(400);
      expect(ev.playingIndex.value, isNull);
    });

    test('recordings persist in project JSON', () {
      rig.gb.events
        ..startRecording()
        ..stopRecording();
      final json = jsonDecode(jsonEncode(rig.session.project.toJson())) as Map<String, Object?>;
      expect(Project.fromJson(json).recordings, hasLength(1));
    });
  });

  group('export', () {
    test('pattern audio export renders offline and saves a WAV', () async {
      rig.gb.patterns.rename('MY BEAT');
      final path = await rig.gb.export.exportPatternAudio(0, loops: 2, tailSeconds: 1);
      expect(path, 'MY BEAT.wav');
      final job = rig.engine.renderJobs.single;
      expect(job.commands.last.name, 'pe_play');
      expect(job.commands.any((c) => c.name == 'pe_set_edit_target'), isFalse);
      final expected = (2 * rig.session.pattern.loopSeconds * 48000).round() + 48000;
      expect(job.frames, expected);
      final wav = WavCodec.decode(rig.platform.files.saved['MY BEAT.wav']!);
      expect(wav.channels, 2);
      expect(wav.frames, expected);
      expect(rig.gb.export.status.value.phase.name, 'done');
    });

    test('pattern set export overlap-adds segments', () async {
      rig.gb.patterns
        ..assignPatternSet(0, 0, 0)
        ..assignPatternSet(0, 1, 1);
      final path = await rig.gb.export.exportPatternSetAudio(0, fromPad: 0, toPad: 1, tailSeconds: 1);
      expect(path, isNotNull);
      expect(rig.engine.renderJobs, hasLength(2));
      final wav = WavCodec.decode(rig.platform.files.saved[path]!);
      final loop = (rig.session.patternAt(0).loopSeconds * 48000).round();
      expect(wav.frames, 2 * loop + 48000);
    });

    test('pattern .pulse export / import', () async {
      rig.gb.patterns.rename('SHARE');
      rig.gb.sequencer.togglePad(0);
      await rig.gb.export.exportPattern(0);
      final bytes = rig.platform.files.saved['SHARE.pulse']!;
      rig.gb.export.importPatternBytes(bytes, into: 12);
      expect(rig.session.currentPatternIndex, 12);
      expect(rig.session.pattern.name, 'SHARE');
      expect(rig.session.pattern.parts[0].steps[0].on, isTrue);
    });

    test('project export / import', () async {
      rig.gb.patterns.rename('PROJ');
      await rig.gb.export.exportProject();
      final bytes = rig.platform.files.saved['pulsebox_project.pulse']!;
      rig.gb.patterns.rename('CHANGED');
      expect(await rig.gb.export.importProjectBytes(bytes), isTrue);
      expect(rig.session.pattern.name, 'PROJ');
      expect(rig.session.canUndo, isFalse);
    });
  });

  test('engine queue full: commands are retried in order', () {
    rig.engine.failNextCommands = 1;
    rig.gb.sequencer
      ..togglePad(0)
      ..togglePad(1);
    expect(rig.session.hasPendingEngineCommands, isTrue);
    expect(rig.engine.active.steps[0][0], isNull);
    rig.tick();
    expect(rig.session.hasPendingEngineCommands, isFalse);
    expect(rig.engine.active.steps[0][0], isNotNull);
    expect(rig.engine.active.steps[0][1], isNotNull);
  });

  test('factory reset', () async {
    rig.gb.patterns.rename('X');
    await rig.gb.settings.factoryReset();
    expect(rig.session.project.patterns[0].name, 'DEEP HOUSE');
    expect(rig.engine.active.global(GlobalParam.bpm), 124);
  });
}
