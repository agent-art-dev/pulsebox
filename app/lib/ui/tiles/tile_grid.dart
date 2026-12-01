import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../theme/pulse_theme.dart';
import '../pages/menu.dart';
import '../widgets/select.dart';
import 'fx_tile.dart';
import 'library_tiles.dart';
import 'pads_tile.dart';
import 'recordings_tile.dart';
import 'ribbon_tile.dart';
import 'song_tile.dart';
import 'sound_tile.dart';
import 'steps_tile.dart';
import 'tile_help.dart';
import 'tile_layout.dart';
import 'touch_tiles.dart';
import 'tube_tile.dart';

/// Grid geometry for a viewport width: columns and the aspect ratio of one
/// cell. Below 600 px the main screen is a single-column list of tiles with
/// natural heights (aspect is unused there); 2 columns < 900, 3 < 1600, 4
/// above, 6:5 cells. Tiles span 1 or 2 columns ([TileLayoutController.span]).
({int columns, double aspect}) tileGeometry(double width) {
  final cols = width < 600
      ? 1
      : width < 900
      ? 2
      : width < 1600
      ? 3
      : 4;
  return (columns: cols, aspect: 6 / 5);
}

/// How a tile's body is laid out in a grid cell.
enum _Body { scroll, fill }

_Body _bodyOf(TileId t) => switch (t) {
  TileId.fxSlots || TileId.song || TileId.sampler || TileId.tube || TileId.recordings => _Body.scroll,
  _ => _Body.fill,
};

Widget _contentOf(TileId t) => switch (t) {
  TileId.pads => const PadsTile(),
  TileId.sound => const SoundTile(),
  TileId.steps => const StepsTile(),
  TileId.parts => const PartsTile(),
  TileId.touch => const TouchTile(),
  TileId.patterns => const PatternsTile(),
  TileId.masterFx => const MasterFxTile(),
  TileId.fxSlots => const FxSlotsTile(),
  TileId.song => const SongTile(),
  TileId.sampler => const SamplerTile(),
  TileId.ribbon => const RibbonTile(),
  TileId.tube => const TubeTile(),
  TileId.recordings => const RecordingsTile(),
};

/// Body height in the phone list for tiles whose content needs a bounded
/// height; null = natural height.
double? phoneBodyHeight(TileId t, double width) => switch (t) {
  TileId.touch => kTouchReadoutHeight + 8 + 52 + (width * 0.8).clamp(220.0, 360.0),
  TileId.masterFx =>
    56 + kTouchReadoutHeight + 8 + (width * 0.75).clamp(200.0, 340.0),
  TileId.ribbon => 296,
  _ => null,
};

/// Header extra (next to the title).
Widget? _headerExtra(TileId t) => switch (t) {
  TileId.steps => const SelectedPartBadge(),
  _ => null,
};

/// Full page behind a tile ("Open …" in the tile menu).
PulsePage? _pageOf(TileId t) => switch (t) {
  TileId.pads => PulsePage.patternSets,
  TileId.sound => PulsePage.partSettings,
  TileId.steps => PulsePage.stepEdit,
  TileId.parts => PulsePage.partUtility,
  TileId.touch => PulsePage.patternSettings,
  TileId.patterns => PulsePage.patternBank,
  TileId.masterFx => PulsePage.patternSettings,
  TileId.fxSlots => PulsePage.patternSettings,
  TileId.song => PulsePage.song,
  TileId.sampler => PulsePage.sampler,
  TileId.ribbon => PulsePage.patternSettings,
  TileId.tube => PulsePage.settings,
  TileId.recordings => PulsePage.recordings,
};

/// The main screen below the top bar: a rearrangeable grid of 1×1 / 2×1
/// tiles (≥ 600 px) or a single-column list of collapsible tiles with
/// natural heights (phones). Rebuilds only on layout changes.
class TileGrid extends StatelessWidget {
  const TileGrid({super.key});

  static const double gap = 8;

  @override
  Widget build(BuildContext context) {
    final layout = TileLayoutScope.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final g = tileGeometry(c.maxWidth);
        return ListenableBuilder(
          listenable: layout,
          builder: (context, _) {
            RebuildStats.hit('tile-grid');
            final tiles = layout.visible;
            final slivers = <Widget>[
              if (layout.editing) const SliverToBoxAdapter(child: _EditBar()),
              if (g.columns == 1)
                _phoneList(tiles, layout, c.maxWidth)
              else
                _grid(tiles, layout, c.maxWidth, g.columns, g.aspect, c.maxHeight),
              if (tiles.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      children: <Widget>[
                        Text('All tiles are hidden.', style: PulseText.body),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: layout.reset,
                          child: const Text('Reset layout'),
                        ),
                      ],
                    ),
                  ),
                ),
            ];
            return CustomScrollView(
              key: const PageStorageKey<String>('tile-grid'),
              slivers: slivers,
            );
          },
        );
      },
    );
  }

  Widget _grid(
    List<TileId> tiles,
    TileLayoutController layout,
    double width,
    int columns,
    double aspect,
    double viewport,
  ) {
    final cellW = (width - gap * 2 - gap * (columns - 1)) / columns;
    // A row never exceeds the visible height (landscape phones).
    final maxRow = viewport.isFinite ? (viewport - gap * 2).clamp(240.0, 420.0) : 420.0;
    final rowH = (cellW / aspect).clamp(240.0, maxRow).toDouble();
    final rows = packTiles(tiles, columns, layout.span);
    var index = 0;
    final starts = <int>[];
    for (final r in rows) {
      starts.add(index);
      index += r.length;
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(gap, gap, gap, gap * 2),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, r) {
            final row = rows[r];
            final cells = <Widget>[];
            for (var k = 0; k < row.length; k++) {
              final p = row[k];
              final w = cellW * p.span + gap * (p.span - 1);
              if (k > 0) cells.add(const SizedBox(width: gap));
              cells.add(
                SizedBox(
                  width: w,
                  child: _Cell(
                    key: ValueKey<TileId>(p.id),
                    id: p.id,
                    index: tiles.indexOf(p.id),
                    count: tiles.length,
                    editing: layout.editing,
                    phone: false,
                    wide: p.span > 1,
                    size: Size(w, rowH),
                  ),
                ),
              );
            }
            return Padding(
              padding: EdgeInsets.only(bottom: r == rows.length - 1 ? 0 : gap),
              child: SizedBox(
                height: rowH,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: cells,
                ),
              ),
            );
          },
          childCount: rows.length,
        ),
      ),
    );
  }

  Widget _phoneList(List<TileId> tiles, TileLayoutController layout, double width) {
    final bodyW = width - gap * 2 - 12 * 2;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(gap, gap, gap, gap * 3),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, i) => Padding(
            padding: const EdgeInsets.only(bottom: gap),
            child: _Cell(
              key: ValueKey<TileId>(tiles[i]),
              id: tiles[i],
              index: i,
              count: tiles.length,
              editing: layout.editing,
              phone: true,
              wide: false,
              bodyHeight: phoneBodyHeight(tiles[i], bodyW),
              size: Size(width - gap * 2, 64),
            ),
          ),
          childCount: tiles.length,
          findChildIndexCallback: (key) {
            if (key is ValueKey<TileId>) {
              final i = tiles.indexOf(key.value);
              return i < 0 ? null : i;
            }
            return null;
          },
        ),
      ),
    );
  }
}

/// A tile plus, in edit mode, drag & drop.
class _Cell extends StatelessWidget {
  const _Cell({
    super.key,
    required this.id,
    required this.index,
    required this.count,
    required this.editing,
    required this.phone,
    required this.wide,
    required this.size,
    this.bodyHeight,
  });

  final TileId id;
  final int index;
  final int count;
  final bool editing;
  final bool phone;
  final bool wide;
  final Size size;
  final double? bodyHeight;

  @override
  Widget build(BuildContext context) {
    final frame = TileFrame(
      id: id,
      index: index,
      count: count,
      editing: editing,
      phone: phone,
      wide: wide,
      bodyHeight: bodyHeight,
    );
    if (!editing) return frame;
    final layout = TileLayoutScope.of(context);
    final feedback = Material(
      color: Colors.transparent,
      child: SizedBox.fromSize(
        size: size,
        child: Opacity(
          opacity: 0.9,
          child: Container(
            decoration: BoxDecoration(
              color: Pc.panelHigh,
              borderRadius: BorderRadius.circular(PulseTheme.radiusTile),
              border: Border.all(color: Pc.accent, width: 2),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(id.icon, color: Pc.accent),
                const SizedBox(width: 8),
                Text(id.title, style: PulseText.title),
              ],
            ),
          ),
        ),
      ),
    );
    return DragTarget<TileId>(
      onWillAcceptWithDetails: (d) => d.data != id,
      onAcceptWithDetails: (d) => layout.moveTo(d.data, id),
      builder: (context, candidates, _) => LongPressDraggable<TileId>(
        data: id,
        feedback: feedback,
        childWhenDragging: Opacity(opacity: 0.3, child: frame),
        child: AnimatedContainer(
          duration: PulseTheme.motion,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PulseTheme.radiusTile + 2),
            border: Border.all(
              color: candidates.isNotEmpty ? Pc.accent : Pc.panelEdge,
              width: 2,
            ),
          ),
          child: frame,
        ),
      ),
    );
  }
}

enum _TileAction { up, down, wide, hide, open, help }

/// One tile: header (icon, title, optional extra, size / drag handle in edit
/// mode, menu; on phones tap the header to collapse) and the body.
class TileFrame extends StatelessWidget {
  const TileFrame({
    super.key,
    required this.id,
    required this.index,
    required this.count,
    required this.editing,
    this.phone = false,
    this.wide = false,
    this.bodyHeight,
  });

  final TileId id;
  final int index;
  final int count;
  final bool editing;

  /// Phone list: natural height, collapsible.
  final bool phone;

  /// Spans two grid columns.
  final bool wide;

  /// Phone list: fixed body height (null = natural).
  final double? bodyHeight;

  @override
  Widget build(BuildContext context) {
    RebuildStats.hit('tile-frame');
    final layout = TileLayoutScope.of(context);
    final collapsed = phone && layout.isCollapsed(id);
    final page = _pageOf(id);
    final primary = id.isPerformance;
    Widget body = _contentOf(id);
    if (!phone && _bodyOf(id) == _Body.scroll) {
      body = SingleChildScrollView(child: body);
    }
    if (phone && bodyHeight != null) {
      body = SizedBox(height: bodyHeight, child: body);
    }
    // Own PageStorage identifier per tile: inner scrollables (pager, lists)
    // must not restore the offset of the outer tile list (same identifier
    // otherwise, since 'tile-grid' would be their only PageStorageKey).
    body = KeyedSubtree(
      key: PageStorageKey<String>('tile-body-${id.name}'),
      child: body,
    );
    if (editing) body = IgnorePointer(child: body);
    final extra = editing || collapsed ? null : _headerExtra(id);

    final menu = PopupMenuButton<_TileAction>(
      key: ValueKey<String>('tile-menu-${id.name}'),
      tooltip: '${id.title} options',
      icon: Icon(Icons.more_horiz_rounded, color: Pc.textMuted),
      onSelected: (a) {
        switch (a) {
          case _TileAction.up:
            layout.moveBy(id, -1);
          case _TileAction.down:
            layout.moveBy(id, 1);
          case _TileAction.wide:
            layout.toggleSpan(id);
          case _TileAction.hide:
            layout.hide(id);
          case _TileAction.open:
            if (page != null) unawaited(openPage(context, page));
          case _TileAction.help:
            unawaited(showTileHelp(context, id));
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<_TileAction>>[
        if (page != null)
          PopupMenuItem<_TileAction>(
            value: _TileAction.open,
            child: Text('Open ${page.title.toLowerCase()}'),
          ),
        PopupMenuItem<_TileAction>(
          key: ValueKey<String>('tile-help-${id.name}'),
          value: _TileAction.help,
          child: const Row(
            children: <Widget>[
              Icon(Icons.info_outline_rounded, size: 18),
              SizedBox(width: 8),
              Text('Help'),
            ],
          ),
        ),
        PopupMenuItem<_TileAction>(
          value: _TileAction.up,
          enabled: index > 0,
          child: const Text('Move up'),
        ),
        PopupMenuItem<_TileAction>(
          value: _TileAction.down,
          enabled: index < count - 1,
          child: const Text('Move down'),
        ),
        if (!phone)
          PopupMenuItem<_TileAction>(
            key: ValueKey<String>('tile-span-${id.name}'),
            value: _TileAction.wide,
            child: Text(layout.isWide(id) ? 'Make narrow (1×1)' : 'Make wide (2×1)'),
          ),
        PopupMenuItem<_TileAction>(
          key: ValueKey<String>('tile-hide-${id.name}'),
          value: _TileAction.hide,
          child: const Text('Hide tile'),
        ),
      ],
    );

    final title = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(id.icon, size: 18, color: primary ? Pc.accent : Pc.textMuted),
        const SizedBox(width: 8),
        Flexible(
          child: Semantics(
            header: true,
            child: Text(
              id.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PulseText.title,
            ),
          ),
        ),
      ],
    );

    final header = SizedBox(
      height: phone ? 44 : 40,
      child: Row(
        children: <Widget>[
          Expanded(
            flex: extra == null ? 1 : 2,
            child: phone
                ? Semantics(
                    button: true,
                    expanded: !collapsed,
                    label: collapsed ? 'Expand ${id.title}' : 'Collapse ${id.title}',
                    excludeSemantics: true,
                    onTap: () => layout.toggleCollapsed(id),
                    child: InkWell(
                      key: ValueKey<String>('tile-collapse-${id.name}'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => layout.toggleCollapsed(id),
                      child: Row(
                        children: <Widget>[
                          Flexible(child: Align(alignment: Alignment.centerLeft, child: title)),
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: collapsed ? -0.25 : 0,
                            duration: PulseTheme.motion,
                            child: Icon(
                              Icons.expand_more_rounded,
                              size: 20,
                              color: Pc.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : Align(alignment: Alignment.centerLeft, child: title),
          ),
          if (extra != null) ...<Widget>[
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: Align(alignment: Alignment.centerRight, child: extra),
            ),
          ],
          if (editing && !phone)
            IconButton(
              key: ValueKey<String>('tile-size-${id.name}'),
              tooltip: wide ? 'Make narrow (1×1)' : 'Make wide (2×1)',
              onPressed: () => layout.toggleSpan(id),
              icon: Icon(
                wide ? Icons.close_fullscreen_rounded : Icons.open_in_full_rounded,
                color: Pc.accent,
                size: 20,
              ),
            ),
          if (editing)
            Draggable<TileId>(
              data: id,
              feedback: Material(
                color: Colors.transparent,
                child: Chip(
                  avatar: Icon(id.icon, size: 18),
                  label: Text(id.title),
                ),
              ),
              child: Tooltip(
                triggerMode: TooltipTriggerMode.manual,
                message: 'Drag to move ${id.title}',
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(Icons.drag_indicator_rounded, color: Pc.accent),
                ),
              ),
            ),
          menu,
        ],
      ),
    );

    return Semantics(
      container: true,
      label: '${id.title} tile',
      child: Container(
        key: ValueKey<String>('tile-${id.name}'),
        decoration: BoxDecoration(
          color: Pc.panel,
          borderRadius: BorderRadius.circular(PulseTheme.radiusTile),
        ),
        padding: EdgeInsets.fromLTRB(12, 2, 4, collapsed ? 2 : 12),
        child: phone
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  header,
                  if (!collapsed) ...<Widget>[
                    const SizedBox(height: 4),
                    Padding(padding: const EdgeInsets.only(right: 8), child: body),
                  ],
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  header,
                  const SizedBox(height: 4),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: body,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Shown above the tiles while editing the layout.
class _EditBar extends StatelessWidget {
  const _EditBar();

  @override
  Widget build(BuildContext context) {
    final layout = TileLayoutScope.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(Pc.accent.withValues(alpha: 0.12), Pc.panel),
        borderRadius: BorderRadius.circular(PulseTheme.radiusTile),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Text(
            'Long-press or use the handle to move tiles; '
            '⤢ switches a tile between 1×1 and 2×1.',
            style: PulseText.body,
          ),
          OutlinedButton.icon(
            key: const ValueKey<String>('layout-add'),
            onPressed: () => unawaited(showAddTileSheet(context)),
            icon: const Icon(Icons.add_rounded),
            label: Text('Add tile (${layout.hidden.length})'),
          ),
          OutlinedButton.icon(
            key: const ValueKey<String>('layout-reset'),
            onPressed: layout.reset,
            icon: const Icon(Icons.restart_alt_rounded),
            label: const Text('Reset layout'),
          ),
          FilledButton(
            key: const ValueKey<String>('layout-done'),
            onPressed: () => layout.setEditing(false),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }
}

/// Lists hidden tiles; tapping one shows it again.
Future<void> showAddTileSheet(BuildContext context) {
  final layout = TileLayoutScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    builder: (context) => ListenableBuilder(
      listenable: layout,
      builder: (context, _) {
        final hidden = layout.hidden;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Add tile', style: PulseText.title.copyWith(fontSize: 18)),
              ),
              if (hidden.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('All tiles are visible.', style: PulseText.muted),
                ),
              for (final t in hidden)
                ListTile(
                  key: ValueKey<String>('add-tile-${t.name}'),
                  leading: Icon(t.icon, color: Pc.accent),
                  title: Text(t.title),
                  trailing: const Icon(Icons.add_rounded),
                  onTap: () => layout.show(t),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    ),
  );
}
