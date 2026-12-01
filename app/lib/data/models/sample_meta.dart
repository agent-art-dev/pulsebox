import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import 'json_utils.dart';

/// Metadata of a user sample slot (0..127). The audio itself lives in the
/// sample store under [audioKey] (several slots may share one recording,
/// e.g. slices).
@immutable
final class SampleMeta {
  const SampleMeta({
    required this.slot,
    required this.name,
    required this.audioKey,
    required this.frames,
    required this.channels,
    required this.sampleRate,
    required this.points,
  });

  final int slot;
  final String name;
  final String audioKey;

  /// Frames of the stored audio (not of the region).
  final int frames;
  final int channels;
  final int sampleRate;

  /// Start/end/loop/root (frames).
  final SamplePoints points;

  Duration get regionDuration => Duration(
    microseconds: sampleRate <= 0
        ? 0
        : (points.end - points.start) * 1000000 ~/ sampleRate,
  );

  SampleMeta copyWith({String? name, SamplePoints? points, int? slot}) =>
      SampleMeta(
        slot: slot ?? this.slot,
        name: name ?? this.name,
        audioKey: audioKey,
        frames: frames,
        channels: channels,
        sampleRate: sampleRate,
        points: (points ?? this.points).clampTo(frames),
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'slot': slot,
    'name': name,
    'audioKey': audioKey,
    'frames': frames,
    'channels': channels,
    'sampleRate': sampleRate,
    'start': points.start,
    'end': points.end,
    'loopStart': points.loopStart,
    'rootNote': points.rootNote,
  };

  /// Returns null when the entry is unusable.
  static SampleMeta? tryFromJson(Map<String, Object?> json) {
    final slot = readNullableInt(json, 'slot');
    final key = json['audioKey'];
    final frames = readInt(json, 'frames', 0);
    if (slot == null ||
        slot < 0 ||
        slot >= PeConst.maxSamples ||
        key is! String ||
        frames <= 0) {
      return null;
    }
    return SampleMeta(
      slot: slot,
      name: readString(json, 'name', 'SAMPLE'),
      audioKey: key,
      frames: frames,
      channels: readInt(json, 'channels', 1, min: 1, max: 2),
      sampleRate: readInt(json, 'sampleRate', 48000, min: 1000, max: 384000),
      points: SamplePoints(
        start: readInt(json, 'start', 0),
        end: readInt(json, 'end', frames),
        loopStart: readInt(json, 'loopStart', -1),
        rootNote: readInt(json, 'rootNote', 60),
      ).clampTo(frames),
    );
  }
}
