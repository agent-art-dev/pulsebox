import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import 'menu.dart';

/// About Pulsebox, keyboard shortcuts and diagnostics.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final warn = gb.session.audioWarning;
    return PulsePageScaffold(
      title: 'About',
      children: <Widget>[
        Text(
          'PULSEBOX',
          style: TextStyle(
            color: Pc.accent,
            fontSize: 28,
            fontWeight: FontWeight.w900,
            letterSpacing: 4,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'A playable software groovebox: 16 parts, 64-step sequencer, motion '
          'sequences, touch pad, master FX, sampler and event recorder. '
          'Original design and sounds.',
          style: TextStyle(color: Pc.textMuted),
        ),
        const PageSection('Audio'),
        Text('Backend: ${audioBackend.name}'
            '${warn == null ? '' : '\nSilent mode: $warn'}'),
        ValueListenableBuilder<int>(
          valueListenable: gb.session.readouts.droppedCommands,
          builder: (context, d, _) => Text('Dropped engine commands: $d'),
        ),
        const PageSection('Keyboard shortcuts (desktop)'),
        const _Shortcut('Space', 'Play / stop'),
        const _Shortcut('Shift + R', 'Record (R is pad 12)'),
        const _Shortcut('Ctrl/Cmd + Z', 'Undo'),
        const _Shortcut('Ctrl/Cmd + Shift + Z', 'Redo'),
        const _Shortcut('1 – 8', 'Pads 1–8'),
        const _Shortcut('Q – I', 'Pads 9–16'),
        const _Shortcut('← / →', 'Previous / next part'),
        const _Shortcut('↑ / ↓', 'Next / previous bar'),
        const PageSection('Knobs'),
        const Text(
          'Drag up/down or scroll. Hold Shift (or long-press, then drag) for '
          'fine control. Double-tap resets to the default.',
        ),
      ],
    );
  }
}

class _Shortcut extends StatelessWidget {
  const _Shortcut(this.keys, this.action);

  final String keys;
  final String action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: <Widget>[
        SizedBox(
          width: 190,
          child: Text(keys, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        Expanded(child: Text(action)),
      ],
    ),
  );
}
