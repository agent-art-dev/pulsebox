/// Cheap global counters for the performance overlay / benchmark (R7).
///
/// Plain integer increments (no allocation); [PerfStats] samples and resets
/// the per-frame values once per frame.
abstract final class PerfCounters {
  /// Slice / controller notifications since the last frame sample.
  static int notifies = 0;

  /// Widget rebuilds reported via `PerfStats.countRebuild` since the last
  /// frame sample.
  static int rebuilds = 0;

  /// Engine commands sent since the last frame sample.
  static int commands = 0;

  /// Bytes handed to the engine transport since the last frame sample.
  static int bytes = 0;

  /// Totals since start (never reset by frame sampling).
  static int totalNotifies = 0;
  static int totalRebuilds = 0;
  static int totalCommands = 0;
  static int totalBytes = 0;

  static void notify() {
    notifies++;
    totalNotifies++;
  }

  static void rebuild() {
    rebuilds++;
    totalRebuilds++;
  }

  static void command([int bytes = 0]) {
    commands++;
    totalCommands++;
    if (bytes != 0) {
      PerfCounters.bytes += bytes;
      totalBytes += bytes;
    }
  }

  static void addBytes(int n) {
    bytes += n;
    totalBytes += n;
  }

  /// Returns (notifies, rebuilds, commands, bytes) since the last call and
  /// resets the per-frame counters.
  static (int, int, int, int) takeFrame() {
    final r = (notifies, rebuilds, commands, bytes);
    notifies = 0;
    rebuilds = 0;
    commands = 0;
    bytes = 0;
    return r;
  }
}
