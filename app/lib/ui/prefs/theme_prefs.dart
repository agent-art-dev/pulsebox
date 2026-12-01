import 'package:material_ui/material_ui.dart';

import '../../theme/palette.dart';
import '../tiles/tile_layout.dart';

/// Theme mode choice of the user.
enum ThemePref {
  system('System', Icons.brightness_auto_rounded),
  light('Light', Icons.light_mode_rounded),
  dark('Dark', Icons.dark_mode_rounded);

  const ThemePref(this.label, this.icon);
  final String label;
  final IconData icon;

  static ThemePref byName(Object? name) {
    for (final p in values) {
      if (p.name == name) return p;
    }
    return ThemePref.dark;
  }
}

/// Theme mode + accent colour, persisted with the tile layout prefs
/// (extras `themeMode`, `accent`). Default: dark, signal orange.
class ThemeController extends ChangeNotifier {
  ThemeController(this._layout) {
    _layout.extrasLoaded.addListener(_load);
    _load();
  }

  final TileLayoutController _layout;
  ThemePref _mode = ThemePref.dark;
  int _accent = 0;

  ThemePref get mode => _mode;

  /// Index into [kAccentPresets].
  int get accent => _accent;

  Color get seed => kAccentPresets[_accent].seed;

  void _load() {
    final m = ThemePref.byName(_layout.extra('themeMode'));
    final a = _layout.extra('accent');
    final i = a is num
        ? a.toInt().clamp(0, kAccentPresets.length - 1).toInt()
        : 0;
    if (m == _mode && i == _accent) return;
    _mode = m;
    _accent = i;
    notifyListeners();
  }

  void setMode(ThemePref m) {
    if (m == _mode) return;
    _mode = m;
    _layout.setExtra('themeMode', m.name);
    notifyListeners();
  }

  void setAccent(int index) {
    final i = index.clamp(0, kAccentPresets.length - 1).toInt();
    if (i == _accent) return;
    _accent = i;
    _layout.setExtra('accent', i);
    notifyListeners();
  }

  Brightness brightnessFor(Brightness platform) => switch (_mode) {
    ThemePref.system => platform,
    ThemePref.light => Brightness.light,
    ThemePref.dark => Brightness.dark,
  };

  @override
  void dispose() {
    _layout.extrasLoaded.removeListener(_load);
    super.dispose();
  }
}

/// Provides the [ThemeController] (above the [MaterialApp], so every route
/// sees it).
class ThemeScope extends InheritedWidget {
  const ThemeScope({super.key, required this.controller, required super.child});

  final ThemeController controller;

  static ThemeController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ThemeScope>()?.controller;

  @override
  bool updateShouldNotify(ThemeScope oldWidget) =>
      !identical(controller, oldWidget.controller);
}
