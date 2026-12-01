// MCP resources: project, patterns/{index} (template), tables, renders/{id}.wav, guide.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { ResourceTemplate, type McpServer } from '@modelcontextprotocol/server';
import type { PulseContext } from '../context.js';
import { RENDER_ID_RE } from '../context.js';
import { patternToJson, projectToJson } from '../domain/model.js';
import { renderPatternText } from '../domain/describe.js';
import { resolvePatternTables } from '../engine/render.js';
import { mfxXYMeaning, ifxEditMeaning } from '../domain/tables.js';
import { OSC_CATEGORIES, FILTER_CATEGORIES } from '../domain/constants.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));

export function guideText(): string {
  for (const p of [path.join(HERE, 'guide.md'), path.resolve(HERE, '../../src/mcp/guide.md')]) {
    if (fs.existsSync(p)) return fs.readFileSync(p, 'utf8');
  }
  return '# Pulsebox guide\n(guide.md missing from the build)';
}

export function registerResources(server: McpServer, ctx: PulseContext) {
  server.registerResource('project', 'pulsebox://project', {
    title: 'Current project (schema v3 JSON)', description: 'The whole project as Pulsebox .pulse JSON (live: read from the app).', mimeType: 'application/json',
  }, async (uri) => ({ contents: [{ uri: uri.href, mimeType: 'application/json', text: JSON.stringify(projectToJson(await ctx.backend().getProject())) }] }));

  server.registerResource('pattern', new ResourceTemplate('pulsebox://patterns/{index}', {
    list: async () => {
      const pr = await ctx.backend().getProject();
      return {
        resources: pr.patterns.map((p, i) => (p ? { uri: `pulsebox://patterns/${i}`, name: `pattern-${i}`, title: `#${i} ${p.name}`, mimeType: 'application/json' } : null)).filter((x): x is NonNullable<typeof x> => !!x),
      };
    },
    complete: { index: async (v) => Array.from({ length: 256 }, (_, i) => String(i)).filter((s) => s.startsWith(v)).slice(0, 20) },
  }), {
    title: 'Pattern', description: 'One pattern: schema-v3 JSON plus a compact text view (index 0..255).', mimeType: 'application/json',
  }, async (uri, vars) => {
    const i = Number(Array.isArray(vars.index) ? vars.index[0] : vars.index);
    if (!Number.isInteger(i) || i < 0 || i > 255) throw new Error(`pattern index must be 0..255, got ${vars.index}`);
    const { tables, source } = await ctx.tables();
    const raw = await ctx.backend().getPattern(i);
    const p = source === 'fallback' ? raw : resolvePatternTables(raw, tables);
    return {
      contents: [
        { uri: uri.href, mimeType: 'application/json', text: JSON.stringify(patternToJson(p)) },
        { uri: `${uri.href}#text`, mimeType: 'text/plain', text: renderPatternText(p, i, tables) },
      ],
    };
  });

  server.registerResource('tables', 'pulsebox://tables', {
    title: 'Engine name tables', description: 'Oscillators, filters, modulations, insert/master effects, grooves, arp patterns (engine is the source of truth).', mimeType: 'application/json',
  }, async (uri) => {
    const { tables, source } = await ctx.tables();
    const out = {
      source,
      osc: tables.osc.map((e) => ({ index: e.index, name: e.name, category: OSC_CATEGORIES[e.category] })),
      filter: tables.filter.map((e) => ({ index: e.index, name: e.name, category: FILTER_CATEGORIES[e.category] })),
      mod: tables.mod.map((e) => e.name),
      ifx: tables.ifx.map((e) => ({ name: e.name, edit: ifxEditMeaning(e.name) })),
      mfx: tables.mfx.map((e) => ({ name: e.name, ...mfxXYMeaning(e.name) })),
      groove: tables.groove.map((e) => e.name),
      arp: tables.arp.map((e) => e.name),
    };
    return { contents: [{ uri: uri.href, mimeType: 'application/json', text: JSON.stringify(out) }] };
  });

  server.registerResource('render', new ResourceTemplate('pulsebox://renders/{id}.wav', {
    list: async () => ({
      resources: [...ctx.renders.values()].sort((a, b) => b.createdAt.localeCompare(a.createdAt)).slice(0, 50)
        .map((r) => ({ uri: `pulsebox://renders/${r.id}.wav`, name: `${r.id}.wav`, mimeType: 'audio/wav', size: r.bytes, description: r.patternName ? `#${r.patternIndex} ${r.patternName}, ${r.seconds} s` : undefined })),
    }),
  }), {
    title: 'Rendered audio', description: 'WAV files produced by render_audio (audio/wav blobs).', mimeType: 'audio/wav',
  }, async (uri, vars) => {
    const id = String(Array.isArray(vars.id) ? vars.id[0] : vars.id);
    if (!RENDER_ID_RE.test(id)) throw new Error('invalid render id');
    const file = path.join(ctx.ws.rendersDir, `${id}.wav`);
    if (!fs.existsSync(file)) throw new Error(`render ${id} not found`);
    return { contents: [{ uri: uri.href, mimeType: 'audio/wav', blob: fs.readFileSync(file).toString('base64') }] };
  });

  server.registerResource('guide', 'pulsebox://guide', {
    title: 'Pulsebox composition guide for agents', description: 'Notation, parameter meanings in plain units, genre recipes, mixing tips, how to iterate with render_audio.', mimeType: 'text/markdown',
  }, async (uri) => ({ contents: [{ uri: uri.href, mimeType: 'text/markdown', text: guideText() }] }));
}

