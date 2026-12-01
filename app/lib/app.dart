import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'logic/logic.dart';
import 'theme/pulse_theme.dart';
import 'ui/prefs/theme_prefs.dart';
import 'ui/prefs/ui_prefs_store.dart';
import 'ui/prefs/ui_prefs_store_platform.dart';
import 'ui/shell.dart';
import 'ui/tiles/tile_layout.dart';

/// The Pulsebox app (see docs/CONTROLLER_API.md, "app.dart contract").
///
/// [layoutStore] is optional (tests); the default persists the UI prefs
/// (tile layout, theme, low power) in localStorage (web) / a JSON file next
/// to the project (native).
///
/// Theme: dark / light / system with a selectable accent ([ThemeController]).
/// The palette is also published as [Pc.current] for painters; a theme
/// change rebuilds (and repaints) the tree exactly once.
class PulseboxApp extends StatefulWidget {
  const PulseboxApp({super.key, required this.groovebox, this.layoutStore});

  final Groovebox groovebox;
  final UiPrefsStore? layoutStore;

  @override
  State<PulseboxApp> createState() => _PulseboxAppState();
}

class _PulseboxAppState extends State<PulseboxApp> with WidgetsBindingObserver {
  late final TileLayoutController _layout = TileLayoutController(
    widget.layoutStore ?? createUiPrefsStore(),
  );
  late final ThemeController _theme = ThemeController(_layout);
  late PulsePalette _palette;
  late ThemeData _themeData;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _palette = _resolve();
    Pc.current = _palette;
    _themeData = PulseTheme.build(_palette);
    _theme.addListener(_themeChanged);
    unawaited(_layout.load());
  }

  PulsePalette _resolve() => PulsePalette.from(
    brightness: _theme.brightnessFor(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    ),
    seed: _theme.seed,
  );

  @override
  void didChangePlatformBrightness() => _themeChanged();

  void _themeChanged() {
    if (!mounted) return;
    final next = _resolve();
    if (next == _palette) return;
    _palette = next;
    Pc.current = next;
    _themeData = PulseTheme.build(next);
    setState(() {});
    // Widgets and painters also read `Pc` directly (const widgets, cached
    // painters): rebuild and repaint everything once.
    void visit(Element e) {
      e.markNeedsBuild();
      if (e is RenderObjectElement) e.renderObject.markNeedsPaint();
      e.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _theme
      ..removeListener(_themeChanged)
      ..dispose();
    _layout.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gb = widget.groovebox;
    return ThemeScope(
      controller: _theme,
      child: TileLayoutScope(
        layout: _layout,
        child: MaterialApp(
          title: 'Pulsebox',
          debugShowCheckedModeBanner: false,
          theme: _themeData,
          darkTheme: _themeData,
          themeMode: _palette.isDark ? ThemeMode.dark : ThemeMode.light,
          // One rebuild per theme change, no interpolation frames.
          themeAnimationDuration: Duration.zero,
          // Re-provide the session below the navigator so every route (pages,
          // sheets, dialogs) can reach it, even when main() did not wrap us.
          builder: (context, child) =>
              SessionScope(groovebox: gb, child: child ?? const SizedBox()),
          home: PulseboxShell(layout: _layout),
        ),
      ),
    );
  }
}
