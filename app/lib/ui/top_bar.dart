import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';
import '../theme/pulse_theme.dart';
import 'flows.dart';
import 'pages/menu.dart';
import 'panels/agent_link.dart';
import 'panels/record_sheet.dart';
import 'panels/recording.dart';
import 'panels/transport_panel.dart';
import 'prefs/theme_prefs.dart';
import 'tiles/tile_grid.dart' show showAddTileSheet;
import 'tiles/tile_layout.dart';
import 'ui_state.dart';
import 'widgets/common.dart';
import 'widgets/pattern_row.dart';
import 'widgets/select.dart';

/// The sticky top bar – it *is* the transport: pattern display (tap = pattern
/// selection), PLAY / PAUSE / STOP / REC / TAP, tempo with lock, the
/// "Record & tempo" sheet, undo / redo, layout and menus.
///
/// One row from [singleRowBreakpoint] on; below it two compact rows
/// (phones): pattern + undo + overflow, then transport + tempo.
class PulseTopBar extends StatelessWidget {
  const PulseTopBar({super.key});

  static const double singleRowBreakpoint = 800;

  @override
  Widget build(BuildContext context) {
    return RecordingSavedListener(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          LayoutBuilder(
            builder: (context, c) {
              final w = c.maxWidth;
              if (w >= singleRowBreakpoint) return _WideBar(width: w);
              return const _CompactBar();
            },
          ),
          // Red-framed strip with timer / level / pause / stop while the
          // ⏺ audio recorder runs (UX v5 §1).
          const AudioRecordStrip(),
        ],
      ),
    );
  }
}

class _WideBar extends StatelessWidget {
  const _WideBar({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    final roomy = width >= 1100;
    final pause = width >= 900;
    // Below 1200 px the "Record & tempo" sheet moves into the overflow menu
    // to make room for the ⏺ audio button.
    final sheetButton = width >= 1200;
    return Container(
      color: Pc.background,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: SizedBox(
        height: 48,
        child: Row(
          children: <Widget>[
            if (roomy) ...<Widget>[
              const PulseboxLogo(height: 34),
              const SizedBox(width: 16),
            ],
            const Expanded(child: PatternDisplay(showArrows: true)),
            const SizedBox(width: 12),
            TransportButtons(
              compact: true,
              height: 48,
              buttonWidth: 52,
              showPause: pause,
            ),
            const SizedBox(width: 8),
            const BpmControl(width: 128, height: 48),
            const TempoLockToggle(),
            const AudioRecordButton(),
            if (sheetButton) const RecordMenuButton(),
            const SizedBox(width: 4),
            const UndoRedoButtons(),
            AgentLinkIndicator(
              showLabel: roomy,
              onTap: () => unawaited(openPage(context, PulsePage.settings)),
            ),
            const _LayoutButton(),
            _OverflowMenu(compact: !sheetButton),
            IconButton(
              key: const ValueKey<String>('btn-menu'),
              tooltip: 'Menu',
              onPressed: () => unawaited(openMenu(context)),
              icon: const Icon(Icons.menu_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompactBar extends StatelessWidget {
  const _CompactBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Pc.background,
      padding: const EdgeInsets.fromLTRB(8, 4, 0, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 48,
            child: Row(
              children: <Widget>[
                const Expanded(child: PatternDisplay()),
                AgentLinkIndicator(
                  showLabel: false,
                  onTap: () => unawaited(openPage(context, PulsePage.settings)),
                ),
                const UndoRedoButtons(),
                const _OverflowMenu(compact: true),
              ],
            ),
          ),
          const SizedBox(height: 6),
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child: SizedBox(
              height: 48,
              child: Row(
                children: <Widget>[
                  TransportButtons(
                    compact: true,
                    height: 48,
                    buttonWidth: 48,
                    showTap: false,
                    gap: 4,
                  ),
                  SizedBox(width: 6),
                  Expanded(child: BpmControl(width: double.infinity, height: 48)),
                  SizedBox(width: 4),
                  TapTempoButton(height: 48, width: 48),
                  SizedBox(width: 4),
                  AudioRecordButton(size: 48),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the "Record & tempo" sheet (audio source, event recorder, click,
/// tempo tools); lit while audio / events record or the tempo scan runs.
class RecordMenuButton extends StatelessWidget {
  const RecordMenuButton({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        gb.recordings.state,
        gb.events.recording,
        gb.transport.bpmScanState,
      ]),
      builder: (context, _) {
        final audio = gb.recordings.state.value.active;
        final events = gb.events.recording.value;
        final scan = gb.transport.bpmScanState.value == BpmScanState.scanning;
        final busy = audio || events || scan;
        return LampButton(
          key: const ValueKey<String>('btn-record-menu'),
          label: '',
          icon: Icons.tune_rounded,
          tooltip: 'Record & tempo: audio source, events, click, tempo tools',
          semanticLabel: busy ? 'Record and tempo, active' : 'Record and tempo',
          lit: busy,
          lamp: busy,
          blink: audio || events,
          color: audio || events ? Pc.record : Pc.info,
          height: size,
          width: size,
          onPressed: () => unawaited(showRecordSheet(context)),
        );
      },
    );
  }
}

class _LayoutButton extends StatelessWidget {
  const _LayoutButton();

  @override
  Widget build(BuildContext context) {
    final layout = TileLayoutScope.of(context);
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) => IconButton(
        key: const ValueKey<String>('btn-layout'),
        tooltip: layout.editing ? 'Done editing layout' : 'Edit layout',
        isSelected: layout.editing,
        onPressed: () => layout.setEditing(!layout.editing),
        icon: Icon(
          layout.editing ? Icons.check_rounded : Icons.dashboard_customize_rounded,
          color: layout.editing ? Pc.accent : null,
        ),
      ),
    );
  }
}

enum _BarAction {
  menu,
  record,
  appearance,
  editLayout,
  addTile,
  resetLayout,
  perfOverlay,
  lowPower,
}

class _OverflowMenu extends StatelessWidget {
  const _OverflowMenu({required this.compact});

  final bool compact;

  void _action(BuildContext context, _BarAction a) {
    final layout = TileLayoutScope.of(context);
    switch (a) {
      case _BarAction.menu:
        unawaited(openMenu(context));
      case _BarAction.record:
        unawaited(showRecordSheet(context));
      case _BarAction.appearance:
        unawaited(showAppearanceSheet(context));
      case _BarAction.editLayout:
        layout.setEditing(!layout.editing);
      case _BarAction.addTile:
        unawaited(showAddTileSheet(context));
      case _BarAction.resetLayout:
        layout.reset();
      case _BarAction.perfOverlay:
        final overlay = UiScope.of(context).perfOverlay;
        overlay.value = !overlay.value;
      case _BarAction.lowPower:
        final low = UiScope.of(context).lowPower;
        low.value = !low.value;
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = TileLayoutScope.of(context);
    final ui = UiScope.of(context);
    return PopupMenuButton<_BarAction>(
      key: const ValueKey<String>('btn-overflow'),
      tooltip: 'More',
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (a) => _action(context, a),
      itemBuilder: (context) => <PopupMenuEntry<_BarAction>>[
        const PopupMenuItem<_BarAction>(
          key: ValueKey<String>('menu-menu'),
          value: _BarAction.menu,
          child: ListTile(
            leading: Icon(Icons.menu_rounded),
            title: Text('Menu…'),
          ),
        ),
        if (compact)
          const PopupMenuItem<_BarAction>(
            key: ValueKey<String>('menu-record'),
            value: _BarAction.record,
            child: ListTile(
              leading: Icon(Icons.mic_external_on_rounded),
              title: Text('Record & tempo…'),
            ),
          ),
        const PopupMenuItem<_BarAction>(
          key: ValueKey<String>('menu-appearance'),
          value: _BarAction.appearance,
          child: ListTile(
            leading: Icon(Icons.palette_rounded),
            title: Text('Appearance…'),
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<_BarAction>(
          key: const ValueKey<String>('menu-edit-layout'),
          value: _BarAction.editLayout,
          child: ListTile(
            leading: const Icon(Icons.dashboard_customize_rounded),
            title: Text(layout.editing ? 'Done editing layout' : 'Edit layout'),
          ),
        ),
        PopupMenuItem<_BarAction>(
          value: _BarAction.addTile,
          child: ListTile(
            leading: const Icon(Icons.add_rounded),
            title: Text('Add tile (${layout.hidden.length} hidden)'),
          ),
        ),
        const PopupMenuItem<_BarAction>(
          value: _BarAction.resetLayout,
          child: ListTile(
            leading: Icon(Icons.restart_alt_rounded),
            title: Text('Reset layout'),
          ),
        ),
        const PopupMenuDivider(),
        CheckedPopupMenuItem<_BarAction>(
          key: const ValueKey<String>('menu-perf-overlay'),
          value: _BarAction.perfOverlay,
          checked: ui.perfOverlay.value,
          child: const Text('Performance overlay'),
        ),
        CheckedPopupMenuItem<_BarAction>(
          key: const ValueKey<String>('menu-low-power'),
          value: _BarAction.lowPower,
          checked: ui.lowPower.value,
          child: const Text('Low power'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Pattern display
// ---------------------------------------------------------------------------

typedef _PatternLine = ({
  String label,
  String name,
  int? queued,
  String status,
  bool live,
});

/// Current pattern (label + name), a status line (transport state, song
/// position, last touched control) and a thin playhead bar. Tap = pattern
/// selection sheet; optional ‹ › arrows.
class PatternDisplay extends StatelessWidget {
  const PatternDisplay({super.key, this.showArrows = false});

  final bool showArrows;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final pc = gb.patterns;
    final body = Semantics(
      button: true,
      label: 'Pattern, tap to choose',
      child: InkWell(
        key: const ValueKey<String>('pattern-display'),
        borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
        onTap: () => unawaited(showPatternSheet(context)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
                child: Select<_PatternLine>(
                  listenable: Listenable.merge(<Listenable>[
                    gb.slices.currentPatternIndex,
                    gb.slices.patternSettings,
                    gb.slices.queuedPatternIndex,
                    gb.slices.transport,
                    gb.transport.recording,
                    gb.transport.countInBeats,
                    gb.events.recording,
                    gb.events.playingIndex,
                    gb.songs.position,
                    ui.lastTouched,
                  ]),
                  debugLabel: 'pattern-display',
                  select: () => _line(gb, ui),
                  builder: (context, x, _) => _content(x),
                ),
              ),
            ),
            const _StepBar(),
          ],
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: Pc.panelRaised,
        borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: !showArrows
            ? body
            : Row(
                children: <Widget>[
                  IconButton(
                    key: const ValueKey<String>('pattern-prev'),
                    tooltip: 'Previous pattern',
                    visualDensity: VisualDensity.compact,
                    onPressed: pc.selectPrevious,
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Expanded(child: body),
                  IconButton(
                    key: const ValueKey<String>('pattern-next'),
                    tooltip: 'Next pattern',
                    visualDensity: VisualDensity.compact,
                    onPressed: pc.selectNext,
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
      ),
    );
  }

  static _PatternLine _line(Groovebox gb, PulseUiState ui) {
    final sl = gb.slices;
    final idx = sl.currentPatternIndex.value;
    final t = gb.transport;
    final countIn = t.countInBeats.value;
    final state = sl.transport.value;
    final rec = t.recording.value;
    final playing = state == TransportState.playing;
    String status;
    var live = false;
    if (countIn > 0) {
      status = 'Count-in $countIn';
      live = true;
    } else if (state == TransportState.paused) {
      status = 'Paused';
    } else if (rec) {
      status = playing ? 'Recording' : 'Rec armed';
      live = true;
    } else {
      status = playing ? 'Playing' : 'Stopped';
      live = playing;
    }
    final songPos = gb.songs.position.value;
    if (songPos >= 0) status = 'Song ${pad3(songPos + 1)} · $status';
    if (gb.events.recording.value) {
      status = '$status · events ●';
    } else if (gb.events.playingIndex.value != null) {
      status = '$status · events ▶';
    }
    final touched = ui.lastTouched.value;
    if (touched != null) status = '${touched.$1}  ${touched.$2}';
    return (
      label: Project.patternLabel(idx),
      name: sl.patternSettings.value.name,
      queued: sl.queuedPatternIndex.value,
      status: status,
      live: live || touched != null,
    );
  }

  Widget _content(_PatternLine x) {
    final queued = x.queued;
    return Semantics(
      label: 'Pattern ${x.label} ${x.name}, ${x.status}'
          '${queued == null ? '' : ', next ${Project.patternLabel(queued)}'}',
      excludeSemantics: true,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Flexible(
                flex: 2,
                child: Text(
                  x.label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  style:
                      PulseText.mono.copyWith(color: Pc.accent, fontSize: 13),
                ),
              ),
              const Flexible(flex: 1, child: SizedBox(width: 8)),
              Flexible(
                flex: 8,
                child: Text(
                  x.name,
                  key: const ValueKey<String>('pattern-name'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: PulseText.title.copyWith(fontSize: 15),
                ),
              ),
              if (queued != null) ...<Widget>[
                const Flexible(flex: 1, child: SizedBox(width: 6)),
                Flexible(flex: 2, child: BlinkBuilder(
                  builder: (context, on) => Text(
                    '→ ${Project.patternLabel(queued)}',
                    maxLines: 1,
                    softWrap: false,
                    style: PulseText.mono.copyWith(
                      fontSize: 12,
                      color: on ? Pc.accent : Pc.textDim,
                    ),
                  ),
                )),
              ],
            ],
          ),
          Text(
            x.status,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: PulseText.muted.copyWith(
              fontSize: 11,
              color: x.live ? Pc.text : Pc.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

/// Playhead bar (one cell per played step); repaints only.
class _StepBar extends StatelessWidget {
  const _StepBar();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: Select<(int, int)>(
          listenable: gb.sequencer,
          select: () => (gb.sequencer.lengthSteps, gb.sequencer.selectedBar),
          builder: (context, s, _) => SizedBox(
            height: 3,
            child: CustomPaint(
              size: Size.infinite,
              painter: _StepBarPainter(
                playhead: gb.transport.playhead,
                length: s.$1,
                track: Pc.panelHigh,
                bar: Pc.accent.withValues(alpha: 0.35),
                head: Pc.accent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StepBarPainter extends CustomPainter {
  _StepBarPainter({
    required this.playhead,
    required this.length,
    required this.track,
    required this.bar,
    required this.head,
  }) : super(repaint: playhead);

  final ValueListenable<int> playhead;
  final int length;
  final Color track;
  final Color bar;
  final Color head;

  @override
  void paint(Canvas canvas, Size size) {
    final n = length <= 0 ? 16 : length;
    canvas.drawRect(Offset.zero & size, Paint()..color = track);
    final step = playhead.value;
    if (step < 0) return;
    final w = size.width / n;
    final s = step % n;
    canvas.drawRect(Rect.fromLTWH(0, 0, w * s, size.height), Paint()..color = bar);
    canvas.drawRect(
      Rect.fromLTWH(w * s, 0, w, size.height),
      Paint()..color = head,
    );
  }

  @override
  bool shouldRepaint(_StepBarPainter old) =>
      old.length != length ||
      old.playhead != playhead ||
      old.track != track ||
      old.head != head;
}

// ---------------------------------------------------------------------------
// Pattern selection sheet
// ---------------------------------------------------------------------------

/// Pattern selection: search, all 256 slots (used ones first in the "Used"
/// filter), quick actions (new, duplicate, save as, settings, bank, export).
Future<void> showPatternSheet(BuildContext context) {
  final gb = SessionScope.of(context);
  final ui = UiScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(
      groovebox: gb,
      child: UiScope(state: ui, child: const _PatternSheet()),
    ),
  );
}

class _PatternSheet extends StatefulWidget {
  const _PatternSheet();

  @override
  State<_PatternSheet> createState() => _PatternSheetState();
}

class _PatternSheetState extends State<_PatternSheet> {
  String _query = '';
  bool _usedOnly = true;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    final sl = gb.slices;
    final q = _query.trim().toLowerCase();
    Widget action(String key, IconData icon, String label, VoidCallback onTap) =>
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ActionChip(
            key: ValueKey<String>(key),
            avatar: Icon(icon, size: 18),
            label: Text(label),
            onPressed: onTap,
          ),
        );
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Patterns', style: PulseText.title.copyWith(fontSize: 18)),
          ),
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: <Widget>[
                action('pattern-sheet-new', Icons.add_rounded, 'New',
                    () => unawaited(newPatternFlow(context))),
                action('pattern-sheet-duplicate', Icons.content_copy_rounded,
                    'Duplicate', () => unawaited(newPatternFlow(context, duplicate: true))),
                action('pattern-sheet-save-as', Icons.save_as_rounded, 'Save as…',
                    () => unawaited(saveAsFlow(context))),
                action('pattern-sheet-settings', Icons.tune_rounded, 'Settings',
                    () => unawaited(openPage(context, PulsePage.patternSettings))),
                action('pattern-sheet-bank', Icons.library_music_rounded, 'Bank',
                    () => unawaited(openPage(context, PulsePage.patternBank))),
                action('pattern-sheet-export', Icons.file_download_rounded,
                    'Export WAV', () => unawaited(showAudioExportSheet(context))),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('pattern-sheet-search'),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      hintText: 'Search name or slot (A01…D64)',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  key: const ValueKey<String>('pattern-sheet-used'),
                  label: const Text('Used'),
                  selected: _usedOnly,
                  onSelected: (v) => setState(() => _usedOnly = v),
                ),
              ],
            ),
          ),
          Expanded(
            child: Select<(PatternListSlice, int, int, int?)>(
              listenable: Listenable.merge(<Listenable>[
                sl.patternList,
                sl.currentPatternIndex,
                sl.playingPatternIndex,
                sl.queuedPatternIndex,
              ]),
              select: () => (
                sl.patternList.value,
                sl.currentPatternIndex.value,
                sl.playingPatternIndex.value,
                sl.queuedPatternIndex.value,
              ),
              builder: (context, s, _) {
                final (list, current, playingIdx, queued) = s;
                final playing = gb.transport.isPlaying;
                final indices = <int>[
                  for (var i = 0; i < Project.patternCount; i++)
                    if ((!_usedOnly || q.isNotEmpty || list.isUsed(i) || i == current) &&
                        (q.isEmpty ||
                            list.name(i).toLowerCase().contains(q) ||
                            '${i + 1}' == q ||
                            Project.patternLabel(i).toLowerCase() == q))
                      i,
                ];
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                  itemCount: indices.length,
                  itemExtent: 52,
                  itemBuilder: (context, n) {
                    final i = indices[n];
                    final used = list.isUsed(i);
                    final sel = i == current;
                    return PatternRow(
                      key: ValueKey<String>('pattern-sheet-$i'),
                      index: i,
                      name: list.name(i),
                      used: used,
                      selected: sel,
                      playing: playing && i == playingIdx,
                      queued: i == queued,
                      onTap: () {
                        pc.select(i);
                        Navigator.of(context).maybePop();
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Appearance
// ---------------------------------------------------------------------------

/// Theme (system / light / dark) and accent colour.
Future<void> showAppearanceSheet(BuildContext context) {
  final theme = ThemeScope.maybeOf(context);
  if (theme == null) return Future<void>.value();
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    builder: (_) => AppearancePanel(controller: theme),
  );
}

/// Theme mode segmented control + accent swatches (sheet / settings page).
class AppearancePanel extends StatelessWidget {
  const AppearancePanel({super.key, required this.controller, this.padding});

  final ThemeController controller;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Padding(
        padding: padding ?? const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('Appearance', style: PulseText.title.copyWith(fontSize: 18)),
            const SizedBox(height: 16),
            Text('Theme', style: PulseText.title),
            const SizedBox(height: 8),
            SegmentedButton<ThemePref>(
              key: const ValueKey<String>('theme-mode'),
              segments: <ButtonSegment<ThemePref>>[
                for (final p in ThemePref.values)
                  ButtonSegment<ThemePref>(
                    value: p,
                    label: Text(p.label, key: ValueKey<String>('theme-${p.name}')),
                    icon: Icon(p.icon),
                  ),
              ],
              selected: <ThemePref>{controller.mode},
              showSelectedIcon: false,
              onSelectionChanged: (s) => controller.setMode(s.first),
            ),
            const SizedBox(height: 20),
            Text('Accent colour', style: PulseText.title),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: <Widget>[
                for (var i = 0; i < kAccentPresets.length; i++)
                  _Swatch(
                    key: ValueKey<String>('accent-$i'),
                    color: kAccentPresets[i].seed,
                    name: kAccentPresets[i].name,
                    selected: controller.accent == i,
                    onTap: () => controller.setAccent(i),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    super.key,
    required this.color,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: name,
      child: Semantics(
        button: true,
        selected: selected,
        label: 'Accent $name',
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: AnimatedContainer(
            duration: PulseTheme.motion,
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? Pc.text : Colors.transparent,
                width: 3,
              ),
            ),
            child: selected
                ? Icon(Icons.check_rounded, color: readableOn(color))
                : null,
          ),
        ),
      ),
    );
  }
}


/// The Pulsebox mark (a loudspeaker box with bass pressure waves). Two
/// renditions keep the waves readable on dark and light backgrounds.
class PulseboxLogo extends StatelessWidget {
  const PulseboxLogo({super.key, this.height = 34});

  final double height;

  @override
  Widget build(BuildContext context) {
    final asset = Pc.isDark ? 'assets/logo/mark_dark.png' : 'assets/logo/mark_light.png';
    return Tooltip(
      message: 'Pulsebox',
      child: Image.asset(
        asset,
        key: const ValueKey<String>('pulsebox-logo'),
        height: height,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'Pulsebox',
      ),
    );
  }
}
