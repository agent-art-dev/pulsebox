import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/touch_pad.dart';

/// Touch-pad mode buttons (GATE ARP / TOUCH SCALE / MASTER FX), MFX HOLD,
/// the type selector of the current mode and the XY surface.
class TouchSection extends StatelessWidget {
  const TouchSection({super.key, this.surfaceHeight, this.compact = false});

  /// Only the mode buttons + surface (tiles); type selection lives in the
  /// Master FX tile / pattern settings.
  final bool compact;

  /// Fixed height of the XY surface; null = expand (needs bounded height).
  final double? surfaceHeight;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final perf = gb.performance;
    final pc = gb.patterns;
    final controls = ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[perf, pc]),
      builder: (context, _) {
        final mode = perf.touchMode;
        final tables = gb.session.tables;
        final pattern = pc.pattern;
        final Widget selector = switch (mode) {
          TouchPadMode.mfx => _TypeStepper(
            label: 'MFX TYPE',
            table: PeTable.mfx,
            current: pattern.mfxType,
            onSet: pc.setMfxType,
          ),
          TouchPadMode.gateArp => _TypeStepper(
            label: 'ARP TYPE',
            table: PeTable.arp,
            current: pattern.arpType,
            onSet: pc.setArpType,
          ),
          TouchPadMode.touchScale => ValueStepper(
            label: 'TOUCH SCALE RANGE',
            value: '${gb.settings.settings.touchScaleRange} OCT · '
                '${pitchClassNames[pattern.key]} ${pattern.scale.label}',
            height: 48,
            onPrevious: () => gb.settings.setTouchScaleRange(
              (gb.settings.settings.touchScaleRange - 1).clamp(1, 4).toInt(),
            ),
            onNext: () => gb.settings.setTouchScaleRange(
              (gb.settings.settings.touchScaleRange + 1).clamp(1, 4).toInt(),
            ),
          ),
        };
        if (tables.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                for (final m in const <TouchPadMode>[
                  TouchPadMode.gateArp,
                  TouchPadMode.touchScale,
                  TouchPadMode.mfx,
                ]) ...<Widget>[
                  if (m != TouchPadMode.gateArp) const SizedBox(width: 4),
                  Expanded(
                    child: LampButton(
                      key: ValueKey<String>('touch-${m.name}'),
                      label: m.label,
                      lit: perf.touchMode == m,
                      onPressed: () => perf.setTouchMode(m),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                Expanded(
                  child: LampButton(
                    key: const ValueKey<String>('mfx-hold'),
                    label: 'MFX HOLD',
                    lit: pattern.mfxHold,
                    color: Pc.info,
                    onPressed: () => pc.setMfxHold(!pattern.mfxHold),
                  ),
                ),
              ],
            ),
            if (!compact) ...<Widget>[const SizedBox(height: 6), selector],
          ],
        );
      },
    );
    final surface = surfaceHeight == null
        ? const Expanded(child: TouchSurface())
        : SizedBox(height: surfaceHeight, child: const TouchSurface());
    return Column(
      mainAxisSize: surfaceHeight == null ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        controls,
        const SizedBox(height: 8),
        surface,
        if (!compact) const SizedBox(height: 6),
        if (!compact) ListenableBuilder(
          listenable: gb.motion.recordingMfx,
          builder: (context, _) => Row(
            children: <Widget>[
              if (gb.motion.recordingMfx.value) ...<Widget>[
                Icon(
                  Icons.fiber_manual_record,
                  size: 12,
                  color: Pc.record,
                ),
                const SizedBox(width: 4),
                Text(
                  'Recording MFX motion',
                  style: TextStyle(color: Pc.record, fontSize: 11),
                ),
              ],
              const Spacer(),
              TextButton(
                onPressed: perf.clearMfxMotion,
                child: const Text('CLEAR MFX MOTION'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TypeStepper extends StatelessWidget {
  const _TypeStepper({
    required this.label,
    required this.table,
    required this.current,
    required this.onSet,
  });

  final String label;
  final PeTable table;
  final int current;
  final ValueChanged<int> onSet;

  @override
  Widget build(BuildContext context) {
    final tables = SessionScope.of(context).session.tables;
    final n = tables.count(table);
    void set(int i) {
      if (n > 0) onSet((i % n + n) % n);
    }

    return ValueStepper(
      label: label,
      value: tables.nameOf(table, current),
      height: 48,
      onPrevious: n == 0 ? null : () => set(current - 1),
      onNext: n == 0 ? null : () => set(current + 1),
      onTap: n == 0
          ? null
          : () async {
              final p = await showTablePicker(
                context,
                title: label,
                entries: tables[table],
                current: current,
              );
              if (p != null) set(p);
            },
    );
  }
}
