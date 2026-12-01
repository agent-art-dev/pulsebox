// Platform selection for createAudioEngine() / audioBackend /
// audioNeedsUserGesture.
//
// ORDER MATTERS: dart2wasm (`flutter build web --wasm`) reports
// `dart.library.ffi` as available, so `dart.library.js_interop` must be tested
// first. The Dart VM (native Flutter, `dart test`) has no dart:js_interop, so
// it falls through to the ffi implementation. Every implementation exposes the
// exact same top-level API as engine_factory_stub.dart.
export 'engine_factory_stub.dart'
    if (dart.library.js_interop) 'engine_factory_web.dart'
    if (dart.library.ffi) 'engine_factory_native.dart';
