import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/migration_v2.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/presets/factory_patterns.dart';
import 'package:pulsebox/logic/song_arranger.dart';
import 'package:pulsebox/logic/table_resolver.dart';

Map<String, Object?> _rt(Map<String, Object?> json) =>
    (jsonDecode(jsonEncode(json)) as Map<Object?, Object?>).cast<String, Object?>();

/// A minimal v2 project JSON (what the v2 app wrote).
Map<String, Object?> _v2Project() => <String, Object?>{
  'app': 'pulsebox',
  'type': 'project',
  'schemaVersion': 2,
  'currentPatternIndex': 0,
  'patterns': <Object?>[
    <String, Object?>{
      'name': 'V2',
      'bpm': 125,
      'lengthBars': 4,
      'mfxType': 3,
      'mfxHold': true,
      'tables': <String, Object?>{
        'mfx': 'reverb room',
        'groove': 'off',
        'arp': 'up',
      },
      'mfxMotion': <String, Object?>{
        '5': <Object?>[1, 0.2, null],
      },
      'parts': <Object?>[
        <String, Object?>{
          'name': 'KICK',
          'tables': <String, Object?>{'oscType': 'Kick Deep'},
          'steps': <String, Object?>{
            '0': <String, Object?>{'n': <int>[60], 'v': 1, 'g': 1.0},
            '63': <String, Object?>{'n': <int>[60], 'v': 0.5, 'g': 0.5},
          },
        },
        <String, Object?>{
          'name': 'BASS',
          'tables': <String, Object?>{'oscType': 'Saw'},
          'p': <String, Object?>{'modDepth': 0.4},
          'steps': <String, Object?>{
            '2': <String, Object?>{'n': <int>[36], 'v': 0.8, 'g': 0.9, 't': true},
            '3': <String, Object?>{'n': <int>[36], 'v': 0.8, 'g': 0.6},
          },
        },
        <String, Object?>{
          'name': 'IN',
          'tables': <String, Object?>{'oscType': 'Audio In'},
        },
      ],
    },
    null,
  ],
  'patternSets': <Object?>[
    <Object?>[0, null],
  ],
  'settings': <String, Object?>{'midiChannel': 4},
  'samples': <Object?>[],
  'recordings': <Object?>[],
};

void main() {
  group('migration v2 -> v3', () {
    test('render-equivalent defaults', () {
      final p = Project.fromJson(_v2Project());
      expect(p.patterns, hasLength(256));
      expect(p.patternSets, hasLength(8));
      expect(p.songs.every((s) => s.isEmpty), isTrue);
      final pat = p.patterns[0];
      // FX slot 0 = old master FX, slots 1/2 INIT, parallel.
      expect(pat.mfxType, 3);
      expect(pat.fx[0].typeName, 'reverb room');
      expect(pat.fx[0].on, isFalse);
      expect(pat.fx[0].motion.on[5], isTrue);
      expect(pat.fx[0].motion.x[5], 0.2);
      expect(pat.fxChain, FxChain.parallel);
      expect(pat.mfxHold, isTrue);
      expect(pat.lastStep, 16);
      expect(pat.rollType, 2);
      expect(pat.accentDrum.isEmpty, isTrue);
      // Steps: tie -> gate 1.0, non-tie gates capped at 0.99.
      final kick = pat.parts[0];
      final bass = pat.parts[1];
      expect(kick.steps[0].gate, 0.99);
      expect(kick.steps[63].gate, 0.5);
      expect(bass.steps[2].gate, 1.0);
      expect(bass.steps[2].tie, isTrue);
      expect(bass.steps[3].gate, 0.6);
      // Kinds and accent groups.
      expect(kick.kind, PartKind.drum);
      expect(kick.accentGroup, AccentGroup.drum);
      expect(bass.kind, PartKind.synth);
      expect(bass.accentGroup, AccentGroup.synth);
      expect(pat.parts[2].kind, PartKind.generic);
      expect(pat.parts[2].accentGroup, AccentGroup.none);
      // New params keep v2 behaviour.
      for (final part in pat.parts.take(3)) {
        expect(part[PartParam.modDest], -1);
        expect(part[PartParam.modSync], -1);
        expect(part.swingSw, isTrue);
        expect(part.chokeGroup, 0);
        expect(part.outBus, OutBus.main);
        expect(part[PartParam.oscEdit2], 0.5);
        expect(part.drive, 0);
        expect(part.roll, isFalse);
      }
      expect(bass[PartParam.modDepth], 0.4);
      // Settings: tube off, MIDI all on the old channel.
      expect(p.settings.tubeOn, isFalse);
      expect(p.settings.midi.partChannels.toSet(), {4});
      expect(p.settings.midiChannel, 4);
    });

    test('migrated pattern pushes like v2 (accent level 0, FX ON untouched)', () {
      final p = Project.fromJson(_v2Project());
      final r = CommandRecorder();
      p.patterns[0].pushTo(r);
      final accentLevels = r.commands.where(
        (c) => c.name == 'pe_set_part_param' && c.intArg(0) >= 16,
      );
      expect(accentLevels.map((c) => c.doubleArg(2)).toSet(), {0.0});
      expect(
        r.commands.where((c) => c.name == 'pe_set_step' && c.intArg(0) >= 16),
        isEmpty,
      );
      expect(
        r.commands.where(
          (c) => c.name == 'pe_set_fx_param' && c.intArg(1) == FxParam.on.value,
        ),
        isEmpty,
      );
      final gates = <double>[
        for (final c in r.commands)
          if (c.name == 'pe_set_step' && c.intArg(0) == 1) c.doubleArg(8),
      ];
      expect(gates, [1.0, 0.6]);
    });

    test('v3 JSON round trip is lossless; writer emits v3', () {
      final p = Project.fromJson(_v2Project());
      final json = _rt(p.toJson());
      expect(json['schemaVersion'], 3);
      final pat0 = (json['patterns']! as List<Object?>)[0]! as Map<String, Object?>;
      expect(pat0.containsKey('mfxType'), isFalse);
      expect(pat0['fx'], isA<List<Object?>>());
      final again = Project.fromJson(json);
      expect(jsonEncode(again.toJson()), jsonEncode(p.toJson()));
    });

    test('v2 pattern file / PCP pattern migrate', () {
      final v2 = (_v2Project()['patterns']! as List<Object?>)[0]!
          as Map<String, Object?>;
      final pat = Project.patternFromJson(v2, version: 2);
      expect(pat.parts[1].steps[2].gate, 1.0);
      final file = <String, Object?>{
        'app': 'pulsebox',
        'type': 'pattern',
        'schemaVersion': 2,
        'pattern': v2,
      };
      expect(Project.patternFromFileJson(file).fx[0].typeName, 'reverb room');
    });

    test('kind heuristic', () {
      expect(MigrationV2.kindFromOscName('kick 909|kick#kick'), PartKind.drum);
      expect(MigrationV2.kindFromOscName('Hat Closed'), PartKind.drum);
      expect(MigrationV2.kindFromOscName('Supersaw'), PartKind.synth);
      expect(MigrationV2.kindFromOscName('noise white|noise#noise'), PartKind.synth);
      expect(MigrationV2.kindFromOscName('Audio In'), PartKind.generic);
      expect(MigrationV2.kindFromOscName(''), PartKind.generic);
    });

    test('v1 files migrate straight to v3 with kinds', () {
      final p = Project.fromJson(<String, Object?>{
        'schemaVersion': 1,
        'patterns': <Object?>[
          <String, Object?>{
            'name': 'OLD',
            'parts': <Object?>[
              <String, Object?>{'voice': 'kick'},
              <String, Object?>{'voice': 'synthSaw'},
            ],
            'steps': <Object?>[],
          },
        ],
      });
      expect(p.patterns, hasLength(256));
      expect(p.patterns[0].parts[0].kind, PartKind.drum);
      expect(p.patterns[0].parts[1].kind, PartKind.synth);
    });
  });

  group('v3 model', () {
    test('128 steps, gate in steps, tie alias', () {
      final s = SeqStep.withNotes([60], gate: 40);
      expect(s.gate, 40);
      expect(s.tie, isTrue);
      expect(s.coveredSteps, 40);
      expect(SeqStep.withNotes([60], gate: 500).gate, 128);
      expect(s.copyWith(tie: false).gate, SeqStep.untieGate);
      expect(SeqStep.withNotes([60], gate: 0.3).copyWith(tie: true).gate, 1.0);
      expect(SeqStep.fromJson({'n': [60], 'g': 0.4, 't': true}).gate, 1.0);
      final part = Part().withStep(127, s);
      final back = Part.fromJson(_rt(part.toJson()));
      expect(back.steps[127].gate, 40);
      final stepJson = (part.toJson()['steps']! as Map<String, Object?>)['127'];
      expect(stepJson, isNot(contains('t')));
    });

    test('part v3 params, kind, wave, base note = last note', () {
      final part = Part.from(
        values: {PartParam.chokeGroup: 2, PartParam.modDepth: -0.5},
        lastNote: 48,
        waveName: 'Saw+Squ',
      ).withKind(PartKind.synth);
      expect(part[PartParam.baseNote], 48);
      expect(part.withParam(PartParam.baseNote, 50).lastNote, 50);
      final json = part.toJson();
      expect(json['kind'], 'synth');
      expect((json['p']! as Map).containsKey('partKind'), isFalse);
      expect((json['p']! as Map).containsKey('baseNote'), isFalse);
      final back = Part.fromJson(_rt(json));
      expect(back.kind, PartKind.synth);
      expect(back.chokeGroup, 2);
      expect(back[PartParam.modDepth], -0.5);
      expect(back.waveName, 'Saw+Squ');
      expect(back.lastNote, 48);
    });

    test('pattern: last step, playable steps, loop length, ticks', () {
      final p = GroovePattern(lengthBars: 2, lastStep: 12, beat: Beat.sixteenthTriplet);
      expect(p.lengthSteps, 32);
      expect(p.playedSteps, 24);
      expect(p.isPlayable(11), isTrue);
      expect(p.isPlayable(12), isFalse);
      expect(p.playableSteps.length, 24);
      expect(p.loopTicks, 24 * 16);
      expect(p.loopSeconds, closeTo(24 * Beat.sixteenthTriplet.stepSeconds(120), 1e-9));
      expect(p.globalValue(GlobalParam.lastStep), 12);
      expect(p.globalValue(GlobalParam.length), 32);
    });

    test('accent tracks, FX slots and arp scale round-trip', () {
      // Dynamic FX slots: routing lives in the slots (FxSlot.input), so a
      // replaced slot brings its own input; apply the legacy chain last.
      final p = GroovePattern(
        arpScale: ArpScale.pelog,
        arpSpan: 3,
        rollType: 4,
        accentDrum: AccentTrack(level: 0.8).withStep(4, true).withLevelMotionPoint(4, 1),
      )
          .withFx(2, FxSlot(type: 5, typeName: 'Drive', p1: 0.1, p2: 0.9, on: false))
          .copyWith(fxChain: FxChain.abc);
      final back = GroovePattern.fromJson(_rt(p.toJson()));
      expect(back.fxChain, FxChain.abc);
      expect(back.arpScale, ArpScale.pelog);
      expect(back.arpSpan, 3);
      expect(back.rollType, 4);
      expect(back.accentDrum.steps[4], isTrue);
      expect(back.accentDrum.level, 0.8);
      expect(back.accentDrum.levelMotion[4], 1);
      expect(back.fx[2].typeName, 'Drive');
      expect(back.fx[2].on, isFalse);
      expect(back.fx[2].p2, 0.9);
      expect(back.globalValue(GlobalParam.arpScaleMask), ArpScale.pelog.mask);
    });

    test('pattern push: accents (level only when non-empty), FX slots, overrides', () {
      final empty = CommandRecorder();
      GroovePattern().pushTo(empty);
      // 3 default slots × type, P1, P2, input (dynamic FX slots).
      expect(
        empty.commands.where((c) => c.name == 'pe_set_fx_param').length,
        12,
      );
      final p = GroovePattern(
        accentSynth: AccentTrack(level: 0.7).withStep(3, true),
      );
      final r = CommandRecorder();
      p.pushTo(
        r,
        overrides: PushOverrides(
          mutes: List<bool>.generate(16, (i) => i == 2),
          bpm: 99,
        ),
      );
      expect(r.commands.contains(EngineCommand.setPartParam(17, PartParam.level, 0.7)), isTrue);
      expect(r.commands.contains(EngineCommand.setStep(17, 3, on: true)), isTrue);
      expect(r.commands.contains(EngineCommand.setPartParam(2, PartParam.mute, 1)), isTrue);
      expect(r.commands.contains(EngineCommand.setGlobalParam(GlobalParam.bpm, 99)), isTrue);
      expect(r.commands.any((c) => c.name == 'pe_set_global_param' && c.intArg(0) == 7), isFalse);
    });

    test('arp scales: 31 masks, slider notes per engine span rule', () {
      expect(ArpScale.values, hasLength(31));
      expect(ArpScale.chromatic.mask, 4095);
      expect(ArpScale.ionian.mask, 0xAB5);
      expect(ArpScale.octaves.sliderNotes(60, 1), [60, 72]);
      expect(ArpScale.octaves.sliderNotes(60, 2), [48, 60, 72]);
      expect(ArpScale.fifths.sliderNotes(60, 4).first, 36);
      expect(ArpScale.fifths.sliderNotes(60, 4).last, 84);
      expect(ArpScale.fromMask(ArpScale.dorian.mask), ArpScale.dorian);
    });

    test('MIDI map defaults and JSON', () {
      final m = MidiMap();
      expect(m.partsOn(10), List.generate(10, (i) => i));
      expect(m.channelOf(10), 1);
      expect(m.ccMap[74], PartParam.cutoff);
      final m2 = m.withCc(20, PartParam.cutoff).withPartChannel(3, 0).withDrumNote(0, 35);
      expect(m2.ccFor(PartParam.cutoff), 20);
      expect(m2.ccMap.containsKey(74), isFalse);
      final back = MidiMap.fromJson(_rt(m2.toJson()));
      expect(back, m2);
      final s = const GlobalSettings().copyWith(midi: m2, tubeOn: true, masterTune: 12);
      final sb = GlobalSettings.fromJson(_rt(s.toJson()));
      expect(sb.midi, m2);
      expect(sb.tubeOn, isTrue);
      expect(sb.masterTune, 12);
    });
  });

  group('songs', () {
    Song song() => Song(
      name: 'S',
      positions: const [
        SongPosition(pattern: 0),
        SongPosition(pattern: 1, noteOffset: 2),
        SongPosition(pattern: 2, bpm: 140, mutes: 5),
      ],
      events: const [
        SongEvent(1, 96, SongEventType.note, [11, 60, 0.8]),
        SongEvent(0, 0, SongEventType.mute, [3, 1]),
        SongEvent(2, 48, SongEventType.param, [10, 7, 0.4]),
        SongEvent(1, 192, SongEventType.tempo, [150]),
      ],
    );

    test('events sorted, JSON round trip', () {
      final s = song();
      expect(s.events.map((e) => (e.pos, e.tick)), [(0, 0), (1, 96), (1, 192), (2, 48)]);
      final back = Song.fromJson(_rt(s.toJson()));
      expect(back.positions, s.positions);
      expect(back.events, s.events);
      expect(back.positions[2].isMuted(2), isTrue);
      expect(back.positions[2].isMuted(1), isFalse);
    });

    test('insert / delete / move keep events with their positions', () {
      final s = song().insertPosition(1);
      expect(s.positions, hasLength(4));
      expect(s.positions[1], const SongPosition(pattern: 1, noteOffset: 2));
      expect(s.eventsAt(2).map((e) => e.type), [SongEventType.note, SongEventType.tempo]);
      final d = s.deletePosition(2);
      expect(d.positions, hasLength(3));
      expect(d.events.any((e) => e.type == SongEventType.note), isFalse);
      expect(d.eventsAt(2).single.type, SongEventType.param);
      final m = song().movePosition(0, 2);
      expect(m.positions.last.pattern, 0);
      expect(m.eventsAt(2).single.type, SongEventType.mute);
      expect(m.eventsAt(0).length, 2);
    });

    test('overdub replaces only the recorded groups in range; erase', () {
      final s = song().withOverdub(
        const [SongEvent(1, 120, SongEventType.pad, [0, 60, 1])],
        fromPos: 0,
        fromTick: 0,
        toPos: 2,
        toTick: 0,
      );
      expect(s.events.where((e) => e.type == SongEventType.note), hasLength(1));
      final n = song().withOverdub(
        const [SongEvent(1, 120, SongEventType.note, [11, 62, 1])],
        fromPos: 1,
        fromTick: 0,
        toPos: 2,
        toTick: 0,
      );
      expect(n.events.where((e) => e.type == SongEventType.note).single.intArg(1), 62);
      expect(n.events.where((e) => e.type == SongEventType.tempo), hasLength(1));
      final er = song().withEventsErased(groups: {SongEventGroup.knobs});
      expect(er.events.any((e) => e.type == SongEventType.param), isFalse);
      expect(er.events, hasLength(3));
    });

    test('arranger: durations with tempo events, overrides, timed events', () {
      final patterns = <GroovePattern>[
        GroovePattern(bpm: 120),
        GroovePattern(bpm: 100, lengthBars: 2),
        GroovePattern(bpm: 90),
      ];
      final arr = SongArranger((i) => patterns[i]);
      final s = song();
      expect(arr.positionSeconds(s, 0), closeTo(2.0, 1e-9));
      // Pattern 1: 768 ticks at 100 BPM, tempo 150 from tick 192.
      expect(
        arr.positionSeconds(s, 1),
        closeTo(192 / 96 * 0.6 + 576 / 96 * 0.4, 1e-9),
      );
      expect(arr.positionSeconds(s, 2), closeTo(16 * 0.25 * 60 / 140, 1e-9));
      final locked = s.copyWith(tempoLock: true, bpm: 60);
      expect(arr.baseBpm(locked, 2), 60);
      final ov = arr.overrides(s, 2, solo: {1});
      expect(ov.bpm, 140);
      expect(ov.mutes![0], isTrue); // position mute mask (bits 0, 2)
      expect(ov.mutes![1], isFalse); // soloed
      expect(ov.mutes![3], isTrue); // muted by the solo
      final r = CommandRecorder();
      arr.pushEvents(r, s, 1, transpose: 1);
      final timed = r.commands.where((c) => c.name == 'pe_add_timed_event').toList();
      expect(timed.first.args, [0, TimedEventType.globalParam.value, 0, GlobalParam.transpose.value, 3.0, 0.0]);
      expect(timed.any((c) => c.intArg(1) == TimedEventType.noteOn.value && c.intArg(0) == 96), isTrue);
      // UX v5: the summary lists blocks. A position inserted with the
      // position-level API is its own block; repeats come from the block API.
      expect(SongArranger.summary(song().insertPosition(0)), 'A01, A01, A02(+2), A03');
      expect(SongArranger.summary(song().withBlockRepeats(0, 2)), 'A01 x2, A02(+2), A03');
    });

    test('factory songs reference factory patterns', () {
      final p = FactoryPatterns.project();
      expect(p.songs[0].name, 'PULSE TOUR');
      expect(p.songs[0].nextSong, 1);
      expect(p.songs[1].positions, isNotEmpty);
      for (final s in p.songs.take(2)) {
        for (final pos in s.positions) {
          expect(p.isEmptySlot(pos.pattern), isFalse);
        }
      }
      expect(p.patterns[7].lastStep, 14);
      expect(p.patterns[9].lengthBars, 8);
      expect(p.patterns[6].accentSynth.isEmpty, isFalse);
      expect(p.patterns[8].parts[DefaultKit.snare].motion[PartParam.roll], isNotNull);
      final resolved = TableResolver(EngineTables.fallback).resolveProject(p);
      expect(resolved.patterns[6].fx[1].typeName, 'Drive');
    });
  });

  group('dynamic FX slots (UX v5 §4)', () {
    Map<String, Object?> rt(Map<String, Object?> j) =>
        (jsonDecode(jsonEncode(j)) as Map).cast<String, Object?>();

    test('v3 JSON (3 slots + fxChain) migrates to equivalent inputs', () {
      for (final c in FxChain.values) {
        final v3 = GroovePattern().toJson()
          ..remove('fxRouting')
          ..['fxChain'] = c.name
          ..['fx'] = <Object?>[
            for (final f in GroovePattern.defaultFx) f.toJson()..remove('input'),
          ];
        final p = GroovePattern.fromJson(rt(v3));
        final (a, b) = c.inputs;
        expect(p.fxInputs, <int>[-1, a, b], reason: c.name);
        expect(p.fxChain, c);
        // Engine commands: same inputs as the engine alias of the v3 data.
        final rec = CommandRecorder();
        p.pushTo(rec);
        final inputs = <int, num>{
          for (final cmd in rec.commands)
            if (cmd.name == 'pe_set_fx_param' && cmd.intArg(1) == FxParam.input.value)
              cmd.intArg(0): cmd.args[2],
        };
        expect(inputs, <int, num>{0: -1, 1: a, 2: b});
        expect(
          rec.commands.any((x) =>
              x.name == 'pe_set_global_param' &&
              x.intArg(0) == GlobalParam.fxSlotCount.value &&
              x.args[1] == 3),
          isTrue,
        );
      }
    });

    test('JSON helper MigrationFxSlots.patternJson', () {
      final j = <String, Object?>{
        'fxChain': 'abc',
        'fx': <Object?>[<String, Object?>{'type': 1}, <String, Object?>{}, <String, Object?>{}],
      };
      MigrationFxSlots.patternJson(j);
      expect(j['fxRouting'], MigrationFxSlots.marker);
      expect(((j['fx']! as List)[1] as Map)['input'], 0);
      expect(((j['fx']! as List)[2] as Map)['input'], 1);
      expect(MigrationFxSlots.patternJson(j), same(j));
    });

    test('8 slots round-trip, remove/move remap parts, inputs and motion', () {
      var p = GroovePattern();
      for (var i = 0; i < 6; i++) {
        p = p.withFxSlotAdded();
      }
      expect(p.fxSlotCount, PeConst.fxSlotsMax);
      expect(identical(p.withFxSlotAdded(), p), isTrue);
      p = p
          .updateFx(5, (f) => f.copyWith(input: 3))
          .updateFx(7, (f) => f.copyWith(input: 5))
          .updatePart(
            4,
            (x) => x
                .withParam(PartParam.mfxSend, 1)
                .withParam(PartParam.fxSelect, 5)
                .withMotionPoint(PartParam.fxSelect, 8, 7)
                .withMotionPoint(PartParam.fxSelect, 0, 3),
          );
      final back = GroovePattern.fromJson(rt(p.toJson()));
      expect(back.fxSlotCount, 8);
      expect(back.fxInputs, p.fxInputs);
      expect(back.parts[4].fxSelect, 5);
      // Invalid input (forward link) is dropped on load.
      final bad = rt(p.toJson());
      ((bad['fx']! as List)[2] as Map)['input'] = 6;
      expect(GroovePattern.fromJson(bad).fx[2].input, -1);

      final r = p.withFxSlotRemoved(3);
      expect(r.fxSlotCount, 7);
      expect(r.fx[4].input, -1, reason: 'took the removed slot');
      expect(r.fx[6].input, 4, reason: '7 <- 5 becomes 6 <- 4');
      expect(r.parts[4].fxSelect, 4);
      expect(r.parts[4].motion[PartParam.fxSelect]![8], 6);
      expect(r.parts[4].motion[PartParam.fxSelect]![0], isNull);

      final m = p.withFxSlotMoved(5, 1);
      expect(m.parts[4].fxSelect, 1);
      expect(m.fx[1].input, -1, reason: 'link to slot 3 would point forward');
      expect(m.fx[7].input, 1, reason: 'follows its source');
      expect(m.parts[4].motion[PartParam.fxSelect]![0], 4);
      for (var s = 0; s < m.fxSlotCount; s++) {
        expect(m.fx[s].input, lessThan(s));
      }
    });
  });
}
