// Shared helpers for tool registration: strict input objects (unknown fields
// are rejected with a "did you mean" hint instead of being silently stripped),
// annotations, the registration wrapper.

import * as z from 'zod/v4';
import type { McpServer } from '@modelcontextprotocol/server';
import { toolError } from './errors.js';
import { levenshtein } from '../domain/tables.js';

/** Frequent wrong field names agents use -> the field they meant (only suggested when it exists). */
const FIELD_ALIASES: Record<string, string[]> = {
  index: ['pattern', 'song', 'slot', 'part'], patternindex: ['pattern'], pattern_index: ['pattern'], idx: ['pattern', 'index'], patternid: ['pattern'],
  song_index: ['song'], songindex: ['song'], songname: ['song', 'name'], title: ['name'],
  track: ['part'], instrument: ['part'], voice: ['part'], channel: ['part'], parts_: ['parts'],
  tempo: ['bpm'], length: ['bars'], loop: ['loops'], repeat: ['repeats', 'loops'], times: ['repeats', 'loops'], count: ['repeats', 'count'],
  tail: ['tailSeconds'], tailsec: ['tailSeconds'], tail_seconds: ['tailSeconds'], tailms: ['tailSeconds'],
  path: ['file'], filename: ['file'], filepath: ['file'], src: ['file'], source: ['file'],
  muted: ['mute'], mutes: ['mute'], soloed: ['solo'], semitones: ['transpose'], noteoffset: ['transpose'], transposition: ['transpose'],
  blocks_: ['blocks'], sections: ['blocks'], arrangement: ['blocks'],
  slots: ['slots', 'count'], slotcount: ['count'], numslots: ['count'],
  sound: ['sound', 'type'], effect: ['type', 'mfx'], fx: ['type', 'mfx', 'slots'], param1: ['p1'], param2: ['p2'], x: ['p1', 'x', 'mfxX'], y: ['p2', 'y', 'mfxY'],
  enabled: ['on'], active: ['on'], route: ['input'], from_slot: ['input'], gain: ['level'], volume: ['level'],
};

export function unknownKeysMessage(unknown: string[], valid: string[]): string {
  return unknown.map((k) => {
    const lk = k.toLowerCase();
    let best: string | undefined = (FIELD_ALIASES[lk] ?? FIELD_ALIASES[lk.replace(/[^a-z0-9]/g, '')] ?? []).find((c) => valid.includes(c));
    if (!best) {
      let d = Infinity;
      const prefix = (x: string, y: string) => { let i = 0; while (i < x.length && i < y.length && x[i] === y[i]) i++; return i; };
      for (const v of valid) {
        const lv = v.toLowerCase();
        let dist = levenshtein(lk, lv);
        if (lv.startsWith(lk) || lk.startsWith(lv) || prefix(lk, lv) >= Math.min(5, lk.length, lv.length)) dist = Math.min(dist, 1);
        if (dist < d) { d = dist; best = v; }
      }
      if (d > Math.max(2, Math.floor(k.length / 3))) best = undefined;
    }
    return `unknown field '${k}'${best ? ` — did you mean '${best}'?` : ''} (valid fields: ${valid.join(', ') || 'none'})`;
  }).join('; ');
}

/** Strict object: unknown keys are an error with suggestions (also in the advertised JSON schema: additionalProperties false). */
export function S<T extends z.ZodRawShape>(shape: T) {
  const keys = Object.keys(shape);
  return z.strictObject(shape, {
    error: (iss: any) => (iss.code === 'unrecognized_keys' ? unknownKeysMessage(iss.keys ?? [], keys) : undefined),
  });
}

export const loose = <T extends z.ZodRawShape>(shape: T) => z.looseObject(shape);

export const Annot = (o: { ro?: boolean; destructive?: boolean; idem?: boolean; open?: boolean }) => ({
  readOnlyHint: !!o.ro, destructiveHint: !!o.destructive, idempotentHint: !!o.idem, openWorldHint: !!o.open,
});

export type Result = { text: string; data: Record<string, unknown>; extra?: unknown[] };

export function reg<I extends z.ZodObject, O extends z.ZodObject>(
  server: McpServer, name: string,
  cfg: { title: string; description: string; input: I; output: O; annotations: ReturnType<typeof Annot> },
  fn: (args: z.infer<I>) => Promise<Result>,
) {
  (server.registerTool as any)(name, {
    title: cfg.title, description: cfg.description, inputSchema: cfg.input, outputSchema: cfg.output, annotations: { title: cfg.title, ...cfg.annotations },
  }, async (args: z.infer<I>) => {
    try {
      const r = await fn(args);
      return { content: [{ type: 'text', text: r.text }, ...(r.extra ?? [])], structuredContent: r.data };
    } catch (e) {
      return toolError(e);
    }
  });
}
