# Getting started

This guide walks through setting up a development environment for Pulsebox on macOS, Windows and
Linux, building the web and native apps, the MCP server, and running all test suites.

* [1. Install the tools](#1-install-the-tools)
* [2. Get the code and generate platform folders](#2-get-the-code-and-generate-platform-folders)
* [3. Run the web app](#3-run-the-web-app)
* [4. Run a native app](#4-run-a-native-app)
* [5. MCP server](#5-mcp-server)
* [6. Rebuilding the WebAssembly engine (optional)](#6-rebuilding-the-webassembly-engine-optional)
* [7. Running the tests](#7-running-the-tests)
* [8. Troubleshooting](#8-troubleshooting)

## 1. Install the tools

| Tool | Version | Needed for |
|---|---|---|
| Flutter SDK (includes Dart) | 3.50+ (Dart 3.14+) | the app, `flutter test`, `dart test` |
| Python | 3.9+ | `tools/serve_web.py` (dev server with COOP/COEP headers); optional: `ziglang` for wasm builds |
| Node.js | 22+ | MCP server, web engine tests |
| C/C++ toolchain | C++17 | native app builds, native engine tests (not needed for the web app) |
| CMake | 3.20+ | native engine tests (optional) |
| Chrome / Chromium | current | running and testing the web app |

### macOS

```bash
# Xcode command line tools (C/C++ compiler; full Xcode for iOS/macOS app builds)
xcode-select --install
# Homebrew packages
brew install --cask flutter
brew install node@22 python cmake
flutter doctor
```

For iOS builds install Xcode from the App Store and CocoaPods if `flutter doctor` asks for it.
For Android builds install Android Studio, then the Android SDK and **NDK (Side by side)** via
*SDK Manager → SDK Tools*.

### Windows

1. Install Flutter: <https://docs.flutter.dev/get-started/install/windows> (add `flutter\bin` to `PATH`).
2. Install **Visual Studio 2022** with the workload *Desktop development with C++* (needed for
   Windows app builds and the engine's build hook).
3. Install Node.js 22 LTS (<https://nodejs.org>) and Python 3 (<https://www.python.org>, tick
   "Add python.exe to PATH"). Optional: CMake (<https://cmake.org>) for the native tests.
4. Run `flutter doctor`.

Use PowerShell or Git Bash; the commands below are written for a POSIX shell but work the same in
PowerShell (replace `/` with `\` in paths where needed). The `*.sh` helper scripts need Git Bash or WSL.

### Linux

```bash
# Debian/Ubuntu example
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
                 python3 python3-pip curl git unzip xz-utils
# Flutter: https://docs.flutter.dev/get-started/install/linux (snap or tarball)
# Node 22: https://nodejs.org or your distribution's nodesource packages
flutter doctor
```

For audio output in a Linux desktop build the engine uses ALSA/PulseAudio/PipeWire through
miniaudio (no extra packages are usually needed).

## 2. Get the code and generate platform folders

```bash
git clone <your fork or this repository> pulsebox
cd pulsebox/app
flutter create --platforms=web,macos,windows,linux,android,ios --project-name pulsebox --org dev.pulsebox .
flutter pub get
```

Only `app/web/` (with `index.html`, `manifest.json` and the engine bridge in `web/pulse/`) is checked
in. `flutter create` adds the missing platform folders and web icons but does **not** overwrite
existing files such as `lib/`, `test/`, `pubspec.yaml`, `web/index.html` or `web/pulse/`.
You can limit `--platforms` to the targets you need.

Platform notes:

* **macOS** – audio output needs no sandbox entitlement (only microphone input for sampling does:
  add `com.apple.security.device.audio-input` to the entitlements if you want to record).
* **Android** – set `minSdk = 26` (or higher) in `app/android/app/build.gradle.kts` so the engine
  can use AAudio.
* **iOS** – to keep playing in the background, add `UIBackgroundModes` → `audio` to
  `ios/Runner/Info.plist`.
* **Windows** – WASAPI via miniaudio; nothing to configure.

## 3. Run the web app

```bash
cd app
flutter build web --release --wasm --no-web-resources-cdn
cd ..
python3 tools/serve_web.py 8091 --dir app/build/web
```

Open <http://localhost:8091> and click **Tap to start audio** (browsers only start audio after a
user gesture).

Why the custom server: the app uses a `SharedArrayBuffer` ring between the UI and the audio worklet
and multi-threaded rendering, which require **cross-origin isolation**. `serve_web.py` sends
`Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Embedder-Policy: require-corp` and
`Cache-Control: no-store`. `--no-web-resources-cdn` makes Flutter serve its own runtime files instead
of loading them from a CDN (which COEP would block). Without isolation the app still works, using a
slower `postMessage` transport.

For quick iteration you can also use `flutter run -d chrome` (no cross-origin isolation, slower
transport). AudioWorklet needs a secure context: `http://localhost` is fine, anything else must be
served over HTTPS.

## 4. Run a native app

```bash
cd app
flutter run -d macos        # or: windows, linux, <android-device-id>, <ios-device-id>
```

The Dart build hook in `packages/pulse_engine/hook/build.dart` compiles the C++ engine with the
platform's toolchain on the first build. If the engine cannot start (no audio device, missing
library), the app falls back to a silent engine and shows a "No audio output" banner.

## 5. MCP server

```bash
cd packages/pulse_mcp
npm ci
npm run build
npm test                    # optional
```

Register it with Claude Code (absolute path):

```bash
claude mcp add pulsebox -- node /ABSOLUTE/PATH/TO/pulsebox/packages/pulse_mcp/dist/index.js
# with a custom workspace directory:
claude mcp add pulsebox -e PULSEBOX_STUDIO=/ABSOLUTE/PATH/TO/workspace -- node /ABSOLUTE/PATH/TO/pulsebox/packages/pulse_mcp/dist/index.js
```

or open the repository in Claude Code and accept the project server from `.mcp.json`.

To let the agent play in the running app, enable **Settings → Agent Link** in Pulsebox. The app
connects to `ws://127.0.0.1:47800/pcp`. More details (HTTP transport, tokens, all tools):
[packages/pulse_mcp/README.md](../packages/pulse_mcp/README.md) and [MCP.md](MCP.md).

## 6. Rebuilding the WebAssembly engine (optional)

The repository contains a prebuilt `app/web/pulse/pulse_engine.wasm`. Rebuild it only after changing
the C++ engine (`packages/pulse_engine/src/`):

```bash
python3 -m pip install ziglang          # zig toolchain as a pip package (bundles clang + wasi-libc)
packages/pulse_engine/web_build/build_wasm.sh
# -> app/web/pulse/pulse_engine.wasm
cd packages/pulse_mcp && npm run build  # the MCP server copies the new wasm
```

The script uses `python3 -m ziglang c++` by default; set `ZIG=zig` to use a system zig. No
emscripten is needed. On Windows run it from Git Bash or WSL.

## 7. Running the tests

```bash
# Flutter app: models, controllers, widgets
cd app && flutter test

# Engine package: bindings, fake engine, wire format (VM)
cd packages/pulse_engine && dart test
# ... against the real native engine (needs a C++ toolchain)
cd packages/pulse_engine && dart test --run-skipped -t native
# ... web engine in Chrome
cd packages/pulse_engine && dart test -p chrome test/web_pulse_engine_test.dart

# MCP server
cd packages/pulse_mcp && npm ci && npm test

# Native C++ engine tests (CMake)
cd packages/pulse_engine/native_test
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j
ctest --test-dir build -LE bench          # add "-L bench" for the CPU benchmark
# sanitizers: -DPE_SANITIZE=address (ASan+UBSan) or -DPE_SANITIZE=thread (TSan)

# DSP unit tests (plain g++, no CMake)
packages/pulse_engine/native_test/dsp/run_tests.sh        # or: asan | bench | wasm

# WebAssembly engine, worklet and bridge (Node 22+)
# test_wasm / test_worklet compare against native reference renders: build native_test first, then
packages/pulse_engine/native_test/build/render_demo && packages/pulse_engine/native_test/build/render_demo_v3
node packages/pulse_engine/web_build/test_wasm.mjs
node packages/pulse_engine/web_build/test_worklet.mjs
node packages/pulse_engine/web_build/test_wire.mjs
node packages/pulse_engine/web_build/test_touchpad.mjs
node packages/pulse_engine/web_build/test_recorder.mjs
```

Test renders (WAV files) are written to `native_test/out/`, `native_test/dsp/out/` and
`web_build/out/`; these folders are git-ignored.

## 8. Troubleshooting

| Problem | Fix |
|---|---|
| **White / blank screen** after a rebuild | The browser (or service worker) cached an old build. Hard-reload (Ctrl/Cmd + Shift + R). If that does not help: DevTools → Application → *Clear site data*, then reload. `serve_web.py` sends `Cache-Control: no-store`, but an older service worker may still be registered. |
| **No sound** | Click the **Tap to start audio** overlay — browsers block audio until a user gesture. Check the system output device and that the tab is not muted. A "No audio output" banner means the engine could not start (native: no device / library missing; web: `pulse/` files missing). |
| **Slow UI / `crossOriginIsolated` is false** | Serve with `tools/serve_web.py` (sets COOP/COEP) and build with `--no-web-resources-cdn`. Check in the DevTools console: `crossOriginIsolated` must be `true`. Resources from other origins (CDN fonts, CanvasKit) are blocked under COEP. |
| **COEP blocks a resource** | Every resource must be same-origin or send `Cross-Origin-Resource-Policy`. Rebuild with `--no-web-resources-cdn`; do not add external scripts to `web/index.html`. |
| **`flutter create` complains about the project name** | Pass `--project-name pulsebox` (the folder is called `app`). |
| **Native build fails in the build hook** | Install the platform's C/C++ toolchain (Xcode CLT, Visual Studio C++ workload, clang/gcc, Android NDK) and run `flutter doctor`. |
| **MCP server: "reports ABI …; ABI 3 required"** | Rebuild the server after a wasm change: `cd packages/pulse_mcp && npm run build`. |
| **Agent Link does not connect** | Only one MCP server process can own port 47800; others run headless only (`pulsebox_status` shows the mode). Check `PULSEBOX_LINK_TOKEN` matches the token entered in the app. |
