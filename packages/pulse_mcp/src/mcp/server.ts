// McpServer factory: the SDK v2 entries (serveStdio / createMcpHandler) call it
// per connection / HTTP request; all instances share one PulseContext.
import { McpServer } from '@modelcontextprotocol/server';
import { SERVER_NAME, SERVER_VERSION, type PulseContext } from '../context.js';
import { registerTools } from './tools.js';
import { registerResources } from './resources.js';
import { registerPrompts } from './prompts.js';

export const INSTRUCTIONS = `Pulsebox is a software groovebox (16 parts, 1-8 bar patterns of 16 steps per bar, 256 pattern slots, 1-8 FX slots per pattern, 64 songs). These tools let you compose patterns and whole songs with it.
Start with pulsebox_status, read pulsebox://guide once (notation, parameter units, genre recipes, songs). Notes: MIDI 60 = C4. Steps are 0-based (bar 2 starts at step 16); bars are 1..8. Inputs are strict: unknown fields are errors.
Drum grids: "x...x...x...x..." (X loud, x normal, o soft, . off, - tie). Sounds and effects are chosen by name (fuzzy) - see list_sounds.
You cannot hear: after changes call render_audio and use its analysis (loudness, spectrum, onsets, hints) to judge and fix the mix. Whole tracks: arrange_song -> render_song (per-section analysis) -> mix_check -> render_stems (stems + manifest for mixing/mastering).
Mode "live" = the user's Pulsebox app is connected and hears every edit (undoable there); "headless" = edits go to the project file in the workspace.`;

export function createServerFactory(ctx: PulseContext) {
  return () => {
    const server = new McpServer({ name: SERVER_NAME, version: SERVER_VERSION, title: 'Pulsebox groovebox', websiteUrl: undefined } as any, { instructions: INSTRUCTIONS } as any);
    registerTools(server, ctx);
    registerResources(server, ctx);
    registerPrompts(server);
    return server;
  };
}
