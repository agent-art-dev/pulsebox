// wav_writer.h — minimal 16-bit PCM WAV writer (little-endian, interleaved).
#pragma once

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <vector>

inline bool writeWav16(const char* path, const std::vector<float>& interleaved, int channels, int sampleRate) {
  std::FILE* f = std::fopen(path, "wb");
  if (!f) return false;
  auto u32 = [f](uint32_t v) {
    const unsigned char b[4] = {static_cast<unsigned char>(v), static_cast<unsigned char>(v >> 8),
                                static_cast<unsigned char>(v >> 16), static_cast<unsigned char>(v >> 24)};
    std::fwrite(b, 1, 4, f);
  };
  auto u16 = [f](uint16_t v) {
    const unsigned char b[2] = {static_cast<unsigned char>(v), static_cast<unsigned char>(v >> 8)};
    std::fwrite(b, 1, 2, f);
  };
  const uint32_t dataBytes = static_cast<uint32_t>(interleaved.size() * 2);
  std::fwrite("RIFF", 1, 4, f);
  u32(36 + dataBytes);
  std::fwrite("WAVEfmt ", 1, 8, f);
  u32(16);                                                          // fmt chunk size
  u16(1);                                                           // PCM
  u16(static_cast<uint16_t>(channels));
  u32(static_cast<uint32_t>(sampleRate));
  u32(static_cast<uint32_t>(sampleRate * channels * 2));            // byte rate
  u16(static_cast<uint16_t>(channels * 2));                         // block align
  u16(16);                                                          // bits per sample
  std::fwrite("data", 1, 4, f);
  u32(dataBytes);
  for (float s : interleaved) {
    const float c = s > 1.0f ? 1.0f : (s < -1.0f ? -1.0f : s);
    const long q = std::lround(c * 32767.0f);
    u16(static_cast<uint16_t>(static_cast<int16_t>(q)));
  }
  return std::fclose(f) == 0;
}
