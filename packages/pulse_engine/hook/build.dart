// Build hook: compiles the Pulsebox C++ engine into a dynamic library and
// registers it as a code asset that the @Native bindings in
// lib/src/bindings.dart resolve against.
//
// The engine is a single translation unit (src/unity.cpp) that #includes all
// engine sources and miniaudio, so the build is one compiler invocation per
// target architecture on every platform.

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Must match the library URI of lib/src/bindings.dart
/// (`package:pulse_engine/<assetName>`).
const _assetName = 'src/bindings.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    // Web builds (`flutter run -d chrome`, `flutter build web`) and any other
    // invocation that does not request code assets: nothing to compile. The
    // web engine is a separate wasm build (see docs/WEB.md), and
    // input.config.code must not be touched here (it throws when code assets
    // are not requested).
    if (!input.config.buildCodeAssets) return;

    final os = input.config.code.targetOS;
    final isApple = os == OS.macOS || os == OS.iOS;

    final builder = CBuilder.library(
      name: 'pulse_engine',
      assetName: _assetName,
      // .h files are not compiled, only tracked as dependencies.
      sources: const ['src/unity.cpp', 'src/include/pulse_engine.h'],
      includes: const ['src/include', 'src/third_party/miniaudio'],
      language: Language.cpp,
      std: 'c++17',
      // Android: bundle libc++ statically so we don't have to ship
      // libc++_shared.so as a separate asset. Other OSes use the defaults.
      cppLinkStdLib: os == OS.android ? 'c++_static' : null,
      frameworks: [
        if (isApple) ...[
          'CoreAudio',
          'AudioToolbox',
          'CoreFoundation',
          'Foundation',
        ],
        if (os == OS.iOS) 'AVFoundation',
      ],
      libraries: [
        if (os == OS.linux) ...['pthread', 'm', 'dl'],
      ],
      flags: [
        // miniaudio's iOS backend (AVAudioSession) is Objective-C. The CBuilder
        // passes `-x c++` for Language.cpp; a later `-x` wins, so compile the
        // unity TU as Objective-C++ on iOS only.
        if (os == OS.iOS) ...['-x', 'objective-c++'],
        // MSVC: standard C++ exception semantics (avoids C4530 warnings).
        if (os == OS.windows) '/EHsc',
      ],
      // No miniaudio defines here: src/miniaudio_config.h (included by
      // unity.cpp) is the single place that configures miniaudio, including
      // MA_NO_RUNTIME_LINKING on Apple (frameworks above are linked at build
      // time instead of dlopen()ed; required for notarization). Defining it
      // here too would redefine the macro with a different value (-D => 1).
    );

    await builder.run(input: input, output: output);

    // unity.cpp #includes src/engine/**, src/pulse_engine.cpp,
    // src/miniaudio_config.h and miniaudio, which the CBuilder cannot know
    // about. Report every file under src/ so edits trigger a rebuild.
    final srcDir = Directory.fromUri(input.packageRoot.resolve('src/'));
    if (srcDir.existsSync()) {
      output.dependencies.addAll([
        for (final entity in srcDir.listSync(recursive: true))
          if (entity is File) entity.uri,
      ]);
    }
  });
}
