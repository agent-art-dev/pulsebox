#!/usr/bin/env bash
# Standalone build + run of the DSP tests (no CMake needed).
#   ./run_tests.sh            g++ -O2 tests (+ WAV renders into ./out)
#   ./run_tests.sh asan       ASan + UBSan build
#   ./run_tests.sh bench      native CPU benchmark
#   ./run_tests.sh wasm       wasm32-wasi build (zig) + benchmark under Node's WASI
#   (each mode builds and runs test_dsp (v2/v2.1) and test_dsp_v3 (v3 additions))
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../../src"
BUILD="$HERE/build"
mkdir -p "$BUILD" "$HERE/out"
FLAGS=(-std=c++17 -Wall -Wextra -Werror -I "$SRC" -I "$SRC/include" "-DPE_DSP_OUT_DIR=\"$HERE/out\"")
case "${1:-test}" in
  test)  g++ -O2 -g "${FLAGS[@]}" "$HERE/test_dsp.cpp" -o "$BUILD/test_dsp" && "$BUILD/test_dsp"
         g++ -O2 -g "${FLAGS[@]}" "$HERE/test_dsp_v3.cpp" -o "$BUILD/test_dsp_v3" && "$BUILD/test_dsp_v3" ;;
  asan)  ASAN=(-O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer)
         g++ "${ASAN[@]}" "${FLAGS[@]}" "$HERE/test_dsp.cpp" -o "$BUILD/test_dsp_asan" && "$BUILD/test_dsp_asan"
         g++ "${ASAN[@]}" "${FLAGS[@]}" "$HERE/test_dsp_v3.cpp" -o "$BUILD/test_dsp_v3_asan" && "$BUILD/test_dsp_v3_asan" ;;
  bench) g++ -O2 "${FLAGS[@]}" "$HERE/test_dsp.cpp" -o "$BUILD/test_dsp" && "$BUILD/test_dsp" --bench-only
         g++ -O2 "${FLAGS[@]}" "$HERE/test_dsp_v3.cpp" -o "$BUILD/test_dsp_v3" && "$BUILD/test_dsp_v3" --bench-only ;;
  wasm)
    for t in test_dsp test_dsp_v3; do
      python3 -m ziglang c++ -target wasm32-wasi -O3 -msimd128 -fno-exceptions -fno-rtti "${FLAGS[@]}" \
        "$HERE/$t.cpp" -o "$BUILD/$t.wasm"
      node --no-warnings "$HERE/run_wasi.mjs" "$BUILD/$t.wasm" --bench-only
    done ;;
  *) echo "usage: $0 [test|asan|bench|wasm]"; exit 2 ;;
esac
