import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import 'common.dart';
import 'select.dart';

/// Horizontally scrollable part chooser: one chip per part in use, in the
/// part's colour, with mute / solo state. Tap = select, long-press = mute.
///
/// Each chip listens to its own slices only (selection, sound name, mute,
/// solo); the strip itself rebuilds only when the part count changes.
class PartChipStrip extends StatefulWidget {
  const PartChipStrip({super.key, this.height = 40});

  final double height;

  @override
  State<PartChipStrip> createState() => _PartChipStripState();
}

class _PartChipStripState extends State<PartChipStrip> {
  final ScrollController _scroll = ScrollController(keepScrollOffset: false);
  final List<GlobalKey> _keys = <GlobalKey>[
    for (var i = 0; i < PeConst.numParts; i++) GlobalKey(debugLabel: 'part-chip-$i'),
  ];
  ValueListenable<int>? _selected;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sel = SessionScope.of(context).slices.selectedPart;
    if (!identical(sel, _selected)) {
      _selected?.removeListener(_reveal);
      _selected = sel..addListener(_reveal);
    }
  }

  /// Keeps the selected chip visible (selection may come from the pads).
  void _reveal() {
    final i = _selected?.value ?? 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || i >= _keys.length) return;
      final ctx = _keys[i].currentContext;
      if (ctx == null) return;
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.5,
          duration: PulseTheme.motion,
        ),
      );
    });
  }

  @override
  void dispose() {
    _selected?.removeListener(_reveal);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sl = SessionScope.of(context).slices;
    return SizedBox(
      height: widget.height,
      child: ValueListenableBuilder<int>(
        valueListenable: sl.partCount,
        builder: (context, count, _) => ListView.separated(
          key: const ValueKey<String>('part-chips'),
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          itemCount: count,
          separatorBuilder: (context, _) => const SizedBox(width: 6),
          itemBuilder: (context, i) => PartSelectChip(key: _keys[i], index: i),
        ),
      ),
    );
  }
}

/// One part chip (see [PartChipStrip]).
class PartSelectChip extends StatelessWidget {
  const PartSelectChip({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sl = gb.slices;
    final i = index;
    final sound = sl.partSound(i);
    return Select<(bool, String, bool, bool, bool)>(
      listenable: Listenable.merge(<Listenable>[
        sl.selectedPart,
        sound,
        sl.partMuted(i),
        sl.partSoloed(i),
        sl.partAudible(i),
      ]),
      debugLabel: 'part-chip-$i',
      select: () => (
        sl.selectedPart.value == i,
        sound.value.name,
        sl.partMuted(i).value,
        sl.partSoloed(i).value,
        sl.partAudible(i).value,
      ),
      builder: (context, s, _) {
        final (selected, name, muted, soloed, audible) = s;
        final color = Pc.part(i);
        final bg = selected
            ? color
            : Color.alphaBlend(color.withValues(alpha: 0.10), Pc.panelRaised);
        final fg = selected ? Pc.onColor(color) : (audible ? Pc.text : Pc.textDim);
        return Tooltip(
          // Long-press is our mute gesture; the tooltip must not claim it
          // (it still shows on mouse hover).
          triggerMode: TooltipTriggerMode.manual,
          message: 'Part ${i + 1} $name · long-press to ${muted ? 'unmute' : 'mute'}',
          child: Semantics(
            button: true,
            selected: selected,
            label: 'Part ${i + 1} $name'
                '${muted ? ', muted' : ''}${soloed ? ', solo' : ''}',
            excludeSemantics: true,
            onTap: () => gb.partEditor.selectPart(i),
            onLongPress: () => gb.partEditor.toggleMute(i),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey<String>('part-chip-$i'),
                borderRadius: BorderRadius.circular(20),
                onTap: () => gb.partEditor.selectPart(i),
                onLongPress: () {
                  unawaited(HapticFeedback.selectionClick());
                  gb.partEditor.toggleMute(i);
                },
                child: AnimatedContainer(
                  duration: PulseTheme.motion,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        pad2(i + 1),
                        style: PulseText.mono.copyWith(
                          fontSize: 11,
                          color: selected ? fg : color,
                        ),
                      ),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 120),
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg,
                            fontSize: 13,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            decoration: muted ? TextDecoration.lineThrough : null,
                          ),
                        ),
                      ),
                      if (muted) ...<Widget>[
                        const SizedBox(width: 6),
                        _Badge(text: 'M', color: Pc.record, selected: selected),
                      ],
                      if (soloed) ...<Widget>[
                        const SizedBox(width: 4),
                        _Badge(text: 'S', color: Pc.info, selected: selected),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color, required this.selected});

  final String text;
  final Color color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final bg = selected ? Pc.panel : color;
    return Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Text(
        text,
        style: TextStyle(
          color: selected ? color : Pc.onColor(color),
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
