import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';
import '../sample_flow.dart';

class _Knobs extends StatelessWidget {
  const _Knobs(this.children);

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.spaceEvenly,
    spacing: 4,
    runSpacing: 8,
    children: children,
  );
}

// ---------------------------------------------------------------------------
// OSC
// ---------------------------------------------------------------------------

/// What the OSC section's layout depends on (rebuilds only when the model
/// of the selected part changes, not on knob moves).
typedef _OscShape = ({
  int osc,
  OscCategory cat,
  bool sample,
  bool hasWaves,
  String edit1,
  EditUnit unit1,
  String edit2,
  EditUnit unit2,
});

class OscSection extends StatelessWidget {
  const OscSection({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final ed = gb.partEditor;
    final tables = gb.session.tables;
    // Depends only on the selected part's oscillator model (sound slice of
    // the selected part) – not on tempo, steps, mutes or other knobs.
    return PartSoundSelect<_OscShape>(
      debugLabel: 'osc-section',
      select: (part, _) {
        final osc = part.oscType;
        final e1 = tables.oscEdit(osc, 1);
        final e2 = tables.oscEdit(osc, 2);
        final cat = tables.oscCategoryOf(osc);
        return (
          osc: osc,
          cat: cat,
          sample: cat == OscCategory.sample,
          hasWaves: tables.oscWaves(osc).isNotEmpty,
          edit1: e1.isUsed ? e1.name.toUpperCase() : '',
          unit1: e1.unit,
          edit2: e2.isUsed ? e2.name.toUpperCase() : '',
          unit2: e2.unit,
        );
      },
      builder: (context, o) {
        final cats = <OscCategory>[
          for (final c in OscCategory.values)
            if (tables.withCategory(PeTable.osc, c.value).isNotEmpty) c,
        ];
        void jumpCategory(int delta) {
          if (cats.isEmpty) return;
          final i = cats.indexOf(o.cat);
          final next = cats[((i < 0 ? 0 : i) + delta) % cats.length];
          final first = tables.withCategory(PeTable.osc, next.value).first;
          ed.setOscType(first.index);
          ui.touched('OSC', first.name);
        }

        final category = ValueStepper(
          key: const ValueKey<String>('osc-category'),
          label: 'CATEGORY',
          value: tables.categoryOf(PeTable.osc, o.osc) == PeConst.oscCatDrumRom
              ? 'DRUM ROM'
              : oscCategoryLabel(o.cat),
          height: 48,
          onPrevious: () => jumpCategory(cats.length - 1),
          onNext: () => jumpCategory(1),
        );
        const type = TableParamSelector(
          param: PartParam.oscType,
          label: 'OSC TYPE',
          height: 48,
        );
        final knobs = _Knobs(<Widget>[
          ValueListenableBuilder<bool>(
            valueListenable: ui.shift,
            builder: (context, shift, _) => PartParamKnob(
              key: ValueKey<bool>(shift),
              param: shift ? PartParam.glide : PartParam.pitch,
            ),
          ),
          PartParamKnob(
            key: ValueKey<String>('edit1-${o.edit1}'),
            param: PartParam.oscEdit,
            labelOverride: o.edit1.isEmpty ? null : o.edit1,
            unit: o.edit1.isEmpty ? null : o.unit1,
          ),
          if (o.edit2.isNotEmpty)
            PartParamKnob(
              key: ValueKey<String>('edit2-${o.edit2}'),
              param: PartParam.oscEdit2,
              labelOverride: o.edit2,
              unit: o.unit2,
            ),
          const PartParamKnob(param: PartParam.fineTune, labelOverride: 'TUNE'),
          if (o.sample) const PartParamKnob(param: PartParam.sampleGain),
        ]);
        final tools = Row(
          children: <Widget>[
            const Expanded(child: _GlideToggle()),
            const SizedBox(width: 6),
            if (gb.session.tables.rom.isNotEmpty) ...<Widget>[
              Expanded(
                child: LampButton(
                  key: const ValueKey<String>('osc-rom'),
                  label: 'ROM…',
                  icon: Icons.library_music_rounded,
                  lamp: false,
                  tooltip: 'Browse the Pulse ROM waves (search, audition)',
                  onPressed: () => unawaited(showRomWaveBrowser(context)),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: LampButton(
                key: const ValueKey<String>('osc-sample'),
                label: 'Sample…',
                icon: Icons.graphic_eq_rounded,
                lamp: false,
                tooltip: 'Import, record or pick a sample for this part',
                onPressed: () => unawaited(
                  showSampleSourceSheet(context, part: ed.partIndex),
                ),
              ),
            ),
          ],
        );
        final kind = PartParamChoice(
          param: PartParam.partKind,
          values: <int>[for (final k in PartKind.values) k.value],
          labelOf: (v) => PartKind.fromValue(v).label,
          onSelected: (v) => ed.setPartKind(PartKind.fromValue(v)),
          height: 40,
        );
        return LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 560;
            if (!wide && c.maxWidth >= 380) {
              // 1×1 desktop / tablet tile: compact rows, no inner scrolling
              // at 1440×900 (selectors side by side, knobs in one row, the
              // tools as icon buttons next to PART KIND).
              final hasRom = gb.session.tables.rom.isNotEmpty;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(
                    height: 44,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Expanded(
                          flex: 3,
                          child: TableParamSelector(
                            param: PartParam.oscType,
                            label: 'OSC TYPE',
                            height: 44,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          flex: 2,
                          child: ValueStepper(
                            key: const ValueKey<String>('osc-category'),
                            label: 'CATEGORY',
                            value: tables.categoryOf(PeTable.osc, o.osc) ==
                                    PeConst.oscCatDrumRom
                                ? 'DRUM ROM'
                                : oscCategoryLabel(o.cat),
                            height: 44,
                            onPrevious: () => jumpCategory(cats.length - 1),
                            onNext: () => jumpCategory(1),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (o.hasWaves) ...<Widget>[
                    const SizedBox(height: 6),
                    const WaveSelector(height: 44),
                  ] else if (o.sample) ...<Widget>[
                    const SizedBox(height: 6),
                    const _SampleSlotSelector(height: 44),
                  ],
                  const SizedBox(height: 6),
                  knobs,
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 40,
                    child: Row(
                      children: <Widget>[
                        const SizedBox(width: 76, child: _GlideToggle(height: 40)),
                        const SizedBox(width: 6),
                        if (hasRom) ...<Widget>[
                          LampButton(
                            key: const ValueKey<String>('osc-rom'),
                            label: '',
                            icon: Icons.library_music_rounded,
                            lamp: false,
                            width: 44,
                            height: 40,
                            semanticLabel: 'ROM waves',
                            tooltip: 'Browse the Pulse ROM waves (search, audition)',
                            onPressed: () => unawaited(showRomWaveBrowser(context)),
                          ),
                          const SizedBox(width: 6),
                        ],
                        LampButton(
                          key: const ValueKey<String>('osc-sample'),
                          label: '',
                          icon: Icons.graphic_eq_rounded,
                          lamp: false,
                          width: 44,
                          height: 40,
                          semanticLabel: 'Sample',
                          tooltip: 'Import, record or pick a sample for this part',
                          onPressed: () => unawaited(
                            showSampleSourceSheet(context, part: ed.partIndex),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(child: kind),
                      ],
                    ),
                  ),
                ],
              );
            }
            if (wide) {
              // Two columns: model selection left, sound controls right.
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        type,
                        const SizedBox(height: 6),
                        category,
                        if (o.hasWaves) ...<Widget>[
                          const SizedBox(height: 6),
                          const WaveSelector(),
                        ],
                        if (o.sample) ...<Widget>[
                          const SizedBox(height: 6),
                          const _SampleSlotSelector(),
                        ],
                        const SizedBox(height: 8),
                        const FieldLabel('Part kind'),
                        kind,
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[knobs, const SizedBox(height: 8), tools],
                    ),
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                type,
                const SizedBox(height: 6),
                category,
                if (o.hasWaves) ...<Widget>[
                  const SizedBox(height: 6),
                  const WaveSelector(),
                ],
                const SizedBox(height: 8),
                knobs,
                const SizedBox(height: 8),
                tools,
                const SizedBox(height: 8),
                const FieldLabel('Part kind'),
                kind,
                if (o.sample) ...<Widget>[
                  const SizedBox(height: 8),
                  const _SampleSlotSelector(),
                ],
              ],
            );
          },
        );
      },
    );
  }
}

/// WAVE sub-selection of the oscillator model; ROM models open a
/// categorized browser with audition.
class WaveSelector extends StatelessWidget {
  const WaveSelector({super.key, this.height = 48});

  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final ed = gb.partEditor;
    return PartSoundSelect<(int, int)>(
      debugLabel: 'wave',
      select: (part, _) => (part.oscType, part.oscWave),
      builder: (context, s) {
        final waves = ed.waves;
        final n = waves.length;
        final current = n == 0 ? 0 : s.$2.clamp(0, n - 1).toInt();
        final rom = isRomWaveModel(gb.session.tables, waves);
        void set(int w) {
          if (n == 0) return;
          final v = (w % n + n) % n;
          ed.setOscWave(v);
          ui.touched('WAVE', waves[v]);
        }

        return ValueStepper(
          key: const ValueKey<String>('osc-wave'),
          label: rom ? 'WAVE · ROM ${current + 1}/$n' : 'WAVE ${current + 1}/$n',
          value: n == 0 ? '—' : waves[current],
          height: height,
          onPrevious: n < 2 ? null : () => set(current - 1),
          onNext: n < 2 ? null : () => set(current + 1),
          onTap: n == 0
              ? null
              : () async {
                  if (rom) {
                    await showRomWaveBrowser(context);
                    return;
                  }
                  final picked = await showChoiceDialog<int>(
                    context,
                    title: 'Wave',
                    values: List<int>.generate(n, (i) => i),
                    selected: current,
                    labelOf: (i) => waves[i],
                  );
                  if (picked != null) set(picked);
                },
        );
      },
    );
  }
}

/// Whether [waves] are Pulse ROM waves (Drum ROM / ROM Synth models).
bool isRomWaveModel(EngineTables tables, List<String> waves) {
  if (waves.isEmpty || tables.rom.isEmpty) return false;
  final first = waves.first;
  return tables.rom.any((e) => e.name == first);
}

String romCategoryLabel(RomCategory? c) => switch (c) {
  RomCategory.kick => 'KICK',
  RomCategory.snare => 'SNARE',
  RomCategory.rim => 'RIM',
  RomCategory.clap => 'CLAP',
  RomCategory.hat => 'HI-HAT',
  RomCategory.ride => 'RIDE',
  RomCategory.crash => 'CRASH',
  RomCategory.tom => 'TOM',
  RomCategory.perc => 'PERC',
  RomCategory.synthPerc => 'SYNTH PERC',
  RomCategory.reverse => 'REVERSE',
  RomCategory.scratch => 'SCRATCH',
  RomCategory.tonal => 'TONAL',
  RomCategory.chord => 'CHORD',
  null => 'OTHER',
};

/// ROM wave browser of the selected part: category chips, list, tap =
/// select + audition (short note on the part).
Future<void> showRomWaveBrowser(BuildContext context) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(groovebox: gb, child: const _RomBrowser()),
  );
}

class _RomBrowser extends StatefulWidget {
  const _RomBrowser();

  @override
  State<_RomBrowser> createState() => _RomBrowserState();
}

class _RomBrowserState extends State<_RomBrowser> {
  /// Selected category; null = all.
  RomCategory? _cat;
  bool _initialized = false;
  bool _audition = true;
  String _query = '';
  Timer? _release;
  (int, int)? _sounding;
  Groovebox? _gb;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _gb = SessionScope.of(context);
  }

  @override
  void dispose() {
    _release?.cancel();
    _stopAudition();
    super.dispose();
  }

  void _stopAudition() {
    final s = _sounding;
    if (s == null) return;
    _sounding = null;
    _gb?.performance.releaseNote(s.$1, s.$2);
  }

  /// Oscillator model + wave index that plays ROM wave [name]: the current
  /// model when it has the wave, else the Drum ROM model (drum waves) or
  /// the first model listing it (tonal waves → ROM Synth).
  (int, int)? _locate(EngineTables tables, int currentOsc, String name, bool drum) {
    int? waveIn(int osc) {
      final i = tables.oscWaves(osc).indexOf(name);
      return i < 0 ? null : i;
    }

    final own = waveIn(currentOsc);
    if (own != null) return (currentOsc, own);
    (int, int)? fallback;
    for (final e in tables.osc) {
      final w = waveIn(e.index);
      if (w == null) continue;
      if (e.isDrumRom == drum) return (e.index, w);
      fallback ??= (e.index, w);
    }
    return fallback;
  }

  void _pick(Groovebox gb, TableEntry rom) {
    final ed = gb.partEditor;
    final tables = gb.session.tables;
    final drum = rom.romCategory?.isDrum ?? false;
    final loc = _locate(tables, ed.part.oscType, rom.name, drum);
    if (loc == null) {
      gb.session.message.value = 'No oscillator plays ${rom.name}';
      return;
    }
    if (loc.$1 != ed.part.oscType) ed.setOscType(loc.$1);
    ed.setOscWave(loc.$2);
    UiScope.of(context).touched('WAVE', ed.waveName);
    if (!_audition) return;
    _release?.cancel();
    _stopAudition();
    final part = ed.partIndex;
    final note = ed.part.lastNote;
    gb.performance.playNote(part, note, 0.9);
    _sounding = (part, note);
    _release = Timer(const Duration(milliseconds: 450), () {
      if (mounted) _stopAudition();
    });
  }

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    final rom = gb.session.tables.rom;
    final tables = gb.session.tables;
    // ROM waves some oscillator model can play.
    final playable = <String>{
      for (final e in tables.osc) ...tables.oscWaves(e.index),
    };
    final cats = <RomCategory?>[];
    for (final e in rom) {
      if (!cats.contains(e.romCategory)) cats.add(e.romCategory);
    }
    return Select<(int, int)>(
      listenable: ed,
      select: () => (ed.part.oscType, ed.part.oscWave),
      builder: (context, s, _) {
        final currentName = ed.waveName;
        if (!_initialized) {
          _initialized = true;
          for (final e in rom) {
            if (e.name == currentName) _cat = e.romCategory;
          }
        }
        final q = _query.trim().toLowerCase();
        // Search spans all categories; otherwise the selected category.
        final items = <TableEntry>[
          for (final e in rom)
            if (q.isNotEmpty
                ? e.name.toLowerCase().contains(q)
                : (_cat == null || e.romCategory == _cat))
              e,
        ];
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.8,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        'PULSE ROM · ${rom.length} WAVES · ${ed.oscName}',
                        style: PulseText.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    LampButton(
                      key: const ValueKey<String>('rom-audition'),
                      label: 'AUDITION',
                      lit: _audition,
                      onPressed: () => setState(() => _audition = !_audition),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: TextField(
                  key: const ValueKey<String>('rom-search'),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: 'Search all ROM waves',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        key: const ValueKey<String>('rom-cat-all'),
                        label: const Text('ALL'),
                        selected: _cat == null && q.isEmpty,
                        onSelected: (_) => setState(() => _cat = null),
                      ),
                    ),
                    for (final c in cats)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          key: ValueKey<String>('rom-cat-${c?.name ?? 'other'}'),
                          label: Text(romCategoryLabel(c)),
                          selected: c == _cat && q.isEmpty,
                          onSelected: (_) => setState(() => _cat = c),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Text(
                          'Nothing found',
                          style: TextStyle(color: Pc.textMuted),
                        ),
                      )
                    : ListView.builder(
                        itemCount: items.length,
                        itemExtent: 60,
                        itemBuilder: (context, k) {
                          final e = items[k];
                          final selected = e.name == currentName;
                          final ok = playable.contains(e.name);
                          return ListTile(
                            key: ValueKey<String>('rom-wave-${e.index}'),
                            dense: true,
                            enabled: ok,
                            selected: selected,
                            leading: Text(
                              '${e.index + 1}'.padLeft(3, '0'),
                              style: PulseText.lcd.copyWith(fontSize: 12),
                            ),
                            title: Text(e.name),
                            subtitle: q.isEmpty && _cat != null
                                ? null
                                : Text(romCategoryLabel(e.romCategory)),
                            trailing: selected
                                ? const Icon(Icons.volume_up_rounded)
                                : null,
                            onTap: ok ? () => _pick(gb, e) : null,
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// SHIFT for the PITCH knob (edits GLIDE while on).
class _GlideToggle extends StatelessWidget {
  const _GlideToggle({this.height = 44});

  final double height;

  @override
  Widget build(BuildContext context) {
    final ui = UiScope.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: ui.shift,
      builder: (context, on, _) => LampButton(
        key: const ValueKey<String>('btn-shift'),
        label: 'Glide',
        lit: on,
        height: height,
        color: Pc.info,
        tooltip: 'Shift: the PITCH knob edits GLIDE',
        onPressed: () => ui.shift.value = !on,
      ),
    );
  }
}

class _SampleSlotSelector extends StatelessWidget {
  const _SampleSlotSelector({this.height = 48});

  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    final sampler = gb.sampler;
    final sl = gb.slices;
    return Select<(int, Object, int)>(
      listenable: Listenable.merge(<Listenable>[
        sl.selectedPart,
        sampler,
        ...<Listenable>[for (var p = 0; p < PeConst.numParts; p++) sl.partSound(p)],
      ]),
      select: () => (ed.part.sampleSlot, sampler.samples, sl.selectedPart.value),
      builder: (context, s, _) {
        final slot = s.$1;
        final samples = sampler.samples;
        final meta = slot < 0 ? null : sampler.sample(slot);
        final name = slot < 0
            ? '—'
            : '${pad3(slot + 1)} ${meta?.name ?? '(empty)'}'
                  '${meta != null && !sampler.isLoaded(slot) ? ' ⚠' : ''}';
        void step(int d) {
          if (samples.isEmpty) return;
          final slots = <int>[for (final s in samples) s.slot]..sort();
          final i = slots.indexOf(slot);
          final next = i < 0
              ? slots.first
              : slots[(i + d + slots.length) % slots.length];
          ed.setParam(PartParam.sampleSlot, next.toDouble());
        }

        return ValueStepper(
          key: const ValueKey<String>('sample-slot'),
          label: 'SAMPLE',
          value: name,
          height: height,
          onPrevious: samples.isEmpty ? null : () => step(-1),
          onNext: samples.isEmpty ? null : () => step(1),
          onTap: samples.isEmpty
              ? null
              : () async {
                  final sorted = List<SampleMeta>.of(samples)
                    ..sort((a, b) => a.slot.compareTo(b.slot));
                  final picked = await showChoiceDialog<SampleMeta>(
                    context,
                    title: 'Sample',
                    values: sorted,
                    selected: meta,
                    labelOf: (m) => '${pad3(m.slot + 1)}  ${m.name}',
                  );
                  if (picked != null) {
                    ed.setParam(PartParam.sampleSlot, picked.slot.toDouble());
                  }
                },
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// FILTER
// ---------------------------------------------------------------------------

/// Index of the "BPF Plus" filter (v3), or null when the engine has none.
int? bpfPlusIndex(EngineTables tables) {
  for (final e in tables.filter) {
    final n = e.name.toLowerCase().replaceAll(' ', '');
    if (n.contains('bpfplus') || n.contains('bpf+')) return e.index;
  }
  return null;
}

class FilterSection extends StatelessWidget {
  const FilterSection({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final ed = gb.partEditor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PartSoundSelect<(int, int)>(
          debugLabel: 'filter-buttons',
          select: (part, i) => (i, part.filterType),
          builder: (context, s) {
            final tables = gb.session.tables;
            final current = s.$2;
            final cat = tables.filterCategoryOf(current);
            final plus = bpfPlusIndex(tables);
            // Cycles through the types of one category (press LPF again for
            // the next low-pass type); BPF+ has its own button.
            void press(FilterCategory c) {
              final list = tables
                  .withCategory(PeTable.filter, c.value)
                  .where((e) => e.index != plus)
                  .toList();
              if (list.isEmpty) return;
              var next = list.first;
              if (cat == c) {
                final i = list.indexWhere((e) => e.index == current);
                next = list[(i + 1) % list.length];
              }
              ed.setFilterType(next.index);
              ui.touched('FILTER', next.name);
            }

            final color = Pc.part(s.$1);
            return Row(
              children: <Widget>[
                for (final c in FilterCategory.values) ...<Widget>[
                  if (c != FilterCategory.off) const SizedBox(width: 4),
                  Expanded(
                    child: LampButton(
                      key: ValueKey<String>('filter-${c.name}'),
                      label: filterCategoryLabel(c),
                      lit: cat == c && current != plus,
                      color: color,
                      onPressed:
                          tables.withCategory(PeTable.filter, c.value).isEmpty
                          ? null
                          : () => press(c),
                    ),
                  ),
                ],
                if (plus != null) ...<Widget>[
                  const SizedBox(width: 4),
                  Expanded(
                    child: LampButton(
                      key: const ValueKey<String>('filter-bpfPlus'),
                      label: 'BPF+',
                      lit: current == plus,
                      color: color,
                      tooltip: 'Band-pass plus the original signal',
                      onPressed: () {
                        ed.setFilterType(plus);
                        ui.touched('FILTER', tables.nameOf(PeTable.filter, plus));
                      },
                    ),
                  ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: 6),
        const TableParamSelector(
          param: PartParam.filterType,
          label: 'FILTER TYPE',
          height: 48,
        ),
        const SizedBox(height: 8),
        const _Knobs(<Widget>[
          PartParamKnob(param: PartParam.cutoff),
          PartParamKnob(param: PartParam.resonance),
          PartParamKnob(param: PartParam.egInt),
          PartParamKnob(param: PartParam.drive),
        ]),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// MOD
// ---------------------------------------------------------------------------

class ModSection extends StatelessWidget {
  const ModSection({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const TableParamSelector(param: PartParam.modType, label: 'MOD TYPE'),
        const SizedBox(height: 6),
        PartSoundSelect<(int, int)>(
          debugLabel: 'mod-dest',
          select: (part, i) => (i, part.modDest.value),
          builder: (context, s) {
            final values = ModDest.values;
            final i = values.indexWhere((d) => d.value == s.$2);
            final cur = i < 0 ? 0 : i;
            void set(int k) {
              final d = values[(k % values.length + values.length) % values.length];
              ed.setModDest(d);
              UiScope.of(context).touched('MOD DEST', d.label.toUpperCase());
            }

            return ValueStepper(
              key: const ValueKey<String>('mod-dest'),
              label: 'MOD DEST',
              value: values[cur].label.toUpperCase(),
              height: 44,
              onPrevious: () => set(cur - 1),
              onNext: () => set(cur + 1),
              onTap: () async {
                final d = await showChoiceDialog<ModDest>(
                  context,
                  title: 'Modulation destination',
                  values: values,
                  selected: values[cur],
                  labelOf: (d) => d.label,
                );
                if (d != null) ed.setModDest(d);
              },
            );
          },
        ),
        const SizedBox(height: 6),
        PartParamChoice(
          param: PartParam.modSync,
          values: const <int>[-1, 0, 1],
          labelOf: (v) => switch (v) {
            -1 => 'DEFAULT',
            0 => 'FREE',
            _ => 'BPM SYNC',
          },
          onSelected: ed.setModSync,
          height: 40,
        ),
        const SizedBox(height: 8),
        const _Knobs(<Widget>[
          PartParamKnob(param: PartParam.modDepth, labelOverride: 'DEPTH'),
          PartParamKnob(param: PartParam.modSpeed, labelOverride: 'SPEED'),
        ]),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// AMP / EG
// ---------------------------------------------------------------------------

class AmpSection extends StatelessWidget {
  const AmpSection({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const Row(
          children: <Widget>[
            Expanded(child: PartParamSwitch(param: PartParam.ampEg)),
            SizedBox(width: 6),
            Expanded(child: PartParamSwitch(param: PartParam.roll, label: 'Roll')),
          ],
        ),
        const SizedBox(height: 8),
        PartSoundSelect<bool>(
          debugLabel: 'amp-knobs',
          select: (part, _) => isDrumPart(gb.session.tables, part),
          builder: (context, isDrum) => _Knobs(<Widget>[
            const PartParamKnob(param: PartParam.level),
            const PartParamKnob(param: PartParam.pan),
            if (!isDrum) const PartParamKnob(param: PartParam.attack),
            const PartParamKnob(param: PartParam.decay),
          ]),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// INSERT FX
// ---------------------------------------------------------------------------

class IfxSection extends StatelessWidget {
  const IfxSection({super.key});

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TableParamSelector(param: PartParam.ifxType, label: 'IFX TYPE'),
        SizedBox(height: 6),
        PartParamSwitch(param: PartParam.ifxOn),
        SizedBox(height: 8),
        _Knobs(<Widget>[
          PartParamKnob(param: PartParam.ifxEdit, labelOverride: 'EDIT'),
        ]),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// PART FX (send + insert)
// ---------------------------------------------------------------------------

/// FX tab of the Sound tile: which FX slot the part feeds (OFF / FX 1–3)
/// and its insert effect.
class PartFxSection extends StatelessWidget {
  const PartFxSection({super.key});

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FieldLabel('Send to FX slot'),
        FxSelectRow(),
        SizedBox(height: 12),
        FieldLabel('Insert effect'),
        IfxSection(),
      ],
    );
  }
}
