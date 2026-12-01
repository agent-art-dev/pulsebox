import 'dart:typed_data';

import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulse_engine/src/engine_factory_stub.dart' as stub;
import 'package:pulse_engine/src/platform_factory_stub.dart' as pstub;
import 'package:test/test.dart';

void main() {
  group('createAudioEngine platform selection', () {
    test(
      'the Dart VM selects the native (ffi) backend',
      () {
        expect(audioBackend, AudioBackend.native);
        expect(audioNeedsUserGesture, isFalse);
      },
      testOn: 'vm',
    );

    test(
      'browsers select the web (js_interop) backend',
      () {
        expect(audioBackend, AudioBackend.web);
        expect(audioNeedsUserGesture, isTrue);
      },
      testOn: 'browser',
    );

    test('stub reports no backend and refuses to create an engine', () async {
      expect(stub.audioBackend, AudioBackend.none);
      expect(stub.audioNeedsUserGesture, isFalse);
      await expectLater(stub.createAudioEngine(), throwsUnsupportedError);
    });
  });

  test('FakeAudioEngine needs no user gesture', () {
    final AudioEngine engine = FakeAudioEngine(simulateClock: false);
    expect(engine, isNot(isA<AudioUnlockable>()));
    engine.dispose();
  });

  test('stub platform services: memory files, no MIDI', () async {
    final s = pstub.createPlatformServices();
    expect(s.midi.isSupported, isFalse);
    expect(await s.midi.requestAccess(), isFalse);
  });

  test(
    'native platform services store files in the given folder',
    () async {
      // One folder for the whole test: _tmp() makes a new name per call.
      final dir = _tmp();
      final s = createPlatformServices(documentsDirectory: () async => dir);
      expect(s.files.hasSystemPicker, isFalse);
      expect(s.midi.isSupported, isFalse);
      final path = await s.files.saveFile(
        'a/b.pulse',
        Uint8List.fromList([1, 2, 3]),
      );
      expect(path, endsWith('a_b.pulse'));
      expect(await s.files.listFiles(extensions: ['pulse']), ['a_b.pulse']);
      final f = await s.files.readFile('a_b.pulse');
      expect(f!.bytes, [1, 2, 3]);
      await s.files.deleteFile('a_b.pulse');
      expect(await s.files.listFiles(), isEmpty);
    },
    testOn: 'vm',
  );
}

String _tmp() {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  return '${_systemTemp()}/pulse_engine_test_$stamp';
}

// /tmp exists on macOS and Linux (the VM test hosts); avoids dart:io so the
// file still compiles for `dart test -p chrome`.
String _systemTemp() => '/tmp';
