import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/pulse_theme.dart';

/// Custom-painted rotary knob.
///
/// * Vertical drag changes the value (up = more); full range = 200 px.
/// * Fine mode (full range = 1000 px): hold Shift while dragging / scrolling,
///   or long-press and then drag.
/// * Mouse wheel / trackpad scroll adjusts the value.
/// * Double-tap resets to [defaultValue].
/// * Accessible: exposed as a slider with increase / decrease actions.
/// * [displayValue] (e.g. a motion-sequence value) is drawn instead of
///   [value] when non-null; the value text is then highlighted.
/// * Gestures: [onChangeStart] → [onChanged]… → [onChangeEnd] (drag, fine
///   drag); wheel steps / double-tap / accessibility actions are wrapped
///   in a start/end pair as well. While dragging the knob draws its own
///   local value, so the owner may commit to the model at a lower rate.
class Knob extends StatefulWidget {
  const Knob({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.defaultValue,
    this.format,
    this.color,
    this.size = 56,
    this.width = 76,
    this.bipolar = false,
    this.displayValue,
    this.recording = false,
    this.enabled = true,
    this.onChangeStart,
    this.onChangeEnd,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final double? defaultValue;
  final ValueChanged<double> onChanged;
  final String Function(double value)? format;

  /// Value arc colour (default: theme accent).
  final Color? color;

  /// Diameter of the knob.
  final double size;

  /// Total width including label.
  final double width;

  /// Draws the value arc from the 12 o'clock center (pan, EG int, pitch).
  final bool bipolar;

  /// Value to draw instead of [value] (motion playback).
  final double? displayValue;

  /// Shows a red REC dot (motion lane recording).
  final bool recording;
  final bool enabled;

  /// A continuous gesture begins (value before the change).
  final ValueChanged<double>? onChangeStart;

  /// A continuous gesture ended (final value).
  final ValueChanged<double>? onChangeEnd;

  @override
  State<Knob> createState() => _KnobState();
}

class _KnobState extends State<Knob> {
  static const double _coarsePixels = 200;
  static const double _finePixels = 1000;

  double _dragValue = 0;
  double _longPressStartValue = 0;
  bool _fine = false;

  /// Local value while a gesture runs (drawn instead of [Knob.value]).
  double? _local;
  bool get _active => _local != null;

  double get _range => widget.max - widget.min;

  double _clamp(double v) => v.clamp(widget.min, widget.max).toDouble();

  double get _current => _local ?? widget.value;

  void _begin() {
    if (!widget.enabled || _active) return;
    _local = widget.value;
    widget.onChangeStart?.call(widget.value);
  }

  void _end() {
    final v = _local;
    if (v == null) return;
    _local = null;
    widget.onChangeEnd?.call(v);
    if (mounted) setState(() {});
  }

  void _emit(double v) {
    if (!widget.enabled) return;
    final c = _clamp(v);
    if (c == _current) return;
    if (_active) setState(() => _local = c);
    widget.onChanged(c);
  }

  /// A discrete change (wheel step, reset, a11y): one short gesture.
  void _discrete(double v) {
    if (!widget.enabled) return;
    final was = _active;
    if (!was) _begin();
    _emit(v);
    if (!was) _end();
  }

  @override
  void dispose() {
    final v = _local;
    _local = null;
    final end = widget.onChangeEnd;
    // Defer: the owner may notify listeners, not allowed while unmounting.
    if (v != null && end != null) scheduleMicrotask(() => end(v));
    super.dispose();
  }

  String _formatted(double v) =>
      widget.format?.call(v) ?? v.toStringAsFixed(2);

  bool get _shift => HardwareKeyboard.instance.isShiftPressed;

  void _onDragStart(DragStartDetails details) {
    _begin();
    _dragValue = _current;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final pixels = (_fine || _shift) ? _finePixels : _coarsePixels;
    _dragValue = _clamp(_dragValue - details.delta.dy / pixels * _range);
    _emit(_dragValue);
  }

  void _onDragEnd(DragEndDetails details) => _end();

  void _onLongPressStart(LongPressStartDetails details) {
    _begin();
    _longPressStartValue = _current;
    unawaited(HapticFeedback.selectionClick());
    if (mounted) setState(() => _fine = true);
  }

  void _onLongPressMove(LongPressMoveUpdateDetails details) {
    _emit(
      _longPressStartValue - details.offsetFromOrigin.dy / _finePixels * _range,
    );
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    if (mounted) setState(() => _fine = false);
    _end();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // Claim the scroll so an enclosing scroll view doesn't scroll as well.
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      if (e is! PointerScrollEvent) return;
      final pixels = _shift ? _finePixels * 2 : _coarsePixels * 2;
      _discrete(_current - e.scrollDelta.dy / pixels * _range);
    });
  }

  void _reset() {
    final d = widget.defaultValue;
    if (d != null) _discrete(d);
  }

  @override
  Widget build(BuildContext context) {
    // While dragging the local value wins over model and motion values.
    final shown = _local ?? widget.displayValue ?? widget.value;
    final t = _range == 0
        ? 0.0
        : ((shown - widget.min) / _range).clamp(0.0, 1.0).toDouble();
    final valueText = _formatted(shown);
    final step = _range / 50;
    final live = widget.displayValue != null && !_active;
    final color = widget.enabled ? (widget.color ?? Pc.accent) : Pc.textDim;

    return Semantics(
      slider: true,
      enabled: widget.enabled,
      label: widget.label,
      // Semantics requires value/increasedValue/decreasedValue to be all
      // empty or all non-empty when increase/decrease actions exist.
      value: _nonEmpty(valueText),
      increasedValue: _nonEmpty(_formatted(_clamp(_current + step))),
      decreasedValue: _nonEmpty(_formatted(_clamp(_current - step))),
      onIncrease: () => _discrete(_current + step),
      onDecrease: () => _discrete(_current - step),
      child: ExcludeSemantics(
        child: Listener(
          onPointerSignal: _onPointerSignal,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: _onDragStart,
            onVerticalDragUpdate: _onDragUpdate,
            onVerticalDragEnd: _onDragEnd,
            onVerticalDragCancel: _end,
            onLongPressStart: _onLongPressStart,
            onLongPressMoveUpdate: _onLongPressMove,
            onLongPressEnd: _onLongPressEnd,
            onLongPressCancel: () {
              // Cancelled before it was recognized (e.g. a drag won): the
              // drag owns the gesture, nothing to end here.
              if (mounted && _fine) setState(() => _fine = false);
            },
            onDoubleTap: widget.defaultValue == null ? null : _reset,
            child: SizedBox(
              width: widget.width,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SizedBox.square(
                    dimension: widget.size,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        Positioned.fill(
                          child: RepaintBoundary(
                            child: CustomPaint(
                              painter: _KnobPainter(
                                t: t,
                                color: color,
                                bipolar: widget.bipolar,
                                fine: _fine,
                                palette: Pc.current,
                              ),
                            ),
                          ),
                        ),
                        if (widget.recording)
                          const Positioned(
                            right: -2,
                            top: -2,
                            child: _RecDot(),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.label,
                    style: PulseText.caption.copyWith(fontSize: 10),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    valueText,
                    style: PulseText.value.copyWith(
                      color: _fine || live ? color : null,
                    ),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecDot extends StatelessWidget {
  const _RecDot();

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      color: Pc.record,
      shape: BoxShape.circle,
      border: Border.all(color: Pc.panel, width: 1.5),
    ),
  );
}

class _KnobPainter extends CustomPainter {
  _KnobPainter({
    required this.t,
    required this.color,
    required this.bipolar,
    required this.fine,
    required this.palette,
  });

  final double t;
  final Color color;
  final bool bipolar;
  final bool fine;
  final PulsePalette palette;

  // 270° travel starting at 7:30 o'clock (canvas angles run clockwise).
  static const double _start = 0.75 * math.pi;
  static const double _sweep = 1.5 * math.pi;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final arcRect = Rect.fromCircle(center: center, radius: radius - 3);

    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = palette.knobTrack;
    canvas.drawArc(arcRect, _start, _sweep, false, track);

    final valuePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = color;
    final end = _start + _sweep * t;
    if (bipolar) {
      const mid = _start + _sweep / 2;
      final sweep = (end - mid).abs();
      if (sweep > 0.001) {
        canvas.drawArc(arcRect, math.min(mid, end), sweep, false, valuePaint);
      }
    } else if (t > 0.001) {
      canvas.drawArc(arcRect, _start, _sweep * t, false, valuePaint);
    }

    final bodyRadius = radius - 9;
    final bodyRect = Rect.fromCircle(center: center, radius: bodyRadius);
    final body = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.45),
        colors: <Color>[palette.knobBody, palette.knobBodyShade],
      ).createShader(bodyRect);
    canvas.drawCircle(center, bodyRadius, body);
    canvas.drawCircle(
      center,
      bodyRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = palette.isDark ? const Color(0x99000000) : const Color(0x33000000),
    );

    final dir = Offset(math.cos(end), math.sin(end));
    final pointer = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = (fine ? color : palette.text);
    canvas.drawLine(
      center + dir * (bodyRadius * 0.3),
      center + dir * (bodyRadius * 0.88),
      pointer,
    );
  }

  @override
  bool shouldRepaint(_KnobPainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.color != color ||
      oldDelegate.bipolar != bipolar ||
      oldDelegate.fine != fine ||
      oldDelegate.palette != palette;
}

String _nonEmpty(String s) => s.trim().isEmpty ? '–' : s;
