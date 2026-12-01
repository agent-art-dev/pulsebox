// Hand-written @Native bindings for src/include/pulse_engine.h (ABI v3).
//
// KEEP IN SYNC WITH THE HEADER. Every function below mirrors the C contract
// one-to-one (enums/constants: constants.dart).
//
// The asset id is this library's URI (`package:pulse_engine/src/bindings.dart`),
// which is exactly the asset name the build hook registers
// (hook/build.dart: assetName 'src/bindings.dart').
@DefaultAsset('package:pulse_engine/src/bindings.dart')
library;

// ignore_for_file: non_constant_identifier_names

import 'dart:ffi';

import 'package:ffi/ffi.dart' show Utf8;

export 'constants.dart';

/// Opaque `pe_engine` handle.
final class PeEngine extends Opaque {}

/// `pe_out_event` (24 bytes: frame @0, tick @8, type @12, part @13,
/// note @14, velocity @15, step @16, reserved @18, padding @20).
final class PeOutEvent extends Struct {
  @Int64()
  external int frame;

  @Int32()
  external int tick;

  @Uint8()
  external int type;

  @Uint8()
  external int part;

  @Uint8()
  external int note;

  @Uint8()
  external int velocity;

  @Int16()
  external int step;

  @Int16()
  external int reserved;
}

// ---------------------------------------------------------------------------
// Tables
// ---------------------------------------------------------------------------

@Native<Int32 Function(Int32)>(symbol: 'pe_table_count', isLeaf: true)
external int pe_table_count(int table);

@Native<Pointer<Utf8> Function(Int32, Int32)>(
  symbol: 'pe_table_name',
  isLeaf: true,
)
external Pointer<Utf8> pe_table_name(int table, int index);

@Native<Int32 Function(Int32, Int32)>(
  symbol: 'pe_table_category',
  isLeaf: true,
)
external int pe_table_category(int table, int index);

// ---------------------------------------------------------------------------
// v3 introspection (static data)
// ---------------------------------------------------------------------------

@Native<Int32 Function(Int32)>(symbol: 'pe_osc_wave_count', isLeaf: true)
external int pe_osc_wave_count(int oscType);

@Native<Pointer<Utf8> Function(Int32, Int32)>(
  symbol: 'pe_osc_wave_name',
  isLeaf: true,
)
external Pointer<Utf8> pe_osc_wave_name(int oscType, int wave);

@Native<Pointer<Utf8> Function(Int32, Int32)>(
  symbol: 'pe_osc_edit_name',
  isLeaf: true,
)
external Pointer<Utf8> pe_osc_edit_name(int oscType, int which);

@Native<Int32 Function(Int32, Int32)>(symbol: 'pe_osc_edit_unit', isLeaf: true)
external int pe_osc_edit_unit(int oscType, int which);

@Native<Pointer<Utf8> Function(Int32)>(symbol: 'pe_chord_name', isLeaf: true)
external Pointer<Utf8> pe_chord_name(int index);

@Native<Pointer<Utf8> Function(Int32, Int32)>(
  symbol: 'pe_fx_param_name',
  isLeaf: true,
)
external Pointer<Utf8> pe_fx_param_name(int fxType, int which);

@Native<Int32 Function(Int32, Int32)>(symbol: 'pe_fx_param_unit', isLeaf: true)
external int pe_fx_param_unit(int fxType, int which);

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

@Native<Int32 Function()>(symbol: 'pe_abi_version', isLeaf: true)
external int pe_abi_version();

@Native<Pointer<PeEngine> Function(Int32)>(symbol: 'pe_create')
external Pointer<PeEngine> pe_create(int sampleRate);

@Native<Void Function(Pointer<PeEngine>)>(symbol: 'pe_destroy')
external void pe_destroy(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(symbol: 'pe_start_audio')
external int pe_start_audio(Pointer<PeEngine> engine, int withInput);

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_stop_audio')
external int pe_stop_audio(Pointer<PeEngine> engine);

@Native<
  Int32 Function(Pointer<PeEngine>, Pointer<Float>, Pointer<Float>, Int32)
>(symbol: 'pe_render')
external int pe_render(
  Pointer<PeEngine> engine,
  Pointer<Float> inInterleaved,
  Pointer<Float> outInterleaved,
  int frames,
);

// ---------------------------------------------------------------------------
// Commands: pattern data
// ---------------------------------------------------------------------------

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_set_edit_target',
  isLeaf: true,
)
external int pe_set_edit_target(Pointer<PeEngine> engine, int target);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_commit_pending',
  isLeaf: true,
)
external int pe_commit_pending(Pointer<PeEngine> engine, int mode);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Float)>(
  symbol: 'pe_set_part_param',
  isLeaf: true,
)
external int pe_set_part_param(
  Pointer<PeEngine> engine,
  int part,
  int param,
  double value,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Float)>(
  symbol: 'pe_set_global_param',
  isLeaf: true,
)
external int pe_set_global_param(
  Pointer<PeEngine> engine,
  int param,
  double value,
);

@Native<
  Int32 Function(
    Pointer<PeEngine>,
    Int32,
    Int32,
    Int32,
    Int32,
    Int32,
    Int32,
    Int32,
    Float,
    Float,
  )
>(symbol: 'pe_set_step', isLeaf: true)
external int pe_set_step(
  Pointer<PeEngine> engine,
  int part,
  int step,
  int on,
  int n0,
  int n1,
  int n2,
  int n3,
  double velocity,
  double gate,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Int32, Float)>(
  symbol: 'pe_set_motion',
  isLeaf: true,
)
external int pe_set_motion(
  Pointer<PeEngine> engine,
  int part,
  int param,
  int step,
  double value,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_clear_motion',
  isLeaf: true,
)
external int pe_clear_motion(Pointer<PeEngine> engine, int part);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Float, Float)>(
  symbol: 'pe_set_mfx_motion',
  isLeaf: true,
)
external int pe_set_mfx_motion(
  Pointer<PeEngine> engine,
  int step,
  int on,
  double x,
  double y,
);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_clear_mfx_motion',
  isLeaf: true,
)
external int pe_clear_mfx_motion(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_clear_pattern',
  isLeaf: true,
)
external int pe_clear_pattern(Pointer<PeEngine> engine);

// ---------------------------------------------------------------------------
// Commands: performance
// ---------------------------------------------------------------------------

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_play', isLeaf: true)
external int pe_play(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_stop', isLeaf: true)
external int pe_stop(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Float)>(
  symbol: 'pe_note_on',
  isLeaf: true,
)
external int pe_note_on(
  Pointer<PeEngine> engine,
  int part,
  int note,
  double velocity,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32)>(
  symbol: 'pe_note_off',
  isLeaf: true,
)
external int pe_note_off(Pointer<PeEngine> engine, int part, int note);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_all_notes_off',
  isLeaf: true,
)
external int pe_all_notes_off(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32)>(
  symbol: 'pe_set_step_jump',
  isLeaf: true,
)
external int pe_set_step_jump(Pointer<PeEngine> engine, int maskLo, int maskHi);

// ---------------------------------------------------------------------------
// v3 commands
// ---------------------------------------------------------------------------

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Float)>(
  symbol: 'pe_set_fx_param',
  isLeaf: true,
)
external int pe_set_fx_param(
  Pointer<PeEngine> engine,
  int slot,
  int param,
  double value,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Int32, Float, Float)>(
  symbol: 'pe_set_fx_motion',
  isLeaf: true,
)
external int pe_set_fx_motion(
  Pointer<PeEngine> engine,
  int slot,
  int step,
  int on,
  double p1,
  double p2,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_clear_fx_motion',
  isLeaf: true,
)
external int pe_clear_fx_motion(Pointer<PeEngine> engine, int slot);

@Native<Float Function(Pointer<PeEngine>, Int32, Int32)>(
  symbol: 'pe_get_live_fx',
  isLeaf: true,
)
external double pe_get_live_fx(Pointer<PeEngine> engine, int slot, int param);

/// Dynamic FX slots: bit s = slot s was processed in the last audio block.
@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_fx_running_mask',
  isLeaf: true,
)
external int pe_get_fx_running_mask(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_pause', isLeaf: true)
external int pe_pause(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_resume', isLeaf: true)
external int pe_resume(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_transport_state',
  isLeaf: true,
)
external int pe_get_transport_state(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Uint32, Uint32, Uint32, Uint32)>(
  symbol: 'pe_set_step_jump128',
  isLeaf: true,
)
external int pe_set_step_jump128(
  Pointer<PeEngine> engine,
  int m0,
  int m1,
  int m2,
  int m3,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32)>(
  symbol: 'pe_roll_hold',
  isLeaf: true,
)
external int pe_roll_hold(Pointer<PeEngine> engine, int part, int on);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Float, Float, Int32)>(
  symbol: 'pe_ribbon',
  isLeaf: true,
)
external int pe_ribbon(
  Pointer<PeEngine> engine,
  int part,
  int touching,
  double position,
  double slider,
  int retrigger,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Float)>(
  symbol: 'pe_pitch_bend',
  isLeaf: true,
)
external int pe_pitch_bend(Pointer<PeEngine> engine, int part, double semitones);

@Native<
  Int32 Function(Pointer<PeEngine>, Int32, Int32, Int32, Int32, Float, Float)
>(symbol: 'pe_add_timed_event', isLeaf: true)
external int pe_add_timed_event(
  Pointer<PeEngine> engine,
  int tick,
  int type,
  int part,
  int param,
  double value,
  double value2,
);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_clear_timed_events',
  isLeaf: true,
)
external int pe_clear_timed_events(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Pointer<PeOutEvent>, Int32)>(
  symbol: 'pe_poll_events',
  isLeaf: true,
)
external int pe_poll_events(
  Pointer<PeEngine> engine,
  Pointer<PeOutEvent> out,
  int max,
);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_dropped_events',
  isLeaf: true,
)
external int pe_get_dropped_events(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_current_tick',
  isLeaf: true,
)
external int pe_get_current_tick(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Float)>(
  symbol: 'pe_bpm_scan_start',
  isLeaf: true,
)
external int pe_bpm_scan_start(Pointer<PeEngine> engine, double seconds);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_bpm_scan_cancel',
  isLeaf: true,
)
external int pe_bpm_scan_cancel(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_bpm_scan_state',
  isLeaf: true,
)
external int pe_get_bpm_scan_state(Pointer<PeEngine> engine);

@Native<Float Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_bpm_scan_result',
  isLeaf: true,
)
external double pe_get_bpm_scan_result(Pointer<PeEngine> engine);

@Native<Float Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_bpm_scan_confidence',
  isLeaf: true,
)
external double pe_get_bpm_scan_confidence(Pointer<PeEngine> engine);

/// Renders synchronously (allocates) – not a leaf call.
@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32)>(
  symbol: 'pe_rom_generate',
)
external int pe_rom_generate(Pointer<PeEngine> engine, int first, int count);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_rom_state',
  isLeaf: true,
)
external int pe_rom_state(Pointer<PeEngine> engine, int index);

@Native<
  Int32 Function(Pointer<PeEngine>, Pointer<Float>, Pointer<Float>, Int32)
>(symbol: 'pe_render_multi')
external int pe_render_multi(
  Pointer<PeEngine> engine,
  Pointer<Float> inInterleaved,
  Pointer<Float> out4,
  int frames,
);

// ---------------------------------------------------------------------------
// Main-thread: samples
// ---------------------------------------------------------------------------

@Native<Pointer<Float> Function(Pointer<PeEngine>, Int32, Int32, Int32, Int32)>(
  symbol: 'pe_sample_alloc',
)
external Pointer<Float> pe_sample_alloc(
  Pointer<PeEngine> engine,
  int slot,
  int frames,
  int channels,
  int sampleRate,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(symbol: 'pe_sample_commit')
external int pe_sample_commit(Pointer<PeEngine> engine, int slot);

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Int32, Int32, Int32)>(
  symbol: 'pe_sample_set_points',
)
external int pe_sample_set_points(
  Pointer<PeEngine> engine,
  int slot,
  int start,
  int end,
  int loopStart,
  int rootNote,
);

@Native<Int32 Function(Pointer<PeEngine>, Int32)>(symbol: 'pe_sample_free')
external int pe_sample_free(Pointer<PeEngine> engine, int slot);

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_collect_garbage')
external int pe_collect_garbage(Pointer<PeEngine> engine);

// ---------------------------------------------------------------------------
// Main-thread: capture
// ---------------------------------------------------------------------------

@Native<Int32 Function(Pointer<PeEngine>, Int32, Int32, Int32)>(
  symbol: 'pe_capture_start',
)
external int pe_capture_start(
  Pointer<PeEngine> engine,
  int source,
  int channels,
  int maxFrames,
);

@Native<Int32 Function(Pointer<PeEngine>)>(symbol: 'pe_capture_stop')
external int pe_capture_stop(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>, Pointer<Float>, Int32)>(
  symbol: 'pe_capture_read',
)
external int pe_capture_read(
  Pointer<PeEngine> engine,
  Pointer<Float> out,
  int maxFrames,
);

// ---------------------------------------------------------------------------
// Readout
// ---------------------------------------------------------------------------

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_is_playing',
  isLeaf: true,
)
external int pe_is_playing(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_current_step',
  isLeaf: true,
)
external int pe_get_current_step(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_loop_count',
  isLeaf: true,
)
external int pe_get_loop_count(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_pending_state',
  isLeaf: true,
)
external int pe_get_pending_state(Pointer<PeEngine> engine);

@Native<Float Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_get_part_level',
  isLeaf: true,
)
external double pe_get_part_level(Pointer<PeEngine> engine, int part);

@Native<Float Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_master_level',
  isLeaf: true,
)
external double pe_get_master_level(Pointer<PeEngine> engine);

@Native<Float Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_input_level',
  isLeaf: true,
)
external double pe_get_input_level(Pointer<PeEngine> engine);

@Native<Float Function(Pointer<PeEngine>, Int32, Int32)>(
  symbol: 'pe_get_live_param',
  isLeaf: true,
)
external double pe_get_live_param(
  Pointer<PeEngine> engine,
  int part,
  int param,
);

@Native<Float Function(Pointer<PeEngine>, Int32)>(
  symbol: 'pe_get_live_global',
  isLeaf: true,
)
external double pe_get_live_global(Pointer<PeEngine> engine, int param);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_capture_frames',
  isLeaf: true,
)
external int pe_get_capture_frames(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_capture_state',
  isLeaf: true,
)
external int pe_get_capture_state(Pointer<PeEngine> engine);

@Native<Int64 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_frames_rendered',
  isLeaf: true,
)
external int pe_get_frames_rendered(Pointer<PeEngine> engine);

@Native<Int32 Function(Pointer<PeEngine>)>(
  symbol: 'pe_get_dropped_commands',
  isLeaf: true,
)
external int pe_get_dropped_commands(Pointer<PeEngine> engine);

// ---------------------------------------------------------------------------
// Wire formats v1 (docs/PERFORMANCE.md W1–W3; additive to ABI 3)
// ---------------------------------------------------------------------------

@Native<Int32 Function()>(symbol: 'pe_wire_version', isLeaf: true)
external int pe_wire_version();

@Native<Int32 Function()>(symbol: 'pe_pattern_blob_version', isLeaf: true)
external int pe_pattern_blob_version();

/// PE_PATTERN_BLOB_MINOR (1 = FX n <= 8 + section 8 FX_ROUTING).
@Native<Int32 Function()>(symbol: 'pe_pattern_blob_minor', isLeaf: true)
external int pe_pattern_blob_minor();

@Native<Int32 Function(Pointer<PeEngine>, Pointer<Uint8>, Int32, Pointer<Int32>)>(
  symbol: 'pe_cmd_batch',
)
external int pe_cmd_batch(
  Pointer<PeEngine> engine,
  Pointer<Uint8> data,
  int len,
  Pointer<Int32> consumed,
);

@Native<Int32 Function(Pointer<PeEngine>, Pointer<Uint8>, Int32, Int32)>(
  symbol: 'pe_load_pattern_blob',
)
external int pe_load_pattern_blob(
  Pointer<PeEngine> engine,
  Pointer<Uint8> data,
  int len,
  int target,
);

@Native<Int32 Function(Pointer<PeEngine>, Pointer<Int32>, Int32)>(
  symbol: 'pe_set_watch',
  isLeaf: true,
)
external int pe_set_watch(
  Pointer<PeEngine> engine,
  Pointer<Int32> pairs,
  int count,
);

@Native<Int32 Function(Pointer<PeEngine>, Pointer<Void>, Int32)>(
  symbol: 'pe_read_state',
  isLeaf: true,
)
external int pe_read_state(
  Pointer<PeEngine> engine,
  Pointer<Void> out,
  int capacityWords,
);
