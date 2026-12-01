import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';
import '../theme/pulse_theme.dart';
import 'panels/transport_panel.dart';
import 'prefs/ui_prefs_store.dart';
import 'prefs/ui_prefs_store_platform.dart';
import 'tiles/tile_grid.dart';
import 'tiles/tile_layout.dart';
import 'top_bar.dart';
import 'ui_state.dart';
import 'widgets/audio_unlock_overlay.dart';
import 'widgets/perf_overlay.dart';

/// The app's single home screen: the sticky top bar ([PulseTopBar] – the
/// transport) above the tiles ([TileGrid]: a rearrangeable grid of 1×1 /
/// 2×1 tiles, or a collapsible tile list on phones).
///
/// Also owns: snackbars for `session.message`, warning banners, the web
/// audio unlock overlay, the count-in overlay and keyboard shortcuts.
class PulseboxShell extends StatefulWidget {
  const PulseboxShell({super.key, this.layout, this.layoutStore});

  /// Layout controller (normally created by [PulseboxApp]); when null the
  /// shell creates its own over [layoutStore].
  final TileLayoutController? layout;

  /// Layout persistence for a shell-owned controller (default: localStorage
  /// on web, a JSON file next to the project natively).
  final UiPrefsStore? layoutStore;

  /// From this width the top bar is a single row.
  static const double wideBreakpoint = PulseTopBar.singleRowBreakpoint;

  @override
  State<PulseboxShell> createState() => _PulseboxShellState();
}

class _PulseboxShellState extends State<PulseboxShell> {
  final PulseUiState _ui = PulseUiState();
  final FocusNode _focus = FocusNode(debugLabel: 'PulseboxShell');
  late final TileLayoutController _layout;
  late final bool _ownsLayout;
  bool _audioBannerClosed = false;
  bool _storageBannerClosed = false;
  Groovebox? _gb;

  static final Map<LogicalKeyboardKey, int> _padKeys =
      <LogicalKeyboardKey, int>{
        LogicalKeyboardKey.digit1: 0,
        LogicalKeyboardKey.digit2: 1,
        LogicalKeyboardKey.digit3: 2,
        LogicalKeyboardKey.digit4: 3,
        LogicalKeyboardKey.digit5: 4,
        LogicalKeyboardKey.digit6: 5,
        LogicalKeyboardKey.digit7: 6,
        LogicalKeyboardKey.digit8: 7,
        LogicalKeyboardKey.keyQ: 8,
        LogicalKeyboardKey.keyW: 9,
        LogicalKeyboardKey.keyE: 10,
        LogicalKeyboardKey.keyR: 11,
        LogicalKeyboardKey.keyT: 12,
        LogicalKeyboardKey.keyY: 13,
        LogicalKeyboardKey.keyU: 14,
        LogicalKeyboardKey.keyI: 15,
      };

  @override
  void initState() {
    super.initState();
    final given = widget.layout;
    _ownsLayout = given == null;
    _layout = given ?? TileLayoutController(widget.layoutStore ?? createUiPrefsStore());
    _layout.extrasLoaded.addListener(_applyExtras);
    _ui.lowPower.addListener(_saveLowPower);
    if (_ownsLayout) {
      unawaited(_layout.load());
    } else {
      _applyExtras();
    }
  }

  void _applyExtras() {
    _ui.lowPower.value = _layout.extra('lowPower') == true;
  }

  void _saveLowPower() => _layout.setExtra('lowPower', _ui.lowPower.value);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final gb = SessionScope.of(context);
    if (!identical(gb, _gb)) {
      _gb?.session.message.removeListener(_onMessage);
      _gb = gb;
      gb.session.message.addListener(_onMessage);
    }
  }

  @override
  void dispose() {
    _gb?.session.message.removeListener(_onMessage);
    _layout.extrasLoaded.removeListener(_applyExtras);
    _ui.lowPower.removeListener(_saveLowPower);
    _focus.dispose();
    if (_ownsLayout) _layout.dispose();
    _ui.dispose();
    super.dispose();
  }

  void _onMessage() {
    final gb = _gb;
    if (gb == null) return;
    final msg = gb.session.message.value;
    if (msg == null) return;
    // Defer: messages may be set during a build or a notifier callback.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg),
            duration: const Duration(seconds: 3),
          ),
        );
      if (gb.session.message.value == msg) gb.session.message.value = null;
    });
  }

  bool get _editingText {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final gb = _gb;
    if (gb == null || _editingText) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed || kb.isMetaPressed;
    final key = e.logicalKey;

    // Ctrl/Cmd+Z / Shift+Z.
    if (ctrl && key == LogicalKeyboardKey.keyZ) {
      if (e is KeyDownEvent) {
        kb.isShiftPressed ? gb.transport.redo() : gb.transport.undo();
      }
      return KeyEventResult.handled;
    }
    if (ctrl || kb.isAltPressed) return KeyEventResult.ignored;

    // Shift+R = "● Rec notes" of the Pads tile (plain R is pad 12 of the
    // Q–I row): stopped → count-in + playback + recording.
    if (key == LogicalKeyboardKey.keyR && kb.isShiftPressed) {
      if (e is KeyDownEvent) gb.transport.toggleTake();
      return KeyEventResult.handled;
    }

    final pad = _padKeys[key];
    if (pad != null) {
      if (e is KeyDownEvent) {
        if (gb.needsAudioUnlock) unawaited(gb.unlockAudio().catchError((Object _) {}));
        gb.performance.padDown(pad);
      } else if (e is KeyUpEvent) {
        gb.performance.padUp(pad);
      }
      return KeyEventResult.handled;
    }
    if (e is! KeyDownEvent) {
      return key == LogicalKeyboardKey.space
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.space) {
      if (gb.transport.isPlaying) {
        gb.transport.stop();
      } else {
        unawaitedPlay(gb);
      }
      return KeyEventResult.handled;
    }
    final ed = gb.partEditor;
    final seq = gb.sequencer;
    final parts = ed.partCount < 1 ? 1 : ed.partCount;
    if (key == LogicalKeyboardKey.arrowLeft) {
      ed.selectPart((ed.partIndex + parts - 1) % parts);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      ed.selectPart((ed.partIndex + 1) % parts);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      seq.selectBar((seq.selectedBar + 1) % seq.lengthBars);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      seq.selectBar((seq.selectedBar + seq.lengthBars - 1) % seq.lengthBars);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final banners = <Widget>[
      if (gb.session.audioWarning != null && !_audioBannerClosed)
        _Banner(
          key: const ValueKey<String>('banner-audio'),
          icon: Icons.volume_off_rounded,
          text: gb.session.audioWarning!,
          onClose: () => setState(() => _audioBannerClosed = true),
        ),
      if (gb.session.storageWarning != null && !_storageBannerClosed)
        _Banner(
          key: const ValueKey<String>('banner-storage'),
          icon: Icons.warning_amber_rounded,
          text: gb.session.storageWarning!,
          onClose: () => setState(() => _storageBannerClosed = true),
        ),
    ];
    Widget child = UiScope(
      state: _ui,
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: AudioUnlockOverlay(
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Scaffold(
                backgroundColor: Pc.background,
                body: SafeArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      ...banners,
                      const PulseTopBar(),
                      const Expanded(child: TileGrid()),
                    ],
                  ),
                ),
              ),
              const _CountInOverlay(),
              const PerfOverlay(),
            ],
          ),
        ),
      ),
    );
    if (_ownsLayout || TileLayoutScope.maybeOf(context) == null) {
      child = TileLayoutScope(layout: _layout, child: child);
    }
    return child;
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.text,
    required this.onClose,
  });

  final IconData icon;
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        color: Pc.warning,
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Row(
          children: <Widget>[
            Icon(icon, color: Pc.lcdText),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: Pc.text, fontSize: 12),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: 'Dismiss',
              onPressed: onClose,
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountInOverlay extends StatelessWidget {
  const _CountInOverlay();

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    return IgnorePointer(
      child: ValueListenableBuilder<int>(
        valueListenable: t.countInBeats,
        builder: (context, beats, _) {
          if (beats <= 0) return const SizedBox.shrink();
          return Center(
            child: Semantics(
              liveRegion: true,
              label: 'Count-in $beats',
              child: Container(
                width: 160,
                height: 160,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Pc.panel.withValues(alpha: 0.94),
                  shape: BoxShape.circle,
                  border: Border.all(color: Pc.record, width: 3),
                ),
                child: Text(
                  '$beats',
                  style: PulseText.mono.copyWith(fontSize: 72, color: Pc.record),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
