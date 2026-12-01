import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';

/// Performance overlay (R7): frame build/raster p50/p95/max, frames/s,
/// rebuilds / notifies / engine commands / bytes per second, gesture state
/// and dropped commands. Hidden by default (Settings → Display, or the top
/// bar menu); while hidden it registers nothing and runs no timer.
///
/// Data: `gb.perf` ([PerfStats], enabled only while the overlay is shown).
class PerfOverlay extends StatelessWidget {
  const PerfOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    final ui = UiScope.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: ui.perfOverlay,
      builder: (context, on, _) =>
          on ? const _PerfPanel() : const SizedBox.shrink(),
    );
  }
}

class _PerfPanel extends StatefulWidget {
  const _PerfPanel();

  @override
  State<_PerfPanel> createState() => _PerfPanelState();
}

/// Enables `gb.perf` while shown and renders its snapshot (≤ 2 updates/s).
class _PerfPanelState extends State<_PerfPanel> {
  PerfStats? _perf;
  bool _wasEnabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_perf != null) return;
    final perf = _perf = SessionScope.of(context).perf;
    _wasEnabled = perf.enabled;
    perf.enabled = true;
  }

  @override
  void dispose() {
    if (!_wasEnabled) _perf?.enabled = false;
    super.dispose();
  }

  static String _d(PerfDist d, [int digits = 1]) =>
      '${d.p50.toStringAsFixed(digits)}/${d.p95.toStringAsFixed(digits)}/'
      '${d.max.toStringAsFixed(digits)}';

  @override
  Widget build(BuildContext context) {
    final perf = _perf!;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomLeft,
        child: ValueListenableBuilder<PerfSnapshot>(
          valueListenable: perf.snapshot,
          builder: (context, s, _) => Container(
            key: const ValueKey<String>('perf-overlay'),
            margin: const EdgeInsets.all(8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Pc.play),
            ),
            child: Text(
              'frames ${s.frames}  build ${_d(s.buildMs)}  raster ${_d(s.rasterMs)}  '
              'tick ${_d(s.tickMs)} ms (p50/p95/max)\n'
              'cmd/f ${_d(s.commandsPerFrame, 0)}  bytes/f ${_d(s.bytesPerFrame, 0)}  '
              'notify/f ${_d(s.notifiesPerFrame, 0)}  rebuild/f ${_d(s.rebuildsPerFrame, 0)}\n'
              'long tasks ${s.longTasks} (${s.longTaskMs.toStringAsFixed(0)} ms)  '
              'saves ${s.saves} last ${s.lastSaveMs.toStringAsFixed(1)} ms '
              'max ${s.maxSaveMs.toStringAsFixed(1)} ms\n'
              'dropped ${s.droppedCommands}  underruns ${s.underruns}  '
              'transport ${s.transport}',
              style: TextStyle(
                color: Pc.play,
                fontSize: 11,
                fontFamily: 'monospace',
                height: 1.3,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
