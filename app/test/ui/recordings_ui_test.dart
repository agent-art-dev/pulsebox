import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/logic/logic.dart';
import 'package:pulsebox/ui/pages/menu.dart';
import 'package:pulsebox/ui/tiles/tile_grid.dart';

import '../test_rig.dart';
import 'ui_test_utils.dart';

Finder _key(String k) => find.byKey(ValueKey<String>(k));

const List<Size> _sizes = <Size>[Size(360, 640), Size(390, 844), Size(1440, 900)];

/// One audio recording + one event recording in the library.
Future<void> _fill(TestRig rig) async {
  final r = rig.gb.recordings;
  await r.start();
  await r.stop();
  rig.gb.events.startRecording();
  rig.tick(300);
  rig.gb.events.stopRecording(name: 'PERFORMANCE WITH A RATHER LONG NAME');
  await r.rename(r.entries.whereType<AudioRecordingEntry>().single,
      'A very long recording name that will not fit on a phone screen at all');
}

void main() {
  for (final theme in const <String>['dark', 'light']) {
    for (final size in _sizes) {
      testWidgets('recordings page + tile without overflow at $size ($theme)', (tester) async {
        final rig = TestRig();
        await _fill(rig);
        await pumpApp(tester, size, store: themedStore(theme), rig: rig);
        await scrollToTile(tester, _key('tile-recordings'));
        expect(_key('recordings-open'), findsOneWidget);
        expect(find.textContaining('A very long recording'), findsWidgets);
        final ctx = tester.element(find.byType(TileGrid));
        unawaited(openPage(ctx, PulsePage.recordings));
        await tester.pumpAndSettle();
        expect(_key('rec-entry-0'), findsOneWidget);
        expect(_key('rec-entry-1'), findsOneWidget);
        // Expand both entries (details, waveform, actions).
        for (final i in <int>[0, 1]) {
          final more = find.byKey(ValueKey<String>('rec-more-$i'), skipOffstage: false);
          await tester.ensureVisible(more);
          await tester.pumpAndSettle(); // lay out the scrolled page first
          await tester.tap(more);
          await tester.pumpAndSettle();
        }
        // Both stay expanded; on small screens the first card may have
        // scrolled out of the viewport (still built), hence skipOffstage.
        Finder all(Finder f) => find.descendant(
          of: find.byType(ListView),
          matching: f,
          skipOffstage: false,
        );
        expect(
          all(_key('rec-download-1')).evaluate().isNotEmpty ||
              all(_key('rec-download-0')).evaluate().isNotEmpty,
          isTrue,
        );
        expect(all(find.textContaining('kHz', skipOffstage: false)), findsOneWidget);
        expect(all(find.textContaining('events', skipOffstage: false)), findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await endApp(tester, rig);
      });
    }
  }

  testWidgets('empty states explain what to do', (tester) async {
    final rig = await pumpApp(tester, const Size(390, 844));
    await scrollToTile(tester, _key('recordings-tile-empty'));
    expect(find.textContaining('tap ⏺'), findsOneWidget);
    unawaited(openPage(tester.element(find.byType(TileGrid)), PulsePage.recordings));
    await tester.pumpAndSettle();
    expect(_key('recordings-empty'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await endApp(tester, rig);
  });

  testWidgets('top bar ⏺: strip with pause / resume / stop at 360 px', (tester) async {
    final rig = await pumpApp(tester, const Size(360, 640));
    final r = rig.gb.recordings;
    await tester.tap(_key('btn-rec-audio'));
    await tester.pump();
    await tester.pump();
    expect(r.state.value, AudioRecState.recording);
    expect(_key('rec-audio-strip'), findsOneWidget);
    expect(_key('rec-audio-time'), findsOneWidget);
    await tester.tap(_key('rec-audio-pause'));
    await tester.pump();
    await tester.pump();
    expect(r.state.value, AudioRecState.paused);
    expect(find.textContaining('Paused'), findsOneWidget);
    await tester.tap(_key('rec-audio-pause'));
    await tester.pump();
    expect(r.state.value, AudioRecState.recording);
    await tester.tap(_key('rec-audio-stop'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(r.state.value, AudioRecState.idle);
    expect(r.audio.value.single.frames, 2 * rig.engine.debugCaptureFrames);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('library: delete shows undo, undo restores', (tester) async {
    final rig = TestRig();
    await rig.gb.recordings.start();
    await rig.gb.recordings.stop();
    await pumpApp(tester, const Size(1440, 900), rig: rig);
    unawaited(openPage(tester.element(find.byType(TileGrid)), PulsePage.recordings));
    await tester.pumpAndSettle();
    await tester.tap(_key('rec-more-0'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_key('rec-delete-0'));
    await tester.tap(_key('rec-delete-0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(rig.gb.recordings.audio.value, isEmpty);
    expect(_key('rec-deleted-toast'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump();
    expect(rig.gb.recordings.audio.value, hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await endApp(tester, rig);
  });

  testWidgets('ribbon tile: target part, REC mirror starts playback, status', (tester) async {
    final rig = await pumpApp(tester, const Size(1440, 900));
    rig.session.updateProject(
      (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
    );
    await scrollToTile(tester, _key('ribbon-status'));
    String status() => tester.widget<Text>(_key('ribbon-status')).data!;
    expect(status(), contains('live'));
    await tester.tap(_key('ribbon-rec'));
    await tester.pump();
    expect(rig.gb.transport.isRecording, isTrue);
    expect(rig.gb.transport.isPlaying, isTrue);
    expect(status(), contains('Recording into'));
    rig.gb.transport.stop();
    await tester.pump();
    await endApp(tester, rig);
  });

  testWidgets('pads tile: ● Rec notes starts with count-in, toggles recording', (tester) async {
    final rig = await pumpApp(tester, const Size(1440, 900));
    expect(_key('btn-rec'), findsNothing); // moved out of the top bar
    await scrollToTile(tester, _key('pads-rec'));
    String status() => tester.widget<Text>(_key('pads-rec-status')).data!;
    expect(rig.gb.transport.isPlaying, isFalse);
    expect(status(), contains('Rec notes'));
    await tester.tap(_key('pads-rec'));
    await tester.pump();
    // Default metronome mode Rec 1: one bar count-in first.
    expect(rig.gb.transport.isRecording, isTrue);
    expect(rig.session.countingIn.value, isTrue);
    rig.stepTo(0);
    await tester.pump();
    expect(status(), contains('Count-in 4'));
    rig.completeLoop();
    rig.stepTo(0);
    await tester.pump();
    expect(rig.session.countingIn.value, isFalse);
    expect(rig.gb.transport.isPlaying, isTrue);
    expect(rig.gb.transport.isRecording, isTrue);
    expect(status(), contains('Recording into'));
    // Again: recording off, playback keeps running.
    await tester.tap(_key('pads-rec'));
    await tester.pump();
    expect(rig.gb.transport.isRecording, isFalse);
    expect(rig.gb.transport.isPlaying, isTrue);
    rig.gb.transport.stop();
    await tester.pump();
    await endApp(tester, rig);
  });

  for (final size in const <Size>[Size(360, 640), Size(1440, 900)]) {
    testWidgets('pads tile recording row fits at $size', (tester) async {
      final rig = await pumpApp(tester, size);
      rig.session.updateProject(
        (p) => p.copyWith(settings: p.settings.copyWith(metronomeMode: MetronomeMode.rec0)),
      );
      rig.session.selectPart(2);
      rig.session.updatePart(2, (p) => p.copyWith(name: 'A VERY LONG PART NAME FOR A PHONE'));
      // Keyboard mode: the status names the selected part.
      rig.gb.performance.setPadMode(PadMode.keyboard);
      await scrollToTile(tester, _key('pads-rec'));
      await tester.tap(_key('pads-rec'));
      await tester.pump();
      expect(rig.gb.transport.isRecording, isTrue);
      expect(
        tester.widget<Text>(_key('pads-rec-status')).data,
        contains('Recording into 03 A VERY LONG PART NAME'),
      );
      await scrollToTile(tester, _key('pad-0'));
      expect(tester.takeException(), isNull);
      rig.gb.transport.stop();
      await tester.pump();
      await endApp(tester, rig);
    });
  }

  testWidgets('tile menu has help', (tester) async {
    final rig = await pumpApp(tester, const Size(1440, 900));
    await scrollToTile(tester, _key('tile-menu-ribbon'));
    await tester.tap(_key('tile-menu-ribbon'));
    await tester.pumpAndSettle();
    await tester.tap(_key('tile-help-ribbon'));
    await tester.pumpAndSettle();
    expect(_key('tile-help-dialog-ribbon'), findsOneWidget);
    expect(find.textContaining('Steps of that part'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await endApp(tester, rig);
  });
}
