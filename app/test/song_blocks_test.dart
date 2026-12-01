import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/logic/song_arranger.dart';

import 'json_schema_lite.dart';
import 'test_rig.dart';

Map<String, Object?> _rt(Map<String, Object?> j) =>
    (jsonDecode(jsonEncode(j)) as Map<Object?, Object?>).cast<String, Object?>();

void main() {
  group('Song blocks (model)', () {
    Song abc() => Song(name: 'B')
        .appendBlock(const SongPosition(pattern: 0), repeats: 2)
        .appendBlock(const SongPosition(pattern: 1))
        .appendBlock(const SongPosition(pattern: 2), repeats: 3);

    test('blocks = runs of repeat positions; summary', () {
      final s = abc();
      expect(s.length, 6);
      expect(s.blocks.map((b) => (b.pattern, b.start, b.repeats)), [
        (0, 0, 2),
        (1, 2, 1),
        (2, 3, 3),
      ]);
      expect(s.blockIndexOf(4), 2);
      expect(s.blockIndexOf(6), -1);
      expect(SongArranger.summary(s), 'A01 x2, A02, A03 x3');
    });

    test('two equal neighbouring blocks stay separate (explicit flags)', () {
      final s = Song()
          .appendBlock(const SongPosition(pattern: 0))
          .appendBlock(const SongPosition(pattern: 0));
      expect(s.blocks, hasLength(2));
      final back = Song.fromJson(_rt(s.toJson()));
      expect(back.blocks, hasLength(2));
      expect(back.positions, s.positions);
    });

    test('repeats -/+, delete, duplicate, move keep events with their loops', () {
      var s = abc().copyWith(events: const <SongEvent>[
        SongEvent(2, 0, SongEventType.mute, <num>[1, 1]), // block 1
        SongEvent(3, 96, SongEventType.tempo, <num>[100]), // block 2, loop 1
      ]);
      s = s.withBlockRepeats(0, 4);
      expect(s.blocks[0].repeats, 4);
      expect(s.length, 8);
      expect(s.eventsAt(4).single.type, SongEventType.mute);
      s = s.withBlockRepeats(0, 1);
      expect(s.length, 5);
      expect(s.eventsAt(1).single.type, SongEventType.mute);

      final moved = s.moveBlock(2, 0);
      expect(moved.blocks.map((b) => b.pattern), [2, 0, 1]);
      expect(moved.eventsAt(0).single.type, SongEventType.tempo);
      expect(moved.eventsAt(4).single.type, SongEventType.mute);

      final dup = s.duplicateBlock(1);
      expect(dup.blocks.map((b) => b.pattern), [0, 1, 1, 2]);
      expect(dup.blocks, hasLength(4), reason: 'copy is its own block');
      expect(dup.events.where((e) => e.type == SongEventType.mute), hasLength(2));

      final del = s.deleteBlock(1);
      expect(del.blocks.map((b) => b.pattern), [0, 2]);
      expect(del.events.single.type, SongEventType.tempo);
      expect(del.events.single.pos, 1);
    });

    test('updateBlock changes every loop of the block, flags kept', () {
      final s = abc().updateBlock(2, (p) => p.copyWith(noteOffset: 5, bpm: 99));
      expect(s.blocks[2].repeats, 3);
      for (var i = 3; i < 6; i++) {
        expect(s.positions[i].noteOffset, 5);
        expect(s.positions[i].bpm, 99);
      }
    });

    test('limits: at most 256 loops', () {
      var s = Song().appendBlock(const SongPosition(pattern: 0), repeats: 300);
      expect(s.length, Song.maxPositions);
      s = s.appendBlock(const SongPosition(pattern: 1));
      expect(s.blocks, hasLength(1));
      expect(s.withBlockRepeats(0, 1000).length, Song.maxPositions);
    });

    test('normalisation: a repeat flag that differs from its predecessor starts a block', () {
      final s = Song(positions: const <SongPosition>[
        SongPosition(pattern: 0, repeat: true),
        SongPosition(pattern: 1, repeat: true),
        SongPosition(pattern: 1, repeat: true),
      ]);
      expect(s.positions.map((p) => p.repeat), [false, false, true]);
      expect(s.blocks.map((b) => b.repeats), [1, 2]);
    });

    test('migration: legacy JSON (no "blocks") groups equal neighbours', () {
      final legacy = <String, Object?>{
        'name': 'OLD',
        'positions': <Object?>[
          <String, Object?>{'pattern': 0},
          <String, Object?>{'pattern': 0},
          <String, Object?>{'pattern': 1, 'noteOffset': 2},
          <String, Object?>{'pattern': 1},
        ],
      };
      final s = Song.fromJson(legacy);
      expect(s.blocks.map((b) => (b.pattern, b.repeats)), [(0, 2), (1, 1), (1, 1)]);
      final out = s.toJson();
      expect(out['blocks'], isTrue);
      expect((out['positions']! as List<Object?>)[1], <String, Object?>{
        'pattern': 0,
        'repeat': true,
      });
    });

    test('schema accepts the new fields', () {
      final schema = JsonSchemaLite(
        (jsonDecode(File('../docs/schema/pulse_project.v3.schema.json').readAsStringSync())
                as Map<Object?, Object?>)
            .cast<String, Object?>(),
      );
      final p = Project().withSong(0, abc());
      expect(schema.validate(_rt(p.toJson())), isEmpty);
    });
  });

  group('SongController blocks', () {
    late TestRig rig;
    setUp(() => rig = TestRig());
    tearDown(() => rig.dispose());

    void patterns() {
      rig.session
        ..updatePattern(0, (p) => p.copyWith(name: 'P0', bpm: 100))
        ..updatePattern(1, (p) => p.copyWith(name: 'P1', bpm: 110))
        ..updatePattern(2, (p) => p.copyWith(name: 'P2', bpm: 120));
    }

    test('add / repeats / move / duplicate / delete are undoable', () {
      patterns();
      final s = rig.gb.songs
        ..addBlock(0)
        ..addBlock(1)
        ..setBlockRepeats(0, 3);
      expect(s.summary(), 'A01 x3, A02');
      s.moveBlock(1, 0);
      expect(s.summary(), 'A02, A01 x3');
      s.duplicateBlock(0);
      expect(s.summary(), 'A02, A02, A01 x3');
      s.deleteBlock(1);
      expect(s.summary(), 'A02, A01 x3');
      rig.session.undo();
      expect(s.summary(), 'A02, A02, A01 x3');
      s
        ..setBlockTranspose(2, 4)
        ..setBlockBpm(2, 90);
      expect(s.blocks[2].position.noteOffset, 4);
      expect(s.song.positions.last.bpm, 90);
    });

    test('play order follows blocks × repeats (fake engine loops)', () {
      patterns();
      final s = rig.gb.songs
        ..addBlock(1)
        ..addBlock(0, repeats: 2)
        ..addBlock(2);
      final heard = <(int, int, int)>[]; // (position, block, pattern)
      void note() => heard.add((
        s.position.value,
        s.playingBlock,
        rig.session.currentPatternIndex,
      ));
      s.play();
      rig.stepTo(0);
      note();
      for (var k = 0; k < 3; k++) {
        rig.completeLoop();
        note();
      }
      expect(heard, [(0, 0, 1), (1, 1, 0), (2, 1, 0), (3, 2, 2)]);
      rig.completeLoop(); // the silent end buffer becomes active: stop
      expect(s.playing.value, isFalse);
    });

    test('editing while playing keeps the playing loop and re-queues', () {
      patterns();
      final s = rig.gb.songs
        ..addBlock(0)
        ..addBlock(1, repeats: 2)
        ..addBlock(2);
      s.play();
      rig.stepTo(0);
      rig.completeLoop(); // block 1, loop 1 (position 1)
      expect(s.playingBlock, 1);
      s.moveBlock(1, 0); // playing block moves to the front
      expect(s.position.value, 0);
      expect(s.playingBlock, 0);
      // Next: loop 2 of the same block.
      rig.completeLoop();
      expect(s.position.value, 1);
      expect(rig.session.currentPatternIndex, 1);
      // Delete the playing block: the block now in its place follows.
      s.deleteBlock(0);
      rig.completeLoop();
      expect(rig.session.currentPatternIndex, 0);
      expect(s.playingBlock, 0);
    });

    test('song list: new, duplicate, delete (undoable, next-song links cleared)', () {
      final s = rig.gb.songs..addBlock(0);
      expect(s.usedSongs, [0]);
      final n = s.newSong();
      expect(n, 1);
      expect(s.songIndex, 1);
      expect(s.song.name, 'SONG 2');
      s.addBlock(1);
      s.select(0);
      s.setNextSong(1);
      final d = s.duplicateSong(1);
      expect(d, 2);
      expect(s.songAt(2).name, 'SONG 2 2');
      expect(s.songAt(2).blocks.single.pattern, 1);
      expect(s.usedSongs, [0, 1, 2]);
      s.deleteSong(1);
      expect(s.songAt(1).isDefault, isTrue);
      expect(s.songAt(0).nextSong, isNull);
      rig.session.undo();
      expect(s.songAt(1).isDefault, isFalse);
      expect(s.songAt(0).nextSong, 1);
    });

    test('WAV export renders every loop of every block', () async {
      patterns();
      rig.gb.songs
        ..rename('BLK')
        ..addBlock(0, repeats: 2)
        ..addBlock(2);
      final path = await rig.gb.export.exportSongAudio(0, tailSeconds: 1);
      expect(path, 'BLK_S01.wav');
      final job = rig.engine.renderJobs.single;
      expect(job.schedule, hasLength(3));
      final secs = 2 * 16 * 0.25 * 60 / 100 + 16 * 0.25 * 60 / 120;
      expect(job.frames, (secs * 48000).round() + 48000);
    });

    test('song from chain groups repeats into one block', () {
      rig.session.updatePattern(0, (p) => p.copyWith(chainTo: 1, chainRepeat: 2));
      rig.gb.songs.songFromChain(0);
      expect(rig.gb.songs.summary(), 'A01 x2, A02');
    });

    test('transpose of a block reaches the engine at the block start', () {
      patterns();
      final s = rig.gb.songs
        ..addBlock(0)
        ..addBlock(1)
        ..setBlockTranspose(1, 3);
      s.play();
      final t0 = rig.engine.pending.timedEvents.first;
      expect(t0.param, GlobalParam.transpose.value);
      expect(t0.value, 3);
    });
  });
}
