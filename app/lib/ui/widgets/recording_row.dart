import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/recording.dart' show formatRecTime;
import 'param_controls.dart';

String _2(int v) => v.toString().padLeft(2, '0');

/// `2026-11-30 19:15`.
String formatRecDate(DateTime t) =>
    '${t.year}-${_2(t.month)}-${_2(t.day)} ${_2(t.hour)}:${_2(t.minute)}';

/// `512 KB`, `1.4 MB`.
String formatBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).round()} KB';
  return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
}

IconData recordingIcon(RecordingSource s) => switch (s) {
  RecordingSource.master => Icons.speaker_rounded,
  RecordingSource.mic => Icons.mic_rounded,
  RecordingSource.resample => Icons.loop_rounded,
  RecordingSource.events => Icons.event_note_rounded,
};

/// Metadata lines of [e] (date/time, source, duration, BPM, pattern/song,
/// format, size).
List<String> recordingFacts(RecordingEntry e) => <String>[
  formatRecDate(e.createdAt),
  e.source.label,
  formatRecTime(e.duration),
  if (e.bpm != null) '${e.bpm!.toStringAsFixed(e.bpm! % 1 == 0 ? 0 : 1)} BPM',
  if (e.song != null) 'Song ${e.song}',
  if (e.pattern != null) e.pattern!,
  if (e is AudioRecordingEntry) ...<String>[
    '${(e.meta.sampleRate / 1000).toStringAsFixed(e.meta.sampleRate % 1000 == 0 ? 0 : 1)} kHz · '
        '${e.meta.channels == 2 ? 'stereo' : 'mono'}',
    formatBytes(e.meta.wavBytes),
  ],
  if (e is EventRecordingEntry) '${e.eventCount} events',
];

/// Play / stop of one entry (audio preview or event playback).
class RecordingPlayButton extends StatelessWidget {
  const RecordingPlayButton({super.key, required this.entry});

  final RecordingEntry entry;

  @override
  Widget build(BuildContext context) {
    final r = SessionScope.of(context).recordings;
    return ValueListenableBuilder<String?>(
      valueListenable: r.previewing,
      builder: (context, id, _) {
        final playing = id == entry.id;
        return IconButton(
          tooltip: playing
              ? 'Stop'
              : (entry is EventRecordingEntry ? 'Play back in the app' : 'Play preview'),
          onPressed: () {
            final gb = SessionScope.of(context);
            if (gb.needsAudioUnlock) unawaited(gb.unlockAudio().catchError((Object _) {}));
            playing ? r.stopPreview() : unawaited(r.play(entry));
          },
          icon: Icon(
            playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
            color: playing ? Pc.record : Pc.play,
          ),
        );
      },
    );
  }
}

/// Compact row: icon, name, date · duration · source, play.
class RecordingRow extends StatelessWidget {
  const RecordingRow({super.key, required this.entry, this.onTap, this.trailing});

  final RecordingEntry entry;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: <Widget>[
            Icon(recordingIcon(e.source), size: 20, color: Pc.textMuted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    e.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PulseText.body.copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${formatRecDate(e.createdAt)} · ${formatRecTime(e.duration)} · ${e.source.label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PulseText.muted.copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
            RecordingPlayButton(entry: e),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// Waveform of an audio recording with the preview position.
class RecordingWaveform extends StatefulWidget {
  const RecordingWaveform({super.key, required this.meta, this.height = 56});

  final AudioRecordingMeta meta;
  final double height;

  @override
  State<RecordingWaveform> createState() => _RecordingWaveformState();
}

class _RecordingWaveformState extends State<RecordingWaveform> {
  Float32List? _peaks;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(RecordingWaveform old) {
    super.didUpdateWidget(old);
    if (old.meta.id != widget.meta.id) _load();
  }

  void _load() {
    final r = SessionScope.of(context).recordings;
    final have = r.peaksOf(widget.meta.id);
    if (have != null) {
      _peaks = have;
      return;
    }
    final id = widget.meta.id;
    unawaited(r.loadPeaks(id).then((p) {
      if (mounted && widget.meta.id == id) setState(() => _peaks = p);
    }));
  }

  @override
  Widget build(BuildContext context) {
    final r = SessionScope.of(context).recordings;
    final secs = widget.meta.duration.inMicroseconds / 1e6;
    return Semantics(
      label: 'Waveform of ${widget.meta.name}. Tap to play from a position.',
      child: GestureDetector(
        onTapUp: (d) {
          final box = context.findRenderObject() as RenderBox?;
          final w = box?.size.width ?? 1;
          final at = (d.localPosition.dx / w).clamp(0.0, 1.0).toDouble() * secs;
          unawaited(r.play(AudioRecordingEntry(widget.meta), fromSeconds: at));
        },
        child: RepaintBoundary(
          child: SizedBox(
            height: widget.height,
            width: double.infinity,
            child: CustomPaint(
              painter: _WavePainter(
                peaks: _peaks,
                id: widget.meta.id,
                previewing: r.previewing,
                position: r.previewPosition,
                seconds: secs,
                wave: Pc.accent,
                head: Pc.record,
                track: Pc.panelRaised,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.peaks,
    required this.id,
    required this.previewing,
    required this.position,
    required this.seconds,
    required this.wave,
    required this.head,
    required this.track,
  }) : super(repaint: Listenable.merge(<Listenable>[previewing, position]));

  final Float32List? peaks;
  final String id;
  final ValueListenable<String?> previewing;
  final ValueListenable<double> position;
  final double seconds;
  final Color wave;
  final Color head;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
      Paint()..color = track,
    );
    final p = peaks;
    final mid = size.height / 2;
    if (p != null && p.length >= 2) {
      final n = p.length ~/ 2;
      final w = size.width / n;
      final paint = Paint()
        ..color = wave
        ..strokeWidth = w < 1 ? 1 : w * 0.8;
      for (var i = 0; i < n; i++) {
        final x = (i + 0.5) * w;
        final top = mid - p[2 * i + 1].clamp(0.0, 1.0).toDouble() * mid;
        final bottom = mid - p[2 * i].clamp(-1.0, 0.0).toDouble() * mid;
        canvas.drawLine(Offset(x, top), Offset(x, bottom < top + 1 ? top + 1 : bottom), paint);
      }
    } else {
      canvas.drawLine(Offset(0, mid), Offset(size.width, mid), Paint()..color = wave.withValues(alpha: 0.4));
    }
    if (previewing.value == id && seconds > 0) {
      final x = (position.value / seconds).clamp(0.0, 1.0).toDouble() * size.width;
      canvas.drawRect(Rect.fromLTWH(x - 1, 0, 2, size.height), Paint()..color = head);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      !identical(old.peaks, peaks) ||
      old.id != id ||
      old.seconds != seconds ||
      old.wave != wave ||
      old.head != head ||
      old.track != track;
}

/// Rename dialog for [entry].
Future<void> renameRecording(BuildContext context, RecordingEntry entry) async {
  final r = SessionScope.of(context).recordings;
  final n = await showTextInputDialog(
    context,
    title: 'Rename recording',
    initial: entry.name,
    maxLength: 64,
  );
  if (n != null) await r.rename(entry, n);
}

/// Deletes [entry] and offers "Undo" in a snackbar.
Future<void> deleteRecording(BuildContext context, RecordingEntry entry) async {
  final r = SessionScope.of(context).recordings;
  final messenger = ScaffoldMessenger.maybeOf(context);
  await r.delete(entry);
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        key: const ValueKey<String>('rec-deleted-toast'),
        content: Text('Deleted "${entry.name}"'),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(label: 'Undo', onPressed: () => unawaited(r.undoDelete())),
      ),
    );
}
