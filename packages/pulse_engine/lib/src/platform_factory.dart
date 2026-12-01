// Platform selection for createPlatformServices() (same order rule as
// engine_factory.dart: js_interop before ffi).
export 'platform_factory_stub.dart'
    if (dart.library.js_interop) 'platform_factory_web.dart'
    if (dart.library.ffi) 'platform_factory_native.dart';
