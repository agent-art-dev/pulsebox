import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../pages/step_edit_sheet.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/select.dart';

/// Lanes of the Steps tile.
enum StepLane {
  notes('NOTES'),
  accentDrum('ACC DRUMS'),
  accentSynth('ACC SYNTH'),
  roll('ROLL');

  const StepLane(this.label);
  final String label;

  /// Accent group edited by this lane (null for notes / roll).
  AccentGroup? get accentGroup => switch (this) {
    StepLane.accentDrum => AccentGroup.drum,
    StepLane.accentSynth => AccentGroup.synth,
    _ => null,
  };

  /// One-line explanation shown under the lane tabs (UX v5 §5).
  String hint(String partName, int rollHits) => switch (this) {
    StepLane.notes =>
      'Notes of $partName: tap a step to set or clear it, long-press for notes, velocity and length',
    StepLane.accentDrum =>
      'Accent: marked steps play louder on every part of the drum accent group',
    StepLane.accentSynth =>
      'Accent: marked steps play louder on every part of the synth accent group',
    StepLane.roll =>
      'Roll: marked notes of $partName play as $rollHits fast repeats',
  };

  /// Short form for small 1×1 tiles.
  String get shortHint => switch (this) {
    StepLane.notes => 'Tap: on/off · hold: edit',
    StepLane.accentDrum || StepLane.accentSynth => 'Louder steps',
    StepLane.roll => 'Fast repeats',
  };
}

/// Colour of [lane] (notes use the part colour).
Color stepLaneColor(StepLane lane, int part) => switch (lane) {
  StepLane.notes => Pc.part(part),
  StepLane.accentDrum => Pc.lcdText,
  StepLane.accentSynth => Pc.agent,
  StepLane.roll => Pc.info,
};

/// The step sequence of the selected part (the same part as the Sound
/// tile: both follow `slices.selectedPart`; the header badge switches it).
///
/// * Lanes: NOTES (tap = step on/off, long-press = step edit; gates longer
///   than a step are drawn across the following cells; accented steps get
///   a bar on top, rolled steps a roll mark), ACC DRUMS / ACC SYNTH (accent
///   on/off + accent level) and ROLL (roll on that step). Every lane has its
///   own colour and an explanation line; accent / roll lanes show the part's
///   notes as faint dots so the grid never looks "empty".
/// * Wide tiles show every bar of the pattern (one row per bar).
/// * Narrow tiles (phones) show one bar as 2 × 8 large steps; swipe between
///   bars (synced with the bar buttons of the pads / FOLLOW).
/// * Steps past LAST STEP are dimmed; the playhead is a repaint-only overlay.
class StepsTile extends StatelessWidget {
  const StepsTile({super.key});

  /// Below this width the one-bar (swipe) view is used.
  static const double narrowWidth = 520;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sl = gb.slices;
    // The lane lives in the UI state: on phones the tile list is lazy and
    // this state is recreated when the tile scrolls out of view.
    final laneSel = UiScope.of(context).stepsLane;
    return LayoutBuilder(
      builder: (context, c) {
        final bounded = c.hasBoundedHeight;
        final narrow = c.maxWidth < StepsTile.narrowWidth || !bounded;
        return ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[sl.selectedPart, laneSel]),
          builder: (context, _) {
            final part = sl.selectedPart.value;
            final lane = StepLane.values[laneSel.value.clamp(0, StepLane.values.length - 1).toInt()];
            final lanes = PillTabs(
              key: const ValueKey<String>('step-lanes'),
              labels: <String>[for (final l in StepLane.values) l.label],
              selected: lane.index,
              keyPrefix: 'step-lane',
              color: stepLaneColor(lane, part),
              height: 36,
              onSelected: (i) => laneSel.value = i,
            );
            final hint = _LaneHint(
              key: ValueKey<(String, int, StepLane)>(('hint', part, lane)),
              lane: lane,
              part: part,
              // Phone list: room for two lines and an extra control row.
              stacked: !bounded,
              short: bounded && c.maxWidth < StepsTile.narrowWidth,
            );
            final grid = _LaneCells(
              key: ValueKey<(int, StepLane)>((part, lane)),
              part: part,
              lane: lane,
              narrow: narrow,
            );
            if (!bounded) {
              // Phone list: natural height (one bar, 2 × 8 cells + nav).
              final cell = ((c.maxWidth - 7 * 4) / 8).clamp(40.0, 56.0).toDouble();
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  lanes,
                  const SizedBox(height: 6),
                  hint,
                  const SizedBox(height: 6),
                  SizedBox(height: cell * 2 + 4 + 8 + 36, child: grid),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                lanes,
                const SizedBox(height: 4),
                hint,
                const SizedBox(height: 4),
                Expanded(child: grid),
              ],
            );
          },
        );
      },
    );
  }
}

/// Explanation line of a lane plus its controls: accent level (accent
/// lanes, with a "join" action when the part is not in that group) and the
/// roll hit count (roll lane).
class _LaneHint extends StatelessWidget {
  const _LaneHint({
    super.key,
    required this.lane,
    required this.part,
    required this.stacked,
    required this.short,
  });

  final StepLane lane;
  final int part;

  /// Two-line text with the controls in their own rows (phone list).
  final bool stacked;

  /// Short text (small 1×1 tiles).
  final bool short;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sl = gb.slices;
    final color = stepLaneColor(lane, part);
    return Select<(String, AccentGroup, int)>(
      listenable: Listenable.merge(<Listenable>[sl.partSound(part), sl.patternSettings]),
      debugLabel: 'steps-hint',
      select: () {
        final p = sl.partSound(part).value;
        return (p.name, p.accentGroup, sl.patternSettings.value.rollType);
      },
      builder: (context, st, _) {
        final (name, partGroup, rollHits) = st;
        final partLabel = '${pad2(part + 1)} $name';
        final group = lane.accentGroup;
        final text = short ? lane.shortHint : lane.hint(partLabel, rollHits);
        final notInGroup = group != null && partGroup != group;
        final label = Text(
          text,
          key: const ValueKey<String>('steps-lane-hint'),
          maxLines: stacked ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: Pc.textMuted, fontSize: 12, height: 1.25),
        );
        final dot = Container(
          width: 10,
          height: 10,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        );
        final join = notInGroup
            ? _JoinGroupButton(
                part: part,
                group: group,
                partLabel: partLabel,
                compact: short,
              )
            : null;
        final Widget control = switch (lane) {
          StepLane.accentDrum || StepLane.accentSynth => _AccentLevel(
            group: group!,
            color: color,
          ),
          StepLane.roll => _RollHits(hits: rollHits, color: color),
          StepLane.notes => _PartLengthButton(part: part, color: color),
        };
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(children: <Widget>[dot, Expanded(child: label)]),
              const SizedBox(height: 4),
              control,
              if (join != null) ...<Widget>[
                const SizedBox(height: 4),
                join,
              ],
            ],
          );
        }
        return SizedBox(
          height: 32,
          child: Row(
            children: <Widget>[
              dot,
              Expanded(child: label),
              if (join != null) join,
              SizedBox(
                  width: lane == StepLane.roll
                      ? 96
                      : lane == StepLane.notes
                      ? 104
                      : (short ? 140 : 190),
                  child: control,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// LENGTH of the part (polymeter): "PATTERN" follows the pattern length,
/// otherwise the part loops its own first n steps. Tap = presets + fine
/// stepper.
class _PartLengthButton extends StatelessWidget {
  const _PartLengthButton({required this.part, required this.color});

  final int part;
  final Color color;

  static const List<int> presets = <int>[0, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 24, 32, 48, 64];

  static String label(int len) => len <= 0 ? 'PATTERN' : '$len';

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sl = gb.slices;
    return Select<int>(
      listenable: sl.partSound(part),
      debugLabel: 'part-length',
      select: () => gb.session.pattern.parts[part][PartParam.partLength].round(),
      builder: (context, len, _) => LampButton(
        key: const ValueKey<String>('part-length'),
        label: 'LEN ${label(len)}',
        lit: len > 0,
        color: color,
        height: 30,
        tooltip: len > 0
            ? 'Part loops its own $len steps (polymeter) – tap to change'
            : 'Part follows the pattern length – tap for an own length (polymeter)',
        onPressed: () => unawaited(_pick(context, gb, len)),
      ),
    );
  }

  Future<void> _pick(BuildContext context, Groovebox gb, int current) async {
    var v = current;
    final r = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          key: const ValueKey<String>('part-length-dialog'),
          title: Text('Length of ${pad2(part + 1)} ${gb.session.pattern.parts[part].name}'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  'PATTERN: the part follows the pattern length. With its own '
                  'length the part loops its first steps independently – e.g. '
                  '3 or 5 steps against a 16-step beat (polymeter).',
                  style: PulseText.muted.copyWith(fontSize: 12),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final p in presets)
                      ChoiceChip(
                        key: ValueKey<String>('part-len-$p'),
                        label: Text(label(p)),
                        selected: v == p,
                        onSelected: (_) => set(() => v = p),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    IconButton(
                      onPressed: v > 0 ? () => set(() => v--) : null,
                      icon: const Icon(Icons.remove_rounded),
                    ),
                    Expanded(
                      child: Text(
                        label(v),
                        key: const ValueKey<String>('part-len-value'),
                        textAlign: TextAlign.center,
                        style: PulseText.button,
                      ),
                    ),
                    IconButton(
                      onPressed: v < PeConst.maxSteps ? () => set(() => v++) : null,
                      icon: const Icon(Icons.add_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
            FilledButton(
              key: const ValueKey<String>('part-len-ok'),
              onPressed: () => Navigator.of(context).pop(v),
              child: const Text('OK'),
            ),
          ],
        ),
      ),
    );
    if (r != null && r != current) gb.sequencer.setPartLength(r, part: part);
  }
}

/// ACCENT LEVEL slider of [group] (one undo step per drag).
class _AccentLevel extends StatelessWidget {
  const _AccentLevel({required this.group, required this.color});

  final AccentGroup group;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final seq = gb.sequencer;
    final id = (#stepsAccentLevel, group);
    return ValueListenableBuilder<AccentTrack>(
      valueListenable: gb.slices.accent(group),
      builder: (context, track, _) {
        final pct = '${(track.level * 100).round()} %';
        return SizedBox(
          height: 32,
          child: Row(
            children: <Widget>[
              Text('LEVEL', style: PulseText.caption.copyWith(fontSize: 10)),
              Expanded(
                child: Slider(
                  key: const ValueKey<String>('steps-accent-level'),
                  value: track.level.clamp(0.0, 1.0).toDouble(),
                  activeColor: color,
                  semanticFormatterCallback: (_) => 'Accent level $pct',
                  onChangeStart: (_) => gb.session.beginGesture(id, label: 'Accent level'),
                  onChanged: (v) => seq.setAccentLevel(group, v),
                  onChangeEnd: (_) => gb.session.endGesture(id),
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  pct,
                  key: const ValueKey<String>('steps-accent-level-value'),
                  textAlign: TextAlign.right,
                  style: TextStyle(color: Pc.text, fontSize: 12),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// "Add part to the group" action shown when the selected part does not
/// follow the lane's accents (they would be inaudible on it).
class _JoinGroupButton extends StatelessWidget {
  const _JoinGroupButton({
    required this.part,
    required this.group,
    required this.partLabel,
    this.compact = false,
  });

  final int part;
  final AccentGroup group;
  final String partLabel;

  /// Icon only (small tiles).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final message = '$partLabel ignores ${group.label.toLowerCase()} accents. '
        'Tap to add it to the ${group.label.toLowerCase()} accent group.';
    if (compact) {
      return IconButton(
        key: const ValueKey<String>('steps-accent-join'),
        tooltip: message,
        visualDensity: VisualDensity.compact,
        color: Pc.lcdText,
        onPressed: () => gb.partEditor.setAccentGroup(group, part: part),
        icon: const Icon(Icons.info_outline_rounded, size: 18),
      );
    }
    return Tooltip(
      message: message,
      child: TextButton.icon(
        key: const ValueKey<String>('steps-accent-join'),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          foregroundColor: Pc.lcdText,
        ),
        onPressed: () => gb.partEditor.setAccentGroup(group, part: part),
        icon: const Icon(Icons.add_rounded, size: 16),
        label: Text('${pad2(part + 1)} not in group', maxLines: 1),
      ),
    );
  }
}

/// Roll hit count (pattern ROLL TYPE 2..4); tap cycles.
class _RollHits extends StatelessWidget {
  const _RollHits({required this.hits, required this.color});

  final int hits;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    return Align(
      alignment: Alignment.centerRight,
      child: LampButton(
        key: const ValueKey<String>('steps-roll-hits'),
        label: '×$hits HITS',
        lamp: false,
        height: 30,
        color: color,
        tooltip: 'Roll hits per step (pattern setting)',
        onPressed: () => gb.patterns.setRollType(hits >= 4 ? 2 : hits + 1),
      ),
    );
  }
}

/// Cells of one lane of [part] (rebuilds only when that lane's data, the
/// pattern length / last step change).
class _LaneCells extends StatelessWidget {
  const _LaneCells({
    super.key,
    required this.part,
    required this.lane,
    required this.narrow,
  });

  final int part;
  final StepLane lane;
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sl = gb.slices;
    final seq = gb.sequencer;
    return Select<(List<int>, int)>(
      listenable: Listenable.merge(<Listenable>[
        sl.partSteps(part),
        sl.patternSettings,
        sl.partMotion(part),
        sl.partSound(part),
        sl.accent(AccentGroup.drum),
        sl.accent(AccentGroup.synth),
      ]),
      equals: (a, b) => a.$2 == b.$2 && listEquals(a.$1, b.$1),
      debugLabel: 'steps-grid',
      select: () => (
        stepCells(gb, part, lane),
        sl.patternSettings.value.lengthBars.clamp(1, PeConst.maxBars).toInt(),
      ),
      builder: (context, s, _) {
        final (cells, bars) = s;
        final color = stepLaneColor(lane, part);
        final ghost = Pc.part(part);
        if (narrow) {
          return _BarPager(
            part: part,
            cells: cells,
            bars: bars,
            color: color,
            ghost: ghost,
            lane: lane,
            seq: seq,
          );
        }
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _AllBars(
              cells: cells,
              bars: bars,
              color: color,
              ghost: ghost,
              lane: lane,
              seq: seq,
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _PlayheadPainter(
                    playhead: seq.playhead,
                    firstStep: 0,
                    rows: bars,
                    perRow: PeConst.stepsPerBar,
                    steps: bars * PeConst.stepsPerBar,
                    color: Pc.text,
                  ),
                  foregroundPainter: _RecordFlashPainter(
                    recorded: gb.live.lastRecorded,
                    part: part,
                    firstStep: 0,
                    rows: bars,
                    perRow: PeConst.stepsPerBar,
                    steps: bars * PeConst.stepsPerBar,
                    color: Pc.record,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Cell code bits.
abstract final class StepCellBits {
  /// Lane value set (note on / accent / roll).
  static const int lit = 1;

  /// Held by a previous note's gate (notes lane).
  static const int held = 2;

  /// Past the pattern length / LAST STEP.
  static const int dim = 4;

  /// Chord (notes lane).
  static const int chord = 8;

  /// Bits 4..5: velocity bucket 0..3.
  static const int velShift = 4;

  /// The part has a note here (shown faintly in the accent / roll lanes).
  static const int ghost = 64;

  /// Notes lane: the note rolls.
  static const int rollMark = 128;

  /// Notes lane: the step is accented for the part's accent group.
  static const int accentMark = 256;

  /// Notes lane: chance < 100 %, a condition or micro timing (v3.1).
  static const int trigMark = 512;
}

/// Cell codes of [lane] for [part] (see [StepCellBits]).
List<int> stepCells(Groovebox gb, int part, StepLane lane) {
  final sl = gb.slices;
  final steps = sl.partSteps(part).value;
  final ps = sl.patternSettings.value;
  final len = ps.lengthBars * PeConst.stepsPerBar;
  final model = gb.session.pattern.parts[part];
  final partLen = model[PartParam.partLength].round();
  bool playable(int i) => partLen > 0
      ? i < partLen
      : i < len && i % PeConst.stepsPerBar < ps.lastStep;
  bool noteAt(int i) => i < steps.length && steps[i].on;
  final out = List<int>.filled(PeConst.maxSteps, 0);
  switch (lane) {
    case StepLane.notes:
      final group = sl.partSound(part).value.accentGroup;
      final accents = group == AccentGroup.none ? null : sl.accent(group).value;
      var holdUntil = -1.0;
      var playedIndex = 0;
      for (var i = 0; i < PeConst.maxSteps && i < steps.length; i++) {
        final st = steps[i];
        final p = playable(i);
        var c = p ? 0 : StepCellBits.dim;
        if (p) {
          if (st.on) {
            c |= StepCellBits.lit;
            if (st.isChord) c |= StepCellBits.chord;
            c |= (st.velocity * 3).round().clamp(0, 3) << StepCellBits.velShift;
            if (model.rollAt(i)) c |= StepCellBits.rollMark;
            if (accents != null && accents.steps[i]) c |= StepCellBits.accentMark;
            if (st.hasTrigFlags) {
              // value bits so a changed chance / condition repaints the badge
              c |= StepCellBits.trigMark | (st.chance << 10) | (st.condition.value << 17) | ((st.micro & 0xf) << 21);
            }
            holdUntil = playedIndex + st.gate;
          } else if (playedIndex < holdUntil - 0.999 && holdUntil > playedIndex) {
            c |= StepCellBits.held;
          }
          playedIndex++;
        } else if (st.on) {
          c |= StepCellBits.lit;
        }
        out[i] = c;
      }
    case StepLane.accentDrum:
    case StepLane.accentSynth:
      final track = sl.accent(lane.accentGroup!).value;
      for (var i = 0; i < PeConst.maxSteps; i++) {
        out[i] = (playable(i) ? 0 : StepCellBits.dim) |
            (track.steps[i] ? StepCellBits.lit : 0) |
            (noteAt(i) ? StepCellBits.ghost : 0) |
            (3 << StepCellBits.velShift);
      }
    case StepLane.roll:
      for (var i = 0; i < PeConst.maxSteps; i++) {
        out[i] = (playable(i) ? 0 : StepCellBits.dim) |
            (model.rollAt(i) ? StepCellBits.lit : 0) |
            (noteAt(i) ? StepCellBits.ghost : 0) |
            (3 << StepCellBits.velShift);
      }
  }
  return out;
}

/// Short badge for a step's chance / condition / micro timing.
String _trigLabel(SeqStep st) {
  final parts = <String>[
    if (st.condition != StepCondition.none) st.condition.label,
    if (st.chance < 100) '${st.chance}%',
    if (st.micro != 0) st.micro > 0 ? '›' : '‹',
  ];
  return parts.join(' ');
}

void _tapStep(BuildContext context, SequencerController seq, StepLane lane, int step) {
  unawaited(HapticFeedback.selectionClick());
  switch (lane) {
    case StepLane.notes:
      seq.toggleStep(step);
    case StepLane.accentDrum:
      seq.toggleAccent(AccentGroup.drum, step);
    case StepLane.accentSynth:
      seq.toggleAccent(AccentGroup.synth, step);
    case StepLane.roll:
      seq.toggleRollStep(step);
  }
}

/// Every bar of the pattern, one row per bar (wide tiles).
class _AllBars extends StatelessWidget {
  const _AllBars({
    required this.cells,
    required this.bars,
    required this.color,
    required this.ghost,
    required this.lane,
    required this.seq,
  });

  final List<int> cells;
  final int bars;
  final Color color;
  final Color ghost;
  final StepLane lane;
  final SequencerController seq;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        for (var bar = 0; bar < bars; bar++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: <Widget>[
                  for (var i = 0; i < PeConst.stepsPerBar; i++)
                    Expanded(
                      child: _StepCell(
                        step: bar * 16 + i,
                        code: cells[bar * 16 + i],
                        color: color,
                        ghost: ghost,
                        lane: lane,
                        seq: seq,
                        beatStart: i % 4 == 0,
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// One bar at a time as 2 × 8 large steps; swipe between bars.
class _BarPager extends StatefulWidget {
  const _BarPager({
    required this.part,
    required this.cells,
    required this.bars,
    required this.color,
    required this.ghost,
    required this.lane,
    required this.seq,
  });

  final int part;
  final List<int> cells;
  final int bars;
  final Color color;
  final Color ghost;
  final StepLane lane;
  final SequencerController seq;

  @override
  State<_BarPager> createState() => _BarPagerState();
}

class _BarPagerState extends State<_BarPager> {
  late final PageController _pages = PageController(
    initialPage: widget.seq.selectedBar.clamp(0, widget.bars - 1).toInt(),
    keepPage: false,
  );
  late int _bar = widget.seq.selectedBar.clamp(0, widget.bars - 1).toInt();

  @override
  void initState() {
    super.initState();
    widget.seq.addListener(_follow);
  }

  @override
  void didUpdateWidget(_BarPager old) {
    super.didUpdateWidget(old);
    if (!identical(old.seq, widget.seq)) {
      old.seq.removeListener(_follow);
      widget.seq.addListener(_follow);
    }
    if (_bar >= widget.bars) {
      _bar = widget.bars - 1;
      WidgetsBinding.instance.addPostFrameCallback((_) => _go(_bar));
    }
  }

  /// Follows bar changes made elsewhere (bar buttons, FOLLOW playhead).
  void _follow() {
    final b = widget.seq.selectedBar.clamp(0, widget.bars - 1).toInt();
    if (b != _bar) _go(b);
  }

  void _go(int bar) {
    if (!mounted) return;
    setState(() => _bar = bar);
    if (_pages.hasClients && _pages.positions.length == 1 &&
        _pages.page?.round() != bar) {
      _pages.jumpToPage(bar);
    }
  }

  @override
  void dispose() {
    widget.seq.removeListener(_follow);
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seq = widget.seq;
    final bars = widget.bars;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: PageView.builder(
            key: const ValueKey<String>('steps-pager'),
            controller: _pages,
            itemCount: bars,
            onPageChanged: (b) {
              _bar = b;
              if (seq.selectedBar != b) seq.selectBar(b);
              setState(() {});
            },
            itemBuilder: (context, bar) => Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Column(
                  children: <Widget>[
                    for (var row = 0; row < 2; row++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: <Widget>[
                              for (var i = 0; i < 8; i++)
                                Expanded(
                                  child: _StepCell(
                                    step: bar * 16 + row * 8 + i,
                                    code: widget.cells[bar * 16 + row * 8 + i],
                                    color: widget.color,
                                    ghost: widget.ghost,
                                    lane: widget.lane,
                                    seq: seq,
                                    beatStart: i % 4 == 0,
                                    showNumber: true,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _PlayheadPainter(
                        playhead: seq.playhead,
                        firstStep: bar * 16,
                        rows: 2,
                        perRow: 8,
                        steps: 16,
                        color: Pc.text,
                      ),
                      foregroundPainter: _RecordFlashPainter(
                        recorded: SessionScope.of(context).live.lastRecorded,
                        part: widget.part,
                        firstStep: bar * 16,
                        rows: 2,
                        perRow: 8,
                        steps: 16,
                        color: Pc.record,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 36,
          child: Row(
            children: <Widget>[
              IconButton(
                key: const ValueKey<String>('steps-bar-prev'),
                tooltip: 'Previous bar',
                visualDensity: VisualDensity.compact,
                onPressed: _bar > 0 ? () => seq.selectBar(_bar - 1) : null,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      'Bar ${_bar + 1} / $bars',
                      key: const ValueKey<String>('steps-bar-label'),
                      style: PulseText.muted,
                    ),
                    const SizedBox(width: 10),
                    for (var b = 0; b < bars; b++)
                      Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: b == _bar ? widget.color : Pc.panelHigh,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey<String>('steps-bar-next'),
                tooltip: 'Next bar',
                visualDensity: VisualDensity.compact,
                onPressed: _bar < bars - 1 ? () => seq.selectBar(_bar + 1) : null,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StepCell extends StatelessWidget {
  const _StepCell({
    required this.step,
    required this.code,
    required this.color,
    required this.ghost,
    required this.lane,
    required this.seq,
    this.beatStart = false,
    this.showNumber = false,
  });

  final int step;
  final int code;
  final Color color;

  /// Part colour (faint note dots in the accent / roll lanes).
  final Color ghost;
  final StepLane lane;
  final SequencerController seq;
  final bool beatStart;
  final bool showNumber;

  @override
  Widget build(BuildContext context) {
    final on = code & StepCellBits.lit != 0;
    final held = code & StepCellBits.held != 0;
    final dim = code & StepCellBits.dim != 0;
    final hasNote = code & StepCellBits.ghost != 0;
    final rollMark = code & StepCellBits.rollMark != 0;
    final accentMark = code & StepCellBits.accentMark != 0;
    final trigMark = code & StepCellBits.trigMark != 0;
    final vel = (code >> StepCellBits.velShift) & 3;
    final Color fill;
    if (on) {
      fill = dim
          ? color.withValues(alpha: 0.3)
          : Color.alphaBlend(color.withValues(alpha: 0.6 + 0.13 * vel), Pc.panel);
    } else if (held) {
      fill = Color.alphaBlend(color.withValues(alpha: 0.28), Pc.panelRaised);
    } else {
      fill = dim
          ? Pc.panel
          : (beatStart ? Pc.panelHigh : Pc.panelRaised);
    }
    final fg = on ? Pc.onColor(fill) : Pc.textDim;
    final children = <Widget>[
      if (showNumber)
        Positioned(
          left: 4,
          bottom: 2,
          child: Text(
            '${step % 16 + 1}',
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: fg),
          ),
        ),
      // Accent / roll lanes: where the part has notes (orientation).
      if (hasNote && !on)
        Center(
          child: Container(
            key: ValueKey<String>('step-ghost-$step'),
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: ghost.withValues(alpha: dim ? 0.3 : 0.75),
              shape: BoxShape.circle,
            ),
          ),
        ),
      if (on && lane != StepLane.notes)
        Center(
          child: Icon(
            lane == StepLane.roll
                ? Icons.more_horiz_rounded
                : Icons.keyboard_double_arrow_up_rounded,
            key: ValueKey<String>('step-mark-$step'),
            size: 14,
            color: fg,
          ),
        ),
      if (accentMark)
        Positioned(
          left: 3,
          right: 3,
          top: 2,
          child: Container(
            key: ValueKey<String>('step-accent-mark-$step'),
            height: 3,
            decoration: BoxDecoration(
              color: Pc.onColor(fill),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      if (trigMark && on && lane == StepLane.notes)
        Positioned(
          right: 3,
          bottom: 2,
          child: Text(
            _trigLabel(seq.stepAt(step)),
            key: ValueKey<String>('step-trig-mark-$step'),
            style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Pc.onColor(fill)),
          ),
        ),
      if (rollMark)
        Positioned(
          right: 2,
          top: 2,
          child: Icon(
            Icons.more_horiz_rounded,
            key: ValueKey<String>('step-roll-mark-$step'),
            size: 12,
            color: Pc.onColor(fill),
          ),
        ),
    ];
    final state = <String>[
      if (on)
        (switch (lane) {
          StepLane.notes => 'on',
          StepLane.roll => 'roll',
          _ => 'accent',
        }),
      if (accentMark) 'accented',
      if (rollMark) 'roll',
      if (trigMark && on) _trigLabel(seq.stepAt(step)),
      if (hasNote && lane != StepLane.notes) 'has note',
      if (dim) 'not played',
    ];
    void longPress() => unawaited(showStepEditSheet(context, step));
    return Semantics(
      button: true,
      toggled: on,
      label: '${lane.label} step ${step + 1}'
          '${state.isEmpty ? '' : ', ${state.join(', ')}'}',
      excludeSemantics: true,
      onTap: () => _tapStep(context, seq, lane, step),
      onLongPress: longPress,
      child: GestureDetector(
        key: ValueKey<String>('mini-step-$step'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _tapStep(context, seq, lane, step),
        onLongPress: longPress,
        child: Container(
          margin: EdgeInsets.only(left: beatStart && step % 16 != 0 ? 4 : 1.5, right: 1.5),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(held ? 2 : 6),
          ),
          child: children.isEmpty
              ? null
              : Stack(clipBehavior: Clip.hardEdge, children: children),
        ),
      ),
    );
  }
}

/// Outlines the playing step inside a block of [rows] × [perRow] cells
/// starting at [firstStep]; repaints only (no rebuild).
class _PlayheadPainter extends CustomPainter {
  _PlayheadPainter({
    required this.playhead,
    required this.firstStep,
    required this.rows,
    required this.perRow,
    required this.steps,
    required this.color,
  }) : super(repaint: playhead);

  final ValueListenable<int> playhead;
  final int firstStep;
  final int rows;
  final int perRow;
  final int steps;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = playhead.value - firstStep;
    if (s < 0 || s >= steps || rows <= 0) return;
    final row = s ~/ perRow;
    final col = s % perRow;
    final h = size.height / rows;
    final w = size.width / perRow;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(col * w + 1, row * h + 2, w - 2, h - 4),
        const Radius.circular(6),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_PlayheadPainter old) =>
      old.playhead != playhead ||
      old.firstStep != firstStep ||
      old.rows != rows ||
      old.perRow != perRow ||
      old.color != color;
}

/// Briefly fills the step just written by live recording ("● Rec notes",
/// `LiveRecorder.lastRecorded`) when it belongs to [part]; repaint-only.
class _RecordFlashPainter extends CustomPainter {
  _RecordFlashPainter({
    required this.recorded,
    required this.part,
    required this.firstStep,
    required this.rows,
    required this.perRow,
    required this.steps,
    required this.color,
  }) : super(repaint: recorded);

  final ValueListenable<(int, int)?> recorded;
  final int part;
  final int firstStep;
  final int rows;
  final int perRow;
  final int steps;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = recorded.value;
    if (r == null || r.$1 != part || rows <= 0) return;
    final s = r.$2 - firstStep;
    if (s < 0 || s >= steps) return;
    final row = s ~/ perRow;
    final col = s % perRow;
    final h = size.height / rows;
    final w = size.width / perRow;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(col * w + 1, row * h + 2, w - 2, h - 4),
      const Radius.circular(6),
    );
    canvas
      ..drawRRect(rect, Paint()..color = color.withValues(alpha: 0.35))
      ..drawRRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color,
      );
  }

  @override
  bool shouldRepaint(_RecordFlashPainter old) =>
      old.recorded != recorded ||
      old.part != part ||
      old.firstStep != firstStep ||
      old.rows != rows ||
      old.perRow != perRow ||
      old.color != color;
}
