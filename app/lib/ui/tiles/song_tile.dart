import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../pages/menu.dart';
import '../pages/song_page.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';

/// Song tile (UX v5 §3): a song is a playlist of blocks (pattern × repeats).
///
/// Song name (tap = song list: new / rename / duplicate / delete), ▶ PLAY
/// SONG / ■ STOP with the playing block, a horizontal timeline of blocks
/// (current block highlighted; tap = select, long-press + drag = move,
/// + BLOCK at the end), the selected block's repeats −/+, duplicate and
/// delete, EXPORT WAV and the song editor (advanced settings live there).
class SongTile extends StatefulWidget {
  const SongTile({super.key});

  @override
  State<SongTile> createState() => _SongTileState();
}

class _SongTileState extends State<SongTile> {
  /// Selected block as (song, block).
  (int, int)? _selected;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    return ListenableBuilder(
      listenable: songs,
      builder: (context, _) {
        final sel = _selected;
        final block = (sel != null && sel.$1 == songs.songIndex && sel.$2 < songs.blocks.length)
            ? sel.$2
            : null;
        void select(int? b) =>
            setState(() => _selected = b == null ? null : (songs.songIndex, b));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const SongTitleBar(),
            const SizedBox(height: 8),
            const SongPlayBar(),
            const SizedBox(height: 8),
            SongTimeline(
              selected: block,
              onSelect: (b) => select(b == block ? null : b),
            ),
            const SizedBox(height: 6),
            SongBlockEditor(block: block, onSelect: select),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: LampButton(
                    key: const ValueKey<String>('song-export'),
                    label: 'EXPORT WAV',
                    icon: Icons.file_download_rounded,
                    lamp: false,
                    onPressed: songs.song.isEmpty
                        ? null
                        : () => unawaited(exportSongFlow(context)),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: LampButton(
                    key: const ValueKey<String>('song-open'),
                    label: 'EDITOR…',
                    icon: Icons.edit_note_rounded,
                    lamp: false,
                    tooltip: 'Song editor with advanced settings',
                    onPressed: () => unawaited(openPage(context, PulsePage.song)),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Colour of a block of [pattern].
Color songBlockColor(int pattern) => Pc.part(pattern % 16);

/// Shows [text] with an UNDO action (deletions).
void showUndoToast(BuildContext context, String text) {
  final gb = SessionScope.of(context);
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(label: 'Undo', onPressed: gb.session.undo),
      ),
    );
}

/// Song name and number of blocks; tap = song list.
class SongTitleBar extends StatelessWidget {
  const SongTitleBar({super.key});

  @override
  Widget build(BuildContext context) {
    final songs = SessionScope.of(context).songs;
    return Select<(int, String, int, int?)>(
      listenable: Listenable.merge(<Listenable>[songs, songs.queuedSong]),
      debugLabel: 'song-title',
      select: () => (
        songs.songIndex,
        songs.song.name,
        songs.blocks.length,
        songs.queuedSong.value,
      ),
      builder: (context, s, _) {
        final (i, name, blocks, queued) = s;
        final caption = queued != null
            ? 'NEXT: ${Project.songLabel(queued)} ${songs.songAt(queued).name}'
            : '${Project.songLabel(i)} · $blocks block${blocks == 1 ? '' : 's'}';
        return Semantics(
          button: true,
          label: 'Song $name, $caption. Open the song list',
          excludeSemantics: true,
          onTap: () => unawaited(showSongsSheet(context)),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey<String>('song-title'),
              borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
              onTap: () => unawaited(showSongsSheet(context)),
              child: Container(
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: Pc.panelRaised,
                  borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.queue_music_rounded, size: 20, color: Pc.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            caption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PulseText.caption.copyWith(fontSize: 10),
                          ),
                          Text(
                            name,
                            key: const ValueKey<String>('song-name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Pc.text,
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text('SONGS', style: PulseText.caption.copyWith(fontSize: 10)),
                    Icon(Icons.expand_more_rounded, color: Pc.textMuted),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// ▶ PLAY SONG / ■ STOP and a status line (playing block and loop).
class SongPlayBar extends StatelessWidget {
  const SongPlayBar({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Select<(bool, bool)>(
          listenable: Listenable.merge(<Listenable>[songs, songs.playing]),
          debugLabel: 'song-play',
          select: () => (songs.playing.value, songs.song.isEmpty),
          builder: (context, s, _) {
            final (playing, empty) = s;
            return Row(
              children: <Widget>[
                Expanded(
                  flex: 3,
                  child: LampButton(
                    key: const ValueKey<String>('song-play'),
                    label: 'PLAY SONG',
                    icon: Icons.play_arrow_rounded,
                    semanticLabel: 'Play song from the start',
                    lit: playing,
                    color: Pc.play,
                    tooltip: empty ? 'Add a block first' : null,
                    onPressed: empty
                        ? null
                        : () {
                            if (gb.needsAudioUnlock) {
                              unawaited(gb.unlockAudio().catchError((Object _) {}));
                            }
                            songs.play();
                          },
                  ),
                ),
                const SizedBox(width: 6),
                const Expanded(flex: 2, child: ArrangeRecButton()),
                const SizedBox(width: 6),
                Expanded(
                  flex: 2,
                  child: LampButton(
                    key: const ValueKey<String>('song-stop'),
                    label: 'STOP',
                    icon: Icons.stop_rounded,
                    semanticLabel: 'Stop song',
                    lamp: false,
                    onPressed: playing ? songs.stop : null,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
        Select<String>(
          listenable: Listenable.merge(<Listenable>[
            songs,
            songs.position,
            songs.playingSong,
            songs.arranging,
            songs.arrangedLoops,
          ]),
          debugLabel: 'song-status',
          select: () => songs.arranging.value
              ? '● Recording arrangement – switch patterns live · '
                  '${songs.arrangedLoops.value} loop${songs.arrangedLoops.value == 1 ? '' : 's'} written'
              : songStatusText(gb),
          builder: (context, text, _) => Text(
            text,
            key: const ValueKey<String>('song-status'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PulseText.mono.copyWith(fontSize: 12, color: Pc.textMuted),
          ),
        ),
      ],
    );
  }
}

/// ● REC (arrangement): play and switch patterns live – every loop is
/// written into the selected song (same pattern in a row = one block).
class ArrangeRecButton extends StatelessWidget {
  const ArrangeRecButton({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    return ValueListenableBuilder<bool>(
      valueListenable: songs.arranging,
      builder: (context, on, _) => LampButton(
        key: const ValueKey<String>('song-arrange'),
        label: 'REC',
        icon: Icons.fiber_manual_record_rounded,
        semanticLabel: on ? 'Stop recording the arrangement' : 'Record arrangement',
        lit: on,
        filled: on,
        color: Pc.record,
        tooltip: on
            ? 'Stop: the loop playing now is kept when at least half has played'
            : 'Record an arrangement live: play and switch patterns (pattern '
                  'list, pattern set pads, ◀ ▶) – every loop is written into '
                  'this song, repeats become blocks',
        onPressed: () async {
          if (on) {
            final n = songs.stopArrange();
            gb.session.message.value =
                n == 0 ? 'Nothing recorded' : '$n loop${n == 1 ? '' : 's'} written into the song';
            return;
          }
          var replace = false;
          if (!songs.song.isEmpty) {
            final r = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                key: const ValueKey<String>('arrange-dialog'),
                title: const Text('Record arrangement'),
                content: Text(
                  '“${songs.song.name}” already has ${songs.blocks.length} '
                  'block${songs.blocks.length == 1 ? '' : 's'}. Append the new '
                  'loops at the end or replace the song?',
                ),
                actions: <Widget>[
                  TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                  TextButton(
                    key: const ValueKey<String>('arrange-replace'),
                    onPressed: () => Navigator.of(context).pop(true),
                    child: const Text('Replace'),
                  ),
                  FilledButton(
                    key: const ValueKey<String>('arrange-append'),
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Append'),
                  ),
                ],
              ),
            );
            if (r == null) return;
            replace = r;
          }
          if (gb.needsAudioUnlock) {
            unawaited(gb.unlockAudio().catchError((Object _) {}));
          }
          songs.startArrange(replace: replace);
        },
      ),
    );
  }
}

/// "Block 2/5 · A02 NAME · loop 1/4" while playing, else a summary.
String songStatusText(Groovebox gb) {
  final songs = gb.songs;
  final playingSong = songs.playingSong.value;
  if (songs.playing.value && playingSong >= 0 && playingSong != songs.songIndex) {
    return 'Playing ${Project.songLabel(playingSong)} ${songs.songAt(playingSong).name}';
  }
  final s = songs.song;
  if (s.isEmpty) return 'Empty song: add a block to start';
  final b = songs.playingBlock;
  if (b >= 0) {
    final blk = s.blocks[b];
    final loop = songs.position.value - blk.start + 1;
    return 'Block ${b + 1}/${s.blocks.length} · '
        '${Project.patternLabel(blk.pattern)} ${gb.patterns.nameOf(blk.pattern)} · '
        'loop $loop/${blk.repeats}';
  }
  final secs = songs.songSeconds().round();
  return '${s.blocks.length} block${s.blocks.length == 1 ? '' : 's'} · '
      '${s.length} loop${s.length == 1 ? '' : 's'} · '
      '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
}

/// Horizontal timeline of the blocks; the playing block is highlighted.
/// Tap = select, long-press + drag = move; "+ BLOCK" at the end.
class SongTimeline extends StatelessWidget {
  const SongTimeline({
    super.key,
    required this.selected,
    required this.onSelect,
    this.height = 68,
  });

  final int? selected;
  final ValueChanged<int> onSelect;
  final double height;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    final sl = gb.slices;
    return Select<(List<SongBlock>, int, PatternListSlice)>(
      listenable: Listenable.merge(<Listenable>[
        songs,
        songs.position,
        songs.playingSong,
        sl.patternList,
      ]),
      equals: (a, b) =>
          identical(a.$1, b.$1) && a.$2 == b.$2 && identical(a.$3, b.$3),
      debugLabel: 'song-timeline',
      select: () => (songs.blocks, songs.playingBlock, sl.patternList.value),
      builder: (context, st, _) {
        final (blocks, playingBlock, _) = st;
        final add = AddBlockButton(height: height);
        if (blocks.isEmpty) {
          return SizedBox(
            height: height,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Container(
                    key: const ValueKey<String>('song-empty'),
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      border: Border.all(color: Pc.panelEdge),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'No blocks yet. Tap + BLOCK to add a pattern.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PulseText.muted,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                add,
              ],
            ),
          );
        }
        return SizedBox(
          height: height,
          child: ReorderableListView.builder(
            key: const ValueKey<String>('song-timeline'),
            scrollDirection: Axis.horizontal,
            buildDefaultDragHandles: false,
            itemCount: blocks.length,
            onReorderItem: songs.moveBlock,
            footer: add,
            itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
              key: ValueKey<String>('song-block-$i'),
              index: i,
              child: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _BlockChip(
                  block: blocks[i],
                  bars: gb.session.patternAt(blocks[i].pattern).lengthBars * blocks[i].repeats,
                  name: gb.patterns.nameOf(blocks[i].pattern),
                  selected: i == selected,
                  playing: i == playingBlock,
                  onTap: () => onSelect(i),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BlockChip extends StatelessWidget {
  const _BlockChip({
    required this.block,
    required this.bars,
    required this.name,
    required this.selected,
    required this.playing,
    required this.onTap,
  });

  final SongBlock block;

  /// Bars the block plays (pattern length × repeats): sets the chip width,
  /// so the timeline reads like an arrangement.
  final int bars;
  final String name;
  final bool selected;
  final bool playing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final i = block.index;
    final c = songBlockColor(block.pattern);
    final bg = playing
        ? Color.alphaBlend(Pc.play.withValues(alpha: 0.22), Pc.panelRaised)
        : Color.alphaBlend(c.withValues(alpha: 0.14), Pc.panelRaised);
    final label = Project.patternLabel(block.pattern);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Block ${i + 1}: $label $name, ${block.repeats} '
          'time${block.repeats == 1 ? '' : 's'}${playing ? ', playing' : ''}',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey<String>('song-block-tap-$i'),
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            width: (72 + 8.0 * bars).clamp(88.0, 240.0).toDouble(),
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? Pc.accent : (playing ? Pc.play : Pc.panelEdge),
                width: selected || playing ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 4,
                      height: 14,
                      decoration: BoxDecoration(
                        color: c,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        style: PulseText.lcd.copyWith(fontSize: 12),
                      ),
                    ),
                    Text(
                      '×${block.repeats}',
                      key: ValueKey<String>('song-block-repeats-$i'),
                      style: TextStyle(
                        color: Pc.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '$bars bar${bars == 1 ? '' : 's'} · $name',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Pc.textMuted, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "+ BLOCK": pick a pattern, append it as a new block.
class AddBlockButton extends StatelessWidget {
  const AddBlockButton({super.key, this.height = 68, this.width = 72});

  final double height;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final songs = SessionScope.of(context).songs;
    final full = songs.song.length >= Song.maxPositions;
    return LampButton(
      key: const ValueKey<String>('song-add-block'),
      label: 'BLOCK',
      icon: Icons.add_rounded,
      lamp: false,
      height: height,
      width: width,
      semanticLabel: 'Add block',
      tooltip: full ? 'Song is full (${Song.maxPositions} loops)' : 'Add a pattern block',
      onPressed: full ? null : () => unawaited(addBlockFlow(context)),
    );
  }
}

/// Pattern picker, then appends a block.
Future<void> addBlockFlow(BuildContext context) async {
  final gb = SessionScope.of(context);
  final songs = gb.songs;
  final blocks = songs.blocks;
  final p = await pickBlockPattern(
    context,
    title: 'Add block',
    selected: blocks.isEmpty ? gb.patterns.currentIndex : blocks.last.pattern,
  );
  if (p != null && p >= 0) songs.addBlock(p);
}

/// Bottom sheet with the patterns in use (current first) and a link to all
/// 256 slots. Returns the pattern index or null.
Future<int?> pickBlockPattern(
  BuildContext context, {
  required String title,
  int? selected,
}) async {
  final gb = SessionScope.of(context);
  final pc = gb.patterns;
  final current = pc.currentIndex;
  final used = <int>[current, for (final i in pc.usedSlots) if (i != current) i];
  final picked = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(title.toUpperCase(), style: PulseText.caption),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Choose the pattern this block plays. Set how often it repeats afterwards.',
              style: PulseText.muted,
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: used.length,
              itemExtent: 52,
              itemBuilder: (context, n) {
                final i = used[n];
                return ListTile(
                  key: ValueKey<String>('block-pattern-$i'),
                  dense: true,
                  leading: Container(
                    width: 6,
                    height: 28,
                    decoration: BoxDecoration(
                      color: songBlockColor(i),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  title: Text(
                    '${Project.patternLabel(i)}  ${pc.nameOf(i)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: i == current ? const Text('current pattern') : null,
                  selected: i == selected,
                  onTap: () => Navigator.of(context).pop(i),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: OutlinedButton.icon(
              key: const ValueKey<String>('block-pattern-all'),
              onPressed: () => Navigator.of(context).pop(-2),
              icon: const Icon(Icons.library_music_rounded),
              label: const Text('All 256 pattern slots…'),
            ),
          ),
        ],
      ),
    ),
  );
  if (picked == -2 && context.mounted) {
    return showPatternPicker(context, title: title, selected: selected);
  }
  return picked;
}

/// Editor of the selected block: pattern, repeats −/+, play from here,
/// duplicate, delete. Without a selection: a short hint.
class SongBlockEditor extends StatelessWidget {
  const SongBlockEditor({super.key, required this.block, required this.onSelect});

  final int? block;
  final ValueChanged<int?> onSelect;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    final b = block;
    final blocks = songs.blocks;
    if (b == null || b >= blocks.length) {
      return Text(
        blocks.isEmpty
            ? 'A song is a list of blocks: each block plays one pattern a number of times.'
            : 'Tap a block to change how often it repeats. Long-press and drag to move it.',
        key: const ValueKey<String>('song-block-hint'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: Pc.textMuted, fontSize: 12),
      );
    }
    final blk = blocks[b];
    final full = songs.song.length >= Song.maxPositions;
    return Container(
      key: const ValueKey<String>('song-block-editor'),
      padding: const EdgeInsets.fromLTRB(10, 2, 2, 2),
      decoration: BoxDecoration(
        color: Pc.panelRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Pc.accent.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: InkWell(
                  key: const ValueKey<String>('song-block-pattern'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () async {
                    final p = await pickBlockPattern(
                      context,
                      title: 'Pattern of block ${b + 1}',
                      selected: blk.pattern,
                    );
                    if (p != null && p >= 0) songs.setBlockPattern(b, p);
                  },
                  child: SizedBox(
                    height: 40,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'BLOCK ${b + 1} · ${Project.patternLabel(blk.pattern)} '
                        '${gb.patterns.nameOf(blk.pattern)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Pc.text, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('song-block-play'),
                tooltip: 'Play from this block',
                visualDensity: VisualDensity.compact,
                onPressed: () => songs.playBlock(b),
                icon: Icon(Icons.play_arrow_rounded, color: Pc.play),
              ),
            ],
          ),
          Row(
            children: <Widget>[
              IconButton(
                key: const ValueKey<String>('song-block-minus'),
                tooltip: 'Fewer repeats',
                visualDensity: VisualDensity.compact,
                onPressed: blk.repeats > 1
                    ? () => songs.setBlockRepeats(b, blk.repeats - 1)
                    : null,
                icon: const Icon(Icons.remove_rounded),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  '×${blk.repeats}',
                  key: const ValueKey<String>('song-block-count'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Pc.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('song-block-plus'),
                tooltip: 'More repeats',
                visualDensity: VisualDensity.compact,
                onPressed: full ? null : () => songs.setBlockRepeats(b, blk.repeats + 1),
                icon: const Icon(Icons.add_rounded),
              ),
              const Spacer(),
              IconButton(
                key: const ValueKey<String>('song-block-duplicate'),
                tooltip: 'Duplicate block',
                visualDensity: VisualDensity.compact,
                onPressed: songs.song.length + blk.repeats > Song.maxPositions
                    ? null
                    : () {
                        songs.duplicateBlock(b);
                        onSelect(b + 1);
                      },
                icon: const Icon(Icons.content_copy_rounded, size: 20),
              ),
              IconButton(
                key: const ValueKey<String>('song-block-delete'),
                tooltip: 'Delete block',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  songs.deleteBlock(b);
                  onSelect(null);
                  showUndoToast(context, 'Block ${b + 1} deleted');
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Song list (only songs in use): select, new, rename, duplicate, delete.
Future<void> showSongsSheet(BuildContext context) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(groovebox: gb, child: const _SongsSheet()),
  );
}

enum _SongAction { rename, duplicate, delete }

class _SongsSheet extends StatelessWidget {
  const _SongsSheet();

  Future<void> _act(BuildContext context, int i, _SongAction a) async {
    final songs = SessionScope.of(context).songs;
    switch (a) {
      case _SongAction.rename:
        final n = await showTextInputDialog(
          context,
          title: 'Song name',
          initial: songs.songAt(i).name,
          maxLength: Song.maxNameLength,
        );
        if (n != null) songs.rename(n, index: i);
      case _SongAction.duplicate:
        songs.duplicateSong(i);
      case _SongAction.delete:
        final name = songs.songAt(i).name;
        songs.deleteSong(i);
        if (context.mounted) showUndoToast(context, 'Song $name deleted');
    }
  }

  @override
  Widget build(BuildContext context) {
    final songs = SessionScope.of(context).songs;
    return ListenableBuilder(
      listenable: songs,
      builder: (context, _) {
        final used = songs.usedSongs;
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.7,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: <Widget>[
                    Expanded(child: Text('SONGS', style: PulseText.caption)),
                    FilledButton.icon(
                      key: const ValueKey<String>('song-new'),
                      onPressed: songs.nextFreeSong < 0
                          ? null
                          : () {
                              songs.newSong();
                              Navigator.of(context).pop();
                            },
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('New song'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  children: <Widget>[
                    for (final i in used)
                      ListTile(
                        key: ValueKey<String>('song-item-$i'),
                        leading: Text(
                          Project.songLabel(i),
                          style: PulseText.lcd.copyWith(
                            color: songs.songAt(i).isEmpty ? Pc.textDim : Pc.lcdText,
                          ),
                        ),
                        title: Text(
                          songs.songAt(i).name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          songs.songAt(i).isEmpty ? 'no blocks yet' : songs.summary(i),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: i == songs.songIndex,
                        onTap: () {
                          songs.select(i);
                          Navigator.of(context).pop();
                        },
                        trailing: PopupMenuButton<_SongAction>(
                          key: ValueKey<String>('song-item-menu-$i'),
                          tooltip: 'Song options',
                          onSelected: (a) => unawaited(_act(context, i, a)),
                          itemBuilder: (context) => <PopupMenuEntry<_SongAction>>[
                            PopupMenuItem<_SongAction>(
                              key: ValueKey<String>('song-item-rename-$i'),
                              value: _SongAction.rename,
                              child: const Text('Rename…'),
                            ),
                            PopupMenuItem<_SongAction>(
                              key: ValueKey<String>('song-item-duplicate-$i'),
                              value: _SongAction.duplicate,
                              enabled: songs.nextFreeSong >= 0,
                              child: const Text('Duplicate'),
                            ),
                            PopupMenuItem<_SongAction>(
                              key: ValueKey<String>('song-item-delete-$i'),
                              value: _SongAction.delete,
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
