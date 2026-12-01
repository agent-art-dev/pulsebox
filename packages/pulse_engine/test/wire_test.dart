import 'dart:typed_data';

import 'package:pulse_engine/pulse_engine.dart';
import 'package:test/test.dart';

double f32(num v) => (Float32List(1)..[0] = v.toDouble())[0];

/// [c] as the wire would carry it (float args rounded to float32).
EngineCommand rounded(EngineCommand c) {
  final sig = wireSignatures[c.name]!.$2;
  return EngineCommand.raw(c.name, <num>[
    for (var i = 0; i < c.args.length; i++)
      sig[i] == 'f'
          ? f32(c.args[i])
          : (sig[i] == 'u' ? c.args[i].toInt().toUnsigned(32) : c.args[i].toInt()),
  ]);
}

/// A pattern-ish command sequence touching every blob section.
List<EngineCommand> patternCommands() => <EngineCommand>[
  EngineCommand.clearPattern(),
  EngineCommand.setGlobalParam(GlobalParam.bpm, 128.5),
  EngineCommand.setGlobalParam(GlobalParam.swing, 0.25),
  EngineCommand.setGlobalParam(GlobalParam.length, 32),
  for (var p = 0; p < 16; p++) ...<EngineCommand>[
    EngineCommand.setPartParam(p, PartParam.cutoff, 0.1 + p / 40),
    EngineCommand.setPartParam(p, PartParam.level, 0.8),
    EngineCommand.setPartParam(p, PartParam.mute, p == 3 ? 1 : 0),
  ],
  EngineCommand.setPartParam(16, PartParam.level, 0.6),
  EngineCommand.setStep(0, 0, on: true, velocity: 0.9),
  EngineCommand.setStep(5, 127, on: true, notes: <int>[60, 64, 67], gate: 3.5),
  EngineCommand.setStep(16, 4, on: true),
  EngineCommand.setStep(5, 1, on: true, notes: <int>[48]),
  EngineCommand.setStep(5, 1, on: false), // later off wins
  EngineCommand.setMotion(2, PartParam.cutoff, 0, 0.2),
  EngineCommand.setMotion(2, PartParam.cutoff, 31, 0.3),
  EngineCommand.setMotion(2, PartParam.cutoff, 32, 0.4),
  EngineCommand.setMotion(2, PartParam.cutoff, 127, 0.9),
  EngineCommand.setMotion(2, PartParam.cutoff, 31, null), // delete
  EngineCommand.setMotion(16, PartParam.level, 8, 0.7),
  EngineCommand.setFxParam(0, FxParam.type, 3),
  EngineCommand.setFxParam(1, FxParam.p1, 0.25),
  EngineCommand.setFxParam(2, FxParam.p2, 0.75),
  EngineCommand.setFxMotion(1, 10, on: true, p1: 0.5),
  EngineCommand.setMfxMotion(3, x: 0.1, y: 0.2),
  // dynamic FX slots (blob minor 1: FX n <= 8, section 8 FX_ROUTING)
  EngineCommand.setGlobalParam(GlobalParam.fxChain, 3), // alias: in1 = 0, in2 = 1
  EngineCommand.setGlobalParam(GlobalParam.fxSlotCount, 6),
  EngineCommand.setFxParam(5, FxParam.type, 4),
  EngineCommand.setFxParam(5, FxParam.input, 2),
  EngineCommand.setFxParam(2, FxParam.input, -1), // overrides the alias
  EngineCommand.setFxMotion(6, 3, p2: 0.4),
  EngineCommand.addTimedEvent(96, TimedEventType.partParam, part: 1, param: PartParam.pitch.value, value: 0.5),
  EngineCommand.addTimedEvent(0, TimedEventType.noteOn, part: 2, param: 60, value: 0.8),
];

void main() {
  group('blob minor 1 (dynamic FX slots)', () {
    test('section 8 written after explicit inputs, decodes to the same inputs', () {
      final enc = PatternBlobEncoder();
      for (final c in patternCommands()) {
        enc.send(c);
      }
      final blob = enc.build();
      final dec = decodePatternBlob(blob);
      final inputs = <int, int>{
        for (final c in dec)
          if (c.name == 'pe_set_fx_param' && c.intArg(1) == FxParam.input.value) c.intArg(0): c.intArg(2),
      };
      expect(inputs, hasLength(PeConst.fxSlotsMax));
      expect(inputs[1], 0);
      expect(inputs[2], -1);
      expect(inputs[5], 2);
      final noRouting = PatternBlobEncoder()
        ..send(EngineCommand.setGlobalParam(GlobalParam.fxChain, 1));
      expect(
        decodePatternBlob(noRouting.build()).where((c) => c.name == 'pe_set_fx_param'),
        isEmpty,
        reason: 'chain alias only: no section 8 (old engines load it)',
      );
    });
  });

  group('W1 command batch', () {
    test('round-trip vs reference decoder (incl. NaN, uint32)', () {
      final cmds = <EngineCommand>[
        EngineCommand.setEditTarget(EditTarget.pending),
        EngineCommand.setPartParam(3, PartParam.cutoff, 0.3),
        EngineCommand.setMotion(4, PartParam.cutoff, 7, null),
        EngineCommand.setStep(1, 2, on: true, notes: <int>[60, 64], velocity: 0.7, gate: 1.5),
        EngineCommand.setStepJump(<int>[0, 31, 127]),
        EngineCommand.ribbon(2, touching: true, position: 0.3, slider: 0.6),
        EngineCommand.noteOn(1, 60, 0.9),
        EngineCommand.play(),
      ];
      final enc = CommandBatchEncoder(coalesce: false);
      var bytes = 0;
      for (final c in cmds) {
        bytes += enc.add(c);
      }
      expect(enc.length, bytes);
      expect(enc.recordCount, cmds.length);
      final back = decodeCommandBatch(enc.bytes);
      expect(back, hasLength(cmds.length));
      for (var i = 0; i < cmds.length; i++) {
        expect(back[i], rounded(cmds[i]), reason: cmds[i].toString());
      }
      expect(back[2].doubleArg(3).isNaN, isTrue);
      expect(back[4].stepJumpSteps, <int>{0, 31, 127});
      // Record framing: op u16 | argc u16 | words.
      final bd = ByteData.sublistView(enc.bytes);
      expect(bd.getUint16(0, Endian.little), 1);
      expect(bd.getUint16(2, Endian.little), 1);
    });

    test('coalescing: last value wins, barriers and notes respected', () {
      final enc = CommandBatchEncoder();
      enc
        ..add(EngineCommand.setPartParam(0, PartParam.cutoff, 0.1))
        ..add(EngineCommand.noteOn(0, 60, 1))
        ..add(EngineCommand.setPartParam(0, PartParam.cutoff, 0.5))
        ..add(EngineCommand.setPartParam(1, PartParam.cutoff, 0.2))
        ..add(EngineCommand.noteOn(0, 60, 1))
        ..add(EngineCommand.setGlobalParam(GlobalParam.bpm, 100))
        ..add(EngineCommand.setGlobalParam(GlobalParam.bpm, 101))
        ..add(EngineCommand.setEditTarget(EditTarget.pending)) // barrier
        ..add(EngineCommand.setPartParam(0, PartParam.cutoff, 0.9))
        ..add(EngineCommand.setStep(0, 1, on: true))
        ..add(EngineCommand.setStep(0, 1, on: false));
      final back = decodeCommandBatch(enc.bytes);
      expect(back.map((c) => c.name).toList(), <String>[
        'pe_set_part_param',
        'pe_note_on',
        'pe_set_part_param',
        'pe_note_on',
        'pe_set_global_param',
        'pe_set_edit_target',
        'pe_set_part_param',
        'pe_set_step',
      ]);
      expect(back[0].doubleArg(2), f32(0.5));
      expect(back[4].doubleArg(1), 101);
      expect(back[6].doubleArg(2), f32(0.9)); // after the barrier: separate
      expect(back[7].intArg(2), 0); // last step value wins
      expect(enc.coalescedCount, 3);
      enc.clear();
      expect(enc.isEmpty, isTrue);
    });

    test('extended blob record and watch record', () {
      final blobEnc = PatternBlobEncoder();
      for (final c in patternCommands()) {
        blobEnc.send(c);
      }
      final blob = blobEnc.build();
      final enc = CommandBatchEncoder()
        ..add(EngineCommand.loadPatternBlob(blob, EditTarget.pending))
        ..add(EngineCommand.commitPending(CommitMode.atLoopEnd))
        ..add(EngineCommand.setWatch(<(int, PartParam)>[(1, PartParam.cutoff), (16, PartParam.level)]));
      final back = decodeCommandBatch(enc.bytes);
      expect(back[0].name, 'pe_load_pattern_blob');
      expect(back[0].intArg(0), EditTarget.pending.value);
      expect(back[0].data, blob);
      expect(back[1], EngineCommand.commitPending(CommitMode.atLoopEnd));
      expect(back[2].watchPairs, <(int, int)>[(1, PartParam.cutoff.value), (16, PartParam.level.value)]);
      expect(enc.length % 4, 0);
    });
  });

  group('W2 pattern blob', () {
    test('header and determinism', () {
      Uint8List build(Iterable<EngineCommand> cmds) {
        final e = PatternBlobEncoder();
        for (final c in cmds) {
          e.send(c);
        }
        return e.build();
      }

      final a = build(patternCommands());
      final b = build(patternCommands());
      expect(a, b);
      final bd = ByteData.sublistView(a);
      expect(bd.getUint32(0, Endian.little), WireConst.blobMagic);
      expect(bd.getUint16(4, Endian.little), 1);
      expect(bd.getUint32(8, Endian.little), a.length);
      expect(a.length % 4, 0);
      // Independent commands in another order → identical blob.
      final cmds = patternCommands();
      final head = cmds.first; // clear pattern
      final rest = cmds.sublist(1).where((c) => c.name == 'pe_set_part_param').toList().reversed;
      final others = cmds.sublist(1).where((c) => c.name != 'pe_set_part_param');
      expect(build(<EngineCommand>[head, ...rest, ...others]), a);
    });

    test('loading a blob == applying the commands (FakeAudioEngine)', () {
      final direct = FakeAudioEngine(simulateClock: false);
      final viaBlob = FakeAudioEngine(simulateClock: false, patternBlobs: true);
      final enc = PatternBlobEncoder();
      for (final c in patternCommands()) {
        direct.send(rounded(c));
        enc.send(c);
      }
      enc.send(EngineCommand.setFxParam(1, FxParam.on, 0)); // performance
      expect(enc.passthrough, hasLength(1));
      viaBlob.send(EngineCommand.loadPatternBlob(enc.build(), EditTarget.pending));
      viaBlob.send(EngineCommand.commitPending(CommitMode.now));
      expect(viaBlob.blobs, hasLength(1));
      final x = direct.active;
      final y = viaBlob.active;
      for (var p = 0; p < PeConst.numPartSlots; p++) {
        expect(y.partParams[p], x.partParams[p], reason: 'part $p');
        for (var s = 0; s < PeConst.maxSteps; s++) {
          expect(y.steps[p][s]?.notes, x.steps[p][s]?.notes, reason: 'step $p/$s');
          expect(y.steps[p][s]?.velocity, x.steps[p][s]?.velocity);
          expect(y.steps[p][s]?.gate, x.steps[p][s]?.gate);
        }
        for (var q = 0; q < PartParam.count; q++) {
          expect(y.motion[p][q], x.motion[p][q], reason: 'motion $p/$q');
        }
      }
      for (final g in GlobalParam.values) {
        if (g.isPatternScoped) {
          expect(y.global(g), x.global(g), reason: g.name);
        }
      }
      for (var s = 0; s < PeConst.fxSlotsMax; s++) {
        expect(y.fx[s], x.fx[s]);
        expect(y.fxMotion[s], x.fxMotion[s]);
      }
      expect(
        y.timedEvents.map((e) => '${e.tick} ${e.type} ${e.part} ${e.param} ${e.value}').toList(),
        x.timedEvents.map((e) => '${e.tick} ${e.type} ${e.part} ${e.param} ${e.value}').toList(),
      );
      expect(x.steps[5][1], isNull);
      expect(x.motion[2][PartParam.cutoff.value][31], isNull);
    });

    test('invalid blob is rejected without changes', () {
      final e = FakeAudioEngine(simulateClock: false, patternBlobs: true);
      e.setGlobalParam(GlobalParam.bpm, 99);
      expect(
        () => e.send(EngineCommand.loadPatternBlob(Uint8List(16), EditTarget.active)),
        throwsA(isA<PulseEngineException>()),
      );
      expect(e.blobsRejected, 1);
      expect(e.active.global(GlobalParam.bpm), 99);
    });
  });

  group('W3 readout + events', () {
    test('readout block parsing through typed views', () {
      final ro = ReadoutBlock.allocate();
      final i = ro.i32;
      final f = ro.f32;
      i[0] = 1;
      i[1] = 66;
      i[2] = 1;
      i[3] = 1;
      i[4] = 37;
      i[5] = 1234;
      i[6] = 5;
      i[7] = 1;
      i[8] = -1; // low word 0xFFFFFFFF
      i[9] = 1;
      i[15] = 2;
      f[20] = 128;
      f[21] = 0.5;
      f[41 + 3] = 0.25;
      f[29 + 1 * 4 + 2] = 0.75;
      f[64] = 0.125;
      f[65] = double.nan;
      i[63] = 3;
      expect(ro.isValid, isTrue);
      expect(ro.transport, 1);
      expect(ro.playing, isTrue);
      expect(ro.step, 37);
      expect(ro.tick, 1234);
      expect(ro.loopCount, 5);
      expect(ro.pending, isTrue);
      expect(ro.framesRendered, 0xFFFFFFFF + 4294967296);
      expect(ro.bpm, 128);
      expect(ro.partLevel(3), 0.25);
      expect(ro.liveFx(1, FxParam.p2.value), 0.75);
      expect(ro.watchCount, 2);
      expect(ro.watch(0), 0.125);
      expect(ro.watch(1).isNaN, isTrue);
      expect(ro.sabMode, isTrue);
    });

    test('raw output events', () {
      final b = ByteData(48);
      b
        ..setUint32(0, 1000, Endian.little)
        ..setInt32(4, 0, Endian.little)
        ..setInt32(8, 96, Endian.little)
        ..setUint8(12, OutEventType.noteOn.value)
        ..setUint8(13, 2)
        ..setUint8(14, 60)
        ..setUint8(15, 100)
        ..setInt16(16, 4, Endian.little)
        ..setInt16(18, 0, Endian.little)
        ..setUint32(24, 2000, Endian.little)
        ..setInt32(32, -1, Endian.little)
        ..setUint8(36, OutEventType.arpNoteOn.value)
        ..setInt16(40, -1, Endian.little);
      final ev = decodeOutEvents(b, 2);
      expect(ev[0].frame, 1000);
      expect(ev[0].tick, 96);
      expect(ev[0].isNoteOn, isTrue);
      expect(ev[0].part, 2);
      expect(ev[0].note, 60);
      expect(ev[0].velocity, 100);
      expect(ev[0].step, 4);
      expect(ev[1].step, -1);
      expect(ev[1].isArp, isTrue);
    });
  });
}
