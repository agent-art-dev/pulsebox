import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/data/audio/wav_codec.dart';
import 'package:pulsebox/logic/logic.dart';
import 'package:pulsebox/ui/pages/menu.dart';
import 'package:pulsebox/ui/prefs/ui_prefs_store.dart';
import 'package:pulsebox/ui/tiles/tile_grid.dart';

import 'ui_test_utils.dart';

const Size _desktop = Size(1440, 900);
const Size _phone = Size(390, 844);

Finder _key(String k) => find.byKey(ValueKey<String>(k));

void main() {
  testWidgets('pad mode switching and step toggle via pads', (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final perf = rig.gb.performance;
    await scrollToTile(tester, _key('tile-pads'));
    await scrollToTile(tester, _key('pad-mode-menu'));
    await tester.tap(_key('pad-mode-menu'));
    await tester.pumpAndSettle();
    await tester.tap(_key('mode-sequencer').last);
    await tester.pumpAndSettle();
    expect(perf.padMode, PadMode.sequencer);
    expect(rig.gb.sequencer.isOn(0), isFalse);
    await tester.tap(_key('pad-0'));
    await tester.pump();
    expect(rig.gb.sequencer.isOn(0), isTrue);
    await tester.tap(_key('pad-0'));
    await tester.pump();
    expect(rig.gb.sequencer.isOn(0), isFalse);

    await tester.tap(_key('pad-mode-menu'));
    await tester.pumpAndSettle();
    await tester.tap(_key('mode-part-mute').last);
    await tester.pumpAndSettle();
    expect(perf.partMute, isTrue);
    await endApp(tester, rig);
  });

  testWidgets('trigger pads play and select the part', (tester) async {
    final rig = await pumpApp(tester, _phone);
    await scrollToTile(tester, _key('tile-pads'));
    await scrollToTile(tester, _key('pad-2'));
    final g = await tester.startGesture(tester.getCenter(_key('pad-2')));
    await tester.pump();
    expect(rig.gb.partEditor.partIndex, 2);
    expect(rig.gb.performance.heldPads.value, contains(2));
    await g.up();
    await tester.pump();
    expect(rig.gb.performance.heldPads.value, isEmpty);
    await endApp(tester, rig);
  });

  testWidgets('knob drag changes the parameter', (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final before = rig.gb.partEditor.value(PartParam.resonance);
    await scrollToTile(tester, _key('tile-sound'));
    await tester.tap(_key('sound-tab-1'));
    await tester.pump();
    await scrollToTile(tester, _key('knob-resonance'));
    await tester.drag(_key('knob-resonance'), const Offset(0, -80));
    await tester.pump();
    expect(rig.gb.partEditor.value(PartParam.resonance), greaterThan(before));
    await endApp(tester, rig);
  });

  testWidgets('every menu page opens without exceptions', (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await tester.tap(_key('btn-menu'));
    await tester.pumpAndSettle();
    expect(_key('menu-patternSettings'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final ctx = tester.element(find.byType(TileGrid));
    for (final p in PulsePage.values) {
      unawaited(openPage(ctx, p));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: p.name);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await endApp(tester, rig);
  });

  testWidgets('menu pages fit on a phone', (tester) async {
    final rig = await pumpApp(tester, const Size(360, 640));
    final ctx = tester.element(find.byType(TileGrid));
    for (final p in PulsePage.values) {
      unawaited(openPage(ctx, p));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: p.name);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await endApp(tester, rig);
  });

  testWidgets('tiles reorder via menu and drag, layout persists', (tester) async {
    final store = MemoryUiPrefsStore();
    final rig = await pumpApp(tester, _desktop, store: store);
    List<Object?> order() => store.data!['order']! as List<Object?>;
    // Tile menu: move Patterns up (past Master FX, the default first tile).
    await scrollToTile(tester, _key('tile-patterns'));
    await tester.tap(_key('tile-menu-patterns'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move up'));
    await tester.pumpAndSettle();
    expect(order().indexOf('patterns'), lessThan(order().indexOf('masterFx')));

    // Hide a tile.
    await scrollToTile(tester, _key('tile-tube'));
    await tester.tap(_key('tile-menu-tube'));
    await tester.pumpAndSettle();
    await tester.tap(_key('tile-hide-tube'));
    await tester.pumpAndSettle();
    expect(_key('tile-tube'), findsNothing);
    expect(store.data!['hidden'], <Object?>['tube']);

    // Edit mode + long-press drag Sound onto the first tile (Patterns).
    final scrollable = find
        .descendant(of: tileGrid, matching: find.byType(Scrollable))
        .first;
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pump();
    await tester.tap(_key('btn-layout'));
    await tester.pumpAndSettle();
    expect(_key('layout-done'), findsOneWidget);
    final g = await tester.startGesture(tester.getCenter(_key('tile-sound')));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await g.moveTo(tester.getCenter(_key('tile-patterns')));
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
    expect(order().first, 'sound');
    await tester.tap(_key('layout-done'));
    await tester.pumpAndSettle();
    await endApp(tester, rig);

    // A new app instance restores the layout.
    final rig2 = await pumpApp(tester, _desktop, store: store);
    await tester.pumpAndSettle();
    expect(_key('tile-tube'), findsNothing);
    expect(
      tester.getTopLeft(_key('tile-sound')).dx,
      lessThan(tester.getTopLeft(_key('tile-patterns')).dx),
    );
    await endApp(tester, rig2);
  });

  testWidgets('reset layout restores the default order', (tester) async {
    final store = MemoryUiPrefsStore(<String, Object?>{
      'order': <String>['sampler'],
      'hidden': <String>['tube', 'transport'],
    });
    final rig = await pumpApp(tester, _desktop, store: store);
    await tester.pumpAndSettle();
    await tester.tap(_key('btn-layout'));
    await tester.pumpAndSettle();
    await tester.tap(_key('layout-reset'));
    await tester.pumpAndSettle();
    expect((store.data!['order']! as List<Object?>).first, 'masterFx');
    expect(store.data!['hidden'], isEmpty);
    await tester.tap(_key('layout-done'));
    await tester.pumpAndSettle();
    await scrollToTile(tester, _key('tile-tube'));
    expect(_key('tile-tube'), findsOneWidget);
    await endApp(tester, rig);
  });

  testWidgets('"+" adds a pattern and a part', (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await scrollToTile(tester, _key('pattern-add'));
    await tester.tap(_key('pattern-add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, 'MY GROOVE');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(rig.gb.patterns.pattern.name, 'MY GROOVE');
    expect(rig.gb.patterns.usedSlots, contains(rig.gb.patterns.currentIndex));

    expect(rig.gb.partEditor.partCount, 1);
    await scrollToTile(tester, _key('tile-parts'));
    await scrollToTile(tester, _key('part-add'));
    await tester.tap(_key('part-add'));
    await tester.pumpAndSettle();
    await tester.tap(_key('add-cat-synth'));
    await tester.pumpAndSettle();
    expect(rig.gb.partEditor.partCount, 2);
    expect(rig.gb.partEditor.oscCategory, OscCategory.synth);
    expect(_key('part-row-1'), findsOneWidget);
    await endApp(tester, rig);
  });

  testWidgets('sample import flow assigns the sample to the part', (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final wav = WavCodec.encode(
      SampleBuffer(
        data: Float32List.fromList(List<double>.generate(4800, (i) => (i % 100) / 100)),
        channels: 1,
        sampleRate: 48000,
      ),
    );
    rig.platform.files.nextPick = PickedFile('loop.wav', Uint8List.fromList(wav));
    await scrollToTile(tester, _key('tile-sampler'));
    await scrollToTile(tester, _key('sampler-importWav'));
    await tester.tap(_key('sampler-importWav'));
    await tester.pumpAndSettle();
    expect(rig.gb.sampler.samples, hasLength(1));
    final slot = rig.gb.sampler.samples.first.slot;
    expect(rig.gb.partEditor.isSampleOsc, isTrue);
    expect(rig.gb.partEditor.part.sampleSlot, slot);
    // Waveform editor sheet is open.
    expect(find.text('Loop'), findsOneWidget);
    await endApp(tester, rig);
  });

  testWidgets('⏺ audio records from the top bar, Stop saves to Recordings',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    // Behaviour change (UX v5 §1): the ⏺ button sits in the top bar; Stop
    // saves automatically (no dialog) and the take shows up in Recordings.
    await tester.tap(_key('btn-rec-audio'));
    await tester.pump();
    await tester.pump();
    expect(rig.gb.recordings.state.value, AudioRecState.recording);
    expect(_key('rec-audio-strip'), findsOneWidget);
    await tester.tap(_key('btn-rec-audio'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(rig.gb.recordings.state.value, AudioRecState.idle);
    expect(rig.gb.recordings.audio.value, hasLength(1));
    expect(_key('rec-audio-strip'), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_key('rec-saved-toast'), findsOneWidget);
    final id = rig.gb.recordings.audio.value.single.id;
    final path = await rig.gb.recordings.download(id);
    expect(path, endsWith('.wav'));
    expect(rig.platform.files.saved.keys.any((k) => k.endsWith('.wav')), isTrue);
    await endApp(tester, rig);
  });
}
