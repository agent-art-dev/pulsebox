import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/param_controls.dart';
import '../widgets/ribbon_strip.dart';
import '../widgets/select.dart';

/// Ribbon arpeggiator: ARP SCALE (31) / SPAN, retrigger behaviour, the
/// target part, REC (mirror of "● Rec notes" in the Pads tile; starts
/// playback with count-in when stopped), a status line (what a touch does now), the touch ribbon and
/// the stepped pitch slider (swapped with ARP CONTROL reverse). Recorded
/// notes go into the selected part of the current pattern (UX v5 §2).
class RibbonTile extends StatelessWidget {
  const RibbonTile({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final settings = gb.settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 44, child: _ScaleRow()),
        const SizedBox(height: 6),
        const SizedBox(height: 40, child: _OptionsRow()),
        const SizedBox(height: 4),
        const SizedBox(height: 18, child: _RecordStatusLine()),
        const SizedBox(height: 4),
        Expanded(
          child: Select<bool>(
            listenable: settings,
            select: () => settings.settings.arpControlSwapped,
            builder: (context, swapped, _) {
              const ribbon = Expanded(child: RibbonStrip());
              const slider = SizedBox(height: 48, child: ArpSlider());
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: swapped
                    ? const <Widget>[slider, SizedBox(height: 6), ribbon]
                    : const <Widget>[ribbon, SizedBox(height: 6), slider],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ScaleRow extends StatelessWidget {
  const _ScaleRow();

  @override
  Widget build(BuildContext context) {
    final pc = SessionScope.of(context).patterns;
    final ui = UiScope.of(context);
    return Select<(ArpScale, int)>(
      listenable: pc,
      debugLabel: 'arp-scale',
      select: () => (pc.pattern.arpScale, pc.pattern.arpSpan),
      builder: (context, s, _) {
        final (scale, span) = s;
        const all = ArpScale.values;
        void setScale(int i) {
          final next = all[(i % all.length + all.length) % all.length];
          pc.setArpScale(next);
          ui.touched('ARP SCALE', next.label);
        }

        return Row(
          children: <Widget>[
            Expanded(
              flex: 3,
              child: ValueStepper(
                key: const ValueKey<String>('arp-scale'),
                label: 'ARP SCALE',
                value: scale.label,
                height: 44,
                onPrevious: () => setScale(scale.index - 1),
                onNext: () => setScale(scale.index + 1),
                onTap: () async {
                  final picked = await showChoiceDialog<ArpScale>(
                    context,
                    title: 'Arp scale',
                    values: all,
                    selected: scale,
                    labelOf: (a) => a.label,
                  );
                  if (picked != null) pc.setArpScale(picked);
                },
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 2,
              child: ValueStepper(
                key: const ValueKey<String>('arp-span'),
                label: 'SPAN',
                value: '$span OCT',
                height: 44,
                onPrevious: span > 1 ? () => pc.setArpSpan(span - 1) : null,
                onNext: span < 4 ? () => pc.setArpSpan(span + 1) : null,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _OptionsRow extends StatelessWidget {
  const _OptionsRow();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ui = UiScope.of(context);
    final t = gb.transport;
    return Row(
      children: <Widget>[
        Expanded(
          child: ValueListenableBuilder<bool>(
            valueListenable: ui.ribbonRetrigger,
            builder: (context, on, _) => LampButton(
              key: const ValueKey<String>('ribbon-retrigger'),
              label: on ? 'RETRIG' : 'LEGATO',
              lit: on,
              height: 40,
              tooltip: on
                  ? 'Each touch restarts the note'
                  : 'Touches stay on the running grid (no retrigger)',
              onPressed: () => ui.ribbonRetrigger.value = !on,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: ValueListenableBuilder<bool>(
            valueListenable: t.recording,
            builder: (context, rec, _) => LampButton(
              key: const ValueKey<String>('ribbon-rec'),
              label: 'REC',
              lit: rec,
              color: Pc.record,
              height: 40,
              tooltip: rec
                  ? 'Stop recording (same as ● Rec notes in the Pads tile)'
                  : 'Record ribbon notes into the selected part '
                        '(same as ● Rec notes; starts playback with count-in when stopped)',
              onPressed: gb.ribbon.toggleRecord,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Select<(int, String)>(
            listenable: gb.ribbon,
            select: () => (gb.ribbon.part, gb.patterns.pattern.parts[gb.ribbon.part].name),
            builder: (context, s, _) => Container(
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Pc.panelRaised,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: Pc.part(s.$1)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '${pad2(s.$1 + 1)} ${s.$2}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Pc.part(s.$1),
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// "Plays 03 Bass live" / "● Recording into 03 Bass" / "REC armed – press ▶".
class _RecordStatusLine extends StatelessWidget {
  const _RecordStatusLine();

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final ribbon = gb.ribbon;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        ...ribbon.recordStatusListenables,
        gb.slices.selectedPart,
        gb.slices.partNames,
      ]),
      builder: (context, _) {
        final part = ribbon.part;
        final names = gb.slices.partNames.value;
        final name = '${pad2(part + 1)} ${part < names.length ? names[part] : ''}'.trim();
        final st = ribbon.recordStatus;
        final text = switch (st) {
          RibbonRecordStatus.live => 'Plays $name live over the pattern',
          RibbonRecordStatus.armed => 'REC armed – press ▶ to record into $name',
          RibbonRecordStatus.countIn => 'Count-in… then recording into $name',
          RibbonRecordStatus.recording => '● Recording into $name – notes appear in Steps',
        };
        final hot = st != RibbonRecordStatus.live;
        return Text(
          text,
          key: const ValueKey<String>('ribbon-status'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: PulseText.muted.copyWith(
            fontSize: 12,
            color: hot ? Pc.record : Pc.textMuted,
            fontWeight: hot ? FontWeight.w600 : null,
          ),
        );
      },
    );
  }
}
