import 'package:flutter/widgets.dart';

import 'app.dart';
import 'logic/groovebox.dart';
import 'logic/perf/bench.dart';
import 'logic/session_scope.dart';
import 'platform/perf_platform.dart' as perf_platform;

/// Bootstraps the session (engine via factory with silent fallback, project
/// load + migration, table resolution, samples) and runs the app.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final groovebox = await Groovebox.bootstrap();
  runApp(
    SessionScope(
      groovebox: groovebox,
      child: PulseboxApp(groovebox: groovebox),
    ),
  );
  groovebox.start();
  // Web: `await pulseboxBench.run()` in the DevTools console (ADR-004 R7).
  perf_platform.registerBenchmark(() => PulseboxBench(groovebox).runJson());
}
