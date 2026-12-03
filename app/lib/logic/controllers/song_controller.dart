import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../groovebox_session.dart' show TickInfo;
import '../song_arranger.dart';
import 'session_controller.dart';

/// Tag of a queued song position (session switch listener).
@immutable
final class _PosTag {
  const _PosTag(this.song, this.pos);
  final int song;
  final int pos;
}

/// Tag of the silent end-of-song buffer.
final class _EndTag {
  const _EndTag();
}

/// Song mode (v3): 64 songs × 256 positions, song editing, playback and
/// event recording.
///
/// **Playback** keeps the next position in the engine's PENDING buffer
/// (pushed right after a position becomes active, i.e. ≥ one pattern length
/// ahead) and commits it at the loop end, so position boundaries are
/// sample-accurate. Every position plays exactly one loop. Note offset,
/// FX ON and the recorded song events are timed events of the position's
/// buffer; tempo / mute state are pushed with the pattern
/// ([SongArranger.overrides]). After the last position the next song (if
/// any) follows seamlessly, else the song stops after a silent tail loop.
///
/// **Recording** ([startRecording]/[stopRecording]): performance events
/// (pads, keyboard notes, ribbon, knobs, FX, mutes/solo, tempo, roll, bend)
/// are stored per position at the engine tick (PPQN 96). Stopping overdubs:
/// only event groups that were recorded are replaced inside the recorded
/// range ([Song.withOverdub]). The free-running `EventRecorderController`
/// is independent of songs.
class SongController extends SessionController {
  SongController(super.session) {
    arranger = SongArranger(session.patternAt);
    session.addSwitchListener(_onSwitch);
    session.addEventListener(_onEvent);
    session.readouts.playing.addListener(_onTransport);
    session.transpose.addListener(transposeChanged);
    position.addListener(_publishPosition);
    session.addTickListener(_arrangeTick);
  }

  void _publishPosition() => session.slices.songPosition.value = position.value;

  late final SongArranger arranger;

  /// True while a song plays.
  final ValueNotifier<bool> playing = ValueNotifier<bool>(false);

  /// Position playing (-1 when not playing).
  final ValueNotifier<int> position = ValueNotifier<int>(-1);

  /// Song playing (-1 when not playing; differs from [songIndex] after a
  /// next-song chain until the selection follows).
  final ValueNotifier<int> playingSong = ValueNotifier<int>(-1);

  /// True while song events are recorded.
  final ValueNotifier<bool> recording = ValueNotifier<bool>(false);

  /// Song selected while playing, started after the current song.
  final ValueNotifier<int?> queuedSong = ValueNotifier<int?>(null);

  final List<SongEvent> _recorded = <SongEvent>[];
  (int, int)? _recStart;

  // ---- arrangement recording (live pattern chain) ----
  //
  // While armed, every pattern loop the transport plays is appended to the
  // selected song: switch patterns live (pattern list, pattern set pads,
  // next / previous) and the song writes itself. Consecutive loops of the
  // same pattern become one block. One undo step per take.

  /// True while the arrangement recorder is armed.
  final ValueNotifier<bool> arranging = ValueNotifier<bool>(false);

  /// Loops written in the running arrangement take.
  final ValueNotifier<int> arrangedLoops = ValueNotifier<int>(0);

  int _arrSong = -1;
  int _arrPattern = -1;
  int _arrLoops = -1;
  int _arrStep = -1;
  int _arrLength = 16;
  bool _arrCheckpoint = false;

  /// Arms the arrangement recorder for the selected song. [replace] clears
  /// the song first; otherwise loops are appended. Starts the transport
  /// when stopped (from the current pattern).
  void startArrange({bool replace = false}) {
    if (arranging.value) return;
    if (playing.value) stop();
    _arrSong = songIndex;
    _arrCheckpoint = false;
    arrangedLoops.value = 0;
    if (replace && !song.isEmpty) {
      _edit((s) => s.cleared(), 'Record arrangement');
      _arrCheckpoint = true;
    }
    _arrPattern = -1;
    _arrLoops = -1;
    arranging.value = true;
    if (!session.isPlaying) session.play();
    notifyListeners();
  }

  /// Stops the recorder; the loop playing now is kept when at least half
  /// of it has played. Returns the number of loops written.
  int stopArrange() {
    if (!arranging.value) return 0;
    if (_arrPattern >= 0 && _arrStep >= 0 && _arrStep + 1 >= _arrLength / 2) {
      _appendLoop(_arrPattern);
    }
    arranging.value = false;
    _arrPattern = -1;
    final n = arrangedLoops.value;
    notifyListeners();
    return n;
  }

  void _appendLoop(int pattern) {
    final i = _arrSong;
    if (i < 0 || songAt(i).length >= Song.maxPositions) return;
    if (!_arrCheckpoint) {
      session.checkpoint('Record arrangement');
      _arrCheckpoint = true;
    }
    session.updateProject(
      (p) => p.updateSong(i, (s) {
        final prev = s.positions.isEmpty ? null : s.positions.last;
        final pos = SongPosition(pattern: pattern);
        return s.copyWith(positions: <SongPosition>[
          ...s.positions,
          pos.copyWith(repeat: prev != null && pos.samePlayback(prev)),
        ]);
      }),
    );
    arrangedLoops.value++;
  }

  void _arrangeTick(TickInfo t) {
    if (!arranging.value) return;
    if (!t.playing) {
      // transport stopped: the take ends
      if (_arrLoops >= 0) stopArrange();
      return;
    }
    final pattern = session.playingPatternIndex.value;
    if (_arrLoops < 0) {
      _arrLoops = t.loopCount;
      _arrPattern = pattern;
    } else if (t.loopCount > _arrLoops) {
      // the loop(s) that ended played the previous pattern
      final n = (t.loopCount - _arrLoops).clamp(1, 4).toInt();
      for (var k = 0; k < n; k++) {
        _appendLoop(_arrPattern);
      }
      _arrLoops = t.loopCount;
      _arrPattern = pattern;
    } else if (pattern != _arrPattern) {
      // immediate switch inside a loop: the cut loop counts once
      _appendLoop(_arrPattern);
      _arrLoops = t.loopCount;
      _arrPattern = pattern;
    }
    _arrStep = t.step;
    _arrLength = t.lengthSteps <= 0 ? 16 : t.lengthSteps;
  }

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.songs,
    session.slices.songIndex,
  ];

  @override
  Object? selectKey() => (session.project.songs, session.project.currentSongIndex);

  // ---- selection ----

  int get songIndex => session.project.currentSongIndex;
  Song get song => session.project.songs[songIndex];
  Song songAt(int i) => session.project.songs[i];
  List<Song> get songs => session.project.songs;
  String labelOf(int i) => Project.songLabel(i);

  /// "A01 x2, A02, B05(+5)".
  String summary([int? index]) => SongArranger.summary(songAt(index ?? songIndex));

  /// Selects song [index]; while a song plays, it starts after the current
  /// song (pending, classic groovebox behaviour).
  void select(int index) {
    final i = index.clamp(0, Project.songCount - 1).toInt();
    if (playing.value) {
      queuedSong.value = i == playingSong.value ? null : i;
      return;
    }
    session.updateProject((p) => p.copyWith(currentSongIndex: i));
  }

  // ---- editing (one undo step each) ----

  void _edit(Song Function(Song) f, String label, {int? index, Object? coalesce}) {
    final i = index ?? songIndex;
    session.updateProject(
      (p) => p.updateSong(i, f),
      undoLabel: label,
      coalesce: coalesce,
    );
    if (playing.value && playingSong.value == i) _requeue();
  }

  void rename(String name, {int? index}) {
    final n = name.trim().isEmpty ? 'SONG' : name.trim();
    _edit(
      (s) => s.copyWith(
        name: n.length > Song.maxNameLength ? n.substring(0, Song.maxNameLength) : n,
      ),
      'Rename song',
      index: index,
    );
  }

  void setBpm(double bpm, {int? index}) => _edit(
    (s) => s.copyWith(bpm: bpm),
    'Song tempo',
    index: index,
    coalesce: #songBpm,
  );

  void setTempoLock(bool on, {int? index}) =>
      _edit((s) => s.copyWith(tempoLock: on), 'Song tempo lock', index: index);

  void setMuteHold(bool on, {int? index}) =>
      _edit((s) => s.copyWith(muteHold: on), 'Mute hold', index: index);

  /// Song that follows (null = stop).
  void setNextSong(int? next, {int? index}) =>
      _edit((s) => s.copyWith(nextSong: next), 'Next song', index: index);

  /// Appends a position playing [pattern].
  void appendPosition(int pattern, {int noteOffset = 0}) => _edit(
    (s) => s.appendPosition(
      SongPosition(pattern: pattern.clamp(0, 255).toInt(), noteOffset: noteOffset),
    ),
    'Add position',
  );

  /// Inserts a copy of position [at] (or [value]) before it.
  void insertPosition(int at, [SongPosition? value]) =>
      _edit((s) => s.insertPosition(at, value), 'Insert position');

  /// Deletes position [at] and its events.
  void deletePosition(int at) =>
      _edit((s) => s.deletePosition(at), 'Delete position');

  void movePosition(int from, int to) =>
      _edit((s) => s.movePosition(from, to), 'Move position');

  void setPositionPattern(int at, int pattern) => _edit(
    (s) => s.withPosition(at, s.positions[at].copyWith(pattern: pattern)),
    'Position pattern',
  );

  /// Note offset −24..24 (synth-kind parts).
  void setPositionNoteOffset(int at, int semitones) => _edit(
    (s) => s.withPosition(at, s.positions[at].copyWith(noteOffset: semitones)),
    'Note offset',
    coalesce: (#noteOffset, at),
  );

  /// Tempo override of position [at] (null = pattern tempo).
  void setPositionBpm(int at, double? bpm) => _edit(
    (s) => s.withPosition(at, s.positions[at].copyWith(bpm: bpm)),
    'Position tempo',
    coalesce: (#posBpm, at),
  );

  /// Mute state of position [at] (null = pattern mutes).
  void setPositionMutes(int at, List<bool>? mutes) => _edit(
    (s) => s.withPosition(
      at,
      s.positions[at].copyWith(
        mutes: mutes == null ? null : SongPosition.maskOf(mutes),
      ),
    ),
    'Position mutes',
  );

  /// Stores the current effective mutes (incl. solo) in position [at].
  void captureMutes(int at) =>
      setPositionMutes(at, session.effectiveMutes(session.playingPattern));

  /// Clears positions, events and settings of the song.
  void clearSong({int? index}) => _edit((s) => s.cleared(), 'Clear song', index: index);

  /// Erases events of [groups] (all when null) in a range of the song.
  void eraseEvents({
    Set<SongEventGroup>? groups,
    int fromPos = 0,
    int fromTick = 0,
    int? toPos,
    int toTick = 0,
  }) => _edit(
    (s) => s.withEventsErased(
      groups: groups,
      fromPos: fromPos,
      fromTick: fromTick,
      toPos: toPos,
      toTick: toTick,
    ),
    'Erase events',
  );

  /// Builds a song from a v2 pattern chain starting at [startPattern]
  /// (`chainTo` / `chainRepeat`, stops when a pattern repeats) and writes it
  /// to song [into] (default: selected). Returns the number of positions.
  int songFromChain(int startPattern, {int? into}) {
    final positions = <SongPosition>[];
    final seen = <int>{};
    int? p = startPattern;
    while (p != null && seen.add(p) && positions.length < Song.maxPositions) {
      final pat = session.patternAt(p);
      for (var r = 0; r < pat.chainRepeat && positions.length < Song.maxPositions; r++) {
        positions.add(SongPosition(pattern: p, repeat: r > 0));
      }
      p = pat.chainTo;
    }
    _edit(
      (s) => s.copyWith(positions: positions, events: const <SongEvent>[]),
      'Song from chain',
      index: into,
    );
    return positions.length;
  }

  // ---- blocks (UX v5 playlist: pattern × repeats) ----
  //
  // A block is a run of positions (see [SongPosition.repeat]); every block
  // edit is one undo step. While the edited song plays, the playing
  // position is remapped to the same loop of the same block and the next
  // position is re-queued (the engine finishes the loop it is playing).

  /// Blocks of the selected song (or song [index]).
  List<SongBlock> blocksOf([int? index]) => songAt(index ?? songIndex).blocks;

  /// Blocks of the selected song.
  List<SongBlock> get blocks => song.blocks;

  /// Block playing (-1 when the selected song does not play).
  int get playingBlock {
    if (!playing.value || playingSong.value != songIndex) return -1;
    return song.blockIndexOf(position.value);
  }

  void _editBlocks(
    Song Function(Song) f,
    String label, {
    int? Function(int oldBlock)? mapBlock,
    Object? coalesce,
  }) {
    final i = songIndex;
    final before = songAt(i);
    final playingThis = playing.value && _songPlaying == i && _pos >= 0;
    final oldBlock = playingThis ? before.blockIndexOf(_pos) : -1;
    final offset = oldBlock < 0 ? 0 : _pos - before.blocks[oldBlock].start;
    session.updateProject(
      (p) => p.updateSong(i, f),
      undoLabel: label,
      coalesce: coalesce,
    );
    if (!playingThis) return;
    final after = songAt(i);
    if (oldBlock >= 0) {
      final nb = mapBlock == null ? oldBlock : mapBlock(oldBlock);
      final blocks = after.blocks;
      if (nb != null && nb >= 0 && nb < blocks.length) {
        final b = blocks[nb];
        _pos = b.start + offset.clamp(0, b.repeats - 1).toInt();
      } else {
        // The playing block was removed: it finishes its loop, then the
        // block that took its place follows.
        final next = oldBlock < blocks.length ? blocks[oldBlock].start : after.length;
        _pos = next - 1;
      }
      position.value = _pos;
    }
    _requeue();
    notifyListeners();
  }

  /// Appends a block playing [pattern] [repeats] times (UI "+ Block").
  void addBlock(int pattern, {int repeats = 1}) => _editBlocks(
    (s) => s.appendBlock(
      SongPosition(pattern: pattern.clamp(0, 255).toInt()),
      repeats: repeats,
    ),
    'Add block',
  );

  /// Inserts a block playing [pattern] before block [at].
  void insertBlock(int at, int pattern, {int repeats = 1}) => _editBlocks(
    (s) => s.insertBlock(
      at,
      SongPosition(pattern: pattern.clamp(0, 255).toInt()),
      repeats: repeats,
    ),
    'Insert block',
    mapBlock: (b) => b >= at ? b + 1 : b,
  );

  /// Repeats of [block] (1..256 minus the other positions).
  void setBlockRepeats(int block, int repeats) => _editBlocks(
    (s) => s.withBlockRepeats(block, repeats),
    'Block repeats',
    coalesce: (#blockRepeats, songIndex, block),
  );

  void deleteBlock(int block) => _editBlocks(
    (s) => s.deleteBlock(block),
    'Delete block',
    mapBlock: (b) => b == block ? null : (b > block ? b - 1 : b),
  );

  /// Drag & drop: block [from] becomes block [to].
  void moveBlock(int from, int to) {
    final n = blocks.length;
    if (from < 0 || from >= n) return;
    final t = to.clamp(0, n - 1).toInt();
    if (t == from) return;
    _editBlocks(
      (s) => s.moveBlock(from, t),
      'Move block',
      mapBlock: (b) {
        if (b == from) return t;
        if (from < t && b > from && b <= t) return b - 1;
        if (from > t && b >= t && b < from) return b + 1;
        return b;
      },
    );
  }

  /// Copy of [block] right after it.
  void duplicateBlock(int block) => _editBlocks(
    (s) => s.duplicateBlock(block),
    'Duplicate block',
    mapBlock: (b) => b > block ? b + 1 : b,
  );

  void setBlockPattern(int block, int pattern) => _editBlocks(
    (s) => s.updateBlock(block, (p) => p.copyWith(pattern: pattern)),
    'Block pattern',
  );

  /// Transposition (note offset −24..24, synth-kind parts) of [block].
  void setBlockTranspose(int block, int semitones) => _editBlocks(
    (s) => s.updateBlock(block, (p) => p.copyWith(noteOffset: semitones)),
    'Block transpose',
    coalesce: (#blockTranspose, songIndex, block),
  );

  /// Tempo of [block] (null = the pattern's tempo).
  void setBlockBpm(int block, double? bpm) => _editBlocks(
    (s) => s.updateBlock(block, (p) => p.copyWith(bpm: bpm)),
    'Block tempo',
    coalesce: (#blockBpm, songIndex, block),
  );

  /// Mutes of [block] (null = the pattern's stored mutes).
  void setBlockMutes(int block, List<bool>? mutes) => _editBlocks(
    (s) => s.updateBlock(
      block,
      (p) => p.copyWith(mutes: mutes == null ? null : SongPosition.maskOf(mutes)),
    ),
    'Block mutes',
  );

  /// Stores the current effective mutes (incl. solo) in [block].
  void captureBlockMutes(int block) =>
      setBlockMutes(block, session.effectiveMutes(session.playingPattern));

  /// Plays the selected song from the first loop of [block].
  void playBlock(int block) {
    final b = blocks;
    if (block < 0 || block >= b.length) return;
    play(from: b[block].start);
  }

  // ---- song list (UX v5: new / rename / duplicate / delete) ----

  /// Songs shown in the song list: every song in use plus the selected one.
  List<int> get usedSongs => <int>[
    for (var i = 0; i < Project.songCount; i++)
      if (!songAt(i).isDefault || i == songIndex) i,
  ];

  /// First unused song slot (-1 when all 64 are used).
  int get nextFreeSong {
    for (var i = 0; i < Project.songCount; i++) {
      if (songAt(i).isDefault && i != songIndex) return i;
    }
    return -1;
  }

  static String _clipName(String n) =>
      n.length > Song.maxNameLength ? n.substring(0, Song.maxNameLength) : n;

  /// Creates an empty song in the next free slot and selects it (pending
  /// while a song plays). Returns its index, -1 when all slots are used.
  int newSong({String? name}) {
    final i = nextFreeSong;
    if (i < 0) {
      session.message.value = 'All ${Project.songCount} songs are in use';
      return -1;
    }
    final n = (name == null || name.trim().isEmpty) ? 'SONG ${i + 1}' : name.trim();
    session.updateProject(
      (p) => p.withSong(i, Song(name: _clipName(n))),
      undoLabel: 'New song',
    );
    select(i);
    return i;
  }

  /// Copies song [index] (default: selected) into the next free slot and
  /// selects the copy. Returns its index or -1.
  int duplicateSong([int? index]) {
    final from = index ?? songIndex;
    final i = nextFreeSong;
    if (i < 0) {
      session.message.value = 'All ${Project.songCount} songs are in use';
      return -1;
    }
    final src = songAt(from);
    session.updateProject(
      (p) => p.withSong(i, src.copyWith(name: _clipName('${src.name} 2'))),
      undoLabel: 'Duplicate song',
    );
    select(i);
    return i;
  }

  /// Deletes song [index] (default: selected): its slot becomes empty and
  /// songs that continued with it stop instead. Undoable.
  void deleteSong([int? index]) {
    final i = index ?? songIndex;
    if (playing.value && _songPlaying == i) stop();
    session.updateProject((p) {
      final next = <Song>[
        for (var k = 0; k < Project.songCount; k++)
          k == i
              ? Song.empty
              : (p.songs[k].nextSong == i
                    ? p.songs[k].copyWith(nextSong: null)
                    : p.songs[k]),
      ];
      return p.copyWith(songs: next);
    }, undoLabel: 'Delete song');
    if (queuedSong.value == i) queuedSong.value = null;
    if (i == songIndex) {
      for (var k = 0; k < Project.songCount; k++) {
        if (!songAt(k).isDefault) {
          select(k);
          break;
        }
      }
    }
  }

  /// Duration of position [pos] of song [index] (seconds).
  double positionSeconds(int pos, {int? index}) =>
      arranger.positionSeconds(songAt(index ?? songIndex), pos, lockedBpm: session.lockedBpm);

  /// Whole song duration (seconds).
  double songSeconds({int? index}) =>
      arranger.songSeconds(songAt(index ?? songIndex), lockedBpm: session.lockedBpm);

  // ---- playback ----

  int _songPlaying = -1;
  int _pos = -1;

  Song get _playSong => session.project.songs[_songPlaying];

  PushOverrides _overridesFor(Song s, int pos) => arranger.overrides(
    s,
    pos,
    liveMutes: session.effectiveMutes(session.playingPattern),
    solo: session.soloParts.value,
    lockedBpm: session.lockedBpm,
  );

  /// Plays the selected song (or [index]) from position [from].
  void play({int from = 0, int? index}) {
    final i = index ?? songIndex;
    final s = songAt(i);
    if (s.isEmpty) {
      session.message.value = '${Project.songLabel(i)} has no positions';
      return;
    }
    if (session.isPlaying || session.paused.value) session.stop();
    session.songMode = true;
    _songPlaying = i;
    final k = from.clamp(0, s.length - 1).toInt();
    _activate(k);
    session.switchPattern(
      s.positions[k].pattern,
      immediate: true,
      overrides: _overridesFor(s, k),
      extra: (sink) => arranger.pushEvents(sink, s, k, transpose: session.transpose.value),
    );
    session.sendTranspose();
    session.play();
    playing.value = true;
    playingSong.value = i;
    _queue(k + 1);
    notifyListeners();
  }

  void _activate(int k) {
    _pos = k;
    position.value = k;
    session.songNoteOffset = _playSong.positions[k].noteOffset;
  }

  /// Queues position [k] of the playing song (or the next song / end).
  void _queue(int k) {
    final s = _playSong;
    if (k < s.length) {
      session.switchPattern(
        s.positions[k].pattern,
        overrides: _overridesFor(s, k),
        extra: (sink) => arranger.pushEvents(sink, s, k, transpose: session.transpose.value),
        tag: _PosTag(_songPlaying, k),
      );
      return;
    }
    final next = queuedSong.value ?? s.nextSong;
    if (next != null && !songAt(next).isEmpty) {
      final ns = songAt(next);
      session.switchPattern(
        ns.positions[0].pattern,
        overrides: _overridesFor(ns, 0),
        extra: (sink) => arranger.pushEvents(sink, ns, 0, transpose: session.transpose.value),
        tag: _PosTag(next, 0),
      );
      return;
    }
    session.switchPattern(
      session.playingPatternIndex.value,
      silent: true,
      tag: const _EndTag(),
    );
  }

  /// Re-pushes the queued position (after edits / transpose changes).
  void _requeue() {
    if (!playing.value || _songPlaying < 0) return;
    _queue(_pos + 1);
  }

  /// Call after changing the live transpose while a song plays.
  void transposeChanged() {
    if (!playing.value) return;
    session.sendTranspose();
    _requeue();
  }

  void _onSwitch(int index, Object? tag) {
    if (!playing.value) return;
    if (tag is _PosTag) {
      if (tag.song != _songPlaying) {
        if (recording.value) stopRecording();
        _songPlaying = tag.song;
        playingSong.value = tag.song;
        queuedSong.value = null;
        session.updateProject((p) => p.copyWith(currentSongIndex: tag.song));
      }
      _activate(tag.pos);
      _queue(tag.pos + 1);
    } else if (tag is _EndTag) {
      stop();
    }
  }

  void _onTransport() {
    if (playing.value &&
        !session.readouts.playing.value &&
        !session.paused.value) {
      _end();
    }
  }

  /// Stops the song (and the transport).
  void stop() {
    if (!playing.value) return;
    if (recording.value) stopRecording();
    _end();
    session.stop();
  }

  void _end() {
    if (!playing.value) return;
    playing.value = false;
    position.value = -1;
    playingSong.value = -1;
    queuedSong.value = null;
    session.songMode = false;
    session.songNoteOffset = 0;
    session.sendTranspose();
    _pos = -1;
    notifyListeners();
  }

  /// FF: jumps to the next position (restarts it from its first step).
  void nextPosition() => jumpTo(_pos + 1);

  /// RW: jumps to the previous position.
  void previousPosition() => jumpTo(_pos - 1);

  /// Jumps to position [k] of the playing song (stopped: plays from [k]).
  void jumpTo(int k) {
    if (!playing.value) {
      play(from: k);
      return;
    }
    final s = _playSong;
    if (k < 0 || k >= s.length) return;
    play(from: k, index: _songPlaying);
  }

  // ---- event recording ----

  /// Starts recording song events (starts the song when stopped).
  void startRecording({int from = 0}) {
    if (recording.value) return;
    if (!playing.value) play(from: from);
    if (!playing.value) return;
    _recorded.clear();
    _recStart = (_pos, _tickNow());
    recording.value = true;
  }

  /// Stops recording and overdubs the recorded events into the song. Returns
  /// the number of events stored.
  int stopRecording() {
    if (!recording.value) return 0;
    recording.value = false;
    final start = _recStart ?? (0, 0);
    final endPos = _pos < 0 ? _playSong.length : _pos;
    final endTick = _pos < 0 ? 0 : _tickNow() + 1;
    final events = List<SongEvent>.of(_recorded);
    _recorded.clear();
    if (events.isEmpty || _songPlaying < 0) return 0;
    final i = _songPlaying;
    session.updateProject(
      (p) => p.updateSong(
        i,
        (s) => s.withOverdub(
          events,
          fromPos: start.$1,
          fromTick: start.$2,
          toPos: endPos,
          toTick: endTick,
        ),
      ),
      undoLabel: 'Record song events',
    );
    return events.length;
  }

  int _tickNow() {
    final t = session.engine.currentTick;
    return t < 0 ? 0 : t;
  }

  bool _isDrumPart(int part) {
    final p = session.playingPattern.parts[part];
    return p.kind == PartKind.drum || session.tables.isDrumOsc(p.oscType);
  }

  void _onEvent(PerfEvent e) {
    if (!recording.value || _pos < 0) return;
    if (_recorded.length >= Song.maxEvents) return;
    final tick = _tickNow();
    SongEvent ev(SongEventType t, List<num> args) => SongEvent(_pos, tick, t, args);
    final SongEvent? out = switch (e.type) {
      PerfEventType.noteOn => ev(
        _isDrumPart(e.intArg(0)) ? SongEventType.pad : SongEventType.note,
        <num>[e.intArg(0), e.intArg(1), e.doubleArg(2, 0.8)],
      ),
      PerfEventType.noteOff => ev(
        _isDrumPart(e.intArg(0)) ? SongEventType.pad : SongEventType.note,
        <num>[e.intArg(0), e.intArg(1), 0],
      ),
      PerfEventType.partParam when e.intArg(1) != PartParam.mute.value =>
        ev(SongEventType.param, e.args),
      PerfEventType.mute => ev(SongEventType.mute, e.args),
      PerfEventType.tempo => ev(SongEventType.tempo, e.args),
      PerfEventType.ribbon => ev(SongEventType.ribbon, e.args),
      PerfEventType.fxParam => ev(SongEventType.fxParam, e.args),
      PerfEventType.rollHold => ev(SongEventType.rollHold, e.args),
      PerfEventType.pitchBend => ev(SongEventType.bend, e.args),
      _ => null,
    };
    if (out != null) _recorded.add(out);
  }

  /// Events recorded in the running take (not yet stored).
  List<SongEvent> get pendingEvents => List<SongEvent>.unmodifiable(_recorded);

  @override
  void dispose() {
    session.removeTickListener(_arrangeTick);
    arranging.dispose();
    arrangedLoops.dispose();
    session.removeSwitchListener(_onSwitch);
    session.removeEventListener(_onEvent);
    session.readouts.playing.removeListener(_onTransport);
    session.transpose.removeListener(transposeChanged);
    playing.dispose();
    position.dispose();
    playingSong.dispose();
    recording.dispose();
    queuedSong.dispose();
    super.dispose();
  }
}
