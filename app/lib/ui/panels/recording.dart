import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../pages/menu.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';

String formatRecTime(Duration d) {
  final m = d.inMinutes;
  final s = d.inSeconds % 60;
  final t = (d.inMilliseconds % 1000) ~/ 100;
  return '$m:${s.toString().padLeft(2, '0')}.$t';
}

Future<void> _startAudio(Groovebox gb) async {
  if (gb.needsAudioUnlock) {
    unawaited(gb.unlockAudio().catchError((Object _) {}));
  }
  await gb.recordings.start();
}

/// ⏺ Audio record button of the top bar (UX v5 §1): idle → starts recording
/// the master output (or the microphone, chosen in the Record sheet);
/// while recording → Stop & save into the Recordings library. Distinct from
/// the ● note REC of the transport.
class AudioRecordButton extends StatelessWidget {
  const AudioRecordButton({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final r = gb.recordings;
    return ValueListenableBuilder<AudioRecState>(
      valueListenable: r.state,
      builder: (context, st, _) {
        final active = st.active;
        return LampButton(
          key: const ValueKey<String>('btn-rec-audio'),
          label: '',
          icon: switch (st) {
            AudioRecState.idle => Icons.radio_button_checked_rounded,
            AudioRecState.saving => Icons.hourglass_top_rounded,
            _ => Icons.stop_rounded,
          },
          tooltip: active
              ? 'Stop audio recording and save it to Recordings'
              : 'Record audio: the master output → Recordings',
          semanticLabel: active ? 'Stop audio recording' : 'Record audio',
          lit: active,
          filled: active,
          lamp: false,
          color: Pc.record,
          height: size,
          width: size,
          onPressed: switch (st) {
            AudioRecState.idle => () => unawaited(_startAudio(gb)),
            AudioRecState.saving => null,
            _ => () => unawaited(r.stop()),
          },
        );
      },
    );
  }
}

/// Recording strip under the top bar while the ⏺ audio recorder runs: red
/// frame, state, source, timer, level, pause / resume and stop.
class AudioRecordStrip extends StatelessWidget {
  const AudioRecordStrip({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final r = gb.recordings;
    return ValueListenableBuilder<AudioRecState>(
      valueListenable: r.state,
      builder: (context, st, _) {
        if (!st.active) return const SizedBox.shrink();
        final paused = st == AudioRecState.paused;
        final saving = st == AudioRecState.saving;
        final mic = r.source.value == RecordingSource.mic;
        return Container(
          key: const ValueKey<String>('rec-audio-strip'),
          height: 44,
          margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          padding: const EdgeInsets.only(left: 10),
          decoration: BoxDecoration(
            color: Color.alphaBlend(Pc.record.withValues(alpha: 0.10), Pc.panel),
            borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
            border: Border.all(color: Pc.record, width: 2),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                paused ? Icons.pause_rounded : Icons.fiber_manual_record_rounded,
                size: 14,
                color: Pc.record,
              ),
              const SizedBox(width: 6),
              Flexible(
                flex: 3,
                child: Text(
                  saving
                      ? 'Saving…'
                      : '${paused ? 'Paused' : 'Recording'} · ${mic ? 'Mic' : 'Master'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PulseText.button.copyWith(color: Pc.text),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<Duration>(
                valueListenable: r.elapsed,
                builder: (context, d, _) => Text(
                  formatRecTime(d),
                  key: const ValueKey<String>('rec-audio-time'),
                  style: PulseText.mono.copyWith(color: Pc.text),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: RepaintBoundary(
                  child: mic
                      ? LevelBar(level: gb.session.readouts.inputLevel, height: 8)
                      : ListenableBuilder(
                          listenable: gb.session.readouts.levels,
                          builder: (context, _) => _MiniMeter(
                            level: gb.session.readouts.levels.master,
                          ),
                        ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('rec-audio-pause'),
                tooltip: paused ? 'Resume recording' : 'Pause recording',
                onPressed: saving ? null : () => unawaited(r.togglePause()),
                icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
              ),
              IconButton(
                key: const ValueKey<String>('rec-audio-stop'),
                tooltip: 'Stop and save to Recordings',
                onPressed: saving ? null : () => unawaited(r.stop()),
                icon: Icon(Icons.stop_rounded, color: Pc.record),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Shows "Recording saved · Open" when the audio recorder saved a take.
class RecordingSavedListener extends StatefulWidget {
  const RecordingSavedListener({super.key, required this.child});

  final Widget child;

  @override
  State<RecordingSavedListener> createState() => _RecordingSavedListenerState();
}

class _RecordingSavedListenerState extends State<RecordingSavedListener> {
  ValueListenable<AudioRecordingMeta?>? _saved;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = SessionScope.of(context).recordings.lastSaved;
    if (!identical(next, _saved)) {
      _saved?.removeListener(_onSaved);
      _saved = next..addListener(_onSaved);
    }
  }

  @override
  void dispose() {
    _saved?.removeListener(_onSaved);
    super.dispose();
  }

  void _onSaved() {
    final meta = _saved?.value;
    if (meta == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final secs = meta.duration.inMilliseconds / 1000;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            key: const ValueKey<String>('rec-saved-toast'),
            content: Text('Recording saved · ${secs.toStringAsFixed(1)} s'),
            duration: const Duration(seconds: 4),
            action: SnackBarAction(
              label: 'Open',
              onPressed: () => unawaited(openPage(context, PulsePage.recordings)),
            ),
          ),
        );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Audio recorder in the Record sheet: source (master / microphone),
/// record / pause / stop, and a link to the library.
class RecordAudioControl extends StatelessWidget {
  const RecordAudioControl({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final r = gb.recordings;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[r.state, r.source]),
      builder: (context, _) {
        final st = r.state.value;
        final active = st.active;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ChoiceRow<RecordingSource>(
              key: const ValueKey<String>('rec-audio-source'),
              values: const <RecordingSource>[RecordingSource.master, RecordingSource.mic],
              selected: r.source.value,
              labelOf: (s) => s == RecordingSource.mic ? 'Microphone' : 'Master output',
              semanticPrefix: 'Record from',
              onSelected: (s) {
                if (!active) r.source.value = s;
              },
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: LampButton(
                    key: const ValueKey<String>('sheet-rec-audio'),
                    label: active ? 'Stop & save' : 'Record audio',
                    icon: active ? Icons.stop_rounded : Icons.radio_button_checked_rounded,
                    lit: active,
                    color: Pc.record,
                    onPressed: st == AudioRecState.saving
                        ? null
                        : () => unawaited(active ? r.stop() : _startAudio(gb)),
                  ),
                ),
                if (active) ...<Widget>[
                  const SizedBox(width: 8),
                  LampButton(
                    key: const ValueKey<String>('sheet-rec-pause'),
                    label: st == AudioRecState.paused ? 'Resume' : 'Pause',
                    icon: st == AudioRecState.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    lamp: false,
                    onPressed: st == AudioRecState.saving ? null : () => unawaited(r.togglePause()),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder<Duration>(
                    valueListenable: r.elapsed,
                    builder: (context, d, _) => Text(formatRecTime(d), style: PulseText.mono),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey<String>('sheet-open-recordings'),
                onPressed: () => unawaited(openPage(context, PulsePage.recordings)),
                icon: const Icon(Icons.library_music_rounded),
                label: const Text('Open Recordings'),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MiniMeter extends StatelessWidget {
  const _MiniMeter({required this.level});

  final double level;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(4),
    child: SizedBox(
      height: 8,
      child: LinearProgressIndicator(
        value: level.clamp(0.0, 1.0).toDouble(),
        color: level > 0.95 ? Pc.record : Pc.play,
        backgroundColor: Pc.knobTrack,
      ),
    ),
  );
}

/// Offline render of the current pattern (N loops) → WAV download, with
/// progress and cancel.
Future<void> showAudioExportSheet(BuildContext context) {
  final gb = SessionScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(groovebox: gb, child: const _AudioExportSheet()),
  );
}

class _AudioExportSheet extends StatefulWidget {
  const _AudioExportSheet();

  @override
  State<_AudioExportSheet> createState() => _AudioExportSheetState();
}

class _AudioExportSheetState extends State<_AudioExportSheet> {
  int _loops = 2;
  int? _pattern;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ex = gb.export;
    final pc = gb.patterns;
    final pattern = _pattern ?? pc.currentIndex;
    return ValueListenableBuilder<ExportStatus>(
      valueListenable: ex.status,
      builder: (context, st, _) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('Export audio (WAV)', style: PulseText.title),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${pad3(pattern + 1)} ${pc.nameOf(pattern)}'),
              subtitle: const Text('Pattern'),
              trailing: const Icon(Icons.chevron_right),
              onTap: st.busy
                  ? null
                  : () async {
                      final i = await showPatternPicker(
                        context,
                        title: 'Pattern to export',
                        selected: pattern,
                      );
                      if (i != null && i >= 0) setState(() => _pattern = i);
                    },
            ),
            ValueStepper(
              label: 'LOOPS',
              value: '$_loops',
              height: 48,
              onPrevious: _loops > 1 && !st.busy ? () => setState(() => _loops--) : null,
              onNext: _loops < 64 && !st.busy ? () => setState(() => _loops++) : null,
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
                key: const ValueKey<String>('export-cancel'),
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
                key: const ValueKey<String>('export-render'),
                onPressed: () async {
                  ex.resetStatus();
                  final path = await ex.exportPatternAudio(pattern, loops: _loops);
                  if (path != null) gb.session.message.value = 'Saved $path';
                },
                icon: const Icon(Icons.file_download_rounded),
                label: const Text('Render & download WAV'),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                key: const ValueKey<String>('export-midi'),
                onPressed: () async {
                  ex.resetStatus();
                  final path = await ex.exportPatternMidi(pattern, loops: _loops);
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
