import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/audio/wav_codec.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/repository/recording_store_base.dart';
import 'package:pulsebox/logic/controllers/live_recorder.dart';
import 'package:pulsebox/logic/controllers/recordings_controller.dart';
import 'package:pulsebox/logic/controllers/ribbon_controller.dart';
import 'package:pulsebox/logic/groovebox.dart';
import 'package:pulsebox/logic/groovebox_session.dart';

import 'test_rig.dart';

Future<void> _flush() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void _rec0(TestRig rig) => rig.session.updateProject(
  (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
);

void main() {
  group('audio recorder → Recordings library', () {
    late MemoryRecordingStore store;
    late TestRig rig;
    late Groovebox gb;
    late RecordingsController r;

    setUp(() async {
      store = MemoryRecordingStore();
      rig = TestRig();
      // A second Groovebox would double-wire the session: rebuild the rig's
      // recordings controller over our store instead.
      gb = rig.gb;
      r = RecordingsController(
        rig.session,
        store: store,
        sampler: gb.sampler,
        events: gb.events,
        partEditor: gb.partEditor,
      );
      await r.load();
    });

    tearDown(() {
      r.dispose();
      rig.dispose();
    });

    test('bug repro: stop → the recording is in the library with metadata, persisted', () async {
      expect(await r.start(), isTrue);
      expect(r.state.value, AudioRecState.recording);
      expect(rig.engine.captureState, CaptureState.recording);
      final meta = await r.stop();
      expect(meta, isNotNull);
      expect(r.state.value, AudioRecState.idle);
      expect(r.audio.value.single, meta);
      expect(r.lastSaved.value, meta);
      expect(meta!.source, RecordingSource.master);
      expect(meta.frames, rig.engine.debugCaptureFrames);
      expect(meta.channels, 2);
      expect(meta.sampleRate, 48000);
      expect(meta.bpm, rig.session.slices.bpm.value);
      expect(meta.pattern, startsWith('A01'));
      expect(meta.name, startsWith('Recording 20'));
      expect(meta.createdAt.difference(DateTime.now()).inMinutes.abs(), lessThan(2));
      // Persisted (metadata + audio) and reloaded by a fresh controller.
      expect(store.metas[meta.id], meta);
      expect(store.audios[meta.id]!.frames, meta.frames);
      final again = RecordingsController(
        rig.session,
        store: store,
        sampler: gb.sampler,
        events: gb.events,
        partEditor: gb.partEditor,
      );
      await again.load();
      expect(again.audio.value.single, meta);
      expect(AudioRecordingMeta.fromJson(meta.toJson()), meta);
      again.dispose();
    });

    test('pause / resume: paused audio is skipped, segments are joined', () async {
      await r.start();
      await r.pause();
      expect(r.state.value, AudioRecState.paused);
      expect(rig.engine.captureState, CaptureState.done);
      await r.resume();
      expect(r.state.value, AudioRecState.recording);
      expect(rig.engine.captureState, CaptureState.recording);
      final meta = await r.stop();
      expect(meta!.frames, 2 * rig.engine.debugCaptureFrames);
      // Stop while paused works too.
      await r.start();
      await r.pause();
      final m2 = await r.stop();
      expect(m2!.frames, rig.engine.debugCaptureFrames);
      expect(r.audio.value, hasLength(2));
    });

    test('a full engine-capture segment rolls over (no data lost)', () async {
      await r.start();
      // Segment reached its maximum: the engine reports "done".
      await rig.engine.stopCapture();
      rig.tick(600);
      await _flush();
      expect(r.state.value, AudioRecState.recording);
      expect(rig.engine.captureState, CaptureState.recording);
      final meta = await r.stop();
      expect(meta!.frames, 2 * rig.engine.debugCaptureFrames);
    });

    test('recorder tap (web): start / pause / stop use the tap, not the capture', () async {
      rig.engine.debugRecorderTap = true;
      await r.start();
      expect(rig.engine.debugTap, (CaptureSource.resample, 2, false));
      expect(rig.engine.captureState, CaptureState.idle);
      await r.pause();
      expect(rig.engine.debugTap!.$3, isTrue);
      await r.resume();
      expect(rig.engine.debugTap!.$3, isFalse);
      final meta = await r.stop();
      expect(meta!.frames, rig.engine.debugTapFrames);
      expect(rig.engine.debugTap, isNull);
    });

    test('microphone source opens the input', () async {
      r.source.value = RecordingSource.mic;
      expect(await r.start(), isTrue);
      expect(rig.engine.inputEnabled, isTrue);
      final meta = await r.stop();
      expect(meta!.source, RecordingSource.mic);
    });

    test('nothing recorded → no entry, message', () async {
      rig.engine.debugCaptureResult = SampleBuffer.empty(channels: 2);
      await r.start();
      expect(await r.stop(), isNull);
      expect(r.audio.value, isEmpty);
      expect(rig.session.message.value, contains('Nothing'));
    });

    test('download WAV, rename, use as sample', () async {
      final meta = (await r.start()) ? await r.stop() : null;
      final path = await r.download(meta!.id);
      expect(path, RecordingsController.fileNameOf(meta.name));
      expect(path, endsWith('.wav'));
      final wav = WavCodec.decode(rig.platform.files.saved[path]!);
      expect(wav.frames, meta.frames);
      expect(wav.channels, 2);

      await r.rename(AudioRecordingEntry(meta), '  Jam  ');
      expect(r.audio.value.single.name, 'Jam');
      expect(store.metas[meta.id]!.name, 'Jam');

      final s = await r.useAsSample(meta.id);
      expect(s, isNotNull);
      expect(gb.sampler.samples, hasLength(1));
      expect(gb.partEditor.part.sampleSlot, s!.slot);
    });

    test('delete with undo (audio and events)', () async {
      final meta = (await r.start()) ? await r.stop() : null;
      await r.delete(AudioRecordingEntry(meta!));
      expect(r.audio.value, isEmpty);
      expect(store.metas, isEmpty);
      expect(await r.undoDelete(), isTrue);
      expect(r.audio.value.single.id, meta.id);
      expect(store.audios[meta.id], isNotNull);

      gb.events.startRecording();
      rig.tick(500);
      gb.events.stopRecording(name: 'PERF');
      final ev = r.entries.whereType<EventRecordingEntry>().single;
      expect(ev.source, RecordingSource.events);
      expect(ev.pattern, 'A01');
      expect(r.entries, hasLength(2));
      await r.delete(ev);
      expect(rig.session.project.recordings, isEmpty);
      await r.undoDelete();
      expect(rig.session.project.recordings.single.name, 'PERF');
    });

    test('preview plays through the engine; position follows; stop', () async {
      final meta = (await r.start()) ? await r.stop() : null;
      await r.play(AudioRecordingEntry(meta!), fromSeconds: 0.01);
      expect(rig.engine.debugPreviewing!.$2, 0.01);
      expect(r.previewing.value, meta.id);
      rig.engine.debugPreviewPosition = 0.07;
      rig.tick();
      await _flush();
      expect(r.previewPosition.value, closeTo(0.07, 1e-9));
      expect(r.peaksOf(meta.id), isA<Float32List>());
      // Preview ended.
      rig.engine.previewStop();
      rig.tick();
      expect(r.previewing.value, isNull);
      await r.play(AudioRecordingEntry(meta));
      r.stopPreview();
      expect(rig.engine.debugPreviewing, isNull);
    });
  });

  test('Groovebox wires the recordings controller with the given store', () async {
    final store = MemoryRecordingStore();
    await store.put(
      const AudioRecordingMeta(
        id: 'r1',
        name: 'Old',
        createdAtMs: 1,
        source: RecordingSource.master,
        frames: 10,
        channels: 1,
        sampleRate: 48000,
      ),
      SampleBuffer(data: Float32List(10), channels: 1, sampleRate: 48000),
    );
    final engine = FakeAudioEngine(simulateClock: false);
    final session = GrooveboxSession(engine: engine, project: Project());
    final gb = Groovebox(session, recordingStore: store);
    await gb.recordings.load();
    expect(gb.recordings.audio.value.single.name, 'Old');
    gb.dispose();
  });

  group('ribbon recording (UX v5 §2)', () {
    late TestRig rig;
    setUp(() => rig = TestRig());
    tearDown(() => rig.dispose());

    test('REC mirror while stopped arms and starts playback; status follows', () {
      _rec0(rig);
      final ribbon = rig.gb.ribbon;
      expect(ribbon.recordStatus, RibbonRecordStatus.live);
      ribbon.toggleRecord();
      expect(rig.gb.transport.isRecording, isTrue);
      expect(rig.gb.transport.isPlaying, isTrue);
      expect(ribbon.recordStatus, RibbonRecordStatus.recording);
      ribbon.toggleRecord();
      expect(rig.gb.transport.isRecording, isFalse);
      expect(ribbon.recordStatus, RibbonRecordStatus.live);
    });

    test('count-in: REC mirror starts with the metronome count-in', () {
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec1)),
      );
      rig.gb.ribbon.toggleRecord();
      expect(rig.session.countingIn.value, isTrue);
      expect(rig.gb.ribbon.recordStatus, RibbonRecordStatus.countIn);
    });

    test('armed while stopped: ribbon notes are not written, status says so', () {
      rig.session.selectPart(11);
      rig.gb.transport.setRecording(true);
      expect(rig.gb.ribbon.recordStatus, RibbonRecordStatus.armed);
      rig.gb.ribbon.touch(0.5);
      rig.engine.debugEmitNote(11, 62, tick: 48);
      rig.tick();
      expect(rig.session.pattern.parts[11].steps[2].on, isFalse);
    });

    test('ribbon notes go into the selected part while recording + playing', () {
      _rec0(rig);
      rig.session.selectPart(11);
      rig.gb.ribbon.toggleRecord();
      rig.stepTo(1);
      final steps = rig.session.slices.partSteps(11);
      var notified = 0;
      void l() => notified++;
      steps.addListener(l);
      rig.gb.ribbon.touch(0.5);
      expect(rig.gb.ribbon.part, 11);
      rig.engine
        ..debugEmitNote(11, 62, tick: 48)
        ..debugEmitNote(11, 62, on: false, tick: 60)
        ..debugEmitNote(11, 64, tick: 72);
      rig.tick();
      steps.removeListener(l);
      // Visible in Steps immediately (slice notified).
      expect(notified, greaterThan(0));
      expect(steps.value[2].notes, <int>[62]);
      expect(steps.value[2].gate, closeTo(0.5, 1e-9));
      expect(steps.value[3].notes, <int>[64]);
      // Other parts untouched.
      expect(rig.session.pattern.parts[10].steps[2].on, isFalse);
    });
  });

  group('● Rec notes take (TransportController.toggleTake)', () {
    late TestRig rig;
    setUp(() => rig = TestRig());
    tearDown(() => rig.dispose());

    test('stopped: starts playback with a 1-bar count-in, then records', () {
      final t = rig.gb.transport;
      t.toggleTake();
      expect(t.isRecording, isTrue);
      expect(t.isPlaying, isTrue);
      expect(rig.session.countingIn.value, isTrue);
      expect(rig.engine.active.global(GlobalParam.length), 16);
      rig.stepTo(0);
      expect(t.countInBeats.value, 4);
      rig.completeLoop();
      expect(rig.session.countingIn.value, isFalse);
      rig.stepTo(0);
      expect(rig.gb.live.isActive, isTrue);
      // Again: recording ends, the transport keeps playing.
      t.toggleTake();
      expect(t.isRecording, isFalse);
      expect(t.isPlaying, isTrue);
    });

    test('metronome mode On still gets the 1-bar count-in; Rec 0 none', () {
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.on)),
      );
      rig.gb.transport.toggleTake();
      expect(rig.session.countingIn.value, isTrue);
      rig.gb.transport.stop();
      _rec0(rig);
      rig.gb.transport.toggleTake();
      expect(rig.session.countingIn.value, isFalse);
      expect(rig.gb.transport.isPlaying, isTrue);
    });

    test('playing: overdub starts immediately (no count-in)', () {
      final t = rig.gb.transport;
      t.play();
      rig.stepTo(3);
      t.toggleTake();
      expect(t.isRecording, isTrue);
      expect(rig.session.countingIn.value, isFalse);
      expect(rig.gb.live.isActive, isTrue);
    });

    test('recorded step is published for the Steps flash, then cleared', () {
      _rec0(rig);
      final live = rig.gb.live;
      rig.gb.transport.toggleTake();
      rig.stepTo(2);
      expect(live.lastRecorded.value, isNull);
      rig.gb.performance.padDown(0);
      rig.gb.performance.padUp(0);
      expect(live.lastRecorded.value, (0, 2));
      rig.tick(LiveRecorder.flashDuration.inMilliseconds + 10);
      expect(live.lastRecorded.value, isNull);
    });

    test('trigger mode: Steps follow the recorded pad, take counts notes', () {
      _rec0(rig);
      final live = rig.gb.live;
      rig.session.selectPart(0);
      rig.gb.transport.toggleTake();
      rig.stepTo(4);
      expect(live.takeNotes.value, 0);
      rig.gb.performance.padDown(1);
      rig.gb.performance.padUp(1);
      expect(rig.session.selectedPart, 1);
      expect(live.takeNotes.value, 1);
      expect(live.lastRecorded.value?.$1, 1);
      rig.gb.transport.toggleTake();
      rig.gb.transport.toggleTake();
      expect(live.takeNotes.value, 0);
    });
  });
}
