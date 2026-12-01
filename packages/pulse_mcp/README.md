# pulsebox-mcp

MCP server that lets Claude Code and other agents **make music with Pulsebox**: create patterns,
choose sounds by name, write drum grids / melodies / chord progressions / motion, render with the
real Pulsebox engine (the same WebAssembly as the app) and "hear" the result through audio analysis.
When the Pulsebox app is running with **Agent Link** on, every edit goes to the app live (audible,
undoable); otherwise the server works headless on a project file.

Architecture and contract: [`docs/MCP.md`](../../docs/MCP.md). Built on the MCP TypeScript SDK v2
(`@modelcontextprotocol/server` 2.x, spec 2026-07-28).

## Install & build

```bash
cd packages/pulse_mcp
npm ci
npm run build      # copies app/web/pulse/pulse_engine.wasm -> wasm/ and compiles to dist/
npm test           # unit + integration tests (stdio, HTTP, live link, schema)
npm start          # stdio server (normally started by the MCP host)
npm run start:http # Streamable HTTP on http://127.0.0.1:47801/mcp
npm run demo       # an "agent" composes a 4-bar house track -> examples/
npm run demo:studio # 3-block song via arrange_song/render_song/render_stems -> examples/studio_demo/
```

Requires Node ≥ 22. The engine must be ABI 3 (`pe_abi_version() == 3`); rebuild it with
`packages/pulse_engine/web_build/build_wasm.sh` and run `npm run build` again after engine changes.

## Register with an agent

**Claude Code** (user scope):

```bash
claude mcp add pulsebox -- node /ABSOLUTE/PATH/pulsebox/packages/pulse_mcp/dist/index.js
# with a custom workspace:
claude mcp add pulsebox -e PULSEBOX_STUDIO=$HOME/Music/PulseboxStudio -- node /ABSOLUTE/PATH/pulsebox/packages/pulse_mcp/dist/index.js
```

Project scope: the repo root contains `.mcp.json` (command `node packages/pulse_mcp/dist/index.js`,
relative to the repo root) — Claude Code offers it when you open the repo; run `npm run build` first.

**Claude Desktop** (`claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "pulsebox": {
      "command": "node",
      "args": ["/ABSOLUTE/PATH/pulsebox/packages/pulse_mcp/dist/index.js"],
      "env": { "PULSEBOX_STUDIO": "/ABSOLUTE/PATH/TO/PulseboxStudio" }
    }
  }
}
```

**Other agents / several clients (Streamable HTTP)**:

```bash
PULSEBOX_MCP_TOKEN=change-me node packages/pulse_mcp/dist/index.js --http   # http://127.0.0.1:47801/mcp
```

Clients send `Authorization: Bearer change-me` (token optional; without it the endpoint is open to
local processes). The server binds to 127.0.0.1 only and rejects foreign `Origin`/`Host` headers
(DNS-rebinding protection). Stateless per request; legacy 2025-era clients are served too.

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `PULSEBOX_STUDIO` (alias `PULSEBOX_WORKSPACE`) | `~/Music/PulseboxStudio` | Workspace directory (layout: [docs/MCP.md](../../docs/MCP.md#workspace)); all file access is confined here: `project.pulse` (headless project, schema v3), `renders/*.wav`, `songs/<song>/` (song.json, mix.wav, stems/), `sources/`, `projects/`. |
| `PULSEBOX_WASM` | `<pkg>/wasm/pulse_engine.wasm` | Engine module to use. |
| `PULSEBOX_MCP_TOKEN` | – | Bearer token for `--http`. |
| `PULSEBOX_MCP_PORT` | 47801 | HTTP port (or `--port`). |
| `PULSEBOX_LINK` | 1 | `0` disables the live link (or `--no-link`). |
| `PULSEBOX_LINK_PORT` | 47800 | PCP WebSocket port (`ws://127.0.0.1:47800/pcp`). |
| `PULSEBOX_LINK_TOKEN` | – | Pairing token the app must send in `hello`. |
| `PULSEBOX_LINK_TIMEOUT_MS` | 5000 | Timeout for requests to the app. |
| `PULSEBOX_LOG` | info | `debug`/`info`/`warn`/`error`/`silent` — always stderr. |

## Live link (Pulse Control Protocol)

The server listens on `ws://127.0.0.1:47800/pcp`; the app connects as client (Settings → **Agent
Link**), sends `hello {app:"pulsebox", version, schemaVersion:2, platform, token?}` and then answers
JSON-RPC requests (`session.getState`, `tables.get`, `project.get`, `pattern.get`, `pattern.put`,
`pattern.select`, `transport.play/stop`, `notes.play`, `part.select`) and sends `state.changed` /
`project.changed` notifications. Origins other than `http(s)://localhost|127.0.0.1` are rejected,
messages are limited to 8 MB, a new app connection replaces the old one, requests time out after 5 s.
Backend selection is automatic per call: **live** while an app is connected, else **headless**
(`pulsebox_status` tells which). Only one server process can own port 47800; a second instance runs
headless-only and says so in `pulsebox_status`.

## Tools

| Tool | What it does |
|---|---|
| `pulsebox_status` | mode (live/headless), app, current pattern, transport, workspace, engine |
| `list_sounds` | oscillators (with category), filters, modulations, insert FX (+ edit meaning), master FX (+ X/Y meaning), grooves, arp patterns, scales, chord sets |
| `list_patterns` | used slots with name, BPM, bars, used parts |
| `get_pattern` | compact text view (grids, note names, sounds in plain units) + optional raw JSON |
| `create_pattern` / `update_pattern` | pattern settings: name, bpm, bars, beat, swing, key/scale, groove, MFX (+ on/X/Y), level, chain |
| `set_part_sound` | sound/filter/modulation/insert FX **by name** (fuzzy, with suggestions) + params in plain units (`"800Hz"`, `"250ms"`, `"-6dB"`, `"L30"`) |
| `write_steps` | grids (`"x...x...x...x..."`, `X` loud, `o` soft, `-` tie) or token grids (`"A1 . C2^ - E2_"`) or step lists |
| `write_chords` | `"Am7 \| Fmaj7 \| C \| G"`, roman numerals, slash chords, rhythm grid, optional bassline |
| `write_motion` | per-step automation (points or curves linear/exp/log/sine/triangle/square/random), MFX X/Y/on |
| `copy_pattern`, `clear_part`, `delete_pattern`, `init_pattern` | utilities (destructive ones are annotated) |
| `play`, `stop`, `play_notes` | live only (headless: error pointing to `render_audio`) |
| `render_audio` | offline render → WAV + analysis (LUFS, peak/true peak, clipping, RMS/bar, spectrum low/mid/high + centroid, onsets/steps, stereo) + resource link; solo/mute |
| `analyze_pattern` | symbolic analysis: density, range, out-of-scale notes, chords on mono parts, clashes |
| `export_project` / `import_project` | `.pulse` files inside the workspace |
| `link_app` | how to connect the app, link status |
| `set_fx_slots` | FX slots 1..8: count, per-slot type/P1/P2/on/input (chain from a lower slot), per-part target slot |
| `arrange_song`, `list_songs`, `get_song` | songs as block playlists (pattern × repeats, mute/solo, transpose, tempo, label, filter sweep) → app song model + `songs/<song>/song.json` |
| `render_song` | whole song in one engine pass → `songs/<song>/mix.wav` + per-section LUFS/peak/balance + warnings |
| `render_stems` | dry stem per part + MFX return, sample-aligned, `stems/manifest.json` (format: [docs/MCP.md](../../docs/MCP.md#stem-manifest)) |
| `mix_check` | per-part solo loudness vs mix, buried key parts, kick/bass overlap, clipping, suggestions |
| `load_sample` | workspace audio file → sample slot + part (audible in headless renders) |

All inputs are strict: unknown fields fail with "did you mean …".

Resources: `pulsebox://project`, `pulsebox://patterns/{index}`, `pulsebox://tables`,
`pulsebox://renders/{id}.wav` (audio/wav), `pulsebox://guide` (composition guide: notation, units,
genre recipes, mixing, iteration). Prompts: `compose_pattern`, `remix_pattern`, `sound_design`.

Conventions: MIDI 60 = **C4** (as in the app), steps 0-based (bar 2 = step 16), bars 1..4, pattern
slots 0..249. Engine table names are read from the engine at runtime, never hardcoded.

## Package layout

```
src/index.ts            CLI: stdio (default) / --http
src/context.ts          shared state, backend selection, render store
src/domain/             model.ts (THE schema-v3 model incl. songs/FX slots and the v2 migration, 1:1 with the Dart app), constants, music
                        (notes/scales/chords), grid, chords, motion, params (plain units), tables
                        (fuzzy resolution), describe (text view, analysis)
src/engine/             wasm.ts (WASI stubs, Engine), render.ts (push like the app + offline render)
src/audio/              analysis.ts (pure TS DSP), wav.ts
src/backends/           workspace (path safety, atomic writes), headless, live (PCP server)
src/mcp/                server factory, tools, ops, resources, prompts, errors, guide.md
test/                   node:test suites + agent_session.ts (demo)
examples/               output of `npm run demo` / `npm run demo:studio` (git-ignored)
```

## Limitations

- User samples live in the app; sample/audio-in parts render silent headless (reported by `render_audio`).
- Live mode can't replace the whole project (`import_project` needs `into`); renders are always headless.
- The touch-pad MFX state is performance data; "constant MFX on" is stored as MFX motion at step 0.
- Analysis is an approximation (LUFS gating simplified, onset detection by spectral flux).
