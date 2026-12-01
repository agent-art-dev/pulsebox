import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import 'menu.dart';

/// Pattern sets editor: 4 groups (A–D) × 16 pads.
class PatternSetsPage extends StatefulWidget {
  const PatternSetsPage({super.key});

  @override
  State<PatternSetsPage> createState() => _PatternSetsPageState();
}

class _PatternSetsPageState extends State<PatternSetsPage> {
  int _group = 0;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    return ListenableBuilder(
      listenable: pc,
      builder: (context, _) => PulsePageScaffold(
        title: 'Pattern sets',
        children: <Widget>[
          Text(
            'In PATTERN SET pad mode the 16 pads select these patterns '
            '(step buttons choose group A–D). Long-press a pad there to assign '
            'the current pattern.',
            style: TextStyle(color: Pc.textMuted, fontSize: 13),
          ),
          const SizedBox(height: 12),
          ChoiceRow<int>(
            values: const <int>[0, 1, 2, 3],
            selected: _group,
            labelOf: (g) => 'GROUP ${String.fromCharCode(65 + g)}',
            onSelected: (g) {
              setState(() => _group = g);
              gb.performance.setPatternSetGroup(g);
            },
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, c) {
              final cols = c.maxWidth >= 640 ? 4 : 2;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (var pad = 0; pad < Project.patternSetPads; pad++)
                    SizedBox(
                      width: (c.maxWidth - 8 * (cols - 1)) / cols,
                      child: _SetSlot(
                        key: ValueKey<String>('set-$_group-$pad'),
                        group: _group,
                        pad: pad,
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SetSlot extends StatelessWidget {
  const _SetSlot({super.key, required this.group, required this.pad});

  final int group;
  final int pad;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    final idx = pc.patternSet(group, pad);
    final label = '${String.fromCharCode(65 + group)}${pad + 1}';
    return Material(
      color: Pc.panelRaised,
      borderRadius: BorderRadius.circular(8),
      child: ListTile(
        dense: true,
        leading: Text(
          label,
          style: TextStyle(
            color: Pc.accent,
            fontWeight: FontWeight.w800,
          ),
        ),
        title: Text(
          idx == null ? '—' : '${pad3(idx + 1)} ${pc.nameOf(idx)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: idx == null
            ? null
            : IconButton(
                tooltip: 'Clear $label',
                onPressed: () => pc.assignPatternSet(group, pad, null),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
        onTap: () async {
          final i = await showPatternPicker(
            context,
            title: 'Pattern for $label',
            selected: idx,
            allowNone: true,
          );
          if (i == null) return;
          pc.assignPatternSet(group, pad, i == kNoPattern ? null : i);
        },
      ),
    );
  }
}
