import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ui_test_utils.dart';

Finder _key(String k) => find.byKey(ValueKey<String>(k));

void main() {
  for (final size in const <Size>[Size(1440, 900), Size(390, 844), Size(360, 640)]) {
    testWidgets('BPM slider sets the tempo at $size', (tester) async {
      final rig = await pumpApp(tester, size);
      final t = rig.gb.transport;
      expect(_key('bpm-slider'), findsOneWidget);
      final r = tester.getRect(_key('bpm-slider'));
      // Left edge → minimum, right edge → maximum.
      await tester.tapAt(Offset(r.left + 0.5, r.center.dy));
      await tester.pump();
      expect(t.bpm, closeTo(20, 1.5));
      await tester.dragFrom(Offset(r.left + 1, r.center.dy), Offset(r.width + 40, 0));
      await tester.pump();
      expect(t.bpm, 300);
      // Middle drag lands roughly in the middle of 20..300.
      await tester.dragFrom(Offset(r.left + 2, r.center.dy), Offset(r.width / 2 - 2, 0));
      await tester.pump();
      expect(t.bpm, closeTo(160, 12));
      expect(tester.widget<Text>(_key('bpm-text')).data, t.bpm.toStringAsFixed(1));
      // Still one undo step per gesture.
      t.undo();
      await tester.pump();
      expect(t.bpm, 300);
      expect(tester.takeException(), isNull);
      await endApp(tester, rig);
    });
  }
}
