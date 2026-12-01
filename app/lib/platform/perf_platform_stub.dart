/// Observes main-thread long tasks (> 50 ms). Returns false when the
/// platform cannot observe them.
bool observeLongTasks(void Function(double ms) onTask) => false;

/// Exposes [run] to JavaScript as `globalThis.pulseboxBench.run()` (web
/// only; no-op elsewhere).
void registerBenchmark(Future<String> Function() run) {}

/// High-resolution main-thread clock in ms (web: `performance.now()`).
double nowMs() => DateTime.now().microsecondsSinceEpoch / 1000;
