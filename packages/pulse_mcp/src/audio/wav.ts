// WAV writer/reader (PCM 16/24 or 32-bit float, interleaved) + AIFF reader and
// an ffmpeg fallback for other formats (flac/mp3/ogg/m4a) when ffmpeg is on PATH.

import fs from 'node:fs';
import { spawnSync } from 'node:child_process';

export type WavFormat = 'pcm16' | 'pcm24' | 'float32';

export function encodeWav(interleaved: Float32Array, channels: number, sampleRate: number, format: WavFormat = 'pcm16'): Buffer {
  const bps = format === 'pcm16' ? 2 : format === 'pcm24' ? 3 : 4;
  const n = interleaved.length;
  const buf = Buffer.alloc(44 + n * bps);
  buf.write('RIFF', 0); buf.writeUInt32LE(36 + n * bps, 4); buf.write('WAVEfmt ', 8);
  buf.writeUInt32LE(16, 16); buf.writeUInt16LE(format === 'float32' ? 3 : 1, 20); buf.writeUInt16LE(channels, 22);
  buf.writeUInt32LE(sampleRate, 24); buf.writeUInt32LE(sampleRate * channels * bps, 28);
  buf.writeUInt16LE(channels * bps, 32); buf.writeUInt16LE(bps * 8, 34);
  buf.write('data', 36); buf.writeUInt32LE(n * bps, 40);
  if (format === 'pcm16') {
    for (let i = 0; i < n; i++) buf.writeInt16LE(Math.round(Math.max(-1, Math.min(1, interleaved[i])) * 32767), 44 + i * 2);
  } else if (format === 'pcm24') {
    for (let i = 0; i < n; i++) buf.writeIntLE(Math.round(Math.max(-1, Math.min(1, interleaved[i])) * 8388607), 44 + i * 3, 3);
  } else {
    for (let i = 0; i < n; i++) buf.writeFloatLE(interleaved[i], 44 + i * 4);
  }
  return buf;
}

export interface DecodedAudio { channels: number; sampleRate: number; data: Float32Array }

export function decodeWav(b: Buffer): DecodedAudio {
  if (b.toString('ascii', 0, 4) !== 'RIFF' || b.toString('ascii', 8, 12) !== 'WAVE') throw new Error('not a WAV file');
  let off = 12, channels = 0, sampleRate = 0, fmt = 0, bits = 0;
  let data: Float32Array | null = null;
  while (off + 8 <= b.length) {
    const id = b.toString('ascii', off, off + 4);
    let size = b.readUInt32LE(off + 4);
    if (id === 'fmt ') {
      fmt = b.readUInt16LE(off + 8); channels = b.readUInt16LE(off + 10); sampleRate = b.readUInt32LE(off + 12); bits = b.readUInt16LE(off + 22);
      if (fmt === 0xfffe && size >= 40) fmt = b.readUInt16LE(off + 32); // WAVE_FORMAT_EXTENSIBLE sub-format
    } else if (id === 'data') {
      if (off + 8 + size > b.length) size = b.length - off - 8; // truncated / streaming header
      const bps = bits / 8;
      const n = Math.floor(size / bps);
      data = new Float32Array(n);
      const o = off + 8;
      if (fmt === 3 && bits === 32) for (let i = 0; i < n; i++) data[i] = b.readFloatLE(o + i * 4);
      else if (fmt === 3 && bits === 64) for (let i = 0; i < n; i++) data[i] = b.readDoubleLE(o + i * 8);
      else if (fmt === 1 && bits === 16) for (let i = 0; i < n; i++) data[i] = b.readInt16LE(o + i * 2) / 32768;
      else if (fmt === 1 && bits === 24) for (let i = 0; i < n; i++) data[i] = b.readIntLE(o + i * 3, 3) / 8388608;
      else if (fmt === 1 && bits === 32) for (let i = 0; i < n; i++) data[i] = b.readInt32LE(o + i * 4) / 2147483648;
      else if (fmt === 1 && bits === 8) for (let i = 0; i < n; i++) data[i] = (b.readUInt8(o + i) - 128) / 128;
      else throw new Error(`unsupported WAV encoding (format ${fmt}, ${bits} bit)`);
    }
    off += 8 + size + (size & 1);
  }
  if (!data) throw new Error('WAV has no data chunk');
  if (!channels || !sampleRate) throw new Error('WAV has no fmt chunk');
  return { channels, sampleRate, data };
}

/** IEEE 754 80-bit extended (AIFF sample rate). */
function readExtended(b: Buffer, o: number): number {
  const exp = b.readUInt16BE(o) & 0x7fff;
  const hi = b.readUInt32BE(o + 2), lo = b.readUInt32BE(o + 6);
  if (!exp && !hi && !lo) return 0;
  return (hi * 2 ** -31 + lo * 2 ** -63) * 2 ** (exp - 16383);
}

export function decodeAiff(b: Buffer): DecodedAudio {
  const form = b.toString('ascii', 8, 12);
  if (b.toString('ascii', 0, 4) !== 'FORM' || (form !== 'AIFF' && form !== 'AIFC')) throw new Error('not an AIFF file');
  let off = 12, channels = 0, frames = 0, bits = 0, sampleRate = 0, comp = 'NONE';
  let data: Float32Array | null = null;
  while (off + 8 <= b.length) {
    const id = b.toString('ascii', off, off + 4);
    const size = b.readUInt32BE(off + 4);
    const o = off + 8;
    if (id === 'COMM') {
      channels = b.readUInt16BE(o); frames = b.readUInt32BE(o + 2); bits = b.readUInt16BE(o + 6); sampleRate = readExtended(b, o + 8);
      if (form === 'AIFC' && size >= 22) comp = b.toString('ascii', o + 18, o + 22);
    } else if (id === 'SSND') {
      const start = o + 8 + b.readUInt32BE(o);
      const n = frames * channels;
      data = new Float32Array(n);
      const c = comp.toLowerCase();
      if (c === 'fl32') for (let i = 0; i < n; i++) data[i] = b.readFloatBE(start + i * 4);
      else if (c === 'fl64') for (let i = 0; i < n; i++) data[i] = b.readDoubleBE(start + i * 8);
      else if (c === 'none' || c === 'twos' || c === 'sowt') {
        const le = c === 'sowt';
        const by = Math.ceil(bits / 8);
        const scale = 2 ** (by * 8 - 1);
        for (let i = 0; i < n; i++) data[i] = (le ? b.readIntLE(start + i * by, by) : b.readIntBE(start + i * by, by)) / scale;
      } else throw new Error(`unsupported AIFF-C compression "${comp}"`);
    }
    off += 8 + size + (size & 1);
  }
  if (!data || !channels || !sampleRate) throw new Error('AIFF has no COMM/SSND chunk');
  return { channels, sampleRate: Math.round(sampleRate), data };
}

export class AudioDecodeError extends Error {}

/** Decodes wav/aiff natively; other formats (flac, mp3, ogg, m4a…) via ffmpeg if installed. */
export function decodeAudioFile(abs: string): DecodedAudio {
  const b = fs.readFileSync(abs);
  const head = b.toString('ascii', 0, 4);
  try {
    if (head === 'RIFF') return decodeWav(b);
    if (head === 'FORM') return decodeAiff(b);
  } catch (e) {
    throw new AudioDecodeError(`${abs}: ${(e as Error).message}`);
  }
  const r = spawnSync(process.env.PULSEBOX_FFMPEG || 'ffmpeg', ['-v', 'error', '-i', abs, '-f', 'wav', '-acodec', 'pcm_f32le', '-'], { maxBuffer: 1 << 30 });
  if (r.error || r.status !== 0) {
    const why = r.error ? (r.error as NodeJS.ErrnoException).code === 'ENOENT' ? 'ffmpeg is not installed' : r.error.message : String(r.stderr).trim().slice(0, 300);
    throw new AudioDecodeError(`cannot decode ${abs.split(/[\\/]/).pop()}: only WAV and AIFF are decoded natively; other formats need ffmpeg (${why})`);
  }
  return decodeWav(r.stdout);
}
