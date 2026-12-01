import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Pure UI state that the logic layer does not model: the LCD's
/// "last touched parameter" line and the latching SHIFT button.
class PulseUiState {
  PulseUiState();

  /// Last touched control (`('CUTOFF', '2.3 kHz')`), cleared after a while.
  final ValueNotifier<(String, String)?> lastTouched =
      ValueNotifier<(String, String)?>(null);

  /// Latching SHIFT (PITCH knob controls GLIDE while on).
  final ValueNotifier<bool> shift = ValueNotifier<bool>(false);

  /// Low power: meters ≤ 15 fps, no motion animation on knobs (persisted
  /// with the tile layout).
  final ValueNotifier<bool> lowPower = ValueNotifier<bool>(false);

  /// Performance overlay (hidden by default, not persisted).
  final ValueNotifier<bool> perfOverlay = ValueNotifier<bool>(false);

  /// Ribbon: a new touch retriggers the note (off = stays on the grid).
  final ValueNotifier<bool> ribbonRetrigger = ValueNotifier<bool>(true);

  /// Selected tab of the Sound tile (OSC · FILTER · MOD · AMP · FX); kept
  /// here so it survives the tile scrolling out of view.
  final ValueNotifier<int> soundTab = ValueNotifier<int>(0);

  /// Selected lane of the Steps tile (index into `StepLane.values`); kept
  /// here so it survives the tile scrolling out of view on phones.
  final ValueNotifier<int> stepsLane = ValueNotifier<int>(0);

  /// Meter refresh interval for the current power mode (null = every frame).
  Duration? get meterThrottle =>
      lowPower.value ? const Duration(milliseconds: 66) : null;

  Timer? _clear;

  void touched(String label, String value) {
    lastTouched.value = (label, value);
    _clear?.cancel();
    _clear = Timer(const Duration(milliseconds: 1800), () {
      lastTouched.value = null;
    });
  }

  void dispose() {
    _clear?.cancel();
    lastTouched.dispose();
    shift.dispose();
    lowPower.dispose();
    perfOverlay.dispose();
    ribbonRetrigger.dispose();
    soundTab.dispose();
    stepsLane.dispose();
  }
}

/// Provides [PulseUiState] to the tree (created by the shell).
class UiScope extends InheritedWidget {
  const UiScope({super.key, required this.state, required super.child});

  final PulseUiState state;

  /// The UI state, or a detached fallback when no scope exists (pages
  /// pushed in isolation in tests).
  static PulseUiState of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<UiScope>()?.state ?? _fallback;

  static final PulseUiState _fallback = PulseUiState();

  @override
  bool updateShouldNotify(UiScope oldWidget) =>
      !identical(state, oldWidget.state);
}
