import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/logic/logic.dart';

import 'test_rig.dart';

void main() {
  group('GroovePattern.activeParts', () {
    test('defaults to the parts with content, at least 1', () {
      final p = GroovePattern.init();
      expect(p.activeParts, isNull);
      expect(p.partCount, 1);
      final withStep = p.updatePart(
        4,
        (x) => x.withStep(0, SeqStep.withNotes(const <int>[60])),
      );
      expect(withStep.partCount, 5);
      expect(withStep.copyWith(activeParts: 8).partCount, 8);
      // Never hides a part with content.
      expect(withStep.copyWith(activeParts: 2).partCount, 5);
    });

    test('JSON round trip; absent when unset', () {
      final p = GroovePattern.init().copyWith(activeParts: 3);
      final json = p.toJson();
      expect(json['activeParts'], 3);
      expect(GroovePattern.fromJson(json).activeParts, 3);
      expect(GroovePattern.init().toJson().containsKey('activeParts'), isFalse);
      expect(
        GroovePattern.fromJson(<String, Object?>{'activeParts': 99}).activeParts,
        16,
      );
    });
  });

  group('PatternController new / duplicate', () {
    test('newPattern uses the next free slot, selects it, is undoable', () {
      final rig = TestRig();
      addTearDown(rig.dispose);
      final pc = rig.gb.patterns;
      expect(pc.nextFreeSlot, 0);
      // Make slot 0 used.
      pc.rename('FIRST');
      expect(pc.nextFreeSlot, 1);
      final i = pc.newPattern(name: 'NEW ONE');
      expect(i, 1);
      expect(pc.currentIndex, 1);
      expect(pc.pattern.name, 'NEW ONE');
      expect(pc.pattern.partCount, 1);
      expect(pc.usedSlots, <int>[0, 1]);
      rig.session.undo();
      expect(pc.isEmptySlot(1), isTrue);
    });

    test('duplicatePattern copies the current pattern', () {
      final rig = TestRig();
      addTearDown(rig.dispose);
      final pc = rig.gb.patterns;
      pc.rename('SRC');
      rig.gb.transport.setBpm(133);
      final i = pc.duplicatePattern(name: 'COPY');
      expect(i, 1);
      expect(pc.pattern.name, 'COPY');
      expect(pc.pattern.bpm, 133);
    });
  });

  group('PartEditorController add / remove part', () {
    test('addPart grows the part count up to 16 and selects the part', () {
      final rig = TestRig();
      addTearDown(rig.dispose);
      final ed = rig.gb.partEditor;
      expect(ed.partCount, 1);
      final i = ed.addPart(category: OscCategory.synth);
      expect(i, 1);
      expect(ed.partCount, 2);
      expect(ed.partIndex, 1);
      expect(ed.oscCategory, OscCategory.synth);
      expect(ed.part.name, 'SYNTH');
      for (var n = 2; n < 16; n++) {
        expect(ed.addPart(), n);
      }
      expect(ed.addPart(), isNull);
      expect(ed.partCount, 16);
    });

    test('removePart shifts later parts down and is undoable', () {
      final rig = TestRig();
      addTearDown(rig.dispose);
      final ed = rig.gb.partEditor;
      ed.addPart(category: OscCategory.snare, name: 'SN');
      ed.addPart(category: OscCategory.hat, name: 'HH');
      expect(ed.partCount, 3);
      ed.removePart(1);
      expect(ed.partCount, 2);
      expect(rig.session.pattern.parts[1].name, 'HH');
      rig.session.undo();
      expect(rig.session.pattern.parts[1].name, 'SN');
      expect(rig.session.pattern.partCount, 3);
    });
  });

  group('SamplerController master recording', () {
    test('records the master output, downloads a WAV, keeps as sample', () async {
      final rig = TestRig();
      addTearDown(rig.dispose);
      final s = rig.gb.sampler;
      rig.engine.debugCaptureResult = SampleBuffer(
        data: Float32List.fromList(List<double>.filled(2000, 0.25)),
        channels: 2,
        sampleRate: 48000,
      );
      expect(await s.startMasterRecording(), isTrue);
      expect(s.masterRecording.value, isTrue);
      final take = await s.stopMasterRecording();
      expect(take, isNotNull);
      expect(take!.frames, 1000);
      expect(s.masterRecording.value, isFalse);
      expect(s.samples, isEmpty);
      final path = await s.saveMasterTakeWav(name: 'take');
      expect(path, 'take.wav');
      expect(rig.platform.files.saved['take.wav'], isNotNull);
      final meta = await s.keepMasterTakeAsSample();
      expect(meta, isNotNull);
      expect(s.samples, hasLength(1));
    });
  });

  group('ExportController cancel', () {
    test('a cancelled export saves nothing', () async {
      final rig = TestRig();
      addTearDown(rig.dispose);
      final ex = rig.gb.export;
      final future = ex.exportPatternAudio(0, loops: 1, tailSeconds: 0);
      ex.cancel();
      expect(await future, isNull);
      expect(ex.status.value.phase, ExportPhase.idle);
      expect(rig.platform.files.saved, isEmpty);
    });
  });
}
