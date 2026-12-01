import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import 'select.dart';

/// XY touch surface for the current [TouchPadMode] (Master FX X/Y, Touch
/// Scale note/cutoff, Gate Arp rate/gate). Needs a bounded size.
///
/// Draws a grid with scale/axis labels, the finger position with a short
/// trail, and – in MFX mode while untouched – the effective MFX position
/// from motion playback.
class TouchSurface extends StatefulWidget {
  const TouchSurface({super.key, this.forceMode});

  /// Always render / play this mode (switches the performance controller's
  /// touch mode on touch), e.g. the Master FX tile.
  final TouchPadMode? forceMode;

  @override
  State<TouchSurface> createState() => _TouchSurfaceState();
}

class _Trail extends ChangeNotifier {
  final List<Offset> points = <Offset>[];

  void add(Offset p) {
    points.add(p);
    if (points.length > 28) points.removeAt(0);
    notifyListeners();
  }

  void clear() {
    if (points.isEmpty) return;
    points.clear();
    notifyListeners();
  }
}

(String, String) _axes(FxController fx, int slot) {
  final a = fx.paramInfo(slot, 1);
  final b = fx.paramInfo(slot, 2);
  return (
    '${a.isUsed ? a.name.toUpperCase() : 'X'} ►',
    '${b.isUsed ? b.name.toUpperCase() : 'Y'} ▲',
  );
}

final ValueNotifier<Offset?> _noTouch = ValueNotifier<Offset?>(null);

class _TouchSurfaceState extends State<TouchSurface> {
  int? _pointer;
  final _Trail _trail = _Trail();
  PerformanceController? _perf;

  /// Normalized position, y = 1 at the top.
  Offset _normalize(Offset local, Size size) => Offset(
    size.width <= 0 ? 0.0 : (local.dx / size.width).clamp(0.0, 1.0).toDouble(),
    size.height <= 0
        ? 0.0
        : (1 - local.dy / size.height).clamp(0.0, 1.0).toDouble(),
  );

  @override
  void dispose() {
    if (_pointer != null) _perf?.touchUp();
    _trail.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final perf = _perf = gb.performance;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[perf, gb.fx]),
          builder: (context, _) {
            final mode = widget.forceMode ?? perf.touchMode;
            final pattern = gb.patterns.pattern;
            final color = Pc.part(gb.partEditor.partIndex);
            final tables = gb.session.tables;
            final title = switch (mode) {
              TouchPadMode.mfx =>
                'FX ${perf.touchFxSlot + 1} · ${gb.fx.typeName(perf.touchFxSlot)}',
              TouchPadMode.touchScale =>
                'TOUCH SCALE · ${pitchClassNames[pattern.key]} '
                    '${pattern.scale.label}',
              TouchPadMode.gateArp =>
                'GATE ARP · ${tables.nameOf(PeTable.arp, pattern.arpType)}',
            };
            final semantics = switch (mode) {
              TouchPadMode.mfx =>
                'Touch pad, master effect. Horizontal and vertical position '
                    'control the effect.',
              TouchPadMode.touchScale =>
                'Touch pad, touch scale. Horizontal position plays scale '
                    'notes, vertical position controls the cutoff.',
              TouchPadMode.gateArp =>
                'Touch pad, gate arpeggiator. Horizontal position sets the '
                    'rate, vertical position the gate length. Hold pads to '
                    'arpeggiate.',
            };
            final surface = Semantics(
              label: semantics,
              // The eager recognizer claims every pointer that lands on the
              // pad, so an enclosing scroll view does not scroll while the
              // user plays. The Listener below still sees all events.
              child: RawGestureDetector(
                behavior: HitTestBehavior.opaque,
                gestures: <Type, GestureRecognizerFactory>{
                  EagerGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        EagerGestureRecognizer
                      >(EagerGestureRecognizer.new, (_) {}),
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) {
                    if (_pointer != null) return; // single touch
                    _pointer = e.pointer;
                    final force = widget.forceMode;
                    if (force != null && perf.touchMode != force) {
                      perf.setTouchMode(force);
                    }
                    final p = _normalize(e.localPosition, size);
                    _trail
                      ..clear()
                      ..add(p);
                    perf.touchDown(p.dx, p.dy);
                  },
                  onPointerMove: (e) {
                    if (e.pointer != _pointer) return;
                    final p = _normalize(e.localPosition, size);
                    _trail.add(p);
                    perf.touchMove(p.dx, p.dy);
                  },
                  onPointerUp: (e) {
                    if (e.pointer != _pointer) return;
                    _pointer = null;
                    _trail.clear();
                    perf.touchUp();
                  },
                  onPointerCancel: (e) {
                    if (e.pointer != _pointer) return;
                    _pointer = null;
                    _trail.clear();
                    perf.touchUp();
                  },
                  child: RepaintBoundary(
                    child: CustomPaint(
                      size: size,
                      painter: _TouchPadPainter(
                        mode: mode,
                        title: title,
                        position: (widget.forceMode == null ||
                                perf.touchMode == widget.forceMode)
                            ? perf.touchPosition
                            : _noTouch,
                        mfx: gb.session.readouts.mfx,
                        trail: _trail,
                        touchNote: perf.touchNote,
                        notes: mode == TouchPadMode.touchScale
                            ? perf.touchScaleNotes
                            : const <int>[],
                        rootPitchClass: pattern.key,
                        axes: mode == TouchPadMode.mfx
                            ? _axes(gb.fx, perf.touchFxSlot)
                            : null,
                        color: mode == TouchPadMode.mfx
                            ? Pc.accent
                            : (mode == TouchPadMode.gateArp
                                  ? Pc.info
                                  : color),
                      ),
                    ),
                  ),
                ),
              ),
            );
            // MFX mode: inline hint + one-tap fix when nothing feeds the
            // targeted slot (the pad would be inaudible). Always a Stack so
            // the surface keeps its state.
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                surface,
                if (mode == TouchPadMode.mfx)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 22,
                    child: _NoFeedHint(slot: perf.touchFxSlot),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// "No parts are sent to FX n – tap to send all parts" (undoable), shown on
/// the MFX surface while no part feeds the slot the pad controls.
class _NoFeedHint extends StatelessWidget {
  const _NoFeedHint({required this.slot});

  final int slot;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final fx = gb.fx;
    final sl = gb.session.slices;
    return Select<bool>(
      listenable: Listenable.merge(<Listenable>[
        sl.currentPatternIndex,
        for (var p = 0; p < PeConst.numParts; p++) sl.partSound(p),
      ]),
      debugLabel: 'touch-fx-hint',
      select: () => fx.partsOn(slot).isEmpty,
      builder: (context, empty, _) {
        if (!empty) return const SizedBox.shrink();
        final text =
            'No parts are sent to FX ${slot + 1} — tap to send all parts';
        return Semantics(
          button: true,
          label: text,
          excludeSemantics: true,
          child: GestureDetector(
            key: ValueKey<String>('touch-fx-hint-$slot'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              fx.sendAllPartsTo(slot);
              gb.session.message.value =
                  'All parts sent to FX ${slot + 1} (undo to revert)';
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Pc.background.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Pc.accent),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.info_outline_rounded,
                    size: 14,
                    color: Pc.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Pc.text,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TouchPadPainter extends CustomPainter {
  _TouchPadPainter({
    required this.mode,
    required this.title,
    required this.position,
    required this.mfx,
    required this.trail,
    required this.touchNote,
    required this.notes,
    required this.rootPitchClass,
    required this.color,
    this.axes,
  }) : super(
         repaint: Listenable.merge(<Listenable>[
           position,
           mfx,
           trail,
           touchNote,
         ]),
       );

  final TouchPadMode mode;
  final String title;
  final ValueListenable<Offset?> position;
  final ValueListenable<MfxLive> mfx;
  final _Trail trail;
  final ValueListenable<int?> touchNote;
  final List<int> notes;
  final int rootPitchClass;
  final Color color;

  /// MFX mode: (X label, Y label) from the slot's P1/P2 names.
  final (String, String)? axes;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(12));
    canvas.save();
    canvas.clipRRect(rrect);

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            color.withValues(alpha: 0.18),
            Pc.panelRaised,
            Pc.background,
          ],
        ).createShader(rect),
    );

    final linePaint = Paint()
      ..color = Pc.panelEdge
      ..strokeWidth = 1;

    if (mode == TouchPadMode.touchScale && notes.isNotEmpty) {
      final zone = size.width / notes.length;
      final rootPaint = Paint()..color = color.withValues(alpha: 0.16);
      final current = touchNote.value;
      for (var i = 0; i < notes.length; i++) {
        final x = i * zone;
        if (notes[i] == current) {
          canvas.drawRect(
            Rect.fromLTWH(x, 0, zone, size.height),
            Paint()..color = color.withValues(alpha: 0.35),
          );
        } else if (notes[i] % 12 == rootPitchClass) {
          canvas.drawRect(Rect.fromLTWH(x, 0, zone, size.height), rootPaint);
        }
        if (notes[i] % 12 == rootPitchClass || zone >= 28) {
          _label(canvas, noteName(notes[i]), Offset(x + 3, size.height - 16),
              size: zone >= 28 ? 10 : 9);
        }
        if (i > 0) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), linePaint);
        }
      }
      for (var j = 1; j < 4; j++) {
        final y = size.height * j / 4;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), linePaint);
      }
      _label(canvas, 'CUTOFF ▲', Offset(size.width - 70, 24));
    } else {
      for (var j = 1; j < 8; j++) {
        final x = size.width * j / 8;
        final y = size.height * j / 8;
        final p = j % 2 == 0 ? linePaint : (Paint()
          ..color = Pc.panelEdge.withValues(alpha: 0.4)
          ..strokeWidth = 1);
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
        canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
      }
      final (xl, yl) = mode == TouchPadMode.gateArp
          ? ('RATE ►', 'GATE ▲')
          : (axes ?? ('X ►', 'Y ▲'));
      _label(canvas, xl, Offset(math.max(4.0, size.width - 8 - xl.length * 6.5), size.height - 16));
      _label(canvas, yl, Offset(6, 24));
    }
    _label(canvas, title, const Offset(6, 6), color: Pc.text);

    // Trail.
    final pts = trail.points;
    for (var i = 1; i < pts.length; i++) {
      final a = _toCanvas(pts[i - 1], size);
      final b = _toCanvas(pts[i], size);
      canvas.drawLine(
        a,
        b,
        Paint()
          ..color = color.withValues(alpha: 0.6 * i / pts.length)
          ..strokeWidth = 2 + 6 * i / pts.length
          ..strokeCap = StrokeCap.round,
      );
    }

    var p = position.value;
    var ghost = false;
    if (p == null && mode == TouchPadMode.mfx) {
      final m = mfx.value;
      if (m.on) {
        p = Offset(m.x, m.y);
        ghost = true;
      }
    }
    if (p != null) {
      final c = _toCanvas(p, size);
      final hair = Paint()
        ..color = color.withValues(alpha: ghost ? 0.3 : 0.6)
        ..strokeWidth = 1.5;
      canvas.drawLine(Offset(c.dx, 0), Offset(c.dx, size.height), hair);
      canvas.drawLine(Offset(0, c.dy), Offset(size.width, c.dy), hair);
      canvas.drawCircle(
        c,
        26,
        Paint()..color = color.withValues(alpha: ghost ? 0.12 : 0.25),
      );
      canvas.drawCircle(
        c,
        12,
        ghost
            ? (Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2
                ..color = color)
            : (Paint()..color = color),
      );
    }

    canvas.restore();
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Pc.panelEdge
        ..strokeWidth = 1,
    );
  }

  static Offset _toCanvas(Offset n, Size size) =>
      Offset(n.dx * size.width, (1 - n.dy) * size.height);

  void _label(
    Canvas canvas,
    String text,
    Offset at, {
    Color? color,
    double size = 10,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color ?? Pc.textMuted,
          fontSize: size,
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

  @override
  bool shouldRepaint(_TouchPadPainter old) =>
      old.mode != mode ||
      old.title != title ||
      old.rootPitchClass != rootPitchClass ||
      old.color != color ||
      old.axes != axes ||
      !listEquals(old.notes, notes);
}
