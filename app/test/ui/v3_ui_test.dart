import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/logic/logic.dart';
import 'package:pulsebox/ui/pages/menu.dart';
import 'package:pulsebox/ui/tiles/tile_grid.dart';
import 'package:pulsebox/ui/widgets/select.dart';

import 'ui_test_utils.dart';

const Size _desktop = Size(1440, 900);
const Size _phone = Size(390, 844);

Finder _key(String k) => find.byKey(ValueKey<String>(k));

Finder _inside(String key, Finder f) =>
    find.descendant(of: _key(key), matching: f);

/// Scrolls [f] into view (page lists) and taps it.
Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f.first);
  await tester.pumpAndSettle();
  await tester.tap(f.first);
}

void main() {
  testWidgets('song editor flow: add block, repeats, duplicate, transpose, delete, play',
      (tester) async {
    final rig = await pumpApp(tester, _phone);
    final songs = rig.gb.songs;
    final ctx = tester.element(find.byType(TileGrid));
    unawaited(openPage(ctx, PulsePage.song));
    await tester.pumpAndSettle();
    expect(songs.song.length, 0);

    await _tap(tester, _key('song-add-block'));
    await tester.pumpAndSettle();
    // Block pattern picker: the current pattern (A01) is listed first.
    await tester.tap(_key('block-pattern-0'));
    await tester.pumpAndSettle();
    expect(songs.blocks, hasLength(1));
    expect(songs.blocks.first.pattern, 0);

    await _tap(tester, _key('song-row-plus-0'));
    await tester.pump();
    expect(songs.blocks.first.repeats, 2);
    expect(songs.song.length, 2);

    await _tap(tester, _key('song-row-menu-0'));
    await tester.pumpAndSettle();
    await _tap(tester, _key('song-row-duplicate-0'));
    await tester.pumpAndSettle();
    expect(songs.blocks, hasLength(2));

    // Advanced: per-block transpose.
    await _tap(tester, _key('song-advanced'));
    await tester.pumpAndSettle();
    await _tap(tester, _inside('song-row-transpose-0', find.byTooltip('Next TRANSPOSE')));
    await tester.pump();
    expect(songs.blocks.first.position.noteOffset, 1);
    expect(songs.song.positions[1].noteOffset, 1);

    await _tap(tester, _key('song-row-menu-1'));
    await tester.pumpAndSettle();
    await _tap(tester, _key('song-row-delete-1'));
    await tester.pumpAndSettle();
    expect(songs.blocks, hasLength(1));

    // PLAY / STOP sit in the playlist header, scrolled out of the lazy
    // list by now: find them offstage, then scroll them back into view.
    await _tap(tester, find.byKey(const ValueKey<String>('song-play'), skipOffstage: false));
    await tester.pump();
    expect(songs.playing.value, isTrue);
    await _tap(tester, find.byKey(const ValueKey<String>('song-stop'), skipOffstage: false));
    await tester.pump();
    expect(songs.playing.value, isFalse);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('FX slot: type, on/off and chain from the FX slots tile',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final fx = rig.gb.fx;
    await scrollToTile(tester, _key('tile-fxSlots'));
    await scrollToTile(tester, _key('fx-type-1'));
    final before = fx.slot(1).type;
    await tester.tap(_inside('fx-type-1', find.byTooltip('Next TYPE')));
    await tester.pump();
    expect(fx.slot(1).type, isNot(before));

    final on = fx.slot(2).on;
    await scrollToTile(tester, _key('fx-on-2'));
    await tester.tap(_key('fx-on-2'));
    await tester.pump();
    expect(fx.slot(2).on, !on);

    // Dynamic FX slots: per-slot input routing (1->2->3 = legacy abc).
    await scrollToTile(tester, _key('fx-input-1'));
    await tester.tap(_inside('fx-input-1', find.text('FX 1')));
    await tester.pump();
    await scrollToTile(tester, _key('fx-input-2'));
    await tester.tap(_inside('fx-input-2', find.text('FX 2')));
    await tester.pump();
    expect(fx.chain, FxChain.abc);
    expect(rig.engine.active.fxInputs.take(3), <int>[-1, 0, 1]);

    await scrollToTile(tester, _key('fx-add-slot'));
    await tester.tap(_key('fx-add-slot'));
    await tester.pump();
    expect(fx.slotCount, 4);
    expect(rig.engine.active.fxSlotCount, 4);
    await endApp(tester, rig);
  });

  testWidgets('ribbon gesture produces engine ribbon commands', (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final part = rig.gb.partEditor.partIndex;
    await scrollToTile(tester, _key('tile-ribbon'));
    await scrollToTile(tester, _key('ribbon-strip'));
    final rect = tester.getRect(_key('ribbon-strip'));
    final g = await tester.startGesture(rect.centerLeft + const Offset(10, 0));
    await tester.pump();
    var r = rig.engine.ribbons[part]!;
    expect(r.$1, isTrue, reason: 'touching');
    expect(r.$2, lessThan(0.2));
    await g.moveTo(rect.centerRight - const Offset(10, 0));
    await tester.pump();
    r = rig.engine.ribbons[part]!;
    expect(r.$2, greaterThan(0.8));
    await g.up();
    await tester.pump();
    expect(rig.engine.ribbons[part]!.$1, isFalse);

    // Slider sets the pitch position.
    await scrollToTile(tester, _key('arp-slider'));
    await tester.tap(_key('arp-slider'));
    await tester.pump();
    expect(rig.gb.ribbon.slider, closeTo(0.5, 0.1));
    await endApp(tester, rig);
  });

  testWidgets('BPM change / part mute rebuild only the affected leaves',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await tester.pumpAndSettle();
    expect(_key('tile-parts'), findsOneWidget);
    expect(_key('part-row-0'), findsOneWidget);

    // The first edit of an empty slot legitimately marks it "used" (the
    // pattern list must show that) – do it before measuring.
    rig.gb.transport.setBpm(132);
    await tester.pump();

    RebuildStats.reset();
    rig.gb.transport.setBpm(133);
    await tester.pump();
    expect(find.text('133.0'), findsWidgets);
    expect(RebuildStats.of('bpm'), greaterThanOrEqualTo(1));
    expect(RebuildStats.of('tile-grid'), 0);
    expect(RebuildStats.of('tile-frame'), 0);
    expect(RebuildStats.prefixed('part-row-'), 0);
    expect(RebuildStats.of('parts-list'), 0);
    expect(RebuildStats.of('patterns-list'), 0);
    expect(RebuildStats.prefixed('knob:'), 0);
    expect(RebuildStats.of('osc-section'), 0);

    RebuildStats.reset();
    rig.gb.partEditor.toggleMute(0);
    await tester.pump();
    expect(rig.session.slices.partMuted(0).value, isTrue);
    expect(RebuildStats.of('part-row-0'), greaterThanOrEqualTo(1));
    expect(RebuildStats.prefixed('part-row-'), RebuildStats.of('part-row-0'));
    expect(RebuildStats.of('tile-grid'), 0);
    expect(RebuildStats.of('tile-frame'), 0);
    expect(RebuildStats.of('bpm'), 0);
    expect(RebuildStats.prefixed('knob:'), 0);
    expect(RebuildStats.of('parts-list'), 0);

    // A knob edit rebuilds that knob only.
    RebuildStats.reset();
    rig.gb.partEditor.setParam(PartParam.cutoff, 0.3);
    await tester.pump();
    expect(RebuildStats.of('tile-grid'), 0);
    expect(RebuildStats.of('tile-frame'), 0);
    expect(RebuildStats.of('knob:resonance'), 0);
    expect(RebuildStats.of('osc-section'), 0);
    await endApp(tester, rig);
  });

  testWidgets('idle: no ticker / frame scheduled when stopped and untouched',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await endApp(tester, rig);
  });

  testWidgets('ROM wave browser: search, pick (switches model), audition',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final tables = rig.session.tables;
    if (tables.rom.isEmpty) {
      await endApp(tester, rig);
      return;
    }
    await scrollToTile(tester, _key('tile-sound'));
    await scrollToTile(tester, _key('osc-rom'));
    await tester.tap(_key('osc-rom'));
    await tester.pumpAndSettle();
    expect(_key('rom-search'), findsOneWidget);
    final playable = <String>{
      for (final e in tables.osc) ...tables.oscWaves(e.index),
    };
    final target = tables.rom.lastWhere((e) => playable.contains(e.name));
    await tester.enterText(_key('rom-search'), target.name);
    await tester.pumpAndSettle();
    await tester.tap(_key('rom-wave-${target.index}'));
    await tester.pump();
    expect(rig.gb.partEditor.waveName, target.name);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('oscillator tile shows WAVE and EDIT 2 for a v3 model',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final tables = rig.session.tables;
    int? model;
    for (final e in tables.osc) {
      if (tables.oscWaves(e.index).isNotEmpty && tables.oscEdit(e.index, 2).isUsed) {
        model = e.index;
        break;
      }
    }
    if (model == null) {
      await endApp(tester, rig);
      return;
    }
    rig.gb.partEditor.setOscType(model);
    await tester.pump();
    await scrollToTile(tester, _key('tile-sound'));
    await scrollToTile(tester, _key('osc-wave'));
    expect(_key('osc-wave'), findsOneWidget);
    expect(_key('knob-oscEdit2'), findsOneWidget);
    final w = rig.gb.partEditor.part.oscWave;
    await tester.tap(_inside('osc-wave', find.byTooltip('Next WAVE ${w + 1}/${tables.oscWaves(model).length}')));
    await tester.pump();
    expect(rig.gb.partEditor.part.oscWave, isNot(w));
    await endApp(tester, rig);
  });

  testWidgets('top bar is the transport: pause, tempo lock, pattern sheet',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    final t = rig.gb.transport;
    await tester.tap(_key('btn-bpm-lock'));
    await tester.pump();
    expect(t.tempoLock, isTrue);
    t.play();
    await tester.pump();
    await tester.tap(_key('btn-pause'));
    await tester.pump();
    expect(t.isPaused, isTrue);
    t.stop();
    await tester.pump();

    // Pattern display → pattern selection sheet.
    await tester.tap(_key('pattern-next'));
    await tester.pump();
    expect(rig.gb.patterns.currentIndex, 1);
    await tester.tap(_key('pattern-display'));
    await tester.pumpAndSettle();
    await tester.tap(_key('pattern-sheet-used'));
    await tester.pumpAndSettle();
    await tester.tap(_key('pattern-sheet-0'));
    await tester.pumpAndSettle();
    expect(rig.gb.patterns.currentIndex, 0);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('record sheet: transpose, click / count-in, tempo lock (phone)',
      (tester) async {
    final rig = await pumpApp(tester, _phone);
    final t = rig.gb.transport;
    // Phone: also reachable from the overflow menu.
    await tester.tap(_key('btn-overflow'));
    await tester.pumpAndSettle();
    await tester.tap(_key('menu-record'));
    await tester.pumpAndSettle();
    expect(_key('record-sheet'), findsOneWidget);
    await tester.tap(_inside('transpose', find.byTooltip('Next TRANSPOSE')));
    await tester.pump();
    expect(t.transpose.value, 1);
    await tester.tap(_inside('rec-click', find.text(MetronomeMode.rec1.label)));
    await tester.pump();
    expect(rig.gb.settings.settings.metronomeMode, MetronomeMode.rec1);
    await tester.ensureVisible(_key('btn-tempo-lock'));
    await tester.tap(_key('btn-tempo-lock'));
    await tester.pump();
    expect(t.tempoLock, isTrue);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('sound tile: part chips and OSC · FILTER · MOD · AMP · FX tabs',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    rig.gb.partEditor.addPart(category: OscCategory.synth);
    await tester.pump();
    await scrollToTile(tester, _key('tile-sound'));
    // Centre the chip row so it is not hidden under the pinned top bar.
    await Scrollable.ensureVisible(
      tester.element(_key('part-chip-1')),
      alignment: 0.5,
    );
    await tester.pump();
    await tester.tap(_key('part-chip-0'));
    await tester.pump();
    expect(rig.gb.partEditor.partIndex, 0);
    await tester.longPress(_key('part-chip-1'));
    await tester.pump();
    expect(rig.session.slices.partMuted(1).value, isTrue);

    final tabs = <int, String>{
      0: 'osc-category',
      1: 'filter-lowPass',
      2: 'mod-dest',
      3: 'knob-level',
      4: 'fx-select',
    };
    for (final e in tabs.entries) {
      await tester.tap(_key('sound-tab-${e.key}'));
      await tester.pump();
      expect(_key(e.value), findsOneWidget, reason: 'tab ${e.key}');
    }
    // FX tab: route the part to FX 2.
    await tester.tap(_inside('fx-select', find.text('FX 2')));
    await tester.pump();
    expect(rig.gb.partEditor.part.mfxSend, isTrue);
    expect(rig.gb.partEditor.part.fxSelect, 1);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('touch pad readout shows the targeted FX and its feeding parts',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await scrollToTile(tester, _key('tile-masterFx'));
    final title = tester.widget<Text>(_key('touch-readout-title').first);
    expect(title.data, contains('FX 1'));
    expect(_key('touch-readout-parts'), findsWidgets);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });

  testWidgets('phone steps: one bar of large steps, tap toggles', (tester) async {
    final rig = await pumpApp(tester, _phone);
    await scrollToTile(tester, _key('tile-steps'));
    await scrollToTile(tester, _key('mini-step-0'));
    expect(_key('steps-bar-label'), findsOneWidget);
    expect(tester.getSize(_key('mini-step-0')).height, greaterThanOrEqualTo(36));
    await tester.tap(_key('mini-step-0'));
    await tester.pump();
    expect(rig.gb.sequencer.isOn(0), isTrue);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });
  testWidgets('desktop 1×1 Sound tile: OSC tab fits without scrolling',
      (tester) async {
    final rig = await pumpApp(tester, _desktop);
    await tester.pumpAndSettle();
    final tile = tester.getRect(_key('tile-sound'));
    for (final k in <String>['osc-sample', 'knob-pitch', 'choice-partKind']) {
      final r = tester.getRect(_key(k).first);
      expect(r.bottom, lessThanOrEqualTo(tile.bottom), reason: k);
    }
    final scroll = tester.state<ScrollableState>(find.descendant(
      of: find.byKey(const PageStorageKey<String>('sound-scroll')),
      matching: find.byType(Scrollable),
    ).first);
    expect(scroll.position.maxScrollExtent, 0);
    await endApp(tester, rig);
  });
}
