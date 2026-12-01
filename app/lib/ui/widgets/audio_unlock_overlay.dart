import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';

/// Full-screen "Tap to start audio" layer while the web AudioContext waits
/// for a user gesture (`Groovebox.needsAudioUnlock`). Renders [child] alone
/// otherwise; the child keeps its tree position so its state survives.
class AudioUnlockOverlay extends StatefulWidget {
  const AudioUnlockOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<AudioUnlockOverlay> createState() => _AudioUnlockOverlayState();
}

class _AudioUnlockOverlayState extends State<AudioUnlockOverlay> {
  bool? _visible;
  bool _starting = false;
  String? _error;

  void _start() {
    if (_starting) return;
    final gb = SessionScope.of(context);
    // Called synchronously inside the tap handler (Safari autoplay policy).
    final future = gb.unlockAudio();
    setState(() {
      _starting = true;
      _error = null;
    });
    unawaited(_finish(future, gb));
  }

  Future<void> _finish(Future<void> future, Groovebox gb) async {
    try {
      await future.timeout(const Duration(seconds: 8));
      if (!mounted) return;
      setState(() {
        _starting = false;
        _visible = gb.needsAudioUnlock;
        if (_visible!) _error = 'Audio is still suspended – tap again.';
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible ??= SessionScope.of(context).needsAudioUnlock;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ExcludeSemantics(
          excluding: visible,
          child: AbsorbPointer(absorbing: visible, child: widget.child),
        ),
        if (visible)
          Material(
            type: MaterialType.transparency,
            child: Semantics(
              button: true,
              label: 'Tap to start audio',
              child: GestureDetector(
                key: const ValueKey<String>('audio-unlock-overlay'),
                behavior: HitTestBehavior.opaque,
                onTap: _start,
                child: ColoredBox(
                  color: Pc.background.withValues(alpha: 0.92),
                  child: Center(
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 360),
                      margin: const EdgeInsets.all(24),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 28,
                        vertical: 32,
                      ),
                      decoration: BoxDecoration(
                        color: Pc.panel,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Pc.panelEdge),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: Pc.accent.withValues(alpha: 0.18),
                            blurRadius: 32,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Container(
                            width: 88,
                            height: 88,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Pc.accent,
                            ),
                            child: _starting
                                ? const Padding(
                                    padding: EdgeInsets.all(28),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 3,
                                      color: Color(0xFF1A0A00),
                                    ),
                                  )
                                : const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 56,
                                    color: Color(0xFF1A0A00),
                                  ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            'TAP TO START AUDIO',
                            style: TextStyle(
                              color: Pc.text,
                              fontSize: 18,
                              letterSpacing: 2,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Your browser only plays sound after a click or tap.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Pc.textMuted,
                              fontSize: 13,
                            ),
                          ),
                          if (_error != null) ...<Widget>[
                            const SizedBox(height: 16),
                            Text(
                              'Could not start audio – tap to retry.\n$_error',
                              textAlign: TextAlign.center,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: PulseText.lcd.copyWith(
                                color: Pc.record,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
