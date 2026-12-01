import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/data/audio/wav_codec.dart';

SampleBuffer _sine(int channels, int frames) {
  final d = Float32List(frames * channels);
  for (var f = 0; f < frames; f++) {
    for (var c = 0; c < channels; c++) {
      d[f * channels + c] = 0.8 * math.sin(2 * math.pi * (f + c * 7) / 50);
    }
  }
  return SampleBuffer(data: d, channels: channels, sampleRate: 44100);
}

void main() {
  for (final enc in WavEncoding.values) {
    for (final ch in [1, 2]) {
      test('round trip ${enc.name} ${ch}ch', () {
        final src = _sine(ch, 1001);
        final bytes = WavCodec.encode(src, encoding: enc);
        final back = WavCodec.decode(bytes);
        expect(back.channels, ch);
        expect(back.sampleRate, 44100);
        expect(back.frames, 1001);
        final tol = switch (enc) {
          WavEncoding.pcm16 => 1 / 16000,
          WavEncoding.pcm24 => 1 / 4000000,
          WavEncoding.float32 => 1e-7,
        };
        for (var i = 0; i < src.data.length; i++) {
          expect((back.data[i] - src.data[i]).abs(), lessThan(tol));
        }
      });
    }
  }

  test('skips unknown chunks, handles 8-bit and extensible, >2 channels', () {
    final b = BytesBuilder();
    void u32(int v) => b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
    void u16(int v) => b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
    // 3 channels, 8-bit, extensible fmt (40 bytes), a LIST chunk with odd size.
    final data = <int>[128, 255, 0, 0, 128, 255];
    b.add('RIFF'.codeUnits);
    u32(4 + 8 + 40 + 8 + 3 + 1 + 8 + data.length);
    b.add('WAVE'.codeUnits);
    b.add('fmt '.codeUnits);
    u32(40);
    u16(0xFFFE);
    u16(3);
    u32(8000);
    u32(8000 * 3);
    u16(3);
    u16(8);
    u16(22);
    u16(8);
    u32(0);
    u16(1); // subformat PCM
    b.add(List<int>.filled(14, 0));
    b.add('LIST'.codeUnits);
    u32(3);
    b.add([1, 2, 3, 0]); // + pad byte
    b.add('data'.codeUnits);
    u32(data.length);
    b.add(data);
    final buf = WavCodec.decode(b.toBytes());
    expect(buf.channels, 2);
    expect(buf.frames, 2);
    expect(buf.data[0], 0);
    expect(buf.data[1], closeTo(127 / 128, 1e-6));
    expect(buf.data[2], -1);
  });

  test('rejects garbage', () {
    expect(() => WavCodec.decode(Uint8List.fromList([1, 2, 3])), throwsA(isA<WavFormatException>()));
    expect(
      () => WavCodec.decode(Uint8List.fromList('RIFF\x00\x00\x00\x00WAVEjunk'.codeUnits)),
      throwsA(isA<WavFormatException>()),
    );
  });
}
