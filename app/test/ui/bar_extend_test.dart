import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ui_test_utils.dart';

Finder _key(String k) => find.byKey(ValueKey<String>(k));

void main() {
  testWidgets('tapping a dimmed bar extends the pattern (repeat)', (tester) async {
    final rig = await pumpApp(tester, const Size(1440, 900));
    final seq = rig.gb.sequencer;
    rig.session.selectPart(0);
    seq.toggleStep(0);
    await tester.pump();
    expect(seq.lengthBars, 1);
    await tester.tap(_key('step-btn-2').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_key('extend-dialog'), findsOneWidget);
    await tester.tap(_key('extend-repeat'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(seq.lengthBars, 3);
    expect(seq.selectedBar, 2);
    expect(rig.session.pattern.parts[0].steps[32].on, isTrue);
    // a lit bar now just selects
    await tester.tap(_key('step-btn-1').first);
    await tester.pump();
    expect(seq.selectedBar, 1);
    expect(_key('extend-dialog'), findsNothing);
    // long-press on bar 1 offers to shorten
    await tester.longPress(_key('step-btn-0').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Shorten'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(seq.lengthBars, 1);
    expect(tester.takeException(), isNull);
    await endApp(tester, rig);
  });
}
