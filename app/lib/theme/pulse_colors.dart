import 'package:material_ui/material_ui.dart';

/// Pulsebox palette: dark anodized panel, signal-orange accent, amber LCD and
/// one accent per part. Original design; text colors are checked for
/// >= 4.5:1 contrast against [panel] / [panelRaised].
abstract final class PulseColors {
  static const Color background = Color(0xFF0E1013);
  static const Color panel = Color(0xFF1A1D22);
  static const Color panelRaised = Color(0xFF262A31);
  static const Color panelHigh = Color(0xFF30353D);
  static const Color panelEdge = Color(0xFF3A4049);
  static const Color knobTrack = Color(0xFF353A42);
  static const Color text = Color(0xFFE9EBEE);
  static const Color textMuted = Color(0xFFA7AFBA);
  static const Color textDim = Color(0xFF7D8590);
  static const Color accent = Color(0xFFFF6B2C);
  static const Color play = Color(0xFF3DDC84);
  static const Color record = Color(0xFFFF4545);
  static const Color warning = Color(0xFF5C2A12);
  static const Color info = Color(0xFF4AA8FF);
  static const Color agent = Color(0xFFB78CFF);

  static const Color lcdBackground = Color(0xFF17110A);
  static const Color lcdText = Color(0xFFFFB64D);
  static const Color lcdDim = Color(0xFF4F3A1C);
  static const Color lcdFaint = Color(0xFF2A1F10);

  /// One accent per part (1..16).
  static const List<Color> parts = <Color>[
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

  static Color part(int index) => parts[index % parts.length];

  /// Readable foreground for text drawn on [background].
  static Color onColor(Color background) =>
      ThemeData.estimateBrightnessForColor(background) == Brightness.light
      ? const Color(0xFF111111)
      : text;
}
