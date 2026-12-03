import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import 'common.dart';
import 'knob.dart';
import 'select.dart';

/// Display label of an oscillator category.
String oscCategoryLabel(OscCategory c) => switch (c) {
  OscCategory.kick => 'KICK',
  OscCategory.snare => 'SNARE',
  OscCategory.hat => 'HAT',
  OscCategory.clap => 'CLAP',
  OscCategory.tom => 'TOM',
  OscCategory.perc => 'PERC',
  OscCategory.cymbal => 'CYMBAL',
  OscCategory.synth => 'SYNTH',
  OscCategory.noise => 'NOISE',
  OscCategory.sample => 'SAMPLE',
  OscCategory.audioIn => 'AUDIO IN',
};

String filterCategoryLabel(FilterCategory c) => switch (c) {
  FilterCategory.off => 'OFF',
  FilterCategory.lowPass => 'LPF',
  FilterCategory.highPass => 'HPF',
  FilterCategory.bandPass => 'BPF',
};

/// The session's reactive slices (docs/CONTROLLER_API.md §17).
SessionSlices slicesOf(Groovebox gb) => gb.slices;

/// Leaf selector over the sound of the **selected** part: rebuilds when
/// the selection changes or when `select(part, index)` changes; listens
/// to `partSound(i)` (+ `partMotion(i)` with [withMotion]) only – not to
/// steps, mutes or other parts.
class PartSoundSelect<S> extends StatelessWidget {
  const PartSoundSelect({
    super.key,
    required this.select,
    required this.builder,
    this.withMotion = false,
    this.debugLabel,
  });

  final S Function(Part part, int index) select;
  final Widget Function(BuildContext context, S value) builder;
  final bool withMotion;
  final String? debugLabel;

  @override
  Widget build(BuildContext context) {
    final sl = slicesOf(SessionScope.of(context));
    return ValueListenableBuilder<int>(
      valueListenable: sl.selectedPart,
      builder: (context, i, _) {
        final sound = sl.partSound(i);
        return Select<S>(
          key: ValueKey<int>(i),
          listenable: withMotion
              ? Listenable.merge(<Listenable>[sound, sl.partMotion(i)])
              : sound,
          debugLabel: debugLabel,
          select: () => select(sound.value, i),
          builder: (context, v, _) => builder(context, v),
        );
      },
    );
  }
}

/// Drum model or drum-kind part (same rule as `PartEditorController.isDrum`).
bool isDrumPart(EngineTables tables, Part p) =>
    tables.isDrumOsc(p.oscType) || p.kind == PartKind.drum;

/// Knob bound to a [PartParam] of the selected part. Animates with the
/// motion sequence (live engine value) when the part has a lane for the
/// parameter (not in low-power mode), and shows a REC dot while the lane
/// records.
///
/// Rebuilds only when its own value / part / lane state changes (leaf
/// selector over the part editor).
class PartParamKnob extends StatelessWidget {
  const PartParamKnob({
    super.key,
    required this.param,
    this.size = 48,
    this.width = 68,
    this.labelOverride,
    this.unit,
  });

  final PartParam param;
  final double size;
  final double width;
  final String? labelOverride;

  /// Display unit from engine introspection (OSC EDIT 1/2); null = the
  /// parameter's own formatter.
  final EditUnit? unit;

  static bool _bipolar(PartParam p) => p.min < 0;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final ed = gb.partEditor;
    final tables = gb.session.tables;
    return PartSoundSelect<(int, double, bool, bool, (int, int)?)>(
      withMotion: param.motion,
      debugLabel: 'knob:${param.name}',
      select: (part, i) => (
        i,
        part[param],
        isDrumPart(tables, part),
        param.motion &&
            slicesOf(gb).partMotion(i).value.containsKey(param) &&
            part.motionSeqMode != MotionSeqMode.off,
        // MOD SPEED reads differently per MOD type / sync
        param == PartParam.modSpeed
            ? (part.modType, part[PartParam.modSync].round())
            : null,
      ),
      builder: (context, s) {
        final (partIndex, value, isDrum, hasLane, mod) = s;
        final label =
            labelOverride ?? ParamFormat.partParamName(param, isDrum: isDrum);
        final u = unit;
        String fmt(double v) => u != null
            ? ParamFormat.editUnit(u, v, chords: tables.chordNames)
            : mod != null
            ? ParamFormat.modSpeed(
                v,
                typeName: tables.nameOf(PeTable.mod, mod.$1),
                sync: mod.$2,
              )
            : ParamFormat.partParam(param, v, isDrum: isDrum, tables: tables);
        final color = Pc.part(partIndex);
        Widget knob(double? live, bool rec) => Knob(
          key: ValueKey<String>('knob-${param.name}'),
          label: label,
          value: value,
          min: param.min,
          max: param.max,
          defaultValue: param.defaultValue,
          bipolar: _bipolar(param),
          color: color,
          size: size,
          width: width,
          format: fmt,
          displayValue: hasLane ? live : null,
          recording: rec,
          onChangeStart: (_) => partGestureBegin(gb, param),
          onChanged: (v) {
            partGestureUpdate(gb, param, v);
            ui.touched(label, fmt(param.clamp(v)));
          },
          onChangeEnd: (v) => partGestureEnd(gb, param, v),
        );
        if (!param.motion) return knob(null, false);
        return ValueListenableBuilder<Set<(int, PartParam)>>(
          valueListenable: gb.motion.recordingLanes,
          builder: (context, lanes, _) {
            final rec = lanes.contains((partIndex, param));
            if (!hasLane) return knob(null, rec);
            return ValueListenableBuilder<bool>(
              valueListenable: ui.lowPower,
              builder: (context, low, _) => low
                  ? knob(null, rec)
                  : ValueListenableBuilder<double?>(
                      valueListenable: ed.liveValue(param),
                      builder: (context, live, _) => knob(live, rec),
                    ),
            );
          },
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Continuous part-param gestures (knobs / sliders).
//
// One place that maps UI gestures to the controller: begin (undo
// checkpoint), update (engine + throttled model commit), end (final
// commit). See docs/CONTROLLER_API.md §17.
// ---------------------------------------------------------------------------

void partGestureBegin(Groovebox gb, PartParam param) =>
    gb.partEditor.beginKnob(param);

void partGestureUpdate(Groovebox gb, PartParam param, double v) =>
    gb.partEditor.setParam(param, v);

void partGestureEnd(Groovebox gb, PartParam param, double v) =>
    gb.partEditor.endKnob();

/// On/off switch bound to a discrete [PartParam] (AMP EG, MFX SEND, IFX ON,
/// ROLL, …).
class PartParamSwitch extends StatelessWidget {
  const PartParamSwitch({
    super.key,
    required this.param,
    this.label,
    this.width,
    this.height = 44,
  });

  final PartParam param;
  final String? label;
  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final ed = gb.partEditor;
    final name = label ?? ParamFormat.partParamName(param);
    return PartSoundSelect<(int, double, bool)>(
      withMotion: param.motion,
      debugLabel: 'switch:${param.name}',
      select: (part, i) => (
        i,
        part[param],
        param.motion &&
            slicesOf(gb).partMotion(i).value.containsKey(param) &&
            part.motionSeqMode != MotionSeqMode.off,
      ),
      builder: (context, s) {
        final (partIndex, value, hasLane) = s;
        Widget lamp(double v) => LampButton(
          key: ValueKey<String>('switch-${param.name}'),
          label: name,
          lit: v >= 0.5,
          width: width,
          height: height,
          color: Pc.part(partIndex),
          onPressed: () {
            final next = value >= 0.5 ? 0.0 : 1.0;
            ed.setParam(param, next);
            ui.touched(name, ParamFormat.partParam(param, next));
          },
        );
        if (!hasLane) return lamp(value);
        return ValueListenableBuilder<double?>(
          valueListenable: ed.liveValue(param),
          builder: (context, live, _) => lamp(live ?? value),
        );
      },
    );
  }
}

/// `< name >` selector for an engine table parameter of the selected part.
/// Tapping the name opens the full (categorized, searchable) list.
class TableParamSelector extends StatelessWidget {
  const TableParamSelector({
    super.key,
    required this.param,
    this.label,
    this.height = 52,
  });

  final PartParam param;
  final String? label;
  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final ed = gb.partEditor;
    final table = param.table!;
    final title = label ?? ParamFormat.partParamName(param);
    return PartSoundSelect<int>(
      debugLabel: 'selector:${param.name}',
      select: (part, _) => part[param].round(),
      builder: (context, current) {
        final tables = gb.session.tables;
        final count = tables.count(table);
        final name = tables.nameOf(table, current);
        void set(int i) {
          if (count == 0) return;
          final v = (i % count + count) % count;
          ed.setTable(param, v);
          ui.touched(title, tables.nameOf(table, v));
        }

        return ValueStepper(
          key: ValueKey<String>('selector-${param.name}'),
          label: title,
          value: name.isEmpty ? '—' : name,
          height: height,
          onPrevious: count == 0 ? null : () => set(current - 1),
          onNext: count == 0 ? null : () => set(current + 1),
          onTap: count == 0
              ? null
              : () async {
                  final picked = await showTablePicker(
                    context,
                    title: title,
                    entries: tables[table],
                    current: current,
                    categoryLabel: switch (table) {
                      PeTable.osc => (TableEntry e) =>
                        e.isDrumRom ? 'DRUM ROM' : oscCategoryLabel(e.oscCategory),
                      PeTable.filter =>
                        (TableEntry e) => filterCategoryLabel(e.filterCategory),
                      _ => null,
                    },
                  );
                  if (picked != null) set(picked);
                },
        );
      },
    );
  }
}

/// Segmented choice bound to a discrete part param (values = engine values).
/// Rebuilds only when that param / the part changes.
class PartParamChoice extends StatelessWidget {
  const PartParamChoice({
    super.key,
    required this.param,
    required this.values,
    required this.labelOf,
    this.onSelected,
    this.height = 44,
  });

  final PartParam param;
  final List<int> values;
  final String Function(int value) labelOf;

  /// Custom setter (default: `setParam`).
  final ValueChanged<int>? onSelected;
  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return PartSoundSelect<(int, int)>(
      debugLabel: 'choice:${param.name}',
      select: (part, i) => (i, part[param].round()),
      builder: (context, s) => ChoiceRow<int>(
        key: ValueKey<String>('choice-${param.name}'),
        values: values,
        selected: s.$2,
        labelOf: labelOf,
        height: height,
        color: Pc.part(s.$1),
        semanticPrefix: ParamFormat.partParamName(param),
        onSelected: (v) {
          final custom = onSelected;
          if (custom != null) {
            custom(v);
          } else {
            ed.setParam(param, v.toDouble());
          }
        },
      ),
    );
  }
}

/// FX target of the selected part: "FX OFF / FX 1..n" (n = the pattern's
/// slot count, dynamic FX slots). Send switch + FX select in one undoable
/// control ([FxController.setPartTarget]). Used by the Sound tile FX tab and
/// the part settings page.
class FxSelectRow extends StatelessWidget {
  const FxSelectRow({super.key, this.height = 44});

  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return ValueListenableBuilder<int>(
      valueListenable: gb.session.slices.fxSlotCount,
      builder: (context, count, _) => PartSoundSelect<(int, int)>(
        debugLabel: 'fx-select',
        select: (part, i) => (
          i,
          (part.mfxSend && part.fxSelect < count) ? part.fxSelect + 1 : 0,
        ),
        builder: (context, s) => ChoiceRow<int>(
          key: const ValueKey<String>('fx-select'),
          values: <int>[for (var v = 0; v <= count; v++) v],
          selected: s.$2,
          // Short labels from 4 slots on (up to 9 choices in one row).
          labelOf: (v) => v == 0 ? (count > 3 ? 'OFF' : 'FX OFF') : (count > 3 ? '$v' : 'FX $v'),
          height: height,
          spacing: count > 3 ? 2 : 4,
          color: Pc.part(s.$1),
          semanticPrefix: 'Part effect slot',
          onSelected: (v) {
            gb.fx.setPartTarget(ed.partIndex, v == 0 ? null : v - 1);
            UiScope.of(context).touched('FX SEND', v == 0 ? 'OFF' : 'FX $v');
          },
        ),
      ),
    );
  }
}

/// Opens a searchable list of [entries] grouped by [categoryLabel]
/// (optional). Returns the picked table index.
Future<int?> showTablePicker(
  BuildContext context, {
  required String title,
  required List<TableEntry> entries,
  required int current,
  String Function(TableEntry e)? categoryLabel,
}) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => _TablePickerSheet(
      title: title,
      entries: entries,
      current: current,
      categoryLabel: categoryLabel,
    ),
  );
}

class _TablePickerSheet extends StatefulWidget {
  const _TablePickerSheet({
    required this.title,
    required this.entries,
    required this.current,
    required this.categoryLabel,
  });

  final String title;
  final List<TableEntry> entries;
  final int current;
  final String Function(TableEntry e)? categoryLabel;

  @override
  State<_TablePickerSheet> createState() => _TablePickerSheetState();
}

class _TablePickerSheetState extends State<_TablePickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = <TableEntry>[
      for (final e in widget.entries)
        if (q.isEmpty || e.name.toLowerCase().contains(q)) e,
    ];
    final groups = <String, List<TableEntry>>{};
    for (final e in filtered) {
      final g = widget.categoryLabel?.call(e) ?? '';
      groups.putIfAbsent(g, () => <TableEntry>[]).add(e);
    }
    final height = MediaQuery.sizeOf(context).height * 0.7;
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(widget.title, style: PulseText.caption),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              autofocus: false,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: 'Search',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: <Widget>[
                for (final g in groups.entries) ...<Widget>[
                  if (g.key.isNotEmpty) FieldLabel(g.key),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      for (final e in g.value)
                        ChoiceChip(
                          label: Text(e.name),
                          selected: e.index == widget.current,
                          onSelected: (_) => Navigator.of(context).pop(e.index),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
                if (filtered.isEmpty)
                  Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Nothing found',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Pc.textMuted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Generic single-choice picker for small lists (a bottom sheet – thumb
/// reachable on phones). Returns the picked value or null.
Future<T?> showChoiceDialog<T>(
  BuildContext context, {
  required String title,
  required List<T> values,
  required String Function(T v) labelOf,
  T? selected,
}) {
  final start = selected == null ? 0 : values.indexOf(selected);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.7,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(title, style: PulseText.title.copyWith(fontSize: 18)),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: values.length,
              itemExtent: 48,
              controller: ScrollController(
                initialScrollOffset: start <= 3 ? 0 : (start - 3) * 48.0,
              ),
              itemBuilder: (context, i) {
                final v = values[i];
                final sel = v == selected;
                return ListTile(
                  title: Text(labelOf(v)),
                  selected: sel,
                  trailing: sel ? const Icon(Icons.check_rounded) : null,
                  onTap: () => Navigator.of(context).pop(v),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

/// Asks for a text (rename dialogs). Returns null when cancelled.
Future<String?> showTextInputDialog(
  BuildContext context, {
  required String title,
  required String initial,
  String label = 'Name',
  int? maxLength,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _TextInputDialog(
      title: title,
      initial: initial,
      label: label,
      maxLength: maxLength,
    ),
  );
}

class _TextInputDialog extends StatefulWidget {
  const _TextInputDialog({
    required this.title,
    required this.initial,
    required this.label,
    required this.maxLength,
  });

  final String title;
  final String initial;
  final String label;
  final int? maxLength;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  late final TextEditingController _c = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _c,
        autofocus: true,
        maxLength: widget.maxLength,
        decoration: InputDecoration(labelText: widget.label),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_c.text),
          child: const Text('OK'),
        ),
      ],
    );
  }
}

/// Confirmation dialog; returns true when confirmed.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  String action = 'OK',
  bool destructive = false,
}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Pc.record,
                  foregroundColor: Pc.onColor(Pc.record),
                )
              : null,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// Picks a pattern slot (0..249) with search. Returns null when cancelled.
Future<int?> showPatternPicker(
  BuildContext context, {
  required String title,
  int? selected,
  bool allowNone = false,
}) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => _PatternPickerSheet(
      gb: gb,
      title: title,
      selected: selected,
      allowNone: allowNone,
    ),
  );
}

/// Sentinel returned by [showPatternPicker] for "none".
const int kNoPattern = -1;

class _PatternPickerSheet extends StatefulWidget {
  const _PatternPickerSheet({
    required this.gb,
    required this.title,
    required this.selected,
    required this.allowNone,
  });

  final Groovebox gb;
  final String title;
  final int? selected;
  final bool allowNone;

  @override
  State<_PatternPickerSheet> createState() => _PatternPickerSheetState();
}

class _PatternPickerSheetState extends State<_PatternPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final pc = widget.gb.patterns;
    final q = _query.trim().toLowerCase();
    final indices = <int>[
      for (var i = 0; i < Project.patternCount; i++)
        if (q.isEmpty ||
            pc.nameOf(i).toLowerCase().contains(q) ||
            '${i + 1}' == q ||
            Project.patternLabel(i).toLowerCase() == q)
          i,
    ];
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(widget.title, style: PulseText.caption),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: 'Search name or number',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          if (widget.allowNone)
            ListTile(
              leading: const Icon(Icons.close_rounded),
              title: const Text('None'),
              selected: widget.selected == null,
              onTap: () => Navigator.of(context).pop(kNoPattern),
            ),
          Expanded(
            child: ListView.builder(
              itemCount: indices.length,
              itemExtent: 48,
              itemBuilder: (context, n) {
                final i = indices[n];
                final empty = pc.isEmptySlot(i);
                return ListTile(
                  dense: true,
                  leading: Text(
                    Project.patternLabel(i),
                    style: PulseText.lcd.copyWith(
                      color: empty ? Pc.textDim : Pc.lcdText,
                    ),
                  ),
                  title: Text(
                    pc.nameOf(i),
                    style: TextStyle(
                      color: empty ? Pc.textDim : Pc.text,
                    ),
                  ),
                  selected: i == widget.selected,
                  onTap: () => Navigator.of(context).pop(i),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
