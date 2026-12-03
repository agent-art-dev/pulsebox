import 'package:pulse_engine/pulse_engine.dart';
import 'package:test/test.dart';

void main() {
  group('constants mirror pulse_engine.h v3', () {
    test('defines', () {
      expect(PeConst.abiVersion, 3);
      expect(PeConst.numParts, 16);
      expect(PeConst.accentPartDrum, 16);
      expect(PeConst.accentPartSynth, 17);
      expect(PeConst.numPartSlots, 18);
      expect(PeConst.maxSteps, 128);
      expect(PeConst.maxBars, 8);
      expect(PeConst.stepsPerBar, 16);
      expect(PeConst.notesPerStep, 4);
      expect(PeConst.maxPoly, 4);
      expect(PeConst.maxSamples, 128);
      expect(PeConst.fxSlots, 3);
      expect(PeConst.ppqn, 96);
      expect(PeConst.maxTimedEvents, 4096);
      expect(PeConst.romSlotBase, 1024);
      expect(PeConst.maxGateSteps, 128);
      expect(PeConst.oscCatDrumRom, 11);
    });

    test('pe_result', () {
      expect(PeResult.values.map((r) => r.value), [0, -1, -2, -3, -4, -5]);
      expect(PeResult.fromValue(-5), PeResult.noMemory);
      expect(PeResult.fromValue(-99), isNull);
    });

    test('tables and categories', () {
      expect(PeTable.values.map((t) => t.value), [0, 1, 2, 3, 4, 5, 6, 7]);
      expect(PeTable.values.length, PeTable.count);
      expect(OscCategory.values.map((c) => c.value), List.generate(11, (i) => i));
      expect(OscCategory.cymbal.isDrum, isTrue);
      expect(OscCategory.synth.isDrum, isFalse);
      expect(OscCategory.fromValue(11), OscCategory.perc);
      expect(OscCategory.isDrumValue(11), isTrue);
      expect(FilterCategory.bandPass.value, 3);
      expect(RomCategory.scratch.value, 11);
      expect(RomCategory.tonal.value, 16);
      expect(RomCategory.chord.value, 17);
      expect(EditUnit.values.map((u) => u.value), List.generate(7, (i) => i));
    });

    test('part params: ids 0..40, motion flags as in the header', () {
      expect(PartParam.values.map((p) => p.value), List.generate(41, (i) => i));
      expect(PartParam.values.length, PartParam.count);
      expect(PartParam.motionParams.map((p) => p.name).toSet(), {
        'level', 'pan', 'pitch', 'oscEdit', 'filterType', 'cutoff',
        'resonance', 'egInt', 'modType', 'modDepth', 'modSpeed', 'attack',
        'decay', 'ampEg', 'mfxSend', 'ifxOn', 'ifxEdit', 'oscEdit2', 'drive',
        'modDest', 'modSync', 'roll', 'fxSelect',
      });
      expect(
        PartParam.values.where((p) => p.triggerHold).map((p) => p.name).toSet(),
        {
          'filterType', 'modType', 'ampEg', 'mfxSend', 'ifxOn', 'modDest',
          'modSync', 'roll', 'fxSelect',
        },
      );
      expect(PartParam.oscType.table, PeTable.osc);
      expect(PartParam.filterType.table, PeTable.filter);
      expect(PartParam.modType.table, PeTable.mod);
      expect(PartParam.ifxType.table, PeTable.ifx);
      expect(PartParam.sampleSlot.value, 23);
      expect(PartParam.sampleGain.max, 12);
      expect(PartParam.pitch.clamp(99), 24);
      expect(PartParam.voiceAssign.clamp(2.4), 2);
      expect(PartParam.modDepth.min, -1);
      expect(PartParam.modDest.defaultValue, -1);
      expect(PartParam.swingSw.defaultValue, 1);
      expect(PartParam.baseNote.value, 39);
      expect(PartParam.partKind.value, 38);
    });

    test('global params: ids 0..30, scopes', () {
      expect(GlobalParam.values.map((g) => g.value), List.generate(31, (i) => i));
      expect(GlobalParam.values.length, GlobalParam.count);
      expect(
        GlobalParam.values.where((g) => g.isPatternScoped).map((g) => g.value),
        [0, 1, 2, 3, 4, 5, 6, 7, 20, 21, 22, 23, 24, 29],
      );
      expect(GlobalParam.grooveType.table, PeTable.groove);
      expect(GlobalParam.mfxType.table, PeTable.mfx);
      expect(GlobalParam.arpType.table, PeTable.arp);
      expect(GlobalParam.swing.min, -0.75);
      expect(GlobalParam.length.max, 128);
      expect(GlobalParam.metronome.max, 2);
      expect(GlobalParam.arpScaleMask.defaultValue, 4095);
      expect(GlobalParam.tubeGain.defaultValue, 0.3);
    });

    test('v3 enums', () {
      expect(FxParam.values.map((f) => f.value), [0, 1, 2, 3, 4]);
      expect(FxParam.input.isPatternData, isTrue);
      expect(PeConst.fxSlotsMax, 8);
      expect(GlobalParam.fxSlotCount.value, 29);
      expect(GlobalParam.fxSlotCount.isPatternScoped, isTrue);
      expect(GlobalParam.fxSlotCount.defaultValue, PeConst.fxSlots);
      expect(GlobalParam.count, 31);
      expect(PartParam.fxSelect.max, 7);
      expect(FxChain.abc.inputs, (0, 1));
      expect(FxChain.a2b.inputs, (0, -1));
      expect(FxChain.b2c.inputs, (-1, 1));
      expect(FxChain.fromInputs(<int>[-1, 0, 1]), FxChain.abc);
      expect(FxChain.fromInputs(<int>[-1, -1, -1, 2]), isNull);
      expect(FxParam.on.isPatternData, isFalse);
      expect(TimedEventType.values.map((t) => t.value), List.generate(9, (i) => i));
      expect(TimedEventType.count, 9);
      expect(OutEventType.values.map((t) => t.value), List.generate(6, (i) => i));
      expect(BpmScanState.fromValue(3), BpmScanState.failed);
      expect(TransportState.fromValue(2), TransportState.paused);
      expect(FxChain.abc.value, 3);
      expect(ModDest.fromValue(-1), ModDest.tableDefault);
      expect(ModDest.cutoff.value, 5);
      expect(PartKind.synth.value, 2);
      expect(AccentGroup.synth.accentPart, 17);
      expect(Beat.sixteenth.ticksPerStep, 24);
      expect(Beat.thirtySecond.ticksPerStep, 12);
      expect(Beat.eighthTriplet.ticksPerStep, closeTo(32, 1e-9));
      expect(Beat.sixteenthTriplet.ticksPerStep, closeTo(16, 1e-9));
      expect(Beat.sixteenthTriplet.defaultLastStep, 12);
    });

    test('small enums', () {
      expect(Beat.values.map((b) => b.value), [0, 1, 2, 3]);
      expect(Beat.sixteenth.stepSeconds(120), closeTo(0.125, 1e-9));
      expect(Beat.sixteenthTriplet.stepSeconds(120), closeTo(0.5 / 6, 1e-9));
      expect(VoiceAssign.poly2.value, 3);
      expect(MotionSeqMode.triggerHold.value, 2);
      expect(EditTarget.pending.value, 1);
      expect(CommitMode.atLoopEnd.value, 1);
      expect(CaptureSource.resample.value, 1);
      expect(CaptureState.fromValue(2), CaptureState.done);
    });
  });

  group('EngineCommand encoding', () {
    test('set step pads notes and validates', () {
      final c = EngineCommand.setStep(3, 17, on: true, notes: [60, 64, 67]);
      expect(c.name, 'pe_set_step');
      expect(c.args, [3, 17, 1, 60, 64, 67, -1, 0.8, 0.5]);
      expect(
        EngineCommand.setStep(0, 0, on: false).args,
        [0, 0, 0, -1, -1, -1, -1, 0.0, 0.0],
      );
      expect(
        () => EngineCommand.setStep(18, 0, on: true),
        throwsA(isA<PulseEngineException>()),
      );
      expect(EngineCommand.setStep(16, 3, on: true).args[0], 16);
      expect(EngineCommand.setStep(0, 127, on: true).args[1], 127);
      expect(
        () => EngineCommand.setStep(0, 128, on: true),
        throwsA(isA<PulseEngineException>()),
      );
      expect(
        () => EngineCommand.setPartParam(16, PartParam.cutoff, 0.5),
        throwsA(isA<PulseEngineException>()),
      );
      expect(
        EngineCommand.setMotion(17, PartParam.level, 4, 0.5).args,
        [17, PartParam.level.value, 4, 0.5],
      );
      expect(
        () => EngineCommand.setStep(0, 0, on: true, notes: [1, 2, 3, 4, 5]),
        throwsA(isA<PulseEngineException>()),
      );
    });

    test('motion: null -> NaN, only motion params', () {
      final c = EngineCommand.setMotion(1, PartParam.cutoff, 5, null);
      expect(c.args[3], isNaN);
      expect(c, EngineCommand.setMotion(1, PartParam.cutoff, 5, null));
      expect(
        () => EngineCommand.setMotion(1, PartParam.oscType, 5, 1),
        throwsA(isA<PulseEngineException>()),
      );
      final m = EngineCommand.setMfxMotion(2, on: true, x: 0.5);
      expect(m.args[0], 2);
      expect(m.args[1], 1);
      expect(m.args[2], 0.5);
      expect(m.args[3], isNaN);
    });

    test('step jump: 4 unsigned 32-bit masks over 128 steps', () {
      final c = EngineCommand.setStepJump([0, 31, 32, 63, 64, 127]);
      expect(c.name, 'pe_set_step_jump128');
      expect(c.args[0], 1 | (1 << 31));
      expect(c.args[1], 1 | (1 << 31));
      expect(c.args[2], 1);
      expect(c.args[3], 1 << 31);
      expect(c.stepJumpSteps, {0, 31, 32, 63, 64, 127});
      expect(EngineCommand.setStepJump(const []).args, [0, 0, 0, 0]);
    });

    test('v3 commands encode like the C ABI', () {
      expect(
        EngineCommand.setFxParam(2, FxParam.p1, 0.25).args,
        [2, 1, 0.25],
      );
      expect(EngineCommand.setFxParam(1, FxParam.type, 3).isPatternData, isTrue);
      expect(EngineCommand.setFxParam(1, FxParam.on, 1).isPatternData, isFalse);
      final m = EngineCommand.setFxMotion(1, 5, p1: 0.5);
      expect(m.args.take(3), [1, 5, -1]);
      expect(m.args[4], isNaN);
      expect(m.isPatternData, isTrue);
      expect(
        () => EngineCommand.setFxParam(8, FxParam.p1, 0),
        throwsA(isA<PulseEngineException>()),
      );
      expect(EngineCommand.setFxParam(7, FxParam.p1, 0).args, [7, 1, 0]);
      expect(EngineCommand.setFxParam(3, FxParam.input, 2).isPatternData, isTrue);
      for (final bad in <(int, double)>[(0, 0), (3, 3), (3, -2)]) {
        expect(
          () => EngineCommand.setFxParam(bad.$1, FxParam.input, bad.$2),
          throwsA(isA<PulseEngineException>()),
        );
      }
      expect(
        EngineCommand.setWatchPairs(<(int, int)>[(PeConst.fxWatchBase + 5, 1)]).watchPairs,
        <(int, int)>[(37, 1)],
      );
      final t = EngineCommand.addTimedEvent(
        96,
        TimedEventType.globalParam,
        param: GlobalParam.transpose.value,
        value: 3,
      );
      expect(t.args, [96, 3, 0, 25, 3.0, 0.0]);
      expect(t.isPatternData, isTrue);
      expect(
        EngineCommand.ribbon(4, touching: true, position: 0.2, slider: 0.7).args,
        [4, 1, 0.2, 0.7, 1],
      );
      expect(EngineCommand.rollHold(2, true).args, [2, 1]);
      expect(EngineCommand.pitchBend(3, -2).args, [3, -2.0]);
      expect(EngineCommand.pause().isPatternData, isFalse);
      expect(EngineCommand.clearTimedEvents().isPatternData, isTrue);
      expect(EngineCommand.bpmScanStart(6).args, [6.0]);
    });

    test('non-finite values are rejected', () {
      expect(
        () => EngineCommand.setPartParam(0, PartParam.level, double.nan),
        throwsA(isA<PulseEngineException>()),
      );
      expect(
        () => EngineCommand.setGlobalParam(GlobalParam.bpm, double.infinity),
        throwsA(isA<PulseEngineException>()),
      );
    });

    test('CommandRecorder collects typed calls', () {
      final r = CommandRecorder()
        ..setEditTarget(EditTarget.pending)
        ..clearPattern()
        ..setGlobalParam(GlobalParam.bpm, 128)
        ..commitPending(CommitMode.atLoopEnd);
      expect(r.commands.map((c) => c.name), [
        'pe_set_edit_target',
        'pe_clear_pattern',
        'pe_set_global_param',
        'pe_commit_pending',
      ]);
      expect(r.commands[1].isPatternData, isTrue);
      expect(r.commands[3].isPatternData, isFalse);
    });
  });

  group('EngineTables', () {
    final t = EngineTables.fromNames(
      {
        PeTable.osc: ['Kick 909', 'Snare Tight', 'Closed Hat', 'Saw', 'Super Saw'],
        PeTable.filter: ['Off', 'LPF 12dB', 'LPF 24dB', 'HPF 12dB', 'BPF'],
      },
      categories: {
        PeTable.osc: [0, 1, 2, 7, 7],
        PeTable.filter: [0, 1, 1, 2, 3],
      },
    );

    test('fuzzy resolution', () {
      expect(t.resolve(PeTable.osc, 'kick'), 0);
      expect(t.resolve(PeTable.osc, 'SAW'), 3);
      expect(t.resolve(PeTable.osc, 'supersaw'), 4);
      expect(t.resolve(PeTable.osc, 'hat closed'), 2); // all words
      expect(t.resolve(PeTable.osc, 'nope|snare'), 1); // alternatives
      expect(t.resolve(PeTable.filter, 'lpf 24'), 2);
      expect(t.resolve(PeTable.filter, 'lp 24'), 2);
      expect(t.tryResolve(PeTable.osc, 'cowbell'), isNull);
    });

    test('category fallback', () {
      expect(t.resolve(PeTable.osc, 'cowbell', category: 7), 3);
      expect(t.resolve(PeTable.filter, 'moog', category: 2), 3);
      expect(t.resolve(PeTable.osc, 'cowbell', fallback: 99), 4);
    });

    test('introspection: waves, edit names, fx params, chords', () {
      final f = EngineTables.fallback;
      final dual = f.resolve(PeTable.osc, 'dual osc');
      expect(f.oscWaveCount(dual), 5);
      expect(f.oscEdit(dual, 2).unit, EditUnit.semitones24);
      expect(f.tryResolveWave(dual, 'sin noise'), 4);
      final rom = f.osc.firstWhere((e) => e.isDrumRom);
      expect(rom.isDrumOsc, isTrue);
      expect(f.oscWaves(rom.index), isNotEmpty);
      expect(f.chordNames, hasLength(16));
      expect(f.rom.first.romCategory, RomCategory.kick);
      expect(f.oscWaves(0), isEmpty);
      expect(f.fxParam(999, 1).isUsed, isFalse);
    });

    test('fallback tables are usable', () {
      final f = EngineTables.fallback;
      expect(f.isUsable, isTrue);
      expect(f.oscCategoryOf(f.resolve(PeTable.osc, 'kick')), OscCategory.kick);
      expect(
        f.filterCategoryOf(f.resolve(PeTable.filter, 'lpf 24')),
        FilterCategory.lowPass,
      );
    });
  });
}
