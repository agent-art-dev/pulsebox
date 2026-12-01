import 'package:pulse_engine/pulse_engine.dart';

/// Dynamic FX slots (UX v5 §4): migration of v3 patterns (exactly 3 slots +
/// a global chain mode `fxChain`) to per-slot routing (1..8 slots, each with
/// an `input`: -1 = parts, k = slot k's output, k < slot).
///
/// The mapping is the engine's own `PE_G_FX_CHAIN` alias, so a migrated
/// pattern renders bit-identically (proved natively in
/// `packages/pulse_engine/native_test/test_fx_slots.cpp` and against the
/// pre-change engine):
///
/// | fxChain   | slot 1 input | slot 2 input |
/// |-----------|--------------|--------------|
/// | parallel  | -1           | -1           |
/// | 1→2 (a2b) | 0            | -1           |
/// | 2→3 (b2c) | -1           | 1            |
/// | 1→2→3     | 0            | 1            |
///
/// JSON: a migrated pattern carries `"fxRouting": "slots"`; its `fx` entries
/// may have `"input"`. Patterns without the marker are v3 data: their `fx`
/// (any length is cut/padded to 3) gets the inputs of `fxChain`. `fxChain`
/// is still written (the derived legacy mode, `parallel` when the routing
/// has no v3 equivalent) so older readers keep a sensible value.
abstract final class MigrationFxSlots {
  /// Marker value of the pattern field `fxRouting`.
  static const String marker = 'slots';

  /// Whether pattern [json] already uses per-slot routing.
  static bool isMigrated(Map<String, Object?> json) => json['fxRouting'] == marker;

  /// Slot inputs (length [count], ≥ 3 for v3 data) for legacy [chain].
  static List<int> inputsFromChain(FxChain chain, [int count = PeConst.fxSlots]) {
    final (a, b) = chain.inputs;
    return <int>[
      for (var s = 0; s < count; s++) s == 1 ? a : (s == 2 ? b : -1),
    ];
  }

  /// The v3 chain mode equivalent to [inputs], or [FxChain.parallel] when
  /// not representable (only written for older readers).
  static FxChain legacyChain(List<int> inputs) =>
      FxChain.fromInputs(inputs) ?? FxChain.parallel;

  /// Valid input for [slot] (rule of the engine: -1 or 0..slot-1).
  static int clampInput(int slot, int input) =>
      (input < -1 || input >= slot) ? -1 : input;

  /// In-place JSON migration of a v3 pattern map (no-op when migrated):
  /// sets `fx[i].input` from `fxChain` and adds the marker. Lenient: a
  /// missing `fx` list stays missing (the model's defaults apply).
  static Map<String, Object?> patternJson(Map<String, Object?> json) {
    if (isMigrated(json)) return json;
    final chain = _chainOf(json['fxChain']);
    final fx = json['fx'];
    if (fx is List) {
      final inputs = inputsFromChain(chain);
      json['fx'] = <Object?>[
        for (var i = 0; i < fx.length && i < PeConst.fxSlots; i++)
          if (fx[i] is Map)
            <String, Object?>{
              ...(fx[i] as Map).cast<String, Object?>(),
              if (inputs[i] != -1) 'input': inputs[i],
            }
          else
            fx[i],
      ];
    }
    json['fxRouting'] = marker;
    return json;
  }

  static FxChain _chainOf(Object? v) {
    if (v is String) {
      for (final c in FxChain.values) {
        if (c.name == v) return c;
      }
    }
    if (v is int) return FxChain.fromValue(v);
    return FxChain.parallel;
  }
}
