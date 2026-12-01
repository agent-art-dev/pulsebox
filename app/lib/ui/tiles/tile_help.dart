import 'package:material_ui/material_ui.dart';

import '../../theme/pulse_theme.dart';
import 'tile_layout.dart';

/// Short help per tile (UX v5 §6: ⓘ in the tile menu).
String tileHelp(TileId t) => switch (t.name) {
  'masterFx' => 'Touch pad for the master effect: X/Y change the sound while you hold it. '
      'With ● Rec notes on (Pads tile), the movement is recorded as motion.',
  'patterns' => 'Choose, create and copy patterns. A pattern holds the steps and sounds of all parts.',
  'parts' => 'All parts of the pattern: select, mute, solo and level.',
  'sound' => 'Sound of the selected part: oscillator, filter, modulation, amp and insert FX.',
  'pads' => 'Play the parts. ● Rec notes records what you play – pads and knob moves – as steps into '
      'the part you play (Trigger mode: each pad into its own part; Keyboard/Chord: the selected part), as overdub. When stopped, playback starts after a one-bar count-in; tap again '
      'to stop recording (playback keeps running). Each take is one undo step. Shortcut: Shift+R.',
  'steps' => 'Step sequencer of the selected part: tap to set or clear a step, long-press for details.',
  'touch' => 'Touch pad: play notes of the selected part in the pattern\'s scale.',
  'fxSlots' => 'Effect slots: choose effects and their parameters.',
  'song' => 'Songs play patterns in order.',
  'sampler' => 'Record, resample or import WAV samples and assign them to the selected part.',
  'ribbon' => 'Touch the ribbon to play the selected part (shown on the right) over the running pattern. '
      'To record: turn on REC (it mirrors ● Rec notes in the Pads tile; when stopped it also starts '
      'playback with count-in) – the notes appear in the Steps of that part.',
  'tube' => 'Tube saturation on the master output.',
  'recordings' => 'Your recordings: audio from ⏺ in the top bar (saved automatically when you stop) '
      'and event recordings. Play, download WAV, rename, use as sample or delete.',
  _ => t.title,
};

Future<void> showTileHelp(BuildContext context, TileId t) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    key: ValueKey<String>('tile-help-dialog-${t.name}'),
    title: Row(
      children: <Widget>[
        Icon(t.icon, color: Pc.accent),
        const SizedBox(width: 8),
        Flexible(child: Text(t.title)),
      ],
    ),
    content: Text(tileHelp(t), style: PulseText.body),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('OK'),
      ),
    ],
  ),
);
