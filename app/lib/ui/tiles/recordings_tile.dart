import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../pages/menu.dart';
import '../widgets/common.dart';
import '../widgets/recording_row.dart';

/// Recordings tile (UX v5 §1): the latest audio / event recordings with
/// play, plus the way into the library. Empty state explains ⏺.
class RecordingsTile extends StatelessWidget {
  const RecordingsTile({super.key});

  static const int shown = 3;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final r = gb.recordings;
    return ListenableBuilder(
      listenable: r.entriesListenable,
      builder: (context, _) {
        final all = r.entries;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (all.isEmpty)
              Padding(
                key: const ValueKey<String>('recordings-tile-empty'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No recordings yet – tap ⏺ in the top bar to record what you '
                  'hear. Stop saves it here.',
                  style: PulseText.muted,
                ),
              )
            else
              for (final e in all.take(shown))
                RecordingRow(
                  entry: e,
                  onTap: () => unawaited(openPage(context, PulsePage.recordings)),
                ),
            const SizedBox(height: 6),
            LampButton(
              key: const ValueKey<String>('recordings-open'),
              label: all.isEmpty ? 'Open Recordings' : 'All recordings (${all.length})',
              icon: Icons.library_music_outlined,
              lamp: false,
              onPressed: () => unawaited(openPage(context, PulsePage.recordings)),
            ),
          ],
        );
      },
    );
  }
}
