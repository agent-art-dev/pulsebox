import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../widgets/common.dart';
import 'menu.dart';
import 'pattern_settings_page.dart';

/// Chains: the song-like sequence that starts at the current pattern, and
/// the chain settings of the current pattern. Tap a link to select it and
/// edit its chain.
class ChainsPage extends StatelessWidget {
  const ChainsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final pc = gb.patterns;
    return ListenableBuilder(
      listenable: pc,
      builder: (context, _) {
        final chain = <int>[];
        final seen = <int>{};
        var i = pc.currentIndex;
        var loops = false;
        while (chain.length < 64) {
          if (!seen.add(i)) {
            loops = true;
            break;
          }
          chain.add(i);
          final next = pc.patternAt(i).chainTo;
          if (next == null) break;
          i = next;
        }
        return PulsePageScaffold(
          title: 'Chains',
          children: <Widget>[
            PageSection('Pattern ${pad3(pc.currentIndex + 1)} ${pc.pattern.name}'),
            const ChainEditor(),
            const PageSection('Chain from here'),
            for (var n = 0; n < chain.length; n++)
              ListTile(
                key: ValueKey<String>('chain-$n'),
                contentPadding: EdgeInsets.zero,
                leading: Text(pad3(chain[n] + 1), style: PulseText.lcd),
                title: Text(pc.nameOf(chain[n])),
                subtitle: Text(
                  pc.patternAt(chain[n]).chainTo == null
                      ? 'Loops forever'
                      : '${pc.patternAt(chain[n]).chainRepeat}× then '
                            '${pad3(pc.patternAt(chain[n]).chainTo! + 1)}',
                ),
                selected: chain[n] == pc.currentIndex,
                trailing: n == chain.length - 1
                    ? null
                    : const Icon(Icons.arrow_downward_rounded, size: 18),
                onTap: () => pc.select(chain[n]),
              ),
            if (loops)
              Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  '↺ The chain returns to an earlier pattern and repeats.',
                  style: TextStyle(color: Pc.textMuted),
                ),
              ),
          ],
        );
      },
    );
  }
}
