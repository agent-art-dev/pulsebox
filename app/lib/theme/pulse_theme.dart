import 'package:material_ui/material_ui.dart';

import 'palette.dart';
import 'pulse_colors.dart';

export 'palette.dart';

/// Theme-aware text styles (read the current [Pc] palette). Sentence case
/// everywhere; [caption] is the only style meant for UPPERCASE tiny labels.
abstract final class PulseText {
  static const List<String> monoFallback = PulseTheme.monoFallback;

  /// Tiny uppercase label (knob names, field captions).
  static TextStyle get caption => TextStyle(
    color: Pc.textMuted,
    fontSize: 11,
    height: 1.2,
    letterSpacing: 0.6,
    fontWeight: FontWeight.w600,
  );

  /// Small value readout under controls.
  static TextStyle get value => TextStyle(
    color: Pc.text,
    fontSize: 12,
    height: 1.2,
    fontWeight: FontWeight.w600,
  );

  /// Tile titles.
  static TextStyle get title => TextStyle(
    color: Pc.text,
    fontSize: 14,
    height: 1.2,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.1,
  );

  /// Body text on tiles.
  static TextStyle get body => TextStyle(color: Pc.text, fontSize: 13, height: 1.3);

  /// Secondary body text.
  static TextStyle get muted =>
      TextStyle(color: Pc.textMuted, fontSize: 12, height: 1.3);

  /// Button labels.
  static TextStyle get button => const TextStyle(
    fontSize: 13,
    height: 1.1,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
  );

  /// Monospace numbers / slot labels.
  static TextStyle get mono => TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: monoFallback,
    color: Pc.text,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.4,
  );

  /// LCD-style readout (amber on the LCD background).
  static TextStyle get lcd => mono.copyWith(color: Pc.lcdText, fontSize: 14);
}

abstract final class PulseTheme {
  static const List<String> monoFallback = <String>[
    'Menlo',
    'SF Mono',
    'Consolas',
    'Roboto Mono',
    'DejaVu Sans Mono',
    'Courier New',
  ];

  // Legacy fixed (dark) styles – prefer [PulseText].
  static const TextStyle lcd = TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: monoFallback,
    color: PulseColors.lcdText,
    fontSize: 14,
    letterSpacing: 1.1,
    fontWeight: FontWeight.w600,
  );

  static const TextStyle sectionTitle = TextStyle(
    color: PulseColors.textMuted,
    fontSize: 11,
    letterSpacing: 1.6,
    fontWeight: FontWeight.w700,
  );

  static const TextStyle knobLabel = TextStyle(
    color: PulseColors.textMuted,
    fontSize: 10,
    letterSpacing: 0.8,
    fontWeight: FontWeight.w700,
  );

  static const TextStyle knobValue = TextStyle(
    color: PulseColors.text,
    fontSize: 11,
    fontWeight: FontWeight.w500,
  );

  static const TextStyle buttonLabel = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w800,
    letterSpacing: 0.9,
  );

  /// Spacing scale (4 / 8 grid).
  static const double s1 = 4;
  static const double s2 = 8;
  static const double s3 = 12;
  static const double s4 = 16;

  /// Corner radii.
  static const double radiusTile = 16;
  static const double radiusControl = 10;

  /// Short state transitions (≤ 150 ms, never idle).
  static const Duration motion = Duration(milliseconds: 120);

  /// Legacy entry point: the default dark theme.
  static ThemeData dark() => build(
    PulsePalette.from(
      brightness: Brightness.dark,
      seed: kAccentPresets.first.seed,
    ),
  );

  /// Material 3 theme for [p] (dark or light, seed-derived).
  static ThemeData build(PulsePalette p) {
    final scheme = p.scheme;
    final controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusControl),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      extensions: <ThemeExtension<dynamic>>[p],
      scaffoldBackgroundColor: p.background,
      canvasColor: p.panel,
      cardColor: p.panel,
      dividerColor: p.panelEdge,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      sliderTheme: SliderThemeData(
        activeTrackColor: p.accent,
        inactiveTrackColor: p.knobTrack,
        thumbColor: p.accent,
        overlayColor: p.accent.withValues(alpha: 0.16),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.panel,
        modalBackgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: p.textDim,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        constraints: const BoxConstraints(maxWidth: 640),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.panelRaised,
        surfaceTintColor: Colors.transparent,
        shape: controlShape,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: p.background,
        foregroundColor: p.text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          color: p.isDark ? const Color(0xFFE6E6E6) : const Color(0xFF2A2A2A),
          borderRadius: BorderRadius.circular(6),
        ),
        textStyle: TextStyle(
          color: p.isDark ? const Color(0xFF111111) : const Color(0xFFFFFFFF),
          fontSize: 12,
        ),
      ),
    );
  }
}
