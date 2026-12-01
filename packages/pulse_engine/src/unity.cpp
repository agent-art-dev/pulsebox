// unity.cpp — the single translation unit compiled by the Dart build hook
// (hook/build.dart), by native_test/CMakeLists.txt and by
// web_build/build_wasm.sh.
//
//   c++ -std=c++17 -I src/include -I src/third_party/miniaudio -c src/unity.cpp
//   Apple: -framework CoreAudio -framework AudioToolbox -framework CoreFoundation
//          (+ AVFoundation on iOS; see note below)
//   Linux: -lpthread -lm -ldl
//
// NOTE (iOS): miniaudio's CoreAudio backend uses AVAudioSession (Objective-C)
// when targeting iOS, so on iOS this file must be compiled as Objective-C++
// (e.g. `-x objective-c++`). macOS, Android, Linux and Windows build as C++.
//
// Web (WebAssembly/AudioWorklet): compile with -DPE_NO_DEVICE; miniaudio is
// then not compiled at all (see web_build/build_wasm.sh and docs/WEB.md).

// ---- miniaudio implementation (device I/O only) ----------------------------
#if !defined(PE_NO_DEVICE)
#include "miniaudio_config.h"
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"  // compiles warning-clean as C++ with -Wall -Wextra
#endif

// ---- DSP library (oscillators, filters, insert / master FX) ----------------
#include "engine/dsp/dsp_all.cpp"

// ---- engine core -----------------------------------------------------------
#include "engine/arp.cpp"
#include "engine/blob.cpp"
#include "engine/engine.cpp"
#include "engine/part.cpp"
#include "engine/pattern.cpp"
#include "engine/perform.cpp"
#include "engine/sequencer.cpp"
#include "engine/tables.cpp"
#include "pulse_engine.cpp"
