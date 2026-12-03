import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';

/// One pattern slot row (label + name in one text, state markers).
class PatternRow extends StatelessWidget {
  const PatternRow({
    super.key,
    required this.index,
    required this.name,
    required this.used,
    required this.selected,
    required this.playing,
    required this.queued,
    required this.onTap,
    this.onAddToSong,
  });

  final int index;
  final String name;
  final bool used;
  final bool selected;
  final bool playing;
  final bool queued;
  final VoidCallback onTap;

  /// "+ song": appends the pattern as a block to the selected song.
  final VoidCallback? onAddToSong;

  @override
  Widget build(BuildContext context) {
    final label = Project.patternLabel(index);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Pattern $label $name'
          '${playing ? ', playing' : ''}${queued ? ', queued' : ''}',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
          child: AnimatedContainer(
            duration: PulseTheme.motion,
            margin: const EdgeInsets.symmetric(vertical: 2),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: selected
                  ? Color.alphaBlend(Pc.accent.withValues(alpha: 0.16), Pc.panel)
                  : null,
              borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: <InlineSpan>[
                        TextSpan(
                          text: '$label  ',
                          style: PulseText.mono.copyWith(
                            fontSize: 12,
                            color: used || selected ? Pc.accent : Pc.textDim,
                          ),
                        ),
                        TextSpan(
                          text: name,
                          style: TextStyle(
                            color: used || selected ? Pc.text : Pc.textDim,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (queued)
                  Icon(Icons.schedule_rounded, size: 18, color: Pc.accent),
                if (playing)
                  Icon(Icons.play_arrow_rounded, size: 20, color: Pc.play),
                if (onAddToSong != null)
                  IconButton(
                    key: ValueKey<String>('add-to-song-$index'),
                    tooltip: 'Add $label to the song',
                    visualDensity: VisualDensity.compact,
                    iconSize: 20,
                    onPressed: onAddToSong,
                    icon: Icon(Icons.playlist_add_rounded, color: Pc.textMuted),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
