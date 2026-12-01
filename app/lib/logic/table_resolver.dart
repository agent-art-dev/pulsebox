import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';

/// Maps table references stored by *name* (or *query*) in the model to the
/// indices of the running engine's tables.
///
/// Query syntax (used by factory content and the v1 migration):
/// `alt1|alt2|...#category` – alternatives are tried in order with
/// [EngineTables.tryResolve] (case-insensitive, fuzzy); the optional
/// `#category` ([OscCategory] / [FilterCategory] enum name) is preferred and
/// used as fallback. Unknown names keep a valid stored index, else 0.
///
/// After resolution every name is replaced by the real table entry name, so
/// files store real names. Results are cached per query.
final class TableResolver {
  TableResolver(this.tables);

  final EngineTables tables;
  final Map<(PeTable, String), int?> _cache = <(PeTable, String), int?>{};

  /// Resolves [query] in [table]; null when nothing matches.
  int? tryResolve(PeTable table, String query) {
    if (query.trim().isEmpty) return null;
    return _cache.putIfAbsent((table, query), () {
      final hash = query.lastIndexOf('#');
      final names = hash < 0 ? query : query.substring(0, hash);
      final catName = hash < 0 ? null : query.substring(hash + 1).trim();
      final category = catName == null ? null : _category(table, catName);
      return tables.tryResolve(table, names, category: category);
    });
  }

  static int? _category(PeTable table, String name) {
    if (table == PeTable.osc) {
      for (final c in OscCategory.values) {
        if (c.name.toLowerCase() == name.toLowerCase()) return c.value;
      }
    } else if (table == PeTable.filter) {
      for (final c in FilterCategory.values) {
        if (c.name.toLowerCase() == name.toLowerCase()) return c.value;
      }
    }
    return null;
  }

  /// (index, real name) for a stored [index]/[name] pair.
  (int, String) resolveRef(PeTable table, int index, String name) {
    if (tables.count(table) == 0) return (index, name);
    // Already consistent: keep (cheap path for saved projects).
    if (name.isNotEmpty && tables.nameOf(table, index) == name) {
      return (index, name);
    }
    final found = tryResolve(table, name);
    final i = found ?? tables.clampIndex(table, index);
    return (i, tables.nameOf(table, i));
  }

  Part resolvePart(Part part) {
    var p = part;
    for (final param in const <PartParam>[
      PartParam.oscType,
      PartParam.filterType,
      PartParam.modType,
      PartParam.ifxType,
    ]) {
      final table = param.table!;
      final (i, n) = resolveRef(table, p[param].round(), p.tableName(param));
      if (i != p[param].round() || n != p.tableName(param)) {
        p = p.withTable(param, i, n);
      }
    }
    // WAVE of the (resolved) oscillator model, by name.
    final waves = tables.oscWaves(p.oscType);
    if (waves.isNotEmpty) {
      final stored = p.oscWave;
      final name = p.waveName;
      if (name.isNotEmpty &&
          !(stored >= 0 && stored < waves.length && waves[stored] == name)) {
        final w = tables.tryResolveWave(p.oscType, name) ??
            stored.clamp(0, waves.length - 1).toInt();
        p = p.withWave(w, waves[w]);
      } else if (name.isEmpty || stored >= waves.length) {
        final w = stored.clamp(0, waves.length - 1).toInt();
        p = p.withWave(w, waves[w]);
      }
    }
    return p;
  }

  GroovePattern resolvePattern(GroovePattern pattern) {
    var changed = false;
    final parts = <Part>[
      for (final part in pattern.parts)
        () {
          final r = resolvePart(part);
          if (!identical(r, part)) changed = true;
          return r;
        }(),
    ];
    var p = changed ? pattern.copyWith(parts: parts) : pattern;
    for (final (key, table, index) in <(String, PeTable, int)>[
      (PatternTable.groove, PeTable.groove, p.grooveType),
      (PatternTable.arp, PeTable.arp, p.arpType),
    ]) {
      final name = p.tableNames[key] ?? '';
      final (i, n) = resolveRef(table, index, name);
      if (i != index || n != name) p = p.withTable(key, i, n);
    }
    for (var s = 0; s < p.fx.length; s++) {
      final slot = p.fx[s];
      final (i, n) = resolveRef(PeTable.mfx, slot.type, slot.typeName);
      if (i != slot.type || n != slot.typeName) {
        p = p.withFx(s, slot.copyWith(type: i, typeName: n));
      }
    }
    return p;
  }

  /// Resolves every pattern. INIT slots stay identical (shared instance is
  /// resolved once and substituted).
  Project resolveProject(Project project) {
    final resolvedInit = resolvePattern(Project.initPattern);
    var changed = false;
    final patterns = <GroovePattern>[
      for (final p in project.patterns)
        if (identical(p, Project.initPattern))
          p
        else
          () {
            final r = resolvePattern(p);
            if (!identical(r, p)) changed = true;
            return r;
          }(),
    ];
    // The shared INIT instance itself cannot change identity; callers use
    // [initPattern] for new INIT slots.
    _resolvedInit = resolvedInit;
    return changed ? project.copyWith(patterns: patterns) : project;
  }

  GroovePattern? _resolvedInit;

  /// The INIT pattern resolved against these tables (used when pushing an
  /// empty slot to the engine).
  GroovePattern get initPattern =>
      _resolvedInit ??= resolvePattern(Project.initPattern);

  /// Resolves a pattern for the engine: INIT slots map to [initPattern].
  GroovePattern forEngine(Project project, int index) {
    final p = project.patterns[index];
    return identical(p, Project.initPattern) ? initPattern : p;
  }
}
