import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'json_utils.dart';

/// Types of song events (schema v3). Arguments ([SongEvent.args]):
///
/// | type      | args                                    | engine event |
/// |-----------|-----------------------------------------|--------------|
/// | `pad`     | `[part, note, velocity]` (vel 0 = off)  | note on/off  |
/// | `note`    | `[part, note, velocity]` (vel 0 = off)  | note on/off  |
/// | `ribbon`  | `[part, touching 0/1, position, slider]`| ribbon       |
/// | `param`   | `[part, paramId, value]`                | part param   |
/// | `fxParam` | `[slot, fxParamId, value]`              | fx param     |
/// | `mute`    | `[part, muted 0/1]`                     | mute         |
/// | `tempo`   | `[bpm]`                                 | global bpm   |
/// | `rollHold`| `[part, on 0/1]`                        | roll hold    |
/// | `bend`    | `[part, semitones]`                     | pitch bend   |
///
/// `pad` = trigger pads of drum parts, `note` = keyboard/chord notes of the
/// other parts.
enum SongEventType {
  pad(SongEventGroup.pads),
  note(SongEventGroup.notes),
  ribbon(SongEventGroup.arp),
  param(SongEventGroup.knobs),
  fxParam(SongEventGroup.knobs),
  mute(SongEventGroup.mutes),
  tempo(SongEventGroup.tempo),
  rollHold(SongEventGroup.pads),
  bend(SongEventGroup.notes);

  const SongEventType(this.group);

  /// Overdub / erase group (one of the six recordable categories).
  final SongEventGroup group;

  static SongEventType? byName(String name) {
    for (final t in values) {
      if (t.name == name) return t;
    }
    return null;
  }
}

/// The six recordable event categories: overdub replaces only events of the
/// same group in the recorded range; erase works per group.
enum SongEventGroup { pads, notes, arp, knobs, mutes, tempo }

/// One recorded song event at [tick] (PPQN [PeConst.ppqn], loop-relative,
/// unswung grid of the played steps) of song position [pos].
@immutable
final class SongEvent {
  const SongEvent(this.pos, this.tick, this.type, [this.args = const <num>[]]);

  final int pos;
  final int tick;
  final SongEventType type;
  final List<num> args;

  int intArg(int i, [int fallback = 0]) =>
      i < args.length ? args[i].round() : fallback;
  double doubleArg(int i, [double fallback = 0]) =>
      i < args.length ? args[i].toDouble() : fallback;

  /// Song-wide ordering key.
  int compareTo(SongEvent o) {
    final c = pos.compareTo(o.pos);
    return c != 0 ? c : tick.compareTo(o.tick);
  }

  SongEvent withPos(int p) => SongEvent(p, tick, type, args);

  /// Appends the matching `pe_add_timed_event` to [sink] (its edit target).
  /// Notes are stored untransposed: the position's note offset is applied
  /// by the engine (PE_G_TRANSPOSE, synth-kind parts only).
  void pushTo(EngineCommands sink) {
    switch (type) {
      case SongEventType.pad:
      case SongEventType.note:
        final vel = doubleArg(2);
        if (vel > 0) {
          sink.addTimedEvent(
            tick,
            TimedEventType.noteOn,
            part: intArg(0),
            param: intArg(1),
            value: vel,
          );
        } else {
          sink.addTimedEvent(
            tick,
            TimedEventType.noteOff,
            part: intArg(0),
            param: intArg(1),
          );
        }
      case SongEventType.ribbon:
        sink.addTimedEvent(
          tick,
          TimedEventType.ribbon,
          part: intArg(0),
          param: intArg(1) != 0 ? 1 : 0,
          value: doubleArg(2),
          value2: doubleArg(3),
        );
      case SongEventType.param:
        sink.addTimedEvent(
          tick,
          TimedEventType.partParam,
          part: intArg(0),
          param: intArg(1),
          value: doubleArg(2),
        );
      case SongEventType.fxParam:
        sink.addTimedEvent(
          tick,
          TimedEventType.fxParam,
          part: intArg(0),
          param: intArg(1),
          value: doubleArg(2),
        );
      case SongEventType.mute:
        sink.addTimedEvent(
          tick,
          TimedEventType.mute,
          part: intArg(0),
          value: intArg(1) != 0 ? 1 : 0,
        );
      case SongEventType.tempo:
        sink.addTimedEvent(
          tick,
          TimedEventType.globalParam,
          param: GlobalParam.bpm.value,
          value: GlobalParam.bpm.clamp(doubleArg(0, 120)),
        );
      case SongEventType.rollHold:
        sink.addTimedEvent(
          tick,
          TimedEventType.rollHold,
          part: intArg(0),
          value: intArg(1) != 0 ? 1 : 0,
        );
      case SongEventType.bend:
        sink.addTimedEvent(
          tick,
          TimedEventType.pitchBend,
          part: intArg(0),
          value: doubleArg(1).clamp(-12.0, 12.0).toDouble(),
        );
    }
  }

  /// `[pos, tick, "type", ...args]`.
  List<Object?> toJson() => <Object?>[
    pos,
    tick,
    type.name,
    for (final a in args) a is double ? round4(a) : a,
  ];

  static SongEvent? tryFromJson(Object? raw) {
    final l = asJsonList(raw);
    if (l.length < 3) return null;
    final pos = asInt(l[0]);
    final tick = asInt(l[1]);
    final name = l[2];
    if (pos == null || tick == null || name is! String) return null;
    final type = SongEventType.byName(name);
    if (type == null || pos < 0 || tick < 0) return null;
    return SongEvent(pos, tick, type, <num>[
      for (final a in l.skip(3))
        if (a is num && a.isFinite) a,
    ]);
  }

  @override
  bool operator ==(Object other) =>
      other is SongEvent &&
      other.pos == pos &&
      other.tick == tick &&
      other.type == type &&
      listEquals(other.args, args);

  @override
  int get hashCode => Object.hash(pos, tick, type, Object.hashAll(args));

  @override
  String toString() => 'SongEvent(#$pos @$tick ${type.name} $args)';
}

/// One position of a song: which pattern plays, with which note offset,
/// tempo override and mute state.
///
/// **Blocks (UX v5):** the UI shows a song as a playlist of blocks
/// (pattern × repeats). A block is a run of consecutive positions: its first
/// position has [repeat] = false, every following position of the block has
/// [repeat] = true and the same pattern / note offset / tempo / mutes
/// ([samePlayback]). Playback is unaffected: every position still plays one
/// loop. [Song] normalises the flag (a `repeat` position that differs from
/// its predecessor starts a new block).
@immutable
final class SongPosition {
  const SongPosition({
    required this.pattern,
    this.noteOffset = 0,
    this.bpm,
    this.mutes,
    this.repeat = false,
  });

  /// Pattern index 0..255.
  final int pattern;

  /// Semitones −24..24 for synth-kind parts (stored pattern unchanged).
  final int noteOffset;

  /// Tempo for this position (null = the pattern's tempo). Ignored when the
  /// song's tempo lock is on.
  final double? bpm;

  /// Mute state as a 16-bit mask (bit n = part n muted), null = the
  /// pattern's stored mutes. Ignored while the song's mute hold is on.
  final int? mutes;

  /// True = repetition of the previous position (same block in the UI).
  final bool repeat;

  bool isMuted(int part) => mutes != null && (mutes! >> part) & 1 == 1;

  /// Mute list for [PushOverrides], or null.
  List<bool>? get muteList => mutes == null
      ? null
      : <bool>[for (var p = 0; p < PeConst.numParts; p++) isMuted(p)];

  /// Same audible content as [o] (pattern, note offset, tempo, mutes).
  bool samePlayback(SongPosition o) =>
      o.pattern == pattern &&
      o.noteOffset == noteOffset &&
      o.bpm == bpm &&
      o.mutes == mutes;

  static const Object _keep = Object();

  SongPosition copyWith({
    int? pattern,
    int? noteOffset,
    Object? bpm = _keep,
    Object? mutes = _keep,
    bool? repeat,
  }) => SongPosition(
    pattern: (pattern ?? this.pattern).clamp(0, 255).toInt(),
    noteOffset: (noteOffset ?? this.noteOffset).clamp(-24, 24).toInt(),
    bpm: identical(bpm, _keep)
        ? this.bpm
        : (bpm == null ? null : GlobalParam.bpm.clamp((bpm as num).toDouble())),
    mutes: identical(mutes, _keep) ? this.mutes : mutes as int?,
    repeat: repeat ?? this.repeat,
  );

  /// Mask from a mute list.
  static int maskOf(List<bool> mutes) {
    var m = 0;
    for (var p = 0; p < mutes.length && p < PeConst.numParts; p++) {
      if (mutes[p]) m |= 1 << p;
    }
    return m;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'pattern': pattern,
    if (noteOffset != 0) 'noteOffset': noteOffset,
    if (bpm != null) 'bpm': round4(bpm!),
    if (mutes != null) 'mutes': mutes,
    if (repeat) 'repeat': true,
  };

  factory SongPosition.fromJson(Map<String, Object?> json) => SongPosition(
    pattern: readInt(json, 'pattern', 0, min: 0, max: 255),
    noteOffset: readInt(json, 'noteOffset', 0, min: -24, max: 24),
    bpm: json['bpm'] is num
        ? readDouble(json, 'bpm', 120, min: 20, max: 300)
        : null,
    mutes: readNullableInt(json, 'mutes', min: 0, max: 0xFFFF),
    repeat: readBool(json, 'repeat', false),
  );

  @override
  bool operator ==(Object other) =>
      other is SongPosition &&
      other.pattern == pattern &&
      other.noteOffset == noteOffset &&
      other.bpm == bpm &&
      other.mutes == mutes &&
      other.repeat == repeat;

  @override
  int get hashCode => Object.hash(pattern, noteOffset, bpm, mutes, repeat);

  @override
  String toString() =>
      'SongPosition($pattern${noteOffset == 0 ? '' : ' $noteOffset st'}'
      '${repeat ? ' repeat' : ''})';
}

/// One block of a song (UX v5 playlist entry): [repeats] consecutive
/// positions starting at [start] that play [position]'s pattern.
@immutable
final class SongBlock {
  const SongBlock({
    required this.index,
    required this.start,
    required this.repeats,
    required this.position,
  });

  /// Block number (0-based) in the song.
  final int index;

  /// First position of the block.
  final int start;

  /// Number of positions (= loops) of the block, ≥ 1.
  final int repeats;

  /// Settings of the block (its first position; [SongPosition.repeat] false).
  final SongPosition position;

  /// Position after the block (exclusive).
  int get end => start + repeats;
  int get pattern => position.pattern;
  bool contains(int pos) => pos >= start && pos < end;

  @override
  bool operator ==(Object other) =>
      other is SongBlock &&
      other.index == index &&
      other.start == start &&
      other.repeats == repeats &&
      other.position == position;

  @override
  int get hashCode => Object.hash(index, start, repeats, position);

  @override
  String toString() => 'SongBlock(#$index @$start ${position.pattern} x$repeats)';
}

/// A song (v3): up to [maxPositions] positions plus up to [maxEvents]
/// recorded events.
@immutable
final class Song {
  Song({
    this.name = 'SONG',
    double bpm = 120,
    this.tempoLock = false,
    this.muteHold = false,
    int? nextSong,
    List<SongPosition>? positions,
    List<SongEvent>? events,
  }) : bpm = GlobalParam.bpm.clamp(bpm),
       nextSong = (nextSong == null || nextSong < 0 || nextSong >= 64)
           ? null
           : nextSong,
       positions = List<SongPosition>.unmodifiable(
         _normalizedBlocks(positions),
       ),
       events = List<SongEvent>.unmodifiable(_sorted(events, positions?.length));

  static const int maxPositions = 256;
  static const int maxEvents = 20000;
  static const int maxNameLength = 16;

  static final Song empty = Song();

  /// At most [maxPositions]; clears [SongPosition.repeat] where a position
  /// does not repeat its predecessor (first position, other content).
  static List<SongPosition> _normalizedBlocks(List<SongPosition>? positions) {
    if (positions == null || positions.isEmpty) return const <SongPosition>[];
    final src = positions.length > maxPositions
        ? positions.sublist(0, maxPositions)
        : positions;
    List<SongPosition>? out;
    for (var i = 0; i < src.length; i++) {
      final p = src[i];
      if (!p.repeat) continue;
      if (i > 0 && p.samePlayback(src[i - 1])) continue;
      (out ??= List<SongPosition>.of(src))[i] = p.copyWith(repeat: false);
    }
    return out ?? src;
  }

  /// Legacy grouping (songs written before blocks existed, agent JSON
  /// without `blocks`): a position equal to its predecessor
  /// ([SongPosition.samePlayback]) becomes a repeat of it.
  static List<SongPosition> groupRepeats(List<SongPosition> positions) => <SongPosition>[
    for (var i = 0; i < positions.length; i++)
      positions[i].copyWith(
        repeat: i > 0 && positions[i].samePlayback(positions[i - 1]),
      ),
  ];

  static List<SongEvent> _sorted(List<SongEvent>? events, int? positionCount) {
    if (events == null || events.isEmpty) return const <SongEvent>[];
    final limit = (positionCount ?? maxPositions).clamp(0, maxPositions);
    final indexed = <(int, SongEvent)>[
      for (var i = 0; i < events.length; i++)
        if (events[i].pos < limit) (i, events[i]),
    ]..sort((a, b) {
        final c = a.$2.compareTo(b.$2);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return <SongEvent>[
      for (final e in indexed.take(maxEvents)) e.$2,
    ];
  }

  final String name;

  /// Song tempo (used while [tempoLock] is on, and as the start tempo).
  final double bpm;

  /// When on, every position plays at [bpm] (pattern / position tempos are
  /// ignored; tempo events still apply).
  final bool tempoLock;

  /// When on, live mutes are kept across positions (position and pattern
  /// mute states are ignored).
  final bool muteHold;

  /// Song (0..63) that starts after the last position; null = stop.
  final int? nextSong;

  final List<SongPosition> positions;

  /// Sorted by (pos, tick), stable.
  final List<SongEvent> events;

  bool get isEmpty => positions.isEmpty;

  /// Never edited (written as `null` in project JSON).
  bool get isDefault =>
      positions.isEmpty &&
      events.isEmpty &&
      name == 'SONG' &&
      bpm == 120 &&
      !tempoLock &&
      !muteHold &&
      nextSong == null;
  int get length => positions.length;

  /// The song as a playlist of blocks (pattern × repeats), in order.
  late final List<SongBlock> blocks = _computeBlocks();

  List<SongBlock> _computeBlocks() {
    final out = <SongBlock>[];
    var i = 0;
    while (i < positions.length) {
      var n = 1;
      while (i + n < positions.length && positions[i + n].repeat) {
        n++;
      }
      out.add(SongBlock(index: out.length, start: i, repeats: n, position: positions[i]));
      i += n;
    }
    return List<SongBlock>.unmodifiable(out);
  }

  /// Block containing position [pos] (-1 when out of range).
  int blockIndexOf(int pos) {
    if (pos < 0 || pos >= positions.length) return -1;
    for (final b in blocks) {
      if (b.contains(pos)) return b.index;
    }
    return -1;
  }

  /// Events of position [pos] (in tick order).
  Iterable<SongEvent> eventsAt(int pos) => events.where((e) => e.pos == pos);

  Song copyWith({
    String? name,
    double? bpm,
    bool? tempoLock,
    bool? muteHold,
    Object? nextSong = _keep,
    List<SongPosition>? positions,
    List<SongEvent>? events,
  }) => Song(
    name: name ?? this.name,
    bpm: bpm ?? this.bpm,
    tempoLock: tempoLock ?? this.tempoLock,
    muteHold: muteHold ?? this.muteHold,
    nextSong: identical(nextSong, _keep) ? this.nextSong : nextSong as int?,
    positions: positions ?? this.positions,
    events: events ?? this.events,
  );

  static const Object _keep = Object();

  // ---- position editing ----

  Song withPosition(int index, SongPosition p) {
    final next = List<SongPosition>.of(positions)..[index] = p;
    return copyWith(positions: next);
  }

  /// Inserts [p] at [index] (default: a copy of the position at [index], or
  /// of the last one when appending); events of later positions move along.
  Song insertPosition(int index, [SongPosition? p]) {
    if (positions.length >= maxPositions) return this;
    final i = index.clamp(0, positions.length).toInt();
    final value =
        p ??
        (positions.isEmpty
            ? const SongPosition(pattern: 0)
            : positions[i < positions.length ? i : positions.length - 1]);
    final next = List<SongPosition>.of(positions)..insert(i, value);
    return copyWith(
      positions: next,
      events: <SongEvent>[
        for (final e in events) e.pos >= i ? e.withPos(e.pos + 1) : e,
      ],
    );
  }

  Song appendPosition(SongPosition p) => insertPosition(positions.length, p);

  /// Deletes position [index] together with its events.
  Song deletePosition(int index) {
    if (index < 0 || index >= positions.length) return this;
    final next = List<SongPosition>.of(positions)..removeAt(index);
    return copyWith(
      positions: next,
      events: <SongEvent>[
        for (final e in events)
          if (e.pos != index) e.pos > index ? e.withPos(e.pos - 1) : e,
      ],
    );
  }

  /// Moves position [from] to [to] (events move with it).
  Song movePosition(int from, int to) {
    if (from < 0 || from >= positions.length) return this;
    final t = to.clamp(0, positions.length - 1).toInt();
    if (t == from) return this;
    final next = List<SongPosition>.of(positions);
    final p = next.removeAt(from);
    next.insert(t, p);
    int map(int pos) {
      if (pos == from) return t;
      if (from < t && pos > from && pos <= t) return pos - 1;
      if (from > t && pos >= t && pos < from) return pos + 1;
      return pos;
    }

    return copyWith(
      positions: next,
      events: <SongEvent>[for (final e in events) e.withPos(map(e.pos))],
    );
  }

  // ---- block editing (UX v5 playlist) ----

  /// Rebuilds the positions from [entries] (new order). Each entry carries
  /// the old position whose events move along with it (null = none; an old
  /// position used twice has its events copied, one not used loses them).
  Song _rebuilt(List<(SongPosition, int?)> entries) {
    final byPos = <int, List<SongEvent>>{};
    for (final e in events) {
      (byPos[e.pos] ??= <SongEvent>[]).add(e);
    }
    final next = <SongEvent>[];
    for (var i = 0; i < entries.length; i++) {
      final src = entries[i].$2;
      final list = src == null ? null : byPos[src];
      if (list == null) continue;
      for (final e in list) {
        next.add(e.withPos(i));
      }
    }
    return copyWith(
      positions: <SongPosition>[for (final e in entries) e.$1],
      events: next,
    );
  }

  List<(SongPosition, int?)> _entries() => <(SongPosition, int?)>[
    for (var i = 0; i < positions.length; i++) (positions[i], i),
  ];

  /// Inserts a block playing [p] [repeats] times before block [block]
  /// (appends when [block] ≥ the block count). No-op when full.
  Song insertBlock(int block, SongPosition p, {int repeats = 1}) {
    final free = maxPositions - positions.length;
    if (free <= 0) return this;
    final n = repeats.clamp(1, free).toInt();
    final at = block < 0
        ? 0
        : (block >= blocks.length ? positions.length : blocks[block].start);
    final first = p.copyWith(repeat: false);
    final e = _entries()
      ..insertAll(at, <(SongPosition, int?)>[
        for (var k = 0; k < n; k++) (k == 0 ? first : first.copyWith(repeat: true), null),
      ]);
    return _rebuilt(e);
  }

  /// Appends a block playing [p] [repeats] times.
  Song appendBlock(SongPosition p, {int repeats = 1}) =>
      insertBlock(blocks.length, p, repeats: repeats);

  /// Sets the repeats of [block] (1.., limited by [maxPositions]). Added
  /// repeats carry no events; removed ones lose theirs.
  Song withBlockRepeats(int block, int repeats) {
    if (block < 0 || block >= blocks.length) return this;
    final b = blocks[block];
    final target = repeats
        .clamp(1, b.repeats + maxPositions - positions.length)
        .toInt();
    if (target == b.repeats) return this;
    final e = _entries();
    if (target > b.repeats) {
      final rep = b.position.copyWith(repeat: true);
      e.insertAll(b.end, <(SongPosition, int?)>[
        for (var k = b.repeats; k < target; k++) (rep, null),
      ]);
    } else {
      e.removeRange(b.start + target, b.end);
    }
    return _rebuilt(e);
  }

  /// Deletes [block] with its events.
  Song deleteBlock(int block) {
    if (block < 0 || block >= blocks.length) return this;
    final b = blocks[block];
    return _rebuilt(_entries()..removeRange(b.start, b.end));
  }

  /// Moves [from] so that it becomes block [to] (events move along).
  Song moveBlock(int from, int to) {
    final bs = blocks;
    if (from < 0 || from >= bs.length) return this;
    final t = to.clamp(0, bs.length - 1).toInt();
    if (t == from) return this;
    final groups = <List<(SongPosition, int?)>>[
      for (final b in bs)
        <(SongPosition, int?)>[
          for (var i = b.start; i < b.end; i++) (positions[i], i),
        ],
    ];
    final moved = groups.removeAt(from);
    groups.insert(t, moved);
    return _rebuilt(<(SongPosition, int?)>[for (final g in groups) ...g]);
  }

  /// Inserts a copy of [block] (with its events) right after it, as its own
  /// block. No-op when it does not fit.
  Song duplicateBlock(int block) {
    if (block < 0 || block >= blocks.length) return this;
    final b = blocks[block];
    if (positions.length + b.repeats > maxPositions) return this;
    final copy = <(SongPosition, int?)>[
      for (var i = b.start; i < b.end; i++) (positions[i], i),
    ];
    return _rebuilt(_entries()..insertAll(b.end, copy));
  }

  /// Applies [f] to every position of [block] (pattern, note offset, tempo,
  /// mutes; the repeat flags are kept).
  Song updateBlock(int block, SongPosition Function(SongPosition) f) {
    if (block < 0 || block >= blocks.length) return this;
    final b = blocks[block];
    final next = List<SongPosition>.of(positions);
    for (var i = b.start; i < b.end; i++) {
      next[i] = f(positions[i]).copyWith(repeat: i != b.start);
    }
    return copyWith(positions: next);
  }

  /// Positions, events, name and settings cleared (classic "Clear Song").
  Song cleared() => Song(name: name);

  // ---- events ----

  /// Removes events of [groups] (all when null) in the range
  /// `[fromPos:fromTick, toPos:toTick)` (song order).
  Song withEventsErased({
    Set<SongEventGroup>? groups,
    int fromPos = 0,
    int fromTick = 0,
    int? toPos,
    int toTick = 0,
  }) {
    final end = toPos ?? positions.length;
    bool inRange(SongEvent e) {
      final afterStart = e.pos > fromPos || (e.pos == fromPos && e.tick >= fromTick);
      final beforeEnd = e.pos < end || (e.pos == end && e.tick < toTick);
      return afterStart && beforeEnd;
    }

    return copyWith(
      events: <SongEvent>[
        for (final e in events)
          if (!(inRange(e) && (groups == null || groups.contains(e.type.group))))
            e,
      ],
    );
  }

  /// Overdub: replaces the events of the groups present in [recorded] (or
  /// [groups]) inside the recorded range by [recorded].
  Song withOverdub(
    List<SongEvent> recorded, {
    required int fromPos,
    required int fromTick,
    required int toPos,
    required int toTick,
    Set<SongEventGroup>? groups,
  }) {
    final g = groups ?? <SongEventGroup>{for (final e in recorded) e.type.group};
    final erased = withEventsErased(
      groups: g,
      fromPos: fromPos,
      fromTick: fromTick,
      toPos: toPos,
      toTick: toTick,
    );
    return erased.copyWith(events: <SongEvent>[...erased.events, ...recorded]);
  }

  // ---- JSON ----

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'bpm': round4(bpm),
    'tempoLock': tempoLock,
    'muteHold': muteHold,
    'nextSong': nextSong,
    // Positions carry explicit block flags (`repeat`); readers without
    // this marker group equal neighbours (legacy).
    'blocks': true,
    'positions': <Object?>[for (final p in positions) p.toJson()],
    if (events.isNotEmpty) 'events': <Object?>[for (final e in events) e.toJson()],
  };

  factory Song.fromJson(Map<String, Object?> json) {
    final read = <SongPosition>[
      for (final p in asJsonList(json['positions']))
        SongPosition.fromJson(asJsonMap(p)),
    ];
    // Migration: songs written before blocks (no `blocks` marker) group
    // equal consecutive positions into one block (playback unchanged).
    final positions = json['blocks'] == true ? read : groupRepeats(read);
    final name = readString(json, 'name', 'SONG');
    return Song(
      name: name.length > maxNameLength ? name.substring(0, maxNameLength) : name,
      bpm: readDouble(json, 'bpm', 120, min: 20, max: 300),
      tempoLock: readBool(json, 'tempoLock', false),
      muteHold: readBool(json, 'muteHold', false),
      nextSong: readNullableInt(json, 'nextSong', min: 0, max: 63),
      positions: positions,
      events: <SongEvent>[
        for (final e in asJsonList(json['events']))
          if (SongEvent.tryFromJson(e) case final ev?) ev,
      ],
    );
  }

  @override
  String toString() => 'Song($name, ${positions.length} positions)';
}
