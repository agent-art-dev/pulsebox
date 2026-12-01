// test_hooks.h — internal (non-ABI) access for native tests. Not exported
// for Dart; only usable when linking the engine sources statically.
#pragma once

#include "pulse_engine.h"

namespace pulse {
class Engine;
namespace internal {
/// Returns the engine core behind a handle (nullptr for nullptr).
Engine* coreOf(pe_engine* e) noexcept;
}  // namespace internal
}  // namespace pulse
