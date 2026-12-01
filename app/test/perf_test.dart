// ADR-004 (docs/PERFORMANCE.md): reactive slices, gestures, incremental
// persistence, pattern blobs and the benchmark harness.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/repository/project_repository.dart';
import 'package:pulsebox/data/repository/project_repository_base.dart';
import 'package:pulsebox/logic/perf/bench.dart';

import 'test_rig.dart';

/// Counts notifications of each listenable.
class Counter {
  final Map<String, int> counts = <String, int>{};
  final List<(Listenable, VoidCallback)> _subs = <(Listenable, VoidCallback)>[];

  void watch(String name, Listenable l) {
    counts[name] = 0;
    void cb() => counts[name] = counts[name]! + 1;
    l.addListener(cb);
    _subs.add((l, cb));
  }

  int operator [](String name) => counts[name]!;

  void reset() => counts.updateAll((_, _) => 0);

  void dispose() {
    for (final (l, cb) in _subs) {
      l.removeListener(cb);
    }
  }
}

/// Records the keys each save writes (keyed storage like the web).
class KeyedMemoryRepository extends ProjectRepositoryBase {
  KeyedMemoryRepository() : super(debounce: const Duration(hours: 1));

  final Map<String, String> store = <String, String>{};
  final List<List<String>> writes = <List<String>>[];

  @override
  Future<void> openStorage() async {}

  @override
  Future<String?> readText() async => null;

  @override
  Future<void> writeText(String text) async {}

  @override
  Future<void> quarantine() async => store.clear();

  @override
  Future<Map<String, Object?>?> readProjectJson() async {
    if (store.isEmpty) return null;
    return ProjectKeys.assemble(<String, Object?>{
      for (final e in store.entries) e.key: jsonDecode(e.value),
    });
  }

  @override
  Future<int> writeDelta(Project project, ProjectDelta delta) async {
    final keys = delta.keys();
    for (final k in keys) {
      store[k] = jsonEncode(ProjectKeys.valueOf(project, k));
    }
    writes.add(keys);
    return keys.length;
  }
}

void main() {
  group('models keep identity', () {
    test('Part.copyWith keeps unchanged lists; Project.copyWith too', () {
      final part = Part();
      final p2 = part.withParam(PartParam.cutoff, 0.3);
      expect(identical(p2.steps, part.steps), isTrue);
      expect(identical(p2.motion, part.motion), isTrue);
      expect(p2.cutoff, closeTo(0.3, 1e-9));
      final proj = Project();
      final next = proj.withPattern(3, GroovePattern(name: 'X'));
      expect(identical(next.patternSets, proj.patternSets), isTrue);
      expect(identical(next.songs, proj.songs), isTrue);
      expect(identical(next.samples, proj.samples), isTrue);
      expect(identical(next.patterns[4], proj.patterns[4]), isTrue);
    });
  });

  group('slices', () {
    late TestRig rig;
    late Counter n;
    setUp(() {
      // Pattern 0 is a used slot (editing an INIT slot changes the list).
      rig = TestRig(project: Project().withPattern(0, GroovePattern(name: 'A')));
      n = Counter();
      final s = rig.session.slices;
      n
        ..watch('session', rig.session)
        ..watch('bpm', s.bpm)
        ..watch('settings', s.patternSettings)
        ..watch('sound0', s.partSound(0))
        ..watch('sound1', s.partSound(1))
        ..watch('sound2', s.partSound(2))
        ..watch('steps0', s.partSteps(0))
        ..watch('steps2', s.partSteps(2))
        ..watch('bar0', s.partBar(0, 0))
        ..watch('bar1', s.partBar(0, 1))
        ..watch('muted2', s.partMuted(2))
        ..watch('muted3', s.partMuted(3))
        ..watch('audible2', s.partAudible(2))
        ..watch('soloed2', s.partSoloed(2))
        ..watch('effective', s.effectiveMutes)
        ..watch('list', s.patternList)
        ..watch('fx1', s.fxSlot(1))
        ..watch('partEditor', rig.gb.partEditor)
        ..watch('sequencer', rig.gb.sequencer)
        ..watch('patterns', rig.gb.patterns)
        ..watch('performance', rig.gb.performance)
        ..watch('transport', rig.gb.transport)
        ..watch('fx', rig.gb.fx)
        ..watch('songs', rig.gb.songs)
        ..watch('sampler', rig.gb.sampler)
        ..watch('events', rig.gb.events);
    });
    tearDown(() {
      n.dispose();
      rig.dispose();
    });

    test('knob edit notifies only that part\'s sound', () {
      rig.gb.partEditor.setParam(PartParam.cutoff, 0.1); // undo entry exists
      n.reset();
      rig.gb.partEditor.setParam(PartParam.cutoff, 0.3); // coalesced
      expect(n['sound0'], 1);
      expect(n['partEditor'], 1);
      for (final k in <String>[
        'sound1', 'sound2', 'steps0', 'bar0', 'muted2', 'bpm', 'settings',
        'list', 'fx1', 'sequencer', 'patterns', 'performance', 'transport',
        'fx', 'songs', 'sampler', 'events',
      ]) {
        expect(n[k], 0, reason: k);
      }
    });

    test('step toggle notifies the step row / bar only', () {
      rig.gb.sequencer.toggleStep(3);
      expect(n['steps0'], 1);
      expect(n['bar0'], 1);
      expect(n['bar1'], 0);
      expect(n['sound0'], 0);
      expect(n['partEditor'], 0);
      expect(n['sequencer'], 1);
      expect(n['patterns'], 0);
      expect(n['steps2'], 0);
    });

    test('mute: engine command + mute slices only', () {
      rig.engine.clearCommands();
      rig.gb.partEditor.setMuted(2, true);
      expect(rig.engine.commandsNamed('pe_set_part_param').single.args, <num>[2, PartParam.mute.value, 1]);
      expect(rig.engine.active.part(2, PartParam.mute), 1);
      expect(n['muted2'], 1);
      expect(n['audible2'], 1);
      expect(n['effective'], 1);
      expect(n['muted3'], 0);
      expect(n['sound2'], 0);
      expect(n['session'], 0);
      expect(n['partEditor'], 0);
      expect(n['sequencer'], 0);
      expect(n['patterns'], 0);
      expect(n['performance'], 1);
      expect(rig.session.pattern.parts[2].muted, isTrue);
      expect(rig.session.slices.partSound(2).value.muted, isTrue);
      expect(rig.session.canUndo, isFalse);
    });

    test('solo: changed parts only, no session notify', () {
      rig.engine.clearCommands();
      rig.gb.performance.setSolo(2, true);
      // 15 other parts muted by the solo, part 2 unchanged.
      expect(rig.engine.commandsNamed('pe_set_part_param'), hasLength(15));
      expect(n['soloed2'], 1);
      expect(n['audible2'], 0);
      expect(n['session'], 0);
      expect(rig.session.slices.partAudible(3).value, isFalse);
      rig.engine.clearCommands();
      rig.gb.performance.setSolo(2, true); // no change
      expect(rig.engine.commandsNamed('pe_set_part_param'), isEmpty);
    });

    test('tempo notifies bpm + transport, not pattern settings', () {
      rig.gb.transport.setBpm(130); // undo entry exists
      n.reset();
      rig.gb.transport.setBpm(133); // coalesced
      expect(n['bpm'], 1);
      expect(n['transport'], 1);
      expect(n['settings'], 0);
      expect(n['patterns'], 0);
      expect(n['partEditor'], 0);
      expect(rig.session.slices.bpm.value, 133);
    });

    test('pattern rename notifies the pattern list, not the parts', () {
      rig.gb.patterns.rename('NEW');
      expect(n['list'], 1);
      expect(n['settings'], 1);
      expect(n['sound0'], 0);
      expect(n['steps0'], 0);
      expect(rig.session.slices.patternList.value.name(0), 'NEW');
    });

    test('equal values never notify', () {
      rig.gb.partEditor.setParam(PartParam.cutoff, 0.3);
      n.reset();
      rig.gb.partEditor.setParam(PartParam.cutoff, 0.3);
      expect(n['sound0'], 0);
      expect(n['partEditor'], 0);
    });
  });

  group('gestures', () {
    late TestRig rig;
    setUp(() => rig = TestRig());
    tearDown(() => rig.dispose());

    test('BPM drag: engine every tick, ≤ 30 Hz commits, one undo step', () {
      final s = rig.session;
      var sessionNotifies = 0;
      s.addListener(() => sessionNotifies++);
      var bpmNotifies = 0;
      s.slices.bpm.addListener(() => bpmNotifies++);
      final depth0 = s.canUndo;
      rig.gb.transport.beginBpmGesture();
      expect(s.inGesture, isTrue);
      for (var i = 1; i <= 60; i++) {
        rig.now += const Duration(milliseconds: 8); // 120 Hz input
        rig.gb.transport.setBpm(120.0 + i);
        expect(rig.engine.active.global(GlobalParam.bpm), 120.0 + i);
        expect(s.slices.bpm.value, 120.0 + i);
      }
      expect(bpmNotifies, 60);
      // 480 ms of drag at ≤ 30 Hz → at most ~15 model commits.
      expect(sessionNotifies, lessThanOrEqualTo(16));
      expect(s.canUndo, isTrue); // first commit made the checkpoint
      rig.gb.transport.endBpmGesture();
      expect(s.inGesture, isFalse);
      expect(s.pattern.bpm, 180);
      expect(depth0, isFalse);
      s.undo();
      expect(s.pattern.bpm, 120);
      expect(s.canUndo, isFalse);
      expect(rig.engine.active.global(GlobalParam.bpm), 120);
    });

    test('knob gesture: one undo step, saved once at the end', () async {
      final repo = KeyedMemoryRepository();
      final r = TestRig(repository: repo);
      addTearDown(r.dispose);
      await repo.save(r.session.project); // baseline
      repo.writes.clear();
      r.gb.partEditor.beginKnob(PartParam.cutoff);
      for (var i = 0; i < 30; i++) {
        r.now += const Duration(milliseconds: 16);
        r.gb.partEditor.setParam(PartParam.cutoff, i / 30);
      }
      expect(repo.hasPendingSave, isFalse);
      r.gb.partEditor.endKnob();
      expect(repo.hasPendingSave, isTrue);
      expect(r.session.part.cutoff, closeTo(29 / 30, 1e-9));
      await repo.flush();
      expect(repo.writes.single, <String>[ProjectKeys.pattern(0)]);
      r.session.undo();
      expect(r.session.part.cutoff, PartParam.cutoff.defaultValue);
      expect(r.session.canUndo, isFalse);
    });
  });

  group('incremental persistence', () {
    test('only changed keys are written', () async {
      final repo = KeyedMemoryRepository();
      final rig = TestRig(repository: repo);
      addTearDown(rig.dispose);
      await repo.save(rig.session.project);
      expect(repo.writes.single, ProjectKeys.allKeys);
      repo.writes.clear();

      rig.session.updatePattern(3, (p) => p.copyWith(name: 'THREE'));
      await repo.flush();
      expect(repo.writes.last, <String>[ProjectKeys.pattern(3)]);

      rig.gb.patterns.select(3);
      await repo.flush();
      expect(repo.writes.last, <String>[ProjectKeys.global]);

      rig.gb.partEditor.setMuted(1, true);
      await repo.flush();
      expect(repo.writes.last, <String>[ProjectKeys.pattern(3)]);

      rig.gb.songs.rename('MY SONG');
      await repo.flush();
      expect(repo.writes.last, <String>[ProjectKeys.song(0)]);

      await repo.flush(); // nothing pending, nothing written
      expect(repo.writes, hasLength(4));

      final loaded = await repo.load();
      expect(loaded.project.patterns[3].name, 'THREE');
      expect(loaded.project.patterns[3].parts[1].muted, isTrue);
      expect(loaded.project.currentPatternIndex, 3);
      expect(loaded.project.songs[0].name, 'MY SONG');
    });

    test('native: second save re-encodes only the changed pattern', () async {
      final tmp = await Directory.systemTemp.createTemp('pulsebox_inc');
      addTearDown(() => tmp.delete(recursive: true));
      final repo = ProjectRepository(
        baseDirectory: () async => tmp,
        debounce: const Duration(hours: 1),
      );
      final p0 = Project().withPattern(1, GroovePattern(name: 'ONE'));
      await repo.save(p0);
      expect(repo.lastDelta!.full, isTrue);
      final p1 = p0.withPattern(5, GroovePattern(name: 'FIVE'));
      await repo.save(p1);
      expect(repo.lastDelta!.patterns, <int>[5]);
      final r = await repo.load();
      expect(jsonEncode(r.project.toJson()), jsonEncode(p1.toJson()));
      expect(r.project.isEmptySlot(7), isTrue);
      // After load the cache is warm: an edit writes one pattern.
      final p2 = r.project.withPattern(9, GroovePattern(name: 'NINE'));
      await repo.save(p2);
      expect(repo.lastDelta!.patterns, <int>[9]);
      final r2 = await repo.load();
      expect(r2.project.patterns[9].name, 'NINE');
      expect(r2.project.patterns[1].name, 'ONE');
      repo.dispose();
    });
  });

  group('pattern blobs', () {
    test('switch = one blob to PENDING + commit, same engine state', () {
      Project project() => Project()
          .withPattern(3, GroovePattern(name: 'B', bpm: 140, swing: 0.25))
          .updatePattern(3, (p) => p.updatePart(2, (x) => x.withStep(5, SeqStep.withNotes(<int>[60]))));
      final legacy = TestRig(project: project());
      final blob = TestRig(project: project(), patternBlobs: true);
      addTearDown(legacy.dispose);
      addTearDown(blob.dispose);
      blob.engine.clearCommands();
      legacy.gb.patterns.select(3);
      blob.gb.patterns.select(3);
      expect(blob.engine.blobs, hasLength(2)); // constructor push + switch
      expect(blob.engine.blobs.last.$1, EditTarget.pending);
      expect(blob.engine.commandsNamed('pe_commit_pending').last.args, <num>[CommitMode.now.value]);
      final a = legacy.engine.active;
      final b = blob.engine.active;
      expect(b.global(GlobalParam.bpm), a.global(GlobalParam.bpm));
      expect(b.global(GlobalParam.swing), closeTo(a.global(GlobalParam.swing), 1e-6));
      for (var p = 0; p < PeConst.numPartSlots; p++) {
        for (var q = 0; q < PartParam.count; q++) {
          expect(b.partParams[p][q], closeTo(a.partParams[p][q], 1e-6), reason: '$p/$q');
        }
        for (var s = 0; s < PeConst.maxSteps; s++) {
          expect(b.steps[p][s]?.notes, a.steps[p][s]?.notes);
        }
      }
      expect(b.steps[2][5], isNotNull);
    });

    test('blob cache: same pattern revision → same bytes, edit → new', () {
      final rig = TestRig(patternBlobs: true);
      addTearDown(rig.dispose);
      final s = rig.session;
      final o = s.pushOverrides(0);
      final a = s.patternBlob(s.pattern, o);
      expect(identical(s.patternBlob(s.pattern, o), a), isTrue);
      rig.gb.partEditor.setParam(PartParam.cutoff, 0.2);
      expect(identical(s.patternBlob(s.pattern, o), a), isFalse);
    });
  });

  test('benchmark harness runs with the fake engine and restores', () async {
    final rig = TestRig();
    addTearDown(rig.dispose);
    final before = rig.session.project;
    final bench = PulseboxBench(
      rig.gb,
      waitFrame: (_) async {},
      driveTicks: true,
      idleFrames: 10,
      dragFrames: 20,
    );
    final r = await bench.run();
    for (final k in <String>['bpmDrag', 'muteToggles', 'patternSwitches', 'idle']) {
      expect(r[k], isA<Map<String, Object?>>(), reason: k);
    }
    final drag = r['bpmDrag']! as Map<String, Object?>;
    expect(drag['commands'], greaterThan(0));
    expect((drag['actionMs']! as Map)['p95'], isNotNull);
    expect(jsonEncode(r), isA<String>());
    expect(rig.session.pattern.bpm, before.patterns[0].bpm);
    expect(rig.session.inGesture, isFalse);
  });
}
