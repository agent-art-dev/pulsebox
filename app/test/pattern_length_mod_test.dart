import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/logic/param_format.dart';
import 'package:pulsebox/ui/panels/edit_section.dart' show ModInfo, ModShapeView;

import 'test_rig.dart';

void main() {
  late TestRig rig;
  setUp(() => rig = TestRig());
  tearDown(() => rig.dispose());

  group('pattern length from the bar buttons', () {
    test('extending with repeat copies the loop of every part', () {
      final seq = rig.gb.sequencer;
      expect(seq.lengthBars, 1);
      rig.session.selectPart(0);
      seq.toggleStep(0);
      seq.toggleStep(4, part: 2);
      rig.gb.patterns.resizeBars(4);
      expect(seq.lengthBars, 4);
      final kick = rig.session.pattern.parts[0].steps;
      final hat = rig.session.pattern.parts[2].steps;
      for (final bar in <int>[1, 2, 3]) {
        expect(kick[bar * 16].on, isTrue, reason: 'kick bar $bar');
        expect(hat[bar * 16 + 4].on, isTrue, reason: 'part 3 bar $bar');
        expect(kick[bar * 16 + 1].on, isFalse);
      }
      // the engine plays the new bars
      expect(rig.engine.active.steps[0][48], isNotNull);
      // one undo step
      rig.session.undo();
      expect(rig.session.pattern.lengthBars, 1);
      expect(rig.session.pattern.parts[0].steps[16].on, isFalse);
    });

    test('a 2-bar loop repeats bar by bar', () {
      final seq = rig.gb.sequencer;
      rig.gb.patterns.setLengthBars(2);
      rig.session.selectPart(0);
      seq.toggleStep(0);
      seq.toggleStep(17);
      rig.gb.patterns.resizeBars(4);
      final steps = rig.session.pattern.parts[0].steps;
      expect(steps[32].on, isTrue);
      expect(steps[49].on, isTrue);
      expect(steps[33].on, isFalse);
    });

    test('empty extension and shortening only change the length', () {
      final seq = rig.gb.sequencer;
      rig.session.selectPart(0);
      seq.toggleStep(0);
      rig.gb.patterns.resizeBars(3, repeat: false);
      expect(seq.lengthBars, 3);
      expect(rig.session.pattern.parts[0].steps[16].on, isFalse);
      rig.gb.patterns.resizeBars(1);
      expect(seq.lengthBars, 1);
      rig.gb.patterns.resizeBars(99, repeat: false);
      expect(seq.lengthBars, PeConst.maxBars);
    });
  });

  group('MOD', () {
    test('choosing a destination with MOD off switches it on', () {
      final ed = rig.gb.partEditor;
      rig.session.selectPart(9);
      expect(rig.session.part.modType, 0);
      expect(ed.modActive(), isFalse);
      ed.setModDest(ModDest.cutoff);
      expect(rig.session.part.modType, isNot(0));
      expect(rig.session.tables.nameOf(PeTable.mod, rig.session.part.modType), 'Triangle');
      expect(rig.session.part[PartParam.modDepth], 0.5);
      expect(ed.modActive(), isTrue);
      expect(rig.engine.active.part(9, PartParam.modDepth), 0.5);
    });

    test('a MOD type keeps a depth that was set', () {
      final ed = rig.gb.partEditor;
      rig.session.selectPart(9);
      ed.setParam(PartParam.modDepth, -0.3);
      ed.setTable(PartParam.modType, 2);
      expect(rig.session.part[PartParam.modDepth], -0.3);
      ed.setTable(PartParam.modType, 0);
      expect(ed.modActive(), isFalse);
    });

    test('status line explains silent and active settings', () {
      ModInfo info(String type, {double depth = 0.5, int sync = -1, int dest = -1, bool filterOff = false}) =>
          ModInfo.of(
            type,
            depth: depth,
            speed: 0.5,
            sync: sync,
            dest: ModDest.fromValue(dest),
            bpm: 120,
            filterOff: filterOff,
          );
      expect(info('Off').active, isFalse);
      expect(info('Off').status, contains('MOD TYPE'));
      expect(info('Triangle', depth: 0).status, contains('DEPTH is 0'));
      final tri = info('Triangle', dest: 5, filterOff: true);
      expect(tri.active, isTrue);
      expect(tri.shape, ModShapeView.triangle);
      expect(tri.status, contains('Cutoff'));
      expect(tri.status, contains('low-pass'));
      expect(info('LFO Saw > Cutoff').status, contains('Cutoff'));
      expect(info('Sync Saw Down > Amp').shape, ModShapeView.sawDown);
      // classic synced: speed 0.5 -> 32 / 2^5 = 1 beat at 120 BPM = 0.5 s
      final synced = info('Saw', sync: 1);
      expect(synced.periodSeconds, closeTo(0.5, 1e-9));
      expect(synced.status, contains('1/4'));
      // free v3 curve: 0.05 * 400^0.5 = 1 Hz
      expect(info('LFO Tri > Pitch').periodSeconds, closeTo(1.0, 1e-9));
    });

    test('MOD SPEED label follows the type curve', () {
      expect(ParamFormat.modSpeed(0.3, typeName: 'LFO Tri > Pitch', sync: -1), '0.3 Hz');
      expect(ParamFormat.modSpeed(0.3, typeName: 'Triangle', sync: -1), '0.5 Hz');
      expect(ParamFormat.modSpeed(0.5, typeName: 'Triangle', sync: 1), '1/4');
      expect(ParamFormat.modSpeed(0.0, typeName: 'Sync Tri > Cutoff', sync: -1), '4 bars');
    });
  });
}
