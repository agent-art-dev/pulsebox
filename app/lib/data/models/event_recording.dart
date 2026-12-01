import 'package:flutter/foundation.dart';

import 'json_utils.dart';

/// Kinds of performance events captured by the event recorder.
enum PerfEventType {
  /// `[patternIndex]` – pattern selected (switch at loop end while playing).
  pattern,

  /// `[]`
  play,

  /// `[]`
  stop,

  /// `[part, note, velocity]`
  noteOn,

  /// `[part, note]`
  noteOff,

  /// `[part, paramId, value]` – part knob (engine units).
  partParam,

  /// `[paramId, value]` – performance global (MFX on/X/Y, arp...).
  globalParam,

  /// `[bpm]`
  tempo,

  /// `[part, muted 0/1]`
  mute,

  /// `[step, step, ...]` held step-jump steps.
  stepJump,

  // ---- v3 ----

  /// `[part, touching 0/1, position, slider]` – ribbon arpeggiator.
  ribbon,

  /// `[slot, fxParamId, value]` – FX slot parameter (incl. ON).
  fxParam,

  /// `[part, on 0/1]` – manual roll.
  rollHold,

  /// `[part, semitones]` – pitch bend.
  pitchBend,

  /// `[semitones]` – live transpose.
  transpose,
}

/// One timestamped performance event.
@immutable
final class PerfEvent {
  const PerfEvent(this.timeMs, this.type, [this.args = const <num>[]]);

  /// Milliseconds since the start of the recording.
  final int timeMs;
  final PerfEventType type;
  final List<num> args;

  int intArg(int i, [int fallback = 0]) =>
      i < args.length ? args[i].round() : fallback;
  double doubleArg(int i, [double fallback = 0]) =>
      i < args.length ? args[i].toDouble() : fallback;

  PerfEvent shifted(int deltaMs) => PerfEvent(timeMs + deltaMs, type, args);

  /// `[timeMs, "type", ...args]`
  List<Object?> toJson() => <Object?>[
    timeMs,
    type.name,
    for (final a in args) a is double ? round4(a) : a,
  ];

  static PerfEvent? tryFromJson(Object? raw) {
    final l = asJsonList(raw);
    if (l.length < 2) return null;
    final t = asInt(l[0]);
    final name = l[1];
    if (t == null || name is! String) return null;
    PerfEventType? type;
    for (final v in PerfEventType.values) {
      if (v.name == name) type = v;
    }
    if (type == null) return null;
    return PerfEvent(t, type, <num>[
      for (final a in l.skip(2))
        if (a is num) a,
    ]);
  }

  @override
  bool operator ==(Object other) =>
      other is PerfEvent &&
      other.timeMs == timeMs &&
      other.type == type &&
      listEquals(other.args, args);

  @override
  int get hashCode => Object.hash(timeMs, type, Object.hashAll(args));

  @override
  String toString() => 'PerfEvent($timeMs ms, ${type.name}, $args)';
}

/// A recorded performance (event recorder).
@immutable
final class EventRecording {
  EventRecording({
    required this.name,
    required this.createdAtMs,
    required List<PerfEvent> events,
    int? lengthMs,
  }) : events = List<PerfEvent>.unmodifiable(events),
       lengthMs = lengthMs ?? (events.isEmpty ? 0 : events.last.timeMs);

  final String name;

  /// Creation time, ms since epoch.
  final int createdAtMs;

  /// Sorted by [PerfEvent.timeMs].
  final List<PerfEvent> events;
  final int lengthMs;

  Duration get length => Duration(milliseconds: lengthMs);

  EventRecording copyWith({String? name}) => EventRecording(
    name: name ?? this.name,
    createdAtMs: createdAtMs,
    events: events,
    lengthMs: lengthMs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'createdAt': createdAtMs,
    'lengthMs': lengthMs,
    'events': <Object?>[for (final e in events) e.toJson()],
  };

  factory EventRecording.fromJson(Map<String, Object?> json) {
    final parsed = <PerfEvent>[
      for (final e in asJsonList(json['events']))
        if (PerfEvent.tryFromJson(e) != null) PerfEvent.tryFromJson(e)!,
    ];
    // Stable sort by time (external files may be unordered).
    final indexed = <(int, PerfEvent)>[
      for (var i = 0; i < parsed.length; i++) (i, parsed[i]),
    ]..sort((a, b) {
        final c = a.$2.timeMs.compareTo(b.$2.timeMs);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    final events = <PerfEvent>[for (final e in indexed) e.$2];
    return EventRecording(
      name: readString(json, 'name', 'REC'),
      createdAtMs: readInt(json, 'createdAt', 0),
      events: events,
      lengthMs: readNullableInt(json, 'lengthMs', min: 0),
    );
  }
}
