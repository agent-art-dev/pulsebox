import 'package:pulse_engine/pulse_engine.dart';

import '../data/models/models.dart';

/// Pure helpers that turn a [Song] position into engine data. Shared by the
/// live song player (`SongController`) and the offline song render
/// (`ExportController.buildSongJob`) so both produce the same commands.
///
/// A position plays exactly one loop of its pattern. Its buffer carries the
/// pattern data (with the position's mute state / tempo as
/// [PushOverrides]) plus timed events: the song events of the position, and
/// at tick 0 the transpose (live transpose + note offset) and the FX ON
/// states, so they change sample-accurately at the position start.
final class SongArranger {
  SongArranger(this.patternAt);

  /// Pattern lookup (INIT slots resolved), e.g. `session.patternAt`.
  final GroovePattern Function(int index) patternAt;

  GroovePattern patternOf(Song song, int pos) =>
      patternAt(song.positions[pos].pattern);

  /// Tempo a position starts with: song tempo (lock), position tempo,
  /// [lockedBpm] (global tempo lock), else the pattern's.
  double baseBpm(Song song, int pos, {double? lockedBpm}) {
    if (song.tempoLock) return song.bpm;
    return song.positions[pos].bpm ?? lockedBpm ?? patternOf(song, pos).bpm;
  }

  /// Engine overrides of position [pos]. [liveMutes] (mute hold) wins over
  /// the position's mute state, which wins over the pattern's stored mutes;
  /// [solo] is applied on top.
  PushOverrides overrides(
    Song song,
    int pos, {
    List<bool>? liveMutes,
    Set<int> solo = const <int>{},
    double? lockedBpm,
  }) {
    final p = patternOf(song, pos);
    final base = (song.muteHold ? liveMutes : null) ??
        song.positions[pos].muteList ??
        <bool>[for (final part in p.parts) part.muted];
    final mutes = <bool>[
      for (var i = 0; i < PeConst.numParts; i++)
        base[i] || (solo.isNotEmpty && !solo.contains(i)),
    ];
    return PushOverrides(
      mutes: mutes,
      bpm: baseBpm(song, pos, lockedBpm: lockedBpm),
    );
  }

  /// Pattern data + timed events of position [pos] into [sink]'s edit
  /// target.
  void pushPosition(
    EngineCommands sink,
    Song song,
    int pos, {
    required PushOverrides overrides,
    int transpose = 0,
  }) {
    patternOf(song, pos).pushTo(sink, overrides: overrides);
    pushEvents(sink, song, pos, transpose: transpose);
  }

  /// Timed events of position [pos] (tick-0 transpose and FX ON, then the
  /// recorded song events).
  void pushEvents(EngineCommands sink, Song song, int pos, {int transpose = 0}) {
    final p = patternOf(song, pos);
    sink.addTimedEvent(
      0,
      TimedEventType.globalParam,
      param: GlobalParam.transpose.value,
      value: (transpose + song.positions[pos].noteOffset).clamp(-24, 24).toDouble(),
    );
    for (var s = 0; s < p.fx.length; s++) {
      if (s == 0 && !p.fx[0].on) continue;
      sink.addTimedEvent(
        0,
        TimedEventType.fxParam,
        part: s,
        param: FxParam.on.value,
        value: p.fx[s].on ? 1 : 0,
      );
    }
    final ticks = p.loopTicks;
    for (final e in song.eventsAt(pos)) {
      if (e.tick < ticks) e.pushTo(sink);
    }
  }

  /// Duration of position [pos] in seconds (tempo events inside the
  /// position change the tempo from their tick on).
  double positionSeconds(Song song, int pos, {double? lockedBpm}) {
    final p = patternOf(song, pos);
    final total = p.loopTicks;
    var bpm = baseBpm(song, pos, lockedBpm: lockedBpm);
    var seconds = 0.0;
    var tick = 0;
    for (final e in song.eventsAt(pos)) {
      if (e.type != SongEventType.tempo || e.tick >= total) continue;
      seconds += (e.tick - tick) / PeConst.ppqn * 60 / bpm;
      tick = e.tick;
      bpm = GlobalParam.bpm.clamp(e.doubleArg(0, bpm));
    }
    return seconds + (total - tick) / PeConst.ppqn * 60 / bpm;
  }

  /// Whole song in seconds (without effect tails / next song).
  double songSeconds(Song song, {double? lockedBpm}) {
    var s = 0.0;
    for (var i = 0; i < song.length; i++) {
      s += positionSeconds(song, i, lockedBpm: lockedBpm);
    }
    return s;
  }

  /// Start time (seconds) of every position plus the end time.
  List<double> startTimes(Song song, {double? lockedBpm}) {
    final out = <double>[0];
    for (var i = 0; i < song.length; i++) {
      out.add(out.last + positionSeconds(song, i, lockedBpm: lockedBpm));
    }
    return out;
  }

  /// "A01 x2, A02, B05(+5)" summary of the blocks (pattern × repeats).
  static String summary(Song song) => <String>[
    for (final b in song.blocks) blockLabel(b),
  ].join(', ');

  /// "A01(+5) x2" label of one block.
  static String blockLabel(SongBlock b) {
    final p = b.position;
    final off = p.noteOffset == 0
        ? ''
        : '(${p.noteOffset > 0 ? '+' : ''}${p.noteOffset})';
    return '${Project.patternLabel(p.pattern)}$off${b.repeats > 1 ? ' x${b.repeats}' : ''}';
  }

  /// Duration of [block] in seconds.
  double blockSeconds(Song song, SongBlock block, {double? lockedBpm}) {
    var s = 0.0;
    for (var i = block.start; i < block.end && i < song.length; i++) {
      s += positionSeconds(song, i, lockedBpm: lockedBpm);
    }
    return s;
  }
}
