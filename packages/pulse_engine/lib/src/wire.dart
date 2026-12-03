// Wire formats v1 (docs/PERFORMANCE.md "Wire formats", normative):
// W1 binary command batch, W2 pattern blob, W3 readout block + raw output
// events. Pure Dart (no dart:ffi / dart:js_interop): used by the web engine
// (batches to the JS bridge), the native engine (blobs to the C ABI), the
// fake engine (reference decoders) and tests.

import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_engine.dart';
import 'constants.dart';

/// Binary command batch opcodes (`pe_opcode`, stable, append only).
abstract final class WireOp {
  static const int nop = 0;
  static const int setWatch = 32;
  static const int patternBlob = 33;

  /// `argc` value marking an extended record.
  static const int extended = 0xFFFF;

  /// Opcodes ≥ this are host records (never written by Dart).
  static const int hostBase = 0xFF00;
}

/// Wire constants (`pulse_engine.h`).
abstract final class WireConst {
  static const int wireVersion = 1;
  static const int blobVersion = 1;

  /// PE_PATTERN_BLOB_MINOR: 1 = FX section n <= 8 + section 8 FX_ROUTING.
  /// The header version stays 1 (older blobs load unchanged).
  static const int blobMinor = 1;
  static const int blobMagic = 0x31504250; // "PBP1"
  static const int blobHeaderBytes = 16;
  static const int blobMaxBytes = 1 << 20;
  static const int maxWatch = 64;
  static const int readoutHeaderWords = 64;
  static const int readoutMaxWords = readoutHeaderWords + maxWatch;
  static const int outEventBytes = 24;

  /// `pe_cmd_batch` result: stopped in front of a host record.
  static const int batchHostRecord = 1;
}

/// Opcode and argument signature (`i` int32, `u` uint32, `f` float32) of
/// every fixed-size command, by C function name.
const Map<String, (int, String)> wireSignatures = <String, (int, String)>{
  'pe_set_edit_target': (1, 'i'),
  'pe_commit_pending': (2, 'i'),
  'pe_set_part_param': (3, 'iif'),
  'pe_set_global_param': (4, 'if'),
  'pe_set_step': (5, 'iiiiiiiff'),
  'pe_set_motion': (6, 'iiif'),
  'pe_clear_motion': (7, 'i'),
  'pe_set_mfx_motion': (8, 'iiff'),
  'pe_clear_mfx_motion': (9, ''),
  'pe_clear_pattern': (10, ''),
  'pe_play': (11, ''),
  'pe_stop': (12, ''),
  'pe_note_on': (13, 'iif'),
  'pe_note_off': (14, 'ii'),
  'pe_all_notes_off': (15, ''),
  'pe_set_step_jump': (16, 'ii'),
  'pe_sample_set_points': (17, 'iiiii'),
  'pe_sample_free': (18, 'i'),
  'pe_set_fx_param': (19, 'iif'),
  'pe_set_fx_motion': (20, 'iiiff'),
  'pe_clear_fx_motion': (21, 'i'),
  'pe_pause': (22, ''),
  'pe_resume': (23, ''),
  'pe_set_step_jump128': (24, 'uuuu'),
  'pe_roll_hold': (25, 'ii'),
  'pe_ribbon': (26, 'iiffi'),
  'pe_pitch_bend': (27, 'if'),
  'pe_add_timed_event': (28, 'iiiiff'),
  'pe_clear_timed_events': (29, ''),
  'pe_bpm_scan_start': (30, 'f'),
  'pe_bpm_scan_cancel': (31, ''),
};

final Map<int, (String, String)> _byOp = <int, (String, String)>{
  for (final e in wireSignatures.entries) e.value.$1: (e.key, e.value.$2),
};

/// Commands after which earlier values may no longer be overwritten in
/// place (they change the edit target / buffer / transport state).
const Set<int> _barrierOps = <int>{
  1, 2, 7, 9, 10, 11, 12, 15, 17, 18, 21, 22, 23, 28, 29, 33, //
};

/// W1 encoder: concatenates command records into one reusable buffer.
///
/// With [coalesce] (default) a later value for the same target (part param,
/// global, FX param, motion point, step, FX/MFX motion point, pitch bend)
/// overwrites the earlier record in place – last value wins – unless a
/// barrier (edit target, commit, clear, transport, blob, timed events,
/// samples) lies between them, so order-dependent semantics are kept. Notes,
/// ribbon, roll and step jump are never coalesced.
final class CommandBatchEncoder {
  CommandBatchEncoder({int initialCapacity = 4096, this.coalesce = true})
    : _buf = Uint8List(initialCapacity < 64 ? 64 : initialCapacity) {
    _bd = ByteData.sublistView(_buf);
  }

  final bool coalesce;
  Uint8List _buf;
  late ByteData _bd;
  int _len = 0;
  int _records = 0;
  int _coalesced = 0;
  final Map<double, int> _slots = <double, int>{};

  /// Encoded bytes.
  int get length => _len;
  bool get isEmpty => _len == 0;

  /// Records in the buffer (coalesced ones not counted twice).
  int get recordCount => _records;

  /// Commands merged into an earlier record since the last [clear].
  int get coalescedCount => _coalesced;

  /// View of the encoded bytes (valid until the next [add] / [clear]).
  Uint8List get bytes => Uint8List.sublistView(_buf, 0, _len);

  /// Empties the buffer (keeps its capacity).
  void clear() {
    _len = 0;
    _records = 0;
    _coalesced = 0;
    _slots.clear();
  }

  void _ensure(int extra) {
    final need = _len + extra;
    if (need <= _buf.length) return;
    var cap = _buf.length * 2;
    while (cap < need) {
      cap *= 2;
    }
    final next = Uint8List(cap)..setRange(0, _len, _buf);
    _buf = next;
    _bd = ByteData.sublistView(_buf);
  }

  /// Coalescing key (or null) of a record. Arithmetic, not shifts (dart2js).
  static double? _key(int op, List<num> a) {
    int at(int i) => a[i].toInt();
    bool ok(int v, int max) => v >= 0 && v < max;
    switch (op) {
      case 3: // part param
      case 19: // fx param
        if (!ok(at(0), 64) || !ok(at(1), 64)) return null;
        return ((op * 64.0 + at(0)) * 1024 + at(1)) * 1024;
      case 4: // global
        if (!ok(at(0), 1024)) return null;
        return (op * 64.0 * 1024 + at(0)) * 1024;
      case 6: // motion point
        if (!ok(at(0), 64) || !ok(at(1), 1024) || !ok(at(2), 1024)) {
          return null;
        }
        return ((op * 64.0 + at(0)) * 1024 + at(1)) * 1024 + at(2);
      case 5: // step
      case 20: // fx motion
        if (!ok(at(0), 64) || !ok(at(1), 1024)) return null;
        return ((op * 64.0 + at(0)) * 1024) * 1024 + at(1);
      case 8: // mfx motion
        if (!ok(at(0), 1024)) return null;
        return (op * 64.0 * 1024) * 1024 + at(0);
      case 27: // pitch bend
        if (!ok(at(0), 64)) return null;
        return (op * 64.0 + at(0)) * 1024 * 1024;
    }
    return null;
  }

  /// Appends [c] (any command [wireSignatures] knows, plus
  /// `pe_set_watch` and `pe_load_pattern_blob`). Returns the bytes added
  /// (0 when coalesced). Throws [ArgumentError] for unknown commands.
  int add(EngineCommand c) {
    if (c.name == 'pe_load_pattern_blob') {
      final data = c.data;
      if (data == null) throw ArgumentError('pattern blob without data');
      return addPatternBlob(data, c.intArg(0));
    }
    if (c.name == 'pe_set_watch') {
      return _addWatchArgs(c.args);
    }
    final sig = wireSignatures[c.name];
    if (sig == null) throw ArgumentError('no wire opcode for ${c.name}');
    final op = sig.$1;
    final types = sig.$2;
    final a = c.args;
    if (a.length != types.length) {
      throw ArgumentError('${c.name}: ${a.length} args, expected ${types.length}');
    }
    if (_barrierOps.contains(op)) _slots.clear();
    final key = coalesce ? _key(op, a) : null;
    if (key != null) {
      final at = _slots[key];
      if (at != null) {
        _writeArgs(at + 4, types, a);
        _coalesced++;
        return 0;
      }
      _slots[key] = _len;
    }
    final size = 4 + 4 * types.length;
    _ensure(size);
    _bd.setUint16(_len, op, Endian.little);
    _bd.setUint16(_len + 2, types.length, Endian.little);
    _writeArgs(_len + 4, types, a);
    _len += size;
    _records++;
    return size;
  }

  void _writeArgs(int at, String types, List<num> a) {
    for (var i = 0; i < types.length; i++) {
      final o = at + 4 * i;
      switch (types.codeUnitAt(i)) {
        case 0x66: // f
          _bd.setFloat32(o, a[i].toDouble(), Endian.little);
        case 0x75: // u
          _bd.setUint32(o, a[i].toInt().toUnsigned(32), Endian.little);
        default:
          _bd.setInt32(o, a[i].toInt(), Endian.little);
      }
    }
  }

  /// Appends op 32 (SET_WATCH) for `[part, param]` pairs (≤ 64).
  int addWatch(List<int> pairs) {
    final n = pairs.length ~/ 2;
    return _addWatchArgs(<num>[n, ...pairs.take(2 * n)]);
  }

  int _addWatchArgs(List<num> args) {
    final size = 4 + 4 * args.length;
    _ensure(size);
    _bd.setUint16(_len, WireOp.setWatch, Endian.little);
    _bd.setUint16(_len + 2, args.length, Endian.little);
    for (var i = 0; i < args.length; i++) {
      _bd.setInt32(_len + 4 + 4 * i, args[i].toInt(), Endian.little);
    }
    _len += size;
    _records++;
    return size;
  }

  /// Appends op 33 (PATTERN_BLOB, extended record) for [target]
  /// ([EditTarget.value]).
  int addPatternBlob(Uint8List blob, int target) {
    _slots.clear();
    final padded = (blob.length + 3) & ~3;
    final words = 1 + padded ~/ 4;
    final size = 8 + 4 * words;
    _ensure(size);
    _bd.setUint16(_len, WireOp.patternBlob, Endian.little);
    _bd.setUint16(_len + 2, WireOp.extended, Endian.little);
    _bd.setUint32(_len + 4, words, Endian.little);
    _bd.setInt32(_len + 8, target, Endian.little);
    _buf.setRange(_len + 12, _len + 12 + blob.length, blob);
    for (var i = _len + 12 + blob.length; i < _len + size; i++) {
      _buf[i] = 0;
    }
    _len += size;
    _records++;
    return size;
  }
}

/// Reference W1 decoder (tests, fake engine, native fallback). Fixed
/// records become [EngineCommand.raw] (ints / doubles as encoded), op 32
/// `pe_set_watch`, op 33 [EngineCommand.loadPatternBlob]; NOP and host
/// records are skipped. Throws [FormatException] on framing errors.
List<EngineCommand> decodeCommandBatch(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  final out = <EngineCommand>[];
  var o = 0;
  while (o < bytes.length) {
    if (o + 4 > bytes.length) throw FormatException('truncated record', o);
    final op = bd.getUint16(o, Endian.little);
    var argc = bd.getUint16(o + 2, Endian.little);
    var body = o + 4;
    if (argc == WireOp.extended) {
      if (o + 8 > bytes.length) throw FormatException('truncated ext', o);
      argc = bd.getUint32(o + 4, Endian.little);
      body = o + 8;
    }
    final end = body + 4 * argc;
    if (end > bytes.length) throw FormatException('record overflows', o);
    if (op == WireOp.patternBlob) {
      final target = bd.getInt32(body, Endian.little);
      final blobStart = body + 4;
      var blobLen = end - blobStart;
      if (blobLen >= 12) {
        final total = bd.getUint32(blobStart + 8, Endian.little);
        if (total <= blobLen) blobLen = total;
      }
      out.add(
        EngineCommand.loadPatternBlob(
          Uint8List.fromList(bytes.sublist(blobStart, blobStart + blobLen)),
          EditTarget.values.firstWhere(
            (t) => t.value == target,
            orElse: () => EditTarget.active,
          ),
        ),
      );
    } else if (op == WireOp.setWatch) {
      out.add(
        EngineCommand.raw('pe_set_watch', <num>[
          for (var i = 0; i < argc; i++) bd.getInt32(body + 4 * i, Endian.little),
        ]),
      );
    } else if (op != WireOp.nop && op < WireOp.hostBase) {
      final sig = _byOp[op];
      if (sig != null && sig.$2.length == argc) {
        final types = sig.$2;
        out.add(
          EngineCommand.raw(sig.$1, <num>[
            for (var i = 0; i < argc; i++)
              switch (types.codeUnitAt(i)) {
                0x66 => bd.getFloat32(body + 4 * i, Endian.little),
                0x75 => bd.getUint32(body + 4 * i, Endian.little),
                _ => bd.getInt32(body + 4 * i, Endian.little),
              },
          ]),
        );
      }
      // Unknown op / wrong argc: skipped (engine counts it as rejected).
    }
    o = end;
  }
  return out;
}

// ---------------------------------------------------------------------------
// W2 pattern blob
// ---------------------------------------------------------------------------

abstract final class _Sec {
  static const int globals = 1;
  static const int partParams = 2;
  static const int steps = 3;
  static const int motion = 4;
  static const int fx = 5;
  static const int fxMotion = 6;
  static const int events = 7;
  static const int fxRouting = 8; // blob minor 1
}

final class _BlobStep {
  _BlobStep(this.notes, this.velocity, this.gate, this.flags);
  final List<int> notes; // 4 entries, -1 = none
  final double velocity;
  final double gate;

  /// v3.1 step flags (`pe_set_step` on, 16 bits; 1 = plain on).
  final int flags;
}

final class _BlobEvent {
  _BlobEvent(this.tick, this.type, this.part, this.param, this.v1, this.v2);
  final int tick;
  final int type;
  final int part;
  final int param;
  final double v1;
  final double v2;
}

/// W2 encoder: an [EngineCommands] sink that collects the pattern data of
/// a full pattern push (e.g. `GroovePattern.pushTo(encoder)`) and builds the
/// equivalent blob with [build]. The result is deterministic (sections in id
/// order, records sorted) and equal in effect to `pe_clear_pattern` + the
/// received commands on the target buffer.
///
/// Commands that are not pattern data (FX ON, performance globals, notes,
/// edit target / commit …) are not part of a blob: they are collected in
/// [passthrough] (in order) for the caller to send after the blob.
final class PatternBlobEncoder with EngineCommandEncoder {
  PatternBlobEncoder() {
    reset();
  }

  static const int _slots = PeConst.numPartSlots;
  static const int _params = PartParam.count;
  static const int _steps = PeConst.maxSteps;

  final Map<int, double> _globals = <int, double>{};
  final Float32List _partParams = Float32List(_slots * _params);
  final Map<int, _BlobStep> _stepRecs = <int, _BlobStep>{};
  final Map<int, Float32List> _lanes = <int, Float32List>{};
  final List<int> _fxFlags = List<int>.filled(PeConst.fxSlotsMax, 0);
  final List<double> _fxValues = List<double>.filled(PeConst.fxSlotsMax * 3, 0);

  /// Slot inputs as the command sequence leaves them (incl. the
  /// [GlobalParam.fxChain] alias); written as section 8 when an explicit
  /// [FxParam.input] was sent.
  final List<int> _fxInputs = List<int>.filled(PeConst.fxSlotsMax, -1);
  bool _fxRouting = false;
  final Map<int, (int, double, double)> _fxMotion =
      <int, (int, double, double)>{};
  final List<_BlobEvent> _events = <_BlobEvent>[];

  /// Non-pattern commands received (send them after the blob).
  final List<EngineCommand> passthrough = <EngineCommand>[];

  /// Clears everything (like `pe_clear_pattern`) and [passthrough].
  void reset() {
    _clearPattern();
    passthrough.clear();
  }

  void _clearPattern() {
    _globals.clear();
    _partParams.fillRange(0, _partParams.length, double.nan);
    _stepRecs.clear();
    _lanes.clear();
    _fxFlags.fillRange(0, _fxFlags.length, 0);
    _fxInputs.fillRange(0, _fxInputs.length, -1);
    _fxRouting = false;
    _fxMotion.clear();
    _events.clear();
  }

  @override
  void send(EngineCommand c) {
    int i(int n) => c.intArg(n);
    double d(int n) => c.doubleArg(n);
    switch (c.name) {
      case 'pe_clear_pattern':
        _clearPattern();
      case 'pe_set_global_param':
        final g = GlobalParam.fromValue(i(0));
        if (g == null || !g.isPatternScoped) {
          passthrough.add(c);
        } else if (g == GlobalParam.mfxType) {
          _fxFlags[0] |= 1;
          _fxValues[0] = d(1);
        } else {
          _globals[g.value] = d(1);
          if (g == GlobalParam.fxChain) {
            final (a, b) = FxChain.fromValue(g.clamp(d(1)).toInt()).inputs;
            _fxInputs[1] = a;
            _fxInputs[2] = b;
          }
        }
      case 'pe_set_part_param':
        final p = i(0);
        final q = i(1);
        if (p < 0 || p >= _slots || q < 0 || q >= _params) {
          throw ArgumentError('blob: part param $p/$q');
        }
        _partParams[p * _params + q] = d(2);
      case 'pe_set_step':
        final key = i(0) * _steps + i(1);
        if (i(2) == 0) {
          _stepRecs.remove(key);
        } else {
          _stepRecs[key] = _BlobStep(
            <int>[i(3), i(4), i(5), i(6)],
            d(7),
            d(8),
            i(2) & 0xffff,
          );
        }
      case 'pe_set_motion':
        final key = i(0) * 64 + i(1);
        final v = d(3);
        if (v.isNaN) {
          final lane = _lanes[key];
          if (lane != null) lane[i(2)] = double.nan;
        } else {
          final lane = _lanes[key] ??=
              (Float32List(_steps)..fillRange(0, _steps, double.nan));
          lane[i(2)] = v;
        }
      case 'pe_clear_motion':
        final part = i(0);
        if (part == -1) {
          _lanes.clear();
        } else {
          _lanes.removeWhere((k, _) => k ~/ 64 == part);
        }
      case 'pe_set_fx_param':
        final slot = i(0);
        final param = i(1);
        if (param == FxParam.on.value) {
          passthrough.add(c);
        } else if (param == FxParam.input.value) {
          _fxInputs[slot] = d(2).round();
          _fxRouting = true;
        } else {
          _fxFlags[slot] |= 1 << param;
          _fxValues[slot * 3 + param] = d(2);
        }
      case 'pe_set_mfx_motion':
        _fxMotion[i(0)] = (i(1), d(2), d(3));
      case 'pe_set_fx_motion':
        _fxMotion[i(0) * _steps + i(1)] = (i(2), d(3), d(4));
      case 'pe_clear_mfx_motion':
        _fxMotion.removeWhere((k, _) => k ~/ _steps == 0);
      case 'pe_clear_fx_motion':
        final slot = i(0);
        if (slot == -1) {
          _fxMotion.clear();
        } else {
          _fxMotion.removeWhere((k, _) => k ~/ _steps == slot);
        }
      case 'pe_add_timed_event':
        _events.add(_BlobEvent(i(0), i(1), i(2), i(3), d(4), d(5)));
      case 'pe_clear_timed_events':
        _events.clear();
      default:
        passthrough.add(c);
    }
  }

  /// Builds the blob (W2 v1).
  Uint8List build() {
    final w = _BlobWriter();
    w.u32(WireConst.blobMagic);
    w.u16(WireConst.blobVersion);
    w.u16(WireConst.blobHeaderBytes);
    w.u32(0); // totalBytes, patched below
    w.u32(0); // flags

    // 1 GLOBALS
    if (_globals.isNotEmpty) {
      final ids = _globals.keys.toList()..sort();
      final s = w.begin(_Sec.globals);
      w.u32(ids.length);
      for (final id in ids) {
        w
          ..u32(id)
          ..f32(_globals[id]!);
      }
      w.end(s);
    }
    // 2 PART_PARAMS (dense, NaN = default)
    var anyParam = false;
    for (final v in _partParams) {
      if (!v.isNaN) {
        anyParam = true;
        break;
      }
    }
    if (anyParam) {
      final s = w.begin(_Sec.partParams);
      w
        ..u32(_slots)
        ..u32(_params);
      for (final v in _partParams) {
        w.f32(v);
      }
      w.end(s);
    }
    // 3 STEPS (sorted by part, step)
    if (_stepRecs.isNotEmpty) {
      final keys = _stepRecs.keys.toList()..sort();
      final s = w.begin(_Sec.steps);
      w.u32(keys.length);
      for (final k in keys) {
        final r = _stepRecs[k]!;
        w
          ..u8(k ~/ _steps)
          ..u8(k % _steps)
          ..u8(r.flags & 0xff == 0 ? 1 : r.flags & 0xff)
          ..u8((r.flags >> 8) & 0xff);
        for (final n in r.notes) {
          w.i8(n);
        }
        w
          ..f32(r.velocity)
          ..f32(r.gate);
      }
      w.end(s);
    }
    // 4 MOTION (lanes sorted by part, param)
    final laneKeys = <int>[
      for (final e in _lanes.entries)
        if (e.value.any((v) => !v.isNaN)) e.key,
    ]..sort();
    if (laneKeys.isNotEmpty) {
      final s = w.begin(_Sec.motion);
      w.u32(laneKeys.length);
      for (final k in laneKeys) {
        final lane = _lanes[k]!;
        w
          ..u8(k ~/ 64)
          ..u8(k % 64)
          ..u16(0);
        final masks = <int>[0, 0, 0, 0];
        for (var st = 0; st < _steps; st++) {
          if (!lane[st].isNaN) masks[st ~/ 32] += math.pow(2, st % 32).toInt();
        }
        for (final m in masks) {
          w.u32(m);
        }
        for (var st = 0; st < _steps; st++) {
          if (!lane[st].isNaN) w.f32(lane[st]);
        }
      }
      w.end(s);
    }
    // 5 FX
    var fxCount = 0;
    for (var sl = 0; sl < PeConst.fxSlotsMax; sl++) {
      if (_fxFlags[sl] != 0) fxCount = sl + 1;
    }
    if (fxCount > 0) {
      final s = w.begin(_Sec.fx);
      w.u32(fxCount);
      for (var sl = 0; sl < fxCount; sl++) {
        final f = _fxFlags[sl];
        w.u32(f);
        for (var q = 0; q < 3; q++) {
          w.f32((f >> q) & 1 == 1 ? _fxValues[sl * 3 + q] : 0);
        }
      }
      w.end(s);
    }
    // 6 FX_MOTION (sorted by slot, step)
    if (_fxMotion.isNotEmpty) {
      final keys = _fxMotion.keys.toList()..sort();
      final s = w.begin(_Sec.fxMotion);
      w.u32(keys.length);
      for (final k in keys) {
        final r = _fxMotion[k]!;
        w
          ..u8(k ~/ _steps)
          ..u8(k % _steps)
          ..i8(r.$1 < 0 ? -1 : (r.$1 > 0 ? 1 : 0))
          ..u8(0)
          ..f32(r.$2)
          ..f32(r.$3);
      }
      w.end(s);
    }
    // 8 FX_ROUTING (blob minor 1): u32 count (0 = keep GLOBALS') | u32 n | n x i32
    if (_fxRouting) {
      // All slots: an explicit -1 must override a GLOBALS fxChain alias.
      const n = PeConst.fxSlotsMax;
      final s = w.begin(_Sec.fxRouting);
      w
        ..u32(0)
        ..u32(n);
      for (var sl = 0; sl < n; sl++) {
        w.i32(_fxInputs[sl]);
      }
      w.end(s);
    }
    // 7 EVENTS (record order)
    if (_events.isNotEmpty) {
      final s = w.begin(_Sec.events);
      w.u32(_events.length);
      for (final e in _events) {
        w
          ..i32(e.tick)
          ..u8(e.type)
          ..u8(e.part)
          ..i16(e.param)
          ..f32(e.v1)
          ..f32(e.v2);
      }
      w.end(s);
    }
    final out = w.take();
    ByteData.sublistView(out).setUint32(8, out.length, Endian.little);
    return out;
  }
}

final class _BlobWriter {
  Uint8List _b = Uint8List(4096);
  late ByteData _d = ByteData.sublistView(_b);
  int _n = 0;

  void _ensure(int k) {
    if (_n + k <= _b.length) return;
    var cap = _b.length * 2;
    while (cap < _n + k) {
      cap *= 2;
    }
    _b = Uint8List(cap)..setRange(0, _n, _b);
    _d = ByteData.sublistView(_b);
  }

  void u8(int v) {
    _ensure(1);
    _d.setUint8(_n++, v & 0xFF);
  }

  void i8(int v) {
    _ensure(1);
    _d.setInt8(_n++, v);
  }

  void u16(int v) {
    _ensure(2);
    _d.setUint16(_n, v, Endian.little);
    _n += 2;
  }

  void i16(int v) {
    _ensure(2);
    _d.setInt16(_n, v, Endian.little);
    _n += 2;
  }

  void u32(int v) {
    _ensure(4);
    _d.setUint32(_n, v.toUnsigned(32), Endian.little);
    _n += 4;
  }

  void i32(int v) {
    _ensure(4);
    _d.setInt32(_n, v, Endian.little);
    _n += 4;
  }

  void f32(double v) {
    _ensure(4);
    _d.setFloat32(_n, v, Endian.little);
    _n += 4;
  }

  /// Starts section [id]; returns the offset of its size field.
  int begin(int id) {
    u16(id);
    u16(0);
    u32(0);
    return _n - 4;
  }

  void end(int sizeAt) {
    _d.setUint32(sizeAt, _n - sizeAt - 4, Endian.little);
  }

  Uint8List take() => Uint8List.fromList(Uint8List.sublistView(_b, 0, _n));
}

/// Reference W2 decoder: the command sequence the blob stands for
/// (`pe_clear_pattern`, then the sections in id order), to be applied to the
/// blob's target buffer. Throws [FormatException] on invalid blobs.
List<EngineCommand> decodePatternBlob(Uint8List blob) {
  final d = ByteData.sublistView(blob);
  if (blob.length < 16 ||
      d.getUint32(0, Endian.little) != WireConst.blobMagic ||
      d.getUint16(4, Endian.little) != WireConst.blobVersion) {
    throw const FormatException('not a pattern blob v1');
  }
  final header = d.getUint16(6, Endian.little);
  final total = d.getUint32(8, Endian.little);
  if (total != blob.length || d.getUint32(12, Endian.little) != 0) {
    throw const FormatException('blob size/flags mismatch');
  }
  final sections = <int, (int, int)>{};
  var o = header;
  while (o < total) {
    if (o + 8 > total) throw FormatException('truncated section', o);
    final id = d.getUint16(o, Endian.little);
    final size = d.getUint32(o + 4, Endian.little);
    if (o + 8 + size > total) throw FormatException('section overflows', o);
    if (sections.containsKey(id)) throw FormatException('duplicate $id', o);
    sections[id] = (o + 8, size);
    o += 8 + size;
  }
  final out = <EngineCommand>[EngineCommand.raw('pe_clear_pattern')];
  int u32(int at) => d.getUint32(at, Endian.little);
  double f32(int at) => d.getFloat32(at, Endian.little);
  for (var id = 1; id <= 8; id++) {
    final s = sections[id];
    if (s == null) continue;
    var p = s.$1;
    switch (id) {
      case _Sec.globals:
        final n = u32(p);
        p += 4;
        for (var k = 0; k < n; k++, p += 8) {
          out.add(EngineCommand.raw('pe_set_global_param', <num>[u32(p), f32(p + 4)]));
        }
      case _Sec.partParams:
        final slots = u32(p);
        final params = u32(p + 4);
        p += 8;
        for (var sl = 0; sl < slots; sl++) {
          for (var q = 0; q < params; q++, p += 4) {
            final v = f32(p);
            if (v.isNaN || q >= PartParam.count) continue;
            out.add(EngineCommand.raw('pe_set_part_param', <num>[sl, q, v]));
          }
        }
      case _Sec.steps:
        final n = u32(p);
        p += 4;
        for (var k = 0; k < n; k++, p += 16) {
          if (d.getUint8(p + 2) == 0) continue;
          out.add(
            EngineCommand.raw('pe_set_step', <num>[
              d.getUint8(p),
              d.getUint8(p + 1),
              d.getUint8(p + 2) | (d.getUint8(p + 3) << 8),
              d.getInt8(p + 4),
              d.getInt8(p + 5),
              d.getInt8(p + 6),
              d.getInt8(p + 7),
              f32(p + 8),
              f32(p + 12),
            ]),
          );
        }
      case _Sec.motion:
        final lanes = u32(p);
        p += 4;
        for (var k = 0; k < lanes; k++) {
          final part = d.getUint8(p);
          final param = d.getUint8(p + 1);
          final masks = <int>[for (var m = 0; m < 4; m++) u32(p + 4 + 4 * m)];
          p += 20;
          for (var st = 0; st < PeConst.maxSteps; st++) {
            if ((masks[st ~/ 32] >> (st % 32)) & 1 == 1) {
              out.add(EngineCommand.raw('pe_set_motion', <num>[part, param, st, f32(p)]));
              p += 4;
            }
          }
        }
      case _Sec.fx:
        final n = u32(p);
        p += 4;
        for (var sl = 0; sl < n; sl++, p += 16) {
          final flags = u32(p);
          for (var q = 0; q < 3; q++) {
            if ((flags >> q) & 1 == 1) {
              out.add(EngineCommand.raw('pe_set_fx_param', <num>[sl, q, f32(p + 4 + 4 * q)]));
            }
          }
        }
      case _Sec.fxMotion:
        final n = u32(p);
        p += 4;
        for (var k = 0; k < n; k++, p += 12) {
          out.add(
            EngineCommand.raw('pe_set_fx_motion', <num>[
              d.getUint8(p),
              d.getUint8(p + 1),
              d.getInt8(p + 2),
              f32(p + 4),
              f32(p + 8),
            ]),
          );
        }
      case _Sec.fxRouting:
        final count = u32(p);
        final n = u32(p + 4);
        p += 8;
        for (var sl = 0; sl < n; sl++, p += 4) {
          out.add(
            EngineCommand.raw('pe_set_fx_param', <num>[
              sl,
              FxParam.input.value,
              d.getInt32(p, Endian.little),
            ]),
          );
        }
        if (count > 0) {
          out.add(
            EngineCommand.raw('pe_set_global_param', <num>[
              GlobalParam.fxSlotCount.value,
              count,
            ]),
          );
        }
      case _Sec.events:
        final n = u32(p);
        p += 4;
        for (var k = 0; k < n; k++, p += 16) {
          out.add(
            EngineCommand.raw('pe_add_timed_event', <num>[
              d.getInt32(p, Endian.little),
              d.getUint8(p + 4),
              d.getUint8(p + 5),
              d.getInt16(p + 6, Endian.little),
              f32(p + 8),
              f32(p + 12),
            ]),
          );
        }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// W3 readout block + raw output events
// ---------------------------------------------------------------------------

/// Typed view of a readout block (W3): [i32] and [f32] alias the same 32-bit
/// words (no copies, no per-element interop beyond the view itself).
final class ReadoutBlock {
  ReadoutBlock(this.i32, this.f32);

  /// A block over [buffer] (≥ [WireConst.readoutMaxWords] words at
  /// [offsetBytes]).
  factory ReadoutBlock.over(ByteBuffer buffer, [int offsetBytes = 0]) =>
      ReadoutBlock(
        buffer.asInt32List(offsetBytes, WireConst.readoutMaxWords),
        buffer.asFloat32List(offsetBytes, WireConst.readoutMaxWords),
      );

  /// A standalone block (tests / native copy).
  factory ReadoutBlock.allocate() {
    final b = Int32List(WireConst.readoutMaxWords).buffer;
    return ReadoutBlock.over(b);
  }

  final List<int> i32;
  final List<double> f32;

  int get layoutVersion => i32[0];
  int get wordCount => i32[1];
  bool get isValid => i32[0] == 1 && i32[1] >= WireConst.readoutHeaderWords;
  int get transport => i32[2];
  bool get playing => i32[3] != 0;
  int get step => i32[4];
  int get tick => i32[5];
  int get loopCount => i32[6];
  bool get pending => i32[7] != 0;
  int get framesRendered =>
      i32[8].toUnsigned(32) + i32[9] * 4294967296;
  int get droppedCommands => i32[10];
  int get droppedEvents => i32[11];
  int get captureState => i32[12];
  int get captureFrames => i32[13];
  int get bpmScanState => i32[14];
  int get watchCount => i32[15];
  int get recordsApplied => i32[16].toUnsigned(32);
  int get recordsRejected => i32[17];
  int get blobsLoaded => i32[18];
  int get blobsRejected => i32[19];
  double get bpm => f32[20];
  double get masterLevel => f32[21];
  double get inputLevel => f32[22];
  double get bpmScanResult => f32[23];
  double get bpmScanConfidence => f32[24];
  bool get tubeOn => f32[25] >= 0.5;
  double get liveMfxOn => f32[26];
  double get liveMfxX => f32[27];
  double get liveMfxY => f32[28];
  /// Slots 0..2, params 0..3 only (W3 words 29..40). Slots 3..7 and
  /// [FxParam.input]: watch pseudo-pairs (`PeConst.fxWatchBase + slot`).
  double liveFx(int slot, int param) => f32[29 + slot * 4 + param];
  double partLevel(int part) => f32[41 + part];
  double accentStrength(int which) => f32[57 + which];
  int get hostQuanta => i32[59].toUnsigned(32);
  double get hostMaxProcessMs => f32[60];
  double get hostAvgProcessMs => f32[61];
  int get hostRingUsed => i32[62].toUnsigned(32);
  int get hostFlags => i32[63].toUnsigned(32);
  bool get sabMode => hostFlags & 1 == 1;

  /// Value of watch pair [index] (order of the last watch list).
  double watch(int index) => f32[WireConst.readoutHeaderWords + index];
}

/// Decodes [count] raw `pe_out_event` records (24 bytes each) from [bytes].
List<OutEvent> decodeOutEvents(ByteData bytes, int count, [int offset = 0]) {
  final out = <OutEvent>[];
  for (var k = 0; k < count; k++) {
    final o = offset + k * WireConst.outEventBytes;
    final lo = bytes.getUint32(o, Endian.little);
    final hi = bytes.getInt32(o + 4, Endian.little);
    out.add(
      OutEvent(
        frame: lo + hi * 4294967296,
        tick: bytes.getInt32(o + 8, Endian.little),
        typeValue: bytes.getUint8(o + 12),
        part: bytes.getUint8(o + 13),
        note: bytes.getUint8(o + 14),
        velocity: bytes.getUint8(o + 15),
        step: bytes.getInt16(o + 16, Endian.little),
        reserved: bytes.getInt16(o + 18, Endian.little),
      ),
    );
  }
  return out;
}
