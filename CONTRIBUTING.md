# Contributing to Pulsebox

Thanks for your interest! Bug reports, ideas and pull requests are welcome.

## Getting set up

Follow [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md). Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
and, for engine work, [docs/DESIGN_DECISIONS.md](docs/DESIGN_DECISIONS.md) first.

## Pull requests

* Keep changes focused; one topic per PR. Describe *what* and *why*.
* Run the tests of every layer you touched (see the README "Testing" section):
  `flutter test` (app), `dart test` (pulse_engine), `npm test` (pulse_mcp), the native CMake tests
  and the `web_build/*.mjs` tests for engine changes.
* Format and lint: `dart format` + `flutter analyze` for Dart, `tsc` must build cleanly for the MCP
  server; C++ builds with `-Wall -Wextra -Werror`.

## Ground rules for the engine

* `packages/pulse_engine/src/include/pulse_engine.h` is the ABI contract between the C++ engine,
  the WebAssembly build and the Dart/TS bindings. Changes must keep all of them in sync; never
  rename or renumber existing enum values or exported `pe_*` functions.
* Sound tables (oscillators, filters, mod types, FX, ROM) are **append only** — indices are stored
  in project files.
* The audio thread must stay realtime-safe: no allocation, locks or I/O in the render path.
* If you change C++ code that affects the web build, rebuild `app/web/pulse/pulse_engine.wasm`
  (`packages/pulse_engine/web_build/build_wasm.sh`) and commit it together with the source change.

## Content and originality

Pulsebox is an independent project. Please do **not** contribute:

* samples, presets, patterns or firmware data taken from commercial products,
* manufacturer names, product/model names or branded feature names in UI, code or docs,
* text copied from third-party manuals.

All built-in sounds are synthesized by Pulsebox's own DSP. See [docs/DESIGN_DECISIONS.md §7](docs/DESIGN_DECISIONS.md#7-originality-rules).

## License

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
