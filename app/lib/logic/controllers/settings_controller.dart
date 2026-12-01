import 'package:flutter/foundation.dart';

import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../../data/presets/factory_patterns.dart';
import 'session_controller.dart';

/// Global settings (metronome, MIDI, touch scale, audio input, master level,
/// record quantize) and factory reset. Settings are saved with the project
/// and are not part of undo.
class SettingsController extends SessionController {
  SettingsController(super.session);

  @override
  List<Listenable> get dependencies => <Listenable>[session.slices.settings];

  @override
  Object? selectKey() => session.settings;

  GlobalSettings get settings => session.settings;

  void _update(GlobalSettings Function(GlobalSettings) f) =>
      session.updateProject((p) => p.copyWith(settings: f(p.settings)));

  void setMetronomeMode(MetronomeMode m) =>
      _update((s) => s.copyWith(metronomeMode: m));

  void setMetronomeLevel(double v) {
    _update((s) => s.copyWith(metronomeLevel: v));
    session.commands.setGlobalParam(
      GlobalParam.metronomeLevel,
      settings.metronomeLevel,
    );
  }

  /// Global MIDI channel 1..16.
  void setMidiChannel(int ch) => _update((s) => s.copyWith(midiChannel: ch));

  void setClockMode(ClockMode m) => _update((s) => s.copyWith(clockMode: m));

  void setMidiNoteOut(bool on) => _update((s) => s.copyWith(midiNoteOut: on));

  /// Touch-scale range in octaves 1..4.
  void setTouchScaleRange(int octaves) =>
      _update((s) => s.copyWith(touchScaleRange: octaves));

  void setAudioInThru(bool on) {
    _update((s) => s.copyWith(audioInThru: on));
    session.commands.setGlobalParam(GlobalParam.audioInThru, on ? 1 : 0);
  }

  /// Input gain 0..4 (linear).
  void setInputGain(double v) {
    _update((s) => s.copyWith(inputGain: v));
    session.commands.setGlobalParam(GlobalParam.inputGain, settings.inputGain);
  }

  void setMasterLevel(double v) {
    _update((s) => s.copyWith(masterLevel: v));
    session.commands.setGlobalParam(
      GlobalParam.masterLevel,
      settings.masterLevel,
    );
    session.emit(
      PerfEventType.globalParam,
      <num>[GlobalParam.masterLevel.value, settings.masterLevel],
    );
  }

  void setRecordQuantize(bool on) =>
      _update((s) => s.copyWith(recordQuantize: on));

  // ---- v3 ----

  /// Tube drive stage on/off (main bus).
  void setTubeOn(bool on) {
    _update((s) => s.copyWith(tubeOn: on));
    session.commands.setGlobalParam(GlobalParam.tubeOn, on ? 1 : 0);
  }

  /// Tube drive 0..1 (independent of the master level).
  void setTubeGain(double v) {
    _update((s) => s.copyWith(tubeGain: v));
    session.commands.setGlobalParam(GlobalParam.tubeGain, settings.tubeGain);
  }

  /// Master tune −50..50 cents (not drum-kind parts).
  void setMasterTune(double cents) {
    _update((s) => s.copyWith(masterTune: cents));
    session.commands.setGlobalParam(GlobalParam.masterTune, settings.masterTune);
  }

  /// TEMPO LOCK (also on `TransportController.setTempoLock`).
  void setTempoLock(bool on) => session.setTempoLock(on);

  /// Memory protect: imports and agent writes are refused.
  void setWriteProtect(bool on) => _update((s) => s.copyWith(writeProtect: on));

  /// ARP CONTROL reverse (UI swaps ribbon and slider).
  void setArpControlSwapped(bool on) =>
      _update((s) => s.copyWith(arpControlSwapped: on));

  /// Metronome clicks on the aux bus only.
  void setMetronomeOnAux(bool on) =>
      _update((s) => s.copyWith(metronomeOnAux: on));

  /// Classic-groovebox UI rules (no swing for triplets, beat resets the last
  /// step).
  void setClassicMode(bool on) => _update((s) => s.copyWith(classicMode: on));

  // ---- MIDI map ----

  MidiMap get midiMap => settings.midi;

  void setMidiMap(MidiMap map) => _update((s) => s.copyWith(midi: map));

  /// MIDI channel 1..16 of [part] (0 = not connected).
  void setPartChannel(int part, int channel) =>
      setMidiMap(midiMap.withPartChannel(part, channel));

  /// Note of drum-kind [part] (in and out).
  void setDrumNote(int part, int note) =>
      setMidiMap(midiMap.withDrumNote(part, note));

  /// Assigns [cc] to [param] (null removes the CC).
  void setCc(int cc, PartParam? param) => setMidiMap(midiMap.withCc(cc, param));

  void setMidiFilter(MidiFilter filter) =>
      setMidiMap(midiMap.copyWith(filter: filter));

  void setBendRange(int semitones) =>
      setMidiMap(midiMap.copyWith(bendRange: semitones));

  /// Resets the MIDI map to the defaults (drums on 10, synths on 1–6).
  void resetMidiMap() => setMidiMap(MidiMap());

  /// FACTORY RESET: factory patterns, default settings, empty sample
  /// library (audio deleted), no event recordings, cleared undo history.
  Future<void> factoryReset() async {
    if (session.isPlaying) session.stop();
    for (final s in session.project.samples) {
      session.commands.freeSample(s.slot);
    }
    session.loadedSampleSlots.clear();
    session.syncLoadedSamples();
    session.audioCache.clear();
    try {
      await session.sampleStore.clear();
    } on Object catch (e) {
      session.message.value = 'Could not delete samples: $e';
    }
    session.replaceProject(FactoryPatterns.project());
    session.message.value = 'Factory reset done';
  }
}
