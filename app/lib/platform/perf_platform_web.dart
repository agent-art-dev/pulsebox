import 'dart:js_interop';

@JS('PerformanceObserver')
external JSFunction? get _performanceObserverCtor;

@JS('PerformanceObserver')
extension type _PerformanceObserver._(JSObject _obj) implements JSObject {
  external factory _PerformanceObserver(JSFunction callback);
  external void observe(_ObserveOptions options);
}

extension type _ObserveOptions._(JSObject _obj) implements JSObject {
  external factory _ObserveOptions({JSArray<JSString> entryTypes});
}

extension type _EntryList._(JSObject _obj) implements JSObject {
  external JSArray<_Entry> getEntries();
}

extension type _Entry._(JSObject _obj) implements JSObject {
  external double get duration;
}

extension type _Bench._(JSObject _obj) implements JSObject {
  external factory _Bench({JSFunction run});
}

@JS('pulseboxBench')
external set _pulseboxBench(_Bench value);

@JS('performance')
external _Performance get _performance;

extension type _Performance._(JSObject _obj) implements JSObject {
  external double now();
}

/// Observes main-thread long tasks (> 50 ms) with a PerformanceObserver.
bool observeLongTasks(void Function(double ms) onTask) {
  if (_performanceObserverCtor == null) return false;
  try {
    final observer = _PerformanceObserver(
      ((_EntryList list, JSAny? _) {
        for (final e in list.getEntries().toDart) {
          onTask(e.duration);
        }
      }).toJS,
    );
    observer.observe(_ObserveOptions(entryTypes: <JSString>['longtask'.toJS].toJS));
    return true;
  } on Object {
    return false; // 'longtask' unsupported (Safari/Firefox)
  }
}

/// `globalThis.pulseboxBench = {run: () => Promise<string>}`.
void registerBenchmark(Future<String> Function() run) {
  _pulseboxBench = _Bench(
    run: (() => run().then((s) => s.toJS).toJS).toJS,
  );
}

/// `performance.now()`.
double nowMs() => _performance.now();
