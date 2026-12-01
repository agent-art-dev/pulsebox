/// Native-only API of the Pulsebox engine (`dart:ffi`): [PulseEngine] with
/// synchronous offline rendering. Do not import from code that must compile
/// for the web; use `package:pulse_engine/pulse_engine.dart` and
/// `createAudioEngine()` there.
library;

export 'pulse_engine.dart';
export 'src/pulse_engine.dart';
