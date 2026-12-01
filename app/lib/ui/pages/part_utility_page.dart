import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/part_strip.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Part utility: clear sequence, clear motion, copy part (from any pattern
/// and part), init part.
class PartUtilityPage extends StatelessWidget {
  const PartUtilityPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return ListenableBuilder(
      listenable: ed,
      builder: (context, _) {
        final part = ed.part;
        final n = ed.partIndex + 1;
        return PulsePageScaffold(
          title: 'Part utility',
          children: <Widget>[
            const PartStepper(),
            const SizedBox(height: 12),
            _Action(
              key: const ValueKey<String>('util-clear-seq'),
              icon: Icons.clear_all_rounded,
              title: 'Clear sequence',
              subtitle: part.hasSequence
                  ? 'Remove all steps of part $n'
                  : 'Part $n has no steps',
              onTap: part.hasSequence ? () => ed.clearSequence() : null,
            ),
            _Action(
              key: const ValueKey<String>('util-clear-motion'),
              icon: Icons.timeline_rounded,
              title: 'Clear motion',
              subtitle: part.hasMotion
                  ? 'Remove all motion lanes of part $n'
                  : 'Part $n has no motion',
              onTap: part.hasMotion ? () => ed.clearMotion() : null,
            ),
            _Action(
              key: const ValueKey<String>('util-copy'),
              icon: Icons.content_copy_rounded,
              title: 'Copy part from…',
              subtitle: 'Copy sound, steps and motion from another pattern/part '
                  'into part $n',
              onTap: () async {
                final from = await showPatternPicker(
                  context,
                  title: 'Copy from pattern',
                  selected: gb.patterns.currentIndex,
                );
                if (from == null || from < 0 || !context.mounted) return;
                final src = gb.patterns.patternAt(from);
                final fromPart = await showChoiceDialog<int>(
                  context,
                  title: 'Copy from part',
                  values: List<int>.generate(16, (i) => i),
                  labelOf: (i) => '${pad2(i + 1)}  ${src.parts[i].name}',
                );
                if (fromPart == null) return;
                ed.copyPartFrom(from, fromPart);
                gb.session.message.value =
                    'Copied ${pad3(from + 1)}/${fromPart + 1} → part $n';
              },
            ),
            _Action(
              key: const ValueKey<String>('util-init'),
              icon: Icons.restart_alt_rounded,
              title: 'Init part sound',
              subtitle: 'Reset the sound of part $n to the default kit (keeps '
                  'steps)',
              onTap: () async {
                final ok = await confirm(
                  context,
                  title: 'Init part $n?',
                  message: 'The sound is reset to the default kit (undoable).',
                  action: 'Init',
                  destructive: true,
                );
                if (ok) ed.initPart();
              },
            ),
            const SizedBox(height: 12),
            Text(
              'All actions can be undone with UNDO.',
              style: TextStyle(color: Pc.textMuted, fontSize: 12),
            ),
          ],
        );
      },
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    color: Pc.panelRaised,
    child: ListTile(
      enabled: onTap != null,
      leading: Icon(icon, color: Pc.accent),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: onTap,
    ),
  );
}
