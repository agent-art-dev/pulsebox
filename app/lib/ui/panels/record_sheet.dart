import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../pages/menu.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/select.dart';
import 'recording.dart';
import 'transport_panel.dart';

/// "Record & tempo" sheet, opened from the top bar: the ⏺ audio recorder
/// (source, record / pause / stop → Recordings library), the event recorder, click / count-in, tempo lock, auto
/// BPM and transpose. (Note recording is "● Rec notes" in the Pads tile.)
Future<void> showRecordSheet(BuildContext context) {
  final gb = SessionScope.of(context);
  final ui = UiScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionScope(
      groovebox: gb,
      child: UiScope(state: ui, child: const RecordSheet()),
    ),
  );
}

class RecordSheet extends StatelessWidget {
  const RecordSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      key: const ValueKey<String>('record-sheet'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Record & tempo',
            style: PulseText.title.copyWith(fontSize: 18),
          ),
          const SizedBox(height: 12),
          const SheetSection(
            title: 'Record audio ⏺',
            subtitle: 'Records what you hear (or the microphone). Stop saves it '
                'automatically to Recordings – play, download WAV or use it as '
                'a sample there. To record notes into parts, use '
                '● Rec notes in the Pads tile.',
            child: RecordAudioControl(),
          ),
          SheetSection(
            title: 'Event recorder',
            subtitle: 'Record and replay a whole performance.',
            child: _EventsRow(),
          ),
          const SheetSection(
            title: 'Click & count-in',
            subtitle: 'Rec 1 / Rec 2 count in one or two bars before recording.',
            child: _ClickChoice(),
          ),
          const SheetSection(
            title: 'Tempo',
            child: Row(
              children: <Widget>[
                Expanded(child: TempoLockButton()),
                SizedBox(width: 8),
                Expanded(child: AutoBpmButton()),
              ],
            ),
          ),
          const SheetSection(
            title: 'Transpose',
            subtitle: 'Live transpose of the synth parts (not saved).',
            child: TransposeControl(),
          ),
        ],
      ),
    );
  }
}

/// A titled group inside a bottom sheet.
class SheetSection extends StatelessWidget {
  const SheetSection({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            header: true,
            child: Text(title, style: PulseText.title),
          ),
          if (subtitle != null) ...<Widget>[
            const SizedBox(height: 2),
            Text(subtitle!, style: PulseText.muted),
          ],
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class _EventsRow extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final ev = SessionScope.of(context).events;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[ev.recording, ev.playingIndex]),
      builder: (context, _) {
        final rec = ev.recording.value;
        final playing = ev.playingIndex.value != null;
        return LampButton(
          key: const ValueKey<String>('rec-events'),
          label: rec
              ? 'Event recorder · recording'
              : (playing ? 'Event recorder · playing' : 'Open event recorder'),
          icon: Icons.event_note_rounded,
          lit: rec || playing,
          blink: rec,
          color: rec ? Pc.record : Pc.play,
          onPressed: () => unawaited(openPage(context, PulsePage.events)),
        );
      },
    );
  }
}

class _ClickChoice extends StatelessWidget {
  const _ClickChoice();

  @override
  Widget build(BuildContext context) {
    final sc = SessionScope.of(context).settings;
    return Select<MetronomeMode>(
      listenable: sc,
      debugLabel: 'click-mode',
      select: () => sc.settings.metronomeMode,
      builder: (context, mode, _) => ChoiceRow<MetronomeMode>(
        key: const ValueKey<String>('rec-click'),
        values: MetronomeMode.values,
        selected: mode,
        labelOf: (m) => m.label,
        semanticPrefix: 'Click',
        onSelected: sc.setMetronomeMode,
      ),
    );
  }
}
