import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/logic/logic.dart';
import 'package:pulsebox/ui/pages/menu.dart';
import 'package:pulsebox/ui/tiles/tile_grid.dart';

import 'ui_test_utils.dart';

const Size _desktop = Size(1440, 900);
const Size _phone = Size(390, 844);

Finder _key(String k) => find.byKey(ValueKey<String>(k));

String _hint(WidgetTester tester) =>
    tester.widget<Text>(_key('steps-lane-hint').first).data!;

Future<void> _lane(WidgetTester tester, int i) async {
  await scrollToTile(tester, _key('step-lane-$i'));
  await tester.tap(_key('step-lane-$i'));
  await tester.pump();
}

void main() {
  // Reproduction of "lane selection does nothing": before UX v5 switching
  // to an empty accent / roll lane produced a grid that looked exactly
  // like an empty notes grid (same cells, no text, no level control, the
  // part's notes vanished, the tab colour never changed).
  for (final size in const <Size>[_phone, _desktop]) {
    testWidgets('steps lanes switch visibly and edit accents / rolls at $size',
        (tester) async {
      final rig = await pumpApp(tester, size);
      final seq = rig.gb.sequencer;
      await scrollToTile(tester, _key('tile-steps'));
      // A note on step 0 of the selected part, no accent / roll there yet.
      seq
        ..setStep(0, SeqStep.withNotes(const <int>[60]))
        ..setAccent(AccentGroup.drum, 0, false)
        ..setRollStep(0, false);
      await tester.pump();

      await scrollToTile(tester, _key('steps-lane-hint'));
      final notesHint = _hint(tester);
      expect(notesHint, contains('Notes'));
      expect(_key('steps-accent-level'), findsNothing);

      // ACC DRUMS: other text, a level control, the note stays visible.
      await _lane(tester, 1);
      expect(_hint(tester), isNot(notesHint));
      expect(_hint(tester), contains('louder'));
      expect(_key('steps-accent-level'), findsOneWidget);
      expect(_key('step-ghost-0'), findsOneWidget);
      await scrollToTile(tester, _key('mini-step-0'));
      await tester.tap(_key('mini-step-0'));
      await tester.pump();
      expect(seq.isAccent(AccentGroup.drum, 0), isTrue);
      expect(_key('step-mark-0'), findsOneWidget);

      // Accent level slider: one gesture = one undo step.
      final before = seq.accentTrack(AccentGroup.drum).level;
      await scrollToTile(tester, _key('steps-accent-level'));
      final r = tester.getRect(_key('steps-accent-level'));
      await tester.tapAt(Offset(r.left + r.width * 0.9, r.center.dy));
      await tester.pump();
      expect(seq.accentTrack(AccentGroup.drum).level, greaterThan(before));
      expect(rig.gb.session.undoLabel, 'Accent level');

      // ROLL lane.
      await _lane(tester, 3);
      expect(_hint(tester), contains('Roll'));
      expect(_key('steps-roll-hits'), findsOneWidget);
      await scrollToTile(tester, _key('mini-step-0'));
      await tester.tap(_key('mini-step-0'));
      await tester.pump();
      expect(seq.isRoll(0), isTrue);

      // Back to NOTES: the note shows its roll mark (and the accent mark
      // when the part is in the drum accent group).
      await _lane(tester, 0);
      expect(_key('step-roll-mark-0'), findsOneWidget);
      final group = rig.gb.partEditor.part.accentGroup;
      expect(
        _key('step-accent-mark-0'),
        group == AccentGroup.drum ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await endApp(tester, rig);
    });
  }

  testWidgets('steps part follows the part selected anywhere (Sound tile)',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await scrollToTile(tester, _key('steps-lane-hint'));
    final first = _hint(tester);
    rig.gb.partEditor.selectPart(1);
    await tester.pump();
    expect(_hint(tester), isNot(first));
    expect(_hint(tester), contains('02 '));
    // The badge sits in the tile header, above the hint scrolled to.
    await tester.ensureVisible(_key('part-badge-prev').first);
    await tester.pumpAndSettle();
    await tester.tap(_key('part-badge-prev').first);
    await tester.pump();
    expect(rig.gb.partEditor.partIndex, 0);
    expect(_hint(tester), first);
    await endApp(tester, rig);
  });

  testWidgets('song tile: + block, repeats, drag to reorder, delete, play order',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final songs = rig.gb.songs;
    rig.session
      ..updatePattern(1, (p) => p.copyWith(name: 'SECOND'))
      ..updatePattern(2, (p) => p.copyWith(name: 'THIRD'));
    await tester.pump();
    await scrollToTile(tester, _key('tile-song'));
    await scrollToTile(tester, _key('song-add-block'));
    expect(_key('song-empty'), findsOneWidget);
    expect(tester.widget<Text>(_key('song-status')).data, contains('Empty'));

    for (final pattern in <int>[0, 1, 2]) {
      await tester.tap(_key('song-add-block').first);
      await tester.pumpAndSettle();
      await tester.tap(_key('block-pattern-$pattern'));
      await tester.pumpAndSettle();
    }
    expect(songs.blocks.map((b) => b.pattern), <int>[0, 1, 2]);

    // Tap block 1 → editor → repeats +.
    await scrollToTile(tester, _key('song-block-tap-1'));
    await tester.tap(_key('song-block-tap-1'));
    await tester.pump();
    expect(_key('song-block-editor'), findsOneWidget);
    await tester.tap(_key('song-block-plus'));
    await tester.pump();
    expect(songs.blocks[1].repeats, 2);
    expect(tester.widget<Text>(_key('song-block-repeats-1')).data, '×2');

    // Long-press + drag block 2 to the front. ReorderableList inserts at
    // block 0 when the dragged chip's leading edge lies in block 0's first
    // half (a proxy dragged past the list start lands at index 1), so drop
    // it a little right of block 0's centre (grabbed at its own centre).
    final from = tester.getCenter(_key('song-block-tap-2'));
    final to = tester.getCenter(_key('song-block-tap-0')) + const Offset(10, 0);
    final g = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 700));
    await g.moveTo(Offset.lerp(from, to, 0.5)!);
    await tester.pump(const Duration(milliseconds: 50));
    await g.moveTo(to);
    await tester.pump(const Duration(milliseconds: 100));
    await g.up();
    await tester.pumpAndSettle();
    expect(songs.blocks.map((b) => b.pattern), <int>[2, 0, 1]);

    // Play order with the fake engine's loops: 2, 0, 1, 1.
    final play = find.byKey(const ValueKey<String>('song-play'), skipOffstage: false);
    await tester.ensureVisible(play);
    await tester.pumpAndSettle();
    await tester.tap(play);
    await tester.pump();
    final heard = <int>[rig.session.currentPatternIndex];
    for (var k = 0; k < 3; k++) {
      rig.completeLoop();
      await tester.pump();
      heard.add(rig.session.currentPatternIndex);
    }
    expect(heard, <int>[2, 0, 1, 1]);
    expect(tester.widget<Text>(_key('song-status')).data, contains('loop 2/2'));
    final stop = find.byKey(const ValueKey<String>('song-stop'), skipOffstage: false);
    await tester.ensureVisible(stop);
    await tester.pump(const Duration(milliseconds: 300)); // playing: blink never settles
    await tester.tap(stop);
    await tester.pump();

    // Delete the selected block (undo toast).
    await scrollToTile(tester, _key('song-block-tap-0'));
    await tester.tap(_key('song-block-tap-0'));
    await tester.pump();
    await tester.tap(_key('song-block-delete'));
    await tester.pumpAndSettle();
    expect(songs.blocks.map((b) => b.pattern), <int>[0, 1]);
    expect(find.text('Undo'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('song list: new, rename via sheet, delete', (tester) async {
    final rig = await pumpApp(tester, _phone);
    final songs = rig.gb.songs..addBlock(0);
    await tester.pump();
    await scrollToTile(tester, _key('song-title'));
    await tester.tap(_key('song-title'));
    await tester.pumpAndSettle();
    expect(_key('song-item-0'), findsOneWidget);
    await tester.tap(_key('song-new'));
    await tester.pumpAndSettle();
    expect(songs.songIndex, 1);
    expect(tester.widget<Text>(_key('song-name')).data, 'SONG 2');

    await tester.tap(_key('song-title'));
    await tester.pumpAndSettle();
    await tester.tap(_key('song-item-menu-1'));
    await tester.pumpAndSettle();
    await tester.tap(_key('song-item-delete-1'));
    await tester.pumpAndSettle();
    expect(songs.songAt(1).isDefault, isTrue);
    expect(songs.songIndex, 0);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  // Overflow checks with real content (blocks, every steps lane, the song
  // editor with Advanced open) in both themes.
  for (final theme in const <String>['dark', 'light']) {
    for (final size in const <Size>[Size(360, 640), Size(390, 844), Size(1440, 900)]) {
      testWidgets('steps lanes + song tile/page without overflow at $size ($theme)',
          (tester) async {
        final rig = await pumpApp(tester, size, store: themedStore(theme));
        final songs = rig.gb.songs
          ..rename('A LONG SONG NAME')
          ..addBlock(0, repeats: 3)
          ..addBlock(1)
          ..addBlock(2, repeats: 12)
          ..setBlockMutes(1, List<bool>.filled(16, true));
        rig.gb.partEditor.setAccentGroup(AccentGroup.none);
        await tester.pump();
        for (var lane = 0; lane < 4; lane++) {
          await _lane(tester, lane);
          expect(tester.takeException(), isNull, reason: 'lane $lane');
        }
        await scrollToTile(tester, _key('song-block-tap-0'));
        await tester.tap(_key('song-block-tap-0'));
        await tester.pump();
        songs.play();
        await tester.pump();
        expect(tester.takeException(), isNull);
        songs.stop();
        await tester.pump();

        final ctx = tester.element(find.byType(TileGrid));
        openPage(ctx, PulsePage.song).ignore();
        await tester.pumpAndSettle();
        await tester.ensureVisible(_key('song-advanced'));
        await tester.tap(_key('song-advanced'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(_key('song-clear'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await endApp(tester, rig);
      });
    }
  }
}
