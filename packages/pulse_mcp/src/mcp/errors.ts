// Maps domain errors to isError tool results with actionable hints.
import { NoteParseError } from '../domain/music.js';
import { GridParseError } from '../domain/grid.js';
import { NameResolutionError } from '../domain/tables.js';
import { ParamValueError } from '../domain/params.js';
import { PartRefError } from '../domain/describe.js';
import { ProjectFormatError } from '../domain/model.js';
import { PathSafetyError } from '../backends/workspace.js';
import { BackendError } from '../backends/backend.js';
import { EngineUnavailableError } from '../engine/wasm.js';
import { log } from '../log.js';

export class ToolInputError extends Error {
  constructor(message: string, public hint?: string) { super(message); }
}

export interface ToolErrorResult { [k: string]: unknown; content: { type: 'text'; text: string }[]; isError: true }

export function toolError(e: unknown): ToolErrorResult {
  let msg = e instanceof Error ? e.message : String(e);
  let hint: string | undefined;
  if (e instanceof NameResolutionError) hint = `call list_sounds (category "${e.table}") to see valid names`;
  else if (e instanceof NoteParseError || e instanceof GridParseError) hint = 'see pulsebox://guide for the notation (notes like "C4" = MIDI 60; grids like "x...x...")';
  else if (e instanceof ParamValueError) hint = 'parameters accept plain units, e.g. cutoff "800Hz", decay "250ms", level "-6dB", pan "L30"';
  else if (e instanceof PartRefError) hint = 'call get_pattern to see the part names';
  else if (e instanceof PathSafetyError) hint = 'use a relative path such as "exports/song.pulse"';
  else if (e instanceof ProjectFormatError) hint = 'the file must be a Pulsebox .pulse JSON file (schemaVersion 2)';
  else if (e instanceof EngineUnavailableError) hint = 'rebuild the engine (packages/pulse_engine/web_build/build_wasm.sh) and run "npm run build" in packages/pulse_mcp, or set PULSEBOX_WASM';
  else if (e instanceof BackendError || e instanceof ToolInputError) hint = e.hint;
  else { log.error(`unexpected tool error: ${(e as Error)?.stack ?? msg}`); msg = `internal error: ${msg}`; }
  return { content: [{ type: 'text', text: `Error: ${msg}${hint ? `\nHint: ${hint}` : ''}` }], isError: true };
}
