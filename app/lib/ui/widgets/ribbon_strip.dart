import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import 'select.dart';

/// Claims every pointer that lands on [child] so an enclosing scroll view
/// does not scroll while playing; [child]'s Listener still sees the events.
class _Claim extends StatelessWidget {
  const _Claim({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    gestures: <Type, GestureRecognizerFactory>{
      EagerGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            EagerGestureRecognizer.new,
            (_) {},
          ),
    },
    child: child,
  );
}

/// Slider value one note up/down from [v] (centre of the next zone).
double _stepped(double v, int count, int delta) {
  if (count <= 0) return v;
  final i = (v * count).floor().clamp(0, count - 1).toInt() + delta;
  return ((i.clamp(0, count - 1).toInt() + 0.5) / count).toDouble();
}

double _norm(double dx, double width) =>
    width <= 0 ? 0.0 : (dx / width).clamp(0.0, 1.0).toDouble();

/// Touch strip of the ribbon arpeggiator: touching auto-plays the selected
/// part; the position sets the gate (synth) or the retrigger resolution
/// (drum). Single pointer; works next to a held pad / the slider
/// (multi-touch). Repaints only itself while touched.
class RibbonStrip extends StatefulWidget {
  const RibbonStrip({super.key});

  @override
  State<RibbonStrip> createState() => _RibbonStripState();
}

class _RibbonStripState extends State<RibbonStrip> {
  int? _pointer;
  RibbonController? _ribbon;

  @override
  void dispose() {
    if (_pointer != null) _ribbon?.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ribbon = _ribbon = gb.ribbon;
    final ui = UiScope.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final width = c.maxWidth;
        return Select<(bool, int)>(
          listenable: ribbon,
          debugLabel: 'ribbon-strip',
          select: () => (ribbon.isDrumPart, ribbon.part),
          builder: (context, s, _) => Semantics(
            label: s.$1
                ? 'Ribbon. Touch to repeat the selected drum part; '
                      'position sets the note resolution.'
                : 'Ribbon. Touch to play the selected part; position sets '
                      'the gate length.',
            child: _Claim(
              child: Listener(
                key: const ValueKey<String>('ribbon-strip'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  if (_pointer != null) return;
                  _pointer = e.pointer;
                  if (gb.needsAudioUnlock) {
                    unawaited(gb.unlockAudio().catchError((Object _) {}));
                  }
                  ribbon.touch(
                    _norm(e.localPosition.dx, width),
                    retrigger: ui.ribbonRetrigger.value,
                  );
                },
                onPointerMove: (e) {
                  if (e.pointer != _pointer) return;
                  ribbon.move(_norm(e.localPosition.dx, width));
                },
                onPointerUp: (e) {
                  if (e.pointer != _pointer) return;
                  _pointer = null;
                  ribbon.release();
                },
                onPointerCancel: (e) {
                  if (e.pointer != _pointer) return;
                  _pointer = null;
                  ribbon.release();
                },
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: Size(width, c.maxHeight),
                    painter: _RibbonPainter(
                      position: ribbon.ribbonPosition,
                      drum: s.$1,
                      color: Pc.part(s.$2),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RibbonPainter extends CustomPainter {
  _RibbonPainter({
    required this.position,
    required this.drum,
    required this.color,
  }) : super(repaint: position);

  final ValueListenable<double?> position;
  final bool drum;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(10));
    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: <Color>[
            Pc.panelRaised,
            color.withValues(alpha: 0.28),
          ],
        ).createShader(rect),
    );
    final line = Paint()
      ..color = Pc.panelEdge
      ..strokeWidth = 1;
    if (drum) {
      const labels = RibbonController.drumResolutions;
      final zone = size.width / labels.length;
      for (var i = 0; i < labels.length; i++) {
        if (i > 0) {
          canvas.drawLine(Offset(i * zone, 0), Offset(i * zone, size.height), line);
        }
        _label(canvas, labels[i], Offset(i * zone + 4, size.height - 16));
      }
    } else {
      _label(canvas, 'SHORT', Offset(6, size.height - 16));
      _label(canvas, 'GATE', Offset(size.width / 2 - 14, size.height - 16));
      _label(canvas, 'LONG', Offset(size.width - 38, size.height - 16));
    }
    _label(canvas, 'RIBBON', const Offset(6, 6), color: Pc.text);
    final p = position.value;
    if (p != null) {
      final x = p * size.width;
      canvas.drawRect(
        Rect.fromLTWH(0, 0, x, size.height),
        Paint()..color = color.withValues(alpha: 0.18),
      );
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = color
          ..strokeWidth = 4,
      );
    }
    canvas.restore();
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = p != null ? color : Pc.panelEdge
        ..strokeWidth = p != null ? 2 : 1,
    );
  }

  @override
  bool shouldRepaint(_RibbonPainter old) =>
      old.drum != drum || old.color != color || old.position != position;
}

/// Stepped pitch slider of the ribbon arpeggiator: the notes of the
/// pattern's arp scale over the arp span around the part's base note.
class ArpSlider extends StatefulWidget {
  const ArpSlider({super.key});

  @override
  State<ArpSlider> createState() => _ArpSliderState();
}

class _ArpSliderState extends State<ArpSlider> {
  int? _pointer;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ribbon = gb.ribbon;
    return LayoutBuilder(
      builder: (context, c) {
        final width = c.maxWidth;
        return Select<(String, double, int)>(
          listenable: ribbon,
          debugLabel: 'arp-slider',
          select: () => (ribbon.sliderNotes.join(','), ribbon.slider, ribbon.part),
          builder: (context, s, _) {
            final notes = ribbon.sliderNotes;
            final note = ribbon.noteAt(s.$2);
            return Semantics(
              slider: true,
              label: 'Arpeggiator pitch',
              value: noteName(note),
              increasedValue: noteName(ribbon.noteAt(_stepped(s.$2, notes.length, 1))),
              decreasedValue: noteName(ribbon.noteAt(_stepped(s.$2, notes.length, -1))),
              onIncrease: () =>
                  ribbon.setSlider(_stepped(s.$2, notes.length, 1)),
              onDecrease: () =>
                  ribbon.setSlider(_stepped(s.$2, notes.length, -1)),
              excludeSemantics: true,
              child: _Claim(
                child: Listener(
                  key: const ValueKey<String>('arp-slider'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) {
                    if (_pointer != null) return;
                    _pointer = e.pointer;
                    ribbon.setSlider(_norm(e.localPosition.dx, width));
                  },
                  onPointerMove: (e) {
                    if (e.pointer != _pointer) return;
                    ribbon.setSlider(_norm(e.localPosition.dx, width));
                  },
                  onPointerUp: (e) {
                    if (e.pointer == _pointer) _pointer = null;
                  },
                  onPointerCancel: (e) {
                    if (e.pointer == _pointer) _pointer = null;
                  },
                  child: RepaintBoundary(
                    child: CustomPaint(
                      size: Size(width, c.maxHeight),
                      painter: _SliderPainter(
                        notes: notes,
                        current: note,
                        value: s.$2,
                        color: Pc.part(s.$3),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _SliderPainter extends CustomPainter {
  const _SliderPainter({
    required this.notes,
    required this.current,
    required this.value,
    required this.color,
  });

  final List<int> notes;
  final int current;
  final double value;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));
    canvas.drawRRect(rrect, Paint()..color = Pc.panelRaised);
    if (notes.isNotEmpty) {
      final zone = size.width / notes.length;
      final line = Paint()
        ..color = Pc.panelEdge
        ..strokeWidth = 1;
      for (var i = 0; i < notes.length; i++) {
        final x = i * zone;
        if (notes[i] == current) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x + 1, 1, zone - 2, size.height - 2),
              const Radius.circular(6),
            ),
            Paint()..color = color.withValues(alpha: 0.45),
          );
        }
        if (i > 0) canvas.drawLine(Offset(x, 6), Offset(x, size.height - 6), line);
        if (zone >= 26 || notes[i] == current || i == 0) {
          _label(
            canvas,
            noteName(notes[i]),
            Offset(x + 3, size.height / 2 - 6),
            color: notes[i] == current ? Pc.text : Pc.textMuted,
          );
        }
      }
    }
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Pc.panelEdge,
    );
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.current != current ||
      old.value != value ||
      old.color != color ||
      !listEquals(old.notes, notes);
}

void _label(
  Canvas canvas,
  String text,
  Offset at, {
  Color? color,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        color: color ?? Pc.textMuted,
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, at);
  tp.dispose();
}
