import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/app.dart';
import 'package:pulsebox/logic/groovebox.dart';
import 'package:pulsebox/logic/session_scope.dart';

import 'test_rig.dart';

void main() {
  testWidgets('SessionScope provides the groovebox; app builds', (tester) async {
    final rig = TestRig();
    addTearDown(rig.dispose);
    Groovebox? found;
    await tester.pumpWidget(
      SessionScope(
        groovebox: rig.gb,
        child: Builder(
          builder: (context) {
            found = SessionScope.of(context);
            return PulseboxApp(groovebox: rig.gb);
          },
        ),
      ),
    );
    expect(identical(found, rig.gb), isTrue);
    expect(find.text('INIT'), findsOneWidget);
  });
}
