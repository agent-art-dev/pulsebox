import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/pad_section.dart';
import '../widgets/common.dart';

/// The 16 pads: mode menu (Trigger … Pattern set, part mute / erase /
/// solo), ROLL (hold) and the step buttons (bar / octave / group), the
/// "● Rec notes" row (record what you play into the pattern + status line),
/// then the pads – 2 × 8 in wide tiles, 4 × 4 otherwise. Pads are at least
/// 56 px high wherever the tile allows it.
class PadsTile extends StatelessWidget {
  const PadsTile({super.key});

  /// From this width the pads use the 2 × 8 hardware layout.
  static const double eightColumns = 560;

  /// Height of the pad block for 4 × 4 pads at [width] (phone list).
  static double naturalHeight(double width) {
    final padW = (width - 3 * 8) / 4;
    final padH = (padW * 0.9).clamp(56.0, 96.0).toDouble();
    final narrow = width < 420;
    return _controlsHeight(narrow) + 8 + padH * 4 + 3 * 8;
  }

  /// Height of the rows above the pads (mode row(s) + rec row).
  static double _controlsHeight(bool narrow) =>
      44 + 8 + (narrow ? 44 + 8 : 0) + recRowHeight;

  /// Height of the "● Rec notes" row.
  static const double recRowHeight = 40;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final narrow = w < 420;
        final cols = w >= eightColumns ? 8 : 4;
        final modeRows = narrow
            ? const Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(
                    height: 44,
                    child: Row(
                      children: <Widget>[
                        Expanded(child: PadModeMenu()),
                        SizedBox(width: 6),
                        RollHoldButton(),
                        SizedBox(width: 6),
                        FillButton(),
                      ],
                    ),
                  ),
                  SizedBox(height: 8),
                  SizedBox(height: 44, child: StepButtons(compact: true)),
                ],
              )
            : const SizedBox(
                height: 44,
                child: Row(
                  children: <Widget>[
                    SizedBox(width: 176, child: PadModeMenu()),
                    SizedBox(width: 6),
                    RollHoldButton(),
                    SizedBox(width: 6),
                    FillButton(),
                    SizedBox(width: 6),
                    Expanded(child: StepButtons(compact: true)),
                  ],
                ),
              );
        final controls = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            modeRows,
            const SizedBox(height: 8),
            const SizedBox(
              height: recRowHeight,
              child: Row(
                children: <Widget>[
                  PadsRecButton(height: recRowHeight),
                  SizedBox(width: 10),
                  Expanded(child: PadsRecStatus()),
                ],
              ),
            ),
          ],
        );
        final pads = PadGrid(columns: cols, maxPadHeight: cols == 8 ? 120 : 110);
        if (!c.hasBoundedHeight) {
          final h = naturalHeight(w) - _controlsHeight(narrow) - 8;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[controls, const SizedBox(height: 8), SizedBox(height: h, child: pads)],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            controls,
            const SizedBox(height: 8),
            Expanded(child: Center(child: pads)),
          ],
        );
      },
    );
  }
}

/// "● Rec notes": records what you play (pads, keys, ribbon, knob motion)
/// into the current pattern as overdub. Stopped → playback starts with a
/// one-bar count-in (`TransportController.toggleTake`); pressing again
/// stops recording, the transport keeps playing. One undo step per take.
class PadsRecButton extends StatelessWidget {
  const PadsRecButton({super.key, this.height = 40, this.width = 132});

  final double height;
  final double width;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final t = gb.transport;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[t.recording, t.playing, t.countingIn]),
      builder: (context, _) {
        final rec = t.recording.value;
        final waiting = rec && (!t.playing.value || t.countingIn.value);
        return LampButton(
          key: const ValueKey<String>('pads-rec'),
          label: 'Rec notes',
          icon: Icons.fiber_manual_record_rounded,
          tooltip: rec
              ? 'Stop recording – playback keeps running (Shift+R)'
              : 'Record notes: what you play on the pads (and knob moves) is '
                    'written as steps into the part you play (Trigger mode: each pad '
                    'into its own part), as overdub. When stopped, '
                    'playback starts after a one-bar count-in. Shift+R',
          semanticLabel: rec
              ? (waiting ? 'Rec notes, count-in' : 'Rec notes, recording')
              : 'Rec notes',
          lit: rec,
          filled: rec && !waiting,
          blink: waiting,
          color: Pc.record,
          height: height,
          width: width,
          onPressed: () {
            if (gb.needsAudioUnlock) {
              unawaited(gb.unlockAudio().catchError((Object _) {}));
            }
            t.toggleTake();
          },
        );
      },
    );
  }
}

/// Status line next to "● Rec notes": what playing does now ("Count-in 3…",
/// "● Recording into 03 Bass – play pads or turn knobs", motion recording).
class PadsRecStatus extends StatelessWidget {
  const PadsRecStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final t = gb.transport;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        t.recording,
        t.playing,
        t.countingIn,
        t.countInBeats,
        gb.slices.selectedPart,
        gb.slices.partNames,
        gb.performance,
        gb.motion.recordingLanes,
        gb.motion.recordingMfx,
        gb.live.takeNotes,
      ]),
      builder: (context, _) {
        final (text, hot) = _text(gb);
        return Text(
          text,
          key: const ValueKey<String>('pads-rec-status'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: PulseText.muted.copyWith(
            fontSize: 12,
            color: hot ? Pc.record : Pc.textMuted,
            fontWeight: hot ? FontWeight.w600 : null,
          ),
        );
      },
    );
  }

  static (String, bool) _text(Groovebox gb) {
    final t = gb.transport;
    final part = gb.slices.selectedPart.value;
    final names = gb.slices.partNames.value;
    final name = '${pad2(part + 1)} ${part < names.length ? names[part] : ''}'.trim();
    // Trigger mode: every pad plays (and records into) its own part.
    final trigger = gb.performance.padMode == PadMode.trigger;
    final target = trigger ? "each pad's own part" : name;
    if (!t.recording.value) {
      return (
        trigger
            ? 'Tap ● Rec notes – each pad records into its own part'
            : 'Tap ● Rec notes to record what you play into $name',
        false,
      );
    }
    if (t.countingIn.value) {
      final beats = t.countInBeats.value;
      final count = beats > 0 ? 'Count-in $beats…' : 'Count-in…';
      return ('$count then recording into $target', true);
    }
    if (!t.playing.value) {
      return ('Rec armed – press ▶ to record into $target', true);
    }
    final motion = gb.motion.recordingLanes.value.isNotEmpty || gb.motion.recordingMfx.value;
    final n = gb.live.takeNotes.value;
    final into = n == 0 ? target : name;
    final what = n == 0
        ? 'play pads or turn knobs'
        : '$n note${n == 1 ? '' : 's'} recorded';
    return (
      '● Recording into $into – $what'
          '${motion ? ' · knob motion recording' : ''}',
      true,
    );
  }
}

/// Pad mode chooser (Trigger … Pattern set + part mute / erase / solo).
class PadModeMenu extends StatelessWidget {
  const PadModeMenu({super.key});

  @override
  Widget build(BuildContext context) {
    final perf = SessionScope.of(context).performance;
    return ListenableBuilder(
      listenable: perf,
      builder: (context, _) {
        final override = perf.partMute || perf.partErase || perf.partSolo;
        final color = override ? Pc.record : Pc.accent;
        return PopupMenuButton<int>(
          key: const ValueKey<String>('pad-mode-menu'),
          tooltip: 'Pad mode',
          onSelected: (v) {
            if (v < PadMode.values.length) {
              perf.setPadMode(PadMode.values[v]);
            } else if (v == PadMode.values.length) {
              perf.togglePartMute();
            } else if (v == PadMode.values.length + 1) {
              perf.togglePartErase();
            } else {
              perf.togglePartSolo();
            }
          },
          itemBuilder: (context) => <PopupMenuEntry<int>>[
            for (final m in PadMode.values)
              CheckedPopupMenuItem<int>(
                key: ValueKey<String>('mode-${m.name}'),
                value: m.index,
                checked: perf.padMode == m &&
                    !perf.partMute &&
                    !perf.partErase &&
                    !perf.partSolo,
                child: Text(_title(m.label)),
              ),
            const PopupMenuDivider(),
            CheckedPopupMenuItem<int>(
              key: const ValueKey<String>('mode-part-mute'),
              value: PadMode.values.length,
              checked: perf.partMute,
              child: const Text('Part mute'),
            ),
            CheckedPopupMenuItem<int>(
              key: const ValueKey<String>('mode-part-erase'),
              value: PadMode.values.length + 1,
              checked: perf.partErase,
              child: const Text('Part erase'),
            ),
            CheckedPopupMenuItem<int>(
              key: const ValueKey<String>('mode-part-solo'),
              value: PadMode.values.length + 2,
              checked: perf.partSolo,
              child: const Text('Part solo'),
            ),
          ],
          child: AnimatedContainer(
            duration: PulseTheme.motion,
            height: 44,
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              color: Color.alphaBlend(color.withValues(alpha: 0.14), Pc.panelRaised),
              borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  override ? Icons.block_rounded : Icons.grid_view_rounded,
                  size: 18,
                  color: color,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _title(perf.effectiveModeLabel),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PulseText.button.copyWith(color: Pc.text),
                  ),
                ),
                Icon(Icons.arrow_drop_down_rounded, color: Pc.textMuted),
              ],
            ),
          ),
        );
      },
    );
  }

  /// "PART MUTE" → "Part mute".
  static String _title(String s) {
    if (s.isEmpty) return s;
    final lower = s.toLowerCase();
    return lower[0].toUpperCase() + lower.substring(1);
  }
}

/// ROLL: hold = manual roll of the selected part (written into the roll
/// lane while recording).
class RollHoldButton extends StatefulWidget {
  const RollHoldButton({super.key, this.width = 64, this.height = 44});

  final double width;
  final double height;

  @override
  State<RollHoldButton> createState() => _RollHoldButtonState();
}

class _RollHoldButtonState extends State<RollHoldButton> {
  int? _part;
  PerformanceController? _perf;

  void _down() {
    final gb = SessionScope.of(context);
    _perf = gb.performance;
    final p = gb.partEditor.partIndex;
    _part = p;
    gb.performance.rollHold(p, true);
    setState(() {});
  }

  void _up() {
    final p = _part;
    if (p == null) return;
    _part = null;
    _perf?.rollHold(p, false);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    final p = _part;
    if (p != null) _perf?.rollHold(p, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final held = _part != null;
    return Tooltip(
      triggerMode: TooltipTriggerMode.manual,
      message: 'Hold to roll the selected part',
      child: Semantics(
        button: true,
        label: 'Roll (hold)',
        child: Listener(
          key: const ValueKey<String>('btn-roll'),
          onPointerDown: (_) => _down(),
          onPointerUp: (_) => _up(),
          onPointerCancel: (_) => _up(),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 60),
            width: widget.width,
            height: widget.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: held ? Pc.accent : Pc.panelRaised,
              borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
            ),
            child: Text(
              'Roll',
              style: PulseText.button.copyWith(
                color: held ? Pc.onAccent : Pc.text,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// FILL: steps with the FILL condition play while it is on (!FILL steps
/// rest). Hold = momentary; a short tap latches / unlatches.
class FillButton extends StatefulWidget {
  const FillButton({super.key, this.width = 56, this.height = 44});

  final double width;
  final double height;

  @override
  State<FillButton> createState() => _FillButtonState();
}

class _FillButtonState extends State<FillButton> {
  DateTime? _down;
  bool _wasOn = false;
  PerformanceController? _perf;

  void _press() {
    final perf = SessionScope.of(context).performance;
    _perf = perf;
    _down = DateTime.now();
    _wasOn = perf.fill.value;
    perf.setFill(true);
  }

  void _release() {
    final perf = _perf;
    final down = _down;
    if (perf == null || down == null) return;
    _down = null;
    final tap = DateTime.now().difference(down) < const Duration(milliseconds: 250);
    // tap: toggle the latch; hold: momentary (off on release)
    perf.setFill(tap ? !_wasOn : false);
  }

  @override
  Widget build(BuildContext context) {
    final perf = SessionScope.of(context).performance;
    return ValueListenableBuilder<bool>(
      valueListenable: perf.fill,
      builder: (context, on, _) => Tooltip(
        message: 'FILL: hold for a fill, tap to latch. Steps with the FILL '
            'condition play, !FILL steps rest',
        child: Semantics(
          button: true,
          toggled: on,
          label: 'Fill',
          child: Listener(
            key: const ValueKey<String>('btn-fill'),
            onPointerDown: (_) => _press(),
            onPointerUp: (_) => _release(),
            onPointerCancel: (_) => _release(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 60),
              width: widget.width,
              height: widget.height,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? Pc.accent : Pc.panelRaised,
                borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
              ),
              child: Text(
                'Fill',
                style: PulseText.button.copyWith(color: on ? Pc.onAccent : Pc.text),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
