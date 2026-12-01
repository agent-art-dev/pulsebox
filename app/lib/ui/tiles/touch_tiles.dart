import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../panels/touch_section.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';
import '../widgets/touch_pad.dart';

/// Height of [TouchReadout].
const double kTouchReadoutHeight = 52;

/// The touch pad as the hero performance surface: readout (effect / mode,
/// X and Y parameter names with live values, hold state, parts feeding the
/// targeted FX slot), the mode buttons and the XY surface (finger trail,
/// ghost cursor from motion playback, "no parts are sent" fix-it hint).
class TouchTile extends StatelessWidget {
  const TouchTile({super.key});

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TouchReadout(),
        SizedBox(height: 8),
        Expanded(child: TouchSection(compact: true)),
      ],
    );
  }
}

/// Master FX: targeted slot, its type and HOLD, the readout and an XY
/// surface that always plays the effect.
class MasterFxTile extends StatelessWidget {
  const MasterFxTile({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final fx = gb.fx;
    final perf = gb.performance;
    final pc = gb.patterns;
    final sl = gb.slices;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Select<(int, int, bool)>(
          listenable: Listenable.merge(<Listenable>[
            perf,
            for (var i = 0; i < PeConst.fxSlotsMax; i++) sl.fxSlot(i),
            sl.fxSlotCount,
            sl.patternSettings,
          ]),
          debugLabel: 'mfx-head',
          select: () {
            final slot = perf.touchFxSlot;
            return (slot, fx.slot(slot).type, sl.patternSettings.value.mfxHold);
          },
          builder: (context, s, _) {
            final (slot, type, hold) = s;
            final tables = gb.session.tables;
            final n = tables.count(PeTable.mfx);
            void set(int i) {
              if (n > 0) fx.setType(slot, (i % n + n) % n);
            }

            return Row(
              children: <Widget>[
                LampButton(
                  key: const ValueKey<String>('mfx-target'),
                  label: 'FX ${slot + 1}',
                  lit: true,
                  color: Pc.info,
                  height: 48,
                  width: 64,
                  tooltip: 'Slot the pad controls (tap: next, hold: choose)',
                  onPressed: () =>
                      perf.setTouchFxSlot((slot + 1) % fx.slotCount),
                  onLongPress: () async {
                    final s = await showFxSlotPicker(context, current: slot);
                    if (s != null) perf.setTouchFxSlot(s);
                  },
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: ValueStepper(
                    key: const ValueKey<String>('mfx-type'),
                    label: 'FX ${slot + 1} TYPE',
                    value: tables.nameOf(PeTable.mfx, type),
                    height: 48,
                    onPrevious: n == 0 ? null : () => set(type - 1),
                    onNext: n == 0 ? null : () => set(type + 1),
                    onTap: n == 0
                        ? null
                        : () async {
                            final i = await showTablePicker(
                              context,
                              title: 'FX ${slot + 1} type',
                              entries: tables.mfx,
                              current: type,
                            );
                            if (i != null) set(i);
                          },
                  ),
                ),
                const SizedBox(width: 6),
                LampButton(
                  key: const ValueKey<String>('mfx-hold'),
                  label: 'Hold',
                  lit: hold,
                  color: Pc.info,
                  height: 48,
                  tooltip: 'Keep the effect on after releasing the pad',
                  onPressed: () => pc.setMfxHold(!hold),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        const TouchReadout(forceMode: TouchPadMode.mfx),
        const SizedBox(height: 8),
        const Expanded(child: TouchSurface(forceMode: TouchPadMode.mfx)),
      ],
    );
  }
}

typedef _ReadoutShape = ({
  TouchPadMode mode,
  int slot,
  String title,
  String xName,
  String yName,
  EditUnit? xUnit,
  EditUnit? yUnit,
  double storedX,
  double storedY,
  bool hold,
  List<int> parts,
});

/// Live readout above a touch surface. The static part (names, parts, hold)
/// rebuilds only when they change; the values are a small leaf that follows
/// the finger / motion playback.
class TouchReadout extends StatelessWidget {
  const TouchReadout({super.key, this.forceMode});

  final TouchPadMode? forceMode;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final perf = gb.performance;
    final fx = gb.fx;
    final sl = gb.slices;
    return SizedBox(
      height: kTouchReadoutHeight,
      child: Select<_ReadoutShape>(
        listenable: Listenable.merge(<Listenable>[
          perf,
          fx,
          sl.patternSettings,
          sl.fxSlot(0),
          sl.fxSlot(1),
          sl.fxSlot(2),
          for (var p = 0; p < PeConst.numParts; p++) sl.partSound(p),
        ]),
        equals: (a, b) =>
            a.mode == b.mode &&
            a.slot == b.slot &&
            a.title == b.title &&
            a.xName == b.xName &&
            a.yName == b.yName &&
            a.xUnit == b.xUnit &&
            a.yUnit == b.yUnit &&
            a.storedX == b.storedX &&
            a.storedY == b.storedY &&
            a.hold == b.hold &&
            listEquals(a.parts, b.parts),
        debugLabel: 'touch-readout',
        select: () => _shape(gb),
        builder: (context, s, _) => _build(context, gb, s),
      ),
    );
  }

  _ReadoutShape _shape(Groovebox gb) {
    final perf = gb.performance;
    final fx = gb.fx;
    final mode = forceMode ?? perf.touchMode;
    final slot = perf.touchFxSlot;
    final ps = gb.slices.patternSettings.value;
    final tables = gb.session.tables;
    switch (mode) {
      case TouchPadMode.mfx:
        final a = fx.paramInfo(slot, 1);
        final b = fx.paramInfo(slot, 2);
        final f = fx.slot(slot);
        return (
          mode: mode,
          slot: slot,
          title: 'FX ${slot + 1} · ${fx.typeName(slot)}',
          xName: a.isUsed ? a.name : 'X',
          yName: b.isUsed ? b.name : 'Y',
          xUnit: a.unit,
          yUnit: b.unit,
          storedX: f.p1,
          storedY: f.p2,
          hold: ps.mfxHold,
          parts: fx.partsOn(slot),
        );
      case TouchPadMode.touchScale:
        return (
          mode: mode,
          slot: slot,
          title: 'Touch scale · ${pitchClassNames[ps.key]} ${ps.scale.label}',
          xName: 'Note',
          yName: 'Cutoff',
          xUnit: null,
          yUnit: null,
          storedX: 0,
          storedY: 0,
          hold: false,
          parts: <int>[gb.slices.selectedPart.value],
        );
      case TouchPadMode.gateArp:
        return (
          mode: mode,
          slot: slot,
          title: 'Gate arp · ${tables.nameOf(PeTable.arp, ps.arpType)}',
          xName: 'Rate',
          yName: 'Gate',
          xUnit: null,
          yUnit: null,
          storedX: 0,
          storedY: 0,
          hold: false,
          parts: const <int>[],
        );
    }
  }

  Widget _build(BuildContext context, Groovebox gb, _ReadoutShape s) {
    final perf = gb.performance;
    final mfx = s.mode == TouchPadMode.mfx;
    final parts = s.parts;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Pc.panelRaised,
        borderRadius: BorderRadius.circular(PulseTheme.radiusControl),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            flex: 5,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  s.title,
                  key: const ValueKey<String>('touch-readout-title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PulseText.title.copyWith(fontSize: 13),
                ),
                RepaintBoundary(
                  child: ListenableBuilder(
                    listenable: Listenable.merge(<Listenable>[
                      perf.touchPosition,
                      if (mfx && s.slot == 0) gb.session.readouts.mfx,
                    ]),
                    builder: (context, _) => Text(
                      _values(gb, s),
                      key: const ValueKey<String>('touch-readout-values'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PulseText.mono.copyWith(
                        fontSize: 12,
                        color: perf.touchPosition.value != null ? Pc.accent : Pc.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (mfx) ...<Widget>[
            const SizedBox(width: 8),
            Flexible(
              flex: 3,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  if (s.hold)
                    Text(
                      'Hold',
                      key: const ValueKey<String>('touch-readout-hold'),
                      style: PulseText.caption.copyWith(color: Pc.info),
                    ),
                  Text(
                    parts.isEmpty
                        ? 'No parts'
                        : 'Parts ${parts.map((p) => pad2(p + 1)).join(' ')}',
                    key: const ValueKey<String>('touch-readout-parts'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PulseText.caption.copyWith(
                      color: parts.isEmpty ? Pc.record : Pc.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _values(Groovebox gb, _ReadoutShape s) {
    final touch = gb.performance.touchPosition.value;
    double x;
    double y;
    if (touch != null) {
      x = touch.dx;
      y = touch.dy;
    } else if (s.mode == TouchPadMode.mfx && s.slot == 0 &&
        gb.session.readouts.mfx.value.on) {
      final m = gb.session.readouts.mfx.value;
      x = m.x;
      y = m.y;
    } else {
      x = s.storedX;
      y = s.storedY;
    }
    String fmt(EditUnit? u, double v) =>
        u == null ? '${(v * 100).round()}%' : ParamFormat.editUnit(u, v);
    if (s.mode == TouchPadMode.touchScale) {
      final note = gb.performance.touchNote.value;
      return '${s.xName} ${note == null ? '—' : noteName(note)} · '
          '${s.yName} ${touch == null ? '—' : fmt(null, y)}';
    }
    if (s.mode == TouchPadMode.gateArp && touch == null) {
      return '${s.xName} — · ${s.yName} —';
    }
    return '${s.xName} ${fmt(s.xUnit, x)} · ${s.yName} ${fmt(s.yUnit, y)}';
  }
}


/// Picks one of the pattern's FX slots (Master FX tile / touch pad target).
/// Lists "Slot n · type" and the parts feeding each slot.
Future<int?> showFxSlotPicker(BuildContext context, {required int current}) {
  final fx = SessionScope.of(context).fx;
  return showModalBottomSheet<int>(
    context: context,
    useSafeArea: true,
    builder: (context) => ListView(
      shrinkWrap: true,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Touch pad controls', style: PulseText.caption),
        ),
        for (var i = 0; i < fx.slotCount; i++)
          ListTile(
            key: ValueKey<String>('fx-slot-pick-$i'),
            selected: i == current,
            title: Text(fx.slotLabel(i)),
            subtitle: Text(
              fx.partsOn(i).isEmpty
                  ? (fx.slot(i).input >= 0 ? 'Input: slot ${fx.slot(i).input + 1}' : 'No parts')
                  : 'Parts ${fx.partsOn(i).map((p) => p + 1).join(' ')}',
            ),
            onTap: () => Navigator.of(context).pop(i),
          ),
      ],
    ),
  );
}
