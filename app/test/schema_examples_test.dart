import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/presets/factory_patterns.dart';
import 'package:pulsebox/logic/table_resolver.dart';

import 'json_schema_lite.dart';

/// The JSON examples in docs/schema/ (shared with the MCP server) must load,
/// and the v3 examples plus everything the app writes must validate against
/// pulse_project.v3.schema.json.
Map<String, Object?> _read(String name) {
  final f = File('../docs/schema/$name');
  return (jsonDecode(f.readAsStringSync()) as Map<Object?, Object?>)
      .cast<String, Object?>();
}

Map<String, Object?> _roundTrip(Map<String, Object?> json) =>
    (jsonDecode(jsonEncode(json)) as Map<Object?, Object?>).cast<String, Object?>();

void main() {
  final schema = JsonSchemaLite(_read('pulse_project.v3.schema.json'));

  test('example_project.v2.json loads (migrated) and round-trips', () {
    final p = Project.fromJson(_read('example_project.v2.json'));
    expect(p.patterns, hasLength(256));
    expect(p.patternSets, hasLength(8));
    expect(p.patterns[0].name, 'DEEP HOUSE');
    expect(p.patterns[1].name, 'MINIMAL');
    expect(p.isEmptySlot(2), isTrue);
    expect(p.patternSets[0][1], 1);
    expect(p.samples.single.slot, 0);
    expect(p.recordings.single.events, hasLength(7));
    expect(p.patterns[0].parts[13].motion[PartParam.cutoff]![20], 0.78);
    final again = Project.fromJson(_roundTrip(p.toJson()));
    expect(jsonEncode(again.toJson()), jsonEncode(p.toJson()));
    expect(schema.validate(_roundTrip(p.toJson())), isEmpty);
    final resolved = TableResolver(EngineTables.fallback).resolveProject(p);
    final kick = resolved.patterns[1].parts[0];
    expect(EngineTables.fallback.oscCategoryOf(kick.oscType), OscCategory.kick);
    expect(kick.kind, PartKind.drum);
    expect(kick.accentGroup, AccentGroup.drum);
  });

  test('example_pattern.v2.json loads as a pattern file', () {
    final pat = Project.patternFromFileJson(_read('example_pattern.v2.json'));
    expect(pat.lengthBars, 2);
    expect(pat.parts[10].steps[2].notes, [33]);
    expect(pat.mfxMotion.on[28], isTrue);
    expect(pat.fx[0].motion.on[28], isTrue);
  });

  test('v3 examples validate against the v3 schema', () {
    expect(schema.validate(_read('example_project.v3.json')), isEmpty);
    expect(
      schema.validate(_read('example_pattern.v3.json'), ref: 'PatternFile'),
      isEmpty,
    );
  });

  test('example_project.v3.json loads with all v3 features', () {
    final p = Project.fromJson(_read('example_project.v3.json'));
    final mn = p.patterns[1];
    expect(mn.lengthBars, 2);
    expect(mn.lastStep, 14);
    expect(mn.rollType, 3);
    expect(mn.fxChain, FxChain.a2b);
    expect(mn.arpScale, ArpScale.phrygian);
    expect(mn.accentDrum.steps[6], isTrue);
    expect(mn.accentDrum.level, 0.6);
    expect(mn.fx[1].motion.x[12], 0.8);
    final acid = mn.parts[4];
    expect(acid.kind, PartKind.synth);
    expect(acid.steps[0].gate, 1.5);
    expect(acid.steps[0].tie, isTrue);
    expect(acid.modDest, ModDest.cutoff);
    expect(acid[PartParam.modDepth], -0.4);
    expect(acid.waveName, 'saw');
    expect(p.settings.tubeOn, isTrue);
    expect(p.settings.midi.partChannels[10], 1);
    expect(p.settings.midi.ccMap[74], PartParam.cutoff);
    final song = p.songs[0];
    expect(song.name, 'DEMO');
    expect(song.tempoLock, isTrue);
    expect(song.positions, hasLength(5));
    expect(song.positions[2].noteOffset, 2);
    expect(song.positions[3].bpm, 126);
    expect(song.positions[3].isMuted(0), isTrue);
    expect(song.events.map((e) => e.type), contains(SongEventType.tempo));
    expect(p.songs[1].isDefault, isTrue);
    final again = Project.fromJson(_roundTrip(p.toJson()));
    expect(jsonEncode(again.toJson()), jsonEncode(p.toJson()));
  });

  test('example_pattern.v3.json loads as a pattern file', () {
    final pat = Project.patternFromFileJson(_read('example_pattern.v3.json'));
    expect(pat.accentSynth.levelMotion[10], 0.9);
    expect(pat.accentDrum.steps[24], isTrue);
    expect(pat.fx, hasLength(3));
  });

  test('everything the app writes validates (factory, INIT, pattern file)', () {
    final factory = FactoryPatterns.project();
    expect(schema.validate(_roundTrip(factory.toJson())), isEmpty);
    expect(schema.validate(_roundTrip(Project().toJson())), isEmpty);
    for (final pat in FactoryPatterns.patterns()) {
      expect(
        schema.validate(_roundTrip(Project.patternFileJson(pat)), ref: 'PatternFile'),
        isEmpty,
        reason: pat.name,
      );
    }
  });

  test('the validator catches errors', () {
    final bad = _read('example_project.v3.json')
      ..['currentPatternIndex'] = 300
      ..['bogus'] = 1;
    final errors = schema.validate(bad);
    expect(errors.any((e) => e.contains('currentPatternIndex')), isTrue);
    expect(errors.any((e) => e.contains('bogus')), isTrue);
  });
}
