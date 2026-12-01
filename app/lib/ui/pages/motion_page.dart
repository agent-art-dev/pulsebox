import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/part_strip.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Motion sequences: per-part lanes as mini graphs, clear motion, MFX
/// motion, and an overview of which parts carry motion.
class MotionPage extends StatelessWidget {
  const MotionPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[ed, gb.patterns]),
      builder: (context, _) {
        final part = ed.part;
        final pattern = gb.patterns.pattern;
        final len = pattern.lengthSteps;
        final color = Pc.part(ed.partIndex);
        return PulsePageScaffold(
          title: 'Motion',
          children: <Widget>[
            const PageSection('Overview'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (var i = 0; i < PeConst.numParts; i++)
                  ChoiceChip(
                    avatar: pattern.parts[i].hasMotion
                        ? Icon(Icons.timeline_rounded, size: 16, color: Pc.part(i))
                        : null,
                    label: Text('${i + 1} ${pattern.parts[i].name}'),
                    selected: i == ed.partIndex,
                    onSelected: (_) => ed.selectPart(i),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            const PartStepper(),
            const FieldLabel('MOTION SEQ MODE'),
            ChoiceRow<MotionSeqMode>(
              values: MotionSeqMode.values,
              selected: part.motionSeqMode,
              labelOf: (m) => m.label.toUpperCase(),
              onSelected: ed.setMotionSeqMode,
            ),
            const PageSection('Lanes of this part'),
            if (!part.hasMotion)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No motion recorded. Press REC, then PLAY, and turn a knob: '
                  'the movement is recorded for one pattern cycle.',
                  style: TextStyle(color: Pc.textMuted),
                ),
              ),
            for (final p in PartParam.motionParams)
              if (part.motion[p] != null)
                _LaneRow(
                  key: ValueKey<String>('lane-${p.name}'),
                  label: ParamFormat.partParamName(p, isDrum: ed.isDrum),
                  values: <double?>[
                    for (final v in part.motion[p]!)
                      v == null ? null : (v - p.min) / (p.max - p.min),
                  ],
                  length: len,
                  color: color,
                  playhead: gb.transport.playhead,
                  onClear: () => ed.clearMotion(param: p),
                ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('clear-part-motion'),
                  onPressed: part.hasMotion ? () => ed.clearMotion() : null,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: Text('Clear motion of part ${ed.partIndex + 1}'),
                ),
                OutlinedButton.icon(
                  onPressed: pattern.hasMotion
                      ? () async {
                          final ok = await confirm(
                            context,
                            title: 'Clear all motion?',
                            message: 'Removes the motion of all 16 parts '
                                '(undoable).',
                            destructive: true,
                            action: 'Clear',
                          );
                          if (ok) ed.clearAllMotion();
                        }
                      : null,
                  icon: const Icon(Icons.delete_sweep_rounded),
                  label: const Text('Clear all parts'),
                ),
              ],
            ),
            const PageSection('Master FX motion'),
            if (pattern.mfxMotion.isEmpty)
              Text(
                'No MFX motion. Record it by touching the pad in MASTER FX '
                'mode while recording.',
                style: TextStyle(color: Pc.textMuted),
              )
            else ...<Widget>[
              _LaneRow(
                label: 'MFX X',
                values: pattern.mfxMotion.x,
                length: len,
                color: Pc.accent,
                playhead: gb.transport.playhead,
              ),
              _LaneRow(
                label: 'MFX Y',
                values: pattern.mfxMotion.y,
                length: len,
                color: Pc.accent,
                playhead: gb.transport.playhead,
              ),
              _LaneRow(
                label: 'MFX ON',
                values: <double?>[
                  for (final b in pattern.mfxMotion.on)
                    b == null ? null : (b ? 1.0 : 0.0),
                ],
                length: len,
                color: Pc.accent,
                playhead: gb.transport.playhead,
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const ValueKey<String>('clear-mfx-motion'),
                onPressed: pattern.mfxMotion.isEmpty
                    ? null
                    : gb.performance.clearMfxMotion,
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('Clear MFX motion'),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LaneRow extends StatelessWidget {
  const _LaneRow({
    super.key,
    required this.label,
    required this.values,
    required this.length,
    required this.color,
    required this.playhead,
    this.onClear,
  });

  final String label;
  final List<double?> values;
  final int length;
  final Color color;
  final ValueListenable<int> playhead;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(color: Pc.text, fontSize: 12),
            ),
          ),
          Expanded(
            child: Semantics(
              label: '$label motion lane',
              child: SizedBox(
                height: 44,
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: MiniGraphPainter(
                      values: values,
                      length: length,
                      color: color,
                      playhead: playhead,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (onClear != null)
            IconButton(
              tooltip: 'Clear $label motion',
              onPressed: onClear,
              icon: const Icon(Icons.close_rounded),
            ),
        ],
      ),
    );
  }
}

/// Bar graph of a normalized (0..1, null = no point) lane.
class MiniGraphPainter extends CustomPainter {
  MiniGraphPainter({
    required this.values,
    required this.length,
    required this.color,
    required this.playhead,
  }) : super(repaint: playhead);

  final List<double?> values;
  final int length;
  final Color color;
  final ValueListenable<int> playhead;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4));
    canvas.drawRRect(r, Paint()..color = Pc.lcdBackground);
    final n = length <= 0 ? 1 : length;
    final w = size.width / n;
    final ph = playhead.value;
    final p = Paint()..color = color;
    for (var i = 0; i < n && i < values.length; i++) {
      final v = values[i];
      if (i == ph) {
        canvas.drawRect(
          Rect.fromLTWH(i * w, 0, w, size.height),
          Paint()..color = Pc.lcdDim,
        );
      }
      if (v == null) continue;
      final h = v.clamp(0.0, 1.0) * (size.height - 4) + 2;
      canvas.drawRect(
        Rect.fromLTWH(i * w + 0.5, size.height - h, w - 1, h),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(MiniGraphPainter old) =>
      !identical(old.values, values) ||
      old.length != length ||
      old.color != color ||
      old.playhead != playhead;
}
