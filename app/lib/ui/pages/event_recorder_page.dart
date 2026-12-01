import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

String _dur(Duration d) {
  final m = d.inMinutes;
  final s = d.inSeconds % 60;
  final t = (d.inMilliseconds % 1000) ~/ 100;
  return '$m:${s.toString().padLeft(2, '0')}.$t';
}

/// Event recorder / player: record performances (pattern changes, pads,
/// knobs, tempo, mutes…), list, play, rename, delete.
class EventRecorderPage extends StatelessWidget {
  const EventRecorderPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ev = SessionScope.of(context).events;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[ev, ev.recording, ev.playingIndex]),
      builder: (context, _) {
        final rec = ev.recording.value;
        final playing = ev.playingIndex.value;
        return PulsePageScaffold(
          title: 'Event recorder',
          children: <Widget>[
            Text(
              'Records what you play – pattern changes, transport, pads, knob '
              'moves, MFX/arp, tempo, mutes and step jumps – and plays it back.',
              style: TextStyle(color: Pc.textMuted, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: LampButton(
                    key: const ValueKey<String>('event-rec'),
                    label: rec ? 'STOP RECORDING' : 'RECORD EVENTS',
                    icon: rec ? Icons.stop_rounded : Icons.fiber_manual_record,
                    lit: rec,
                    blink: rec,
                    color: Pc.record,
                    onPressed: rec ? () => ev.stopRecording() : ev.startRecording,
                  ),
                ),
                const SizedBox(width: 12),
                ValueListenableBuilder<Duration>(
                  valueListenable: ev.position,
                  builder: (context, d, _) => Text(
                    rec || playing != null ? _dur(d) : '0:00.0',
                    style: PulseText.lcd.copyWith(fontSize: 18),
                  ),
                ),
              ],
            ),
            PageSection('Recordings (${ev.recordings.length})'),
            if (ev.recordings.isEmpty)
              Text(
                'No recordings yet.',
                style: TextStyle(color: Pc.textMuted),
              ),
            for (var i = 0; i < ev.recordings.length; i++)
              Card(
                color: Pc.panelRaised,
                child: ListTile(
                  key: ValueKey<String>('event-$i'),
                  leading: IconButton.filledTonal(
                    tooltip: playing == i ? 'Stop' : 'Play',
                    onPressed: playing == i ? ev.stopPlayback : () => ev.play(i),
                    icon: Icon(
                      playing == i ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    ),
                  ),
                  title: Text(ev.recordings[i].name),
                  subtitle: Text(
                    '${_dur(ev.recordings[i].length)} · '
                    '${ev.recordings[i].events.length} events',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      IconButton(
                        tooltip: 'Rename',
                        onPressed: () async {
                          final n = await showTextInputDialog(
                            context,
                            title: 'Rename recording',
                            initial: ev.recordings[i].name,
                          );
                          if (n != null) ev.rename(i, n);
                        },
                        icon: const Icon(Icons.edit_rounded),
                      ),
                      IconButton(
                        tooltip: 'Delete',
                        onPressed: () async {
                          final ok = await confirm(
                            context,
                            title: 'Delete recording?',
                            message: '"${ev.recordings[i].name}" is deleted.',
                            action: 'Delete',
                            destructive: true,
                          );
                          if (ok) ev.delete(i);
                        },
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
