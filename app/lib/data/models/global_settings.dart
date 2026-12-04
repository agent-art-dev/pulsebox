import 'package:flutter/foundation.dart';

import 'json_utils.dart';
import 'midi_map.dart';

/// METRONOME setting.
enum MetronomeMode {
  /// Never clicks.
  off('Off', 0),

  /// Clicks whenever the sequencer plays.
  on('On', 0),

  /// Clicks only while recording, no count-in.
  rec0('Rec 0', 0),

  /// Clicks only while recording, 1 bar count-in when recording starts from
  /// stop.
  rec1('Rec 1', 1),

  /// Clicks only while recording, 2 bars count-in.
  rec2('Rec 2', 2);

  const MetronomeMode(this.label, this.countInBars);
  final String label;
  final int countInBars;

  bool get onlyWhileRecording => this == rec0 || this == rec1 || this == rec2;
}

/// MIDI CLOCK MODE.
enum ClockMode {
  /// Internal tempo; sends MIDI clock.
  internal('Internal'),

  /// Follows incoming MIDI clock when present, otherwise internal.
  auto('Auto'),

  /// Follows incoming MIDI clock only (tempo + start/stop).
  external('External');

  const ClockMode(this.label);
  final String label;
}

/// Project-wide (global) settings.
@immutable
final class GlobalSettings {
  const GlobalSettings({
    this.metronomeMode = MetronomeMode.rec1,
    this.metronomeLevel = 0.5,
    this.midiChannel = 1,
    this.clockMode = ClockMode.auto,
    this.midiNoteOut = true,
    this.touchScaleRange = 2,
    this.audioInThru = false,
    this.inputGain = 1,
    this.masterLevel = 0.8,
    this.recordQuantize = true,
    this.tempoLock = false,
    this.masterTune = 0,
    this.tubeOn = false,
    this.tubeGain = 0.3,
    this.writeProtect = false,
    this.arpControlSwapped = false,
    this.metronomeOnAux = false,
    this.classicMode = true,
    this.examplesVersion = 0,
    MidiMap? midi,
  }) : _midi = midi;

  final MetronomeMode metronomeMode;
  final double metronomeLevel;

  /// Global MIDI channel 1..16 (notes in go to the selected part).
  final int midiChannel;
  final ClockMode clockMode;

  /// Send pad notes to MIDI outputs.
  final bool midiNoteOut;

  /// TOUCH SCALE range in octaves (1..4).
  final int touchScaleRange;
  final bool audioInThru;

  /// 0..4 linear.
  final double inputGain;
  final double masterLevel;

  /// Quantize live-recorded notes to the nearest step (else: current step).
  final bool recordQuantize;

  // ---- v3 ----

  /// TEMPO LOCK: pattern changes keep the current tempo (outside songs; a
  /// song has its own lock).
  final bool tempoLock;

  /// Master tune in cents −50..50 (parts of kind != drum).
  final double masterTune;

  /// Tube drive stage on the main bus.
  final bool tubeOn;

  /// Tube drive 0..1 (independent of the master level).
  final double tubeGain;

  /// Memory protect: blocks pattern/song writes from imports and agents.
  final bool writeProtect;

  /// ARP CONTROL reverse: the UI swaps ribbon and slider.
  final bool arpControlSwapped;

  /// Metronome clicks on the aux bus only ("On 3/4").
  final bool metronomeOnAux;

  /// Classic-groovebox rules in the UI: swing ignored for triplet beats,
  /// changing the beat resets the last step (16 / 12).
  final bool classicMode;

  /// Version of the example patterns already added to this project (see
  /// `FactoryPatterns.seedExamples`); older projects get new examples once,
  /// into free slots.
  final int examplesVersion;

  final MidiMap? _midi;

  /// Per-part MIDI map.
  MidiMap get midi => _midi ?? defaultMidi;

  static final MidiMap defaultMidi = MidiMap();

  GlobalSettings copyWith({
    MetronomeMode? metronomeMode,
    double? metronomeLevel,
    int? midiChannel,
    ClockMode? clockMode,
    bool? midiNoteOut,
    int? touchScaleRange,
    bool? audioInThru,
    double? inputGain,
    double? masterLevel,
    bool? recordQuantize,
    bool? tempoLock,
    double? masterTune,
    bool? tubeOn,
    double? tubeGain,
    bool? writeProtect,
    bool? arpControlSwapped,
    bool? metronomeOnAux,
    bool? classicMode,
    int? examplesVersion,
    MidiMap? midi,
  }) => GlobalSettings(
    metronomeMode: metronomeMode ?? this.metronomeMode,
    metronomeLevel: (metronomeLevel ?? this.metronomeLevel)
        .clamp(0.0, 1.0)
        .toDouble(),
    midiChannel: (midiChannel ?? this.midiChannel).clamp(1, 16).toInt(),
    clockMode: clockMode ?? this.clockMode,
    midiNoteOut: midiNoteOut ?? this.midiNoteOut,
    touchScaleRange: (touchScaleRange ?? this.touchScaleRange)
        .clamp(1, 4)
        .toInt(),
    audioInThru: audioInThru ?? this.audioInThru,
    inputGain: (inputGain ?? this.inputGain).clamp(0.0, 4.0).toDouble(),
    masterLevel: (masterLevel ?? this.masterLevel).clamp(0.0, 1.0).toDouble(),
    recordQuantize: recordQuantize ?? this.recordQuantize,
    tempoLock: tempoLock ?? this.tempoLock,
    masterTune: (masterTune ?? this.masterTune).clamp(-50.0, 50.0).toDouble(),
    tubeOn: tubeOn ?? this.tubeOn,
    tubeGain: (tubeGain ?? this.tubeGain).clamp(0.0, 1.0).toDouble(),
    writeProtect: writeProtect ?? this.writeProtect,
    arpControlSwapped: arpControlSwapped ?? this.arpControlSwapped,
    metronomeOnAux: metronomeOnAux ?? this.metronomeOnAux,
    classicMode: classicMode ?? this.classicMode,
    examplesVersion: examplesVersion ?? this.examplesVersion,
    midi: midi ?? _midi,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'metronomeMode': metronomeMode.name,
    'metronomeLevel': metronomeLevel,
    'midiChannel': midiChannel,
    'clockMode': clockMode.name,
    'midiNoteOut': midiNoteOut,
    'touchScaleRange': touchScaleRange,
    'audioInThru': audioInThru,
    'inputGain': inputGain,
    'masterLevel': masterLevel,
    'recordQuantize': recordQuantize,
    'tempoLock': tempoLock,
    'masterTune': masterTune,
    'tubeOn': tubeOn,
    'tubeGain': tubeGain,
    'writeProtect': writeProtect,
    'arpControlSwapped': arpControlSwapped,
    'metronomeOnAux': metronomeOnAux,
    'classicMode': classicMode,
    'examplesVersion': examplesVersion,
    'midi': midi.toJson(),
  };

  factory GlobalSettings.fromJson(Map<String, Object?> json) {
    const d = GlobalSettings();
    return GlobalSettings(
      metronomeMode: readEnum(
        json,
        'metronomeMode',
        MetronomeMode.values,
        d.metronomeMode,
      ),
      metronomeLevel: readDouble(json, 'metronomeLevel', d.metronomeLevel,
          min: 0, max: 1),
      midiChannel: readInt(json, 'midiChannel', d.midiChannel, min: 1, max: 16),
      clockMode: readEnum(json, 'clockMode', ClockMode.values, d.clockMode),
      midiNoteOut: readBool(json, 'midiNoteOut', d.midiNoteOut),
      touchScaleRange: readInt(json, 'touchScaleRange', d.touchScaleRange,
          min: 1, max: 4),
      audioInThru: readBool(json, 'audioInThru', d.audioInThru),
      inputGain: readDouble(json, 'inputGain', d.inputGain, min: 0, max: 4),
      masterLevel: readDouble(json, 'masterLevel', d.masterLevel,
          min: 0, max: 1),
      recordQuantize: readBool(json, 'recordQuantize', d.recordQuantize),
      tempoLock: readBool(json, 'tempoLock', d.tempoLock),
      masterTune: readDouble(json, 'masterTune', d.masterTune, min: -50, max: 50),
      tubeOn: readBool(json, 'tubeOn', d.tubeOn),
      tubeGain: readDouble(json, 'tubeGain', d.tubeGain, min: 0, max: 1),
      writeProtect: readBool(json, 'writeProtect', d.writeProtect),
      arpControlSwapped: readBool(json, 'arpControlSwapped', d.arpControlSwapped),
      metronomeOnAux: readBool(json, 'metronomeOnAux', d.metronomeOnAux),
      classicMode: readBool(json, 'classicMode', readBool(json, 'mxMode', d.classicMode)),  // 'mxMode' = pre-rename key
      examplesVersion: readInt(json, 'examplesVersion', d.examplesVersion, min: 0, max: 1000),
      midi: json['midi'] is Map ? MidiMap.fromJson(asJsonMap(json['midi'])) : null,
    );
  }
}
