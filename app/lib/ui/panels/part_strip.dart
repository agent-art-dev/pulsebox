import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';

IconData oscCategoryIcon(OscCategory c) => switch (c) {
  OscCategory.kick ||
  OscCategory.snare ||
  OscCategory.tom ||
  OscCategory.perc ||
  OscCategory.clap => Icons.album_rounded,
  OscCategory.hat || OscCategory.cymbal => Icons.blur_on_rounded,
  OscCategory.synth => Icons.piano_rounded,
  OscCategory.noise => Icons.grain_rounded,
  OscCategory.sample => Icons.graphic_eq_rounded,
  OscCategory.audioIn => Icons.mic_rounded,
};

/// Compact part chooser for narrow layouts: `< 01 KICK >` with a tap list.
class PartStepper extends StatelessWidget {
  const PartStepper({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ed = gb.partEditor;
    return ListenableBuilder(
      listenable: ed,
      builder: (context, _) => ValueStepper(
        label: 'PART',
        value: '${pad2(ed.partIndex + 1)} ${ed.part.name}',
        valueColor: Pc.part(ed.partIndex),
        height: 48,
        onPrevious: () => ed.selectPart((ed.partIndex + 15) % 16),
        onNext: () => ed.selectPart((ed.partIndex + 1) % 16),
        onTap: () async {
          final p = await showChoiceDialog<int>(
            context,
            title: 'Part',
            values: List<int>.generate(16, (i) => i),
            selected: ed.partIndex,
            labelOf: (i) =>
                '${pad2(i + 1)}  ${gb.patterns.pattern.parts[i].name}',
          );
          if (p != null) ed.selectPart(p);
        },
      ),
    );
  }
}
