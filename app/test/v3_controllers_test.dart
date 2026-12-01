import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/audio/wav_codec.dart';
import 'package:pulsebox/data/models/models.dart';

import 'test_rig.dart';

/// In-memory MIDI with an input queue and a log of sent messages.
final class FakeMidi implements MidiService {
  final List<MidiMessage> inbox = <MidiMessage>[];
  final List<List<int>> sent = <List<int>>[];

  @override
  bool get isSupported => true;

  @override
  bool hasAccess = false;

  @override
  Future<bool> requestAccess() async => hasAccess = true;

  @override
  List<MidiPort> get inputs => const <MidiPort>[MidiPort('in', 'In')];

  @override
  List<MidiPort> get outputs => const <MidiPort>[MidiPort('out', 'Out')];

  @override
  List<MidiMessage> poll() {
    final out = List<MidiMessage>.of(inbox);
    inbox.clear();
    return out;
  }

  @override
  void send(List<int> data, {String? outputId}) => sent.add(data);
}

void _rec0(TestRig rig) => rig.session.updateProject(
  (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
);

void main() {
  late TestRig rig;

  setUp(() => rig = TestRig());
  tearDown(() => rig.dispose());

  group('songs', () {
    void makeSong() {
      rig.session
        ..updatePattern(0, (p) => p.copyWith(name: 'P0', bpm: 100))
        ..updatePattern(1, (p) => p.copyWith(name: 'P1', bpm: 110, lengthBars: 2))
        ..updatePattern(2, (p) => p.copyWith(name: 'P2', bpm: 120));
      rig.gb.songs
        ..rename('TEST')
        ..appendPosition(0)
        ..appendPosition(1, noteOffset: 3)
        ..appendPosition(2);
    }

    test('editing is undoable; summary and durations', () {
      makeSong();
      final s = rig.gb.songs;
      expect(s.song.name, 'TEST');
      expect(s.summary(), 'A01, A02(+3), A03');
      expect(s.positionSeconds(1), closeTo(2 * 16 * 0.25 * 60 / 110, 1e-9));
      s.setPositionBpm(2, 90);
      expect(s.song.positions[2].bpm, 90);
      s.deletePosition(0);
      expect(s.song.positions, hasLength(2));
      rig.session.undo();
      expect(s.song.positions, hasLength(3));
      rig.session.undo();
      expect(s.song.positions[2].bpm, isNull);
    });

    test('playback: pending-ahead positions, offsets, end of song', () {
      makeSong();
      final s = rig.gb.songs;
      s.play();
      expect(s.playing.value, isTrue);
      expect(s.position.value, 0);
      expect(rig.engine.isPlaying, isTrue);
      expect(rig.engine.active.global(GlobalParam.bpm), 100);
      // Position 1 waits in PENDING with its tick-0 transpose event.
      expect(rig.engine.pending.global(GlobalParam.bpm), 110);
      expect(rig.engine.isCommitPending, isTrue);
      final t0 = rig.engine.pending.timedEvents.first;
      expect(t0.type, TimedEventType.globalParam);
      expect(t0.param, GlobalParam.transpose.value);
      expect(t0.value, 3);
      rig.stepTo(0);
      rig.completeLoop();
      expect(s.position.value, 1);
      expect(rig.session.songNoteOffset, 3);
      expect(rig.engine.active.global(GlobalParam.bpm), 110);
      expect(rig.engine.pending.global(GlobalParam.bpm), 120);
      expect(rig.session.currentPatternIndex, 1);
      rig.completeLoop();
      expect(s.position.value, 2);
      // End: a silent buffer is queued, then the song stops.
      expect(rig.engine.pending.steps.every((row) => row.every((x) => x == null)), isTrue);
      rig.completeLoop();
      expect(s.playing.value, isFalse);
      expect(rig.engine.isPlaying, isFalse);
      expect(rig.session.songMode, isFalse);
    });

    test('next song chains seamlessly; tempo lock and position mutes', () {
      makeSong();
      final s = rig.gb.songs
        ..setTempoLock(true)
        ..setBpm(90)
        ..setPositionMutes(0, List<bool>.generate(16, (i) => i == 4))
        ..setNextSong(1);
      s.select(1);
      s
        ..appendPosition(2)
        ..rename('SECOND');
      s.select(0);
      s.play();
      expect(rig.engine.active.global(GlobalParam.bpm), 90);
      expect(rig.engine.active.part(4, PartParam.mute), 1);
      rig.stepTo(0);
      rig.completeLoop();
      rig.completeLoop();
      // Position 3 of song 1 is the last: song 2 position 1 is pending.
      expect(rig.engine.pending.global(GlobalParam.bpm), 120);
      rig.completeLoop();
      expect(s.playingSong.value, 1);
      expect(s.songIndex, 1);
      expect(s.position.value, 0);
    });

    test('stopping the transport ends song mode', () {
      makeSong();
      rig.gb.songs.play();
      rig.stepTo(0);
      rig.gb.transport.stop();
      expect(rig.gb.songs.playing.value, isFalse);
      expect(rig.session.songMode, isFalse);
    });

    test('event recording with overdub per group', () {
      makeSong();
      final s = rig.gb.songs;
      s.startRecording();
      rig.stepTo(4);
      rig.engine.debugCurrentTick = 96;
      rig.gb.performance.playNote(10, 48, 0.8);
      rig.engine.debugCurrentTick = 120;
      rig.gb.performance.releaseNote(10, 48);
      rig.gb.partEditor.setMuted(2, true);
      rig.gb.transport.setBpm(130);
      expect(s.pendingEvents, hasLength(4));
      rig.engine.debugCurrentTick = 200;
      expect(s.stopRecording(), 4);
      final ev = s.song.events;
      expect(ev.map((e) => (e.pos, e.tick, e.type)), [
        (0, 96, SongEventType.note),
        (0, 120, SongEventType.note),
        (0, 120, SongEventType.mute),
        (0, 120, SongEventType.tempo),
      ]);
      expect(ev.first.args, [10, 48, 0.8]);
      expect(rig.session.undoLabel, 'Record song events');
      // Overdub notes only: the mute/tempo events stay.
      s.startRecording();
      rig.engine.debugCurrentTick = 0;
      s.stopRecording();
      expect(s.song.events, hasLength(4));
    });

    test('song from a v2 chain', () {
      rig.session
        ..updatePattern(0, (p) => p.copyWith(chainTo: 1, chainRepeat: 2))
        ..updatePattern(1, (p) => p.copyWith(name: 'B'));
      expect(rig.gb.songs.songFromChain(0), 3);
      expect(
        rig.gb.songs.song.positions.map((p) => p.pattern),
        [0, 0, 1],
      );
    });

    test('song WAV export: host-driven scheduled render', () async {
      makeSong();
      final path = await rig.gb.export.exportSongAudio(0, tailSeconds: 1);
      expect(path, 'TEST_S01.wav');
      final job = rig.engine.renderJobs.single;
      expect(job.schedule, hasLength(3));
      expect(job.commands.last.name, 'pe_play');
      final secs = 16 * 0.25 * 60 / 100 + 32 * 0.25 * 60 / 110 + 16 * 0.25 * 60 / 120;
      expect(job.frames, (secs * 48000).round() + 48000);
      final first = job.schedule.first;
      expect(first.frame, (16 * 0.25 * 60 / 100 / 2 * 48000).round());
      expect(first.commands.first, EngineCommand.setEditTarget(EditTarget.pending));
      expect(first.commands.last, EngineCommand.commitPending(CommitMode.atLoopEnd));
      final wav = WavCodec.decode(rig.platform.files.saved[path]!);
      expect(wav.frames, job.frames);
    });
  });

  group('sequencer v3', () {
    test('accents: level sent only while the track has steps', () {
      final seq = rig.gb.sequencer;
      seq.setAccentLevel(AccentGroup.drum, 0.7);
      expect(rig.engine.active.part(16, PartParam.level), 0);
      seq.toggleAccent(AccentGroup.drum, 4);
      expect(rig.engine.active.steps[16][4], isNotNull);
      expect(rig.engine.active.part(16, PartParam.level), 0.7);
      expect(seq.isAccent(AccentGroup.drum, 4), isTrue);
      seq.toggleAccent(AccentGroup.drum, 4);
      expect(rig.engine.active.part(16, PartParam.level), 0);
      seq.toggleAccent(AccentGroup.synth, 100);
      expect(rig.engine.active.steps[17][100], isNotNull);
      rig.session.undo();
      expect(rig.engine.active.steps[17][100], isNull);
    });

    test('roll lane and gate in steps up to 128', () {
      final seq = rig.gb.sequencer;
      seq.toggleRollStep(3, part: 1);
      expect(rig.engine.active.motion[1][PartParam.roll.value][3], 1);
      expect(seq.isRoll(3, part: 1), isTrue);
      rig.session.selectPart(12);
      seq.setNotes(120, [60, 64]);
      seq.setGate(120, 7.5);
      expect(rig.engine.active.steps[12][120]!.gate, 7.5);
    });

    test('repeat, random (multiset kept), shift notes', () {
      final seq = rig.gb.sequencer;
      rig.gb.patterns.setLengthBars(2);
      rig.session.selectPart(10);
      seq
        ..setNotes(0, [40])
        ..setNotes(1, [41]);
      seq.repeatSteps(4);
      expect(rig.session.part.steps[4].notes, [40]);
      expect(rig.session.part.steps[29].notes, [41]);
      final before = rig.session.part.steps.take(32).where((s) => s.on).length;
      seq.randomizePositions(seed: 7);
      expect(rig.session.part.steps.take(32).where((s) => s.on).length, before);
      seq.shiftNotes(2);
      expect(
        rig.session.part.steps.where((s) => s.on).every((s) => s.notes.first >= 42),
        isTrue,
      );
    });

    test('last step + beat reset in classic mode', () {
      final pat = rig.gb.patterns;
      pat.setLastStep(11);
      expect(rig.engine.active.global(GlobalParam.lastStep), 11);
      pat.setBeat(Beat.eighthTriplet);
      expect(rig.session.pattern.lastStep, 12);
      expect(rig.engine.active.global(GlobalParam.lastStep), 12);
      expect(pat.swingActive, isFalse);
      pat.setRollType(4);
      expect(rig.engine.active.global(GlobalParam.rollType), 4);
    });
  });

  group('parts, fx, master', () {
    test('choke, kind, fx select, wave, mod dest, copy sound', () {
      final ed = rig.gb.partEditor;
      ed.setChokeGroup(2, part: 5);
      expect(rig.engine.active.part(5, PartParam.chokeGroup), 2);
      ed.setFxSelect(2, part: 10);
      expect(rig.engine.active.part(10, PartParam.fxSelect), 2);
      ed.setModDest(ModDest.edit2, part: 10);
      expect(rig.engine.active.part(10, PartParam.modDest), 4);
      rig.session.selectPart(11);
      final dual = rig.session.tables.resolve(PeTable.osc, 'dual osc');
      ed.setOscType(dual);
      ed.setOscWave(3);
      expect(rig.session.part.waveName, 'Tri+Sin');
      expect(rig.engine.active.part(11, PartParam.oscWave), 3);
      expect(ed.edit2Info.name, 'Osc2 Pitch');
      expect(ed.editValueText(2), '0 st');
      expect(ed.copySoundFrom(0, 0, toPart: 11), isFalse); // drum -> synth
      expect(ed.copySoundFrom(0, 12, toPart: 11), isTrue);
    });

    test('FX slots: type, params, on, chain, touch on slot 2', () {
      final fx = rig.gb.fx;
      fx.setType(1, 3);
      fx.setP1(1, 0.2);
      fx.setOn(2, false);
      fx.setChain(FxChain.abc);
      expect(rig.engine.active.fxValue(1, FxParam.type), 3);
      expect(rig.engine.active.fxValue(1, FxParam.p1), 0.2);
      expect(rig.engine.fxOn[2], isFalse);
      expect(rig.engine.active.global(GlobalParam.fxChain), 3);
      expect(rig.session.pattern.fx[2].on, isFalse);
      final perf = rig.gb.performance..setTouchFxSlot(1);
      perf.touchDown(0.9, 0.1);
      expect(rig.engine.active.fxValue(1, FxParam.p1), closeTo(0.9, 1e-9));
      perf.touchUp();
      expect(rig.engine.active.fxValue(1, FxParam.p1), closeTo(0.2, 1e-9));
      // Pattern switch re-sends the stored FX ON states.
      rig.gb.patterns.select(3);
      expect(rig.engine.fxOn[2], isTrue);
    });

    test('dynamic FX slots: add, route, part target, move, remove, undo', () {
      final fx = rig.gb.fx;
      expect(fx.slotCount, 3);
      expect(fx.addSlot(), 3);
      expect(fx.slotCount, 4);
      expect(rig.engine.active.fxSlotCount, 4);
      fx.setSlotInput(3, 1);
      expect(rig.engine.active.fxInputs[3], 1);
      fx.setSlotInput(3, 3); // cycle: ignored
      expect(fx.inputOf(3), 1);
      fx.setPartTarget(9, 3);
      expect(fx.partTarget(9), 3);
      expect(rig.engine.active.part(9, PartParam.mfxSend), 1);
      expect(rig.engine.active.part(9, PartParam.fxSelect), 3);
      expect(fx.partsOn(3), contains(9));
      // move slot 3 to the front: its part follows, its forward link drops
      fx.moveSlot(3, 0);
      expect(fx.partTarget(9), 0);
      expect(fx.inputOf(0), -1);
      expect(rig.engine.active.part(9, PartParam.fxSelect), 0);
      // remove it again: part 9 -> FX off
      fx.removeSlot(0);
      expect(fx.slotCount, 3);
      expect(fx.partTarget(9), isNull);
      expect(rig.engine.active.fxSlotCount, 3);
      rig.session.undo(); // remove
      expect(fx.slotCount, 4);
      expect(fx.partTarget(9), 0);
      // 4 slots after the undo: 4 more reach the engine maximum of 8.
      for (var i = 0; i < 4; i++) {
        expect(fx.addSlot(), isNotNull);
      }
      expect(fx.slotCount, PeConst.fxSlotsMax);
      expect(fx.addSlot(), isNull);
      expect(rig.engine.active.fxSlotCount, PeConst.fxSlotsMax);
      rig.gb.performance.setTouchFxSlot(7);
      expect(rig.gb.performance.touchFxSlot, 7);
    });

    test('FX motion recording on slot 1', () {
      rig.gb.transport.setRecording(true);
      _rec0(rig);
      rig.gb.transport.play();
      rig.stepTo(0);
      rig.gb.fx.touch(1, p1: 0.3, p2: 0.4);
      rig.stepTo(1);
      expect(rig.session.pattern.fx[1].motion.x[0], closeTo(0.3, 1e-9));
      expect(rig.session.pattern.fx[1].motion.x[1], closeTo(0.3, 1e-9));
      expect(rig.engine.active.fxMotion[1][1].$2, closeTo(0.3, 1e-9));
    });

    test('tube, master tune, tempo lock, transpose, solo, pause/resume', () {
      rig.gb.settings
        ..setTubeOn(true)
        ..setTubeGain(0.6)
        ..setMasterTune(-12);
      expect(rig.engine.performanceGlobals[GlobalParam.tubeOn.value], 1);
      expect(rig.engine.performanceGlobals[GlobalParam.tubeGain.value], 0.6);
      expect(rig.engine.performanceGlobals[GlobalParam.masterTune.value], -12);

      rig.session.updatePattern(3, (p) => p.copyWith(bpm: 140));
      rig.gb.transport.setTempoLock(true);
      rig.gb.patterns.select(3);
      expect(rig.engine.active.global(GlobalParam.bpm), 120);
      rig.gb.transport.setBpm(128);
      expect(rig.engine.active.global(GlobalParam.bpm), 128);
      expect(rig.session.pattern.bpm, 140);
      rig.gb.transport.setTempoLock(false);
      expect(rig.engine.active.global(GlobalParam.bpm), 140);

      rig.gb.transport.setTranspose(5);
      expect(rig.engine.performanceGlobals[GlobalParam.transpose.value], 5);

      rig.gb.performance.setSolo(3, true);
      expect(rig.engine.active.part(0, PartParam.mute), 1);
      expect(rig.engine.active.part(3, PartParam.mute), 0);
      expect(rig.session.pattern.parts[0].muted, isFalse);
      rig.gb.performance.clearSolo();
      expect(rig.engine.active.part(0, PartParam.mute), 0);

      rig.gb.transport.play();
      rig.stepTo(5);
      rig.gb.transport.pause();
      expect(rig.engine.transportState, TransportState.paused);
      expect(rig.gb.transport.isPaused, isTrue);
      expect(rig.session.isPlaying, isFalse);
      rig.gb.transport.resume();
      expect(rig.engine.transportState, TransportState.playing);
      expect(rig.engine.commandsNamed('pe_resume'), hasLength(1));
    });

    test('auto BPM scan', () async {
      expect(await rig.gb.transport.startBpmScan(), isTrue);
      expect(rig.engine.bpmScanState, BpmScanState.scanning);
      rig.engine.debugBpmScanResult = (127.34, 0.8);
      rig.engine.debugCompleteBpmScan();
      rig.tick();
      expect(rig.gb.transport.bpmScanState.value, BpmScanState.done);
      expect(rig.gb.transport.acceptBpmScan(), closeTo(127.34, 1e-9));
      expect(rig.session.pattern.bpm, 127.3);
    });

    test('roll hold records the roll lane while recording', () {
      rig.gb.transport.setRecording(true);
      _rec0(rig);
      rig.gb.transport.play();
      rig.stepTo(2);
      rig.gb.performance.rollHold(1, true);
      expect(rig.engine.rollHeld, {1});
      rig.stepTo(3);
      rig.gb.performance.rollHold(1, false);
      final lane = rig.session.pattern.parts[1].motion[PartParam.roll]!;
      expect(lane[2], 1);
      expect(lane[3], 1);
      expect(rig.engine.rollHeld, isEmpty);
    });
  });

  group('ribbon', () {
    test('touch / slider / release reach the engine', () {
      rig.session.selectPart(11);
      final r = rig.gb.ribbon..setSlider(0.25);
      r.touch(0.6);
      expect(rig.engine.ribbons[11], (true, 0.6, 0.25, true));
      r.move(0.8);
      expect(rig.engine.ribbons[11], (true, 0.8, 0.25, false));
      r.release();
      expect(rig.engine.ribbons[11]!.$1, isFalse);
      expect(r.sliderNotes.first, rig.session.part.lastNote - 12);
      rig.session.selectPart(0);
      expect(r.isDrumPart, isTrue);
      expect(r.resolutionAt(0.99), '1/32');
    });

    test('arp notes from the engine FIFO are recorded into steps', () {
      rig.session.selectPart(11);
      rig.gb.transport.setRecording(true);
      _rec0(rig);
      rig.gb.transport.play();
      rig.stepTo(1);
      rig.gb.ribbon.touch(0.5);
      rig.engine.debugEmitNote(11, 62, tick: 48);
      rig.tick();
      expect(rig.session.pattern.parts[11].steps[2].notes, [62]);
      rig.engine.debugEmitNote(11, 62, on: false, tick: 60);
      rig.tick();
      expect(rig.session.pattern.parts[11].steps[2].gate, closeTo(0.5, 1e-9));
    });
  });

  group('MIDI per part', () {
    late FakeMidi midi;

    setUp(() async {
      rig.dispose();
      midi = FakeMidi();
      rig = TestRig(midi: midi);
      await rig.gb.midi.requestAccess();
    });

    test('notes in: drum note map and channels', () {
      midi.inbox.add(const MidiMessage(<int>[0x99, 38, 100], 0));
      rig.tick();
      expect(rig.engine.heldNotes, contains((1, 60)));
      midi.inbox.add(const MidiMessage(<int>[0x92, 64, 90], 0)); // ch 3 = part 12
      rig.tick();
      expect(rig.engine.heldNotes, contains((12, 64)));
      midi.inbox.add(const MidiMessage(<int>[0x82, 64, 0], 0));
      rig.tick();
      expect(rig.engine.heldNotes, isNot(contains((12, 64))));
    });

    test('CC, pitch bend, program change with bank', () {
      midi.inbox
        ..add(const MidiMessage(<int>[0xB0, 74, 127], 0)) // ch 1 = part 10
        ..add(const MidiMessage(<int>[0xE1, 0x7F, 0x7F], 0)) // ch 2 = part 11
        ..add(const MidiMessage(<int>[0xB0, 0x20, 1], 0))
        ..add(const MidiMessage(<int>[0xC0, 2], 0));
      rig.tick();
      expect(rig.session.patternAt(0).parts[10].cutoff, 1);
      expect(rig.engine.pitchBends[11], closeTo(12, 0.01));
      expect(rig.session.currentPatternIndex, 130);
    });

    test('sequencer notes out on the part channel, drum note map', () {
      rig.engine
        ..debugEmitNote(10, 48, arp: false, velocity: 90)
        ..debugEmitNote(0, 60, arp: false, velocity: 127);
      rig.tick();
      expect(midi.sent, contains(equals(<int>[0x90, 48, 90])));
      expect(midi.sent, contains(equals(<int>[0x99, 36, 127])));
      midi.sent.clear();
      rig.gb.performance.playNote(12, 67, 1);
      expect(midi.sent, contains(equals(<int>[0x92, 67, 127])));
    });
  });
}
