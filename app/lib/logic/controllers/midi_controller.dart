import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart';
import 'part_editor_controller.dart';
import 'pattern_controller.dart';
import 'performance_controller.dart';
import 'session_controller.dart';
import 'transport_controller.dart';

/// MIDI (web: Web MIDI via the JS bridge; native: not available yet –
/// `isSupported` false, everything is a no-op).
///
/// v3 per-part mapping (`GlobalSettings.midi`, [MidiMap]):
/// * Notes in on channel c go to the parts listening on c: a drum-kind part
///   whose drum note matches wins, else the selected part (if it listens on
///   c), else the first non-drum part on c. They are played like pads (live
///   recording, song events).
/// * CC in on a part's channel sets the mapped [PartParam] of that part
///   (value 0..127 scaled to the param range; through the part editor, so
///   it is undoable, recorded as motion while REC is on and as song events).
/// * Pitch bend on a part's channel → `pe_pitch_bend` (± `bendRange`).
/// * Program change on the global channel selects a pattern (bank select
///   LSB 0 → A01–B64, 1 → C01–D64).
/// * Out: pad notes and the engine's sequencer notes (output event FIFO,
///   accent applied to the velocity) go to each part's channel (drum-kind
///   parts send their drum note), when `midiNoteOut` is on. Sent when
///   polled (≤ one frame + one audio quantum late; the web bridge has no
///   timestamped send).
/// * Filter (P/C/N) gates program change, CC/bend and notes.
/// * Clock: [ClockMode.internal] sends 24 ppq clock + start/stop derived from
///   the frame ticker (jitter up to one frame, ~16 ms – fine for tempo-sync
///   of most gear, not sample-accurate). [ClockMode.external] follows
///   incoming clock tempo (averaged over one beat) and start/continue/stop;
///   phase is not locked (the engine has no external sync input).
///   [ClockMode.auto] follows external clock while it is received, else
///   behaves like internal.
class MidiController extends SessionController {
  MidiController(
    super.session,
    this.performance,
    this.transport, {
    this.partEditor,
    this.patterns,
  }) {
    session.addTickListener(_onTick);
    session.addEventListener(_onEvent);
  }

  final PerformanceController performance;
  final TransportController transport;
  final PartEditorController? partEditor;
  final PatternController? patterns;

  int _bankLsb = 0;

  final ValueNotifier<bool> access = ValueNotifier<bool>(false);

  /// Last received message (activity indicator / MIDI monitor).
  final ValueNotifier<MidiMessage?> lastMessage = ValueNotifier<MidiMessage?>(null);

  /// Tempo measured from incoming clock while it is received, else null.
  final ValueNotifier<double?> externalBpm = ValueNotifier<double?>(null);

  bool _inbound = false;
  final List<double> _clockTimes = <double>[];
  Duration _lastClockIn = Duration.zero;
  double _clockPhase = 0;
  Duration? _lastTick;
  bool _wasPlaying = false;

  @override
  List<Listenable> get dependencies => <Listenable>[session.slices.settings];

  @override
  Object? selectKey() => (
    session.settings.midiChannel,
    session.settings.clockMode,
    session.settings.midi,
  );

  MidiMap get map => session.settings.midi;

  /// Part that receives note [note] on 1-based [channel], or null.
  int? partForNote(int channel, int note) {
    final parts = map.partsOn(channel);
    if (parts.isEmpty) return null;
    final pat = session.pattern;
    bool drum(int p) =>
        pat.parts[p].kind == PartKind.drum ||
        session.tables.isDrumOsc(pat.parts[p].oscType);
    for (final p in parts) {
      if (drum(p) && map.drumNotes[p] == note) return p;
    }
    if (parts.contains(session.selectedPart)) return session.selectedPart;
    for (final p in parts) {
      if (!drum(p)) return p;
    }
    return null;
  }

  /// (channel 1..16, note) a part's note is sent as, or null when the part
  /// is not connected.
  (int, int)? outFor(int part, int note) {
    final ch = map.channelOf(part);
    if (ch < 1) return null;
    final p = session.pattern.parts[part];
    final drum = p.kind == PartKind.drum || session.tables.isDrumOsc(p.oscType);
    return (ch, drum ? map.drumNotes[part] : note);
  }

  MidiService get midi => session.platform.midi;
  bool get isSupported => midi.isSupported;
  List<MidiPort> get inputs => midi.inputs;
  List<MidiPort> get outputs => midi.outputs;
  int get channel => session.settings.midiChannel;
  ClockMode get clockMode => session.settings.clockMode;

  /// True while external clock is being received (last 0.5 s).
  bool externalClockActive(Duration now) =>
      _lastClockIn != Duration.zero &&
      now - _lastClockIn < const Duration(milliseconds: 500);

  /// Requests MIDI access (browser prompt). Returns false when unsupported
  /// or denied.
  Future<bool> requestAccess() async {
    final ok = await midi.requestAccess();
    access.value = ok;
    notifyListeners();
    return ok;
  }

  // ---- in ----

  void _onTick(TickInfo info) {
    if (!access.value) return;
    for (final m in midi.poll()) {
      _handle(m, info.now);
    }
    if (session.settings.midiNoteOut && map.filter.notes) {
      for (final e in info.outEvents) {
        if (e.isArp || e.part >= PeConst.numParts) continue;
        if (e.typeValue == OutEventType.noteOn.value) {
          _sendNote(e.part, e.note, e.velocity.clamp(1, 127).toInt());
        } else if (e.typeValue == OutEventType.noteOff.value) {
          _sendNote(e.part, e.note, 0);
        }
      }
    }
    if (!externalClockActive(info.now) && externalBpm.value != null) {
      externalBpm.value = null;
    }
    _clockOut(info);
  }

  void _handle(MidiMessage m, Duration now) {
    lastMessage.value = m;
    final status = m.status;
    if (status >= 0xF8) {
      _realtime(status, m.time, now);
      return;
    }
    final ch = m.channel + 1;
    final f = map.filter;
    _inbound = true;
    try {
      switch (m.command) {
        case 0x90 || 0x80 when m.data.length >= 3 && f.notes:
          final note = m.data[1];
          final vel = m.data[2];
          final part = partForNote(ch, note);
          if (part == null) return;
          // Drum notes trigger the part's own note.
          final pnote = session.pattern.parts[part].kind == PartKind.drum
              ? session.pattern.parts[part].lastNote
              : note;
          if (m.command == 0x90 && vel > 0) {
            performance.playNote(part, pnote, vel / 127.0);
          } else {
            performance.releaseNote(part, pnote);
          }
        case 0xB0 when m.data.length >= 3:
          final cc = m.data[1];
          if (cc == 0x20) {
            _bankLsb = m.data[2];
            return;
          }
          if (!f.controlChange) return;
          final param = map.ccMap[cc];
          if (param == null) return;
          final v = param.min + (param.max - param.min) * (m.data[2] / 127.0);
          for (final part in map.partsOn(ch)) {
            if (partEditor != null) {
              partEditor!.setParam(param, v, part: part);
            } else {
              session.commands.setPartParam(part, param, param.clamp(v));
            }
          }
        case 0xE0 when m.data.length >= 3 && f.controlChange:
          final raw = (m.data[2] << 7) | m.data[1];
          final semis = (raw - 8192) / 8192.0 * map.bendRange;
          for (final part in map.partsOn(ch)) {
            performance.pitchBend(part, semis);
          }
        case 0xC0 when m.data.length >= 2 && f.programChange:
          if (ch != channel) return;
          final index = (_bankLsb.clamp(0, 1) * 128 + m.data[1])
              .clamp(0, Project.patternCount - 1)
              .toInt();
          if (patterns != null) {
            patterns!.select(index);
          } else {
            session.switchPattern(index);
          }
      }
    } finally {
      _inbound = false;
    }
  }

  void _realtime(int status, double timeMs, Duration now) {
    final follow = clockMode == ClockMode.external ||
        (clockMode == ClockMode.auto);
    if (!follow) return;
    switch (status) {
      case 0xF8:
        _lastClockIn = now;
        _clockTimes.add(timeMs);
        if (_clockTimes.length > 25) _clockTimes.removeAt(0);
        if (_clockTimes.length == 25) {
          final span = _clockTimes.last - _clockTimes.first;
          if (span > 0) {
            final bpm = 60000.0 / span; // 24 clocks = one beat
            final rounded = (bpm * 10).roundToDouble() / 10;
            externalBpm.value = rounded;
            if ((rounded - session.pattern.bpm).abs() >= 0.5) {
              final v = GlobalParam.bpm.clamp(rounded);
              session.updateCurrentPattern((p) => p.copyWith(bpm: v));
              session.commands.setGlobalParam(GlobalParam.bpm, v);
            }
          }
        }
      case 0xFA:
        _lastClockIn = now;
        if (!session.isPlaying) transport.play();
      case 0xFB:
        _lastClockIn = now;
        if (!session.isPlaying) transport.resume();
      case 0xFC:
        if (session.isPlaying) transport.pause();
    }
  }

  // ---- out ----

  bool _sendsClock(Duration now) =>
      clockMode == ClockMode.internal ||
      (clockMode == ClockMode.auto && !externalClockActive(now));

  void _clockOut(TickInfo info) {
    final playing = session.isPlaying;
    final send = _sendsClock(info.now);
    if (playing && !_wasPlaying) {
      _clockPhase = 0;
      if (send) midi.send(const <int>[0xFA]);
    } else if (!playing && _wasPlaying) {
      if (send) midi.send(const <int>[0xFC]);
    }
    _wasPlaying = playing;
    final last = _lastTick;
    _lastTick = info.now;
    if (!playing || !send || last == null) return;
    final dt = (info.now - last).inMicroseconds / 1e6;
    if (dt <= 0 || dt > 0.5) return;
    _clockPhase += dt * session.playingPattern.bpm * 24 / 60;
    var n = _clockPhase.floor();
    _clockPhase -= n;
    if (n > 12) n = 12;
    for (var i = 0; i < n; i++) {
      midi.send(const <int>[0xF8]);
    }
  }

  /// Sends a note of [part] (velocity 0 = note off) on the part's channel.
  void _sendNote(int part, int note, int velocity) {
    final out = outFor(part, note);
    if (out == null) return;
    final ch = (out.$1 - 1) & 0x0F;
    if (velocity > 0) {
      midi.send(<int>[0x90 | ch, out.$2 & 0x7F, velocity & 0x7F]);
    } else {
      midi.send(<int>[0x80 | ch, out.$2 & 0x7F, 0]);
    }
  }

  void _onEvent(PerfEvent e) {
    if (!access.value || _inbound || !session.settings.midiNoteOut) return;
    if (!map.filter.notes) return;
    switch (e.type) {
      case PerfEventType.noteOn:
        _sendNote(
          e.intArg(0),
          e.intArg(1),
          (e.doubleArg(2) * 127).round().clamp(1, 127).toInt(),
        );
      case PerfEventType.noteOff:
        _sendNote(e.intArg(0), e.intArg(1), 0);
      default:
        break;
    }
  }

  @override
  void dispose() {
    session.removeTickListener(_onTick);
    session.removeEventListener(_onEvent);
    access.dispose();
    lastMessage.dispose();
    externalBpm.dispose();
    super.dispose();
  }
}
