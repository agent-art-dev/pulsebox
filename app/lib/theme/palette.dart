import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// User-selectable accent colours (seed colours for the Material 3 scheme).
/// Order is persisted by index – append only.
const List<({String name, Color seed})> kAccentPresets = <({String name, Color seed})>[
  (name: 'Signal orange', seed: Color(0xFFFF6B2C)),
  (name: 'Red', seed: Color(0xFFF2434F)),
  (name: 'Pink', seed: Color(0xFFF2509C)),
  (name: 'Violet', seed: Color(0xFF8E6CFF)),
  (name: 'Blue', seed: Color(0xFF3D8BFF)),
  (name: 'Cyan', seed: Color(0xFF12B5CB)),
  (name: 'Green', seed: Color(0xFF2FBF71)),
  (name: 'Lime', seed: Color(0xFFB6D43A)),
];

/// WCAG contrast ratio of two opaque colours (1..21).
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/// Moves [c]'s lightness away from [against] until the contrast ratio is at
/// least [ratio] (darkens on light backgrounds, lightens on dark ones).
Color ensureContrast(Color c, Color against, double ratio) {
  if (contrastRatio(c, against) >= ratio) return c;
  final darken = against.computeLuminance() > 0.18;
  var hsl = HSLColor.fromColor(c);
  for (var i = 0; i < 60; i++) {
    final l = (hsl.lightness + (darken ? -0.02 : 0.02)).clamp(0.0, 1.0).toDouble();
    hsl = hsl.withLightness(l);
    final out = hsl.toColor();
    if (contrastRatio(out, against) >= ratio || l <= 0 || l >= 1) return out;
  }
  return hsl.toColor();
}

/// Black or white, whichever reads better on [background].
Color readableOn(Color background) {
  const dark = Color(0xFF111111);
  const light = Color(0xFFFFFFFF);
  return contrastRatio(dark, background) >= contrastRatio(light, background)
      ? dark
      : light;
}

/// The colours of one Pulsebox theme (dark or light, from a seed accent).
///
/// Field names mirror the legacy [PulseColors] constants so code can move
/// from `PulseColors.x` (fixed dark values) to `Pc.x` (current theme).
/// All text colours meet WCAG AA (4.5:1) on [panel] and [panelRaised];
/// part / status colours meet 4.5:1 on [panel] as well.
@immutable
class PulsePalette extends ThemeExtension<PulsePalette> {
  const PulsePalette({
    required this.brightness,
    required this.seed,
    required this.scheme,
    required this.background,
    required this.panel,
    required this.panelRaised,
    required this.panelHigh,
    required this.panelEdge,
    required this.knobTrack,
    required this.knobBody,
    required this.knobBodyShade,
    required this.text,
    required this.textMuted,
    required this.textDim,
    required this.accent,
    required this.onAccent,
    required this.play,
    required this.record,
    required this.warning,
    required this.info,
    required this.agent,
    required this.lcdBackground,
    required this.lcdText,
    required this.lcdDim,
    required this.lcdFaint,
    required this.parts,
  });

  final Brightness brightness;
  final Color seed;
  final ColorScheme scheme;

  /// App background (behind the tiles).
  final Color background;

  /// Tiles, sheets, dialogs.
  final Color panel;

  /// Controls on a tile (buttons, steppers, unlit pads).
  final Color panelRaised;

  /// Pressed / highlighted controls.
  final Color panelHigh;

  /// Hairlines and separators (used sparingly).
  final Color panelEdge;
  final Color knobTrack;
  final Color knobBody;
  final Color knobBodyShade;
  final Color text;
  final Color textMuted;
  final Color textDim;
  final Color accent;
  final Color onAccent;
  final Color play;
  final Color record;

  /// Banner background (warnings).
  final Color warning;
  final Color info;
  final Color agent;
  final Color lcdBackground;
  final Color lcdText;
  final Color lcdDim;
  final Color lcdFaint;

  /// One colour per part (1..16).
  final List<Color> parts;

  bool get isDark => brightness == Brightness.dark;

  Color part(int index) => parts[index % parts.length];

  /// Readable foreground for text drawn on [bg].
  Color onColor(Color bg) => readableOn(bg);

  static const List<Color> _partSeeds = <Color>[
    Color(0xFFFF5A4E), // 1 red
    Color(0xFFFF8A3A), // 2 orange
    Color(0xFFFFB938), // 3 amber
    Color(0xFFF2DE40), // 4 yellow
    Color(0xFFB8E04E), // 5 lime
    Color(0xFF6BDB6B), // 6 green
    Color(0xFF3FD9A6), // 7 mint
    Color(0xFF3FD0D9), // 8 teal
    Color(0xFF4AB4FF), // 9 sky
    Color(0xFF5C8BFF), // 10 blue
    Color(0xFF8C7BFF), // 11 indigo
    Color(0xFFB07BFF), // 12 violet
    Color(0xFFD877F5), // 13 purple
    Color(0xFFFF6FC8), // 14 pink
    Color(0xFFFF6F95), // 15 rose
    Color(0xFFC9B79C), // 16 sand
  ];

  /// Builds the palette for [brightness] from the [seed] accent.
  factory PulsePalette.from({
    required Brightness brightness,
    required Color seed,
  }) {
    final dark = brightness == Brightness.dark;
    final base = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
    final background = dark ? base.surfaceContainerLowest : base.surfaceContainer;
    final panel = dark ? base.surfaceContainerLow : base.surfaceContainerLowest;
    final raised = dark ? base.surfaceContainerHigh : base.surfaceContainerHigh;
    final high = dark ? base.surfaceContainerHighest : base.surfaceDim;
    // A vivid accent (close to the seed) that still reads as text.
    final accent = ensureContrast(seed, panel, 4.5);
    final onAccent = readableOn(accent);
    Color status(Color c) => ensureContrast(c, panel, 4.5);
    final play = status(const Color(0xFF3DDC84));
    final record = status(const Color(0xFFFF4545));
    final info = status(const Color(0xFF4AA8FF));
    final agent = status(const Color(0xFFB78CFF));
    final text = base.onSurface;
    final textMuted = ensureContrast(base.onSurfaceVariant, raised, 4.5);
    final textDim = ensureContrast(base.outline, panel, 4.5);
    final scheme = base.copyWith(
      primary: accent,
      onPrimary: onAccent,
      error: record,
      onError: readableOn(record),
      surface: panel,
      onSurface: text,
      onSurfaceVariant: textMuted,
    );
    return PulsePalette(
      brightness: brightness,
      seed: seed,
      scheme: scheme,
      background: background,
      panel: panel,
      panelRaised: raised,
      panelHigh: high,
      panelEdge: base.outlineVariant,
      knobTrack: dark ? base.surfaceContainerHighest : base.surfaceDim,
      knobBody: dark ? const Color(0xFF4A4F57) : const Color(0xFFFFFFFF),
      knobBodyShade: dark ? const Color(0xFF1C1F24) : const Color(0xFFD5D8DD),
      text: text,
      textMuted: textMuted,
      textDim: textDim,
      accent: accent,
      onAccent: onAccent,
      play: play,
      record: record,
      warning: dark ? const Color(0xFF5C2A12) : const Color(0xFFFFE2CF),
      info: info,
      agent: agent,
      lcdBackground: dark ? const Color(0xFF17110A) : const Color(0xFFFFF3DD),
      lcdText: dark
          ? const Color(0xFFFFB64D)
          : ensureContrast(const Color(0xFFB36200), const Color(0xFFFFF3DD), 4.5),
      lcdDim: dark ? const Color(0xFF4F3A1C) : const Color(0xFFE2C79A),
      lcdFaint: dark ? const Color(0xFF2A1F10) : const Color(0xFFF2E3C6),
      parts: List<Color>.unmodifiable(<Color>[
        for (final c in _partSeeds) ensureContrast(c, panel, 4.5),
      ]),
    );
  }

  @override
  PulsePalette copyWith() => this;

  @override
  PulsePalette lerp(covariant PulsePalette? other, double t) =>
      other == null || t < 0.5 ? this : other;

  @override
  bool operator ==(Object other) =>
      other is PulsePalette &&
      other.brightness == brightness &&
      other.seed == seed;

  @override
  int get hashCode => Object.hash(brightness, seed);
}

/// The current theme's colours, readable anywhere (painters, helpers)
/// without a [BuildContext].
///
/// The app root ([PulseboxApp]) sets [current] before it builds the theme
/// and rebuilds the whole tree exactly once when it changes, so reading `Pc`
/// in `build`/`paint` always matches the active [ThemeData].
abstract final class Pc {
  static PulsePalette current = PulsePalette.from(
    brightness: Brightness.dark,
    seed: kAccentPresets.first.seed,
  );

  static PulsePalette get p => current;
  static bool get isDark => current.isDark;
  static Color get background => current.background;
  static Color get panel => current.panel;
  static Color get panelRaised => current.panelRaised;
  static Color get panelHigh => current.panelHigh;
  static Color get panelEdge => current.panelEdge;
  static Color get knobTrack => current.knobTrack;
  static Color get text => current.text;
  static Color get textMuted => current.textMuted;
  static Color get textDim => current.textDim;
  static Color get accent => current.accent;
  static Color get onAccent => current.onAccent;
  static Color get play => current.play;
  static Color get record => current.record;
  static Color get warning => current.warning;
  static Color get info => current.info;
  static Color get agent => current.agent;
  static Color get lcdBackground => current.lcdBackground;
  static Color get lcdText => current.lcdText;
  static Color get lcdDim => current.lcdDim;
  static Color get lcdFaint => current.lcdFaint;
  static List<Color> get parts => current.parts;
  static Color part(int index) => current.part(index);
  static Color onColor(Color background) => readableOn(background);
}
