// MCP prompts: compose_pattern, remix_pattern, sound_design.
import * as z from 'zod/v4';
import type { McpServer } from '@modelcontextprotocol/server';

const msg = (text: string) => ({ messages: [{ role: 'user' as const, content: { type: 'text' as const, text } }] });

const WORKFLOW = `Workflow: 1) pulsebox_status (mode, current pattern). 2) Read pulsebox://guide if you have not yet. 3) create_pattern (name, bpm, bars, key, swing, mfx). 4) set_part_sound for the parts you use (names via list_sounds; plain units). 5) write_steps for drums (grids), write_chords for harmony (+ bassPart), write_steps token grids for bass/lead. 6) write_motion for movement (filter sweeps, MFX). 7) analyze_pattern (scale/clash check). 8) render_audio and read the analysis; fix levels/EQ issues it reports; render again until the hints are clean. In live mode, also call play so the user hears it. For a whole track: copy_pattern variations, arrange_song (intro/drop/break/outro blocks), render_song, mix_check, render_stems.`;

export function registerPrompts(server: McpServer) {
  server.registerPrompt('compose_pattern', {
    title: 'Compose a pattern',
    description: 'Step-by-step instructions to compose a new pattern in a given style with the Pulsebox tools.',
    argsSchema: z.object({
      style: z.string().describe('Genre / mood, e.g. "deep house", "dark techno", "boom bap", "liquid dnb", "ambient"'),
      bpm: z.string().optional().describe('Tempo (default: typical for the style)'),
      key: z.string().optional().describe('Key, e.g. "A minor"'),
    }),
  }, ({ style, bpm, key }) => msg(
    `Compose a new Pulsebox pattern in the style "${style}"${bpm ? ` at ${bpm} BPM` : ''}${key ? ` in ${key}` : ''}.\n` +
    `Use the genre recipe from pulsebox://guide as a starting point but make it musical and specific: a drum groove with accents and variation in the last bar, a bassline that locks with the kick, harmony (chords or pad) and one hook element. Use 2-4 bars.\n${WORKFLOW}\n` +
    'Finish with a short description of what you made (parts, sounds, key, tempo) and the render analysis summary.',
  ));

  server.registerPrompt('remix_pattern', {
    title: 'Remix a pattern',
    description: 'Creates a variation of an existing pattern in a new slot, pushed in a given direction.',
    argsSchema: z.object({
      index: z.string().describe('Source pattern slot (0..249)'),
      direction: z.string().describe('e.g. "darker", "more energy for a drop", "half-time", "stripped breakdown", "add swing"'),
    }),
  }, ({ index, direction }) => msg(
    `Remix pattern #${index} in the direction "${direction}".\n` +
    `1) get_pattern {pattern:${index}} and render_audio it to get a reference analysis. 2) copy_pattern to the first free slot (name it after the direction) and work only on the copy. ` +
    '3) Change 3-5 things that serve the direction (e.g. drums density/accents, swing/groove, filter cutoffs and motion, chord voicing or rhythm, master effect, tempo within ±10 %). 4) analyze_pattern and render_audio the copy; compare loudness, spectral balance and onset density with the reference and explain the difference in musical terms.',
  ));

  server.registerPrompt('sound_design', {
    title: 'Design a sound',
    description: 'Guides shaping one part\'s sound to match a description using set_part_sound and render analysis.',
    argsSchema: z.object({
      part: z.string().describe('Part name or index, e.g. "bass", "lead", "12"'),
      description: z.string().describe('Target sound, e.g. "warm round sub with a little growl", "plucky bright arp", "airy evolving pad"'),
    }),
  }, ({ part, description }) => msg(
    `Design the sound of part "${part}" to match: "${description}".\n` +
    '1) list_sounds {category:"osc"} and pick the closest oscillator; choose a filter (list_sounds {category:"filter"}). 2) set_part_sound with plain-unit params: cutoff (Hz), resonance, egInt (filter envelope), attack/decay (ms), oscEdit (timbre), voiceAssign, glide, insertFx + ifxEdit, mfxSend. ' +
    '3) Make sure the part has a few test steps (write_steps) in its typical register. 4) render_audio with solo:[part] and check spectral balance/centroid (dark < ~800 Hz centroid, bright > ~2.5 kHz), loudness and peak; iterate 2-3 times. 5) Optionally add movement with write_motion (cutoff or oscEdit). Report the final settings in plain units.',
  ));
}
