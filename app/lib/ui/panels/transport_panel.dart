import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';

/// PLAY / (PAUSE) / STOP / TAP buttons. (Note recording lives in the Pads
/// tile: "● Rec notes", `PadsRecButton`.)
class TransportButtons extends StatelessWidget {
  const TransportButtons({
    super.key,
    this.height = 48,
    this.compact = false,
    this.showPause = false,
    this.showTap = true,
    this.buttonWidth,
    this.gap = 6,
  });

  final double height;

  /// Icon-only buttons.
  final bool compact;

  /// Separate PAUSE button (else long-press PLAY pauses).
  final bool showPause;
  final bool showTap;

  /// Width of each icon button (default 56 compact / 72 labelled).
  final double? buttonWidth;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final t = gb.transport;
    final w = buttonWidth ?? (compact ? 56.0 : 72.0);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[t.playing, t.paused]),
          builder: (context, _) {
            RebuildStats.hit('btn-play');
            final paused = t.paused.value;
            final playing = t.playing.value && !paused;
            return LampButton(
              key: const ValueKey<String>('btn-play'),
              label: compact ? '' : (paused ? 'Resume' : 'Play'),
              icon: Icons.play_arrow_rounded,
              tooltip: paused
                  ? 'Resume (Space) · long-press: pause'
                  : 'Play (Space) · long-press: pause',
              semanticLabel: paused ? 'Resume' : 'Play',
              lit: playing || paused,
              filled: playing,
              lamp: paused,
              blink: paused,
              color: Pc.play,
              height: height,
              width: w,
              onPressed: () => unawaitedPlay(gb),
              onLongPress: t.togglePause,
            );
          },
        ),
        if (showPause) ...<Widget>[
          SizedBox(width: gap),
          PauseButton(height: height, width: w),
        ],
        SizedBox(width: gap),
        LampButton(
          key: const ValueKey<String>('btn-stop'),
          label: compact ? '' : 'Stop',
          icon: Icons.stop_rounded,
          tooltip: 'Stop (Space)',
          semanticLabel: 'Stop',
          lamp: false,
          height: height,
          width: w,
          onPressed: t.stop,
        ),
        if (showTap) ...<Widget>[
          SizedBox(width: gap),
          const TapTempoButton(),
        ],
      ],
    );
  }
}

/// TAP tempo.
class TapTempoButton extends StatelessWidget {
  const TapTempoButton({super.key, this.height = 44, this.width = 52});

  final double height;
  final double width;

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    final ui = UiScope.of(context);
    return LampButton(
      key: const ValueKey<String>('btn-tap'),
      label: 'Tap',
      tooltip: 'Tap tempo',
      lamp: false,
      height: height,
      width: width,
      onPressed: () {
        final v = t.tapTempo();
        if (v != null) {
          ui.touched('Tempo', '${t.bpm.toStringAsFixed(1)} BPM');
        }
      },
    );
  }
}

/// Starts playback (or resumes after PAUSE), unlocking web audio first if
/// needed (called from a tap).
void unawaitedPlay(Groovebox gb) {
  if (gb.needsAudioUnlock) {
    unawaited(gb.unlockAudio().catchError((Object _) {}));
  }
  final t = gb.transport;
  t.isPaused ? t.resume() : t.play();
}

/// PAUSE / RESUME (lit while paused).
class PauseButton extends StatelessWidget {
  const PauseButton({super.key, this.height = 48, this.width = 56});

  final double height;
  final double width;

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    return ValueListenableBuilder<bool>(
      valueListenable: t.paused,
      builder: (context, paused, _) => LampButton(
        key: const ValueKey<String>('btn-pause'),
        label: '',
        icon: Icons.pause_rounded,
        tooltip: paused ? 'Resume' : 'Pause',
        semanticLabel: paused ? 'Resume' : 'Pause',
        lit: paused,
        lamp: false,
        color: Pc.play,
        height: height,
        width: width,
        onPressed: t.togglePause,
      ),
    );
  }
}

/// TEMPO LOCK: keeps the tempo across pattern changes.
class TempoLockButton extends StatelessWidget {
  const TempoLockButton({super.key, this.height = 44});

  final double height;

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    return Select<bool>(
      listenable: t,
      select: () => t.tempoLock,
      builder: (context, on, _) => LampButton(
        key: const ValueKey<String>('btn-tempo-lock'),
        label: 'Tempo lock',
        icon: on ? Icons.lock_rounded : Icons.lock_open_rounded,
        lit: on,
        color: Pc.info,
        height: height,
        tooltip: 'Tempo lock: keep the tempo when patterns change',
        onPressed: () => t.setTempoLock(!on),
      ),
    );
  }
}

/// Small lock toggle next to the tempo display.
class TempoLockToggle extends StatelessWidget {
  const TempoLockToggle({super.key, this.size = 44});

  final double size;

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    return Select<bool>(
      listenable: t,
      debugLabel: 'bpm-lock',
      select: () => t.tempoLock,
      builder: (context, on, _) => SizedBox(
        width: size,
        height: size,
        child: IconButton(
          key: const ValueKey<String>('btn-bpm-lock'),
          tooltip: on ? 'Tempo locked (tap to unlock)' : 'Lock tempo',
          isSelected: on,
          padding: EdgeInsets.zero,
          onPressed: () => t.setTempoLock(!on),
          icon: Icon(
            on ? Icons.lock_rounded : Icons.lock_open_rounded,
            size: 20,
            color: on ? Pc.info : Pc.textMuted,
          ),
        ),
      ),
    );
  }
}

/// AUTO BPM: scans the audio input for the tempo; tap the result to use it.
class AutoBpmButton extends StatelessWidget {
  const AutoBpmButton({super.key, this.height = 44});

  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final t = gb.transport;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[t.bpmScanState, t.bpmScanResult]),
      builder: (context, _) {
        final st = t.bpmScanState.value;
        final r = t.bpmScanResult.value;
        final String label;
        VoidCallback onPressed;
        switch (st) {
          case BpmScanState.scanning:
            label = 'Listening…';
            onPressed = t.cancelBpmScan;
          case BpmScanState.done when r != null:
            label = 'Use ${r.toStringAsFixed(1)} BPM';
            onPressed = () {
              final v = t.acceptBpmScan();
              if (v != null) {
                UiScope.of(context).touched('Tempo', '${v.toStringAsFixed(1)} BPM');
              }
            };
          case BpmScanState.failed:
          case BpmScanState.done:
            label = 'Auto BPM: no tempo';
            onPressed = () => unawaited(_start(gb));
          case BpmScanState.idle:
            label = 'Auto BPM';
            onPressed = () => unawaited(_start(gb));
        }
        return LampButton(
          key: const ValueKey<String>('btn-auto-bpm'),
          label: label,
          icon: Icons.hearing_rounded,
          lit: st == BpmScanState.scanning || st == BpmScanState.done,
          blink: st == BpmScanState.scanning ||
              (st == BpmScanState.done && r != null),
          color: Pc.info,
          height: height,
          tooltip: 'Detect the tempo from the audio input',
          onPressed: onPressed,
          onLongPress: st == BpmScanState.idle ? null : t.cancelBpmScan,
        );
      },
    );
  }

  static Future<void> _start(Groovebox gb) async {
    if (gb.needsAudioUnlock) {
      unawaited(gb.unlockAudio().catchError((Object _) {}));
    }
    final ok = await gb.transport.startBpmScan();
    if (!ok) gb.session.message.value = 'Audio input not available';
  }
}

/// TRANSPOSE −/+ (synth parts, live, not saved; ±24).
class TransposeControl extends StatelessWidget {
  const TransposeControl({super.key, this.height = 44});

  final double height;

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    return ValueListenableBuilder<int>(
      valueListenable: t.transpose,
      builder: (context, v, _) => ValueStepper(
        key: const ValueKey<String>('transpose'),
        label: 'TRANSPOSE',
        value: v == 0 ? '0' : (v > 0 ? '+$v' : '$v'),
        height: height,
        valueColor: v == 0 ? Pc.text : Pc.info,
        onPrevious: v > -24 ? () => t.setTranspose(v - 1) : null,
        onNext: v < 24 ? () => t.setTranspose(v + 1) : null,
        onTap: v == 0 ? null : () => t.setTranspose(0),
      ),
    );
  }
}

/// Tempo display: drag vertically / scroll to change, tap to type.
///
/// While dragging, the display shows its own local value and only this
/// leaf rebuilds; the tempo is sent through the transport per update.
class BpmControl extends StatefulWidget {
  const BpmControl({super.key, this.height = 48, this.width = 96});

  final double height;
  final double width;

  @override
  State<BpmControl> createState() => _BpmControlState();
}

class _BpmControlState extends State<BpmControl> {
  double? _drag;

  void _set(TransportController t, PulseUiState ui, double v) {
    final r = (v.clamp(20.0, 300.0) * 10).roundToDouble() / 10;
    bpmGestureUpdate(t, r);
    ui.touched('Tempo', '${r.toStringAsFixed(1)} BPM');
  }

  void _discrete(TransportController t, PulseUiState ui, double v) {
    bpmGestureBegin(t);
    _set(t, ui, v);
    bpmGestureEnd(t);
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final t = gb.transport;
    final bpmSlice = gb.session.slices.bpm;
    return Select<double>(
      listenable: bpmSlice,
      debugLabel: 'bpm',
      select: () => bpmSlice.value,
      builder: (context, modelBpm, _) {
        final bpm = _drag == null
            ? modelBpm
            : (_drag!.clamp(20.0, 300.0) * 10).roundToDouble() / 10;
        final dragging = _drag != null;
        return Semantics(
          slider: true,
          label: 'Tempo',
          value: '${bpm.toStringAsFixed(1)} BPM',
          increasedValue: '${(bpm + 1).toStringAsFixed(1)} BPM',
          decreasedValue: '${(bpm - 1).toStringAsFixed(1)} BPM',
          onIncrease: () => _discrete(t, ui, bpm + 1),
          onDecrease: () => _discrete(t, ui, bpm - 1),
          excludeSemantics: true,
          child: Listener(
            onPointerSignal: (e) {
              if (e is! PointerScrollEvent) return;
              GestureBinding.instance.pointerSignalResolver.register(e, (ev) {
                if (ev is! PointerScrollEvent) return;
                final fine = HardwareKeyboard.instance.isShiftPressed;
                _discrete(t, ui, t.bpm - ev.scrollDelta.dy.sign * (fine ? 0.1 : 1));
              });
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (_) {
                bpmGestureBegin(t);
                setState(() => _drag = t.bpm);
              },
              onVerticalDragUpdate: (d) {
                final fine = HardwareKeyboard.instance.isShiftPressed;
                final next = (_drag ?? t.bpm) - d.delta.dy * (fine ? 0.02 : 0.25);
                setState(() => _drag = next.clamp(20.0, 300.0).toDouble());
                _set(t, ui, _drag!);
              },
              onVerticalDragEnd: (_) {
                setState(() => _drag = null);
                bpmGestureEnd(t);
              },
              onVerticalDragCancel: () {
                if (_drag == null) return;
                setState(() => _drag = null);
                bpmGestureEnd(t);
              },
              onTap: () async {
                final s = await showTextInputDialog(
                  context,
                  title: 'Tempo',
                  initial: bpm.toStringAsFixed(1),
                  label: 'BPM (20–300)',
                );
                final v = double.tryParse(s ?? '');
                if (v != null) _discrete(t, ui, v);
              },
              child: Tooltip(
                message: 'Slide the bar · drag the number up/down or scroll · tap to type',
                child: AnimatedContainer(
                  duration: PulseTheme.motion,
                  height: widget.height,
                  width: widget.width,
                  decoration: BoxDecoration(
                    color: dragging
                        ? Color.alphaBlend(
                            Pc.accent.withValues(alpha: 0.14),
                            Pc.panelRaised,
                          )
                        : Pc.panelRaised,
                    borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
                  ),
                  padding: const EdgeInsets.fromLTRB(8, 5, 8, 2),
                  child: Column(
                    children: <Widget>[
                      _BpmSlider(
                        value: bpm,
                        active: dragging,
                        onStart: (v) {
                          bpmGestureBegin(t);
                          setState(() => _drag = v);
                          _set(t, ui, v.roundToDouble());
                        },
                        onUpdate: (v) {
                          setState(() => _drag = v.roundToDouble());
                          _set(t, ui, v.roundToDouble());
                        },
                        onEnd: () {
                          if (_drag == null) return;
                          setState(() => _drag = null);
                          bpmGestureEnd(t);
                        },
                      ),
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: <Widget>[
                              Text(
                                bpm.toStringAsFixed(1),
                                key: const ValueKey<String>('bpm-text'),
                                style: PulseText.mono.copyWith(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text('BPM', style: PulseText.caption.copyWith(fontSize: 10)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Slim horizontal tempo slider (20–300 BPM) on top of the tempo display.
/// Owns horizontal drags and taps on its strip, so the number below keeps
/// vertical drag / tap-to-type.
class _BpmSlider extends StatelessWidget {
  const _BpmSlider({
    required this.value,
    required this.active,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  static const double min = 20;
  static const double max = 300;

  final double value;
  final bool active;
  final ValueChanged<double> onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth.isFinite && c.maxWidth > 0 ? c.maxWidth : 1.0;
        double at(double dx) => (min + (dx / w).clamp(0.0, 1.0) * (max - min));
        return GestureDetector(
          key: const ValueKey<String>('bpm-slider'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (d) => onStart(at(d.localPosition.dx)),
          onHorizontalDragUpdate: (d) => onUpdate(at(d.localPosition.dx)),
          onHorizontalDragEnd: (_) => onEnd(),
          onHorizontalDragCancel: onEnd,
          onTapDown: (d) => onStart(at(d.localPosition.dx)),
          onTapUp: (_) => onEnd(),
          onTapCancel: onEnd,
          child: SizedBox(
            height: 12,
            width: double.infinity,
            child: CustomPaint(
              painter: _BpmSliderPainter(
                t: ((value - min) / (max - min)).clamp(0.0, 1.0),
                track: Pc.text.withValues(alpha: 0.14),
                fill: Pc.accent,
                active: active,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BpmSliderPainter extends CustomPainter {
  _BpmSliderPainter({
    required this.t,
    required this.track,
    required this.fill,
    required this.active,
  });

  final double t;
  final Color track;
  final Color fill;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    const h = 3.0;
    final r = Radius.circular(h / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, y - h / 2, size.width, h), r),
      Paint()..color = track,
    );
    final x = size.width * t;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, y - h / 2, x, h), r),
      Paint()..color = fill,
    );
    canvas.drawCircle(Offset(x, y), active ? 5.5 : 4.5, Paint()..color = fill);
  }

  @override
  bool shouldRepaint(_BpmSliderPainter old) =>
      old.t != t || old.active != active || old.fill != fill || old.track != track;
}

// Tempo gestures (BPM drag). See docs/CONTROLLER_API.md §17.
void bpmGestureBegin(TransportController t) => t.beginBpmGesture();
void bpmGestureUpdate(TransportController t, double bpm) => t.setBpm(bpm);
void bpmGestureEnd(TransportController t) => t.endBpmGesture();

/// UNDO / REDO buttons with the undo label as tooltip.
class UndoRedoButtons extends StatelessWidget {
  const UndoRedoButtons({super.key, this.showRedo = true});

  final bool showRedo;

  @override
  Widget build(BuildContext context) {
    final t = SessionScope.of(context).transport;
    final undo = SessionScope.of(context).session.slices.undo;
    return Select<(bool, bool, String?, String?)>(
      listenable: undo,
      debugLabel: 'undo-redo',
      select: () {
        final u = undo.value;
        return (u.canUndo, u.canRedo, u.undoLabel, u.redoLabel);
      },
      builder: (context, _, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            key: const ValueKey<String>('btn-undo'),
            tooltip: t.canUndo
                ? 'Undo: ${t.undoLabel ?? ''} (Ctrl+Z)'
                : 'Nothing to undo',
            onPressed: t.canUndo ? t.undo : null,
            icon: const Icon(Icons.undo_rounded),
          ),
          if (showRedo)
            IconButton(
              key: const ValueKey<String>('btn-redo'),
              tooltip: t.canRedo
                  ? 'Redo: ${t.redoLabel ?? ''} (Ctrl+Shift+Z)'
                  : 'Nothing to redo',
              onPressed: t.canRedo ? t.redo : null,
              icon: const Icon(Icons.redo_rounded),
            ),
        ],
      ),
    );
  }
}

/// Latching SHIFT (PITCH → GLIDE).
class ShiftButton extends StatelessWidget {
  const ShiftButton({super.key, this.height = 44});

  final double height;

  @override
  Widget build(BuildContext context) {
    final ui = UiScope.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: ui.shift,
      builder: (context, on, _) => LampButton(
        key: const ValueKey<String>('btn-shift'),
        label: 'Shift',
        lit: on,
        color: Pc.info,
        height: height,
        tooltip: 'Shift: PITCH knob edits GLIDE',
        onPressed: () => ui.shift.value = !on,
      ),
    );
  }
}
