import 'dart:typed_data';

import 'audio_backend.dart';
import 'constants.dart';
import 'engine_tables.dart';
import 'wire.dart';

// ---------------------------------------------------------------------------
// Value types
// ---------------------------------------------------------------------------

/// Interleaved float audio (1 or 2 channels), e.g. a user sample, a capture
/// result or a decoded WAV file. [data] has `frames * channels` samples.
final class SampleBuffer {
  SampleBuffer({
    required this.data,
    required this.channels,
    required this.sampleRate,
  }) : assert(channels == 1 || channels == 2),
       frames = channels == 0 ? 0 : data.length ~/ channels;

  /// An empty buffer.
  factory SampleBuffer.empty({int channels = 1, int sampleRate = 48000}) =>
      SampleBuffer(
        data: Float32List(0),
        channels: channels,
        sampleRate: sampleRate,
      );

  final Float32List data;
  final int frames;
  final int channels;
  final int sampleRate;

  Duration get duration => Duration(
    microseconds: sampleRate <= 0 ? 0 : frames * 1000000 ~/ sampleRate,
  );

  /// Copy of frames [start] (inclusive) .. [end] (exclusive).
  SampleBuffer slice(int start, int end) {
    final s = start.clamp(0, frames).toInt();
    final e = end.clamp(s, frames).toInt();
    return SampleBuffer(
      data: Float32List.fromList(data.sublist(s * channels, e * channels)),
      channels: channels,
      sampleRate: sampleRate,
    );
  }

  /// Mono mixdown (or this buffer when already mono).
  SampleBuffer toMono() {
    if (channels == 1) return this;
    final out = Float32List(frames);
    for (var i = 0; i < frames; i++) {
      out[i] = 0.5 * (data[2 * i] + data[2 * i + 1]);
    }
    return SampleBuffer(data: out, channels: 1, sampleRate: sampleRate);
  }

  /// Peak absolute sample value.
  double get peak {
    var p = 0.0;
    for (final v in data) {
      final a = v.abs();
      if (a > p) p = a;
    }
    return p;
  }
}

/// Playback points of a sample slot (`pe_sample_set_points`), in frames.
final class SamplePoints {
  const SamplePoints({
    required this.start,
    required this.end,
    this.loopStart = -1,
    this.rootNote = 60,
  });

  /// Whole buffer, no loop.
  factory SamplePoints.whole(int frames, {int rootNote = 60}) =>
      SamplePoints(start: 0, end: frames, rootNote: rootNote);

  final int start;
  final int end;

  /// -1 = no loop.
  final int loopStart;

  /// MIDI note at which the sample plays at its original pitch.
  final int rootNote;

  bool get loops => loopStart >= 0;

  SamplePoints copyWith({int? start, int? end, int? loopStart, int? rootNote}) =>
      SamplePoints(
        start: start ?? this.start,
        end: end ?? this.end,
        loopStart: loopStart ?? this.loopStart,
        rootNote: rootNote ?? this.rootNote,
      );

  /// Clamped to a buffer of [frames] frames (start < end, loop inside).
  SamplePoints clampTo(int frames) {
    final f = frames < 1 ? 1 : frames;
    final s = start.clamp(0, f - 1).toInt();
    final e = end.clamp(s + 1, f).toInt();
    final l = loopStart < 0 ? -1 : loopStart.clamp(s, e - 1).toInt();
    return SamplePoints(
      start: s,
      end: e,
      loopStart: l,
      rootNote: rootNote.clamp(0, 127).toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SamplePoints &&
      other.start == start &&
      other.end == end &&
      other.loopStart == loopStart &&
      other.rootNote == rootNote;

  @override
  int get hashCode => Object.hash(start, end, loopStart, rootNote);

  @override
  String toString() =>
      'SamplePoints($start..$end, loop $loopStart, root $rootNote)';
}

/// One encoded engine command: the C function name (`pe_*`) and its
/// arguments after the engine handle, exactly as passed to the C ABI or to
/// `window.pulsebox.cmd(name, ...args)`.
///
/// Commands are plain data so they can be retried after a full queue, sent
/// to the web bridge, recorded for an offline render, and asserted in tests.
/// Build them with the named constructors, which validate like the C ABI
/// (invalid arguments throw [PulseEngineException] with
/// [PeResult.invalidArg]).
final class EngineCommand {
  const EngineCommand._(this.name, this.args, [this.data]);

  /// Raw constructor (no validation). Prefer the named constructors.
  const EngineCommand.raw(this.name, [this.args = const <num>[], this.data]);

  final String name;
  final List<num> args;

  /// Binary payload ([EngineCommand.loadPatternBlob] only).
  final Uint8List? data;

  // ---- wire (docs/PERFORMANCE.md W1–W3) ----

  /// `pe_load_pattern_blob(blob, target)`: replaces the whole pattern of
  /// [target] (independent of the edit target) with [blob] (W2), ordered
  /// with the other commands. Build blobs with `PatternBlobEncoder`.
  factory EngineCommand.loadPatternBlob(Uint8List blob, EditTarget target) =>
      EngineCommand._('pe_load_pattern_blob', <num>[target.value], blob);

  /// `pe_set_watch`: live params transported in the readout block
  /// (≤ 64 pairs of part 0..17 / param). Args: `[n, part0, param0, …]`.
  factory EngineCommand.setWatch(Iterable<(int, PartParam)> pairs) {
    final list = pairs.take(64).toList();
    return EngineCommand._('pe_set_watch', <num>[
      list.length,
      for (final p in list) ...<num>[p.$1, p.$2.value],
    ]);
  }

  /// `pe_set_watch` with raw `(part, param)` pairs, including FX slot
  /// pseudo-parts `(PeConst.fxWatchBase + slot, FxParam value | fxWatchRunning)`.
  factory EngineCommand.setWatchPairs(Iterable<(int, int)> pairs) {
    final list = pairs.take(64).toList();
    return EngineCommand._('pe_set_watch', <num>[
      list.length,
      for (final p in list) ...<num>[p.$1, p.$2],
    ]);
  }

  /// Watch pairs of a `pe_set_watch` command.
  List<(int, int)> get watchPairs => <(int, int)>[
    for (var i = 0; i < intArg(0); i++) (intArg(1 + 2 * i), intArg(2 + 2 * i)),
  ];

  // ---- pattern data ----

  factory EngineCommand.setEditTarget(EditTarget target) =>
      EngineCommand._('pe_set_edit_target', <num>[target.value]);

  factory EngineCommand.commitPending(CommitMode mode) =>
      EngineCommand._('pe_commit_pending', <num>[mode.value]);

  /// [part] 0..15, or an accent part (16/17) with [PartParam.level] only.
  factory EngineCommand.setPartParam(int part, PartParam param, double value) {
    const op = 'pe_set_part_param';
    _partSlot(op, part, param);
    _finite(op, value);
    return EngineCommand._(op, <num>[part, param.value, value]);
  }

  factory EngineCommand.setGlobalParam(GlobalParam param, double value) {
    const op = 'pe_set_global_param';
    _finite(op, value);
    return EngineCommand._(op, <num>[param.value, value]);
  }

  /// [notes]: up to 4 MIDI notes (0..127); drums use only `on` + velocity.
  /// [gate] in steps (v3): 0..1 ends inside the step, >= 1 holds that many
  /// played steps (legato into a note starting while it is open; exactly
  /// 1.0 = the v2 tie). [part] 16/17 = accent parts (only `on` is used).
  factory EngineCommand.setStep(
    int part,
    int step, {
    required bool on,
    List<int> notes = const <int>[],
    double velocity = 0.8,
    double gate = 0.5,
    int chance = 100,
    StepCondition condition = StepCondition.none,
    int micro = 0,
  }) {
    const op = 'pe_set_step';
    _partSlot(op, part);
    _step(op, step);
    if (!on) {
      return EngineCommand._(op, <num>[part, step, 0, -1, -1, -1, -1, 0.0, 0.0]);
    }
    if (notes.length > PeConst.notesPerStep) _invalid(op, 'max 4 notes');
    for (final n in notes) {
      if (n < 0 || n > 127) _invalid(op, 'note $n');
    }
    _finite(op, velocity);
    _finite(op, gate);
    final n = <int>[
      for (var i = 0; i < PeConst.notesPerStep; i++)
        i < notes.length ? notes[i] : -1,
    ];
    return EngineCommand._(op, <num>[
      part,
      step,
      packStepFlags(chance: chance, condition: condition, micro: micro),
      n[0],
      n[1],
      n[2],
      n[3],
      velocity,
      gate,
    ]);
  }

  /// [value] null clears the motion point (sent as NaN).
  factory EngineCommand.setMotion(
    int part,
    PartParam param,
    int step,
    double? value,
  ) {
    const op = 'pe_set_motion';
    _partSlot(op, part, param);
    _step(op, step);
    if (!param.motion) _invalid(op, '${param.name} is not motion-capable');
    if (value != null && !value.isFinite) _invalid(op, 'value $value');
    return EngineCommand._(op, <num>[
      part,
      param.value,
      step,
      value ?? double.nan,
    ]);
  }

  /// [part] -1 = all parts (incl. the accent parts 16/17).
  factory EngineCommand.clearMotion([int part = -1]) {
    const op = 'pe_clear_motion';
    if (part != -1) _partSlot(op, part);
    return EngineCommand._(op, <num>[part]);
  }

  /// null = no data for that lane at [step]. Same as FX slot 0 motion.
  factory EngineCommand.setMfxMotion(
    int step, {
    bool? on,
    double? x,
    double? y,
  }) {
    const op = 'pe_set_mfx_motion';
    _step(op, step);
    if (x != null) _finite(op, x);
    if (y != null) _finite(op, y);
    return EngineCommand._(op, <num>[
      step,
      on == null ? -1 : (on ? 1 : 0),
      x ?? double.nan,
      y ?? double.nan,
    ]);
  }

  factory EngineCommand.clearMfxMotion() =>
      const EngineCommand._('pe_clear_mfx_motion', <num>[]);

  factory EngineCommand.clearPattern() =>
      const EngineCommand._('pe_clear_pattern', <num>[]);

  // ---- FX slots (v3) ----

  /// `pe_set_fx_param`: TYPE/P1/P2/INPUT are pattern data, ON is
  /// performance. [FxParam.input]: -1 or 0..slot-1 (else invalid).
  factory EngineCommand.setFxParam(int slot, FxParam param, double value) {
    const op = 'pe_set_fx_param';
    _fxSlot(op, slot);
    _finite(op, value);
    if (param == FxParam.input) _fxInput(op, slot, value);
    return EngineCommand._(op, <num>[slot, param.value, value]);
  }

  /// `pe_set_fx_motion`; null = no data for that lane at [step].
  factory EngineCommand.setFxMotion(
    int slot,
    int step, {
    bool? on,
    double? p1,
    double? p2,
  }) {
    const op = 'pe_set_fx_motion';
    _fxSlot(op, slot);
    _step(op, step);
    if (p1 != null) _finite(op, p1);
    if (p2 != null) _finite(op, p2);
    return EngineCommand._(op, <num>[
      slot,
      step,
      on == null ? -1 : (on ? 1 : 0),
      p1 ?? double.nan,
      p2 ?? double.nan,
    ]);
  }

  /// [slot] -1 = all slots.
  factory EngineCommand.clearFxMotion([int slot = -1]) {
    const op = 'pe_clear_fx_motion';
    if (slot != -1) _fxSlot(op, slot);
    return EngineCommand._(op, <num>[slot]);
  }

  // ---- timed events (v3, pattern data) ----

  /// `pe_add_timed_event` to the edit target buffer: fires at loop tick
  /// [tick] ([PeConst.ppqn] per quarter, played-step grid) while that buffer
  /// is active and playing. See [TimedEventType] for the argument meaning.
  factory EngineCommand.addTimedEvent(
    int tick,
    TimedEventType type, {
    int part = 0,
    int param = 0,
    double value = 0,
    double value2 = 0,
  }) {
    const op = 'pe_add_timed_event';
    if (tick < 0) _invalid(op, 'tick $tick');
    _finite(op, value);
    _finite(op, value2);
    final maxPart = switch (type) {
      TimedEventType.partParam => PeConst.numPartSlots - 1,
      TimedEventType.fxParam => PeConst.fxSlotsMax - 1,
      TimedEventType.globalParam => null,
      _ => PeConst.numParts - 1,
    };
    if (maxPart != null && (part < 0 || part > maxPart)) {
      _invalid(op, 'part $part');
    }
    return EngineCommand._(op, <num>[
      tick,
      type.value,
      part,
      param,
      value,
      value2,
    ]);
  }

  factory EngineCommand.clearTimedEvents() =>
      const EngineCommand._('pe_clear_timed_events', <num>[]);

  // ---- performance ----

  factory EngineCommand.play() => const EngineCommand._('pe_play', <num>[]);

  factory EngineCommand.stop() => const EngineCommand._('pe_stop', <num>[]);

  /// v3: stop the clock, keep the position, release voices.
  factory EngineCommand.pause() => const EngineCommand._('pe_pause', <num>[]);

  /// v3: continue from the paused position (stopped: like play).
  factory EngineCommand.resume() =>
      const EngineCommand._('pe_resume', <num>[]);

  factory EngineCommand.noteOn(int part, int note, double velocity) {
    const op = 'pe_note_on';
    _part(op, part);
    if (note < 0 || note > 127) _invalid(op, 'note $note');
    _finite(op, velocity);
    return EngineCommand._(op, <num>[part, note, velocity]);
  }

  /// [note] -1 releases every note of the part.
  factory EngineCommand.noteOff(int part, [int note = -1]) {
    const op = 'pe_note_off';
    _part(op, part);
    if (note < -1 || note > 127) _invalid(op, 'note $note');
    return EngineCommand._(op, <num>[part, note]);
  }

  factory EngineCommand.allNotesOff() =>
      const EngineCommand._('pe_all_notes_off', <num>[]);

  /// [steps]: indices (0..127) of the held steps; empty resumes playback.
  /// Encoded as `pe_set_step_jump128(m0, m1, m2, m3)` with unsigned 32-bit
  /// masks (m0 = steps 0..31).
  factory EngineCommand.setStepJump(Iterable<int> steps) {
    const op = 'pe_set_step_jump128';
    final m = <int>[0, 0, 0, 0];
    for (final s in steps) {
      _step(op, s);
      m[s >> 5] |= 1 << (s & 31);
    }
    return EngineCommand._(op, <num>[
      for (final v in m) v.toUnsigned(32),
    ]);
  }

  /// Decodes the steps of a `pe_set_step_jump128` (or v2
  /// `pe_set_step_jump`) command.
  Set<int> get stepJumpSteps {
    final masks = name == 'pe_set_step_jump'
        ? <int>[intArg(0), intArg(1)]
        : <int>[for (var i = 0; i < 4; i++) intArg(i)];
    return <int>{
      for (var w = 0; w < masks.length; w++)
        for (var b = 0; b < 32; b++)
          if ((masks[w] >> b) & 1 == 1) w * 32 + b,
    };
  }

  /// v3 manual roll while [on] (PE_G_ROLL_TYPE hits per step at the part's
  /// base note).
  factory EngineCommand.rollHold(int part, bool on) {
    const op = 'pe_roll_hold';
    _part(op, part);
    return EngineCommand._(op, <num>[part, on ? 1 : 0]);
  }

  /// v3 ribbon arpeggiator of [part]. [position] 0..1 (synth: gate,
  /// drum: resolution), [slider] 0..1 (pitch in the arp scale).
  factory EngineCommand.ribbon(
    int part, {
    required bool touching,
    double position = 0.5,
    double slider = 0.5,
    bool retrigger = true,
  }) {
    const op = 'pe_ribbon';
    _part(op, part);
    _finite(op, position);
    _finite(op, slider);
    return EngineCommand._(op, <num>[
      part,
      touching ? 1 : 0,
      position,
      slider,
      retrigger ? 1 : 0,
    ]);
  }

  /// v3 pitch bend in semitones (−12..12, not drum-kind parts).
  factory EngineCommand.pitchBend(int part, double semitones) {
    const op = 'pe_pitch_bend';
    _part(op, part);
    _finite(op, semitones);
    return EngineCommand._(op, <num>[part, semitones]);
  }

  /// v3 auto BPM scan of the audio input over [seconds] (4..16).
  factory EngineCommand.bpmScanStart([double seconds = 8]) {
    const op = 'pe_bpm_scan_start';
    _finite(op, seconds);
    return EngineCommand._(op, <num>[seconds]);
  }

  factory EngineCommand.bpmScanCancel() =>
      const EngineCommand._('pe_bpm_scan_cancel', <num>[]);

  // ---- samples (queued like commands) ----

  factory EngineCommand.setSamplePoints(int slot, SamplePoints points) {
    const op = 'pe_sample_set_points';
    _slot(op, slot);
    return EngineCommand._(op, <num>[
      slot,
      points.start,
      points.end,
      points.loopStart,
      points.rootNote,
    ]);
  }

  factory EngineCommand.freeSample(int slot) {
    const op = 'pe_sample_free';
    _slot(op, slot);
    return EngineCommand._(op, <num>[slot]);
  }

  // ---- helpers ----

  /// True for the commands that go to the current edit target.
  bool get isPatternData =>
      _patternDataNames.contains(name) ||
      (name == 'pe_set_fx_param' && intArg(1) != FxParam.on.value);

  static const Set<String> _patternDataNames = <String>{
    'pe_set_part_param',
    'pe_set_global_param',
    'pe_set_step',
    'pe_set_motion',
    'pe_clear_motion',
    'pe_set_mfx_motion',
    'pe_clear_mfx_motion',
    'pe_clear_pattern',
    'pe_set_fx_motion',
    'pe_clear_fx_motion',
    'pe_add_timed_event',
    'pe_clear_timed_events',
  };

  int intArg(int i) => args[i].toInt();
  double doubleArg(int i) => args[i].toDouble();

  static Never _invalid(String op, [String? detail]) =>
      throw PulseEngineException(op, PeResult.invalidArg.value, detail);

  static void _part(String op, int part) {
    if (part < 0 || part >= PeConst.numParts) _invalid(op, 'part $part');
  }

  /// Sound parts 0..15 or accent parts 16/17 (only [PartParam.level] when
  /// [param] is given).
  static void _partSlot(String op, int part, [PartParam? param]) {
    if (part < 0 || part >= PeConst.numPartSlots) _invalid(op, 'part $part');
    if (part >= PeConst.numParts &&
        param != null &&
        !PartParam.accentPartParams.contains(param)) {
      _invalid(op, '${param.name} on accent part $part');
    }
  }

  static void _fxSlot(String op, int slot) {
    if (slot < 0 || slot >= PeConst.fxSlotsMax) _invalid(op, 'slot $slot');
  }

  /// Same rule as the engine: rounded, -1 or 0..slot-1 (no cycles).
  static void _fxInput(String op, int slot, double value) {
    final r = value.round();
    if (r < -1 || r >= slot) _invalid(op, 'input $value for slot $slot');
  }

  static void _step(String op, int step) {
    if (step < 0 || step >= PeConst.maxSteps) _invalid(op, 'step $step');
  }

  static void _slot(String op, int slot) {
    if (slot < 0 || slot >= PeConst.maxSamples) _invalid(op, 'slot $slot');
  }

  static void _finite(String op, double v) {
    if (!v.isFinite) _invalid(op, 'value $v');
  }

  @override
  bool operator ==(Object other) {
    if (other is! EngineCommand ||
        other.name != name ||
        other.args.length != args.length) {
      return false;
    }
    final d = data;
    final od = other.data;
    if ((d == null) != (od == null)) return false;
    if (d != null && od != null) {
      if (d.length != od.length) return false;
      for (var i = 0; i < d.length; i++) {
        if (d[i] != od[i]) return false;
      }
    }
    for (var i = 0; i < args.length; i++) {
      final a = args[i];
      final b = other.args[i];
      if (a != b && !(a is double && b is double && a.isNaN && b.isNaN)) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(name, args.length);

  @override
  String toString() => data == null
      ? '$name(${args.join(', ')})'
      : '$name(${args.join(', ')}, ${data!.length} bytes)';
}

/// A sample to load into the offline engine of an [OfflineRenderJob].
final class OfflineSample {
  const OfflineSample({
    required this.slot,
    required this.buffer,
    required this.points,
  });

  final int slot;
  final SampleBuffer buffer;
  final SamplePoints points;
}

/// Commands applied at frame [frame] of an offline render (host-driven
/// rendering, e.g. a song: push the next position to PENDING while the
/// current one plays).
final class ScheduledCommands {
  const ScheduledCommands(this.frame, this.commands);

  final int frame;
  final List<EngineCommand> commands;
}

/// An offline render: a fresh headless engine (state as after `pe_create`)
/// gets [samples] loaded (and the ROM waves [rom] generated), then
/// [commands] applied in order (they normally push a pattern to the ACTIVE
/// target and end with `pe_play`), then [frames] frames are rendered.
/// [schedule] entries (ascending frames) are applied when the render
/// reaches their frame (see [AudioEngine.supportsScheduledRender]).
/// [channels] 2 = stereo (`pe_render`), 4 = main + aux (`pe_render_multi`).
final class OfflineRenderJob {
  const OfflineRenderJob({
    required this.commands,
    required this.frames,
    this.samples = const <OfflineSample>[],
    this.sampleRate = 48000,
    this.schedule = const <ScheduledCommands>[],
    this.channels = 2,
    this.rom = const <int>[],
  });

  final List<EngineCommand> commands;
  final List<OfflineSample> samples;
  final int frames;
  final int sampleRate;
  final List<ScheduledCommands> schedule;

  /// 2 or 4.
  final int channels;

  /// ROM wave indices to generate in the offline engine first.
  final List<int> rom;

  bool get hasSchedule => schedule.isNotEmpty;
}

/// One entry of the engine's output event FIFO (`pe_out_event`, v3):
/// sequencer notes (for MIDI out), arp/ribbon notes (for recording), loop
/// starts and BPM-scan completion.
final class OutEvent {
  const OutEvent({
    required this.frame,
    required this.tick,
    required this.typeValue,
    required this.part,
    required this.note,
    required this.velocity,
    required this.step,
    this.reserved = 0,
  });

  /// Absolute engine frame (`framesRendered` timeline).
  final int frame;

  /// Loop tick at [frame] (-1 when not playing).
  final int tick;

  /// Raw `pe_out_event_type` value.
  final int typeValue;
  final int part;
  final int note;

  /// 1..127 with the accent gain applied (0 for note off).
  final int velocity;

  /// Sequencer step, -1 for live / ribbon / arp notes.
  final int step;

  /// Loop start: loop count & 0x7fff; BPM scan done: 1 ok / 0 failed.
  final int reserved;

  OutEventType? get type => OutEventType.fromValue(typeValue);

  bool get isNoteOn =>
      typeValue == OutEventType.noteOn.value ||
      typeValue == OutEventType.arpNoteOn.value;
  bool get isNoteOff =>
      typeValue == OutEventType.noteOff.value ||
      typeValue == OutEventType.arpNoteOff.value;
  bool get isArp =>
      typeValue == OutEventType.arpNoteOn.value ||
      typeValue == OutEventType.arpNoteOff.value;

  /// Velocity 0..1.
  double get velocity01 => velocity / 127.0;

  @override
  bool operator ==(Object other) =>
      other is OutEvent &&
      other.frame == frame &&
      other.tick == tick &&
      other.typeValue == typeValue &&
      other.part == part &&
      other.note == note &&
      other.velocity == velocity &&
      other.step == step &&
      other.reserved == reserved;

  @override
  int get hashCode =>
      Object.hash(frame, tick, typeValue, part, note, velocity, step, reserved);

  @override
  String toString() =>
      'OutEvent(${type?.name ?? typeValue} p$part n$note v$velocity '
      'step $step tick $tick @$frame)';
}

// ---------------------------------------------------------------------------
// Interfaces
// ---------------------------------------------------------------------------

/// Everything that can receive engine commands: the engines themselves and
/// [CommandRecorder]. Typed methods come from [EngineCommandEncoder]; all of
/// them end up in [send].
abstract interface class EngineCommands {
  /// Sends one encoded command. Throws [PulseEngineException] on errors
  /// ([PeResult.queueFull]: retry later, in order).
  void send(EngineCommand command);

  void setEditTarget(EditTarget target);
  void commitPending(CommitMode mode);
  void setPartParam(int part, PartParam param, double value);
  void setGlobalParam(GlobalParam param, double value);
  void setStep(
    int part,
    int step, {
    required bool on,
    List<int> notes = const <int>[],
    double velocity = 0.8,
    double gate = 0.5,
    int chance = 100,
    StepCondition condition = StepCondition.none,
    int micro = 0,
  });
  void setMotion(int part, PartParam param, int step, double? value);
  void clearMotion([int part = -1]);
  void setMfxMotion(int step, {bool? on, double? x, double? y});
  void clearMfxMotion();
  void clearPattern();
  void play();
  void stop();
  void noteOn(int part, int note, double velocity);
  void noteOff(int part, [int note = -1]);
  void allNotesOff();
  void setStepJump(Iterable<int> steps);
  void setSamplePoints(int slot, SamplePoints points);
  void freeSample(int slot);

  // ---- v3 ----
  void setFxParam(int slot, FxParam param, double value);
  void setFxMotion(int slot, int step, {bool? on, double? p1, double? p2});
  void clearFxMotion([int slot = -1]);
  void addTimedEvent(
    int tick,
    TimedEventType type, {
    int part = 0,
    int param = 0,
    double value = 0,
    double value2 = 0,
  });
  void clearTimedEvents();
  void pause();
  void resume();
  void rollHold(int part, bool on);
  void ribbon(
    int part, {
    required bool touching,
    double position = 0.5,
    double slider = 0.5,
    bool retrigger = true,
  });
  void pitchBend(int part, double semitones);
  void bpmScanStart([double seconds = 8]);
  void bpmScanCancel();
}

/// Implements the typed [EngineCommands] methods on top of [send].
mixin EngineCommandEncoder implements EngineCommands {
  @override
  void setEditTarget(EditTarget target) =>
      send(EngineCommand.setEditTarget(target));

  @override
  void commitPending(CommitMode mode) =>
      send(EngineCommand.commitPending(mode));

  @override
  void setPartParam(int part, PartParam param, double value) =>
      send(EngineCommand.setPartParam(part, param, value));

  @override
  void setGlobalParam(GlobalParam param, double value) =>
      send(EngineCommand.setGlobalParam(param, value));

  @override
  void setStep(
    int part,
    int step, {
    required bool on,
    List<int> notes = const <int>[],
    double velocity = 0.8,
    double gate = 0.5,
    int chance = 100,
    StepCondition condition = StepCondition.none,
    int micro = 0,
  }) => send(
    EngineCommand.setStep(
      part,
      step,
      on: on,
      notes: notes,
      velocity: velocity,
      gate: gate,
      chance: chance,
      condition: condition,
      micro: micro,
    ),
  );

  @override
  void setMotion(int part, PartParam param, int step, double? value) =>
      send(EngineCommand.setMotion(part, param, step, value));

  @override
  void clearMotion([int part = -1]) => send(EngineCommand.clearMotion(part));

  @override
  void setMfxMotion(int step, {bool? on, double? x, double? y}) =>
      send(EngineCommand.setMfxMotion(step, on: on, x: x, y: y));

  @override
  void clearMfxMotion() => send(EngineCommand.clearMfxMotion());

  @override
  void clearPattern() => send(EngineCommand.clearPattern());

  @override
  void play() => send(EngineCommand.play());

  @override
  void stop() => send(EngineCommand.stop());

  @override
  void noteOn(int part, int note, double velocity) =>
      send(EngineCommand.noteOn(part, note, velocity));

  @override
  void noteOff(int part, [int note = -1]) =>
      send(EngineCommand.noteOff(part, note));

  @override
  void allNotesOff() => send(EngineCommand.allNotesOff());

  @override
  void setStepJump(Iterable<int> steps) =>
      send(EngineCommand.setStepJump(steps));

  @override
  void setSamplePoints(int slot, SamplePoints points) =>
      send(EngineCommand.setSamplePoints(slot, points));

  @override
  void freeSample(int slot) => send(EngineCommand.freeSample(slot));

  @override
  void setFxParam(int slot, FxParam param, double value) =>
      send(EngineCommand.setFxParam(slot, param, value));

  @override
  void setFxMotion(int slot, int step, {bool? on, double? p1, double? p2}) =>
      send(EngineCommand.setFxMotion(slot, step, on: on, p1: p1, p2: p2));

  @override
  void clearFxMotion([int slot = -1]) =>
      send(EngineCommand.clearFxMotion(slot));

  @override
  void addTimedEvent(
    int tick,
    TimedEventType type, {
    int part = 0,
    int param = 0,
    double value = 0,
    double value2 = 0,
  }) => send(
    EngineCommand.addTimedEvent(
      tick,
      type,
      part: part,
      param: param,
      value: value,
      value2: value2,
    ),
  );

  @override
  void clearTimedEvents() => send(EngineCommand.clearTimedEvents());

  @override
  void pause() => send(EngineCommand.pause());

  @override
  void resume() => send(EngineCommand.resume());

  @override
  void rollHold(int part, bool on) => send(EngineCommand.rollHold(part, on));

  @override
  void ribbon(
    int part, {
    required bool touching,
    double position = 0.5,
    double slider = 0.5,
    bool retrigger = true,
  }) => send(
    EngineCommand.ribbon(
      part,
      touching: touching,
      position: position,
      slider: slider,
      retrigger: retrigger,
    ),
  );

  @override
  void pitchBend(int part, double semitones) =>
      send(EngineCommand.pitchBend(part, semitones));

  @override
  void bpmScanStart([double seconds = 8]) =>
      send(EngineCommand.bpmScanStart(seconds));

  @override
  void bpmScanCancel() => send(EngineCommand.bpmScanCancel());
}

/// Collects commands instead of executing them (offline render jobs, tests).
final class CommandRecorder with EngineCommandEncoder {
  final List<EngineCommand> commands = <EngineCommand>[];

  @override
  void send(EngineCommand command) => commands.add(command);
}

/// The engine API the app talks to (ABI v3).
///
/// Implemented by `PulseEngine` (native, FFI), `WebPulseEngine` (browser:
/// WebAssembly in an AudioWorklet via `window.pulsebox`) and
/// `FakeAudioEngine` (pure Dart, tests / silent mode). Use
/// `createAudioEngine()` to get the right one for the platform.
///
/// Commands ([EngineCommands]) are cheap and non-blocking. Readouts are
/// cheap; call [poll] once per UI frame before reading them (the web engine
/// snapshots the worklet state there; native reads atomics directly).
abstract interface class AudioEngine implements EngineCommands {
  AudioBackend get backend;

  /// Whether the output device is running (sound can be heard).
  bool get producesSound;

  /// Output sample rate (0 when unknown).
  int get sampleRate;

  /// Engine name tables. Native: always available. Web: after `init()`
  /// ([createAudioEngine] awaits it). Fake: [EngineTables.fallback].
  EngineTables get tables;

  // ---- device ----

  /// Opens and starts the output (idempotent). On the web the browser may
  /// keep the output suspended until [AudioUnlockable.resume] is called from
  /// a user gesture.
  Future<void> start();

  /// Whether the audio input (mic/line) is open.
  bool get inputEnabled;

  /// Opens the audio input (sampling, audio-in oscillator, thru). Native
  /// reopens the device in duplex mode; web calls `getUserMedia`. Throws
  /// [PulseEngineException] ([PeResult.device]) when denied/unavailable.
  Future<void> enableInput();

  // ---- readouts ----

  /// Refreshes the readout snapshot. Call once per frame before reading.
  void poll();

  bool get isPlaying;

  /// Step currently sounding, -1 when stopped.
  int get currentStep;

  /// Completed pattern loops since the last play.
  int get loopCount;

  /// True while a `commitPending(atLoopEnd)` waits for the loop end.
  bool get isCommitPending;

  /// Decaying peak level of a part, 0..1.
  double partLevel(int part);
  double get masterLevel;
  double get inputLevel;

  /// Effective (motion-applied) value of a motion-capable part param; NaN
  /// when unknown. [part] 0..17 (accent parts: [PartParam.level]).
  double liveParam(int part, PartParam param);

  // ---- v3 readouts ----

  /// Stopped / playing / paused ([isPlaying] is false while paused).
  TransportState get transportState;

  /// Loop-relative tick ([PeConst.ppqn] per quarter), -1 when stopped
  /// (paused: the paused position).
  int get currentTick;

  /// Effective (motion-applied) value of FX [slot]'s [param]; slots
  /// 0..[PeConst.fxSlotsMax]-1. Web: slots >= 3 and [FxParam.input] come
  /// from watch pseudo-pairs (NaN until the first readout).
  double liveFx(int slot, FxParam param);

  /// Pops the engine's output events since the last call (oldest first).
  /// Call once per frame from one place (the session tick).
  List<OutEvent> pollEvents();

  /// Output-event FIFO overflows since create.
  int get droppedEvents;

  BpmScanState get bpmScanState;

  /// Detected BPM (70..180), NaN if none.
  double get bpmScanResult;

  /// 0..1.
  double get bpmScanConfidence;

  // ---- v3 ROM ----

  /// Generates Pulse ROM waves [first, first+count) (native: synchronously,
  /// web: in the worklet, chunked). Returns the number published.
  Future<int> generateRom(int first, int count);

  /// Whether ROM wave [index] is generated.
  bool romReady(int index);

  /// Whether [renderOffline] honours [OfflineRenderJob.schedule]
  /// (host-driven song render). False on the web: render segments
  /// separately there.
  bool get supportsScheduledRender;

  /// Effective value of [GlobalParam.mfxOn], [GlobalParam.mfxX] or
  /// [GlobalParam.mfxY]; NaN when unknown.
  double liveGlobal(GlobalParam param);

  int get captureFrames;
  CaptureState get captureState;
  int get framesRendered;
  int get droppedCommands;

  // ---- samples / capture ----

  /// Loads [buffer] into sample [slot] and sets [points]. Throws
  /// [PulseEngineException] ([PeResult.noMemory] / [PeResult.invalidArg]).
  Future<void> loadSample(int slot, SampleBuffer buffer, SamplePoints points);

  /// Starts sampling ([CaptureSource.input]) or resampling the master output
  /// ([CaptureSource.resample]), up to [maxFrames] frames.
  void startCapture(
    CaptureSource source, {
    int channels = 2,
    required int maxFrames,
  });

  /// Stops the capture and returns the recorded audio (null if nothing was
  /// captured).
  Future<SampleBuffer?> stopCapture();

  /// Frees sample buffers retired by the audio thread (call ~1 Hz).
  void collectGarbage();

  // ---- offline ----

  /// Renders [job] on a separate headless engine (the live engine is not
  /// affected) and returns interleaved samples (`job.frames * job.channels`
  /// floats: stereo, or main L/R + aux L/R). [onProgress] receives 0..1
  /// where supported. A job with a [OfflineRenderJob.schedule] throws
  /// [UnsupportedError] when [supportsScheduledRender] is false.
  Future<Float32List> renderOffline(
    OfflineRenderJob job, {
    void Function(double progress)? onProgress,
  });

  /// Releases all resources. The engine must not be used afterwards.
  void dispose();
}

/// Thrown when the engine returns an error code.
final class PulseEngineException implements Exception {
  PulseEngineException(this.operation, this.code, [this.detail]);

  /// The C function / bridge member that failed, e.g. `pe_start_audio`.
  final String operation;

  /// Raw result code.
  final int code;

  final String? detail;

  PeResult? get result => PeResult.fromValue(code);

  bool get isQueueFull => code == PeResult.queueFull.value;

  @override
  String toString() {
    final name = result?.name ?? 'unknown';
    final extra = detail == null ? '' : ': $detail';
    return 'PulseEngineException($operation -> $code/$name$extra)';
  }
}

/// Optional engine capabilities of the wire formats (docs/PERFORMANCE.md).
/// Check with `engine is EngineWire`.
abstract interface class EngineWire {
  /// Whether [EngineCommand.loadPatternBlob] is applied natively (one call
  /// per pattern push). When false, push patterns as commands.
  bool get supportsPatternBlobs;

  /// Transport used for commands: `'sab'`, `'postMessage'`, `'legacy'`
  /// (web without wire), `'ffi'`, `'fake'`.
  String get transportName;

  /// Bytes handed to the transport since create (0 if not measured).
  int get bytesSent;

  /// Latest readout block (W3), or null when the engine has none.
  ReadoutBlock? get readout;
}
