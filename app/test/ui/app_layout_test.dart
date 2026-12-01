import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Theme;
import 'package:pulsebox/theme/palette.dart';
import 'package:pulsebox/ui/prefs/ui_prefs_store.dart';
import 'package:pulsebox/ui/tiles/tile_grid.dart';
import 'package:pulsebox/ui/tiles/tile_layout.dart';
import 'package:pulsebox/ui/widgets/select.dart';

import 'ui_test_utils.dart';

Finder _key(String k) => find.byKey(ValueKey<String>(k));

const List<Size> _sizes = <Size>[
  Size(360, 640),
  Size(390, 844),
  Size(844, 390),
  Size(1024, 768),
  Size(1440, 900),
];

void main() {
  test('tile geometry: phone list, then 2/3/4 columns', () {
    expect(tileGeometry(360).columns, 1);
    expect(tileGeometry(599).columns, 1);
    expect(tileGeometry(844).columns, 2);
    expect(tileGeometry(1024).columns, 3);
    expect(tileGeometry(1440).columns, 3);
    expect(tileGeometry(1700).columns, 4);
    expect(tileGeometry(1700).aspect, closeTo(6 / 5, 1e-9));
  });

  test('packTiles: 2×1 tiles, dense fill, symmetric rows', () {
    int span(TileId t) => t.defaultSpan;
    final tiles = <TileId>[TileId.pads, TileId.sound, TileId.steps, TileId.parts];
    final two = packTiles(tiles, 2, span);
    expect(two.map((r) => r.map((p) => p.id).toList()).toList(), <List<TileId>>[
      <TileId>[TileId.pads],
      <TileId>[TileId.sound, TileId.parts],
      <TileId>[TileId.steps],
    ]);
    final three = packTiles(tiles, 3, span);
    expect(three.map((r) => r.map((p) => p.id).toList()).toList(), <List<TileId>>[
      <TileId>[TileId.pads, TileId.sound],
      <TileId>[TileId.steps, TileId.parts],
    ]);
    // One column: everything 1 wide.
    expect(packTiles(tiles, 1, span).every((r) => r.single.span == 1), isTrue);
  });

  test('layout migration: v1 ids (transport, osc…ifx) load fine', () async {
    final store = MemoryUiPrefsStore(<String, Object?>{
      'order': <String>['transport', 'osc', 'masterFx', 'filter', 'pads', 'amp'],
      'hidden': <String>['transport', 'mod'],
    });
    final c = TileLayoutController(store);
    await c.load();
    expect(c.visible.take(3).toList(), <TileId>[TileId.sound, TileId.masterFx, TileId.pads]);
    expect(c.visible, contains(TileId.steps)); // new tiles appended
    expect(c.isHidden(TileId.sound), isFalse);
    expect(c.visible.toSet().length, c.visible.length);
    c.dispose();

    final all = TileLayoutController(MemoryUiPrefsStore(<String, Object?>{
      'hidden': <String>['osc', 'filter', 'mod', 'amp', 'ifx', 'transport'],
    }));
    await all.load();
    expect(all.isHidden(TileId.sound), isTrue);
    all.dispose();
  });

  test('tile size and collapse persist', () async {
    final store = MemoryUiPrefsStore();
    final c = TileLayoutController(store);
    await c.load();
    expect(c.span(TileId.pads), 2);
    expect(c.span(TileId.sound), 1);
    c.toggleSpan(TileId.sound);
    c.setSpan(TileId.pads, 1);
    c.setCollapsed(TileId.song, true);
    expect((store.data!['spans']! as Map<Object?, Object?>)['sound'], 2);
    c.dispose();
    final c2 = TileLayoutController(store);
    await c2.load();
    expect(c2.span(TileId.sound), 2);
    expect(c2.span(TileId.pads), 1);
    expect(c2.isCollapsed(TileId.song), isTrue);
    c2.reset();
    expect(c2.span(TileId.sound), 1);
    c2.dispose();
  });

  for (final theme in const <String>['dark', 'light']) {
    for (final size in _sizes) {
      testWidgets('every tile renders without overflow at $size ($theme)',
          (tester) async {
        final rig = await pumpApp(tester, size, store: themedStore(theme));
        await tester.pump();
        expect(Pc.current.isDark, theme == 'dark');
        expect(_key('btn-play'), findsWidgets);
        expect(_key('pattern-display'), findsOneWidget);
        for (final t in TileId.values) {
          final f = _key('tile-${t.name}');
          await scrollToTile(tester, f);
          expect(f, findsOneWidget, reason: 'tile ${t.name}');
        }
        expect(tester.takeException(), isNull);
        await endApp(tester, rig);
      });
    }
  }

  testWidgets('wide tiles are twice as wide; size change persists', (tester) async {
    final store = MemoryUiPrefsStore();
    final rig = await pumpApp(tester, const Size(1440, 900), store: store);
    await tester.pumpAndSettle();
    final pads = tester.getSize(_key('tile-pads')).width;
    final sound = tester.getSize(_key('tile-sound')).width;
    expect(pads, closeTo(sound * 2 + 8, 1));
    expect(tester.getSize(_key('tile-pads')).height, tester.getSize(_key('tile-sound')).height);

    await tester.tap(_key('tile-menu-sound'));
    await tester.pumpAndSettle();
    await tester.tap(_key('tile-span-sound'));
    await tester.pumpAndSettle();
    expect((store.data!['spans']! as Map<Object?, Object?>)['sound'], 2);
    expect(tester.getSize(_key('tile-sound')).width, closeTo(pads, 1));
    await endApp(tester, rig);

    final rig2 = await pumpApp(tester, const Size(1440, 900), store: store);
    await tester.pumpAndSettle();
    expect(tester.getSize(_key('tile-sound')).width, closeTo(pads, 1));
    await endApp(tester, rig2);
  });

  testWidgets('theme switch: light / dark, accent, persisted, one rebuild',
      (tester) async {
    final store = MemoryUiPrefsStore();
    final rig = await pumpApp(tester, const Size(1440, 900), store: store);
    await tester.pumpAndSettle();
    BuildContext ctx() => tester.element(find.byType(TileGrid));
    expect(Theme.of(ctx()).brightness, Brightness.dark);

    await tester.tap(_key('btn-overflow'));
    await tester.pumpAndSettle();
    await tester.tap(_key('menu-appearance'));
    await tester.pumpAndSettle();
    final frames = find.byType(TileFrame, skipOffstage: false).evaluate().length;
    RebuildStats.reset();
    await tester.tap(_key('theme-light'));
    await tester.pumpAndSettle();
    expect(Theme.of(ctx()).brightness, Brightness.light);
    expect(Pc.current.isDark, isFalse);
    expect(RebuildStats.of('tile-frame'), lessThanOrEqualTo(frames));
    expect(RebuildStats.of('tile-grid'), lessThanOrEqualTo(1));

    await tester.tap(_key('accent-4'));
    await tester.pumpAndSettle();
    final extras = store.data!['extras']! as Map<Object?, Object?>;
    expect(extras['themeMode'], 'light');
    expect(extras['accent'], 4);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);

    final rig2 = await pumpApp(tester, const Size(1440, 900), store: store);
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.byType(TileGrid))).brightness, Brightness.light);
    expect(Pc.current.seed, kAccentPresets[4].seed);
    await endApp(tester, rig2);
  });

  testWidgets('phone: tiles collapse from the header (persisted)', (tester) async {
    final store = MemoryUiPrefsStore();
    final rig = await pumpApp(tester, const Size(390, 844), store: store);
    await tester.pumpAndSettle();
    // Pads are no longer the first tile (default order: Master FX first).
    await scrollToTile(tester, _key('pad-0'));
    expect(_key('pad-0'), findsOneWidget);
    await scrollToTile(tester, _key('tile-collapse-pads'));
    await tester.tap(_key('tile-collapse-pads'));
    await tester.pumpAndSettle();
    expect(_key('pad-0'), findsNothing);
    expect(store.data!['collapsed'], <Object?>['pads']);
    await scrollToTile(tester, _key('tile-collapse-pads'));
    await tester.tap(_key('tile-collapse-pads'));
    await tester.pumpAndSettle();
    await scrollToTile(tester, _key('pad-0'));
    expect(_key('pad-0'), findsOneWidget);
    // Large pads on phones.
    expect(tester.getSize(_key('pad-0')).height, greaterThanOrEqualTo(56));
    await endApp(tester, rig);
  });
}
