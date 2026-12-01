import 'constants.dart';

/// One entry of an engine name table (`pe_table_name` / `pe_table_category`).
final class TableEntry {
  const TableEntry(this.index, this.name, [this.category = 0]);

  final int index;
  final String name;

  /// [OscCategory] value for [PeTable.osc], [FilterCategory] value for
  /// [PeTable.filter], 0 otherwise.
  final int category;

  OscCategory get oscCategory => OscCategory.fromValue(category);
  FilterCategory get filterCategory => FilterCategory.fromValue(category);

  /// [PeTable.rom] entries: the ROM category.
  RomCategory? get romCategory => RomCategory.fromValue(category);

  /// [PeTable.osc] entries: the one-shot Drum ROM model (category 11).
  bool get isDrumRom => category == PeConst.oscCatDrumRom;

  /// [PeTable.osc] entries: a drum model (drum categories or Drum ROM).
  bool get isDrumOsc => OscCategory.isDrumValue(category);

  @override
  String toString() => 'TableEntry($index, $name, cat $category)';
}

/// Name and display unit of an OSC EDIT 1/2 or FX P1/P2 parameter
/// (`pe_osc_edit_name/unit`, `pe_fx_param_name/unit`).
final class EditParamInfo {
  const EditParamInfo(this.name, [this.unit = EditUnit.norm]);

  static const EditParamInfo unused = EditParamInfo('');

  /// '' = the model does not use this parameter.
  final String name;
  final EditUnit unit;

  bool get isUsed => name.isNotEmpty;

  @override
  String toString() => 'EditParamInfo($name, ${unit.name})';
}

/// Introspection of one oscillator model (v3): WAVE names and the meaning of
/// OSC EDIT 1 / EDIT 2.
final class OscInfo {
  const OscInfo({
    this.waves = const <String>[],
    this.edit1 = EditParamInfo.unused,
    this.edit2 = EditParamInfo.unused,
  });

  static const OscInfo none = OscInfo();

  /// WAVE sub-selections (empty = no WAVE selector).
  final List<String> waves;
  final EditParamInfo edit1;
  final EditParamInfo edit2;
}

/// Introspection of one FX type (v3): meaning of P1 / P2.
final class FxInfo {
  const FxInfo({
    this.p1 = EditParamInfo.unused,
    this.p2 = EditParamInfo.unused,
  });

  static const FxInfo none = FxInfo();

  final EditParamInfo p1;
  final EditParamInfo p2;
}

/// The engine's name tables (oscillators, filters, modulations, insert FX,
/// master FX, grooves, arpeggiator patterns, ROM waves) plus the v3
/// introspection data (osc waves / edit names, FX param names, chords).
///
/// The engine is the single source of truth for these names: native reads
/// them through `pe_table_*`, the web through `window.pulsebox.tables`.
/// [EngineTables.fallback] is a plausible built-in set used by the
/// `FakeAudioEngine` and when the real tables are unavailable.
///
/// Project files store table references by *name* (plus index). Use
/// [resolve] to map a stored or factory name to an index of this table set:
/// matching is case-insensitive and fuzzy, see [resolve].
final class EngineTables {
  EngineTables(
    Map<PeTable, List<TableEntry>> tables, {
    List<OscInfo>? oscInfo,
    List<FxInfo>? fxInfo,
    List<String>? chordNames,
  }) : _tables = <PeTable, List<TableEntry>>{
         for (final t in PeTable.values)
           t: List<TableEntry>.unmodifiable(tables[t] ?? const <TableEntry>[]),
       },
       oscInfo = List<OscInfo>.unmodifiable(oscInfo ?? const <OscInfo>[]),
       fxInfo = List<FxInfo>.unmodifiable(fxInfo ?? const <FxInfo>[]),
       chordNames = List<String>.unmodifiable(chordNames ?? const <String>[]);

  /// Per oscillator type (index = [PeTable.osc] index); may be shorter than
  /// the osc table (missing = [OscInfo.none]).
  final List<OscInfo> oscInfo;

  /// Per MFX type (index = [PeTable.mfx] index).
  final List<FxInfo> fxInfo;

  /// The 16 chord forms of the chord oscillator (`pe_chord_name`).
  final List<String> chordNames;

  /// Introspection of oscillator [oscType].
  OscInfo oscInfoAt(int oscType) =>
      (oscType >= 0 && oscType < oscInfo.length) ? oscInfo[oscType] : OscInfo.none;

  /// WAVE names of [oscType] (empty = no WAVE selector).
  List<String> oscWaves(int oscType) => oscInfoAt(oscType).waves;

  int oscWaveCount(int oscType) => oscWaves(oscType).length;

  String oscWaveName(int oscType, int wave) {
    final w = oscWaves(oscType);
    return (wave >= 0 && wave < w.length) ? w[wave] : '';
  }

  /// OSC EDIT [which] (1 or 2) of [oscType].
  EditParamInfo oscEdit(int oscType, int which) =>
      which == 2 ? oscInfoAt(oscType).edit2 : oscInfoAt(oscType).edit1;

  /// FX param [which] (1 or 2) of MFX type [fxType].
  EditParamInfo fxParam(int fxType, int which) {
    final f = (fxType >= 0 && fxType < fxInfo.length) ? fxInfo[fxType] : FxInfo.none;
    return which == 2 ? f.p2 : f.p1;
  }

  String chordName(int index) =>
      (index >= 0 && index < chordNames.length) ? chordNames[index] : '';

  /// Resolves a WAVE name/query (`'saw|pulse'`, fuzzy like [tryResolve]) of
  /// [oscType]; null when the model has no waves or nothing matches.
  int? tryResolveWave(int oscType, String query) {
    final waves = oscWaves(oscType);
    if (waves.isEmpty || query.trim().isEmpty) return null;
    final entries = <TableEntry>[
      for (var i = 0; i < waves.length; i++) TableEntry(i, waves[i]),
    ];
    for (final alt in query.split('|').map(_normalize)) {
      if (alt.isEmpty) continue;
      final found = _match(entries, alt);
      if (found != null) return found;
    }
    return null;
  }

  /// Builds tables from plain name lists ([categories] optional per table).
  factory EngineTables.fromNames(
    Map<PeTable, List<String>> names, {
    Map<PeTable, List<int>> categories = const <PeTable, List<int>>{},
  }) {
    return EngineTables(<PeTable, List<TableEntry>>{
      for (final e in names.entries)
        e.key: <TableEntry>[
          for (var i = 0; i < e.value.length; i++)
            TableEntry(
              i,
              e.value[i],
              (categories[e.key] != null && i < categories[e.key]!.length)
                  ? categories[e.key]![i]
                  : 0,
            ),
        ],
    });
  }

  final Map<PeTable, List<TableEntry>> _tables;

  List<TableEntry> operator [](PeTable table) => _tables[table]!;

  List<TableEntry> get osc => this[PeTable.osc];
  List<TableEntry> get filter => this[PeTable.filter];
  List<TableEntry> get mod => this[PeTable.mod];
  List<TableEntry> get ifx => this[PeTable.ifx];
  List<TableEntry> get mfx => this[PeTable.mfx];
  List<TableEntry> get groove => this[PeTable.groove];
  List<TableEntry> get arp => this[PeTable.arp];
  List<TableEntry> get rom => this[PeTable.rom];

  /// True when every table is empty (e.g. the bridge reported no tables).
  bool get isEmpty => _tables.values.every((l) => l.isEmpty);

  /// True when the oscillator table is non-empty.
  bool get isUsable => osc.isNotEmpty;

  int count(PeTable table) => this[table].length;

  /// Name of [index] in [table] ('' when out of range).
  String nameOf(PeTable table, int index) {
    final list = this[table];
    return (index >= 0 && index < list.length) ? list[index].name : '';
  }

  /// Category of [index] in [table] (0 when out of range).
  int categoryOf(PeTable table, int index) {
    final list = this[table];
    return (index >= 0 && index < list.length) ? list[index].category : 0;
  }

  OscCategory oscCategoryOf(int index) =>
      OscCategory.fromValue(categoryOf(PeTable.osc, index));

  /// Whether oscillator [index] is a drum model (incl. Drum ROM).
  bool isDrumOsc(int index) =>
      OscCategory.isDrumValue(categoryOf(PeTable.osc, index));

  FilterCategory filterCategoryOf(int index) =>
      FilterCategory.fromValue(categoryOf(PeTable.filter, index));

  /// Clamps [index] to the table (0 for empty tables).
  int clampIndex(PeTable table, int index) {
    final n = count(table);
    if (n == 0) return index < 0 ? 0 : index;
    return index.clamp(0, n - 1).toInt();
  }

  /// Entries of [table] with [category].
  Iterable<TableEntry> withCategory(PeTable table, int category) =>
      this[table].where((e) => e.category == category);

  /// Resolves [query] to an index of [table], or null if nothing matches.
  ///
  /// [query] may contain alternatives separated by `|` (tried in order, e.g.
  /// `'909 kick|kick 1|kick'`). For each alternative, in this order:
  /// 1. exact match (case-insensitive, punctuation and spaces ignored),
  /// 2. the entry name contains the alternative (compact form),
  /// 3. all words of the alternative occur in the entry name,
  /// 4. the alternative contains the entry name (e.g. 'Saw Bass' -> 'Saw').
  ///
  /// When [category] is given, entries of that category are preferred at
  /// every stage, and if no name matches, the first entry of the category is
  /// returned.
  int? tryResolve(PeTable table, String query, {int? category}) {
    final list = this[table];
    if (list.isEmpty) return null;
    final alternatives = query
        .split('|')
        .map(_normalize)
        .where((s) => s.isNotEmpty)
        .toList();
    final preferred = category == null
        ? list
        : list.where((e) => e.category == category).toList();
    for (final alt in alternatives) {
      final found =
          _match(preferred, alt) ?? (category == null ? null : _match(list, alt));
      if (found != null) return found;
    }
    if (category != null && preferred.isNotEmpty) return preferred.first.index;
    return null;
  }

  /// Like [tryResolve] but returns [fallback] (clamped) when nothing matches.
  int resolve(PeTable table, String query, {int? category, int fallback = 0}) =>
      tryResolve(table, query, category: category) ??
      clampIndex(table, fallback);

  static int? _match(List<TableEntry> entries, String alt) {
    final compactAlt = alt.replaceAll(' ', '');
    final words = alt.split(' ');
    for (final e in entries) {
      if (_normalize(e.name).replaceAll(' ', '') == compactAlt) return e.index;
    }
    for (final e in entries) {
      if (_normalize(e.name).replaceAll(' ', '').contains(compactAlt)) {
        return e.index;
      }
    }
    for (final e in entries) {
      final n = _normalize(e.name).replaceAll(' ', '');
      if (words.every(n.contains)) return e.index;
    }
    for (final e in entries) {
      final n = _normalize(e.name).replaceAll(' ', '');
      if (n.length >= 3 && compactAlt.contains(n)) return e.index;
    }
    return null;
  }

  static final RegExp _nonAlnum = RegExp('[^a-z0-9]+');

  static String _normalize(String s) =>
      s.toLowerCase().replaceAll(_nonAlnum, ' ').trim();

  /// Built-in table set mirroring what the engine is expected to provide.
  /// Used by `FakeAudioEngine` and as a last resort when the real engine
  /// reports no tables. Indices from these tables are only meaningful for
  /// an engine that reports the same tables.
  static final EngineTables fallback = EngineTables(<PeTable, List<TableEntry>>{
    PeTable.osc: _entries(const <(String, OscCategory)>[
      ('Kick Deep', OscCategory.kick),
      ('Kick Punch', OscCategory.kick),
      ('Kick 808', OscCategory.kick),
      ('Kick Hard', OscCategory.kick),
      ('Snare Tight', OscCategory.snare),
      ('Snare Fat', OscCategory.snare),
      ('Snare Noise', OscCategory.snare),
      ('Rim', OscCategory.snare),
      ('Hat Closed', OscCategory.hat),
      ('Hat Open', OscCategory.hat),
      ('Hat Metal', OscCategory.hat),
      ('Clap', OscCategory.clap),
      ('Clap Room', OscCategory.clap),
      ('Tom Low', OscCategory.tom),
      ('Tom Mid', OscCategory.tom),
      ('Tom High', OscCategory.tom),
      ('Cowbell', OscCategory.perc),
      ('Shaker', OscCategory.perc),
      ('Conga', OscCategory.perc),
      ('Clave', OscCategory.perc),
      ('Crash', OscCategory.cymbal),
      ('Ride', OscCategory.cymbal),
      ('Saw', OscCategory.synth),
      ('Square', OscCategory.synth),
      ('Pulse', OscCategory.synth),
      ('Triangle', OscCategory.synth),
      ('Sine', OscCategory.synth),
      ('Supersaw', OscCategory.synth),
      ('Sync', OscCategory.synth),
      ('Ring', OscCategory.synth),
      ('FM', OscCategory.synth),
      ('Noise White', OscCategory.noise),
      ('Noise Pink', OscCategory.noise),
      ('User Sample', OscCategory.sample),
      ('Audio In', OscCategory.audioIn),
      ('Dual Osc', OscCategory.synth),
      ('Chord Osc', OscCategory.synth),
    ])..addAll(<TableEntry>[
      const TableEntry(37, 'Drum ROM', PeConst.oscCatDrumRom),
    ]),
    PeTable.filter: _entries(const <(String, FilterCategory)>[
      ('Off', FilterCategory.off),
      ('LPF 12', FilterCategory.lowPass),
      ('LPF 24', FilterCategory.lowPass),
      ('LPF Drive', FilterCategory.lowPass),
      ('HPF 12', FilterCategory.highPass),
      ('HPF 24', FilterCategory.highPass),
      ('BPF', FilterCategory.bandPass),
      ('BPF Wide', FilterCategory.bandPass),
      ('BPF Plus', FilterCategory.bandPass),
    ]),
    PeTable.mod: _plain(const <String>[
      'Off',
      'LFO Tri Pitch',
      'LFO Tri Cutoff',
      'LFO Saw Cutoff',
      'LFO Square Cutoff',
      'LFO S&H Cutoff',
      'LFO Tri Amp',
      'LFO Tri Pan',
      'LFO Sync Cutoff',
      'LFO Sync Amp',
      'EG Pitch',
      'EG Cutoff',
      'Saw',
      'Square',
      'Triangle',
      'S&H',
      'Envelope',
    ]),
    PeTable.ifx: _plain(const <String>[
      'Distortion',
      'Bitcrusher',
      'Compressor',
      'EQ Boost',
      'Chorus',
      'Flanger',
      'Phaser',
      'Ring Mod',
      'Auto Pan',
      'Tremolo',
    ]),
    PeTable.mfx: _plain(const <String>[
      'Delay',
      'Tape Delay',
      'Ping Pong Delay',
      'Reverb Room',
      'Reverb Hall',
      'LPF Sweep',
      'HPF Sweep',
      'LoFi',
      'Chorus',
      'Flanger',
      'Phaser',
      'Looper',
      'Roll',
      'Pitch Shift Delay',
      'Compressor',
      'BPM Delay',
      'Short Delay',
      'Mod Delay',
      'Grain Shift',
      'Talk Mod',
      'Pitch Shifter',
      'Drive',
      'Ring Mod FX',
      'EQ 2-Band',
    ]),
    PeTable.groove: _plain(const <String>[
      'Off',
      'Shuffle',
      'Push',
      'Lazy',
      'Swing 16',
      'Humanize',
    ]),
    PeTable.arp: _plain(const <String>[
      'Gate',
      'Up',
      'Down',
      'Up Down',
      'Random',
      'Octave Up',
      'Chord',
      'Trance',
    ]),
    PeTable.rom: <TableEntry>[
      for (final (i, name, cat) in const <(int, String, RomCategory)>[
        (0, 'Kick Round', RomCategory.kick),
        (1, 'Kick Tight', RomCategory.kick),
        (2, 'Snare Crack', RomCategory.snare),
        (3, 'Rim Dry', RomCategory.rim),
        (4, 'Clap Wide', RomCategory.clap),
        (5, 'Hat Closed', RomCategory.hat),
        (6, 'Hat Open', RomCategory.hat),
        (7, 'Ride Ping', RomCategory.ride),
        (8, 'Crash Wash', RomCategory.crash),
        (9, 'Tom Low', RomCategory.tom),
        (10, 'Conga', RomCategory.perc),
        (11, 'Zap', RomCategory.synthPerc),
        (12, 'Rev Snare', RomCategory.reverse),
        (13, 'Scratch Up', RomCategory.scratch),
        (14, 'E.Piano', RomCategory.tonal),
        (15, 'Strings', RomCategory.tonal),
        (16, 'Organ Maj', RomCategory.chord),
      ])
        TableEntry(i, name, cat.value),
    ],
  }, oscInfo: _fallbackOscInfo, fxInfo: _fallbackFxInfo, chordNames: _chords);

  static const List<String> _chords = <String>[
    'Maj', '6', '7', 'M7', 'm', 'm6', 'm7', 'mM7', //
    'dim', 'dim7', 'aug', 'aug7', 'sus4', '7sus4', 'm7b5', 'add9', //
  ];

  static final List<OscInfo> _fallbackOscInfo = <OscInfo>[
    for (var i = 0; i < 22; i++)
      const OscInfo(edit1: EditParamInfo('Tone')),
    for (var i = 22; i < 31; i++)
      const OscInfo(edit1: EditParamInfo('Shape')),
    const OscInfo(edit1: EditParamInfo('Color')), // Noise White
    const OscInfo(edit1: EditParamInfo('Color')), // Noise Pink
    const OscInfo(), // User Sample
    const OscInfo(edit1: EditParamInfo('Level')), // Audio In
    const OscInfo(
      waves: <String>['Saw+Saw', 'Saw+Squ', 'Squ+Tri', 'Tri+Sin', 'Sin+Noise'],
      edit1: EditParamInfo('Balance'),
      edit2: EditParamInfo('Osc2 Pitch', EditUnit.semitones24),
    ),
    OscInfo(
      waves: const <String>['Saw', 'Square', 'Triangle', 'Sine'],
      edit1: const EditParamInfo('Chord', EditUnit.chord),
      edit2: const EditParamInfo('Voicing', EditUnit.voicing),
    ),
    const OscInfo(
      waves: <String>[
        'Kick Round', 'Kick Tight', 'Snare Crack', 'Rim Dry', 'Clap Wide',
        'Hat Closed', 'Hat Open', 'Ride Ping', 'Crash Wash', 'Tom Low',
        'Conga', 'Zap', 'Rev Snare', 'Scratch Up', //
      ],
      edit1: EditParamInfo('Tone'),
    ),
  ];

  static final List<FxInfo> _fallbackFxInfo = <FxInfo>[
    for (var i = 0; i < 24; i++)
      const FxInfo(p1: EditParamInfo('Edit 1'), p2: EditParamInfo('Edit 2')),
  ];

  static List<TableEntry> _entries<T extends Enum>(List<(String, T)> items) {
    int cat(Enum e) => switch (e) {
      OscCategory c => c.value,
      FilterCategory c => c.value,
      _ => 0,
    };
    return <TableEntry>[
      for (var i = 0; i < items.length; i++)
        TableEntry(i, items[i].$1, cat(items[i].$2)),
    ];
  }

  static List<TableEntry> _plain(List<String> names) => <TableEntry>[
    for (var i = 0; i < names.length; i++) TableEntry(i, names[i]),
  ];
}
