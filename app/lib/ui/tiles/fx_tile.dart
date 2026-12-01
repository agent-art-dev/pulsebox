import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/knob.dart';
import '../widgets/param_controls.dart';
import '../widgets/select.dart';

// FX slot gestures (P1/P2 knobs). See docs/CONTROLLER_API.md §17.
void fxGestureBegin(FxController fx, int slot, FxParam p) =>
    fx.beginKnob(slot, p == FxParam.p2 ? 2 : 1);
void fxGestureUpdate(FxController fx, int slot, FxParam p, double v) =>
    p == FxParam.p2 ? fx.setP2(slot, v) : fx.setP1(slot, v);
void fxGestureEnd(FxController fx, int slot, FxParam p, double v) =>
    fx.endKnob();

/// The pattern's FX slots (UX v5 §4, dynamic): a vertical list of slot
/// cards (drag handle to reorder, remove), "+ Slot" (up to
/// [PeConst.fxSlotsMax]). Each card: ON, type (engine-provided P1/P2
/// names/units), XY target (the Master FX touch pad drives the targeted
/// slot), input routing ("Parts" or "FX n" = chain), P1/P2 knobs and chips
/// of the parts that feed it.
class FxSlotsTile extends StatelessWidget {
  const FxSlotsTile({super.key});

  @override
  Widget build(BuildContext context) {
    final fx = SessionScope.of(context).fx;
    return Select<int>(
      listenable: fx,
      debugLabel: 'fx-slots',
      select: () => fx.slotCount,
      builder: (context, count, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ReorderableListView.builder(
            key: const ValueKey<String>('fx-slot-list'),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: count,
            onReorder: (from, to) {
              final dest = to > from ? to - 1 : to;
              fx.moveSlot(from, dest);
              UiScope.of(context).touched('FX ${from + 1}', 'moved to ${dest + 1}');
            },
            itemBuilder: (context, i) => Padding(
              key: ValueKey<String>('fx-card-$i'),
              padding: const EdgeInsets.only(bottom: 8),
              child: FxSlotCard(slot: i),
            ),
          ),
          Row(
            children: <Widget>[
              Expanded(
                child: LampButton(
                  key: const ValueKey<String>('fx-add-slot'),
                  label: '+ Slot',
                  icon: Icons.add_rounded,
                  height: 40,
                  tooltip: count >= PeConst.fxSlotsMax
                      ? 'Maximum ${PeConst.fxSlotsMax} FX slots'
                      : 'Add an FX slot',
                  onPressed: count >= PeConst.fxSlotsMax
                      ? null
                      : () {
                          final i = fx.addSlot();
                          if (i != null) UiScope.of(context).touched('FX ${i + 1}', 'added');
                        },
                ),
              ),
              const SizedBox(width: 8),
              Text('$count / ${PeConst.fxSlotsMax}', style: PulseText.caption),
            ],
          ),
        ],
      ),
    );
  }
}

/// Legacy v3 chain selector (‖ / 1→2 / 2→3 / 1→2→3). Not in the FX slots
/// tile any more (per-slot input routing replaces it); kept for callers
/// that still show the v3 modes. Sets the inputs of slots 1/2.
class FxChainSelector extends StatelessWidget {
  const FxChainSelector({super.key});

  @override
  Widget build(BuildContext context) {
    final fx = SessionScope.of(context).fx;
    return Select<FxChain>(
      listenable: fx,
      debugLabel: 'fx-chain',
      select: () => fx.chain,
      builder: (context, chain, _) => Row(
        children: <Widget>[
          SizedBox(
            width: 52,
            child: Text('CHAIN', style: PulseText.caption),
          ),
          Expanded(
            child: ChoiceRow<FxChain>(
              key: const ValueKey<String>('fx-chain'),
              values: FxChain.values,
              selected: chain,
              labelOf: (c) => c.label,
              height: 40,
              semanticPrefix: 'Effect chain',
              onSelected: (c) {
                fx.setChain(c);
                UiScope.of(context).touched('FX CHAIN', c.label);
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// One FX slot: header (ON, type, XY), P1/P2 knobs, feeding parts.
class FxSlotCard extends StatelessWidget {
  const FxSlotCard({super.key, required this.slot});

  final int slot;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final fx = gb.fx;
    final perf = gb.performance;
    final ui = UiScope.of(context);
    return Container(
      key: ValueKey<String>('fx-slot-$slot'),
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
      decoration: BoxDecoration(
        color: Color.alphaBlend(Pc.panelRaised.withValues(alpha: 0.5), Pc.panel),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Select<(int, bool, int, int)>(
            listenable: Listenable.merge(<Listenable>[fx, perf]),
            debugLabel: 'fx-slot-head-$slot',
            select: () => (fx.slot(slot).type, fx.slot(slot).on, perf.touchFxSlot, fx.slotCount),
            builder: (context, s, _) {
              final (type, on, target, _) = s;
              final tables = gb.session.tables;
              final n = tables.count(PeTable.mfx);
              void setType(int i) {
                if (n == 0) return;
                final v = (i % n + n) % n;
                fx.setType(slot, v);
                ui.touched('FX ${slot + 1}', tables.nameOf(PeTable.mfx, v));
              }

              return Row(
                children: <Widget>[
                  ReorderableDragStartListener(
                    index: slot,
                    child: Semantics(
                      label: 'Drag to reorder FX ${slot + 1}',
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 2),
                        child: Icon(Icons.drag_indicator_rounded, size: 20),
                      ),
                    ),
                  ),
                  LampButton(
                    key: ValueKey<String>('fx-on-$slot'),
                    label: 'FX ${slot + 1}',
                    lit: on,
                    width: 64,
                    tooltip: slot == 0
                        ? 'FX 1 on (also on while touching the pad)'
                        : 'FX ${slot + 1} on/off',
                    onPressed: () => fx.toggleOn(slot),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: ValueStepper(
                      key: ValueKey<String>('fx-type-$slot'),
                      label: 'TYPE',
                      value: tables.nameOf(PeTable.mfx, type).isEmpty
                          ? '—'
                          : tables.nameOf(PeTable.mfx, type),
                      height: 44,
                      onPrevious: n == 0 ? null : () => setType(type - 1),
                      onNext: n == 0 ? null : () => setType(type + 1),
                      onTap: n == 0
                          ? null
                          : () async {
                              final i = await showTablePicker(
                                context,
                                title: 'FX ${slot + 1} type',
                                entries: tables.mfx,
                                current: type,
                              );
                              if (i != null) setType(i);
                            },
                    ),
                  ),
                  const SizedBox(width: 4),
                  LampButton(
                    key: ValueKey<String>('fx-xy-$slot'),
                    label: 'XY',
                    lit: target == slot,
                    color: Pc.info,
                    width: 52,
                    tooltip: 'Touch pad controls FX ${slot + 1}',
                    onPressed: () {
                      perf.setTouchFxSlot(slot);
                      perf.setTouchMode(TouchPadMode.mfx);
                    },
                  ),
                  IconButton(
                    key: ValueKey<String>('fx-remove-$slot'),
                    tooltip: 'Remove FX ${slot + 1}',
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: fx.canRemoveSlot
                        ? () {
                            fx.removeSlot(slot);
                            ui.touched('FX ${slot + 1}', 'removed');
                          }
                        : null,
                  ),
                ],
              );
            },
          ),
          if (slot > 0) ...<Widget>[
            const SizedBox(height: 4),
            FxInputRow(slot: slot),
          ],
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Expanded(child: FxParamKnob(slot: slot, param: FxParam.p1)),
              Expanded(child: FxParamKnob(slot: slot, param: FxParam.p2)),
              Expanded(child: _FeedingParts(slot: slot)),
            ],
          ),
        ],
      ),
    );
  }
}

/// P1 / P2 knob of an FX slot with the type's name and unit.
class FxParamKnob extends StatelessWidget {
  const FxParamKnob({super.key, required this.slot, required this.param});

  final int slot;
  final FxParam param;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final fx = gb.fx;
    final ui = UiScope.of(context);
    final which = param == FxParam.p2 ? 2 : 1;
    return Select<(int, double)>(
      listenable: fx,
      debugLabel: 'fx-knob-$slot-${param.name}',
      select: () {
        final f = fx.slot(slot);
        return (f.type, which == 2 ? f.p2 : f.p1);
      },
      builder: (context, s, _) {
        final info = fx.paramInfo(slot, which);
        final label = info.isUsed ? info.name.toUpperCase() : 'P$which';
        String fmt(double v) => ParamFormat.editUnit(info.unit, v);
        return Center(
          child: Knob(
            key: ValueKey<String>('fx-knob-$slot-${param.name}'),
            label: label,
            value: s.$2,
            defaultValue: 0.5,
            bipolar: info.unit == EditUnit.bipolar ||
                info.unit == EditUnit.semitones24,
            color: Pc.accent,
            format: fmt,
            onChangeStart: (_) => fxGestureBegin(fx, slot, param),
            onChanged: (v) {
              fxGestureUpdate(fx, slot, param, v);
              ui.touched('FX ${slot + 1} $label', fmt(v));
            },
            onChangeEnd: (v) => fxGestureEnd(fx, slot, param, v),
          ),
        );
      },
    );
  }
}

/// Input routing of slot [slot] (> 0): "PARTS" (only the parts that select
/// it) or "FX k" (also slot k's output; only lower slots: no cycles).
class FxInputRow extends StatelessWidget {
  const FxInputRow({super.key, required this.slot});

  final int slot;

  @override
  Widget build(BuildContext context) {
    final fx = SessionScope.of(context).fx;
    return Select<int>(
      listenable: fx,
      debugLabel: 'fx-input-$slot',
      select: () => fx.inputOf(slot),
      builder: (context, input, _) => Row(
        children: <Widget>[
          SizedBox(width: 40, child: Text('IN', style: PulseText.caption)),
          Expanded(
            child: ChoiceRow<int>(
              key: ValueKey<String>('fx-input-$slot'),
              values: fx.inputChoices(slot),
              selected: input,
              labelOf: (k) => k < 0 ? 'PARTS' : 'FX ${k + 1}',
              height: 36,
              spacing: 2,
              semanticPrefix: 'FX ${slot + 1} input',
              onSelected: (k) {
                fx.setSlotInput(slot, k);
                UiScope.of(context).touched(
                  'FX ${slot + 1} IN',
                  k < 0 ? 'Parts' : 'FX ${k + 1}',
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Colored chips of the parts feeding slot [slot] (+ where its output goes).
class _FeedingParts extends StatelessWidget {
  const _FeedingParts({required this.slot});

  final int slot;

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final fx = gb.fx;
    return Select<(String, String)>(
      listenable: Listenable.merge(<Listenable>[fx, gb.slices.fxTargets]),
      debugLabel: 'fx-parts-$slot',
      select: () {
        final fed = fx.slotsFedBy(slot);
        return (
          fx.partsOn(slot).join(','),
          fed.isEmpty ? 'MIX' : fed.map((s) => 'FX ${s + 1}').join(' '),
        );
      },
      builder: (context, s, _) {
        final parts = s.$1.isEmpty ? const <int>[] : s.$1.split(',').map(int.parse).toList();
        return Column(
          key: ValueKey<String>('fx-parts-$slot'),
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('PARTS', style: PulseText.caption),
            const SizedBox(height: 2),
            if (parts.isEmpty)
              Text('—', style: PulseText.value)
            else
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 2,
                runSpacing: 2,
                children: <Widget>[
                  for (final p in parts)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: Pc.part(p).withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text('${p + 1}', style: PulseText.caption),
                    ),
                ],
              ),
            const SizedBox(height: 2),
            Text('→ ${s.$2}', style: PulseText.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        );
      },
    );
  }
}
