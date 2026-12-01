#!/usr/bin/env bash
# build_wasm.sh — builds the Pulsebox engine as a WebAssembly *reactor* module
# for the AudioWorklet (docs/WEB.md).
#
#   packages/pulse_engine/web_build/build_wasm.sh            # -> app/web/pulse/pulse_engine.wasm
#   ZIG="zig" OUT=/tmp/x.wasm packages/pulse_engine/web_build/build_wasm.sh
#
# Toolchain: zig (bundles clang, libc++ and wasi-libc); default is the pip
# package `ziglang` (`python3 -m ziglang`). No emscripten needed.
#
# Notes
#  * -DPE_NO_DEVICE drops miniaudio; pe_start_audio/pe_stop_audio return errors,
#    the worklet drives pe_render() itself.
#  * -fno-exceptions: zig's wasm32-wasi libc++ has no exception support. The C
#    ABI uses PE_TRY/PE_CATCH_ALL (src/pulse_engine.cpp), which degrade to plain
#    blocks; an allocation failure traps instead of returning NULL.
#  * Reactor model: no main(); the host calls the exported _initialize() once
#    (runs C++ static constructors), then any pe_* function.
#  * Only pe_* plus malloc/free (for the worklet's render buffer) and the
#    linear memory are exported. Remaining WASI imports (fd_write, fd_seek,
#    fd_close – reachable only from abort()/stdio paths) are stubbed in
#    pulse_worklet.js / test_wasm.mjs.
#  * -msimd128 lets clang auto-vectorise (WebAssembly SIMD: Chrome 91+,
#    Firefox 89+, Safari 16.4+).
#  * Wasm has no FTZ/DAZ mode; the engine's software denormal guards
#    (flushDenormal, envelope idle thresholds) cover this — test_wasm.mjs checks
#    the CPU cost of long decaying tails.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../src"
REPO="$(cd "$HERE/../../.." && pwd)"
OUT="${OUT:-$REPO/app/web/pulse/pulse_engine.wasm}"
ZIG="${ZIG:-python3 -m ziglang}"

# Every PE_API function of the C ABI (parsed from the header) + malloc/free.
mapfile -t EXPORTS < <(grep -oE 'PE_API[^(]*\(' "$SRC/include/pulse_engine.h" | grep -oE 'pe_[a-z0-9_]+\($' | tr -d '(' | sort -u)
EXPORTS+=(malloc free)
LDFLAGS=()
for sym in "${EXPORTS[@]}"; do LDFLAGS+=("-Wl,--export=$sym"); done

mkdir -p "$(dirname "$OUT")"
# shellcheck disable=SC2086  # $ZIG may be a multi-word command
$ZIG c++ \
  -target wasm32-wasi -mexec-model=reactor \
  -std=c++17 -O3 -DNDEBUG -DPE_NO_DEVICE \
  -fno-exceptions -fno-rtti -fvisibility=hidden -msimd128 \
  -Wall -Wextra -Werror \
  -I"$SRC/include" -I"$SRC" \
  "$SRC/unity.cpp" \
  "${LDFLAGS[@]}" -Wl,--strip-all \
  -o "$OUT"

echo "built $OUT ($(wc -c < "$OUT") bytes)"
