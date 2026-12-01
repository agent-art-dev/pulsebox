import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/edit_section.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/part_chips.dart';

/// Tabs of the [SoundTile].
enum SoundTab {
  osc('OSC'),
  filter('FILTER'),
  mod('MOD'),
  amp('AMP'),
  fx('FX');

  const SoundTab(this.label);
  final String label;
}

/// The sound of the selected part in one tile: part chips (colour, mute /
/// solo; tap = select, long-press = mute) and the tabs OSC · FILTER · MOD ·
/// AMP · FX (send + insert effect).
///
/// In a grid cell (bounded height) the tab content scrolls under the fixed
/// chips + tabs; in the phone list it takes its natural height.
class SoundTile extends StatelessWidget {
  const SoundTile({super.key});

  @override
  Widget build(BuildContext context) {
    final ui = UiScope.of(context);
    final sl = SessionScope.of(context).slices;
    final head = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const PartChipStrip(height: 36),
        const SizedBox(height: 6),
        ValueListenableBuilder<int>(
          valueListenable: sl.selectedPart,
          builder: (context, part, _) => ValueListenableBuilder<int>(
            valueListenable: ui.soundTab,
            builder: (context, tab, _) => PillTabs(
              key: const ValueKey<String>('sound-tabs'),
              labels: <String>[for (final t in SoundTab.values) t.label],
              height: 36,
              selected: tab.clamp(0, SoundTab.values.length - 1).toInt(),
              keyPrefix: 'sound-tab',
              color: Pc.part(part),
              onSelected: (i) => ui.soundTab.value = i,
            ),
          ),
        ),
      ],
    );
    final content = ValueListenableBuilder<int>(
      valueListenable: ui.soundTab,
      builder: (context, tab, _) => KeyedSubtree(
        key: ValueKey<int>(tab),
        child: switch (SoundTab.values[tab.clamp(0, SoundTab.values.length - 1).toInt()]) {
          SoundTab.osc => const OscSection(),
          SoundTab.filter => const FilterSection(),
          SoundTab.mod => const ModSection(),
          SoundTab.amp => const AmpSection(),
          SoundTab.fx => const PartFxSection(),
        },
      ),
    );
    return LayoutBuilder(
      builder: (context, c) {
        if (!c.hasBoundedHeight) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[head, const SizedBox(height: 12), content],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            head,
            const SizedBox(height: 6),
            Expanded(
              child: SingleChildScrollView(
                key: const PageStorageKey<String>('sound-scroll'),
                padding: const EdgeInsets.only(top: 2, bottom: 2),
                child: content,
              ),
            ),
          ],
        );
      },
    );
  }
}
