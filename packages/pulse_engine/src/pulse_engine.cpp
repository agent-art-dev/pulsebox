// pulse_engine.cpp — C ABI (pulse_engine.h) on top of pulse::Engine, plus the
// audio device glue.
//
// Error policy: no exception ever crosses the ABI. Every entry point
// null-checks the handle and range-checks indices (PE_ERR_INVALID_ARG).
// Non-finite float arguments are rejected with PE_ERR_INVALID_ARG; finite
// out-of-range values are clamped by the engine (as documented in the header).
//
// Build switches:
//   PE_NO_DEVICE  build without miniaudio (WebAssembly/AudioWorklet build, see
//                 docs/WEB.md). pe_start_audio/pe_stop_audio then return
//                 PE_ERR_DEVICE; the host drives pe_render() itself.
//   Exceptions    when compiled with -fno-exceptions (wasm32-wasi), the
//                 PE_TRY/PE_CATCH_ALL blocks degrade to plain blocks; an
//                 allocation failure in prepare() then aborts (traps) instead
//                 of returning NULL. Native builds keep full exception handling.
#include "pulse_engine.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <new>

#include "engine/engine.h"
#include "engine/test_hooks.h"

// Control-thread state of the wire formats (docs/PERFORMANCE.md "Wire formats").
struct WireState {
  int32_t watch[2 * PE_MAX_WATCH] = {};
  int32_t watchCount = 0;
  uint32_t recordsApplied = 0;
  int32_t recordsRejected = 0;
  int32_t blobsLoaded = 0;
  int32_t blobsRejected = 0;
};

#if defined(__cpp_exceptions) || defined(__EXCEPTIONS)
#define PE_TRY try
#define PE_CATCH_ALL catch (...)
#else
#define PE_TRY if (true)
#define PE_CATCH_ALL else
#endif

// ============================================================================
// Audio device backend: the only part that differs between native and web.
//   deviceStart(e)   open + start the default output (PE_OK / PE_ERR_*)
//   deviceRelease(e) stop + close (idempotent)
//   deviceOpen(e)    device initialised (start/stop state checks)
//   deviceRunning(e) audio thread is pulling (pe_render forbidden)
// ============================================================================
#if !defined(PE_NO_DEVICE)

#include "miniaudio_config.h"
#include "miniaudio.h"

struct pe_engine {
  pulse::Engine core;
  WireState wire;
  ma_device device{};
  bool deviceInitialized = false;
  std::atomic<bool> audioRunning{false};
};

namespace {

void dataCallback(ma_device* device, void* output, const void* input, ma_uint32 frameCount) {
  auto* e = static_cast<pe_engine*>(device->pUserData);
  e->core.process(static_cast<const float*>(input), static_cast<float*>(output), static_cast<int>(frameCount));
}

bool deviceOpen(const pe_engine* e) { return e->deviceInitialized; }
bool deviceRunning(const pe_engine* e) { return e->audioRunning.load(std::memory_order_acquire); }

void deviceRelease(pe_engine* e) {
  if (e->deviceInitialized) {
    ma_device_uninit(&e->device);  // stops the device and joins its thread
    e->deviceInitialized = false;
  }
  e->audioRunning.store(false, std::memory_order_release);
}

ma_device_config makeConfig(pe_engine* e, bool duplex) {
  ma_device_config cfg = ma_device_config_init(duplex ? ma_device_type_duplex : ma_device_type_playback);
  cfg.playback.format = ma_format_f32;
  cfg.playback.channels = 2;
  if (duplex) {
    cfg.capture.format = ma_format_f32;
    cfg.capture.channels = 2;  // mono inputs are duplicated by miniaudio
    cfg.capture.shareMode = ma_share_mode_shared;
  }
  cfg.sampleRate = 0;  // device default / native rate
  cfg.periodSizeInFrames = 256;
  cfg.performanceProfile = ma_performance_profile_low_latency;
  cfg.noPreSilencedOutputBuffer = MA_TRUE;  // we write every frame
  cfg.noClip = MA_TRUE;                     // output stage already bounds to [-1, 1]
  cfg.dataCallback = dataCallback;
  cfg.pUserData = e;
  return cfg;
}

// with_input: try a duplex device first; if that fails (no input device, no
// permission), fall back to playback-only and still return PE_OK (the input
// is then silent; pe_get_input_level stays 0).
int32_t deviceStart(pe_engine* e, bool withInput) {
  PE_TRY {
    bool ok = false;
    if (withInput) {
      ma_device_config dcfg = makeConfig(e, true);
      ok = ma_device_init(nullptr, &dcfg, &e->device) == MA_SUCCESS;
    }
    if (!ok) {
      ma_device_config pcfg = makeConfig(e, false);
      ok = ma_device_init(nullptr, &pcfg, &e->device) == MA_SUCCESS;
    }
    if (!ok) return PE_ERR_DEVICE;
    e->deviceInitialized = true;

    // If the device runs at a different rate than requested in pe_create, the
    // engine is re-prepared at the device rate (no resampling). Parameters,
    // pattern and transport are kept; DSP state (tails) is reset. The audio
    // thread is not running yet, so this is race-free.
    const int deviceRate = static_cast<int>(e->device.sampleRate);
    if (deviceRate != e->core.sampleRate()) {
      PE_TRY {
        e->core.prepare(deviceRate);
      }
      PE_CATCH_ALL {
        deviceRelease(e);
        return PE_ERR_DEVICE;
      }
    }
    if (ma_device_start(&e->device) != MA_SUCCESS) {
      deviceRelease(e);
      return PE_ERR_DEVICE;
    }
    e->audioRunning.store(true, std::memory_order_release);
    return PE_OK;
  }
  PE_CATCH_ALL {
    deviceRelease(e);
    return PE_ERR_DEVICE;
  }
}

}  // namespace

#else  // PE_NO_DEVICE: headless; the host (AudioWorklet) calls pe_render().

struct pe_engine {
  pulse::Engine core;
  WireState wire;
};

namespace {
bool deviceOpen(const pe_engine*) { return false; }
bool deviceRunning(const pe_engine*) { return false; }
void deviceRelease(pe_engine*) {}
int32_t deviceStart(pe_engine*, bool) { return PE_ERR_DEVICE; }
}  // namespace

#endif  // PE_NO_DEVICE
// ============================================================================

namespace pulse {
namespace internal {
Engine* coreOf(pe_engine* e) noexcept { return e ? &e->core : nullptr; }
}  // namespace internal
}  // namespace pulse

namespace {

using pulse::Command;
using pulse::CommandType;
namespace dsp = ::pe::dsp;

const float kNaN = std::numeric_limits<float>::quiet_NaN();

bool validPart(int32_t part) { return part >= 0 && part < PE_NUM_PARTS; }
bool validStep(int32_t step) { return step >= 0 && step < PE_MAX_STEPS; }
bool validSlotPart(int32_t part) { return part >= 0 && part < PE_NUM_PART_SLOTS; }
bool isAccentPart(int32_t part) { return part == PE_ACCENT_PART_DRUM || part == PE_ACCENT_PART_SYNTH; }
bool validNote(int32_t n) { return n >= -1 && n <= 127; }

int32_t push(pe_engine* e, const Command& c) { return e->core.enqueue(c) ? PE_OK : PE_ERR_QUEUE_FULL; }

Command make(CommandType t) {
  Command c;
  c.type = t;
  return c;
}

const char* safe(const char* s) { return s ? s : ""; }

}  // namespace

extern "C" {

// ---- tables ------------------------------------------------------------------
PE_API int32_t pe_table_count(int32_t table) {
  switch (table) {
    case PE_TABLE_OSC: return dsp::oscCount();
    case PE_TABLE_FILTER: return dsp::filterCount();
    case PE_TABLE_MOD: return pulse::modCount();
    case PE_TABLE_IFX: return dsp::ifxCount();
    case PE_TABLE_MFX: return dsp::mfxCount();
    case PE_TABLE_GROOVE: return pulse::grooveCount();
    case PE_TABLE_ARP: return pulse::arpCount();
    case PE_TABLE_ROM: return std::min(dsp::romCount(), PE_MAX_ROM_WAVES);
    default: return 0;
  }
}

PE_API const char* pe_table_name(int32_t table, int32_t index) {
  if (index < 0 || index >= pe_table_count(table)) return "";
  switch (table) {
    case PE_TABLE_OSC: return safe(dsp::oscName(index));
    case PE_TABLE_FILTER: return safe(dsp::filterName(index));
    case PE_TABLE_MOD: return pulse::modType(index).name;
    case PE_TABLE_IFX: return safe(dsp::ifxName(index));
    case PE_TABLE_MFX: return safe(dsp::mfxName(index));
    case PE_TABLE_GROOVE: return pulse::grooveTemplate(index).name;
    case PE_TABLE_ARP: return pulse::arpPattern(index).name;
    case PE_TABLE_ROM: return safe(dsp::romName(index));
    default: return "";
  }
}

PE_API int32_t pe_table_category(int32_t table, int32_t index) {
  if (index < 0 || index >= pe_table_count(table)) return 0;
  if (table == PE_TABLE_OSC) return dsp::oscCategory(index);
  if (table == PE_TABLE_FILTER) return dsp::filterCategory(index);
  if (table == PE_TABLE_ROM) return dsp::romCategory(index);
  return 0;
}

// ---- lifecycle -----------------------------------------------------------------
PE_API int32_t pe_abi_version(void) { return PE_ABI_VERSION; }

PE_API pe_engine* pe_create(int32_t sample_rate) {
  PE_TRY {
    pe_engine* e = new (std::nothrow) pe_engine();
    if (!e) return nullptr;
    PE_TRY {
      e->core.prepare(sample_rate);  // out-of-range rates fall back to 48 kHz
    }
    PE_CATCH_ALL {
      delete e;
      return nullptr;
    }
    return e;
  }
  PE_CATCH_ALL {
    return nullptr;
  }
}

PE_API void pe_destroy(pe_engine* e) {
  if (!e) return;
  deviceRelease(e);
  delete e;
}

PE_API int32_t pe_start_audio(pe_engine* e, int32_t with_input) {
  if (!e) return PE_ERR_INVALID_ARG;
  if (deviceOpen(e)) return PE_ERR_STATE;
  return deviceStart(e, with_input != 0);
}

PE_API int32_t pe_stop_audio(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  if (!deviceOpen(e)) return PE_ERR_STATE;
  deviceRelease(e);
  return PE_OK;
}

PE_API int32_t pe_render(pe_engine* e, const float* in_interleaved, float* out_interleaved, int32_t frames) {
  if (!e || frames < 0 || (frames > 0 && !out_interleaved)) return PE_ERR_INVALID_ARG;
  if (deviceRunning(e)) return PE_ERR_STATE;
  e->core.process(in_interleaved, out_interleaved, frames);
  return PE_OK;
}

// ---- pattern data ----------------------------------------------------------------
PE_API int32_t pe_set_edit_target(pe_engine* e, int32_t target) {
  if (!e || (target != PE_TARGET_ACTIVE && target != PE_TARGET_PENDING)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::SetEditTarget);
  c.a = static_cast<int8_t>(target);
  return push(e, c);
}

PE_API int32_t pe_commit_pending(pe_engine* e, int32_t mode) {
  if (!e || (mode != PE_COMMIT_NOW && mode != PE_COMMIT_AT_LOOP_END)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::Commit);
  c.a = static_cast<int8_t>(mode);
  return push(e, c);
}

PE_API int32_t pe_set_part_param(pe_engine* e, int32_t part, int32_t param, float value) {
  if (!e || !validSlotPart(part) || param < 0 || param >= PE_P_COUNT || !std::isfinite(value))
    return PE_ERR_INVALID_ARG;
  if (isAccentPart(part) && param != PE_P_LEVEL) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::PartParam);
  c.part = static_cast<int8_t>(part);
  c.a = static_cast<int8_t>(param);
  c.u.f.v1 = value;
  return push(e, c);
}

PE_API int32_t pe_set_global_param(pe_engine* e, int32_t param, float value) {
  if (!e || param < 0 || param >= PE_G_COUNT || !std::isfinite(value)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::GlobalParam);
  c.a = static_cast<int8_t>(param);
  c.u.f.v1 = value;
  return push(e, c);
}

PE_API int32_t pe_set_step(pe_engine* e, int32_t part, int32_t step, int32_t on, int32_t n0, int32_t n1,
                           int32_t n2, int32_t n3, float velocity, float gate) {
  if (!e || !validSlotPart(part) || !validStep(step)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::Step);
  if (isAccentPart(part) && on != 0) {  // accent parts: only `on`
    n0 = 60;
    n1 = n2 = n3 = -1;
    velocity = 1.0f;
    gate = 0.5f;
  }
  c.part = static_cast<int8_t>(part);
  c.a = static_cast<int8_t>(step);
  if (on != 0) {
    if (!validNote(n0) || !validNote(n1) || !validNote(n2) || !validNote(n3) || !std::isfinite(velocity) ||
        !std::isfinite(gate))
      return PE_ERR_INVALID_ARG;
    c.b = 1;
    c.extra = static_cast<int32_t>(static_cast<uint32_t>(on) & 0xffffu);  // v3.1 step flags
    c.n[0] = static_cast<int8_t>(n0);
    c.n[1] = static_cast<int8_t>(n1);
    c.n[2] = static_cast<int8_t>(n2);
    c.n[3] = static_cast<int8_t>(n3);
    c.u.f.v1 = velocity;
    c.u.f.v2 = gate;
  } else {
    c.b = 0;
    c.n[0] = 60;
    c.u.f.v1 = 1.0f;
    c.u.f.v2 = 0.5f;
  }
  return push(e, c);
}

PE_API int32_t pe_set_motion(pe_engine* e, int32_t part, int32_t param, int32_t step, float value) {
  if (!e || !validSlotPart(part) || !pulse::isMotionParam(param) || !validStep(step) || std::isinf(value))
    return PE_ERR_INVALID_ARG;
  if (isAccentPart(part) && param != PE_P_LEVEL) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::Motion);
  c.part = static_cast<int8_t>(part);
  c.a = static_cast<int8_t>(param);
  c.b = static_cast<int8_t>(step);
  c.u.f.v1 = value;
  return push(e, c);
}

PE_API int32_t pe_clear_motion(pe_engine* e, int32_t part) {
  if (!e || (part != -1 && !validSlotPart(part))) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::ClearMotion);
  c.part = static_cast<int8_t>(part);
  return push(e, c);
}

PE_API int32_t pe_set_mfx_motion(pe_engine* e, int32_t step, int32_t on, float x, float y) {
  if (!e || !validStep(step) || on < -1 || on > 1 || std::isinf(x) || std::isinf(y)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::MfxMotion);
  c.a = static_cast<int8_t>(step);
  c.b = static_cast<int8_t>(on);
  c.u.f.v1 = x;
  c.u.f.v2 = y;
  return push(e, c);
}

PE_API int32_t pe_clear_mfx_motion(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return push(e, make(CommandType::ClearMfxMotion));
}

PE_API int32_t pe_clear_pattern(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return push(e, make(CommandType::ClearPattern));
}

// ---- performance -------------------------------------------------------------------
PE_API int32_t pe_pause(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  const int32_t r = push(e, make(CommandType::Pause));
  if (r == PE_OK && e->core.transportRequested.load(std::memory_order_relaxed) == 1)
    e->core.transportRequested.store(2, std::memory_order_relaxed);
  return r;
}

PE_API int32_t pe_resume(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  const int32_t r = push(e, make(CommandType::Resume));
  if (r == PE_OK) e->core.transportRequested.store(1, std::memory_order_relaxed);
  return r;
}

PE_API int32_t pe_play(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  const int32_t r = push(e, make(CommandType::Play));
  if (r == PE_OK) e->core.transportRequested.store(1, std::memory_order_relaxed);
  return r;
}

PE_API int32_t pe_stop(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  const int32_t r = push(e, make(CommandType::Stop));
  if (r == PE_OK) e->core.transportRequested.store(0, std::memory_order_relaxed);
  return r;
}

PE_API int32_t pe_note_on(pe_engine* e, int32_t part, int32_t note, float velocity) {
  if (!e || !validPart(part) || note < 0 || note > 127 || !std::isfinite(velocity)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::NoteOn);
  c.part = static_cast<int8_t>(part);
  c.a = static_cast<int8_t>(note);
  c.u.f.v1 = velocity;
  return push(e, c);
}

PE_API int32_t pe_note_off(pe_engine* e, int32_t part, int32_t note) {
  if (!e || !validPart(part) || note < -1 || note > 127) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::NoteOff);
  c.part = static_cast<int8_t>(part);
  c.a = static_cast<int8_t>(note);
  return push(e, c);
}

PE_API int32_t pe_all_notes_off(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return push(e, make(CommandType::AllNotesOff));
}

PE_API int32_t pe_set_step_jump(pe_engine* e, int32_t mask_lo, int32_t mask_hi) {
  if (!e) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::StepJump);
  c.u.i.i1 = mask_lo;
  c.u.i.i2 = mask_hi;
  return push(e, c);
}

// ---- samples -----------------------------------------------------------------------
PE_API float* pe_sample_alloc(pe_engine* e, int32_t slot, int32_t frames, int32_t channels, int32_t sample_rate) {
  if (!e) return nullptr;
  return e->core.sampleAlloc(slot, frames, channels, sample_rate);
}

PE_API int32_t pe_sample_commit(pe_engine* e, int32_t slot) {
  if (!e) return PE_ERR_INVALID_ARG;
  return e->core.sampleCommit(slot);
}

PE_API int32_t pe_sample_set_points(pe_engine* e, int32_t slot, int32_t start, int32_t end, int32_t loop_start,
                                    int32_t root_note) {
  const bool slotOk = (slot >= 0 && slot < PE_MAX_SAMPLES) ||
                      (slot >= PE_ROM_SLOT_BASE && slot < PE_ROM_SLOT_BASE + PE_MAX_ROM_WAVES);
  if (!e || !slotOk || start < 0 || end < 0 || (end > 0 && end <= start) || loop_start < -1 || root_note < 0 ||
      root_note > 127)
    return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::SamplePoints);
  c.extra = slot;
  c.u.i.i1 = start;
  c.u.i.i2 = end;
  c.u.i.i3 = loop_start;
  c.n[0] = static_cast<int8_t>(root_note);
  return push(e, c);
}

PE_API int32_t pe_sample_free(pe_engine* e, int32_t slot) {
  if (!e) return PE_ERR_INVALID_ARG;
  return e->core.sampleFree(slot);
}

PE_API int32_t pe_collect_garbage(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return e->core.collectGarbage();
}

// ---- capture -----------------------------------------------------------------------
PE_API int32_t pe_capture_start(pe_engine* e, int32_t source, int32_t channels, int32_t max_frames) {
  if (!e) return PE_ERR_INVALID_ARG;
  return e->core.captureStart(source, channels, max_frames);
}

PE_API int32_t pe_capture_stop(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return e->core.captureStop();
}

PE_API int32_t pe_capture_read(pe_engine* e, float* out, int32_t max_frames) {
  if (!e) return PE_ERR_INVALID_ARG;
  return e->core.captureRead(out, max_frames);
}

// ---- readouts ----------------------------------------------------------------------
PE_API int32_t pe_is_playing(pe_engine* e) {
  return (e && e->core.transportRequested.load(std::memory_order_relaxed) == 1) ? 1 : 0;
}
PE_API int32_t pe_get_transport_state(pe_engine* e) {
  return e ? e->core.transportRequested.load(std::memory_order_relaxed) : 0;
}
PE_API int32_t pe_get_current_step(pe_engine* e) { return e ? e->core.currentStep() : -1; }
PE_API int32_t pe_get_loop_count(pe_engine* e) { return e ? e->core.loopCount() : 0; }
PE_API int32_t pe_get_pending_state(pe_engine* e) { return e ? e->core.pendingState() : 0; }
PE_API float pe_get_part_level(pe_engine* e, int32_t part) {
  return (e && validPart(part)) ? e->core.partLevel(part) : 0.0f;
}
PE_API float pe_get_master_level(pe_engine* e) { return e ? e->core.masterLevel() : 0.0f; }
PE_API float pe_get_input_level(pe_engine* e) { return e ? e->core.inputLevel() : 0.0f; }
PE_API float pe_get_live_param(pe_engine* e, int32_t part, int32_t param) {
  if (!e || !validSlotPart(part) || !pulse::isMotionParam(param)) return kNaN;
  if (isAccentPart(part) && param != PE_P_LEVEL) return kNaN;
  return e->core.liveParam(part, param);
}
PE_API float pe_get_live_global(pe_engine* e, int32_t param) {
  if (!e || param < 0 || param >= PE_G_COUNT) return kNaN;
  return e->core.liveGlobal(param);
}
PE_API int32_t pe_get_capture_frames(pe_engine* e) { return e ? e->core.captureFrames() : 0; }
PE_API int32_t pe_get_capture_state(pe_engine* e) { return e ? e->core.captureState() : 0; }
PE_API int64_t pe_get_frames_rendered(pe_engine* e) { return e ? e->core.framesRendered() : 0; }
PE_API int32_t pe_get_dropped_commands(pe_engine* e) { return e ? e->core.droppedCommands() : 0; }

// ---- v3: introspection -------------------------------------------------------------
PE_API int32_t pe_osc_wave_count(int32_t osc_type) {
  if (osc_type < 0 || osc_type >= dsp::oscCount()) return 0;
  return dsp::oscWaveCount(osc_type);
}
PE_API const char* pe_osc_wave_name(int32_t osc_type, int32_t wave) {
  if (osc_type < 0 || osc_type >= dsp::oscCount() || wave < 0 || wave >= dsp::oscWaveCount(osc_type)) return "";
  return safe(dsp::oscWaveName(osc_type, wave));
}
PE_API const char* pe_osc_edit_name(int32_t osc_type, int32_t which) {
  if (osc_type < 0 || osc_type >= dsp::oscCount() || (which != 1 && which != 2)) return "";
  return safe(dsp::oscEditName(osc_type, which));
}
PE_API int32_t pe_osc_edit_unit(int32_t osc_type, int32_t which) {
  if (osc_type < 0 || osc_type >= dsp::oscCount() || (which != 1 && which != 2)) return PE_UNIT_NORM;
  return dsp::oscEditUnit(osc_type, which);
}
PE_API const char* pe_chord_name(int32_t index) {
  if (index < 0 || index >= dsp::chordCount()) return "";
  return safe(dsp::chordName(index));
}
PE_API const char* pe_fx_param_name(int32_t fx_type, int32_t which) {
  if (fx_type < 0 || fx_type >= dsp::mfxCount() || (which != 1 && which != 2)) return "";
  return safe(dsp::mfxParamName(fx_type, which));
}
PE_API int32_t pe_fx_param_unit(int32_t fx_type, int32_t which) {
  if (fx_type < 0 || fx_type >= dsp::mfxCount() || (which != 1 && which != 2)) return PE_UNIT_NORM;
  return dsp::mfxParamUnit(fx_type, which);
}

// ---- v3: FX slots ---------------------------------------------------------------------
PE_API int32_t pe_set_fx_param(pe_engine* e, int32_t slot, int32_t param, float value) {
  if (!e || slot < 0 || slot >= PE_FX_SLOTS_MAX || param < PE_FX_TYPE || param > PE_FX_INPUT ||
      !std::isfinite(value))
    return PE_ERR_INVALID_ARG;
  if (param == PE_FX_INPUT && pulse::fxInputValue(slot, value) < -1) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::FxParam);
  c.a = static_cast<int8_t>(slot);
  c.b = static_cast<int8_t>(param);
  c.u.f.v1 = value;
  return push(e, c);
}
PE_API int32_t pe_set_fx_motion(pe_engine* e, int32_t slot, int32_t step, int32_t on, float p1, float p2) {
  if (!e || slot < 0 || slot >= PE_FX_SLOTS_MAX || !validStep(step) || on < -1 || on > 1 || std::isinf(p1) ||
      std::isinf(p2))
    return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::FxMotion);
  c.a = static_cast<int8_t>(slot);
  c.b = static_cast<int8_t>(on);
  c.extra = step;
  c.u.f.v1 = p1;
  c.u.f.v2 = p2;
  return push(e, c);
}
PE_API int32_t pe_clear_fx_motion(pe_engine* e, int32_t slot) {
  if (!e || slot < -1 || slot >= PE_FX_SLOTS_MAX) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::ClearFxMotion);
  c.a = static_cast<int8_t>(slot);
  return push(e, c);
}
PE_API float pe_get_live_fx(pe_engine* e, int32_t slot, int32_t param) {
  if (!e || slot < 0 || slot >= PE_FX_SLOTS_MAX || param < PE_FX_TYPE || param > PE_FX_INPUT) return kNaN;
  return e->core.liveFx(slot, param);
}
PE_API int32_t pe_get_fx_running_mask(pe_engine* e) { return e ? e->core.fxRunningMask() : 0; }

// ---- v3: transport / performance -----------------------------------------------------------
PE_API int32_t pe_set_step_jump128(pe_engine* e, uint32_t m0, uint32_t m1, uint32_t m2, uint32_t m3) {
  if (!e) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::StepJump128);
  c.u.i.i1 = static_cast<int32_t>(m0);
  c.u.i.i2 = static_cast<int32_t>(m1);
  c.u.i.i3 = static_cast<int32_t>(m2);
  c.extra = static_cast<int32_t>(m3);
  return push(e, c);
}
PE_API int32_t pe_roll_hold(pe_engine* e, int32_t part, int32_t on) {
  if (!e || !validPart(part)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::RollHold);
  c.part = static_cast<int8_t>(part);
  c.a = on != 0 ? 1 : 0;
  return push(e, c);
}
PE_API int32_t pe_ribbon(pe_engine* e, int32_t part, int32_t touching, float position, float slider, int32_t retrigger) {
  if (!e || !validPart(part) || !std::isfinite(position) || !std::isfinite(slider)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::Ribbon);
  c.part = static_cast<int8_t>(part);
  c.a = touching != 0 ? 1 : 0;
  c.b = retrigger != 0 ? 1 : 0;
  c.u.f.v1 = position;
  c.u.f.v2 = slider;
  return push(e, c);
}
PE_API int32_t pe_pitch_bend(pe_engine* e, int32_t part, float semitones) {
  if (!e || !validPart(part) || !std::isfinite(semitones)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::PitchBend);
  c.part = static_cast<int8_t>(part);
  c.u.f.v1 = semitones;
  return push(e, c);
}

// ---- v3: timed events / output FIFO ---------------------------------------------------------
PE_API int32_t pe_add_timed_event(pe_engine* e, int32_t tick, int32_t type, int32_t part, int32_t param, float value,
                                  float value2) {
  if (!e || tick < 0 || tick >= PE_MAX_STEPS * 32 || type < 0 || type >= PE_EV_COUNT || !std::isfinite(value) ||
      !std::isfinite(value2))
    return PE_ERR_INVALID_ARG;
  switch (type) {
    case PE_EV_NOTE_ON:
      if (!validPart(part) || param < 0 || param > 127) return PE_ERR_INVALID_ARG;
      break;
    case PE_EV_NOTE_OFF:
      if (!validPart(part) || param < -1 || param > 127) return PE_ERR_INVALID_ARG;
      break;
    case PE_EV_PART_PARAM:
      if (!validSlotPart(part) || param < 0 || param >= PE_P_COUNT) return PE_ERR_INVALID_ARG;
      if (isAccentPart(part) && param != PE_P_LEVEL) return PE_ERR_INVALID_ARG;
      break;
    case PE_EV_GLOBAL_PARAM:
      if (param < 0 || param >= PE_G_COUNT) return PE_ERR_INVALID_ARG;
      part = 0;
      break;
    case PE_EV_FX_PARAM:
      if (part < 0 || part >= PE_FX_SLOTS_MAX || param < PE_FX_TYPE || param > PE_FX_INPUT) return PE_ERR_INVALID_ARG;
      if (param == PE_FX_INPUT && pulse::fxInputValue(part, value) < -1) return PE_ERR_INVALID_ARG;
      break;
    case PE_EV_RIBBON:
      if (!validPart(part) || param < 0 || param > 3) return PE_ERR_INVALID_ARG;
      break;
    default:  // MUTE, ROLL_HOLD, PITCH_BEND
      if (!validPart(part)) return PE_ERR_INVALID_ARG;
      param = 0;
      break;
  }
  Command c = make(CommandType::TimedEvent);
  c.part = static_cast<int8_t>(part);
  c.a = static_cast<int8_t>(type);
  c.b = static_cast<int8_t>(param);
  c.extra = tick;
  c.u.f.v1 = value;
  c.u.f.v2 = value2;
  return push(e, c);
}
PE_API int32_t pe_clear_timed_events(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return push(e, make(CommandType::ClearTimedEvents));
}
PE_API int32_t pe_poll_events(pe_engine* e, pe_out_event* out, int32_t max) {
  if (!e || max < 0 || (max > 0 && !out)) return PE_ERR_INVALID_ARG;
  return e->core.pollEvents(out, max);
}
PE_API int32_t pe_get_dropped_events(pe_engine* e) { return e ? e->core.droppedEvents() : 0; }
PE_API int32_t pe_get_current_tick(pe_engine* e) { return e ? e->core.currentTick() : -1; }

// ---- v3: BPM scan ----------------------------------------------------------------------------
PE_API int32_t pe_bpm_scan_start(pe_engine* e, float seconds) {
  if (!e || !std::isfinite(seconds)) return PE_ERR_INVALID_ARG;
  Command c = make(CommandType::BpmScanStart);
  c.u.f.v1 = seconds < 4.0f ? 4.0f : (seconds > 16.0f ? 16.0f : seconds);
  return push(e, c);
}
PE_API int32_t pe_bpm_scan_cancel(pe_engine* e) {
  if (!e) return PE_ERR_INVALID_ARG;
  return push(e, make(CommandType::BpmScanCancel));
}
PE_API int32_t pe_get_bpm_scan_state(pe_engine* e) { return e ? e->core.bpmState() : 0; }
PE_API float pe_get_bpm_scan_result(pe_engine* e) {
  if (!e || e->core.bpmState() != 2) return kNaN;
  return e->core.bpmResult();
}
PE_API float pe_get_bpm_scan_confidence(pe_engine* e) { return e ? e->core.bpmConfidence() : 0.0f; }

// ---- v3: ROM / multi-out ------------------------------------------------------------------------
PE_API int32_t pe_rom_generate(pe_engine* e, int32_t first, int32_t count) {
  if (!e || first < 0 || count < 0) return PE_ERR_INVALID_ARG;
  PE_TRY {
    return e->core.romGenerate(first, count);
  }
  PE_CATCH_ALL {
    return PE_ERR_NO_MEMORY;
  }
}
PE_API int32_t pe_rom_state(pe_engine* e, int32_t index) { return e ? e->core.romState(index) : 0; }
PE_API int32_t pe_render_multi(pe_engine* e, const float* in_interleaved, float* out4, int32_t frames) {
  if (!e || frames < 0 || (frames > 0 && !out4)) return PE_ERR_INVALID_ARG;
  if (deviceRunning(e)) return PE_ERR_STATE;
  e->core.process(in_interleaved, nullptr, out4, frames);
  return PE_OK;
}

// ---- v3: stateless ROM render ---------------------------------------------------------------
PE_API int32_t pe_rom_max_frames(int32_t index, int32_t sample_rate) {
  if (index < 0 || index >= pe_table_count(PE_TABLE_ROM) || sample_rate < 8000 || sample_rate > 384000) return 0;
  return dsp::romMaxFrames(index, static_cast<double>(sample_rate));
}
PE_API int32_t pe_rom_render(int32_t index, int32_t sample_rate, float* out, int32_t max_frames, int32_t* info) {
  if (index < 0 || index >= pe_table_count(PE_TABLE_ROM) || sample_rate < 8000 || sample_rate > 384000 || !out ||
      max_frames <= 0)
    return PE_ERR_INVALID_ARG;
  PE_TRY {
    dsp::RomWaveInfo wi;
    const int32_t n = dsp::romRender(index, out, max_frames, static_cast<double>(sample_rate), &wi);
    if (n <= 0) return PE_ERR_STATE;
    if (info) {
      info[0] = n;
      info[1] = 1;
      info[2] = (wi.loopStart >= 0 && wi.loopStart < n) ? wi.loopStart : -1;
      info[3] = std::min(127, std::max(0, static_cast<int>(wi.rootNote)));
    }
    return n;
  }
  PE_CATCH_ALL {
    return PE_ERR_NO_MEMORY;
  }
}

// ---- wire v1 -----------------------------------------------------------------------------------
PE_API int32_t pe_wire_version(void) { return PE_WIRE_VERSION; }
PE_API int32_t pe_pattern_blob_version(void) { return PE_PATTERN_BLOB_VERSION; }
PE_API int32_t pe_pattern_blob_minor(void) { return PE_PATTERN_BLOB_MINOR; }

PE_API int32_t pe_load_pattern_blob(pe_engine* e, const uint8_t* data, int32_t len, int32_t target) {
  if (!e) return PE_ERR_INVALID_ARG;
  const int32_t r = e->core.loadPatternBlob(data, len, target);
  if (r == PE_OK) ++e->wire.blobsLoaded;
  if (r == PE_ERR_INVALID_ARG) ++e->wire.blobsRejected;
  return r;
}

PE_API int32_t pe_set_watch(pe_engine* e, const int32_t* pairs, int32_t count) {
  if (!e || count < 0 || count > PE_MAX_WATCH || (count > 0 && !pairs)) return PE_ERR_INVALID_ARG;
  for (int32_t i = 0; i < count; ++i) {
    const int32_t part = pairs[2 * i], param = pairs[2 * i + 1];
    const bool fx = part >= PE_WATCH_FX_BASE && part < PE_WATCH_FX_BASE + PE_FX_SLOTS_MAX;
    if (fx ? (param < 0 || param > PE_WATCH_FX_RUNNING)
           : (part < 0 || part >= PE_NUM_PART_SLOTS || param < 0 || param >= PE_P_COUNT))
      return PE_ERR_INVALID_ARG;
  }
  for (int32_t i = 0; i < 2 * count; ++i) e->wire.watch[i] = pairs[i];
  e->wire.watchCount = count;
  return PE_OK;
}

PE_API int32_t pe_read_state(pe_engine* e, void* out, int32_t capacity_words) {
  if (!e || !out) return PE_ERR_INVALID_ARG;
  const int32_t words = PE_READOUT_HEADER_WORDS + e->wire.watchCount;
  if (capacity_words < words) return PE_ERR_INVALID_ARG;
  // Word-wise stores through uint32 (no aliasing issues, any alignment >= 4).
  uint32_t* w = static_cast<uint32_t*>(out);
  auto putI = [w](int i, int32_t v) { w[i] = static_cast<uint32_t>(v); };
  auto putF = [w](int i, float v) {
    uint32_t u;
    std::memcpy(&u, &v, sizeof u);
    w[i] = u;
  };
  pulse::Engine& c = e->core;
  const int64_t frames = c.framesRendered();
  putI(0, 1);
  putI(1, words);
  putI(2, pe_get_transport_state(e));
  putI(3, pe_is_playing(e));
  putI(4, c.currentStep());
  putI(5, c.currentTick());
  putI(6, c.loopCount());
  putI(7, c.pendingState());
  w[8] = static_cast<uint32_t>(static_cast<uint64_t>(frames) & 0xFFFFFFFFu);
  putI(9, static_cast<int32_t>(frames >> 32));
  putI(10, c.droppedCommands());
  putI(11, c.droppedEvents());
  putI(12, c.captureState());
  putI(13, c.captureFrames());
  putI(14, c.bpmState());
  putI(15, e->wire.watchCount);
  w[16] = e->wire.recordsApplied;
  putI(17, e->wire.recordsRejected);
  putI(18, e->wire.blobsLoaded);
  putI(19, e->wire.blobsRejected);
  putF(20, c.liveGlobal(PE_G_BPM));
  putF(21, c.masterLevel());
  putF(22, c.inputLevel());
  putF(23, pe_get_bpm_scan_result(e));
  putF(24, c.bpmConfidence());
  putF(25, c.liveGlobal(PE_G_TUBE_ON) >= 0.5f ? 1.0f : 0.0f);
  putF(26, c.liveGlobal(PE_G_MFX_ON));
  putF(27, c.liveGlobal(PE_G_MFX_X));
  putF(28, c.liveGlobal(PE_G_MFX_Y));
  for (int s = 0; s < PE_FX_SLOTS; ++s)
    for (int q = 0; q < 4; ++q) putF(29 + s * 4 + q, c.liveFx(s, q));
  for (int p = 0; p < PE_NUM_PARTS; ++p) putF(41 + p, c.partLevel(p));
  putF(57, c.liveParam(PE_ACCENT_PART_DRUM, PE_P_LEVEL));
  putF(58, c.liveParam(PE_ACCENT_PART_SYNTH, PE_P_LEVEL));
  for (int i = 59; i < PE_READOUT_HEADER_WORDS; ++i) w[i] = 0;  // host words
  for (int32_t i = 0; i < e->wire.watchCount; ++i) {
    const int32_t part = e->wire.watch[2 * i], param = e->wire.watch[2 * i + 1];
    float v;
    if (part >= PE_WATCH_FX_BASE) {
      const int slot = part - PE_WATCH_FX_BASE;
      v = param == PE_WATCH_FX_RUNNING ? static_cast<float>((c.fxRunningMask() >> slot) & 1) : c.liveFx(slot, param);
    } else {
      v = pe_get_live_param(e, part, param);
    }
    putF(PE_READOUT_HEADER_WORDS + i, v);
  }
  return words;
}

namespace {
inline uint32_t rd32(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) | (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}
inline int32_t wi(const uint8_t* a, int k) { return static_cast<int32_t>(rd32(a + 4 * k)); }
inline float wf(const uint8_t* a, int k) {
  const uint32_t u = rd32(a + 4 * k);
  float f;
  std::memcpy(&f, &u, sizeof f);
  return f;
}
// Expected argc per opcode (-1 = variable / extended).
constexpr int8_t kArgc[PE_OP_COUNT] = {
    -1, 1, 1, 3, 2, 9, 4, 1, 4, 0, 0, 0, 0, 3, 2, 0, 2, 5, 1,  // 0..18
    3,  5, 1, 0, 0, 4, 2, 5, 2, 6, 0, 1, 0, -1, -1};             // 19..33

// Executes one (framing-valid) record. Returns the pe_result of the call.
int32_t execRecord(pe_engine* e, int op, const uint8_t* a, uint32_t argc) {
  switch (op) {
    case PE_OP_SET_EDIT_TARGET: return pe_set_edit_target(e, wi(a, 0));
    case PE_OP_COMMIT_PENDING: return pe_commit_pending(e, wi(a, 0));
    case PE_OP_SET_PART_PARAM: return pe_set_part_param(e, wi(a, 0), wi(a, 1), wf(a, 2));
    case PE_OP_SET_GLOBAL_PARAM: return pe_set_global_param(e, wi(a, 0), wf(a, 1));
    case PE_OP_SET_STEP:
      return pe_set_step(e, wi(a, 0), wi(a, 1), wi(a, 2), wi(a, 3), wi(a, 4), wi(a, 5), wi(a, 6), wf(a, 7), wf(a, 8));
    case PE_OP_SET_MOTION: return pe_set_motion(e, wi(a, 0), wi(a, 1), wi(a, 2), wf(a, 3));
    case PE_OP_CLEAR_MOTION: return pe_clear_motion(e, wi(a, 0));
    case PE_OP_SET_MFX_MOTION: return pe_set_mfx_motion(e, wi(a, 0), wi(a, 1), wf(a, 2), wf(a, 3));
    case PE_OP_CLEAR_MFX_MOTION: return pe_clear_mfx_motion(e);
    case PE_OP_CLEAR_PATTERN: return pe_clear_pattern(e);
    case PE_OP_PLAY: return pe_play(e);
    case PE_OP_STOP: return pe_stop(e);
    case PE_OP_NOTE_ON: return pe_note_on(e, wi(a, 0), wi(a, 1), wf(a, 2));
    case PE_OP_NOTE_OFF: return pe_note_off(e, wi(a, 0), wi(a, 1));
    case PE_OP_ALL_NOTES_OFF: return pe_all_notes_off(e);
    case PE_OP_SET_STEP_JUMP: return pe_set_step_jump(e, wi(a, 0), wi(a, 1));
    case PE_OP_SAMPLE_SET_POINTS: return pe_sample_set_points(e, wi(a, 0), wi(a, 1), wi(a, 2), wi(a, 3), wi(a, 4));
    case PE_OP_SAMPLE_FREE: return pe_sample_free(e, wi(a, 0));
    case PE_OP_SET_FX_PARAM: return pe_set_fx_param(e, wi(a, 0), wi(a, 1), wf(a, 2));
    case PE_OP_SET_FX_MOTION: return pe_set_fx_motion(e, wi(a, 0), wi(a, 1), wi(a, 2), wf(a, 3), wf(a, 4));
    case PE_OP_CLEAR_FX_MOTION: return pe_clear_fx_motion(e, wi(a, 0));
    case PE_OP_PAUSE: return pe_pause(e);
    case PE_OP_RESUME: return pe_resume(e);
    case PE_OP_SET_STEP_JUMP128:
      return pe_set_step_jump128(e, rd32(a), rd32(a + 4), rd32(a + 8), rd32(a + 12));
    case PE_OP_ROLL_HOLD: return pe_roll_hold(e, wi(a, 0), wi(a, 1));
    case PE_OP_RIBBON: return pe_ribbon(e, wi(a, 0), wi(a, 1), wf(a, 2), wf(a, 3), wi(a, 4));
    case PE_OP_PITCH_BEND: return pe_pitch_bend(e, wi(a, 0), wf(a, 1));
    case PE_OP_ADD_TIMED_EVENT: return pe_add_timed_event(e, wi(a, 0), wi(a, 1), wi(a, 2), wi(a, 3), wf(a, 4), wf(a, 5));
    case PE_OP_CLEAR_TIMED_EVENTS: return pe_clear_timed_events(e);
    case PE_OP_BPM_SCAN_START: return pe_bpm_scan_start(e, wf(a, 0));
    case PE_OP_BPM_SCAN_CANCEL: return pe_bpm_scan_cancel(e);
    case PE_OP_SET_WATCH: {
      if (argc < 1) return PE_ERR_INVALID_ARG;
      const int32_t n = wi(a, 0);
      if (n < 0 || n > PE_MAX_WATCH || argc != 1u + 2u * static_cast<uint32_t>(n)) return PE_ERR_INVALID_ARG;
      int32_t pairs[2 * PE_MAX_WATCH];
      for (int32_t i = 0; i < 2 * n; ++i) pairs[i] = wi(a, 1 + i);
      return pe_set_watch(e, pairs, n);
    }
    case PE_OP_PATTERN_BLOB: {
      if (argc < 1) return PE_ERR_INVALID_ARG;
      const uint8_t* blob = a + 4;
      const uint32_t avail = 4 * (argc - 1);
      if (avail < 16) {
        ++e->wire.blobsRejected;
        return PE_ERR_INVALID_ARG;
      }
      const uint32_t blen = rd32(blob + 8);  // header totalBytes
      if (blen > avail || blen + 3 < avail) {  // padding must be < 4 bytes
        ++e->wire.blobsRejected;
        return PE_ERR_INVALID_ARG;
      }
      return pe_load_pattern_blob(e, blob, static_cast<int32_t>(blen), wi(a, 0));
    }
    default: return PE_ERR_INVALID_ARG;
  }
}
}  // namespace

PE_API int32_t pe_cmd_batch(pe_engine* e, const uint8_t* data, int32_t len, int32_t* consumed) {
  if (consumed) *consumed = 0;
  if (!e || len < 0 || (len > 0 && !data)) return PE_ERR_INVALID_ARG;
  uint32_t off = 0;
  const uint32_t total = static_cast<uint32_t>(len);
  int32_t result = PE_OK;
  while (off < total) {
    if (total - off < 4) {
      result = PE_ERR_INVALID_ARG;
      break;
    }
    const uint32_t hdr = rd32(data + off);
    const uint32_t op = hdr & 0xFFFFu;
    uint32_t argc = hdr >> 16;
    uint32_t head = 4;
    if (argc == 0xFFFFu) {  // extended record: u32 word count follows
      if (total - off < 8) {
        result = PE_ERR_INVALID_ARG;
        break;
      }
      argc = rd32(data + off + 4);
      head = 8;
    }
    if (argc > (total - off - head) / 4) {
      result = PE_ERR_INVALID_ARG;  // truncated record
      break;
    }
    if (op >= 0xFF00u) {
      result = PE_BATCH_HOST_RECORD;
      break;
    }
    const uint32_t size = head + 4 * argc;
    if (op != PE_OP_NOP) {
      const bool known = op < static_cast<uint32_t>(PE_OP_COUNT);
      const int expect = known ? kArgc[op] : -2;
      int32_t r = PE_ERR_INVALID_ARG;
      if (known && (expect < 0 || static_cast<uint32_t>(expect) == argc)) r = execRecord(e, static_cast<int>(op), data + off + head, argc);
      if (r == PE_ERR_QUEUE_FULL) {
        result = PE_ERR_QUEUE_FULL;
        break;
      }
      if (r == PE_OK) {
        ++e->wire.recordsApplied;
      } else {
        ++e->wire.recordsRejected;
      }
    }
    off += size;
  }
  if (consumed) *consumed = static_cast<int32_t>(off);
  return result;
}

}  // extern "C"
