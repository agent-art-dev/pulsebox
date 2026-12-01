// Master-FX touch pad: exact engine commands, factory FX routing, the
// "no parts are sent" one-tap fix. The same records are replayed against the
// real web bridge + worklet + wasm engine in
// packages/pulse_engine/web_build/test_touchpad.mjs.
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/presets/factory_patterns.dart';
import 'package:pulsebox/logic/controllers/performance_controller.dart';

import 'test_rig.dart';

/// Commands sent since the last call (and clears the log).
List<EngineCommand> _take(TestRig rig) {
  final out = List<EngineCommand>.of(rig.engine.commands);
  rig.engine.commands.clear();
  return out;
}

/// Expects exactly `pe_set_global_param` MFX_X = [x], MFX_Y = [y],
/// MFX_ON = [on] (in that order: PerformanceController.setMfx).
void _expectMfx(List<EngineCommand> c, double x, double y, int on) {
  expect(c.map((e) => e.name).toList(), <String>[
    'pe_set_global_param',
    'pe_set_global_param',
    'pe_set_global_param',
  ]);
  expect(c[0].args[0], GlobalParam.mfxX.value); // 9
  expect(c[0].args[1], closeTo(x, 1e-9));
  expect(c[1].args[0], GlobalParam.mfxY.value); // 10
  expect(c[1].args[1], closeTo(y, 1e-9));
  expect(c[2].args[0], GlobalParam.mfxOn.value); // 8
  expect(c[2].args[1], on);
}

void main() {
  late TestRig rig;

  setUp(() => rig = TestRig());
  tearDown(() => rig.dispose());

  test('touch pad on FX 1 emits exactly MFX X/Y/ON per event (no hold)', () {
    final perf = rig.gb.performance;
    expect(perf.touchMode, TouchPadMode.mfx);
    expect(perf.touchFxSlot, 0);
    expect(rig.session.pattern.mfxHold, isFalse);
    _take(rig);

    perf.touchDown(0.9, 0.8);
    _expectMfx(_take(rig), 0.9, 0.8, 1);
    perf.touchMove(0.5, 0.25);
    _expectMfx(_take(rig), 0.5, 0.25, 1);
    perf.touchMove(1.4, -1); // clamped
    _expectMfx(_take(rig), 1, 0, 1);
    perf.touchUp(); // stored slot 0 ON is off -> off at the last position
    _expectMfx(_take(rig), 1, 0, 0);
    expect(rig.engine.performanceGlobals[GlobalParam.mfxOn.value], 0);
    // A move without a touch does nothing.
    perf.touchMove(0.3, 0.3);
    expect(_take(rig), isEmpty);
  });

  test('HOLD: release keeps MFX on; HOLD off turns it off', () {
    final perf = rig.gb.performance;
    rig.gb.patterns.setMfxHold(true);
    _take(rig); // setMfxHold(true) sends nothing
    perf.touchDown(0.9, 0.8);
    _expectMfx(_take(rig), 0.9, 0.8, 1);
    perf.touchUp();
    expect(_take(rig), isEmpty); // nothing sent: engine keeps on/x/y
    expect(rig.engine.performanceGlobals[GlobalParam.mfxOn.value], 1);
    expect(
      rig.engine.performanceGlobals[GlobalParam.mfxX.value],
      closeTo(0.9, 1e-6),
    );
    rig.gb.patterns.setMfxHold(false);
    final off = _take(rig)
        .where((c) => c.name == 'pe_set_global_param')
        .toList();
    expect(off.single.args[0], GlobalParam.mfxOn.value);
    expect(off.single.args[1], 0);
    expect(rig.engine.performanceGlobals[GlobalParam.mfxOn.value], 0);
  });

  test('Master FX tile path: forced MFX mode from another touch mode', () {
    final perf = rig.gb.performance..setTouchMode(TouchPadMode.touchScale);
    _take(rig);
    // TouchSurface(forceMode: mfx).onPointerDown
    perf.setTouchMode(TouchPadMode.mfx);
    perf.touchDown(0.9, 0.8);
    _expectMfx(_take(rig), 0.9, 0.8, 1);
  });

  test('touch pad on FX 2 drives slot 1 P1/P2/ON, release restores', () {
    final perf = rig.gb.performance..setTouchFxSlot(1);
    _take(rig);
    perf.touchDown(0.9, 0.8);
    final c = _take(rig);
    expect(c.map((e) => '${e.name}:${e.args[0]}:${e.args[1]}').toList(), <String>[
      'pe_set_fx_param:1:${FxParam.p1.value}',
      'pe_set_fx_param:1:${FxParam.p2.value}',
      'pe_set_fx_param:1:${FxParam.on.value}',
    ]);
    expect(c[0].args[2], closeTo(0.9, 1e-9));
    expect(c[1].args[2], closeTo(0.8, 1e-9));
    expect(c[2].args[2], 1);
  });

  group('FX routing', () {
    test('default kit: drums except kick + synths except bass feed FX 1', () {
      for (var p = 0; p < PeConst.numParts; p++) {
        final routed = DefaultKit.fxRouted.contains(p);
        expect(DefaultKit.parts[p].mfxSend, routed, reason: 'part $p');
        expect(DefaultKit.parts[p].fxSelect, 0);
      }
      expect(DefaultKit.parts[DefaultKit.kick].mfxSend, isFalse);
      expect(DefaultKit.parts[DefaultKit.bass].mfxSend, isFalse);
      // INIT patterns use it.
      expect(GroovePattern.init().parts[DefaultKit.snare].mfxSend, isTrue);
    });

    test('old data keeps the pre-v3.1 kit (render equivalence)', () {
      // v2 kit: drums dry, synths except bass send.
      for (var p = 0; p < PeConst.numParts; p++) {
        expect(
          DefaultKit.v2Parts[p].mfxSend,
          p > DefaultKit.bass,
          reason: 'part $p',
        );
      }
      // Missing parts in stored JSON are filled from the v2 kit.
      final pat = GroovePattern.fromJson(<String, Object?>{
        'name': 'OLD',
        'parts': <Object?>[GroovePattern.init().parts[0].toJson()],
      });
      expect(pat.parts[DefaultKit.snare].mfxSend, isFalse);
      expect(pat.parts[DefaultKit.lead].mfxSend, isTrue);
      // Stored parts keep their own (missing key = engine default 0).
      final stored = GroovePattern.fromJson(<String, Object?>{
        'name': 'OLD',
        'parts': <Object?>[
          for (var i = 0; i < PeConst.numParts; i++)
            <String, Object?>{'name': 'P$i', 'p': <String, Object?>{}},
        ],
      });
      for (final p in stored.parts) {
        expect(p.mfxSend, isFalse);
      }
    });

    test('factory patterns: the pad is audible (playing parts feed it)', () {
      final project = FactoryPatterns.project();
      for (var i = 0; i < FactoryPatterns.count; i++) {
        final pat = project.patterns[i];
        final playingFed = <int>[
          for (var p = 0; p < PeConst.numParts; p++)
            if (pat.parts[p].mfxSend &&
                pat.parts[p].fxSelect == 0 &&
                pat.parts[p].steps.any((s) => s.on))
              p,
        ];
        expect(playingFed.length, greaterThanOrEqualTo(2),
            reason: '${pat.name}: parts with steps feeding FX 1');
      }
      final deep = project.patterns[0];
      expect(deep.name, 'DEEP HOUSE');
      for (final p in <int>[
        DefaultKit.clap,
        DefaultKit.closedHat,
        DefaultKit.openHat,
        DefaultKit.shaker,
        DefaultKit.rim,
        DefaultKit.chord,
      ]) {
        expect(deep.parts[p].mfxSend, isTrue, reason: 'deep house part $p');
      }
      expect(deep.parts[DefaultKit.kick].mfxSend, isFalse);
      expect(deep.parts[DefaultKit.bass].mfxSend, isFalse);
    });
  });

  group('no parts feed the targeted slot', () {
    late TestRig dry;
    setUp(() {
      dry = TestRig(
        project: Project().withPattern(
          0,
          GroovePattern(
            name: 'DRY',
            parts: <Part>[
              for (final p in DefaultKit.parts)
                p.withParam(PartParam.mfxSend, 0),
            ],
          ),
        ),
      );
    });
    tearDown(() => dry.dispose());

    test('sendAllPartsTo: model + engine, one undo step', () {
      final fx = dry.gb.fx;
      expect(fx.partsOn(0), isEmpty); // -> the pad shows the hint
      _take(dry);
      fx.sendAllPartsTo(0);
      expect(fx.partsOn(0), <int>[for (var p = 0; p < 16; p++) p]);
      for (var p = 0; p < PeConst.numParts; p++) {
        expect(dry.engine.active.partParams[p][PartParam.mfxSend.value], 1);
        expect(dry.engine.active.partParams[p][PartParam.fxSelect.value], 0);
      }
      final c = _take(dry);
      expect(c.length, 2 * PeConst.numParts);
      expect(c.every((e) => e.name == 'pe_set_part_param'), isTrue);
      expect(dry.session.canUndo, isTrue);
      dry.session.undo();
      expect(fx.partsOn(0), isEmpty);
      for (var p = 0; p < PeConst.numParts; p++) {
        expect(dry.engine.active.partParams[p][PartParam.mfxSend.value], 0);
      }
      dry.session.redo();
      expect(fx.partsOn(0).length, PeConst.numParts);
    });

    test('sendAllPartsTo another slot routes there', () {
      final fx = dry.gb.fx;
      fx.sendAllPartsTo(2);
      expect(fx.partsOn(2).length, PeConst.numParts);
      expect(fx.partsOn(0), isEmpty);
      expect(dry.engine.active.partParams[5][PartParam.fxSelect.value], 2);
    });
  });
}
