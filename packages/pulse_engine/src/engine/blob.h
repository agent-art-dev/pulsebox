// blob.h — pattern blob v1 parser (docs/PERFORMANCE.md "Wire formats", W2).
#pragma once

#include <cstdint>

#include "pattern.h"

namespace pulse {

/// Resets `pt` to factory defaults and applies the blob. All-or-nothing:
/// returns PE_OK, or PE_ERR_INVALID_ARG (then `pt` holds garbage and must not
/// be published). Control thread; never touches audio-thread state.
int32_t parsePatternBlob(const uint8_t* data, int len, Pattern& pt) noexcept;

}  // namespace pulse
