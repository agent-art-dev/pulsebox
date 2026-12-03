import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../tiles/song_tile.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';
import 'menu.dart';

/// Song editor (UX v5 §3): the song as a vertical playlist of blocks
/// (drag the handle to reorder, −/+ repeats, menu: play from here,
/// duplicate, delete), + BLOCK, EXPORT WAV and a collapsed **Advanced**
/// section: tempo / transpose / mutes per block, song tempo + lock, mute
/// hold, next song, song event recording (with explanation), tools.
class SongPage extends StatefulWidget {
  const SongPage({super.key});

  @override
  State<SongPage> createState() => _SongPageState();
}

class _SongPageState extends State<SongPage> {
  bool _advanced = false;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    final sl = gb.slices;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Song'),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('song-export-action'),
            tooltip: 'Export song as WAV',
            onPressed: () => unawaited(exportSongFlow(context)),
            icon: const Icon(Icons.file_download_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Select<(List<SongBlock>, int, PatternListSlice)>(
              listenable: Listenable.merge(<Listenable>[
                songs,
                songs.position,
                songs.playingSong,
                sl.patternList,
              ]),
              equals: (a, b) =>
                  identical(a.$1, b.$1) && a.$2 == b.$2 && identical(a.$3, b.$3),
              debugLabel: 'song-page',
              select: () => (songs.blocks, songs.playingBlock, sl.patternList.value),
              builder: (context, st, _) {
                final (blocks, playingBlock, _) = st;
                return ReorderableListView.builder(
                  key: const PageStorageKey<String>('song-page'),
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                  buildDefaultDragHandles: false,
                  header: const _PageHeader(),
                  footer: _PageFooter(
                    advanced: _advanced,
                    onAdvanced: () => setState(() => _advanced = !_advanced),
                  ),
                  itemCount: blocks.length,
                  onReorderItem: songs.moveBlock,
                  itemBuilder: (context, i) => _BlockRow(
                    key: ValueKey<String>('song-row-$i'),
                    block: blocks[i],
                    playing: i == playingBlock,
                    advanced: _advanced,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _PageHeader extends StatelessWidget {
  const _PageHeader();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SongTitleBar(),
        const SizedBox(height: 8),
        const SongPlayBar(),
        const PageSection('Blocks'),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'The song plays the blocks from top to bottom; each block repeats '
            'its pattern ×N times. Drag ⠿ to reorder.',
            style: PulseText.muted,
          ),
        ),
      ],
    );
  }
}

class _PageFooter extends StatelessWidget {
  const _PageFooter({required this.advanced, required this.onAdvanced});

  final bool advanced;
  final VoidCallback onAdvanced;

  @override
  Widget build(BuildContext context) {
    final songs = SessionScope.of(context).songs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (songs.blocks.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'No blocks yet. Tap + BLOCK and choose a pattern.',
              key: const ValueKey<String>('song-empty'),
              style: PulseText.body,
            ),
          ),
        Row(
          children: <Widget>[
            const Expanded(child: AddBlockButton(height: 44, width: null)),
            const SizedBox(width: 6),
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
          ],
        ),
        const SizedBox(height: 16),
        Semantics(
          button: true,
          expanded: advanced,
          label: 'Advanced song settings',
          excludeSemantics: true,
          onTap: onAdvanced,
          child: InkWell(
            key: const ValueKey<String>('song-advanced'),
            borderRadius: BorderRadius.circular(8),
            onTap: onAdvanced,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: <Widget>[
                  Icon(Icons.tune_rounded, color: Pc.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('Advanced', style: PulseText.title),
                        Text(
                          'Tempo, transpose and mutes per block, song events, next song',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: PulseText.muted,
                        ),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: advanced ? 0.5 : 0,
                    duration: PulseTheme.motion,
                    child: Icon(Icons.expand_more_rounded, color: Pc.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (advanced) const _AdvancedSection(),
      ],
    );
  }
}

enum _BlockAction { play, duplicate, delete }

/// One block of the playlist (page).
class _BlockRow extends StatelessWidget {
  const _BlockRow({
    super.key,
    required this.block,
    required this.playing,
    required this.advanced,
  });

  final SongBlock block;
  final bool playing;
  final bool advanced;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    final i = block.index;
    final p = block.position;
    final full = songs.song.length >= Song.maxPositions;
    final mutes = p.mutes;
    var muteCount = 0;
    if (mutes != null) {
      for (var k = 0; k < 16; k++) {
        muteCount += (mutes >> k) & 1;
      }
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(0, 2, 0, 2),
      decoration: BoxDecoration(
        color: playing ? Color.alphaBlend(Pc.play.withValues(alpha: 0.12), Pc.panel) : Pc.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: playing ? Pc.play : Pc.panelEdge),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              ReorderableDragStartListener(
                index: i,
                child: SizedBox(
                  key: ValueKey<String>('song-row-handle-$i'),
                  width: 36,
                  height: 44,
                  child: Icon(Icons.drag_indicator_rounded, color: Pc.textMuted),
                ),
              ),
              Container(
                width: 5,
                height: 28,
                decoration: BoxDecoration(
                  color: songBlockColor(p.pattern),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InkWell(
                  key: ValueKey<String>('song-row-pattern-$i'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () async {
                    final n = await pickBlockPattern(
                      context,
                      title: 'Pattern of block ${i + 1}',
                      selected: p.pattern,
                    );
                    if (n != null && n >= 0) songs.setBlockPattern(i, n);
                  },
                  child: SizedBox(
                    height: 44,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${Project.patternLabel(p.pattern)}  ${gb.patterns.nameOf(p.pattern)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Pc.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (playing) Icon(Icons.play_arrow_rounded, color: Pc.play, size: 18),
              IconButton(
                key: ValueKey<String>('song-row-minus-$i'),
                tooltip: 'Fewer repeats',
                visualDensity: VisualDensity.compact,
                onPressed: block.repeats > 1
                    ? () => songs.setBlockRepeats(i, block.repeats - 1)
                    : null,
                icon: const Icon(Icons.remove_rounded, size: 20),
              ),
              SizedBox(
                width: 34,
                child: Text(
                  '×${block.repeats}',
                  key: ValueKey<String>('song-row-count-$i'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Pc.text, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                key: ValueKey<String>('song-row-plus-$i'),
                tooltip: 'More repeats',
                visualDensity: VisualDensity.compact,
                onPressed: full ? null : () => songs.setBlockRepeats(i, block.repeats + 1),
                icon: const Icon(Icons.add_rounded, size: 20),
              ),
              PopupMenuButton<_BlockAction>(
                key: ValueKey<String>('song-row-menu-$i'),
                tooltip: 'Block ${i + 1} options',
                onSelected: (a) {
                  switch (a) {
                    case _BlockAction.play:
                      songs.playBlock(i);
                    case _BlockAction.duplicate:
                      songs.duplicateBlock(i);
                    case _BlockAction.delete:
                      songs.deleteBlock(i);
                      showUndoToast(context, 'Block ${i + 1} deleted');
                  }
                },
                itemBuilder: (context) => <PopupMenuEntry<_BlockAction>>[
                  const PopupMenuItem<_BlockAction>(
                    value: _BlockAction.play,
                    child: Text('Play from here'),
                  ),
                  PopupMenuItem<_BlockAction>(
                    key: ValueKey<String>('song-row-duplicate-$i'),
                    value: _BlockAction.duplicate,
                    enabled: songs.song.length + block.repeats <= Song.maxPositions,
                    child: const Text('Duplicate'),
                  ),
                  PopupMenuItem<_BlockAction>(
                    key: ValueKey<String>('song-row-delete-$i'),
                    value: _BlockAction.delete,
                    child: const Text('Delete'),
                  ),
                ],
              ),
            ],
          ),
          if (advanced)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    flex: 3,
                    child: ValueStepper(
                      key: ValueKey<String>('song-row-transpose-$i'),
                      label: 'TRANSPOSE',
                      value: p.noteOffset == 0
                          ? '0'
                          : '${p.noteOffset > 0 ? '+' : ''}${p.noteOffset}',
                      height: 44,
                      onPrevious: p.noteOffset > -24
                          ? () => songs.setBlockTranspose(i, p.noteOffset - 1)
                          : null,
                      onNext: p.noteOffset < 24
                          ? () => songs.setBlockTranspose(i, p.noteOffset + 1)
                          : null,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 2,
                    child: _Chip(
                      key: ValueKey<String>('song-row-tempo-$i'),
                      label: 'TEMPO',
                      value: p.bpm == null ? 'PATTERN' : p.bpm!.toStringAsFixed(1),
                      onTap: () async {
                        final t = await showTextInputDialog(
                          context,
                          title: 'Tempo of block ${i + 1}',
                          initial: p.bpm?.toStringAsFixed(1) ?? '',
                          label: 'BPM (empty = pattern tempo)',
                        );
                        if (t == null) return;
                        songs.setBlockBpm(i, double.tryParse(t.trim()));
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 2,
                    child: _Chip(
                      key: ValueKey<String>('song-row-mutes-$i'),
                      label: 'MUTES',
                      value: mutes == null ? 'PATTERN' : '$muteCount muted',
                      tooltip: mutes == null
                          ? 'Tap: store the current mutes in this block'
                          : 'Tap: use the pattern mutes again',
                      onTap: () => mutes == null
                          ? songs.captureBlockMutes(i)
                          : songs.setBlockMutes(i, null),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Song-wide advanced settings, event recording and tools.
class _AdvancedSection extends StatelessWidget {
  const _AdvancedSection();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final songs = gb.songs;
    return Select<(double, bool, bool, int?, int)>(
      listenable: songs,
      debugLabel: 'song-advanced',
      select: () {
        final s = songs.song;
        return (s.bpm, s.tempoLock, s.muteHold, s.nextSong, s.events.length);
      },
      builder: (context, s, _) {
        final (bpm, lock, hold, next, events) = s;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const PageSection('Tempo & mutes'),
            SwitchListTile(
              key: const ValueKey<String>('song-tempo-lock'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Song tempo for every block'),
              subtitle: const Text('Ignores pattern and block tempos'),
              value: lock,
              onChanged: songs.setTempoLock,
            ),
            SliderRow(
              label: 'Song tempo',
              value: bpm,
              min: 20,
              max: 300,
              format: (v) => '${v.toStringAsFixed(1)} BPM',
              onChangeStart: gestureStart(gb, #songBpm),
              onChangeEnd: gestureEnd(gb, #songBpm),
              onChanged: (v) => songs.setBpm((v * 10).roundToDouble() / 10),
            ),
            SwitchListTile(
              key: const ValueKey<String>('song-mute-hold'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep live mutes'),
              subtitle: const Text('Mutes you set while playing stay across blocks'),
              value: hold,
              onChanged: songs.setMuteHold,
            ),
            ListTile(
              key: const ValueKey<String>('song-next-song'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Next song'),
              subtitle: Text(
                next == null
                    ? 'Stop at the end'
                    : '${Project.songLabel(next)} ${songs.songAt(next).name} starts after this song',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => unawaited(pickNextSong(context)),
            ),
            const PageSection('Song events'),
            Text(
              'Records what you play live while the song runs (pads, notes, '
              'ribbon, knob moves, mutes, tempo) and replays it at the same '
              'place every time. A new take replaces only the same kind of '
              'events in the recorded range. This is separate from note '
              'recording into patterns.',
              style: PulseText.body,
            ),
            const SizedBox(height: 8),
            ValueListenableBuilder<bool>(
              valueListenable: songs.recording,
              builder: (context, rec, _) => Row(
                children: <Widget>[
                  Expanded(
                    child: LampButton(
                      key: const ValueKey<String>('song-rec-events'),
                      label: rec ? 'STOP EVENT REC' : 'RECORD EVENTS',
                      icon: rec ? Icons.stop_rounded : Icons.fiber_manual_record_rounded,
                      lit: rec,
                      blink: rec,
                      color: Pc.record,
                      onPressed: songs.song.isEmpty
                          ? null
                          : () {
                              if (rec) {
                                final n = songs.stopRecording();
                                gb.session.message.value = '$n song events recorded';
                              } else {
                                if (gb.needsAudioUnlock) {
                                  unawaited(gb.unlockAudio().catchError((Object _) {}));
                                }
                                final pos = songs.position.value;
                                songs.startRecording(from: pos < 0 ? 0 : pos);
                              }
                            },
                    ),
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<String>(
                    key: const ValueKey<String>('song-erase-events'),
                    tooltip: 'Erase events',
                    enabled: events > 0,
                    icon: const Icon(Icons.delete_sweep_rounded),
                    onSelected: (name) {
                      SongEventGroup? group;
                      for (final g in SongEventGroup.values) {
                        if (g.name == name) group = g;
                      }
                      songs.eraseEvents(
                        groups: group == null ? null : <SongEventGroup>{group},
                      );
                      showUndoToast(context, 'Events erased');
                    },
                    itemBuilder: (context) => <PopupMenuEntry<String>>[
                      const PopupMenuItem<String>(value: '*', child: Text('Erase all events')),
                      for (final g in SongEventGroup.values)
                        PopupMenuItem<String>(value: g.name, child: Text('Erase ${g.name}')),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '$events recorded event${events == 1 ? '' : 's'}',
              key: const ValueKey<String>('song-event-count'),
              style: PulseText.muted,
            ),
            const PageSection('Tools'),
            ListTile(
              key: const ValueKey<String>('song-from-chain'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.link_rounded),
              title: const Text('Build from the current pattern chain'),
              onTap: () {
                final n = songs.songFromChain(gb.patterns.currentIndex);
                gb.session.message.value =
                    '$n loops from the chain of ${Project.patternLabel(gb.patterns.currentIndex)}';
              },
            ),
            ListTile(
              key: const ValueKey<String>('song-clear'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.clear_all_rounded),
              title: const Text('Clear song'),
              subtitle: const Text('Removes all blocks, events and settings'),
              onTap: () {
                songs.clearSong();
                showUndoToast(context, 'Song cleared');
              },
            ),
          ],
        );
      },
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.tooltip,
  });

  final String label;
  final String value;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    Widget chip = Semantics(
      button: true,
      label: '$label $value',
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 44,
          decoration: BoxDecoration(
            color: Pc.panelRaised,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Pc.panelEdge),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(label, style: PulseText.caption),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  maxLines: 1,
                  style: TextStyle(
                    color: Pc.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (tooltip != null) chip = Tooltip(message: tooltip, child: chip);
    return chip;
  }
}

/// Picks the song that follows the selected one (or "stop").
Future<void> pickNextSong(BuildContext context) async {
  final songs = SessionScope.of(context).songs;
  final current = songs.song.nextSong;
  final picked = await showChoiceDialog<int>(
    context,
    title: 'Next song',
    values: <int>[-1, for (var i = 0; i < Project.songCount; i++) i],
    selected: current ?? -1,
    labelOf: (i) => i < 0 ? 'Stop at the end' : '${Project.songLabel(i)}  ${songs.songAt(i).name}',
  );
  if (picked == null) return;
  songs.setNextSong(picked < 0 ? null : picked);
}

/// Renders the selected song to a WAV file (progress + cancel).
Future<void> exportSongFlow(BuildContext context) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(groovebox: gb, child: const _SongExportSheet()),
  );
}

class _SongExportSheet extends StatelessWidget {
  const _SongExportSheet();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ex = gb.export;
    final songs = gb.songs;
    final i = songs.songIndex;
    return ValueListenableBuilder<ExportStatus>(
      valueListenable: ex.status,
      builder: (context, st, _) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('EXPORT SONG (WAV / MIDI)', style: PulseText.caption),
            const SizedBox(height: 8),
            Text(
              '${Project.songLabel(i)} ${songs.song.name} · '
              '${songs.song.blocks.length} blocks · '
              '${songs.songSeconds().toStringAsFixed(1)} s',
            ),
            const SizedBox(height: 12),
            if (st.busy) ...<Widget>[
              LinearProgressIndicator(
                value: st.phase == ExportPhase.rendering ? st.progress : null,
              ),
              const SizedBox(height: 6),
              Text(
                st.phase == ExportPhase.rendering
                    ? 'Rendering… ${(st.progress * 100).round()}%'
                    : 'Saving…',
              ),
              const SizedBox(height: 6),
              OutlinedButton(
                onPressed: st.phase == ExportPhase.rendering ? ex.cancel : null,
                child: const Text('Cancel'),
              ),
            ] else ...<Widget>[
              if (st.phase == ExportPhase.done)
                Text(
                  'Saved ${st.path ?? ''}',
                  style: TextStyle(color: Pc.play),
                ),
              if (st.phase == ExportPhase.error)
                Text(
                  'Error: ${st.message ?? ''}',
                  style: TextStyle(color: Pc.record),
                ),
              const SizedBox(height: 6),
              FilledButton.icon(
                key: const ValueKey<String>('song-export-render'),
                onPressed: songs.song.isEmpty
                    ? null
                    : () async {
                        ex.resetStatus();
                        final path = await ex.exportSongAudio(i);
                        if (path != null) gb.session.message.value = 'Saved $path';
                      },
                icon: const Icon(Icons.file_download_rounded),
                label: const Text('Render & download WAV'),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                key: const ValueKey<String>('song-export-midi'),
                onPressed: songs.song.isEmpty
                    ? null
                    : () async {
                        ex.resetStatus();
                        final path = await ex.exportSongMidi(i);
                        if (path != null) gb.session.message.value = 'Saved $path';
                      },
                icon: const Icon(Icons.piano_rounded),
                label: const Text('Download MIDI file (.mid)'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
