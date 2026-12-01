// Platform hooks of the performance instrumentation (ADR-004 R7):
// * web: PerformanceObserver('longtask') and `globalThis.pulseboxBench`,
// * elsewhere: no-ops.
export 'perf_platform_stub.dart'
    if (dart.library.js_interop) 'perf_platform_web.dart';
