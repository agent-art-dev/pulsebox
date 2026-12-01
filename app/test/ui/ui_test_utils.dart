import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/app.dart';
import 'package:pulsebox/ui/prefs/ui_prefs_store.dart';

import '../test_rig.dart';

/// Pumps the app at [size] (logical px) over a fresh [TestRig].
Future<TestRig> pumpApp(
  WidgetTester tester,
  Size size, {
  UiPrefsStore? store,
  TestRig? rig,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final r = rig ?? TestRig();
  await tester.pumpWidget(
    PulseboxApp(groovebox: r.gb, layoutStore: store ?? MemoryUiPrefsStore()),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return r;
}

/// Lets transient timers (snackbars, LCD "last touched") run out, unmounts
/// the app and disposes the rig.
Future<void> endApp(WidgetTester tester, TestRig rig) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
  rig.dispose();
}

/// The main tile grid scroll view.
final Finder tileGrid = find.byKey(const PageStorageKey<String>('tile-grid'));

/// Scrolls the tile grid (by moving its scroll position, so no drag can be
/// captured by a knob, pad or touch surface inside a tile) until [finder]
/// is built, then makes it visible (also inside a tile's own scroll view).
Future<void> scrollToTile(WidgetTester tester, Finder finder) async {
  final scrollable = find
      .descendant(of: tileGrid, matching: find.byType(Scrollable))
      .first;
  final position = tester.state<ScrollableState>(scrollable).position;
  position.jumpTo(0);
  await tester.pump();
  while (finder.evaluate().isEmpty &&
      position.pixels < position.maxScrollExtent) {
    position.jumpTo(
      (position.pixels + 150).clamp(0.0, position.maxScrollExtent).toDouble(),
    );
    await tester.pump();
  }
  expect(finder, findsWidgets, reason: 'not found in the tile grid: $finder');
  await tester.ensureVisible(finder.first);
  await tester.pump();
}

/// Prefs store pre-set to [themeMode] (`dark` / `light` / `system`).
MemoryUiPrefsStore themedStore(String themeMode) => MemoryUiPrefsStore(
  <String, Object?>{
    'extras': <String, Object?>{'themeMode': themeMode},
  },
);
