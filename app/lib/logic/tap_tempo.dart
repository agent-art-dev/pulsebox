/// Tap-tempo estimator.
///
/// Averages the intervals of the last few taps. A pause longer than
/// [resetAfter] starts a new measurement. Pure Dart; timestamps are injected
/// so it is trivially testable.
class TapTempo {
  TapTempo({
    this.maxTaps = 5,
    this.resetAfter = const Duration(seconds: 2),
    this.minBpm = 20,
    this.maxBpm = 300,
  });

  final int maxTaps;
  final Duration resetAfter;
  final double minBpm;
  final double maxBpm;

  final List<Duration> _taps = <Duration>[];

  /// Registers a tap at [timestamp]. Returns the BPM once at least two taps
  /// form a measurement, otherwise null.
  double? tap(Duration timestamp) {
    if (_taps.isNotEmpty) {
      final gap = timestamp - _taps.last;
      if (gap > resetAfter || gap <= Duration.zero) _taps.clear();
    }
    _taps.add(timestamp);
    if (_taps.length > maxTaps) _taps.removeAt(0);
    if (_taps.length < 2) return null;
    final span = _taps.last - _taps.first;
    final avgMicros = span.inMicroseconds / (_taps.length - 1);
    final bpm = 60e6 / avgMicros;
    return bpm.clamp(minBpm, maxBpm).toDouble();
  }

  void reset() => _taps.clear();

  int get tapCount => _taps.length;
}
