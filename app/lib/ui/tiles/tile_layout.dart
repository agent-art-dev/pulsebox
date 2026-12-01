import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../prefs/ui_prefs_store.dart';

/// The tiles of the main screen. Order of declaration = default order.
///
/// v4 (UI redesign): the Transport tile is gone (the top bar is the
/// transport) and Oscillator / Filter / Modulation / Amp / Insert FX are one
/// [sound] tile. Saved layouts with the old ids load fine (see [byName]).
/// Declaration order = default tile order (user requirement: Master FX,
/// Patterns, Parts, the sound editor, Pads, then the rest).
enum TileId {
  masterFx('Master FX', Icons.blur_on_rounded),
  patterns('Patterns', Icons.library_music_rounded),
  parts('Parts', Icons.view_list_rounded),
  sound('Sound', Icons.waves_rounded),
  pads('Pads', Icons.grid_view_rounded),
  steps('Steps', Icons.view_week_rounded),
  touch('Touch pad', Icons.gesture_rounded),
  fxSlots('FX slots', Icons.tune_rounded),
  song('Song', Icons.queue_music_rounded),
  sampler('Sampler', Icons.graphic_eq_rounded),
  ribbon('Ribbon', Icons.swipe_rounded),
  tube('Tube', Icons.local_fire_department_rounded),
  recordings('Recordings', Icons.library_music_outlined);

  const TileId(this.title, this.icon);
  final String title;
  final IconData icon;

  /// Old tile ids (layout v1) that now live in the Sound tile.
  static const Set<String> legacySoundIds = <String>{
    'osc',
    'filter',
    'mod',
    'amp',
    'ifx',
  };

  /// Old tile ids that were removed without a replacement.
  static const Set<String> removedIds = <String>{'transport'};

  /// Resolves a stored id, mapping legacy ids ([legacySoundIds] → [sound]);
  /// null for unknown / removed ids.
  static TileId? byName(Object? name) {
    if (name is! String) return null;
    if (legacySoundIds.contains(name)) return TileId.sound;
    for (final t in values) {
      if (t.name == name) return t;
    }
    return null;
  }

  /// Default width in grid columns where the grid has ≥ 2 columns.
  int get defaultSpan => switch (this) {
    TileId.pads || TileId.steps || TileId.touch => 2,
    _ => 1,
  };

  /// Performance surfaces are visually primary.
  bool get isPerformance => switch (this) {
    TileId.pads || TileId.steps || TileId.touch || TileId.masterFx => true,
    _ => false,
  };
}

/// One placed tile of a packed grid row.
typedef PlacedTile = ({TileId id, int span});

/// Packs [tiles] (in order) into rows of [columns] cells. A tile spans
/// `span(t)` cells (clamped to 1..columns). When a wide tile does not fit
/// the rest of a row it starts the next row and later 1-cell tiles fill the
/// gap first ("dense" packing), so rows stay full where possible.
List<List<PlacedTile>> packTiles(
  List<TileId> tiles,
  int columns,
  int Function(TileId t) span,
) {
  final rows = <List<PlacedTile>>[];
  final used = <int>[];
  for (final t in tiles) {
    final s = span(t).clamp(1, columns < 1 ? 1 : columns).toInt();
    var placed = false;
    // Fill the earliest gap of a previous row (dense) – but only rows before
    // the last one keep gaps; the last row is still being filled in order.
    for (var r = 0; r < rows.length; r++) {
      if (used[r] + s <= columns) {
        rows[r].add((id: t, span: s));
        used[r] += s;
        placed = true;
        break;
      }
    }
    if (!placed) {
      rows.add(<PlacedTile>[(id: t, span: s)]);
      used.add(s);
    }
  }
  return rows;
}

/// Order, visibility, size (1×1 / 2×1) and collapse state of the main-screen
/// tiles, edit mode, persistence (layout v2), plus other small UI
/// preferences stored with it ([extra]).
class TileLayoutController extends ChangeNotifier {
  TileLayoutController(this._store);

  final UiPrefsStore _store;
  List<TileId> _order = List<TileId>.of(TileId.values);
  final Set<TileId> _hidden = <TileId>{};
  final Map<TileId, int> _spans = <TileId, int>{};
  final Set<TileId> _collapsed = <TileId>{};
  final Map<String, Object?> _extras = <String, Object?>{};
  bool _editing = false;
  bool _disposed = false;
  bool _loaded = false;

  /// Visible tiles in display order.
  List<TileId> get visible =>
      List<TileId>.unmodifiable(_order.where((t) => !_hidden.contains(t)));

  /// Hidden tiles (for "Add tile").
  List<TileId> get hidden =>
      List<TileId>.unmodifiable(_order.where(_hidden.contains));

  bool get editing => _editing;

  /// Whether [load] has completed (with or without saved data).
  bool get loaded => _loaded;

  bool isHidden(TileId t) => _hidden.contains(t);

  /// Width in grid columns (1 or 2) where the grid has ≥ 2 columns.
  int span(TileId t) => _spans[t] ?? t.defaultSpan;

  bool isWide(TileId t) => span(t) >= 2;

  /// Phone list: tile shows only its header.
  bool isCollapsed(TileId t) => _collapsed.contains(t);

  /// Loads the saved layout (keeps the default on failure). Accepts layout
  /// v1 (with the removed `transport` tile and the five sound tiles).
  Future<void> load() async {
    final data = await _store.load();
    if (_disposed) return;
    _loaded = true;
    if (data == null) {
      _extrasLoaded.value++;
      return;
    }
    final order = <TileId>[];
    final rawOrder = data['order'];
    if (rawOrder is List<Object?>) {
      for (final n in rawOrder) {
        final t = TileId.byName(n);
        if (t != null && !order.contains(t)) order.add(t);
      }
    }
    for (final t in TileId.values) {
      if (!order.contains(t)) order.add(t);
    }
    final hidden = <TileId>{};
    final rawHidden = data['hidden'];
    if (rawHidden is List<Object?>) {
      final legacySoundHidden = <String>{};
      for (final n in rawHidden) {
        if (n is String && TileId.legacySoundIds.contains(n)) {
          legacySoundHidden.add(n);
          continue;
        }
        final t = TileId.byName(n);
        if (t != null) hidden.add(t);
      }
      // The sound tile stays visible unless all of its old parts were hidden.
      if (legacySoundHidden.length == TileId.legacySoundIds.length) {
        hidden.add(TileId.sound);
      }
    }
    final spans = <TileId, int>{};
    final rawSpans = data['spans'];
    if (rawSpans is Map<Object?, Object?>) {
      for (final e in rawSpans.entries) {
        final t = TileId.byName(e.key);
        final v = e.value;
        if (t != null && v is num) spans[t] = v.toInt().clamp(1, 2).toInt();
      }
    }
    final collapsed = <TileId>{};
    final rawCollapsed = data['collapsed'];
    if (rawCollapsed is List<Object?>) {
      for (final n in rawCollapsed) {
        final t = TileId.byName(n);
        if (t != null) collapsed.add(t);
      }
    }
    final rawExtras = data['extras'];
    if (rawExtras is Map<Object?, Object?>) {
      for (final e in rawExtras.entries) {
        _extras[e.key.toString()] = e.value;
      }
    }
    _order = order;
    _hidden
      ..clear()
      ..addAll(hidden);
    _spans
      ..clear()
      ..addAll(spans);
    _collapsed
      ..clear()
      ..addAll(collapsed);
    notifyListeners();
    _extrasLoaded.value++;
  }

  /// Other UI preferences stored with the layout (`lowPower`, theme, …).
  /// Changing them saves but does not notify layout listeners (no grid
  /// rebuild).
  Object? extra(String key) => _extras[key];

  void setExtra(String key, Object? value) {
    if (_extras[key] == value) return;
    _extras[key] = value;
    unawaited(_store.save(toJson()));
  }

  /// Bumped after [load] has read the extras.
  final ValueNotifier<int> _extrasLoaded = ValueNotifier<int>(0);
  ValueListenable<int> get extrasLoaded => _extrasLoaded;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 2,
    'order': <String>[for (final t in _order) t.name],
    'hidden': <String>[for (final t in _order) if (_hidden.contains(t)) t.name],
    if (_spans.isNotEmpty)
      'spans': <String, int>{for (final e in _spans.entries) e.key.name: e.value},
    if (_collapsed.isNotEmpty)
      'collapsed': <String>[for (final t in _order) if (_collapsed.contains(t)) t.name],
    if (_extras.isNotEmpty) 'extras': Map<String, Object?>.of(_extras),
  };

  void _changed() {
    notifyListeners();
    unawaited(_store.save(toJson()));
  }

  void setEditing(bool v) {
    if (_editing == v) return;
    _editing = v;
    notifyListeners();
  }

  /// Moves [tile] to the position of [target] (drag & drop).
  void moveTo(TileId tile, TileId target) {
    if (tile == target) return;
    final to = _order.indexOf(target);
    _order.remove(tile);
    _order.insert(to.clamp(0, _order.length).toInt(), tile);
    _changed();
  }

  /// Moves [tile] by [delta] positions among the visible tiles.
  void moveBy(TileId tile, int delta) {
    final vis = visible;
    final i = vis.indexOf(tile);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= vis.length) return;
    moveTo(tile, vis[j]);
  }

  void hide(TileId tile) {
    if (_hidden.add(tile)) _changed();
  }

  void show(TileId tile) {
    if (_hidden.remove(tile)) _changed();
  }

  /// Sets the width of [tile] in grid columns (1 or 2).
  void setSpan(TileId tile, int span) {
    final s = span.clamp(1, 2).toInt();
    if (this.span(tile) == s && _spans.containsKey(tile)) return;
    _spans[tile] = s;
    _changed();
  }

  /// 1×1 ↔ 2×1.
  void toggleSpan(TileId tile) => setSpan(tile, isWide(tile) ? 1 : 2);

  void setCollapsed(TileId tile, bool collapsed) {
    final changed = collapsed ? _collapsed.add(tile) : _collapsed.remove(tile);
    if (changed) _changed();
  }

  void toggleCollapsed(TileId tile) => setCollapsed(tile, !isCollapsed(tile));

  void reset() {
    _order = List<TileId>.of(TileId.values);
    _hidden.clear();
    _spans.clear();
    _collapsed.clear();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _extrasLoaded.dispose();
    super.dispose();
  }
}

/// Provides the [TileLayoutController].
class TileLayoutScope extends InheritedWidget {
  const TileLayoutScope({super.key, required this.layout, required super.child});

  final TileLayoutController layout;

  static TileLayoutController of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TileLayoutScope>()!.layout;

  static TileLayoutController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TileLayoutScope>()?.layout;

  @override
  bool updateShouldNotify(TileLayoutScope oldWidget) =>
      !identical(layout, oldWidget.layout);
}
