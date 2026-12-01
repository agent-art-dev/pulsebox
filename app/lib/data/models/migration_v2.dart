import 'package:pulse_engine/pulse_engine.dart';

import 'json_utils.dart';
import 'midi_map.dart';

/// Converts schema-2 JSON (Pulsebox v2: 250 patterns, 64 steps, one master
/// FX, gate 0..1 + tie flag) to schema-3 JSON with render-equivalent
/// defaults (docs/DESIGN_DECISIONS.md §4):
///
/// 1. patterns pad to 256 / pattern sets to 8 groups (done by the model);
/// 2. `mfxType` / `mfxMotion` / `tables.mfx` → `fx[0]` (P1/P2 0.5 = engine
///    default, off = touch-controlled as in v2); `fx[1]`, `fx[2]` = INIT
///    slots (no part feeds them: every part keeps `fxSelect` 0);
///    `fxChain` parallel;
/// 3. part `kind` from the oscillator name/query (drum / synth / generic for
///    audio in) and `accentGroup` by kind. Accent tracks are empty, and an
///    empty track is pushed with level 0, so there is no audible change;
/// 4. new part params keep their defaults (= v2 behaviour: lastStep 16,
///    rollType 2, roll 0, swingSw 1, choke 0, outBus 0, modDest/modSync −1,
///    oscWave 0, oscEdit2 0.5, drive 0, glideMode 0);
/// 5. steps: `t: true` → gate 1.0 (v3 legato into the next step = v2 tie);
///    other gates are capped at 0.99 (exactly what the v2 app sent);
/// 6. settings: tube off; MIDI map with every part on the old global
///    channel, default drum notes;
/// 7. no songs (existing `chainTo` chains keep working; the UI may offer a
///    conversion with `SongController.songFromChain`);
/// 8. readers accept v1 (MigrationV1, straight to v3) and v2 (this); the
///    writer always emits v3.
abstract final class MigrationV2 {
  /// v3 project JSON from v2 project JSON (the input is not modified).
  static Map<String, Object?> projectJson(Map<String, Object?> v2) {
    final settings = Map<String, Object?>.of(asJsonMap(v2['settings']));
    final channel = readInt(settings, 'midiChannel', 1, min: 1, max: 16);
    settings['tubeOn'] = false;
    settings['midi'] = MidiMap.allOn(channel).toJson();
    return <String, Object?>{
      ...v2,
      'schemaVersion': 3,
      'patterns': <Object?>[
        for (final p in asJsonList(v2['patterns']))
          p == null ? null : patternJson(asJsonMap(p)),
      ],
      'settings': settings,
      'songs': const <Object?>[],
      'currentSongIndex': 0,
    };
  }

  /// v3 pattern JSON from a v2 pattern object.
  static Map<String, Object?> patternJson(Map<String, Object?> v2) {
    final out = Map<String, Object?>.of(v2);
    final tables = Map<String, Object?>.of(asJsonMap(v2['tables']));
    final mfxName = tables.remove('mfx');
    final mfxMotion = v2['mfxMotion'];
    if (v2['fx'] == null) {
      out['fx'] = <Object?>[
        <String, Object?>{
          'type': readInt(v2, 'mfxType', 0, min: 0),
          'name': mfxName is String ? mfxName : 'delay',
          'p1': 0.5,
          'p2': 0.5,
          'on': false,
          if (mfxMotion is Map) 'motion': mfxMotion,
        },
        <String, Object?>{
          'type': 0,
          'name': 'reverb hall|hall|reverb',
          'p1': 0.5,
          'p2': 0.3,
          'on': true,
        },
        <String, Object?>{
          'type': 0,
          'name': 'bpm delay|delay',
          'p1': 0.5,
          'p2': 0.4,
          'on': true,
        },
      ];
    }
    out
      ..remove('mfxType')
      ..remove('mfxMotion')
      ..['tables'] = tables
      ..['fxChain'] = out['fxChain'] ?? 'parallel'
      ..['lastStep'] = out['lastStep'] ?? 16
      ..['rollType'] = out['rollType'] ?? 2;
    out['parts'] = <Object?>[
      for (final part in asJsonList(v2['parts'])) partJson(asJsonMap(part)),
    ];
    return out;
  }

  /// v3 part JSON from a v2 part object.
  static Map<String, Object?> partJson(Map<String, Object?> v2) {
    final out = Map<String, Object?>.of(v2);
    final osc = asJsonMap(v2['tables'])['oscType'];
    final kind = out['kind'] is String
        ? PartKind.values.byNameOrNull(out['kind']! as String) ?? PartKind.generic
        : kindFromOscName(osc is String ? osc : '');
    if (kind != PartKind.generic) out['kind'] = kind.name;
    final p = Map<String, Object?>.of(asJsonMap(v2['p']));
    if (!p.containsKey(PartParam.accentGroup.name)) {
      final group = switch (kind) {
        PartKind.drum => AccentGroup.drum,
        PartKind.synth => AccentGroup.synth,
        PartKind.generic => AccentGroup.none,
      };
      if (group != AccentGroup.none) {
        p[PartParam.accentGroup.name] = group.value;
      }
    }
    out['p'] = p;
    final steps = asJsonMap(v2['steps']);
    if (steps.isNotEmpty) {
      out['steps'] = <String, Object?>{
        for (final e in steps.entries) e.key: stepJson(asJsonMap(e.value)),
      };
    }
    return out;
  }

  /// v3 step JSON: tie → gate 1.0, otherwise gate ≤ 0.99.
  static Map<String, Object?> stepJson(Map<String, Object?> v2) {
    final out = Map<String, Object?>.of(v2)..remove('t');
    final tie = readBool(v2, 't', false);
    final g = readDouble(v2, 'g', 0.5, min: 0.02, max: 1);
    out['g'] = tie ? 1.0 : (g > 0.99 ? 0.99 : g);
    return out;
  }

  static const List<String> _drumWords = <String>[
    'kick', 'bd', 'snare', 'sd', 'rim', 'clap', 'hat', 'hh', 'chh', 'ohh',
    'tom', 'perc', 'cowbell', 'conga', 'bongo', 'clave', 'shaker', 'maracas',
    'tamb', 'cymbal', 'crash', 'ride', 'block', 'stick', 'drum', 'zap', //
  ];

  static const List<String> _drumCategories = <String>[
    '#kick', '#snare', '#hat', '#clap', '#tom', '#perc', '#cymbal', //
  ];

  /// Part kind from a stored oscillator name or query (`'kick 1|kick#kick'`):
  /// a drum `#category` or drum keyword → drum, audio input → generic,
  /// everything else (synth, noise, sample) → synth. Empty → generic.
  static PartKind kindFromOscName(String name) {
    final n = name.toLowerCase();
    if (n.trim().isEmpty) return PartKind.generic;
    if (n.contains('#audioin') || n.contains('audio in') || n.contains('input')) {
      return PartKind.generic;
    }
    for (final c in _drumCategories) {
      if (n.contains(c)) return PartKind.drum;
    }
    if (n.contains('#synth') ||
        n.contains('#noise') ||
        n.contains('#sample')) {
      return PartKind.synth;
    }
    final words = n.split(RegExp('[^a-z0-9]+'));
    for (final w in words) {
      if (w.isEmpty) continue;
      for (final d in _drumWords) {
        if (w == d || w.startsWith(d)) return PartKind.drum;
      }
    }
    return PartKind.synth;
  }
}

extension on List<PartKind> {
  PartKind? byNameOrNull(String name) {
    for (final k in this) {
      if (k.name == name) return k;
    }
    return null;
  }
}
