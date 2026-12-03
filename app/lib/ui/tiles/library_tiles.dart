import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../flows.dart';
import '../pages/menu.dart';
import '../panels/part_strip.dart';
import '../panels/recording.dart';
import '../sample_flow.dart';
import '../top_bar.dart' show showPatternSheet;
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/pattern_row.dart';
import '../widgets/select.dart';

// ---------------------------------------------------------------------------
// Patterns
// ---------------------------------------------------------------------------

/// Used patterns + New / Duplicate / Export WAV. In the phone list (no
/// height bound) the first [maxRowsNatural] used patterns are listed with
/// a "Show all" link to the pattern sheet.
class PatternsTile extends StatelessWidget {
  const PatternsTile({super.key});

  static const int maxRowsNatural = 6;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    final sl = gb.slices;
    final actions = Row(
      children: <Widget>[
        Expanded(
          child: LampButton(
            key: const ValueKey<String>('pattern-add'),
            label: 'New',
            icon: Icons.add_rounded,
            lamp: false,
            tooltip: 'New pattern in the next free slot',
            onPressed: () => unawaited(newPatternFlow(context)),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: LampButton(
            key: const ValueKey<String>('pattern-duplicate'),
            label: 'Duplicate',
            icon: Icons.content_copy_rounded,
            lamp: false,
            onPressed: () => unawaited(newPatternFlow(context, duplicate: true)),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: LampButton(
            key: const ValueKey<String>('pattern-export'),
            label: 'Export',
            icon: Icons.file_download_rounded,
            lamp: false,
            tooltip: 'Render the pattern to a WAV file',
            onPressed: () => unawaited(showAudioExportSheet(context)),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, c) {
        final bounded = c.hasBoundedHeight;
        // Rebuild only when something the list shows changes (names / used
        // slots, selection, play / queue markers) – not on tempo edits.
        final list = Select<(PatternListSlice, int, bool, int, int?)>(
          listenable: Listenable.merge(<Listenable>[
            sl.patternList,
            sl.currentPatternIndex,
            sl.transport,
            pc.playingIndex,
            pc.queuedIndex,
          ]),
          select: () => (
            sl.patternList.value,
            pc.currentIndex,
            gb.transport.isPlaying,
            pc.playingIndex.value,
            pc.queuedIndex.value,
          ),
          builder: (context, s, _) {
            RebuildStats.hit('patterns-list');
            final (list, current, playing, playingIdx, queued) = s;
            final used = <int>[
              for (var i = 0; i < list.used.length; i++)
                if (list.used[i]) i,
            ];
            if (!used.contains(current)) {
              used
                ..add(current)
                ..sort();
            }
            Widget row(int i) => PatternRow(
              key: ValueKey<String>('ptile-$i'),
              index: i,
              name: list.name(i),
              used: list.isUsed(i),
              selected: i == current,
              playing: playing && i == playingIdx,
              queued: i == queued,
              onTap: () => pc.select(i),
              onAddToSong: () {
                final songs = gb.songs;
                final last = songs.blocks.isEmpty ? null : songs.blocks.last;
                if (last != null && last.pattern == i && last.position.noteOffset == 0 &&
                    last.position.bpm == null && last.position.mutes == null) {
                  songs.setBlockRepeats(songs.blocks.length - 1, last.repeats + 1);
                } else {
                  songs.addBlock(i);
                }
                final b = songs.blocks.last;
                gb.session.message.value = '${Project.patternLabel(i)} → ${songs.song.name}: '
                    'block ${songs.blocks.length} × ${b.repeats}';
              },
            );
            if (bounded) {
              return ListView.builder(
                itemCount: used.length,
                itemExtent: 48,
                itemBuilder: (context, n) => row(used[n]),
              );
            }
            final shown = used.length <= maxRowsNatural
                ? used
                : <int>[
                    // Keep the current pattern visible.
                    ...used.take(maxRowsNatural - 1),
                    if (used.indexOf(current) >= maxRowsNatural - 1) current
                    else used[maxRowsNatural - 1],
                  ];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final i in shown) SizedBox(height: 48, child: row(i)),
                if (used.length > shown.length)
                  TextButton(
                    key: const ValueKey<String>('patterns-show-all'),
                    onPressed: () => unawaited(showPatternSheet(context)),
                    child: Text('Show all ${used.length} patterns'),
                  ),
              ],
            );
          },
        );
        return Column(
          mainAxisSize: bounded ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            actions,
            const SizedBox(height: 8),
            if (bounded) Expanded(child: list) else list,
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Parts
// ---------------------------------------------------------------------------

/// Parts in use + "Add part" (category) up to 16; level, mute, solo,
/// remove. In the phone list all rows are shown (natural height).
class PartsTile extends StatelessWidget {
  const PartsTile({super.key});

  static const List<OscCategory> _addCategories = <OscCategory>[
    OscCategory.kick,
    OscCategory.snare,
    OscCategory.hat,
    OscCategory.clap,
    OscCategory.tom,
    OscCategory.perc,
    OscCategory.cymbal,
    OscCategory.synth,
    OscCategory.noise,
    OscCategory.sample,
    OscCategory.audioIn,
  ];

  Future<void> _add(BuildContext context) async {
    final gb = SessionScope.of(context);
    final tables = gb.session.tables;
    final cats = <OscCategory>[
      for (final c in _addCategories)
        if (tables.withCategory(PeTable.osc, c.value).isNotEmpty) c,
    ];
    final cat = await showModalBottomSheet<OscCategory>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('Add part', style: PulseText.title.copyWith(fontSize: 18)),
              const SizedBox(height: 4),
              Text('Choose a sound to start from.', style: PulseText.muted),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final c in cats)
                    ActionChip(
                      key: ValueKey<String>('add-cat-${c.name}'),
                      avatar: Icon(oscCategoryIcon(c), size: 18),
                      label: Text(_sentence(oscCategoryLabel(c))),
                      onPressed: () => Navigator.of(context).pop(c),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (cat == null || !context.mounted) return;
    final i = gb.partEditor.addPart(category: cat);
    if (i == null) {
      gb.session.message.value = 'All 16 parts are in use';
      return;
    }
    if (cat == OscCategory.sample) {
      await showSampleSourceSheet(context, part: i);
    }
  }

  static String _sentence(String s) =>
      s.isEmpty ? s : s[0] + s.substring(1).toLowerCase();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final partCount = gb.slices.partCount;
    return LayoutBuilder(
      builder: (context, c) {
        final bounded = c.hasBoundedHeight;
        return ValueListenableBuilder<int>(
          valueListenable: partCount,
          builder: (context, count, _) {
            RebuildStats.hit('parts-list');
            final full = count >= PeConst.numParts;
            final add = LampButton(
              key: const ValueKey<String>('part-add'),
              label: full ? 'All 16 parts in use' : 'Add part · $count/16',
              icon: full ? null : Icons.add_rounded,
              lamp: false,
              onPressed: full ? null : () => unawaited(_add(context)),
            );
            if (!bounded) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (var i = 0; i < count; i++)
                    SizedBox(
                      height: 48,
                      child: _PartRow(key: ValueKey<String>('part-row-$i'), index: i),
                    ),
                  const SizedBox(height: 6),
                  add,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: ListView.builder(
                    itemCount: count,
                    itemExtent: 48,
                    itemBuilder: (context, i) => _PartRow(
                      key: ValueKey<String>('part-row-$i'),
                      index: i,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                add,
              ],
            );
          },
        );
      },
    );
  }
}

/// One part row: colour bar, level LED, number, category icon, name, SOLO,
/// MUTE, remove. Listens to this part's slices only (a mute toggle rebuilds
/// just this row).
class _PartRow extends StatelessWidget {
  const _PartRow({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    final sl = gb.slices;
    final i = index;
    final sound = sl.partSound(i);
    return Select<(bool, String, bool, bool, OscCategory)>(
      listenable: Listenable.merge(<Listenable>[
        sl.selectedPart,
        sound,
        sl.partMuted(i),
        sl.partSoloed(i),
      ]),
      debugLabel: 'part-row-$i',
      select: () => (
        sl.selectedPart.value == i,
        sound.value.name,
        sl.partMuted(i).value,
        sl.partSoloed(i).value,
        gb.session.tables.oscCategoryOf(sound.value.oscType),
      ),
      builder: (context, s, _) {
        final (selected, name, muted, soloed, cat) = s;
        final color = Pc.part(i);
        return AnimatedContainer(
          duration: PulseTheme.motion,
          margin: const EdgeInsets.only(bottom: 2),
          decoration: BoxDecoration(
            color: selected
                ? Color.alphaBlend(color.withValues(alpha: 0.16), Pc.panel)
                : null,
            borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 4,
                height: 28,
                margin: const EdgeInsets.only(left: 4, right: 6),
                decoration: BoxDecoration(
                  color: muted ? Pc.panelHigh : color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: 'Part ${i + 1} $name'
                      '${muted ? ', muted' : ''}${soloed ? ', solo' : ''}',
                  excludeSemantics: true,
                  onTap: () => ed.selectPart(i),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => ed.selectPart(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        children: <Widget>[
                          PartLevelLed(
                            levels: gb.session.readouts.levels,
                            part: i,
                            color: color,
                            size: 8,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            pad2(i + 1),
                            style: PulseText.mono.copyWith(fontSize: 12, color: color),
                          ),
                          const SizedBox(width: 6),
                          Icon(oscCategoryIcon(cat), size: 16, color: Pc.textMuted),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: muted ? Pc.textDim : Pc.text,
                                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              _RowToggle(
                key: ValueKey<String>('solo-$i'),
                tooltip: soloed ? 'Unsolo part ${i + 1}' : 'Solo part ${i + 1}',
                on: soloed,
                color: Pc.info,
                onPressed: () => gb.performance.toggleSolo(i),
                child: const Text(
                  'S',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                ),
              ),
              _RowToggle(
                key: ValueKey<String>('mute-$i'),
                tooltip: muted ? 'Unmute part ${i + 1}' : 'Mute part ${i + 1}',
                on: muted,
                color: Pc.record,
                onPressed: () => ed.toggleMute(i),
                child: const Text(
                  'M',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                ),
              ),
              SizedBox(
                width: 40,
                child: IconButton(
                  key: ValueKey<String>('remove-part-$i'),
                  tooltip: 'Remove part ${i + 1}',
                  padding: EdgeInsets.zero,
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Remove part ${i + 1} $name?',
                      message: 'Its sound, steps and motion are removed; '
                          'later parts move up (undoable).',
                      action: 'Remove',
                      destructive: true,
                    );
                    if (ok) ed.removePart(i);
                  },
                  icon: Icon(Icons.close_rounded, size: 18, color: Pc.textMuted),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Round S / M toggle of a part row.
class _RowToggle extends StatelessWidget {
  const _RowToggle({
    super.key,
    required this.tooltip,
    required this.on,
    required this.color,
    required this.onPressed,
    required this.child,
  });

  final String tooltip;
  final bool on;
  final Color color;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        toggled: on,
        label: tooltip,
        excludeSemantics: true,
        onTap: onPressed,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: PulseTheme.motion,
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: on ? color : Pc.panelRaised,
                ),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: on ? Pc.onColor(color) : Pc.textMuted),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sampler
// ---------------------------------------------------------------------------

class SamplerTile extends StatelessWidget {
  const SamplerTile({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    return Select<(int, String, int)>(
      listenable: Listenable.merge(<Listenable>[gb.sampler, gb.partEditor]),
      debugLabel: 'sampler-tile',
      select: () => (
        gb.partEditor.partIndex,
        gb.partEditor.part.name,
        gb.sampler.samples.length,
      ),
      builder: (context, _, _) {
        final part = gb.partEditor.partIndex;
        Widget action(SampleSource s, String label) => LampButton(
          key: ValueKey<String>('sampler-${s.name}'),
          label: label,
          icon: s.icon,
          lamp: false,
          onPressed: () => unawaited(
            runSampleSource(context, part: part, source: s),
          ),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  const TextSpan(text: 'New samples go to '),
                  TextSpan(
                    text: 'part ${part + 1} · ${gb.partEditor.part.name}',
                    style: TextStyle(color: Pc.part(part), fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              style: PulseText.muted,
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(child: action(SampleSource.importWav, 'Import WAV')),
                const SizedBox(width: 6),
                Expanded(child: action(SampleSource.record, 'Record')),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Expanded(child: action(SampleSource.resample, 'Resample')),
                const SizedBox(width: 6),
                Expanded(
                  child: action(
                    SampleSource.library,
                    'Library (${gb.sampler.samples.length})',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            LampButton(
              label: 'Open sampler',
              icon: Icons.open_in_full_rounded,
              lamp: false,
              onPressed: () => unawaited(openPage(context, PulsePage.sampler)),
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Selected part badge (tile headers)
// ---------------------------------------------------------------------------

/// `‹ 03 Bass ›` chooser of the selected part for tile headers.
class SelectedPartBadge extends StatelessWidget {
  const SelectedPartBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    final sl = gb.slices;
    return ValueListenableBuilder<int>(
      valueListenable: sl.selectedPart,
      builder: (context, i, _) => Select<(int, String)>(
        key: ValueKey<int>(i),
        listenable: Listenable.merge(<Listenable>[sl.partCount, sl.partSound(i)]),
        debugLabel: 'part-badge',
        select: () => (sl.partCount.value, sl.partSound(i).value.name),
        builder: (context, st, _) {
          final (n, name) = st;
          final count = n < 1 ? 1 : n;
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              IconButton(
                key: const ValueKey<String>('part-badge-prev'),
                tooltip: 'Previous part',
                visualDensity: VisualDensity.compact,
                onPressed: () => ed.selectPart((i - 1 + count) % count),
                icon: const Icon(Icons.chevron_left_rounded, size: 20),
              ),
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      Pc.part(i).withValues(alpha: 0.16),
                      Pc.panelRaised,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '${pad2(i + 1)} $name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Pc.part(i),
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('part-badge-next'),
                tooltip: 'Next part',
                visualDensity: VisualDensity.compact,
                onPressed: () => ed.selectPart((i + 1) % count),
                icon: const Icon(Icons.chevron_right_rounded, size: 20),
              ),
            ],
          );
        },
      ),
    );
  }
}
