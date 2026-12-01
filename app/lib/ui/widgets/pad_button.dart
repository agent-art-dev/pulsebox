import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/pulse_theme.dart';

/// A rubber-pad style button.
///
/// [onDown] / [onUp] fire immediately on pointer down / up / cancel (for
/// playing notes, no gesture-arena delay). [onDown] receives a velocity
/// derived from the vertical hit position (top = loud). [onTap] /
/// [onLongPress] are regular gestures (step toggling / editing).
class PadButton extends StatefulWidget {
  const PadButton({
    super.key,
    required this.label,
    required this.color,
    this.sublabel,
    this.lit = false,
    this.held = false,
    this.playhead = false,
    this.dimmed = false,
    this.unlitColor,
    this.indicator,
    this.onDown,
    this.onUp,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
    this.badge,
    this.haptics = true,
  });

  final String label;
  final String? sublabel;

  /// Color when [lit].
  final Color color;

  /// Unlit surface (default: the theme's raised surface).
  final Color? unlitColor;
  final bool lit;

  /// Held by the logic (e.g. key held / step-jump held).
  final bool held;

  /// Draws the playhead frame.
  final bool playhead;

  /// Rendered faded (e.g. steps beyond the pattern length).
  final bool dimmed;

  /// Small widget in the top-right corner (e.g. a level LED).
  final Widget? indicator;

  /// Small text in the top-left corner (pad number).
  final String? badge;

  final void Function(double velocity)? onDown;
  final VoidCallback? onUp;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;

  /// Selection click on touch down (where the platform supports it).
  final bool haptics;

  @override
  State<PadButton> createState() => _PadButtonState();
}

class _PadButtonState extends State<PadButton> {
  bool _pressed = false;
  int? _pointer;

  double _velocity(Offset local) {
    if (!mounted) return 0.9;
    final box = context.findRenderObject() as RenderBox?;
    final h = box?.size.height ?? 0;
    if (h <= 0) return 0.9;
    final y = (local.dy / h).clamp(0.0, 1.0).toDouble();
    // Top edge = 1.0, bottom edge = 0.35.
    return 1.0 - y * 0.65;
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null) return;
    _pointer = e.pointer;
    setState(() => _pressed = true);
    if (widget.haptics && e.kind == PointerDeviceKind.touch) {
      unawaited(HapticFeedback.selectionClick());
    }
    widget.onDown?.call(_velocity(e.localPosition));
  }

  void _up(int pointer) {
    if (pointer != _pointer) return;
    _pointer = null;
    if (mounted) setState(() => _pressed = false);
    widget.onUp?.call();
  }

  @override
  void dispose() {
    if (_pointer != null) widget.onUp?.call();
    super.dispose();
  }

  /// Accessibility tap on a play pad: press and release.
  void _semanticTap() {
    widget.onDown?.call(0.9);
    widget.onUp?.call();
  }

  @override
  Widget build(BuildContext context) {
    final unlit = widget.unlitColor ?? Pc.panelRaised;
    final base = widget.lit ? widget.color : unlit;
    final active = _pressed || widget.held;
    final bg = active
        ? Color.lerp(base, Pc.isDark ? Colors.white : Colors.black, Pc.isDark ? 0.22 : 0.12)!
        : base;
    final fg = Pc.onColor(bg);
    final Color border;
    final double borderWidth;
    if (widget.playhead) {
      border = Pc.text;
      borderWidth = 2.5;
    } else if (widget.held) {
      border = widget.color;
      borderWidth = 2.5;
    } else if (!widget.lit) {
      // Unlit pads carry a thin part-coloured rim so the colour coding stays
      // visible before anything plays.
      border = widget.color.withValues(alpha: Pc.isDark ? 0.35 : 0.45);
      borderWidth = 1;
    } else {
      border = Colors.transparent;
      borderWidth = 1;
    }

    Widget pad = AnimatedContainer(
      duration: const Duration(milliseconds: 60),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: borderWidth),
        boxShadow: widget.lit && Pc.isDark
            ? <BoxShadow>[
                BoxShadow(
                  color: widget.color.withValues(alpha: 0.4),
                  blurRadius: 12,
                ),
              ]
            : null,
      ),
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 12, 6, 6),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        widget.label,
                        maxLines: 1,
                        style: TextStyle(
                          color: fg,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          letterSpacing: 0.3,
                        ),
                      ),
                      if (widget.sublabel != null &&
                          widget.sublabel!.isNotEmpty)
                        Text(
                          widget.sublabel!,
                          maxLines: 1,
                          style: TextStyle(
                            color: fg.withValues(alpha: 0.8),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (widget.badge != null)
            Positioned(
              top: 5,
              left: 7,
              child: Text(
                widget.badge!,
                style: TextStyle(
                  color: fg.withValues(alpha: 0.7),
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (widget.indicator != null)
            Positioned(top: 7, right: 7, child: widget.indicator!),
        ],
      ),
    );

    if (widget.dimmed) pad = Opacity(opacity: 0.35, child: pad);

    return Semantics(
      button: true,
      toggled: widget.onTap != null ? widget.lit : null,
      label: widget.semanticLabel ?? widget.label,
      excludeSemantics: true,
      onTap: widget.onTap ?? (widget.onDown == null ? null : _semanticTap),
      onLongPress: widget.onLongPress,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerUp: (e) => _up(e.pointer),
        onPointerCancel: (e) => _up(e.pointer),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: pad,
        ),
      ),
    );
  }
}
