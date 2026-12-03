import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/logic/midi_file.dart';

import 'test_rig.dart';

void main() {
  late TestRig rig;
  setUp(() => rig = TestRig());
  tearDown(() => rig.dispose());

  group('step flags (chance / condition / micro timing)', () {
    test('pack / unpack round trip and plain on = 1', () {
      expect(packStepFlags(), 1);
      final f = packStepFlags(chance: 37, condition: StepCondition.c3of4, micro: -3);
      expect(unpackStepFlags(f), (37, StepCondition.c3of4, -3));
      expect(unpackStepFlags(1), (100, StepCondition.none, 0));
      expect(packStepFlags(chance: 0, micro: 20), packStepFlags(chance: 1, micro: 7));
    });

    test('SeqStep JSON keeps the flags, plain steps stay compact', () {
      const plain = SeqStep(on: true, notes: <int>[60]);
      expect(plain.toJson().keys, <String>['n', 'v', 'g']);
      final st = SeqStep.withNotes(<int>[60]).copyWith(
        chance: 50,
        condition: StepCondition.fill,
        micro: 5,
      );
      final json = st.toJson();
      expect(json['p'], 50);
      expect(json['c'], 'FILL');
      expect(json['m'], 5);
      final back = SeqStep.fromJson(json);
      expect(back, st);
      expect(back.hasTrigFlags, isTrue);
      expect(SeqStep.fromJson(<String, Object?>{'n': <int>[60], 'c': 'nonsense'}).condition, StepCondition.none);
    });

    test('controller edits reach the engine', () {
      final seq = rig.gb.sequencer;
      rig.session.selectPart(0);
      seq.toggleStep(4);
      seq.setChance(4, 25);
      seq.setCondition(4, StepCondition.c1of2);
      seq.setMicro(4, -2);
      final st = rig.session.part.steps[4];
      expect((st.chance, st.condition, st.micro), (25, StepCondition.c1of2, -2));
      expect(unpackStepFlags(rig.engine.active.steps[0][4]!.flags), (25, StepCondition.c1of2, -2));
      // one undo step per control
      rig.session.undo();
      expect(rig.session.part.steps[4].micro, 0);
    });

    test('flags survive the pattern blob (W2) round trip', () {
      final blobRig = TestRig(patternBlobs: true);
      addTearDown(blobRig.dispose);
      blobRig.session.updatePart(
        1,
        (p) => p.withStep(3, SeqStep.withNotes(<int>[62]).copyWith(chance: 70, micro: 4)),
      );
      blobRig.session.resyncPattern();
      expect(unpackStepFlags(blobRig.engine.active.steps[1][3]!.flags), (70, StepCondition.none, 4));
    });

    test('FILL is a performance switch', () {
      final perf = rig.gb.performance;
      perf.setFill(true);
      expect(rig.engine.performanceGlobals[GlobalParam.fill.value], 1);
      expect(perf.fill.value, isTrue);
      perf.setFill(false);
      expect(rig.engine.performanceGlobals[GlobalParam.fill.value], 0);
    });
  });

  group('part length (polymeter)', () {
    test('set, undo and engine param', () {
      final seq = rig.gb.sequencer;
      rig.session.selectPart(2);
      expect(seq.partLength(), 0);
      seq.setPartLength(12);
      expect(seq.partLength(), 12);
      expect(rig.engine.active.part(2, PartParam.partLength), 12);
      expect(seq.isInPartLength(11), isTrue);
      expect(seq.isInPartLength(12), isFalse);
      rig.session.undo();
      expect(seq.partLength(), 0);
    });

    test('part JSON keeps the length', () {
      final p = Part().withParam(PartParam.partLength, 5);
      expect(Part.fromJson(p.toJson())[PartParam.partLength], 5);
    });
  });

  group('arrangement recording', () {
    test('every loop is written, repeats become blocks', () {
      final songs = rig.gb.songs;
      songs.startArrange();
      expect(songs.arranging.value, isTrue);
      rig.stepTo(0);
      rig.completeLoop(); // A01 loop 1
      rig.completeLoop(); // A01 loop 2
      rig.gb.patterns.select(1);
      rig.completeLoop(); // A01 loop 3 (switch at the end) -> A02 plays
      expect(rig.session.playingPatternIndex.value, 1);
      rig.completeLoop(); // A02 loop 1
      rig.stepTo(10);
      final n = songs.stopArrange();
      expect(n, 5, reason: '3 × A01, 1 × A02 + the half-played A02 loop');
      final blocks = songs.blocks;
      expect(blocks.map((b) => (b.pattern, b.repeats)).toList(), <(int, int)>[(0, 3), (1, 2)]);
      // one undo step for the take
      rig.session.undo();
      expect(songs.song.isEmpty, isTrue);
    });

    test('replace clears the song first, append keeps it', () {
      final songs = rig.gb.songs;
      songs.addBlock(5, repeats: 2);
      songs.startArrange();
      rig.stepTo(0);
      rig.completeLoop();
      songs.stopArrange();
      expect(songs.blocks.first.pattern, 5);
      expect(songs.blocks.last.pattern, 0);
      songs.startArrange(replace: true);
      rig.stepTo(0);
      rig.completeLoop();
      songs.stopArrange();
      expect(songs.blocks.map((b) => b.pattern).toList(), <int>[0]);
    });
  });

  group('MIDI file', () {
    int u32(Uint8List b, int at) => (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3];

    test('header, tracks, note count and polymeter', () {
      var p = GroovePattern();
      for (final s in <int>[0, 4, 8, 12]) {
        p = p.updatePart(0, (x) => x.withStep(s, SeqStep.withNotes(<int>[60])));
      }
      p = p.updatePart(11, (x) => x.withStep(0, SeqStep.withNotes(<int>[48, 55], gate: 2)));
      p = p.updatePart(11, (x) => x.withParam(PartParam.partLength, 3));
      final bytes = MidiFileWriter.pattern(p, MidiMap(), loops: 1, isDrum: (x) => x.kind == PartKind.drum || x.name.contains('KICK'));
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'MThd');
      expect(u32(bytes, 4), 6);
      expect((bytes[8] << 8) | bytes[9], 1, reason: 'type 1');
      expect((bytes[10] << 8) | bytes[11], 3, reason: 'tempo + 2 part tracks');
      expect((bytes[12] << 8) | bytes[13], PeConst.ppqn);
      // count note-ons in the whole file
      var ons = 0;
      for (var i = 0; i + 2 < bytes.length; i++) {
        if (bytes[i] & 0xf0 == 0x90 && bytes[i + 2] > 0 && bytes[i + 1] < 128) ons++;
      }
      // kick 4, synth: 16 steps / length 3 -> 6 hits × 2 notes = 12
      expect(ons, greaterThanOrEqualTo(16));
    });

    test('conditions decide the loops', () {
      var p = GroovePattern();
      expect(MidiFileWriter.loopsFor(p), 1);
      p = p.updatePart(0, (x) => x.withStep(0, SeqStep.withNotes(<int>[60]).copyWith(condition: StepCondition.c2of3)));
      p = p.updatePart(1, (x) => x.withStep(0, SeqStep.withNotes(<int>[60]).copyWith(condition: StepCondition.c1of4)));
      expect(MidiFileWriter.loopsFor(p), 12);
    });

    test('song export follows the blocks', () {
      final songs = rig.gb.songs;
      rig.session.selectPart(0);
      rig.gb.sequencer.toggleStep(0);
      songs.addBlock(0, repeats: 3);
      final bytes = rig.gb.export.encodeSongMidi(songs.songIndex);
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'MThd');
      var ons = 0;
      for (var i = 0; i + 2 < bytes.length; i++) {
        if (bytes[i] == 0x99 && bytes[i + 2] > 0) ons++;
      }
      expect(ons, 3, reason: 'one kick per loop on the drum channel');
    });
  });
}
