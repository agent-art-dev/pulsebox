import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/recording.dart';
import '../widgets/common.dart';
import '../widgets/recording_row.dart';
import 'menu.dart';

enum _Filter {
  all('All'),
  audio('Audio'),
  events('Events');

  const _Filter(this.label);
  final String label;
}

/// Recordings library (UX v5 §1): audio recordings (⏺ in the top bar) and
/// event recordings, with metadata, preview, download WAV, rename, use as
/// sample and delete (undo).
class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key});

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> {
  _Filter _filter = _Filter.all;
  /// Ids of the entries showing details and actions (several at once).
  final Set<String> _expanded = <String>{};

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final r = gb.recordings;
    return ListenableBuilder(
      listenable: r.entriesListenable,
      builder: (context, _) {
        final all = r.entries;
        final list = <RecordingEntry>[
          for (final e in all)
            if (_filter == _Filter.all ||
                (_filter == _Filter.audio) == (e is AudioRecordingEntry))
              e,
        ];
        return PulsePageScaffold(
          title: 'Recordings',
          children: <Widget>[
            Text(
              '⏺ in the top bar records what you hear (or the microphone); '
              'Stop saves it here automatically. Event recordings replay a '
              'performance inside the app. Tap an entry for details and actions.',
              style: PulseText.muted,
            ),
            const SizedBox(height: 12),
            const RecordAudioControl(),
            if (!r.persistent) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                'This browser does not allow storing audio: recordings are '
                'kept until you reload. Download them as WAV to keep them.',
                style: PulseText.muted.copyWith(color: Pc.record),
              ),
            ],
            const SizedBox(height: 12),
            ChoiceRow<_Filter>(
              key: const ValueKey<String>('recordings-filter'),
              values: _Filter.values,
              selected: _filter,
              labelOf: (f) => f.label,
              semanticPrefix: 'Show',
              onSelected: (f) => setState(() => _filter = f),
            ),
            const SizedBox(height: 8),
            if (list.isEmpty)
              Padding(
                key: const ValueKey<String>('recordings-empty'),
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  all.isEmpty
                      ? 'No recordings yet – tap ⏺ in the top bar to record '
                            'audio, or record a performance with the event recorder.'
                      : 'Nothing in this filter.',
                  textAlign: TextAlign.center,
                  style: PulseText.muted,
                ),
              ),
            for (var i = 0; i < list.length; i++)
              _EntryCard(
                key: ValueKey<String>('rec-entry-$i'),
                index: i,
                entry: list[i],
                expanded: _expanded.contains(list[i].id),
                onToggle: () => setState(() {
                  if (!_expanded.remove(list[i].id)) _expanded.add(list[i].id);
                }),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => unawaited(openPage(context, PulsePage.events)),
                icon: const Icon(Icons.event_note_rounded),
                label: const Text('Event recorder…'),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    super.key,
    required this.index,
    required this.entry,
    required this.expanded,
    required this.onToggle,
  });

  final int index;
  final RecordingEntry entry;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final r = gb.recordings;
    final e = entry;
    Widget action(String key, IconData icon, String label, VoidCallback onTap) => OutlinedButton.icon(
      key: ValueKey<String>('$key-$index'),
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
      decoration: BoxDecoration(
        color: Pc.panel,
        borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
        border: Border.all(color: expanded ? Pc.accent : Pc.panelEdge),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          RecordingRow(
            entry: e,
            onTap: onToggle,
            trailing: IconButton(
              key: ValueKey<String>('rec-more-$index'),
              tooltip: expanded ? 'Hide details' : 'Details and actions',
              onPressed: onToggle,
              icon: Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded),
            ),
          ),
          if (expanded) ...<Widget>[
            const SizedBox(height: 6),
            if (e is AudioRecordingEntry) ...<Widget>[
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: RecordingWaveform(meta: e.meta),
              ),
              const SizedBox(height: 6),
            ],
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final f in recordingFacts(e))
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Pc.panelRaised,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(f, style: PulseText.muted.copyWith(fontSize: 12)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                if (e is AudioRecordingEntry) ...<Widget>[
                  action('rec-download', Icons.file_download_rounded, 'Download WAV', () async {
                    final path = await r.download(e.id);
                    if (path != null) gb.session.message.value = 'Saved $path';
                  }),
                  action('rec-sample', Icons.graphic_eq_rounded, 'Use as sample', () async {
                    final s = await r.useAsSample(e.id);
                    if (s != null) {
                      gb.session.message.value =
                          'Sample ${pad3(s.slot + 1)} assigned to part ${gb.partEditor.partIndex + 1}';
                    }
                  }),
                ],
                action('rec-rename', Icons.edit_rounded, 'Rename', () => unawaited(renameRecording(context, e))),
                action('rec-delete', Icons.delete_outline_rounded, 'Delete', () => unawaited(deleteRecording(context, e))),
              ],
            ),
            const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }
}
