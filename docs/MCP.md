# Pulsebox MCP – Architektur (ADR-003)

Ziel: Claude Code und andere Agenten können mit Pulsebox Musik bauen: Patterns
anlegen, Sounds wählen, Steps/Akkorde/Motion schreiben, abspielen, rendern – und
das Ergebnis „hören“ (über Audio-Analyse, da Agenten nicht hören können).

## Evaluierte Optionen

| Option | Beschreibung | Bewertung |
|---|---|---|
| A. MCP-Server headless | Eigener Prozess, eigene Engine, arbeitet auf Projektdateien, rendert WAV | + läuft ohne App, CI/Batch-fähig, deterministisch; − kein Live-Hören, keine UI |
| B. MCP im App-Prozess | App selbst ist MCP-Server | − Web-App kann keinen Server öffnen; Flutter-Lifecycle; nur solange App offen |
| C. MCP-Server steuert laufende App | Server ↔ App über lokalen WebSocket | + Mensch hört & sieht Änderungen live, Undo in der App; − App muss laufen |
| **D. Hybrid A + C (gewählt)** | Ein MCP-Server mit zwei Backends: **headless** (immer verfügbar) und **live** (wenn die App verbunden ist) | beste Agenten-Ergonomie; gleiche Tools in beiden Modi |

## Gewählter Stack
- **TypeScript / Node ≥ 22**, `@modelcontextprotocol/server` **2.x** (SDK v2, Spec 2026-07-28), `zod` v4, `ws`.
- Transports: **stdio** (Claude Code, Claude Desktop, die meisten Agent-Hosts) und **Streamable HTTP** auf `127.0.0.1:47801/mcp` (andere Agenten / mehrere Clients; optional Bearer-Token).
- **Headless-Engine = dieselbe WebAssembly-Engine** wie im Browser (`app/web/pulse/pulse_engine.wasm`), direkt in Node instanziiert → bitgleicher Klang, keine native Kompilierung, plattformunabhängig.
- Paket: `packages/pulse_mcp/` (bin `pulsebox-mcp`).

```
 Claude Code / Agent ──stdio|HTTP──► pulsebox-mcp (Node)
                                      ├─ Domain-Layer (TS): Projekt-Schema v3 (liest v2), Notennamen, Step-Grids, Namensauflösung
                                      ├─ Headless-Backend: Projektdatei + WASM-Engine (Offline-Render, Analyse)
                                      └─ Live-Backend: PCP-WebSocket-Server 127.0.0.1:47800
                                                 ▲ JSON-RPC 2.0
                                      Pulsebox-App (Web/nativ) „Agent Link“ (Client)
```

## Quelle der Wahrheit
- **Live-Modus** (App verbunden): die App. Der MCP-Server liest/schreibt Patterns über PCP; Änderungen erscheinen sofort in der UI, sind hörbar und per Undo rückgängig machbar.
- **Headless-Modus**: Projektdatei `<workspace>/project.pulse` (gleiches JSON-Schema v3 wie die App inkl. `"fxRouting":"slots"` und Songs, siehe `docs/schema/pulse_project.v3.schema.json`; v2-Dateien werden beim Lesen wie in der App migriert, geschrieben wird immer v3). `import_project`/`export_project` tauschen Dateien mit der App aus.
- Rendern/Analysieren geschieht immer headless im MCP-Server (WASM-Engine **ABI 3**; im Live-Modus mit dem aus der App gelesenen Pattern). Samples: Dateien aus dem Workspace (`load_sample`, `audioKey: "studio:<pfad>"`) werden in Headless-Renders geladen; Samples aus dem Sample-Store der App sind headless nicht verfügbar (still, wird gemeldet). ROM-Wellen (Drum ROM / ROM Synth) werden einmal pro Prozess mit `pe_rom_render` erzeugt und geladen.

## Pulse Control Protocol (PCP) – App ↔ MCP-Server
WebSocket `ws://127.0.0.1:47800/pcp`, JSON-RPC 2.0, **Server = MCP-Prozess, Client = App**
(Web-Apps können keine Server öffnen). Sicherheit: Bind nur auf 127.0.0.1, Origin-Check
(nur `http(s)://localhost:*`, `http(s)://127.0.0.1:*` oder kein Origin für native Clients),
optionaler Pairing-Token (`PULSEBOX_LINK_TOKEN`), max. Nachrichtengröße 8 MB, eine aktive App-Verbindung
(neue ersetzt alte).

1. App → Server: `hello {app:"pulsebox", version, schemaVersion:3, platform, token?}` → `{server, version, ok}`
   (v3-Apps senden `schemaVersion:3`; Pattern-/Song-JSON folgt `docs/schema/pulse_project.v3.schema.json`.
   Ein Server, der noch v2 spricht, kann bei `pattern.put` `schemaVersion:2` mitsenden – die App migriert dann. pulsebox-mcp sendet v3 mit `schemaVersion:3`, akzeptiert im `hello` 3 (und 2: dann werden gelesene Patterns migriert, Songs sind nicht verfügbar) und nutzt `song.get`/`song.put`/`song.select` für `arrange_song`/`get_song`.)
2. Server → App (Requests, App antwortet):
   | Methode | Params | Result |
   |---|---|---|
   | `session.getState` | – | `{playing, patternIndex, step, bpm, selectedPart, schemaVersion, playingPatternIndex, queuedPatternIndex, recording, patternName, paused, songIndex, songPlaying, songPosition}` |
   | `tables.get` | – | Engine-Tabellen (wie `EngineTables`) |
   | `project.get` | – | komplettes Projekt-JSON (ohne Sample-Audio) |
   | `pattern.get` | `{index}` | Pattern-JSON |
   | `pattern.put` | `{index, pattern, select?:bool, commit?:"now"\|"loopEnd", undoLabel?:string, schemaVersion?:2\|3}` | `{ok}` – ersetzt Pattern als ein Undo-Schritt (v2-JSON wird mit `schemaVersion:2` migriert; −32000 bei Memory Protect) |
   | `pattern.select` | `{index, commit?}` | `{ok}` |
   | `transport.play` / `transport.stop` | – | `{ok}` |
   | `notes.play` | `{part, notes:[midi], velocity, durationMs}` | `{ok}` |
   | `part.select` | `{part}` | `{ok}` |
   | `transport.pause` / `transport.resume` (v3) | – | `{ok, paused}` / `{ok, playing}` |
   | `song.get` (v3) | `{index?}` (Default: ausgewählter Song) | `{index, song, summary:"A01 x2, A02(+5)", seconds}` |
   | `song.put` (v3) | `{index, song, undoLabel?}` (`song` = `$defs/Song`, ≤ 256 Positionen, ≤ 20 000 Events) | `{ok, index, positions, events, undoLabel}` – ein Undo-Schritt (−32000 bei Memory Protect) |
   | `song.select` (v3) | `{index, play?:bool, from?:position}` | `{ok, index, playing}` |
3. App → Server Notifications: `state.changed {playing, patternIndex, step}` (≤ 10 Hz, nur bei Änderung), `project.changed {patternIndex}` (Benutzer hat editiert).
Fehler: JSON-RPC-Fehlercodes (−32601 unbekannt, −32602 ungültig, −32000 App-Zustand).
Timeout serverseitig 5 s.

## MCP-Oberfläche

### Tools (alle mit `title`, Beschreibung mit Beispielen, Zod-Input- und Output-Schema, `annotations`)

**Strenge Eingaben:** Alle Input-Objekte (auch verschachtelte) sind strikt (`additionalProperties: false`); ein unbekanntes Feld ist ein Fehler mit Vorschlag, z. B. `unknown field 'index' — did you mean 'pattern'? (valid fields: …)`.

| Tool | Zweck | Hinweise |
|---|---|---|
| `pulsebox_status` | Modus (live/headless), App verbunden?, aktuelles Pattern, Transport, Workspace | readOnly |
| `list_sounds` | Oszillatoren (mit Kategorie), Filter, Modulation, IFX, MFX (mit X/Y-Bedeutung), Grooves, Arp, Skalen, Akkord-Sets | readOnly |
| `list_patterns` | Index, Name, BPM, Länge, belegte Parts | readOnly |
| `get_pattern` | kompakte, agentenlesbare Darstellung (Step-Grids als Strings, Noten als Namen) + optional raw JSON | readOnly |
| `create_pattern` | Name, BPM, Takte, Beat, Swing, Key, Scale, Groove, MFX; optional Basis-Kit | |
| `update_pattern` | Pattern-Felder ändern | |
| `set_part_sound` | Sound eines Parts per **Namen** (fuzzy: `"kick punch"`, `"lpf 24"`) + Parameter in Klartext-Einheiten | |
| `write_steps` | Grid-Notation pro Part, z. B. `"x...x...x...x..."` (Velocity: `X`=laut, `x`=normal, `o`=leise, `.`=aus, `-`=Tie) **oder** Liste `{step, notes:["C3","Eb3"], velocity, gate}` (Gate in Steps, ≥ 1 = gehalten/legato); Takte 1–8, Steps 0–127 | |
| `write_chords` | Akkordfolge `"Am7 | F | C | G"` → Steps/Noten eines Poly-Parts | |
| `write_motion` | Motion-Sequenz: Punkte oder Kurve `{from, to, shape: linear\|exp\|sine\|random, steps}` für einen Parameter; FX-Motion (`target:"mfx"`, `fxSlot` 1–8) | |
| `copy_pattern`, `clear_part` | Utility | `clear_part` destructiveHint |
| `delete_pattern` / `init_pattern` | | destructiveHint |
| `play` / `stop` | Live: App spielt; headless: Fehler mit Hinweis auf `render_audio` | |
| `play_notes` | Live: Noten auf Part vorhören | |
| `render_audio` | Offline-Render (Pattern × Loops) → WAV im Workspace + **Analyse** (Peak, RMS/Takt, Lautheit≈LUFS, Clipping, Spektral-Balance low/mid/high, Onset-Dichte, Stereo-Breite) + Resource-Link | |
| `analyze_pattern` | musikalische Analyse: Dichte je Part, Noten außerhalb der Skala, Range, Kollisionen | readOnly |
| `export_project` / `import_project` | `.pulse`-Datei im Workspace | import destructiveHint |
| `link_app` | zeigt Anleitung/Status für den Live-Link | readOnly |
| `set_fx_slots` | FX-Slots 1–8 des Patterns: Anzahl, pro Slot Typ/P1/P2/On/Input (`"parts"` oder niedrigerer Slot k), pro Part Ziel-Slot oder `"off"` | Entfernen schaltet speisende Parts auf FX off |
| `arrange_song` | Song (Slot 0–63) aus Blöcken `{pattern, repeats, mute?, solo?, transpose?, bpm?, label?, filter?:{part\|"master", from, to}}` → App-Songmodell (Positionen mit `repeat`, `"blocks":true`, Filter-Fahrt als `param`-Events) + `songs/<song>/song.json` | |
| `list_songs` / `get_song` | Songs, Blöcke, Labels, Zeiten | readOnly |
| `render_song` | ganzer Song in einem Engine-Durchlauf (Pending-Pattern + Commit am Loop-Ende, Tails, Mutes/Transpose/Events je Position) → `songs/<song>/mix.wav` + Analyse gesamt und je Abschnitt (LUFS, Peak, low/mid/high) + Warnungen | |
| `render_stems` | ein Stem je spielendem Part (trocken, Insert-FX inkl.) + MFX-Return-Stem (`role:"fx-return"`, = Mix − alle trockenen Parts), gleiche Länge, `stems/manifest.json` (Format: Abschnitt „Stem manifest“ unten); Restfehler Σ Stems − Mix wird gemeldet | |
| `mix_check` | Solo-LUFS/Peak je Part relativ zum Mix (Pattern oder Song), Key-Parts > ~15 LU unter der Kick, Kick/Bass-Überlappung < 150 Hz, Clipping, stumme Parts, konkrete Vorschläge | readOnly |
| `load_sample` | Audiodatei aus dem Workspace (wav/aiff nativ, flac/mp3/ogg/m4a via ffmpeg) → Sample-Slot + Part-Oszillator „User Sample“; Referenz im Projekt (`samples[].audioKey = "studio:<pfad>"`) | nur headless |

### Resources
`pulsebox://project` (Schema v3), `pulsebox://patterns/{index}` (Template, 0–255), `pulsebox://tables`,
`pulsebox://renders/{id}.wav` (audio/wav), `pulsebox://guide` (Kompositions-Leitfaden für Agenten:
Notation, Parameterbedeutungen, Genre-Rezepte).

### Prompts
`compose_pattern {style, bpm?, key?}`, `remix_pattern {index, direction}`, `sound_design {part, description}`.

## Workspace

All file access of the server is confined to one workspace directory: `PULSEBOX_STUDIO`
(alias `PULSEBOX_WORKSPACE`, default `~/Music/PulseboxStudio`). Paths in tool inputs and outputs are
**relative to that directory**.

```
<workspace>/
  project.pulse       headless project (schema v3)
  sources/            your own audio files (load_sample), e.g. sources/my-vocal.wav
  songs/<song>/       one song (arrange_song / render_song / render_stems)
    song.json         arrangement
    mix.wav           full render (render_song)
    stems/<nn>_<part>.wav   one stem per part, equal length, sample-aligned from 0
    stems/manifest.json     stem manifest (below)
  renders/            single renders (render_audio)
  projects/           .pulse exports
```

### Stem manifest

`songs/<song>/stems/manifest.json`:

```json
{
  "version": 1,
  "song": "my-song",
  "sampleRate": 48000,
  "bpm": 140,
  "key": "E minor",
  "bars": 32,
  "lengthSamples": 2742857,
  "sections": [{ "name": "intro", "startBar": 0, "bars": 8 }],
  "stems": [
    { "file": "stems/00_kick.wav", "part": 0, "name": "KICK", "role": "kick",
      "lufs": -12.7, "peakDbfs": -1.2, "fxSend": false }
  ]
}
```

`role` ∈ kick, snare, clap, hats, perc, cymbal, bass, lead, pad, chord, pluck, vocal, fx, other.
Stems include insert FX but **no master-FX reverb/delay**; the master-FX return is a separate stem with
`role: "fx-return"` (name "MFX"). The sum of all stems ≈ `mix.wav` before the master limiter.

## Sicherheit & Robustheit
- Dateizugriffe nur innerhalb des Workspace-Verzeichnisses (`PULSEBOX_STUDIO`, Default `~/Music/PulseboxStudio`; `PULSEBOX_WORKSPACE` bleibt als Alias gültig; Layout siehe Abschnitt „Workspace“); Pfad-Traversal wird abgewiesen.
- HTTP nur `127.0.0.1`, Origin-Validierung (DNS-Rebinding-Schutz), optional Bearer-Token.
- Alle Eingaben Zod-validiert; Fehler als `isError`-Tool-Ergebnis mit konkreter Korrekturanleitung für den Agenten.
- Render-Limits (max. 64 Takte / 10 min Audio) gegen Ressourcen-Missbrauch.
- Logging nur auf stderr (stdio-Transport!).

## Einbindung
```bash
# Claude Code
claude mcp add pulsebox -- node /path/to/pulsebox/packages/pulse_mcp/dist/index.js
# oder Projekt-Datei .mcp.json im Repo-Root (wird mitgeliefert)
# Andere Agenten (HTTP):
node packages/pulse_mcp/dist/index.js --http   # → http://127.0.0.1:47801/mcp
```
In der App: Einstellungen → **Agent Link** einschalten (verbindet zu `ws://127.0.0.1:47800/pcp`).
