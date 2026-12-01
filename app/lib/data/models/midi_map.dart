import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'json_utils.dart';

/// Which MIDI message classes are received/sent (classic groovebox-style filter).
@immutable
final class MidiFilter {
  const MidiFilter({
    this.programChange = true,
    this.controlChange = true,
    this.sysex = false,
    this.notes = true,
  });

  /// P: program change / bank select (pattern select).
  final bool programChange;

  /// C: control change (knob CC map, pitch bend).
  final bool controlChange;

  /// E: system exclusive (not used; Pulsebox has no SysEx dump).
  final bool sysex;

  /// N: notes.
  final bool notes;

  MidiFilter copyWith({
    bool? programChange,
    bool? controlChange,
    bool? sysex,
    bool? notes,
  }) => MidiFilter(
    programChange: programChange ?? this.programChange,
    controlChange: controlChange ?? this.controlChange,
    sysex: sysex ?? this.sysex,
    notes: notes ?? this.notes,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'pc': programChange,
    'cc': controlChange,
    'sysex': sysex,
    'notes': notes,
  };

  factory MidiFilter.fromJson(Map<String, Object?> json) => MidiFilter(
    programChange: readBool(json, 'pc', true),
    controlChange: readBool(json, 'cc', true),
    sysex: readBool(json, 'sysex', false),
    notes: readBool(json, 'notes', true),
  );

  @override
  bool operator ==(Object other) =>
      other is MidiFilter &&
      other.programChange == programChange &&
      other.controlChange == controlChange &&
      other.sysex == sysex &&
      other.notes == notes;

  @override
  int get hashCode => Object.hash(programChange, controlChange, sysex, notes);
}

/// Per-part MIDI mapping (v3): channel per part, drum note per part, knob
/// CC map, filter and pitch-bend range.
///
/// Routing rules (see `MidiController`):
/// * Incoming notes on channel c go to the parts whose channel is c: a drum
///   part whose [drumNotes] entry equals the note wins; otherwise the
///   selected part if it listens on c; otherwise the first such non-drum
///   part.
/// * Sequencer/pad notes go out on the part's channel; drum-kind parts send
///   their [drumNotes] note.
/// * CCs on a part's channel set the mapped [PartParam] of that part
///   (0..127 scaled to the param range).
/// * Program change on the global channel selects a pattern: bank LSB 0 →
///   A01–B64 (0..127), LSB 1 → C01–D64 (128..255).
@immutable
final class MidiMap {
  MidiMap({
    List<int>? partChannels,
    List<int>? drumNotes,
    Map<int, PartParam>? ccMap,
    this.filter = const MidiFilter(),
    int bendRange = 12,
  }) : partChannels = List<int>.unmodifiable(<int>[
         for (var p = 0; p < PeConst.numParts; p++)
           (partChannels != null && p < partChannels.length)
               ? partChannels[p].clamp(0, 16).toInt()
               : defaultPartChannels[p],
       ]),
       drumNotes = List<int>.unmodifiable(<int>[
         for (var p = 0; p < PeConst.numParts; p++)
           (drumNotes != null && p < drumNotes.length)
               ? drumNotes[p].clamp(0, 127).toInt()
               : defaultDrumNotes[p],
       ]),
       ccMap = Map<int, PartParam>.unmodifiable(
         <int, PartParam>{
           for (final e in (ccMap ?? defaultCcMap).entries)
             if (e.key >= 0 && e.key < 120) e.key: e.value,
         },
       ),
       bendRange = bendRange.clamp(0, 24).toInt();

  /// All parts on [channel] (v2 migration: one global channel).
  factory MidiMap.allOn(int channel) => MidiMap(
    partChannels: List<int>.filled(PeConst.numParts, channel.clamp(1, 16).toInt()),
  );

  /// Default kit layout: parts 1–10 (drums) on 10, parts 11–16 (synths) on
  /// 1–6.
  static const List<int> defaultPartChannels = <int>[
    10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 1, 2, 3, 4, 5, 6, //
  ];

  /// GM-style drum notes of the default kit (kick, snare, clap, closed hat,
  /// open hat, tom, perc, cymbal, rim, shaker, then 60..65).
  static const List<int> defaultDrumNotes = <int>[
    36, 38, 39, 42, 46, 45, 56, 49, 37, 70, 60, 61, 62, 63, 64, 65, //
  ];

  /// Default knob CC assignment (common synth CC numbers).
  static const Map<int, PartParam> defaultCcMap = <int, PartParam>{
    1: PartParam.modDepth,
    5: PartParam.glide,
    7: PartParam.level,
    10: PartParam.pan,
    70: PartParam.oscEdit,
    71: PartParam.resonance,
    72: PartParam.decay,
    73: PartParam.attack,
    74: PartParam.cutoff,
    75: PartParam.egInt,
    76: PartParam.modSpeed,
    77: PartParam.oscEdit2,
    78: PartParam.drive,
    79: PartParam.ifxEdit,
    80: PartParam.pitch,
  };

  /// MIDI channel 1..16 per part, 0 = not connected.
  final List<int> partChannels;

  /// Note per part used when the part is drum-kind (in and out).
  final List<int> drumNotes;

  /// CC number → part param.
  final Map<int, PartParam> ccMap;
  final MidiFilter filter;

  /// Pitch-bend range ±semitones (0..24; engine clamps bends to ±12).
  final int bendRange;

  int channelOf(int part) => partChannels[part];

  /// Parts listening on 1-based [channel].
  List<int> partsOn(int channel) => <int>[
    for (var p = 0; p < PeConst.numParts; p++)
      if (partChannels[p] == channel) p,
  ];

  /// CC number assigned to [param], or null.
  int? ccFor(PartParam param) {
    for (final e in ccMap.entries) {
      if (e.value == param) return e.key;
    }
    return null;
  }

  MidiMap copyWith({
    List<int>? partChannels,
    List<int>? drumNotes,
    Map<int, PartParam>? ccMap,
    MidiFilter? filter,
    int? bendRange,
  }) => MidiMap(
    partChannels: partChannels ?? this.partChannels,
    drumNotes: drumNotes ?? this.drumNotes,
    ccMap: ccMap ?? this.ccMap,
    filter: filter ?? this.filter,
    bendRange: bendRange ?? this.bendRange,
  );

  MidiMap withPartChannel(int part, int channel) =>
      copyWith(partChannels: List<int>.of(partChannels)..[part] = channel);

  MidiMap withDrumNote(int part, int note) =>
      copyWith(drumNotes: List<int>.of(drumNotes)..[part] = note);

  /// Assigns [cc] to [param] (removing other CCs of that param); null
  /// [param] removes the CC.
  MidiMap withCc(int cc, PartParam? param) {
    final next = <int, PartParam>{
      for (final e in ccMap.entries)
        if (e.key != cc && (param == null || e.value != param)) e.key: e.value,
    };
    if (param != null) next[cc] = param;
    return copyWith(ccMap: next);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'partChannels': partChannels,
    'drumNotes': drumNotes,
    'cc': <String, Object?>{
      for (final e in ccMap.entries) '${e.key}': e.value.name,
    },
    'filter': filter.toJson(),
    'bendRange': bendRange,
  };

  factory MidiMap.fromJson(Map<String, Object?> json) {
    List<int>? ints(String key) {
      final l = asJsonList(json[key]);
      if (l.isEmpty) return null;
      return <int>[for (final v in l) asInt(v) ?? 0];
    }

    final rawCc = json['cc'];
    Map<int, PartParam>? cc;
    if (rawCc is Map) {
      cc = <int, PartParam>{};
      for (final e in asJsonMap(rawCc).entries) {
        final n = int.tryParse(e.key);
        final p = e.value is String ? PartParam.byName(e.value! as String) : null;
        if (n != null && p != null) cc[n] = p;
      }
    }
    return MidiMap(
      partChannels: ints('partChannels'),
      drumNotes: ints('drumNotes'),
      ccMap: cc,
      filter: MidiFilter.fromJson(asJsonMap(json['filter'])),
      bendRange: readInt(json, 'bendRange', 12, min: 0, max: 24),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MidiMap &&
      listEquals(other.partChannels, partChannels) &&
      listEquals(other.drumNotes, drumNotes) &&
      mapEquals(other.ccMap, ccMap) &&
      other.filter == filter &&
      other.bendRange == bendRange;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(partChannels),
    Object.hashAll(drumNotes),
    Object.hashAll(ccMap.keys),
    filter,
    bendRange,
  );
}
