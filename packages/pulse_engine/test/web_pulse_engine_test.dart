// Runs only in a browser: dart test -p chrome test/web_pulse_engine_test.dart
@TestOn('browser')
library;

import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulse_engine/src/web_pulse_engine.dart';
import 'package:test/test.dart';

void main() {
  test('missing window.pulsebox -> PulseEngineException', () async {
    expect(WebPulseEngine.isBridgeAvailable, isFalse);
    expect(
      WebPulseEngine.new,
      throwsA(
        isA<PulseEngineException>().having(
          (e) => e.detail,
          'detail',
          contains('window.pulsebox'),
        ),
      ),
    );
    await expectLater(
      createAudioEngine(),
      throwsA(isA<PulseEngineException>()),
    );
  });

  test('platform services degrade without the bridge', () async {
    final s = createPlatformServices();
    expect(s.files.hasSystemPicker, isFalse);
    expect(await s.files.pickFile(), isNull);
    expect(s.midi.isSupported, isFalse);
  });
}
