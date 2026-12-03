import 'dart:typed_data';

import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';

/// Standard MIDI File (type 1) export of patterns and songs.
///
/// One track per part that has notes (track name = part name), plus a tempo
/// track. Timing follows the sequencer: [PeConst.ppqn] ticks per quarter,
/// swing on odd steps, micro timing, gates in steps (legato gates ≥ 1 hold
/// the note), per-part length (polymeter) and step conditions (A:B, 1ST;
/// FILL steps are left out, !FILL steps kept). Chance is not rolled: every
/// step with a chance is written (velocity unchanged), so the DAW gets all
/// notes. Drum parts send their MIDI map drum note, synth parts their
/// notes (+ the song position's note offset). Muted parts are skipped.
abstract final class MidiFileWriter {
  static const int ppq = PeConst.ppqn;

  /// One loop of [pattern] repeated [loops] times (default: enough loops
  /// to play every A:B condition once).
  static Uint8List pattern(
    GroovePattern pattern,
    MidiMap map, {
    int? loops,
    bool Function(Part part)? isDrum,
  }) {
    final n = loops ?? loopsFor(pattern);
    return _encode(
      <_Section>[
        for (var l = 0; l < n; l++)
          _Section(pattern, loop: l, bpm: pattern.bpm),
      ],
      map,
      name: pattern.name,
      isDrum: isDrum,
    );
  }

  /// [song] played through: every position is one loop of its pattern
  /// (with its note offset, tempo and mutes).
  static Uint8List song(
    Song song,
    GroovePattern Function(int index) patternAt,
    MidiMap map, {
    double? lockedBpm,
    bool Function(Part part)? isDrum,
  }) {
    final sections = <_Section>[];
    final loopOf = <int, int>{};
    for (final pos in song.positions) {
      final p = patternAt(pos.pattern);
      final l = loopOf[pos.pattern] = (loopOf[pos.pattern] ?? -1) + 1;
      sections.add(
        _Section(
          p,
          loop: l,
          bpm: song.tempoLock ? song.bpm : (lockedBpm ?? pos.bpm ?? p.bpm),
          noteOffset: pos.noteOffset,
          mutes: pos.muteList,
        ),
      );
    }
    return _encode(sections, map, name: song.name, isDrum: isDrum);
  }

  /// Loops needed so that every A:B condition of [p] plays once (max 12).
  static int loopsFor(GroovePattern p) {
    var lcm = 1;
    for (final part in p.parts) {
      for (final s in part.steps) {
        if (!s.on) continue;
        final b = switch (s.condition) {
          StepCondition.c1of2 || StepCondition.c2of2 => 2,
          StepCondition.c1of3 || StepCondition.c2of3 || StepCondition.c3of3 => 3,
          StepCondition.c1of4 ||
          StepCondition.c2of4 ||
          StepCondition.c3of4 ||
          StepCondition.c4of4 => 4,
          StepCondition.first || StepCondition.notFirst => 2,
          _ => 1,
        };
        lcm = _lcm(lcm, b);
      }
    }
    return lcm.clamp(1, 12);
  }

  static int _lcm(int a, int b) {
    int gcd(int x, int y) => y == 0 ? x : gcd(y, x % y);
    return a ~/ gcd(a, b) * b;
  }

  static bool _passes(StepCondition c, int cycle) => switch (c) {
    StepCondition.none => true,
    StepCondition.first => cycle == 0,
    StepCondition.notFirst => cycle != 0,
    StepCondition.fill => false,
    StepCondition.notFill => true,
    StepCondition.c1of2 => cycle % 2 == 0,
    StepCondition.c2of2 => cycle % 2 == 1,
    StepCondition.c1of3 => cycle % 3 == 0,
    StepCondition.c2of3 => cycle % 3 == 1,
    StepCondition.c3of3 => cycle % 3 == 2,
    StepCondition.c1of4 => cycle % 4 == 0,
    StepCondition.c2of4 => cycle % 4 == 1,
    StepCondition.c3of4 => cycle % 4 == 2,
    StepCondition.c4of4 => cycle % 4 == 3,
  };

  static Uint8List _encode(
    List<_Section> sections,
    MidiMap map, {
    required String name,
    bool Function(Part part)? isDrum,
  }) {
    final drumOf = isDrum ?? (Part p) => p.kind == PartKind.drum;
    // (tick, on/off, part, note, velocity)
    final notes = List<List<(int, bool, int, int)>>.generate(PeConst.numParts, (_) => <(int, bool, int, int)>[]);
    final tempos = <(int, double)>[];
    final partNames = List<String>.filled(PeConst.numParts, '');
    final drum = List<bool>.filled(PeConst.numParts, false);
    var t0 = 0;
    // Polymeter parts run on from section to section of the same pattern.
    final onsetsSince = List<int>.filled(PeConst.numParts, 0);
    GroovePattern? lastPattern;
    for (final sec in sections) {
      final p = sec.pattern;
      if (tempos.isEmpty || tempos.last.$2 != sec.bpm) tempos.add((t0, sec.bpm));
      final tps = (ppq * p.beat.quarterNotesPerStep).round();
      final played = p.playableSteps;
      if (!identical(p, lastPattern)) onsetsSince.fillRange(0, onsetsSince.length, 0);
      lastPattern = p;
      for (var part = 0; part < PeConst.numParts; part++) {
        final model = p.parts[part];
        if (partNames[part].isEmpty) partNames[part] = model.name;
        final isDrum = drumOf(model);
        drum[part] = isDrum;
        final muted = sec.mutes != null ? sec.mutes![part] : model.muted;
        final len = model[PartParam.partLength].round();
        for (var i = 0; i < played.length; i++) {
          final idx = onsetsSince[part] + i;
          final k = len > 0 ? idx % len : played[i];
          final cycle = len > 0 ? idx ~/ len : sec.loop;
          final st = model.steps[k];
          if (muted || !st.on || !_passes(st.condition, cycle)) continue;
          var start = t0 + i * tps;
          if (i.isOdd && model[PartParam.swingSw] >= 0.5) start += (p.swing * tps).round();
          start += (st.micro * tps / 16).round();
          if (start < 0) start = 0;
          final dur = (st.gate * tps).round().clamp(1, 1 << 20).toInt();
          final vel = (st.velocity * 127).round().clamp(1, 127).toInt();
          final keys = isDrum
              ? <int>[map.drumNotes[part]]
              : <int>[
                  for (final n in st.notes.isEmpty ? <int>[60] : st.notes)
                    if (n + sec.noteOffset >= 0 && n + sec.noteOffset <= 127) n + sec.noteOffset,
                ];
          for (final key in keys) {
            notes[part]
              ..add((start, true, key, vel))
              ..add((start + dur, false, key, 0));
          }
        }
        onsetsSince[part] += played.length;
      }
      t0 += played.length * tps;
    }
    final tracks = <Uint8List>[_tempoTrack(tempos, name, t0)];
    for (var part = 0; part < PeConst.numParts; part++) {
      if (notes[part].isEmpty) continue;
      final ch = map.channelOf(part);
      final channel = drum[part] ? 9 : (ch <= 0 ? part % 16 : ch - 1);
      tracks.add(_noteTrack(notes[part], channel, '${(part + 1).toString().padLeft(2, '0')} ${partNames[part]}'));
    }
    final out = BytesBuilder();
    out.add(_chunk('MThd', <int>[0, 1, ...(_u16(tracks.length)), ..._u16(ppq)]));
    for (final t in tracks) {
      out.add(_chunk('MTrk', t));
    }
    return out.toBytes();
  }

  static Uint8List _tempoTrack(List<(int, double)> tempos, String name, int end) {
    final ev = <(int, List<int>)>[(0, <int>[0xff, 0x03, ..._vlq(name.length), ...name.codeUnits.map((c) => c & 0x7f)])];
    ev.add((0, const <int>[0xff, 0x58, 4, 4, 2, 24, 8]));  // 4/4
    for (final (t, bpm) in tempos) {
      final us = (60000000 / bpm).round();
      ev.add((t, <int>[0xff, 0x51, 3, (us >> 16) & 0xff, (us >> 8) & 0xff, us & 0xff]));
    }
    return _track(ev, end);
  }

  static Uint8List _noteTrack(List<(int, bool, int, int)> notes, int channel, String name) {
    final sorted = List<(int, bool, int, int)>.of(notes)
      // offs before ons at the same tick (retriggered notes stay separate)
      ..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : (a.$2 == b.$2 ? 0 : (a.$2 ? 1 : -1)));
    final ev = <(int, List<int>)>[
      (0, <int>[0xff, 0x03, ..._vlq(name.length), ...name.codeUnits.map((c) => c & 0x7f)]),
      for (final (t, on, key, vel) in sorted)
        (t, <int>[(on ? 0x90 : 0x80) | channel, key, on ? vel : 0]),
    ];
    return _track(ev, sorted.isEmpty ? 0 : sorted.last.$1);
  }

  static Uint8List _track(List<(int, List<int>)> events, int end) {
    final b = BytesBuilder();
    var last = 0;
    for (final (t, data) in events) {
      b
        ..add(_vlq(t - last))
        ..add(data);
      last = t;
    }
    b
      ..add(_vlq(end > last ? end - last : 0))
      ..add(const <int>[0xff, 0x2f, 0x00]);
    return b.toBytes();
  }

  static List<int> _vlq(int v) {
    var x = v < 0 ? 0 : v;
    final out = <int>[x & 0x7f];
    x >>= 7;
    while (x > 0) {
      out.insert(0, (x & 0x7f) | 0x80);
      x >>= 7;
    }
    return out;
  }

  static List<int> _u16(int v) => <int>[(v >> 8) & 0xff, v & 0xff];

  static Uint8List _chunk(String id, List<int> data) {
    final b = BytesBuilder()
      ..add(id.codeUnits)
      ..add(<int>[(data.length >> 24) & 0xff, (data.length >> 16) & 0xff, (data.length >> 8) & 0xff, data.length & 0xff])
      ..add(data);
    return b.toBytes();
  }
}

class _Section {
  _Section(this.pattern, {required this.loop, required this.bpm, this.noteOffset = 0, this.mutes});

  final GroovePattern pattern;
  final int loop;
  final double bpm;
  final int noteOffset;
  final List<bool>? mutes;
}
