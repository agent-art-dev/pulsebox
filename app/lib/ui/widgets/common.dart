import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import 'select.dart';

/// A titled panel section (pages).
class PanelCard extends StatelessWidget {
  const PanelCard({
    super.key,
    required this.title,
    required this.child,
    this.width,
    this.accent,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(12, 10, 12, 12),
  });

  final String title;
  final Widget child;
  final double? width;
  final Color? accent;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      padding: padding,
      decoration: BoxDecoration(
        color: Pc.panel,
        borderRadius: BorderRadius.circular(PulseTheme.radiusTile),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 24,
            child: Row(
              children: <Widget>[
                Container(
                  width: 4,
                  height: 12,
                  decoration: BoxDecoration(
                    color: accent ?? Pc.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: PulseText.caption,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

/// A push / toggle button with an optional status lamp. Min. 44 px high.
///
/// Unlit: tonal surface, no border. Lit: tinted with [color] and outlined
/// (or fully [filled]). [color] defaults to the theme accent.
class LampButton extends StatelessWidget {
  const LampButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.lit = false,
    this.color,
    this.icon,
    this.height = 44,
    this.width,
    this.lamp = true,
    this.filled = false,
    this.tooltip,
    this.semanticLabel,
    this.blink = false,
    this.onLongPress,
    this.dimmed = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  /// Lamp on (and, with [filled], the whole button colored).
  final bool lit;
  final Color? color;
  final IconData? icon;
  final double height;
  final double? width;
  final bool lamp;
  final bool filled;
  final String? tooltip;
  final String? semanticLabel;

  /// Lamp blinks (e.g. REC armed, queued pattern).
  final bool blink;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Pc.accent;
    final enabled = onPressed != null || onLongPress != null;
    final Color bg;
    final Color fg;
    if (filled && lit) {
      bg = c;
      fg = Pc.onColor(c);
    } else if (lit) {
      bg = Color.alphaBlend(c.withValues(alpha: Pc.isDark ? 0.16 : 0.12), Pc.panelRaised);
      fg = Pc.text;
    } else {
      bg = Pc.panelRaised;
      fg = dimmed || !enabled ? Pc.textDim : Pc.text;
    }
    final showLamp = lamp && !filled;
    Widget content = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        if (showLamp) ...<Widget>[
          blink
              ? BlinkBuilder(
                  builder: (context, on) =>
                      Led(level: on ? 1 : 0.1, color: c, size: 7),
                )
              : Led(level: lit ? 1 : 0, color: c, size: 7),
          const SizedBox(width: 6),
        ],
        if (icon != null) ...<Widget>[
          Icon(icon, size: 20, color: lit && !filled ? c : fg),
          if (label.isNotEmpty) const SizedBox(width: 6),
        ],
        if (label.isNotEmpty)
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: PulseText.button.copyWith(color: fg),
            ),
          ),
      ],
    );
    content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: content)),
    );
    final radius = BorderRadius.circular(PulseTheme.radiusControl);
    Widget button = Semantics(
      button: true,
      toggled: lamp ? lit : null,
      enabled: enabled,
      label: semanticLabel ?? (label.isEmpty ? tooltip : label),
      excludeSemantics: true,
      onTap: onPressed,
      child: AnimatedContainer(
        duration: PulseTheme.motion,
        height: height,
        width: width,
        constraints: const BoxConstraints(minWidth: 44),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: radius,
          border: Border.all(
            color: lit && !filled ? c.withValues(alpha: 0.85) : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            onLongPress: onLongPress,
            child: content,
          ),
        ),
      ),
    );
    if (tooltip != null) button = Tooltip(message: tooltip, child: button);
    return button;
  }
}

/// Row of equally wide toggle buttons (single choice), min. 44 px high.
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    this.color,
    this.height = 44,
    this.semanticPrefix,
    this.spacing = 4,
  });

  final List<T> values;
  final T? selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onSelected;
  final Color? color;
  final double height;
  final String? semanticPrefix;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        for (var i = 0; i < values.length; i++) ...<Widget>[
          if (i > 0) SizedBox(width: spacing),
          Expanded(
            child: LampButton(
              label: labelOf(values[i]),
              semanticLabel: semanticPrefix == null
                  ? labelOf(values[i])
                  : '$semanticPrefix ${labelOf(values[i])}',
              lit: values[i] == selected,
              filled: true,
              color: color,
              height: height,
              onPressed: () => onSelected(values[i]),
            ),
          ),
        ],
      ],
    );
  }
}

/// Pill tabs (Sound tile, lanes): one row, equal widths, the selected tab
/// filled with [color] (default accent).
class PillTabs extends StatelessWidget {
  const PillTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.keyPrefix,
    this.color,
    this.height = 40,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  /// Keys `'$keyPrefix-$index'` for the tabs.
  final String? keyPrefix;
  final Color? color;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Pc.accent;
    return Container(
      height: height,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Pc.panelRaised,
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: Row(
        children: <Widget>[
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: Semantics(
                button: true,
                selected: i == selected,
                label: labels[i],
                excludeSemantics: true,
                onTap: () => onSelected(i),
                child: GestureDetector(
                  key: keyPrefix == null ? null : ValueKey<String>('$keyPrefix-$i'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelected(i),
                  child: AnimatedContainer(
                    duration: PulseTheme.motion,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: i == selected ? c : Colors.transparent,
                      borderRadius: BorderRadius.circular(height / 2),
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          labels[i],
                          maxLines: 1,
                          style: PulseText.button.copyWith(
                            fontSize: 12,
                            color: i == selected ? Pc.onColor(c) : Pc.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// `< value >` selector (pattern number, scale, key...).
class ValueStepper extends StatelessWidget {
  const ValueStepper({
    super.key,
    required this.label,
    required this.value,
    required this.onPrevious,
    required this.onNext,
    this.onTap,
    this.height = 52,
    this.valueColor,
  });

  final String label;
  final String value;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onTap;
  final double height;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final small = height < 48;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: Pc.panelRaised,
        borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: onPrevious,
            tooltip: 'Previous $label',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          Expanded(
            child: Semantics(
              label: label,
              value: value,
              button: onTap != null,
              excludeSemantics: true,
              onTap: onTap,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      label,
                      style: PulseText.caption.copyWith(fontSize: small ? 10 : 11),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 1),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        value,
                        maxLines: 1,
                        style: TextStyle(
                          color: valueColor ?? Pc.text,
                          fontWeight: FontWeight.w600,
                          fontSize: small ? 13 : 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: onNext,
            tooltip: 'Next $label',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ),
    );
  }
}

/// A round LED whose brightness follows [level] (0..1).
class Led extends StatelessWidget {
  const Led({
    super.key,
    required this.level,
    required this.color,
    this.size = 10,
  });

  final double level;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final l = level.clamp(0.0, 1.0).toDouble();
    final c = Color.lerp(Pc.panelHigh, color, l)!;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        boxShadow: l > 0.05 && Pc.isDark
            ? <BoxShadow>[
                BoxShadow(
                  color: color.withValues(alpha: 0.5 * l),
                  blurRadius: 6,
                ),
              ]
            : null,
      ),
    );
  }
}

/// LED bound to the live level of one part; rebuilds only itself, and only
/// when the visible brightness changes (≤ 15 fps in low-power mode).
class PartLevelLed extends StatelessWidget {
  const PartLevelLed({
    super.key,
    required this.levels,
    required this.part,
    required this.color,
    this.size = 10,
  });

  final LevelMeters levels;
  final int part;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final low = UiScope.of(context).lowPower;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: ValueListenableBuilder<bool>(
          valueListenable: low,
          builder: (context, isLow, _) => Select<int>(
            listenable: levels,
            throttle: isLow ? const Duration(milliseconds: 66) : null,
            // 16 brightness steps are plenty for an LED.
            select: () => (levels[part] * 1.6 * 16).round().clamp(0, 16),
            builder: (context, q, _) =>
                Led(level: q / 16, color: color, size: size),
          ),
        ),
      ),
    );
  }
}

/// Horizontal level bar (0..1) driven by a [ValueListenable]; repaints only
/// itself (≤ 15 fps in low-power mode).
class LevelBar extends StatelessWidget {
  const LevelBar({
    super.key,
    required this.level,
    this.color,
    this.height = 8,
  });

  final ValueListenable<double> level;
  final Color? color;
  final double height;

  @override
  Widget build(BuildContext context) {
    final low = UiScope.of(context).lowPower;
    return RepaintBoundary(
      child: ValueListenableBuilder<bool>(
        valueListenable: low,
        builder: (context, isLow, _) => Select<int>(
          listenable: level,
          throttle: isLow ? const Duration(milliseconds: 66) : null,
          select: () => (level.value.clamp(0.0, 1.0) * 100).round(),
          builder: (context, pct, _) => Semantics(
            label: 'Level',
            value: '$pct%',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(height / 2),
              child: SizedBox(
                height: height,
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _BarPainter(
                    fraction: pct / 100,
                    color: pct > 95 ? Pc.record : (color ?? Pc.play),
                    track: Pc.knobTrack,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  const _BarPainter({
    required this.fraction,
    required this.color,
    required this.track,
  });

  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = track);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width * fraction, size.height),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.fraction != fraction || old.color != color || old.track != track;
}

/// Rebuilds [builder] with an on/off phase at ~2.5 Hz while mounted. Only
/// use it while something actually blinks (it runs a ticker).
class BlinkBuilder extends StatefulWidget {
  const BlinkBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, bool on) builder;

  @override
  State<BlinkBuilder> createState() => _BlinkBuilderState();
}

class _BlinkBuilderState extends State<BlinkBuilder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => widget.builder(context, _c.value < 0.5),
      ),
    );
  }
}

/// Small uppercase caption used above controls.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4, top: 4),
    child: Text(text.toUpperCase(), style: PulseText.caption),
  );
}

/// A labelled slider row for settings pages.
class SliderRow extends StatelessWidget {
  const SliderRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.format,
    this.onChangeStart,
    this.onChangeEnd,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;
  final String Function(double v)? format;

  /// Gesture bracket (docs/CONTROLLER_API.md §17.3).
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final text = format?.call(value) ?? value.toStringAsFixed(2);
    return Row(
      children: <Widget>[
        SizedBox(
          width: 120,
          child: Text(label, style: TextStyle(color: Pc.textMuted, fontSize: 13)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            label: text,
            semanticFormatterCallback: (_) => text,
            onChanged: onChanged,
            onChangeStart: onChangeStart,
            onChangeEnd: onChangeEnd,
          ),
        ),
        SizedBox(
          width: 72,
          child: Text(
            text,
            textAlign: TextAlign.right,
            style: TextStyle(color: Pc.text, fontSize: 13),
          ),
        ),
      ],
    );
  }
}

/// Wraps [child] in a horizontal scroll view when it doesn't fit.
class HScroll extends StatelessWidget {
  const HScroll({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: padding,
    child: child,
  );
}

/// Two-digit / three-digit helpers for the display.
String pad3(int n) => n.toString().padLeft(3, '0');
String pad2(int n) => n.toString().padLeft(2, '0');

/// Slider gesture bracket helpers (docs/CONTROLLER_API.md §17.3): one undo
/// step per drag, throttled model commits.
ValueChanged<double> gestureStart(Groovebox gb, Object id) =>
    (_) => gb.session.beginGesture(id);
ValueChanged<double> gestureEnd(Groovebox gb, Object id) =>
    (_) => gb.session.endGesture(id);
