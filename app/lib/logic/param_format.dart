import 'dart:math' as math;

import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';

/// Human-readable names and values of engine parameters (units per
/// `pulse_engine.h`). Exponential mappings are display approximations of the
/// engine curves (same end points).
abstract final class ParamFormat {
  static String percent(double v) => '${(v * 100).round()}%';

  static String bipolarPercent(double v) {
    final p = (v * 100).round();
    return p > 0 ? '+$p%' : '$p%';
  }

  static String pan(double v) {
    final p = (v * 100).round();
    if (p == 0) return 'C';
    return p < 0 ? 'L${-p}' : 'R$p';
  }

  static String semitones(double v) {
    final s = v.round();
    return s > 0 ? '+$s st' : '$s st';
  }

  static String hz(double hz) {
    if (hz >= 1000) {
      return '${(hz / 1000).toStringAsFixed(hz >= 10000 ? 1 : 2)} kHz';
    }
    if (hz >= 100) return '${hz.round()} Hz';
    return '${hz.toStringAsFixed(1)} Hz';
  }

  static String seconds(double s) {
    if (s < 1) return '${(s * 1000).round()} ms';
    return '${s.toStringAsFixed(2)} s';
  }

  /// 0..1 -> 20 Hz..20 kHz.
  static double cutoffHz(double v) => 20 * math.pow(1000, v).toDouble();

  /// 0..1 -> 0..2 s (exp); 0 is exactly 0.
  static double attackSeconds(double v) =>
      v <= 0 ? 0 : 0.001 * math.pow(2000, v).toDouble();

  /// 0..1 -> 5 ms..4 s (exp).
  static double decaySeconds(double v) => 0.005 * math.pow(800, v).toDouble();

  /// 0..1 -> 0.05..20 Hz (exp), free-running mod types.
  static double modSpeedHz(double v) => 0.05 * math.pow(400, v).toDouble();

  /// MOD SPEED as the engine plays it for MOD type [typeName] and MOD SYNC
  /// [sync] (-1 table default, 0 free, 1 tempo): free rates in Hz (v3
  /// generic types and explicit sync use the classic 0.05..100 Hz curve),
  /// synced rates as note / bar lengths.
  static String modSpeed(double v, {required String typeName, required int sync}) {
    final n = typeName.toLowerCase();
    const generic = <String>{'saw', 'square', 'triangle', 's&h', 'envelope'};
    final classic = generic.contains(n) || sync >= 0;
    final synced = sync < 0 ? n.startsWith('sync') : sync == 1;
    final x = v.clamp(0.0, 1.0);
    if (synced) {
      final beats = classic
          ? 32.0 / (1 << (x * 9).round())
          : 4.0 / (1 << (x * 7).round()) * 4.0;
      if (beats >= 4) {
        final bars = beats / 4;
        return '${bars == bars.roundToDouble() ? bars.round() : bars} bar${bars == 1 ? '' : 's'}';
      }
      return '1/${(4 / beats).round()}';
    }
    final h = 0.05 * math.pow(classic ? 2000 : 400, x).toDouble();
    return hz(h);
  }

  /// Drums: 0..1 scales the natural decay 0.25x..4x (0.5 = natural).
  static double drumDecayFactor(double v) => 0.25 * math.pow(16, v).toDouble();

  /// Short upper-case name for displays/knob captions.
  static String partParamName(PartParam p, {bool isDrum = false}) => switch (p) {
    PartParam.oscType => 'OSC',
    PartParam.level => 'LEVEL',
    PartParam.pan => 'PAN',
    PartParam.pitch => 'PITCH',
    PartParam.glide => 'GLIDE',
    PartParam.oscEdit => isDrum ? 'TONE' : 'OSC EDIT',
    PartParam.filterType => 'FILTER',
    PartParam.cutoff => 'CUTOFF',
    PartParam.resonance => 'RESO',
    PartParam.egInt => 'EG INT',
    PartParam.modType => 'MOD',
    PartParam.modDepth => 'MOD DEPTH',
    PartParam.modSpeed => 'MOD SPEED',
    PartParam.attack => 'ATTACK',
    PartParam.decay => isDrum ? 'DECAY' : 'DECAY/REL',
    PartParam.ampEg => 'AMP EG',
    PartParam.mfxSend => 'MFX SEND',
    PartParam.ifxOn => 'IFX ON',
    PartParam.ifxType => 'IFX',
    PartParam.ifxEdit => 'IFX EDIT',
    PartParam.mute => 'MUTE',
    PartParam.voiceAssign => 'VOICE',
    PartParam.motionSeq => 'MOTION',
    PartParam.sampleSlot => 'SAMPLE',
    PartParam.sampleGain => 'SMP GAIN',
    PartParam.oscWave => 'WAVE',
    PartParam.oscEdit2 => 'EDIT 2',
    PartParam.drive => 'DRIVE',
    PartParam.modDest => 'MOD DEST',
    PartParam.modSync => 'MOD SYNC',
    PartParam.fineTune => 'FINE TUNE',
    PartParam.roll => 'ROLL',
    PartParam.swingSw => 'SWING',
    PartParam.accentGroup => 'ACCENT',
    PartParam.fxSelect => 'FX SELECT',
    PartParam.chokeGroup => 'CHOKE',
    PartParam.outBus => 'OUT BUS',
    PartParam.glideMode => 'GLIDE MODE',
    PartParam.partKind => 'KIND',
    PartParam.baseNote => 'BASE NOTE',
    PartParam.partLength => 'PART LENGTH',
  };

  /// Value of an OSC EDIT / FX parameter (0..1) in its [unit]; [chords]
  /// names chord indices (`EngineTables.chordNames`).
  static String editUnit(
    EditUnit unit,
    double v, {
    List<String> chords = const <String>[],
  }) {
    final c = v.clamp(0.0, 1.0).toDouble();
    return switch (unit) {
      EditUnit.norm => percent(c),
      EditUnit.bipolar => () {
        final n = ((c - 0.5) * 126).round();
        return n > 0 ? '+$n' : '$n';
      }(),
      EditUnit.semitones24 => semitones(c * 48 - 24),
      EditUnit.harmonic => '×${(0.25 * math.pow(128, c)).toStringAsFixed(2)}',
      EditUnit.chord => () {
        final i = (c * 15).round();
        return i < chords.length ? chords[i] : '#${i + 1}';
      }(),
      EditUnit.voicing => () {
        final n = (c * 6 - 3).round();
        return n > 0 ? '+$n' : '$n';
      }(),
      EditUnit.octaves4 => '+${(c * 4).toStringAsFixed(1)} oct',
    };
  }

  /// Formatted value of [p]. Table params need [tables] for names.
  static String partParam(
    PartParam p,
    double v, {
    bool isDrum = false,
    EngineTables? tables,
  }) {
    String table(PeTable t) =>
        tables?.nameOf(t, v.round()) ?? '#${v.round() + 1}';
    return switch (p) {
      PartParam.oscType => table(PeTable.osc),
      PartParam.filterType => table(PeTable.filter),
      PartParam.modType => table(PeTable.mod),
      PartParam.ifxType => table(PeTable.ifx),
      PartParam.level ||
      PartParam.oscEdit ||
      PartParam.resonance ||
      PartParam.modDepth ||
      PartParam.ifxEdit => percent(v),
      PartParam.pan => pan(v),
      PartParam.pitch => semitones(v),
      PartParam.glide => '${(v * 500).round()} ms',
      PartParam.cutoff => hz(cutoffHz(v)),
      PartParam.egInt => bipolarPercent(v),
      PartParam.modSpeed => hz(modSpeedHz(v)),
      PartParam.attack => seconds(attackSeconds(v)),
      PartParam.decay =>
        isDrum
            ? '${drumDecayFactor(v).toStringAsFixed(2)}x'
            : seconds(decaySeconds(v)),
      PartParam.ampEg => v >= 0.5 ? 'ON' : 'GATE',
      PartParam.mfxSend || PartParam.ifxOn || PartParam.mute =>
        v >= 0.5 ? 'ON' : 'OFF',
      PartParam.voiceAssign => VoiceAssign.fromValue(v.round()).label,
      PartParam.motionSeq => MotionSeqMode.fromValue(v.round()).label,
      PartParam.sampleSlot =>
        v < 0 ? '—' : (v.round() + 1).toString().padLeft(3, '0'),
      PartParam.sampleGain => '+${v.toStringAsFixed(1)} dB',
      PartParam.oscWave => '#${v.round() + 1}',
      PartParam.oscEdit2 || PartParam.drive => percent(v),
      PartParam.modDest => ModDest.fromValue(v.round()).label,
      PartParam.modSync => switch (v.round()) {
        -1 => 'Default',
        0 => 'Free',
        _ => 'Sync',
      },
      PartParam.fineTune => '${v > 0 ? '+' : ''}${v.round()} ct',
      PartParam.roll || PartParam.swingSw => v >= 0.5 ? 'ON' : 'OFF',
      PartParam.accentGroup => AccentGroup.fromValue(v.round()).label,
      PartParam.fxSelect => 'FX ${v.round() + 1}',
      PartParam.chokeGroup => v < 0.5 ? 'OFF' : '${v.round()}',
      PartParam.outBus => OutBus.fromValue(v.round()).label,
      PartParam.glideMode => v >= 0.5 ? 'Tempo' : 'Time',
      PartParam.partKind => PartKind.fromValue(v.round()).label,
      PartParam.baseNote => noteName(v.round()),
      PartParam.partLength => v.round() <= 0 ? 'PATTERN' : '${v.round()} steps',
    };
  }

  static String globalParamName(GlobalParam g) => switch (g) {
    GlobalParam.bpm => 'TEMPO',
    GlobalParam.swing => 'SWING',
    GlobalParam.length => 'LENGTH',
    GlobalParam.beat => 'BEAT',
    GlobalParam.patternLevel => 'PTN LEVEL',
    GlobalParam.grooveType => 'GROOVE',
    GlobalParam.grooveDepth => 'GROOVE DEPTH',
    GlobalParam.mfxType => 'MASTER FX',
    GlobalParam.mfxOn => 'MFX ON',
    GlobalParam.mfxX => 'MFX X',
    GlobalParam.mfxY => 'MFX Y',
    GlobalParam.masterLevel => 'MASTER',
    GlobalParam.metronome => 'METRONOME',
    GlobalParam.metronomeLevel => 'METRO LEVEL',
    GlobalParam.audioInThru => 'INPUT THRU',
    GlobalParam.inputGain => 'INPUT GAIN',
    GlobalParam.arpOn => 'ARP',
    GlobalParam.arpType => 'ARP TYPE',
    GlobalParam.arpRate => 'ARP RATE',
    GlobalParam.arpGate => 'ARP GATE',
    GlobalParam.lastStep => 'LAST STEP',
    GlobalParam.rollType => 'ROLL TYPE',
    GlobalParam.fxChain => 'FX CHAIN',
    GlobalParam.arpScaleMask => 'ARP SCALE',
    GlobalParam.arpSpan => 'ARP SPAN',
    GlobalParam.transpose => 'TRANSPOSE',
    GlobalParam.masterTune => 'MASTER TUNE',
    GlobalParam.tubeOn => 'TUBE',
    GlobalParam.tubeGain => 'TUBE DRIVE',
    GlobalParam.fxSlotCount => 'FX SLOTS',
    GlobalParam.fill => 'FILL',
  };

  static String globalParam(GlobalParam g, double v, {EngineTables? tables}) {
    String table(PeTable t) =>
        tables?.nameOf(t, v.round()) ?? '#${v.round() + 1}';
    return switch (g) {
      GlobalParam.bpm => '${v.toStringAsFixed(1)} BPM',
      GlobalParam.swing => bipolarPercent(v),
      GlobalParam.length => '${v.round()} steps',
      GlobalParam.beat => Beat.fromValue(v.round()).label,
      GlobalParam.grooveType => table(PeTable.groove),
      GlobalParam.mfxType => table(PeTable.mfx),
      GlobalParam.arpType => table(PeTable.arp),
      GlobalParam.mfxOn ||
      GlobalParam.audioInThru ||
      GlobalParam.fill ||
      GlobalParam.arpOn => v >= 0.5 ? 'ON' : 'OFF',
      GlobalParam.inputGain => '${(v * 100).round()}%',
      GlobalParam.lastStep => '${v.round()}',
      GlobalParam.rollType => '${v.round()} hits',
      GlobalParam.fxChain => FxChain.fromValue(v.round()).label,
      GlobalParam.fxSlotCount => '${v.round()} slots',
      GlobalParam.arpScaleMask =>
        ArpScale.fromMask(v.round())?.label ?? 'Custom',
      GlobalParam.arpSpan => '${v.round()} oct',
      GlobalParam.transpose => semitones(v),
      GlobalParam.masterTune => '${v > 0 ? '+' : ''}${v.round()} ct',
      GlobalParam.tubeOn => v >= 0.5 ? 'ON' : 'OFF',
      GlobalParam.metronome => switch (v.round()) {
        0 => 'OFF',
        1 => 'ON',
        _ => 'AUX',
      },
      _ => percent(v),
    };
  }

  /// `"C4 E4 G4"` for step/chord displays.
  static String notes(List<int> notes) => notes.map(noteName).join(' ');
}
