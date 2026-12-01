import 'package:flutter/foundation.dart';

import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import '../param_format.dart';
import 'motion_recorder.dart';
import 'session_controller.dart';

/// The FX slots of the current pattern: 1..[PeConst.fxSlotsMax] slots
/// (UX v5 §4 "FX-Slots dynamisch"), each with type, P1/P2, on, input
/// routing ("parts" or "slot n"), FX motion and introspection (P1/P2 names
/// and units of the slot's type). Structural edits ([addSlot],
/// [removeSlot], [moveSlot]) and routing edits ([setSlotInput],
/// [setPartTarget]) are undoable.
///
/// Slot 0 is the v2 master FX (touch pad, MFX hold); its P1/P2/ON are
/// performance values in the engine, but the stored P1/P2 are pushed with
/// the pattern like the other slots. Which slot a part feeds is the part
/// param [PartParam.fxSelect] (`PartEditorController.setFxSelect`), the send
/// itself [PartParam.mfxSend].
class FxController extends SessionController {
  FxController(super.session, this.motion);

  final MotionRecorder motion;

  @override
  List<Listenable> get dependencies => <Listenable>[
    for (var i = 0; i < PeConst.fxSlotsMax; i++) session.slices.fxSlot(i),
    session.slices.fxChain,
    session.slices.fxSlotCount,
    session.slices.fxTargets,
  ];

  @override
  Object? selectKey() => (
    Object.hashAll(<Object?>[
      for (var i = 0; i < slices.fxSlotCount.value; i++) slices.fxSlot(i).value,
    ]),
    slices.fxSlotCount.value,
    Object.hashAll(slices.fxTargets.value),
  );

  /// Starts a knob drag on slot [slot]'s P1 ([which] 1) / P2 (2) (§17.3).
  void beginKnob(int slot, int which) =>
      session.beginGesture((#fx, slot, which), label: 'FX ${slot + 1} P$which');

  void endKnob() => session.endGesture();

  List<FxSlot> get slots => session.pattern.fx;
  FxSlot slot(int i) => slots[i];

  /// Legacy view of the routing (v3 chain mode; parallel when the routing
  /// has no v3 equivalent).
  FxChain get chain => session.pattern.fxChain;

  /// Number of slots of the current pattern (1..[PeConst.fxSlotsMax]).
  int get slotCount => slots.length;
  bool get canAddSlot => slotCount < PeConst.fxSlotsMax;
  bool get canRemoveSlot => slotCount > 1;

  /// Input of slot [i]: -1 = parts, k = slot k's output.
  int inputOf(int i) => slot(i).input;

  /// Choices of [setSlotInput] for slot [i]: -1 (parts) and 0..i-1.
  List<int> inputChoices(int i) => <int>[-1, for (var k = 0; k < i; k++) k];

  /// Whether slot [i]'s output feeds another slot (not mixed directly).
  bool isConsumed(int i) => session.pattern.consumedFxSlots.contains(i);

  /// Slots taking slot [i]'s output.
  List<int> slotsFedBy(int i) => <int>[
    for (var s = 0; s < slotCount; s++)
      if (slots[s].input == i) s,
  ];

  /// FX target of [part]: null = FX off, else the slot index.
  int? partTarget(int part) {
    final p = session.pattern.parts[part];
    return (p.mfxSend && p.fxSelect < slotCount) ? p.fxSelect : null;
  }

  /// Label for UI lists: "Slot 3 · Reverb Hall".
  String slotLabel(int i) => 'Slot ${i + 1} · ${typeName(i)}';
  EngineTables get tables => session.tables;

  /// Name of slot [i]'s FX type.
  String typeName(int i) => tables.nameOf(PeTable.mfx, slot(i).type);

  /// P1 (which 1) / P2 (which 2) meaning of slot [i]'s type.
  EditParamInfo paramInfo(int i, int which) =>
      tables.fxParam(slot(i).type, which);

  /// Formatted P1/P2 value of slot [i].
  String paramText(int i, int which) => ParamFormat.editUnit(
    paramInfo(i, which).unit,
    which == 2 ? slot(i).p2 : slot(i).p1,
  );

  /// Effective (motion-applied) value from the engine.
  double live(int i, FxParam p) => session.engine.liveFx(i, p);

  /// Parts feeding slot [i] (send on and FX select = i).
  List<int> partsOn(int i) => session.pattern.partsFeeding(i);

  // ---- dynamic slots ----------------------------------------------------

  /// "+ Slot": appends a new slot ([FxSlot.added], or [slot]); returns its
  /// index or null when [PeConst.fxSlotsMax] slots exist. Undoable.
  int? addSlot([FxSlot? slot]) {
    if (!canAddSlot) return null;
    final index = slotCount;
    final raw = slot ?? FxSlot.added();
    final t = raw.typeName.isEmpty
        ? tables.clampIndex(PeTable.mfx, raw.type)
        : tables.resolve(PeTable.mfx, raw.typeName, fallback: raw.type);
    final s = raw.copyWith(type: t, typeName: tables.nameOf(PeTable.mfx, t));
    session.updateCurrentPattern(
      (p) => p.withFxSlotAdded(s),
      undoLabel: 'Add FX slot ${index + 1}',
    );
    session.commands.setGlobalParam(GlobalParam.fxSlotCount, slotCount.toDouble());
    s.pushTo(session.commands, index);
    session.commands.setFxParam(index, FxParam.on, s.on ? 1 : 0);
    return index;
  }

  /// Removes slot [i] (not the last one). Parts that fed it switch to "FX:
  /// off", higher slots move down (routing follows). Undoable.
  void removeSlot(int i) {
    if (!canRemoveSlot || i < 0 || i >= slotCount) return;
    session.updateCurrentPattern(
      (p) => p.withFxSlotRemoved(i),
      undoLabel: 'Remove FX slot ${i + 1}',
    );
    session.resyncPattern();
  }

  /// Drag reorder: moves slot [from] to position [to]. Parts, inputs and
  /// motion follow; a chain link that would point forward is dropped
  /// (cycles are impossible). Undoable. Tails of moved slots restart.
  void moveSlot(int from, int to) {
    if (from == to || from < 0 || to < 0 || from >= slotCount || to >= slotCount) return;
    session.updateCurrentPattern(
      (p) => p.withFxSlotMoved(from, to),
      undoLabel: 'Move FX slot ${from + 1} to ${to + 1}',
    );
    session.resyncPattern();
  }

  /// Routing of slot [i]: [input] -1 = parts only, k (< i) = also slot k's
  /// output. Invalid values are ignored. Undoable.
  void setSlotInput(int i, int input) {
    if (i < 0 || i >= slotCount || input < -1 || input >= i) return;
    if (slot(i).input == input) return;
    session.updateCurrentPattern(
      (p) => p.updateFx(i, (f) => f.copyWith(input: input)),
      undoLabel: input < 0 ? 'FX ${i + 1} input: parts' : 'FX ${i + 1} input: slot ${input + 1}',
    );
    session.commands.setFxParam(i, FxParam.input, input.toDouble());
  }

  /// "FX: off / Slot 1..n" of [part]: null = send off; else MFX SEND on and
  /// FX SELECT = [slot]. Undoable (one step).
  void setPartTarget(int part, int? slot) {
    if (part < 0 || part >= PeConst.numParts) return;
    final s = (slot == null || slot < 0 || slot >= slotCount) ? null : slot;
    session.updateCurrentPattern(
      (p) => p.updatePart(
        part,
        (x) => s == null
            ? x.withParam(PartParam.mfxSend, 0)
            : x.withParam(PartParam.mfxSend, 1).withParam(PartParam.fxSelect, s.toDouble()),
      ),
      undoLabel: s == null ? 'Part ${part + 1} FX off' : 'Part ${part + 1} → FX ${s + 1}',
    );
    session.commands.setPartParam(part, PartParam.mfxSend, s == null ? 0 : 1);
    if (s != null) session.commands.setPartParam(part, PartParam.fxSelect, s.toDouble());
  }

  /// Routes every part to slot [i] (MFX SEND on, FX SELECT = [i]): the
  /// one-tap fix of the touch pad's "no parts are sent" hint. One undo step
  /// (undo re-pushes the pattern, restoring the previous routing).
  void sendAllPartsTo(int i) {
    final slot = i.clamp(0, slotCount - 1).toInt();
    final sel = slot.toDouble();
    session.updateCurrentPattern(
      (p) {
        var q = p;
        for (var k = 0; k < PeConst.numParts; k++) {
          q = q.updatePart(
            k,
            (x) => x
                .withParam(PartParam.mfxSend, 1)
                .withParam(PartParam.fxSelect, sel),
          );
        }
        return q;
      },
      undoLabel: 'Send all parts to FX ${slot + 1}',
    );
    for (var k = 0; k < PeConst.numParts; k++) {
      session.commands
        ..setPartParam(k, PartParam.mfxSend, 1)
        ..setPartParam(k, PartParam.fxSelect, sel);
    }
  }

  void setType(int i, int index) {
    final t = tables.clampIndex(PeTable.mfx, index);
    session.updateCurrentPattern(
      (p) => p.updateFx(
        i,
        (f) => f.copyWith(type: t, typeName: tables.nameOf(PeTable.mfx, t)),
      ),
      undoLabel: 'FX ${i + 1} type',
    );
    session.commands.setFxParam(i, FxParam.type, t.toDouble());
  }

  void setP1(int i, double v) => _setParam(i, FxParam.p1, v);
  void setP2(int i, double v) => _setParam(i, FxParam.p2, v);

  void _setParam(int i, FxParam param, double v) {
    final c = v.clamp(0.0, 1.0).toDouble();
    session.updateCurrentPattern(
      (p) => p.updateFx(
        i,
        (f) => param == FxParam.p1 ? f.copyWith(p1: c) : f.copyWith(p2: c),
      ),
      undoLabel: 'FX ${i + 1} ${param.name}',
      coalesce: (#fx, i, param),
    );
    session.commands.setFxParam(i, param, c);
    if (i == 0) {
      session.commands.setGlobalParam(
        param == FxParam.p1 ? GlobalParam.mfxX : GlobalParam.mfxY,
        c,
      );
    }
    session.emit(PerfEventType.fxParam, <num>[i, param.value, c]);
    final f = slot(i); // may lag during a gesture: use the new value
    motion.fxChanged(
      i,
      on: _liveOn(i),
      p1: param == FxParam.p1 ? c : f.p1,
      p2: param == FxParam.p2 ? c : f.p2,
    );
  }

  bool _liveOn(int i) {
    final v = live(i, FxParam.on);
    return v.isNaN ? slot(i).on : v >= 0.5;
  }

  /// Stored ON state (performance in the engine; sent at once and whenever
  /// the pattern becomes active). Slot 0's stored ON keeps the master FX on
  /// without touching the pad.
  void setOn(int i, bool on) {
    session.updateCurrentPattern(
      (p) => p.updateFx(i, (f) => f.copyWith(on: on)),
      undoLabel: 'FX ${i + 1} ${on ? 'on' : 'off'}',
    );
    session.commands.setFxParam(i, FxParam.on, on ? 1 : 0);
    session.emit(PerfEventType.fxParam, <num>[i, FxParam.on.value, on ? 1 : 0]);
  }

  void toggleOn(int i) => setOn(i, !slot(i).on);

  /// Legacy (v3 chain selector): sets the inputs of slots 1/2 like the
  /// engine alias; other slots keep theirs.
  void setChain(FxChain chain) {
    session.updateCurrentPattern(
      (p) => p.copyWith(fxChain: chain),
      undoLabel: 'FX chain',
    );
    // The engine alias (PE_G_FX_CHAIN) writes the same slot 1/2 inputs.
    session.commands.setGlobalParam(GlobalParam.fxChain, chain.value.toDouble());
  }

  /// Live (not stored) P1/P2 of slot [i], e.g. from the touch pad; with
  /// REC on it records FX motion. [on] engages the slot while touching.
  void touch(int i, {required double p1, required double p2, bool on = true}) {
    final a = p1.clamp(0.0, 1.0).toDouble();
    final b = p2.clamp(0.0, 1.0).toDouble();
    if (i == 0) {
      session.commands
        ..setGlobalParam(GlobalParam.mfxX, a)
        ..setGlobalParam(GlobalParam.mfxY, b)
        ..setGlobalParam(GlobalParam.mfxOn, on ? 1 : 0);
    } else {
      session.commands
        ..setFxParam(i, FxParam.p1, a)
        ..setFxParam(i, FxParam.p2, b)
        ..setFxParam(i, FxParam.on, on ? 1 : 0);
    }
    session.emit(PerfEventType.fxParam, <num>[i, FxParam.p1.value, a]);
    session.emit(PerfEventType.fxParam, <num>[i, FxParam.p2.value, b]);
    motion.fxChanged(i, on: on, p1: a, p2: b);
  }

  /// Ends a [touch]: restores the stored P1/P2/ON of slot [i] (slot 0 keeps
  /// the effect on when MFX HOLD is on).
  void release(int i) {
    final f = slot(i);
    if (i == 0) {
      final on = f.on || session.pattern.mfxHold;
      session.commands.setGlobalParam(GlobalParam.mfxOn, on ? 1 : 0);
      motion.fxChanged(0, on: on, p1: f.p1, p2: f.p2);
      return;
    }
    session.commands
      ..setFxParam(i, FxParam.p1, f.p1)
      ..setFxParam(i, FxParam.p2, f.p2)
      ..setFxParam(i, FxParam.on, f.on ? 1 : 0);
    motion.fxChanged(i, on: f.on, p1: f.p1, p2: f.p2);
  }

  /// Clears slot [i]'s motion (all slots when null).
  void clearMotion([int? i]) {
    session.updateCurrentPattern(
      (p) => p.copyWith(
        fx: <FxSlot>[
          for (var s = 0; s < p.fx.length; s++)
            (i == null || i == s) ? p.fx[s].copyWith(motion: MfxMotion.empty) : p.fx[s],
        ],
      ),
      undoLabel: 'Clear FX motion',
    );
    session.commands.clearFxMotion(i ?? -1);
  }
}
