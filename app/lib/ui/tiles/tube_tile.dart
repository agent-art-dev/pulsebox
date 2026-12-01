import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../theme/pulse_theme.dart';
import '../ui_state.dart';
import '../widgets/common.dart';
import '../widgets/knob.dart';
import '../widgets/select.dart';

// Settings knob gestures. See docs/CONTROLLER_API.md §17.
void settingsGestureBegin(SettingsController sc) =>
    sc.session.beginGesture(#settingsKnob);
void settingsGestureEnd(SettingsController sc) =>
    sc.session.endGesture(#settingsKnob);

/// Master tube stage: ON + TUBE GAIN (independent of the master level),
/// plus MASTER LEVEL and MASTER TUNE.
class TubeTile extends StatelessWidget {
  const TubeTile({super.key});

  @override
  Widget build(BuildContext context) {
    final gb = SessionScope.of(context);
    final sc = gb.settings;
    final ui = UiScope.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Select<(bool, double)>(
          listenable: sc,
          debugLabel: 'tube-head',
          select: () => (sc.settings.tubeOn, sc.settings.tubeGain),
          builder: (context, s, _) => Row(
            children: <Widget>[
              Expanded(
                child: LampButton(
                  key: const ValueKey<String>('tube-on'),
                  label: s.$1 ? 'TUBE ON' : 'TUBE OFF',
                  icon: Icons.local_fire_department_rounded,
                  lit: s.$1,
                  color: Pc.lcdText,
                  tooltip: 'Tube drive on the main output',
                  onPressed: () {
                    sc.setTubeOn(!s.$1);
                    ui.touched('TUBE', s.$1 ? 'OFF' : 'ON');
                  },
                ),
              ),
              const SizedBox(width: 8),
              _TubeGlow(on: s.$1, gain: s.$2),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.spaceEvenly,
          spacing: 4,
          runSpacing: 8,
          children: <Widget>[
            _SettingsKnob(
              keyName: 'tube-gain',
              label: 'TUBE GAIN',
              color: Pc.lcdText,
              read: (s) => s.tubeGain,
              write: sc.setTubeGain,
              format: ParamFormat.percent,
              defaultValue: 0.5,
            ),
            _SettingsKnob(
              keyName: 'master-level',
              label: 'MASTER',
              read: (s) => s.masterLevel,
              write: sc.setMasterLevel,
              format: ParamFormat.percent,
              defaultValue: 0.8,
            ),
            _SettingsKnob(
              keyName: 'master-tune',
              label: 'TUNE',
              min: -50,
              max: 50,
              bipolar: true,
              read: (s) => s.masterTune,
              write: sc.setMasterTune,
              format: (v) => '${v > 0 ? '+' : ''}${v.round()} ct',
              defaultValue: 0,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'The tube stage drives the main output only; aux outs stay clean. '
          'Tube gain works independently of the master level.',
          style: TextStyle(color: Pc.textMuted, fontSize: 11),
        ),
      ],
    );
  }
}

/// Static glow (no animation) whose intensity follows the gain.
class _TubeGlow extends StatelessWidget {
  const _TubeGlow({required this.on, required this.gain});

  final bool on;
  final double gain;

  @override
  Widget build(BuildContext context) {
    final l = on ? 0.35 + 0.65 * gain.clamp(0.0, 1.0) : 0.0;
    return Semantics(
      label: on ? 'Tube drive ${(gain * 100).round()}%' : 'Tube off',
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Color.lerp(Pc.panelRaised, Pc.lcdText, l * 0.8),
          border: Border.all(color: Pc.panelEdge),
          boxShadow: l > 0
              ? <BoxShadow>[
                  BoxShadow(
                    color: Pc.accent.withValues(alpha: 0.5 * l),
                    blurRadius: 6 + 14 * l,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: Icon(
          Icons.local_fire_department_rounded,
          size: 22,
          color: on ? Pc.lcdBackground : Pc.textDim,
        ),
      ),
    );
  }
}

/// Knob bound to a [GlobalSettings] value (leaf selector).
class _SettingsKnob extends StatelessWidget {
  const _SettingsKnob({
    required this.keyName,
    required this.label,
    required this.read,
    required this.write,
    required this.format,
    this.min = 0,
    this.max = 1,
    this.bipolar = false,
    this.defaultValue,
    this.color,
  });

  final String keyName;
  final String label;
  final double Function(GlobalSettings s) read;
  final ValueChanged<double> write;
  final String Function(double v) format;
  final double min;
  final double max;
  final bool bipolar;
  final double? defaultValue;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final sc = SessionScope.of(context).settings;
    final ui = UiScope.of(context);
    return Select<double>(
      listenable: sc,
      debugLabel: 'knob:$keyName',
      select: () => read(sc.settings),
      builder: (context, v, _) => Knob(
        key: ValueKey<String>('knob-$keyName'),
        label: label,
        value: v,
        min: min,
        max: max,
        bipolar: bipolar,
        defaultValue: defaultValue,
        color: color,
        format: format,
        width: 76,
        onChangeStart: (_) => settingsGestureBegin(sc),
        onChanged: (x) {
          write(x);
          ui.touched(label, format(x));
        },
        onChangeEnd: (_) => settingsGestureEnd(sc),
      ),
    );
  }
}
