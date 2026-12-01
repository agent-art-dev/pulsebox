// commands.h — compact messages from the control thread to the audio thread
// (24 bytes each, trivially copyable).
#pragma once

#include <cstdint>

namespace pulse {

enum class CommandType : uint8_t {
  SetEditTarget,  // a = target
  Commit,         // a = mode
  PartParam,      // part, a = param, f.v1 = value
  GlobalParam,    // a = param, f.v1 = value
  Step,           // part, a = step, b = on, n[4] notes (-1 unused), f.v1 vel, f.v2 gate
  Motion,         // part, a = param, b = step, f.v1 = value (NaN clears)
  ClearMotion,    // part (-1 = all)
  MfxMotion,      // a = step, b = on (-1/0/1), f.v1 = x, f.v2 = y (NaN = none)
  ClearMfxMotion,
  ClearPattern,
  Play,
  Stop,
  NoteOn,         // part, a = note, f.v1 = velocity
  NoteOff,        // part, a = note (-1 = all of part)
  AllNotesOff,
  StepJump,       // i.i1 = mask lo, i.i2 = mask hi
  SampleCommit,   // extra = slot (user 0..127 or ROM 1024..), ptr = SampleBuffer* (ownership to audio thread)
  SampleFree,     // extra = slot
  SamplePoints,   // extra = slot, i.i1 start, i.i2 end, i.i3 loopStart, n[0] root
  CaptureStart,   // a = source, b = channels, ptr = float buffer, i.i1 = max frames
  CaptureStop,
  // ---- v3
  FxParam,        // a = slot, b = pe_fx_param, f.v1 = value
  FxMotion,       // a = slot, b = on (-1/0/1), extra = step, f.v1 = p1, f.v2 = p2
  ClearFxMotion,  // a = slot (-1 = all)
  Pause,
  Resume,
  StepJump128,    // i.i1 = m0, i.i2 = m1, i.i3 = m2, extra = m3
  RollHold,       // part, a = on
  Ribbon,         // part, a = touching, b = retrigger, f.v1 = position, f.v2 = slider
  PitchBend,      // part, f.v1 = semitones
  TimedEvent,     // part, a = type, b = param, extra = tick, f.v1 = value, f.v2 = value2
  ClearTimedEvents,
  BpmScanStart,   // f.v1 = seconds
  BpmScanCancel,
  // ---- wire v1
  PublishPattern, // a = target, extra = staging pool index (pattern parsed on the control thread)
};

struct Command {
  CommandType type = CommandType::Play;
  int8_t part = 0;
  int8_t a = 0;
  int8_t b = 0;
  int8_t n[4] = {-1, -1, -1, -1};
  union Payload {
    struct F { float v1, v2; } f;
    struct I { int32_t i1, i2, i3; } i;
    void* ptr;
  } u{};
  int32_t extra = 0;  // CaptureStart: max frames
};

static_assert(sizeof(Command) <= 32, "keep commands compact");

}  // namespace pulse
