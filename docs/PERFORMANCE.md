# ADR-004: Browser-Performance (Pulsebox Web)

## Symptome (Chrome, Intel-Mac)
1. BPM-Änderung reagiert träge.
2. Beim Muten einzelner Parts sinkt die Performance spürbar.
3. Pattern-Wechsel ist langsam.

## Befund (Code-Review)
| # | Ursache | Wirkung |
|---|---|---|
| B1 | **Grobe Change-Notification**: jede Modelländerung → `GrooveboxSession.notifyListeners()`; Controller leiten weiter; viele Tiles hören auf ganze Controller (`Listenable.merge([perf, seq])`, `ed`, `gb.patterns`). Ein Knob-Tick (BPM) baut große Teile des Tile-Grids neu. | UI-Jank bei jeder Eingabe (1, 2) |
| B2 | **Main-Thread-Arbeit pro Eingabe**: Undo-Checkpoint + Projekt-Copy + `scheduleSave` (Debounce), danach `jsonEncode` des **gesamten** Projekts (256 Patterns) + **synchrones** `localStorage.setItem` (MB-Strings). | lange Tasks nach Eingaben, GC-Druck |
| B3 | **Command-Transport**: jeder Engine-Befehl = eigener JS-Interop-Call (`pulsebox.cmd(name, …)` mit String-Namen), pro Microtask `postMessage` mit Array von Objekten (Structured Clone). Ein Pattern-Wechsel = Tausende Befehle (16–18 Parts × 40 Params + 128 Steps × Parts + Motion-Lanes + FX). | Pattern-Wechsel langsam (3), Queue-Druck |
| B4 | **Readout pro Frame**: Worklet postet ~60 Hz ein Objekt mit `liveParams` (18×40 Floats), `partLevels` etc. → Structured Clone im Audio-Thread + Dart `JSArray`→`List` Konvertierung pro Element pro Frame. | Dauerlast auf beiden Threads |
| B5 | **Renderer**: CanvasKit/JS-Build; in Chrome ohne WebGL („Falling back to CPU-only rendering“) extrem langsam. Kein `--wasm`/skwasm, keine Cross-Origin-Isolation (kein Multi-Thread-Rendering, kein SharedArrayBuffer). | generell schwache Frame-Rate |
| B6 | Pattern-Wechsel ist Voll-Push statt Diff/Cache. | (3) |

## Zielarchitektur
```
UI-Thread (Flutter)                 Worker                     AudioWorklet (Audio-Thread)
 Widgets ◄─ fein granulare          Persistenz-Worker          pulse_engine.wasm
 Selektoren (ValueListenable         (IndexedDB, JSON-          ▲ cmd ring (SAB) / transfer
 pro Slice)                          Encode pro Pattern)        │
 Controller ─► CommandEncoder ──── binärer Batch (Int32/Float32) ─┘
              (Diff, Coalescing)     ◄── Readout-Ring (SAB) / kompaktes Float32Array (transfer)
```
1. **R1 Granulare Reaktivität**: Session exponiert Slices (`bpm`, `currentPatternIndex`, `transport`, `partSound[i]`, `partSteps[i]`, `mutes`, `fx`, …) als `ValueListenable`/Selector; Tiles hören nur auf ihre Slices. Knob-Drags aktualisieren während des Drags nur Engine + lokalen Knob-State, Modell-Commit gedrosselt (≤ 30 Hz) und am Drag-Ende mit Undo-Checkpoint. Ziel: BPM-/Knob-Drag ≤ 2 ms Dart-Arbeit pro Frame, keine Tile-fremden Rebuilds.
2. **R2 Persistenz off-thread & inkrementell**: Dirty-Tracking pro Pattern/Song/Global; IndexedDB (async) pro Pattern-Key; JSON-Encode nur dirty Einträge; Debounce 1,5 s + `requestIdleCallback`; nativ: Isolate (`Isolate.run`) für Encode + atomare Datei-Writes. localStorage nur Migration/Fallback.
3. **R3 Binärer Command-Transport**: `CommandEncoder` schreibt Befehle als kompakte Records (opcode u16, Ints/Floats) in einen wiederverwendeten `ByteData`/`Float32List`-Puffer; pro Frame (oder Microtask) **ein** Transfer (`postMessage(buffer, [buffer])`) bzw. bei Cross-Origin-Isolation ein **SharedArrayBuffer-SPSC-Ring** ohne postMessage. Worklet dekodiert ohne Allokation direkt in Engine-Aufrufe. Coalescing: mehrere Werte desselben Params im selben Frame → letzter gewinnt.
4. **R4 Pattern-Wechsel O(1)**: Engine-API für Bulk-Load eines **Pattern-Blobs** (binäres Pattern-Format, ein Aufruf, direkt in den PENDING-Buffer, keine Command-Queue) + Blob-Cache in Dart (dirty-invalidiert). Optional Engine-seitiger Cache der Patterns des aktiven Pattern-Sets (16 Slots) → Wechsel = 1 Befehl. Ziel: Wechsel-Latenz Klick→Pending < 5 ms Main-Thread.
5. **R5 Readouts kompakt**: Worklet schreibt Zustand in einen SAB-Block (oder transferierbares Float32Array, ≤ 30 Hz), Dart liest per `Float32List`-View (kein Per-Element-Interop); `liveParams` nur für sichtbare/selektierte Parts.
6. **R6 Renderer**: `flutter build web --wasm` (skwasm, Fallback CanvasKit automatisch); lokaler Dev-/Serve-Server mit **COOP/COEP**-Headern (`tools/serve_web.py`), damit skwasm multi-threaded + SharedArrayBuffer verfügbar; `RepaintBoundary` um animierte Widgets (Playhead, Meter, Knobs, Touch-Pad), keine Repaints statischer Tiles.
7. **R7 Messbarkeit**: Performance-Overlay/Debug-Panel (Frame-Zeiten, Long Tasks, Commands/Frame, Worklet-Underruns, Queue-Füllstand) + automatisierter Benchmark (Chrome via DevTools-Protokoll oder `performance.now()`-Instrumentierung): BPM-Drag 2 s, Mute-Toggle ×16, Pattern-Wechsel ×10; Budgets: p95 Frame < 16,7 ms bei GPU, < 33 ms ohne GPU; 0 Audio-Underruns.

## Budgets / Akzeptanz
| Szenario | Budget |
|---|---|
| BPM-Drag (60 Ticks/s) | Main-Thread ≤ 4 ms/Frame, Engine-BPM-Latenz ≤ 1 Audio-Block |
| Part-Mute-Toggle | ≤ 3 ms Main-Thread, nur Parts-Tile/Pads rebuild |
| Pattern-Wechsel (128 Steps, 18 Parts, Motion) | ≤ 8 ms Main-Thread, 1 Transfer, Wechsel exakt am Loop-Ende |
| Idle (Playback) | ≤ 2 ms Main-Thread/Frame, Worklet-CPU unverändert |
| Audio | 0 Underruns über 2 min Benchmark |

---

# Wire formats (P-engine, normative)

Status: **v1**, implemented in `pulse_engine.h` (ABI 3, additive), `src/pulse_engine.cpp` (`wire.cpp`),
`app/web/pulse/{pulse_bridge.js,pulse_worklet.js}`.
All multi-byte values are **little-endian**. All records/sections are **4-byte aligned**.
`i32` = int32, `u32` = uint32 (JS: `>>> 0`), `f32` = IEEE float32 (NaN allowed where stated).
The same byte formats are used natively (Dart FFI → C) and on the web (Dart → JS bridge → worklet → wasm):
the C engine itself decodes them, so there is exactly one decoder.

## W1. Binary command batch (R3)

A batch is a plain concatenation of records (no batch header; its length is the byte length of the buffer).

```
record  := u16 opcode | u16 argc | argc × 32-bit word            (size = 4 + 4·argc)
extended:= u16 opcode | u16 0xFFFF | u32 words | words × 32-bit  (size = 8 + 4·words)
```
* Each word is an `i32` or `f32` according to the opcode's signature (below). `'u'` = uint32 bits stored as i32.
  `NaN` is a valid `f32` (motion delete etc.), exactly as in the C ABI.
* `argc` **must equal** the signature length (except variable-length ops). A record with a different argc, an
  unknown opcode, or arguments the C function rejects (`PE_ERR_INVALID_ARG`) is **skipped** and counted
  (readout word 17 `recordsRejected`); decoding continues with the next record.
* A record that does not fit into the remaining bytes = framing error: decoding stops (`PE_ERR_INVALID_ARG`).
* Opcodes are **stable forever** (append only). Opcode = C function, arguments in C order without the engine handle:

| op | function | sig | op | function | sig |
|---:|---|---|---:|---|---|
| 0 | NOP (skip `argc` words; padding) | * | 17 | `pe_sample_set_points` | `iiiii` |
| 1 | `pe_set_edit_target` | `i` | 18 | `pe_sample_free` | `i` |
| 2 | `pe_commit_pending` | `i` | 19 | `pe_set_fx_param` | `iif` |
| 3 | `pe_set_part_param` | `iif` | 20 | `pe_set_fx_motion` | `iiiff` |
| 4 | `pe_set_global_param` | `if` | 21 | `pe_clear_fx_motion` | `i` |
| 5 | `pe_set_step` | `iiiiiiiff` | 22 | `pe_pause` | – |
| 6 | `pe_set_motion` | `iiif` | 23 | `pe_resume` | – |
| 7 | `pe_clear_motion` | `i` | 24 | `pe_set_step_jump128` | `uuuu` |
| 8 | `pe_set_mfx_motion` | `iiff` | 25 | `pe_roll_hold` | `ii` |
| 9 | `pe_clear_mfx_motion` | – | 26 | `pe_ribbon` | `iiffi` |
| 10 | `pe_clear_pattern` | – | 27 | `pe_pitch_bend` | `if` |
| 11 | `pe_play` | – | 28 | `pe_add_timed_event` | `iiiiff` |
| 12 | `pe_stop` | – | 29 | `pe_clear_timed_events` | – |
| 13 | `pe_note_on` | `iif` | 30 | `pe_bpm_scan_start` | `f` |
| 14 | `pe_note_off` | `ii` | 31 | `pe_bpm_scan_cancel` | – |
| 15 | `pe_all_notes_off` | – | 32 | `pe_set_watch` | `i` + 2n×`i` (var.) |
| 16 | `pe_set_step_jump` | `ii` | 33 | `pe_load_pattern_blob` | extended: `i target` + blob bytes |

* **op 32 SET_WATCH**: `argc = 1 + 2n`: word0 = n (0…64), then n pairs `(part 0…17, param 0…39)`.
* **op 33 PATTERN_BLOB**: always extended: `u16 33 | u16 0xFFFF | u32 words | i32 target | blob bytes, zero-padded to 4`
  (`words = 1 + ceil(blobLen/4)`; the true blob length is in the blob header). Same semantics as
  `pe_load_pattern_blob` (W2) **in order with the surrounding commands** (e.g. `SET_EDIT_TARGET`, blob→PENDING, `COMMIT`).
* **Host records** (`op ≥ 0xFF00`) are never executed by the engine; `pe_cmd_batch` stops in front of them and the
  host (worklet) handles them: `0xFF01 SEQ(i32 seq)` (ack: batch fully applied), `0xFF02 FENCE(i32 id)` (ordering with
  port messages, SAB mode only), `0xFF03 WRAP` (ring only: continue at ring offset 0, argc 0). Dart never writes host
  records; the bridge adds them.
* Coalescing (last value of a param wins) is the encoder's job (Dart); the engine applies records in order.

**C ABI** (command thread, like every command function):
`int32_t pe_cmd_batch(pe_engine*, const uint8_t* data, int32_t len, int32_t* consumed)` → `PE_OK` (all applied),
`PE_BATCH_HOST_RECORD` (= 1, stopped at a host record at `*consumed`), `PE_ERR_QUEUE_FULL` (record at `*consumed`
not applied: retry the rest after the next audio block), `PE_ERR_INVALID_ARG` (framing error at `*consumed`).
`pe_wire_version()` = 1. Natively Dart can use the same encoder: one FFI call per frame instead of one per command.

**Dart → JS:** at most **one call per frame/microtask**: `pulsebox.cmdBatch(u8: Uint8Array)` (whole records only;
the bridge copies the bytes immediately, so the caller may reuse its buffer). `cmd(name, …)` stays (compat) and is
encoded by the bridge into the same stream; both are kept in call order. `pulsebox.loadPatternBlob(u8, target)` and
`pulsebox.setWatch(pairs)` are conveniences that append op 33 / op 32 to the same stream.

**Transport (bridge ↔ worklet), feature-detected at `init()`:**
1. `crossOriginIsolated && typeof SharedArrayBuffer === 'function'` → **SAB SPSC ring**. Decision: the *bridge*
   copies Dart's batch into the ring (one `Uint8Array.set`); Dart does **not** write into the SAB directly. Reason:
   under dart2wasm every element store into a JS typed array is an interop call, and `Uint8List.toJS` already
   produces one bulk copy; a second bulk `set()` of a few hundred bytes is far cheaper than per-word interop, and
   ring/wrap/atomics logic stays in one place.
   Layout: `SharedArrayBuffer(64 + capacity)`, header `Int32Array(sab, 0, 16)`:
   `[0] head` (u32 total bytes written, producer, `Atomics.store` after the data), `[1] tail` (u32 total bytes
   consumed, consumer), `[2] capacity` (bytes, power of two, default 2 MiB), `[3] version` (1), `[4] lastSeq` (consumer:
   last SEQ applied), `[5] overflowWaits` (producer), `[6] highWater` (producer, max used bytes). Data at byte 64,
   position = counter mod capacity, used = `(head − tail) >>> 0`. Records never straddle the end: if a record does
   not fit before the end, the producer writes `WRAP` and advances `head` to the next multiple of `capacity`.
   Consumer = worklet at the start of every `process()` (before `pe_render`): copies the readable bytes into a
   preallocated wasm buffer and calls `pe_cmd_batch`; on `PE_ERR_QUEUE_FULL` it stops and retries next quantum (tail
   only advances over applied records). **Overflow policy:** a batch that does not fit is kept by the bridge in a
   main-thread FIFO and retried (microtask + every animation frame, in order; later batches queue behind it);
   nothing is dropped. `perf.overflowWaits` counts this. Port messages that must stay ordered with commands
   (`loadSample`, `capture*`, `romLoad`) carry a fence id; the bridge writes `FENCE(id)` into the ring and the worklet
   applies the message exactly when its consumer reaches the fence.
2. Otherwise → **transfer**: one `postMessage({type:'bin', seq, buf, len}, [buf])` per flush; buffers come from a pool
   and are returned by the worklet (`{type:'bufReturn', buf}`), so steady state allocates nothing. Same ordered queue
   as the other port messages (no fences needed).

## W2. Pattern blob v1 (R4)

One self-contained, versioned image of everything a full pattern push contains (ABI 3):

```
header (16 B): u32 magic 0x31504250 ("PBP1") | u16 version = 1 | u16 headerBytes = 16 | u32 totalBytes | u32 flags = 0
section      : u16 id | u16 reserved = 0 | u32 payloadBytes (multiple of 4) | payload
```
* `totalBytes` must equal the length passed; `flags` must be 0; max blob size `PE_BLOB_MAX_BYTES` (1 MiB).
* Sections may appear in any order, **each at most once**; unknown ids (≥ 8) are skipped (forward compatible); a missing
  section = factory defaults. The engine always starts from `pe_clear_pattern` defaults, then applies the sections in
  **id order** (1…7). The result is identical to `pe_clear_pattern` + the equivalent command sequence on that buffer.
* **Validation is all-or-nothing**: any invalid field → `PE_ERR_INVALID_ARG`, nothing changes. Invalid = what the
  equivalent command would reject (ranges/indices/non-finite), plus framing errors, duplicates, counts over limits.

| id | section | payload |
|---:|---|---|
| 1 | GLOBALS | `u32 n`, n × `{u32 id, f32 value}`; only pattern-scoped ids (0…7 incl. `PE_G_MFX_TYPE`, 20…24); finite |
| 2 | PART_PARAMS | `u32 slots (1…18)`, `u32 params (1…64)`, `slots·params × f32` row-major `[slot][param]`. **NaN = keep default.** params ≥ 40 ignored. Slots 16/17: every param except `PE_P_LEVEL` must be NaN |
| 3 | STEPS (sparse) | `u32 n`, n × 16 B `{u8 part, u8 step, u8 on, u8 0, i8 n0,n1,n2,n3, f32 velocity, f32 gate}`; `on=0` records are no-ops; later duplicates win; same validation/normalisation as `pe_set_step` |
| 4 | MOTION (sparse lanes) | `u32 lanes`, per lane: `{u8 part, u8 param, u16 0, u32 mask[4], f32 values[popcount(mask)]}`; `mask[w]` bit b = step 32w+b; values in ascending step order, finite; `param` motion-capable; parts 16/17 LEVEL only. Covers accent and roll (`PE_P_ROLL`) lanes |
| 5 | FX | `u32 n (≤3)`, n × 16 B `{u32 flags (bit0 type, bit1 p1, bit2 p2), f32 type, f32 p1, f32 p2}` = `pe_set_fx_param(slot, TYPE/P1/P2)` for slot = index; slot 0 TYPE = `PE_G_MFX_TYPE` (overrides GLOBALS), slot 0 P1/P2 = "set explicitly" (commit hands them to the live X/Y, v3 C12). `PE_FX_ON` is performance → not in the blob |
| 6 | FX_MOTION | `u32 n`, n × 12 B `{u8 slot, u8 step, i8 on (-1/0/1), u8 0, f32 p1, f32 p2}` (NaN = no data) = `pe_set_fx_motion` |
| 7 | EVENTS | `u32 n (≤ 4096)`, n × 16 B `{i32 tick, u8 type, u8 part, i16 param, f32 value, f32 value2}` = `pe_add_timed_event` in record order (stable by tick) |

Worst case (18 slots, every lane dense, 4096 events) ≈ 310 KB; a typical pattern 3–15 KB.

**Blob minor 1 (dynamic FX slots, additive; header version stays 1, `pe_pattern_blob_minor()` = 1):**
section 5 FX accepts `n ≤ 8`; section 6 slots 0…7; section 1 accepts `PE_G_FX_SLOT_COUNT` (29); new section

| id | section | payload |
|---:|---|---|
| 8 | FX_ROUTING | `u32 slotCount (0 = keep, 1…8)`, `u32 n (≤ 8)`, n × `i32 input` of slot i (−1 or 0…i−1, else invalid) = `pe_set_fx_param(i, PE_FX_INPUT, input)` + `PE_G_FX_SLOT_COUNT`; applied after section 1 (overrides its `PE_G_FX_CHAIN` alias) |

Older blobs (no section 8, `PE_G_FX_CHAIN` in GLOBALS) load unchanged (the alias sets the slot 1/2 inputs).
Engines before minor 1 skip section 8 but reject FX `n > 3` and GLOBALS id 29.

**C ABI** (command thread):
* `int32_t pe_pattern_blob_version(void)` = 1.
* `int32_t pe_load_pattern_blob(pe_engine*, const uint8_t* data, int32_t len, int32_t target)` — `target`
  `PE_TARGET_ACTIVE`/`PE_TARGET_PENDING` (independent of `pe_set_edit_target`). Parses + validates **on the calling
  thread** into one of 2 preallocated staging patterns and enqueues a single publish command (ordered with all other
  commands). Audio side: PENDING = O(1) pointer swap; ACTIVE = one pattern copy + re-apply, exactly like
  `pe_commit_pending(PE_COMMIT_NOW)` (timed events only fire after the current tick). Returns `PE_OK`,
  `PE_ERR_INVALID_ARG` (nothing changed), `PE_ERR_QUEUE_FULL` (both staging patterns in flight or queue full: retry
  after the next audio block — the worklet does this automatically).
* Typical switch: `blob → PENDING` then `pe_commit_pending(AT_LOOP_END)` (two records in one batch).
* Web: op 33 in the batch (or `pulsebox.loadPatternBlob(u8, target)`); one SAB copy / one transfer, one wasm call.

## W3. Readout block (R5) + output events

`int32_t pe_read_state(pe_engine*, void* out, int32_t capacity_words)` writes the block below (32-bit words; `i`
= i32, `u` = u32, `f` = f32) and returns the words written (`64 + watchCount`, or `PE_ERR_INVALID_ARG` if capacity <
that). Same thread as `pe_set_watch` (the readout consumer). Natively: one FFI call per frame into a malloc'd
buffer viewed as `Int32List`/`Float32List`; web: the worklet writes it (see below).

| word | type | field | word | type | field |
|---:|---|---|---:|---|---|
| 0 | i | layout version (1) | 20 | f | bpm (active pattern, effective) |
| 1 | i | wordCount | 21 | f | masterLevel |
| 2 | i | transport 0/1/2 | 22 | f | inputLevel |
| 3 | i | playing (`pe_is_playing`) | 23 | f | bpmScan result (NaN = none) |
| 4 | i | step (-1 stopped) | 24 | f | bpmScan confidence |
| 5 | i | tick (-1 stopped) | 25 | f | tubeOn 0/1 |
| 6 | i | loopCount | 26–28 | f | live MFX on / X / Y |
| 7 | i | pending (commit waiting) | 29–40 | f | liveFx[slot·4 + pe_fx_param] (3×4) |
| 8 | u | framesRendered low 32 | 41–56 | f | partLevels[16] |
| 9 | i | framesRendered high 32 | 57–58 | f | live accent strength (part 16 / 17 LEVEL) |
| 10 | i | droppedCommands | 59 | u | host: quanta processed |
| 11 | i | droppedEvents | 60 | f | host: max process() ms (since last 1 s window) |
| 12 | i | captureState | 61 | f | host: avg process() ms (last 1 s) |
| 13 | i | captureFrames | 62 | u | host: cmd ring used bytes |
| 14 | i | bpmScan state | 63 | u | host: flags (bit0 SAB mode, bit1 ready) |
| 15 | i | watchCount | 64… | f | watch values: `pe_get_live_param(part, param)` per pair (NaN if not motion-capable) |
| 16 | u | records applied (`pe_cmd_batch`, total) | | | |
| 17 | i | records rejected | | | |
| 18 | i | blobs loaded | | | |
| 19 | i | blobs rejected | | | |

`PE_READOUT_HEADER_WORDS 64`, `PE_MAX_WATCH 64`, `PE_READOUT_MAX_WORDS 128`. Host words 59…63 are 0 from the
engine and filled by the worklet.

**Watch list:** `int32_t pe_set_watch(pe_engine*, const int32_t* pairs, int32_t count)` (count ≤ 64, pairs
`[part 0…17, param 0…39]…`); web: op 32 or `pulsebox.setWatch(Int32Array|number[])`. Only these live params are
transported (UI: visible / selected parts only).

**Web transport of the readout:** SAB mode: `SharedArrayBuffer(4·(4 + 128))`, `Int32Array` word 0 = seqlock counter
(odd while writing), words 4… = block; the worklet rewrites it **every quantum**. Transfer mode: the worklet posts the
block (`{type:'ro', buf}`, pooled + transferred, buffers returned by the bridge) at ≤ 30 Hz. Either way Dart calls
**`pulsebox.readState()`** once per frame: it copies the newest consistent block into the persistent
`pulsebox.readoutI32` / `pulsebox.readoutF32` (same 512-byte `ArrayBuffer`, created once → wrap it in Dart once) and
returns the seqlock/sequence number (-1 = nothing yet). No per-element interop.

**Output events:** raw 24-byte `pe_out_event` records (layout in `pulse_engine.h`: frame i64 @0, tick @8, type @12,
part @13, note @14, velocity @15, step i16 @16, reserved i16 @18). SAB mode: event ring `SharedArrayBuffer(64 +
4096·24)`, header Int32 `[0] head` (events written, u32), `[1] tail` (events consumed), `[2] capacity` (4096),
`[3] dropped`; worklet = producer after every quantum (overflow → dropped + counted). Transfer mode: the worklet batches
events and posts `{type:'ev', buf, count}` (pooled) after at most 3 quanta. Dart: **`pulsebox.drainEvents()`** → count;
the events are in `pulsebox.eventsU8` / `pulsebox.eventsI32` (persistent, capacity 4096; event i at byte 24·i). Time
mapping: `pulsebox.frameToTime(frame)` (unchanged; anchor = last readout).

Compat: `state`, `onEvents`, `pollEvents()` keep working (synthesised by the bridge from the readout / raw events;
`state.liveParams` contains only watched pairs, others NaN). `pulsebox.wire = {version: 1, blobVersion: 1, sab:
bool}`; `pulsebox.perf` = counters (W4 in `docs/WEB.md`).

## W4. Measured (P-engine, 2026-11-30, Node 22 / x86-64, shared CI box)

| Scenario | Result |
|---|---|
| Pattern switch, typical (587 fields): blob 7.3 KB vs binary cmds 14 KB vs legacy JS arrays | 0.09 ms vs 0.09 ms vs 0.27 ms (wasm, incl. publish) |
| Pattern switch, worst case (53 k fields, 4096 events): blob 289 KB vs binary cmds 1.1 MB vs legacy | **0.54 ms** vs 6.3 ms vs 40 ms |
| 16× mute toggle | 256 B, 0.3 µs decode, one batch |
| BPM change latency | applied in the next quantum (≤ 2.7 ms @ 48 kHz) |
| Render 10 s busy pattern, all 16 parts muted vs unmuted (wasm) | 100 ms vs 249 ms (muted ≈ 0.4×) |
| v3 worst case (3 reverbs chained, tube, roll 4 @ 300 BPM, 128-frame quanta) | native 10.1× RT (9.9 % core), wasm 9.5× RT |
| demo_v3 wasm vs native | max diff 1 LSB (16-bit); idle skip on/off bit-identical |

`pulsebox.perf` (W4 counters) is documented in `docs/WEB.md` → "Wire v1".
