import 'dart:typed_data';

import 'package:pulse_engine/pulse_engine.dart';

/// Thrown for unreadable / unsupported WAV data.
final class WavFormatException implements Exception {
  WavFormatException(this.message);
  final String message;

  @override
  String toString() => 'WavFormatException: $message';
}

/// Sample formats for [WavCodec.encode].
enum WavEncoding {
  /// 16-bit signed PCM (dithering-free rounding).
  pcm16(16, 1),

  /// 24-bit signed PCM.
  pcm24(24, 1),

  /// 32-bit IEEE float.
  float32(32, 3);

  const WavEncoding(this.bits, this.formatTag);
  final int bits;
  final int formatTag;
}

/// RIFF/WAVE reader and writer (pure Dart).
///
/// Decodes PCM 8/16/24/32-bit integer, 32/64-bit IEEE float and
/// WAVE_FORMAT_EXTENSIBLE (with PCM or float sub-format), any channel count
/// (more than 2 channels keep the first two). Unknown chunks are skipped;
/// odd-sized chunks are padded as the spec requires. Samples are returned as
/// interleaved floats in -1..1.
abstract final class WavCodec {
  static const int _formatPcm = 1;
  static const int _formatFloat = 3;
  static const int _formatExtensible = 0xFFFE;

  /// Decodes [bytes] into a [SampleBuffer] (1 or 2 channels).
  static SampleBuffer decode(Uint8List bytes) {
    if (bytes.length < 12) throw WavFormatException('file too short');
    final data = ByteData.sublistView(bytes);
    if (_fourCC(bytes, 0) != 'RIFF' || _fourCC(bytes, 8) != 'WAVE') {
      throw WavFormatException('not a RIFF/WAVE file');
    }
    int? format;
    int? channels;
    int? sampleRate;
    int? bits;
    int? dataOffset;
    int? dataLength;
    var pos = 12;
    while (pos + 8 <= bytes.length) {
      final id = _fourCC(bytes, pos);
      var size = data.getUint32(pos + 4, Endian.little);
      final body = pos + 8;
      if (body + size > bytes.length) {
        // Truncated file (common for interrupted recordings): use what's there.
        size = bytes.length - body;
      }
      if (id == 'fmt ') {
        if (size < 16) throw WavFormatException('fmt chunk too short');
        format = data.getUint16(body, Endian.little);
        channels = data.getUint16(body + 2, Endian.little);
        sampleRate = data.getUint32(body + 4, Endian.little);
        bits = data.getUint16(body + 14, Endian.little);
        if (format == _formatExtensible && size >= 40) {
          // SubFormat GUID starts at offset 24; first two bytes = format tag.
          format = data.getUint16(body + 24, Endian.little);
        }
      } else if (id == 'data') {
        dataOffset = body;
        dataLength = size;
      }
      pos = body + size + (size.isOdd ? 1 : 0);
    }
    if (format == null || channels == null || sampleRate == null || bits == null) {
      throw WavFormatException('missing fmt chunk');
    }
    if (dataOffset == null || dataLength == null) {
      throw WavFormatException('missing data chunk');
    }
    if (channels < 1) throw WavFormatException('no channels');
    if (sampleRate <= 0) throw WavFormatException('invalid sample rate');
    final isFloat = format == _formatFloat;
    if (format != _formatPcm && !isFloat) {
      throw WavFormatException('unsupported format tag $format');
    }
    if (isFloat && bits != 32 && bits != 64) {
      throw WavFormatException('unsupported float width $bits');
    }
    if (!isFloat && bits != 8 && bits != 16 && bits != 24 && bits != 32) {
      throw WavFormatException('unsupported PCM width $bits');
    }
    final bytesPerSample = bits ~/ 8;
    final frameBytes = bytesPerSample * channels;
    final frames = dataLength ~/ frameBytes;
    final outChannels = channels >= 2 ? 2 : 1;
    final out = Float32List(frames * outChannels);
    for (var f = 0; f < frames; f++) {
      final frameStart = dataOffset + f * frameBytes;
      for (var c = 0; c < outChannels; c++) {
        final o = frameStart + c * bytesPerSample;
        out[f * outChannels + c] = _readSample(data, o, bits, isFloat);
      }
    }
    return SampleBuffer(
      data: out,
      channels: outChannels,
      sampleRate: sampleRate,
    );
  }

  static double _readSample(ByteData d, int o, int bits, bool isFloat) {
    if (isFloat) {
      final v = bits == 32
          ? d.getFloat32(o, Endian.little)
          : d.getFloat64(o, Endian.little);
      return v.isFinite ? v : 0.0;
    }
    switch (bits) {
      case 8:
        return (d.getUint8(o) - 128) / 128.0;
      case 16:
        return d.getInt16(o, Endian.little) / 32768.0;
      case 24:
        final b0 = d.getUint8(o);
        final b1 = d.getUint8(o + 1);
        final b2 = d.getUint8(o + 2);
        var v = b0 | (b1 << 8) | (b2 << 16);
        if (v & 0x800000 != 0) v -= 0x1000000;
        return v / 8388608.0;
      default:
        return d.getInt32(o, Endian.little) / 2147483648.0;
    }
  }

  /// Encodes [buffer] as a WAV file.
  static Uint8List encode(
    SampleBuffer buffer, {
    WavEncoding encoding = WavEncoding.pcm16,
  }) => encodeInterleaved(
    buffer.data,
    channels: buffer.channels,
    sampleRate: buffer.sampleRate,
    encoding: encoding,
  );

  /// Encodes interleaved float [samples] with [channels] channels.
  static Uint8List encodeInterleaved(
    Float32List samples, {
    required int channels,
    required int sampleRate,
    WavEncoding encoding = WavEncoding.pcm16,
  }) {
    if (channels < 1) throw ArgumentError.value(channels, 'channels');
    final frames = samples.length ~/ channels;
    final bytesPerSample = encoding.bits ~/ 8;
    final dataBytes = frames * channels * bytesPerSample;
    final padded = dataBytes + (dataBytes.isOdd ? 1 : 0);
    final out = Uint8List(44 + padded);
    final d = ByteData.sublistView(out);
    void tag(int o, String s) {
      for (var i = 0; i < 4; i++) {
        out[o + i] = s.codeUnitAt(i);
      }
    }

    tag(0, 'RIFF');
    d.setUint32(4, 36 + padded, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    d.setUint32(16, 16, Endian.little);
    d.setUint16(20, encoding.formatTag, Endian.little);
    d.setUint16(22, channels, Endian.little);
    d.setUint32(24, sampleRate, Endian.little);
    d.setUint32(28, sampleRate * channels * bytesPerSample, Endian.little);
    d.setUint16(32, channels * bytesPerSample, Endian.little);
    d.setUint16(34, encoding.bits, Endian.little);
    tag(36, 'data');
    d.setUint32(40, dataBytes, Endian.little);
    var o = 44;
    final n = frames * channels;
    for (var i = 0; i < n; i++) {
      final raw = samples[i];
      final v = raw.isFinite ? raw : 0.0;
      switch (encoding) {
        case WavEncoding.pcm16:
          final s = (v.clamp(-1.0, 1.0) * 32767).round();
          d.setInt16(o, s, Endian.little);
        case WavEncoding.pcm24:
          var s = (v.clamp(-1.0, 1.0) * 8388607).round();
          if (s < 0) s += 0x1000000;
          out[o] = s & 0xFF;
          out[o + 1] = (s >> 8) & 0xFF;
          out[o + 2] = (s >> 16) & 0xFF;
        case WavEncoding.float32:
          d.setFloat32(o, v, Endian.little);
      }
      o += bytesPerSample;
    }
    return out;
  }

  static String _fourCC(Uint8List b, int o) =>
      String.fromCharCodes(b.sublist(o, o + 4));
}
