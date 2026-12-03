import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../pages/step_edit_sheet.dart';
import '../widgets/common.dart';
import '../widgets/pad_button.dart';
import '../widgets/param_controls.dart' show confirm;

/// Pad mode buttons (TRIGGER … PATTERN SET) plus PART MUTE / PART ERASE.
class PadModeButtons extends StatelessWidget {
  const PadModeButtons({super.key, this.rows = 1});

  /// 1 = one row of 8; 2 = two rows of 4 (phones).
  final int rows;

  static String _short(PadMode m) => switch (m) {
    PadMode.trigger => 'TRIGGER',
    PadMode.sequencer => 'SEQ',
    PadMode.keyboard => 'KEYBOARD',
    PadMode.chord => 'CHORD',
    PadMode.stepJump => 'STEP JUMP',
    PadMode.patternSet => 'PTN SET',
  };

  @override
  Widget build(BuildContext context) {
    final perf = SessionScope.of(context).performance;
    return ListenableBuilder(
      listenable: perf,
      builder: (context, _) {
        final override = perf.partMute || perf.partErase;
        final buttons = <Widget>[
          for (final m in PadMode.values)
            LampButton(
              key: ValueKey<String>('mode-${m.name}'),
              label: rows > 1 ? _short(m) : m.label,
              semanticLabel: 'Pad mode ${m.label}',
              lit: perf.padMode == m,
              dimmed: override && perf.padMode == m,
              onPressed: () => perf.setPadMode(m),
            ),
          LampButton(
            key: const ValueKey<String>('mode-part-mute'),
            label: 'PART MUTE',
            lit: perf.partMute,
            color: Pc.record,
            onPressed: perf.togglePartMute,
          ),
          LampButton(
            key: const ValueKey<String>('mode-part-erase'),
            label: 'PART ERASE',
            lit: perf.partErase,
            color: Pc.record,
            onPressed: perf.togglePartErase,
          ),
        ];
        Widget row(List<Widget> items) => Row(
          children: <Widget>[
            for (var i = 0; i < items.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: 4),
              Expanded(child: items[i]),
            ],
          ],
        );
        if (rows <= 1) return row(buttons);
        return Column(
          children: <Widget>[
            row(buttons.sublist(0, 4)),
            const SizedBox(height: 4),
            row(buttons.sublist(4)),
          ],
        );
      },
    );
  }
}

/// Step buttons 1–4: bar (Sequencer / Step Jump / Trigger), octave
/// (Keyboard / Chord) or pattern-set group A–D (Pattern Set).
class StepButtons extends StatelessWidget {
  const StepButtons({super.key, this.compact = false});

  /// Only the four step buttons (no caption / FOLLOW / octave arrows).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final perf = gb.performance;
    final seq = gb.sequencer;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[perf, seq]),
      builder: (context, _) {
        final mode = perf.padMode;
        final buttons = <Widget>[];
        String caption;
        switch (mode) {
          case PadMode.keyboard:
          case PadMode.chord:
            caption = 'OCTAVE';
            const octs = <int>[-1, 0, 1, 2];
            if (!compact) {
              buttons.add(
              _SmallIcon(
                icon: Icons.keyboard_arrow_down_rounded,
                tooltip: 'Octave down',
                onPressed: perf.octave > -3 ? perf.octaveDown : null,
              ),
            );
            }
            for (final o in octs) {
              buttons.add(
                LampButton(
                  key: ValueKey<String>('step-btn-${octs.indexOf(o)}'),
                  label: o > 0 ? '+$o' : '$o',
                  semanticLabel: 'Octave $o',
                  lit: perf.octave == o,
                  onPressed: () => perf.setOctave(o),
                ),
              );
            }
            if (!compact) {
              buttons.add(
              _SmallIcon(
                icon: Icons.keyboard_arrow_up_rounded,
                tooltip: 'Octave up',
                onPressed: perf.octave < 3 ? perf.octaveUp : null,
              ),
            );
            }
          case PadMode.patternSet:
            caption = 'GROUP';
            for (var g = 0; g < Project.patternSetGroups; g++) {
              buttons.add(
                LampButton(
                  key: ValueKey<String>('step-btn-$g'),
                  label: String.fromCharCode(65 + g),
                  semanticLabel: 'Pattern set group ${String.fromCharCode(65 + g)}',
                  lit: perf.patternSetGroup == g,
                  onPressed: () => perf.setPatternSetGroup(g),
                ),
              );
            }
          case PadMode.trigger:
          case PadMode.sequencer:
          case PadMode.stepJump:
            caption = 'BAR';
            for (var b = 0; b < PeConst.maxBars; b++) {
              buttons.add(
                _BarButton(
                  key: ValueKey<String>('step-btn-$b'),
                  bar: b,
                  selected: seq.selectedBar == b,
                  enabled: b < seq.lengthBars,
                  playhead: seq.playhead,
                  onPressed: () => b < seq.lengthBars
                      ? seq.selectBar(b)
                      : unawaited(_extendTo(context, gb, b + 1)),
                  onLongPress: () => unawaited(_lengthMenu(context, gb, b + 1)),
                ),
              );
            }
            if (!compact) {
              buttons.add(
              LampButton(
                key: const ValueKey<String>('btn-follow'),
                label: 'FOLLOW',
                lit: seq.followPlayhead,
                tooltip: 'Show the playing bar',
                onPressed: () => seq.followPlayhead = !seq.followPlayhead,
              ),
            );
            }
        }
        return Row(
          children: <Widget>[
            if (!compact) SizedBox(
              width: 54,
              child: Text(
                caption,
                style: TextStyle(
                  color: Pc.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
            ),
            for (var i = 0; i < buttons.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: 4),
              buttons[i] is _SmallIcon
                  ? buttons[i]
                  : Expanded(child: buttons[i]),
            ],
          ],
        );
      },
    );
  }
}

/// Tap on a dimmed bar: extend the pattern to [bars] – repeating the
/// existing bars (default) or with empty bars – and show the new bar.
Future<void> _extendTo(BuildContext context, Groovebox gb, int bars) async {
  final cur = gb.sequencer.lengthBars;
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey<String>('extend-dialog'),
      title: Text('Extend to $bars bars?'),
      content: Text(
        'The pattern is $cur bar${cur == 1 ? '' : 's'} long. '
        '“Repeat” fills the new bars of every part with the existing loop '
        '(notes and motion), so you can vary it bar by bar. '
        '“Empty” only makes the pattern longer.',
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const ValueKey<String>('extend-empty'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Empty'),
        ),
        FilledButton(
          key: const ValueKey<String>('extend-repeat'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Repeat'),
        ),
      ],
    ),
  );
  if (r == null) return;
  gb.patterns.resizeBars(bars, repeat: r);
  gb.sequencer.selectBar(bars - 1);
}

/// Long-press on a bar: set the pattern length to [bars] (extend or
/// shorten).
Future<void> _lengthMenu(BuildContext context, Groovebox gb, int bars) async {
  final cur = gb.sequencer.lengthBars;
  if (bars > cur) return _extendTo(context, gb, bars);
  if (bars == cur) return;
  final ok = await confirm(
    context,
    title: 'Shorten to $bars bar${bars == 1 ? '' : 's'}?',
    message: 'Bars ${bars + 1}–$cur stop playing. Their steps are kept '
        '(hidden) and come back when you extend again.',
    action: 'Shorten',
  );
  if (ok) gb.patterns.resizeBars(bars);
}

class _SmallIcon extends StatelessWidget {
  const _SmallIcon({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon),
  );
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    super.key,
    required this.bar,
    required this.selected,
    required this.enabled,
    required this.playhead,
    required this.onPressed,
    this.onLongPress,
  });

  final int bar;
  final bool selected;
  final bool enabled;
  final ValueListenable<int> playhead;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return _Select<int, bool>(
      listenable: playhead,
      select: (step) => step >= 0 && step ~/ PeConst.stepsPerBar == bar,
      builder: (context, playing) => LampButton(
        label: '${bar + 1}',
        semanticLabel: enabled
            ? 'Bar ${bar + 1}${playing ? ', playing' : ''}'
            : 'Bar ${bar + 1}, extend pattern',
        tooltip: enabled
            ? 'Bar ${bar + 1} – long-press to change the pattern length'
            : 'Extend the pattern to ${bar + 1} bars',
        lit: selected,
        filled: true,
        dimmed: !enabled,
        icon: playing ? Icons.play_arrow_rounded : null,
        onPressed: onPressed,
        onLongPress: onLongPress,
      ),
    );
  }
}

/// Rebuilds only when `select(listenable.value)` changes.
class _Select<T, S> extends StatefulWidget {
  const _Select({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
  });

  final ValueListenable<T> listenable;
  final S Function(T value) select;
  final Widget Function(BuildContext context, S selected) builder;

  @override
  State<_Select<T, S>> createState() => _SelectState<T, S>();
}

class _SelectState<T, S> extends State<_Select<T, S>> {
  late S _value = widget.select(widget.listenable.value);

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_changed);
  }

  @override
  void didUpdateWidget(_Select<T, S> old) {
    super.didUpdateWidget(old);
    if (!identical(old.listenable, widget.listenable)) {
      old.listenable.removeListener(_changed);
      widget.listenable.addListener(_changed);
    }
    _value = widget.select(widget.listenable.value);
  }

  void _changed() {
    final v = widget.select(widget.listenable.value);
    if (v != _value) setState(() => _value = v);
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}

/// The 16 trigger pads ([columns] = 8 → 2×8 hardware layout, 4 → 4×4).
class PadGrid extends StatelessWidget {
  const PadGrid({super.key, this.columns = 8, this.maxPadHeight = 96});

  final int columns;
  final double maxPadHeight;

  @override
  Widget build(BuildContext context) {
    const gap = 8.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final padW = (w - gap * (columns - 1)) / columns;
        final rows = (16 / columns).ceil();
        // Large pads (≥ 56 px) wherever the space allows it.
        var padH = (padW * 0.9).clamp(56.0, maxPadHeight).toDouble();
        if (constraints.hasBoundedHeight) {
          final fit = (constraints.maxHeight - gap * (rows - 1)) / rows;
          // Never overflow the tile: on very short tiles (phone landscape)
          // pads shrink below the guideline rather than clipping.
          if (fit < padH) padH = fit.clamp(24.0, maxPadHeight).toDouble();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (var r = 0; r < rows; r++) ...<Widget>[
              if (r > 0) const SizedBox(height: gap),
              SizedBox(
                height: padH,
                child: Row(
                  children: <Widget>[
                    for (var c = 0; c < columns; c++) ...<Widget>[
                      if (c > 0) const SizedBox(width: gap),
                      Expanded(
                        child: _Pad(
                          key: ValueKey<String>('pad-${r * columns + c}'),
                          index: r * columns + c,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _Pad extends StatelessWidget {
  const _Pad({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final perf = gb.performance;
    final seq = gb.sequencer;
    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[perf, perf.heldPads, seq]),
        builder: (context, _) {
          final s = perf.padState(index);
          final mode = perf.padMode;
          final override = perf.partMute || perf.partErase;
          final part = gb.partEditor.partIndex;
          final Color color;
          if (perf.partErase) {
            color = Pc.record;
          } else if (perf.partMute || mode == PadMode.trigger) {
            color = Pc.part(index);
          } else if (mode == PadMode.patternSet) {
            color = Pc.accent;
          } else {
            color = Pc.part(part);
          }
          final tapMode =
              !override &&
              (mode == PadMode.sequencer || mode == PadMode.patternSet);
          final stepMode =
              !override &&
              (mode == PadMode.sequencer || mode == PadMode.stepJump);
          final semantic = switch (mode) {
            _ when perf.partMute =>
              'Mute part ${index + 1} ${s.label}${s.lit ? '' : ', muted'}',
            _ when perf.partErase => 'Erase part ${index + 1} ${s.label}',
            PadMode.sequencer =>
              'Step ${s.label}${s.lit ? ', on ${s.sublabel}' : ', off'}',
            PadMode.trigger => 'Pad ${index + 1}, part ${s.label}',
            PadMode.patternSet => 'Pattern set pad ${index + 1}, ${s.label}',
            PadMode.stepJump => 'Step jump ${s.label}',
            _ => 'Pad ${index + 1}, ${s.label} ${s.sublabel}',
          };

          Widget pad(bool playhead) => PadButton(
            label: s.label,
            sublabel: s.sublabel,
            badge: '${index + 1}',
            color: color,
            lit: s.lit,
            held: s.held,
            dimmed: s.dimmed,
            playhead: playhead,
            semanticLabel: semantic,
            indicator: mode == PadMode.trigger && !override
                ? PartLevelLed(
                    levels: gb.session.readouts.levels,
                    part: index,
                    color: color,
                  )
                : null,
            onDown: tapMode
                ? null
                : (v) => perf.padDown(index, velocity: v),
            onUp: tapMode ? null : () => perf.padUp(index),
            onTap: tapMode
                ? () {
                    perf.padDown(index);
                    perf.padUp(index);
                  }
                : null,
            onLongPress: !tapMode
                ? null
                : (mode == PadMode.sequencer
                      ? () {
                          if (context.mounted) {
                            unawaited(
                              showStepEditSheet(context, seq.stepOfPad(index)),
                            );
                          }
                        }
                      : () {
                          perf.assignPatternSetPad(index);
                          gb.session.message.value =
                              'Pattern ${pad3(gb.patterns.currentIndex + 1)} '
                              '→ set ${String.fromCharCode(65 + perf.patternSetGroup)}'
                              '${index + 1}';
                        }),
          );

          if (!stepMode) return pad(false);
          final step = seq.stepOfPad(index);
          return _Select<int, bool>(
            listenable: seq.playhead,
            select: (p) => p == step,
            builder: (context, on) => pad(on),
          );
        },
      ),
    );
  }
}
