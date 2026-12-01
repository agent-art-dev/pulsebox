import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/perf/perf_counters.dart';

/// Debug-only build counters (rebuild-count tests, perf overlay).
///
/// Widgets call [hit] with a stable label in `build`; in release builds the
/// call is compiled out (the body runs inside an `assert`).
abstract final class RebuildStats {
  static final Map<String, int> counts = <String, int>{};

  /// Counts one build of [label] (debug / profile-with-asserts only).
  static void hit(String label) {
    PerfCounters.rebuild();
    assert(() {
      counts[label] = (counts[label] ?? 0) + 1;
      return true;
    }());
  }

  static int of(String label) => counts[label] ?? 0;

  /// Sum of all counters whose label starts with [prefix].
  static int prefixed(String prefix) {
    var n = 0;
    for (final e in counts.entries) {
      if (e.key.startsWith(prefix)) n += e.value;
    }
    return n;
  }

  static void reset() => counts.clear();
}

/// Rebuilds [builder] only when the value returned by [select] changes
/// (`==`, or [equals]) after [listenable] notified – a leaf-level selector
/// for broadly notifying listenables.
///
/// [select] is re-evaluated on every notification (keep it cheap: read a
/// few fields, build a record). With [throttle] the rebuilds are limited
/// to one per interval (a trailing rebuild delivers the last value); no
/// timer runs while nothing changes, so an idle UI schedules no frames.
class Select<S> extends StatefulWidget {
  const Select({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
    this.equals,
    this.throttle,
    this.debugLabel,
    this.child,
  });

  final Listenable listenable;
  final S Function() select;
  final Widget Function(BuildContext context, S value, Widget? child) builder;
  final bool Function(S a, S b)? equals;
  final Duration? throttle;

  /// Label for [RebuildStats] (counted per build of this leaf).
  final String? debugLabel;
  final Widget? child;

  @override
  State<Select<S>> createState() => _SelectState<S>();
}

class _SelectState<S> extends State<Select<S>> {
  late S _value = widget.select();
  Timer? _trailing;
  int _lastBuildUs = 0;
  static final Stopwatch _clock = Stopwatch()..start();

  bool _same(S a, S b) => widget.equals?.call(a, b) ?? a == b;

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_changed);
  }

  @override
  void didUpdateWidget(Select<S> old) {
    super.didUpdateWidget(old);
    if (!identical(old.listenable, widget.listenable)) {
      old.listenable.removeListener(_changed);
      widget.listenable.addListener(_changed);
    }
    _value = widget.select();
  }

  void _changed() {
    if (!mounted) return;
    final v = widget.select();
    if (_same(v, _value)) return;
    final t = widget.throttle;
    if (t != null) {
      final waited = _clock.elapsedMicroseconds - _lastBuildUs;
      if (waited < t.inMicroseconds) {
        _trailing ??= Timer(
          Duration(microseconds: t.inMicroseconds - waited),
          () {
            _trailing = null;
            if (!mounted) return;
            final now = widget.select();
            if (!_same(now, _value)) setState(() => _value = now);
          },
        );
        return;
      }
    }
    setState(() => _value = v);
  }

  @override
  void dispose() {
    _trailing?.cancel();
    widget.listenable.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _lastBuildUs = _clock.elapsedMicroseconds;
    final label = widget.debugLabel;
    if (label != null) {
      RebuildStats.hit(label);
    } else {
      PerfCounters.rebuild();
    }
    return widget.builder(context, _value, widget.child);
  }
}

/// [Select] over a [ValueListenable] mapping its value.
class SelectValue<T, S> extends StatelessWidget {
  const SelectValue({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
    this.throttle,
    this.debugLabel,
  });

  final ValueListenable<T> listenable;
  final S Function(T value) select;
  final Widget Function(BuildContext context, S value) builder;
  final Duration? throttle;
  final String? debugLabel;

  @override
  Widget build(BuildContext context) => Select<S>(
    listenable: listenable,
    select: () => select(listenable.value),
    throttle: throttle,
    debugLabel: debugLabel,
    builder: (context, v, _) => builder(context, v),
  );
}

/// List equality for [Select.equals].
bool listEq<T>(List<T> a, List<T> b) => listEquals(a, b);
