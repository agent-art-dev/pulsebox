import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/presets/factory_patterns.dart';
import 'package:pulsebox/logic/table_resolver.dart';

Map<String, Object?> _roundTrip(Map<String, Object?> json) =>
    (jsonDecode(jsonEncode(json)) as Map<Object?, Object?>).cast<String, Object?>();

void main() {
  group('JSON round trip', () {
    test('factory project survives encode/decode unchanged', () {
      final p = FactoryPatterns.project();
      final json1 = jsonEncode(p.toJson());
      final p2 = Project.fromJson(_roundTrip(p.toJson()));
      expect(jsonEncode(p2.toJson()), json1);
      expect(p2.patterns, hasLength(256));
      expect(p2.songs, hasLength(64));
      expect(p2.songs[0].name, 'PULSE TOUR');
      expect(p2.isEmptySlot(100), isTrue);
      expect(p2.patterns[0].name, 'DEEP HOUSE');
      expect(p2.patternSets[0].take(6), [0, 1, 2, 3, 4, 5]);
    });

    test('empty slots are written as null', () {
      final json = Project().toJson();
      final patterns = json['patterns']! as List<Object?>;
      expect(patterns.every((p) => p == null), isTrue);
    });

    test('pattern with chords, ties, motion and MFX motion', () {
      var part = Part.from(name: 'X', values: {PartParam.cutoff: 0.3});
      part = part
          .withStep(3, SeqStep.withNotes([67, 60, 64], velocity: 0.7, tie: true))
          .withMotionPoint(PartParam.cutoff, 5, 0.25);
      final pat = GroovePattern(
        name: 'T',
        lengthBars: 3,
        beat: Beat.sixteenthTriplet,
        chainTo: 7,
        chainRepeat: 4,
        parts: [part],
        mfxMotion: MfxMotion().withPoint(2, on: true, x: 0.1),
      );
      final back = GroovePattern.fromJson(_roundTrip(pat.toJson()));
      expect(back.lengthBars, 3);
      expect(back.lengthSteps, 48);
      expect(back.beat, Beat.sixteenthTriplet);
      expect(back.chainTo, 7);
      expect(back.parts[0].steps[3].notes, [60, 64, 67]);
      expect(back.parts[0].steps[3].tie, isTrue);
      expect(back.parts[0].motion[PartParam.cutoff]![5], 0.25);
      expect(back.mfxMotion.on[2], isTrue);
      expect(back.mfxMotion.y[2], isNull);
      expect(back.parts[1].name, DefaultKit.parts[1].name);
    });

    test('lenient: minimal externally generated pattern loads', () {
      final p = GroovePattern.fromJson({
        'name': 'EXT',
        'parts': [
          {
            'steps': {
              '0': {'n': [36]},
            },
          },
        ],
      });
      expect(p.bpm, 120);
      expect(p.parts[0].steps[0].on, isTrue);
      expect(p.parts[0].steps[0].velocity, 0.8);
      expect(p.parts, hasLength(16));
    });

    test('newer schema is rejected', () {
      expect(
        () => Project.fromJson({'schemaVersion': 99, 'patterns': [null]}),
        throwsA(isA<ProjectFormatException>()),
      );
    });
  });

  group('v1 migration', () {
    final v1 = <String, Object?>{
      'schemaVersion': 1,
      'app': 'pulsebox',
      'currentPatternIndex': 1,
      'patterns': [
        {
          'name': 'OLD',
          'bpm': 128,
          'swing': 0.2,
          'length': 16,
          'mfxType': 'reverb',
          'masterLevel': 0.7,
          'parts': [
            {'name': 'KICK', 'voice': 'kick', 'level': 0.9, 'fxSend': 0.3},
            {'name': 'BASS', 'voice': 'synthSaw', 'filterType': 'hp', 'cutoff': 0.4},
          ],
          'steps': [
            [
              {'on': true, 'note': 60, 'velocity': 1.0, 'gate': 0.5},
              {'on': false},
            ],
            [
              {'on': false},
              {'on': true, 'note': 36, 'velocity': 0.6, 'gate': 1.0},
            ],
          ],
        },
        {'name': 'SECOND', 'parts': [], 'steps': []},
      ],
    };

    test('converts patterns, parts, steps and enums to queries', () {
      final p = Project.fromJson(v1);
      expect(p.currentPatternIndex, 1);
      final pat = p.patterns[0];
      expect(pat.name, 'OLD');
      expect(pat.bpm, 128);
      expect(pat.level, 0.7);
      expect(pat.tableNames[PatternTable.mfx], 'reverb');
      expect(pat.parts[0].tableName(PartParam.oscType), 'kick#kick');
      expect(pat.parts[0].mfxSend, isTrue);
      expect(pat.parts[1].tableName(PartParam.filterType), contains('highPass'));
      expect(pat.parts[0].steps[0].on, isTrue);
      expect(pat.parts[1].steps[1].notes, [36]);
      expect(pat.parts[1].steps[1].tie, isTrue);
      expect(pat.parts[8].name, DefaultKit.parts[8].name);
      expect(p.patterns[1].name, 'SECOND');
      expect(p.isEmptySlot(2), isTrue);
    });

    test('queries resolve against engine tables', () {
      final p = TableResolver(EngineTables.fallback).resolveProject(Project.fromJson(v1));
      final kick = p.patterns[0].parts[0];
      expect(EngineTables.fallback.oscCategoryOf(kick.oscType), OscCategory.kick);
      expect(kick.tableName(PartParam.oscType), isNot(contains('#')));
      final bass = p.patterns[0].parts[1];
      expect(
        EngineTables.fallback.filterCategoryOf(bass.filterType),
        FilterCategory.highPass,
      );
      expect(
        EngineTables.fallback.nameOf(PeTable.mfx, p.patterns[0].mfxType),
        contains('Reverb'),
      );
    });
  });

  group('music theory', () {
    test('scales and degrees', () {
      expect(Scale.major.notes(60, 8), [60, 62, 64, 65, 67, 69, 71, 72]);
      expect(Scale.minor.noteAt(57, -1), 55);
      expect(Scale.minorPentatonic.noteAt(60, 5), 72);
      expect(Scale.major.contains(0, 61), isFalse);
      expect(Scale.major.snap(0, 61), 60);
      expect(noteName(60), 'C4');
    });

    test('chord sets', () {
      expect(ChordSet.triad.chordFor(Scale.major, 60, 0), [60, 64, 67]);
      expect(ChordSet.triad.chordFor(Scale.major, 60, 1), [62, 65, 69]);
      expect(ChordSet.seventh.chordFor(Scale.minor, 57, 0), [57, 60, 64, 67]);
      expect(ChordSet.power.chordFor(Scale.minor, 57, 0), [57, 64, 69]);
      for (final c in ChordSet.values) {
        expect(c.chordFor(Scale.blues, 60, 3).length, lessThanOrEqualTo(4));
      }
    });
  });

  test('factory patterns resolve every table reference', () {
    final t = EngineTables.fallback;
    final p = TableResolver(t).resolveProject(FactoryPatterns.project());
    for (var i = 0; i < FactoryPatterns.count; i++) {
      for (final part in p.patterns[i].parts) {
        expect(part.tableName(PartParam.oscType), t.nameOf(PeTable.osc, part.oscType));
      }
    }
    final hh = p.patterns[2];
    expect(t.oscCategoryOf(hh.parts[DefaultKit.kick].oscType), OscCategory.kick);
    expect(t.oscCategoryOf(hh.parts[DefaultKit.bass].oscType), OscCategory.synth);
  });
}
