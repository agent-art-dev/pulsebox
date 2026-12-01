// JSON produced by the server validates against the app's schema v3
// (docs/schema/pulse_project.v3.schema.json), the app's v3 example files
// round-trip losslessly through the model, and v2 files are migrated.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { Ajv2020 } from 'ajv/dist/2020.js';
import { REPO, startStdio, ok, engineAvailable } from './helpers.js';
import { projectFromJson, projectToJson, patternFromFileJson, patternFileJson, makePattern, makeProject, makeStep, patternToJson, makeSong, makePosition } from '../src/domain/model.js';
import { factoryProject } from '../src/backends/headless.js';
import { resolvePatternTables } from '../src/engine/render.js';
import { engineTables } from '../src/engine/wasm.js';
import { PART_PARAM_BY_NAME } from '../src/domain/constants.js';

const DIR = path.join(REPO, 'docs/schema');
const SCHEMA = path.join(DIR, 'pulse_project.v3.schema.json');
const SCHEMA_V2 = path.join(DIR, 'pulse_project.v2.schema.json');
const present = fs.existsSync(SCHEMA);
const skip = present ? {} : { skip: 'docs/schema/pulse_project.v3.schema.json not available yet' };

function validators(file = SCHEMA) {
  const schema = JSON.parse(fs.readFileSync(file, 'utf8'));
  const ajv = new Ajv2020({ allErrors: true, strict: false });
  const project = ajv.compile(schema);
  const patternFile = ajv.compile({ $ref: `${schema.$id}#/$defs/PatternFile` });
  return { project, patternFile };
}
const errs = (v: { errors?: unknown }) => JSON.stringify(v.errors?.valueOf(), null, 1)?.slice(0, 2000);

/**
 * Every leaf value of `src` must appear at the same path in `out`, except
 * part params equal to their default (the app omits those when writing).
 */
function assertSubset(src: unknown, out: unknown, at = ''): void {
  if (src !== null && typeof src === 'object') {
    assert.ok(out !== null && typeof out === 'object', `${at}: missing in output`);
    for (const [k, v] of Object.entries(src as Record<string, unknown>)) {
      const o = (out as Record<string, unknown>)[k];
      if (o === undefined && /\.p$/.test(at) && typeof v === 'number' && PART_PARAM_BY_NAME[k]?.def === v) continue;
      assertSubset(v, o, `${at}.${k}`);
    }
    return;
  }
  assert.deepEqual(out, src, `${at}: value changed`);
}

test('v3 example files load, round-trip losslessly and validate', skip, () => {
  const { project, patternFile } = validators();
  const ep = JSON.parse(fs.readFileSync(path.join(DIR, 'example_project.v3.json'), 'utf8'));
  assert.ok(project(ep), 'example project validates: ' + errs(project));
  const pr = projectFromJson(ep);
  assert.equal(pr.patterns[0]!.name, 'DEEP HOUSE');
  assert.equal(pr.patterns[1]!.name, 'MINIMAL');
  assert.equal(pr.patterns[2], null);
  assert.equal(pr.samples.length, 1);
  assert.equal(pr.songs[0]!.name, 'DEMO');
  assert.equal(pr.patterns[0]!.fx.length, 3);
  const out = projectToJson(pr);
  assertSubset(ep, out);                                    // nothing from the file is lost
  assert.deepEqual(projectToJson(projectFromJson(JSON.parse(JSON.stringify(out)))), out); // normalised form is stable
  assert.ok(project(out), 'normalised output validates: ' + errs(project));

  const pf = JSON.parse(fs.readFileSync(path.join(DIR, 'example_pattern.v3.json'), 'utf8'));
  assert.ok(patternFile(pf), 'example pattern validates: ' + errs(patternFile));
  const pat = patternFromFileJson(pf);
  assert.equal(pat.lengthBars, 2);
  const pout = patternFileJson(pat);
  assertSubset(pf, pout);
  assert.deepEqual(patternFileJson(patternFromFileJson(JSON.parse(JSON.stringify(pout)))), pout);
  assert.ok(patternFile(pout), errs(patternFile));
});

test('v2 example files are migrated (MigrationV2) and written as valid v3', { skip: !present || !fs.existsSync(SCHEMA_V2) }, () => {
  const v2 = validators(SCHEMA_V2);
  const { project, patternFile } = validators();
  const ep = JSON.parse(fs.readFileSync(path.join(DIR, 'example_project.v2.json'), 'utf8'));
  assert.ok(v2.project(ep), 'v2 example validates against v2: ' + errs(v2.project));
  const pr = projectFromJson(ep);
  // same expectations as app/test/schema_examples_test.dart
  assert.equal(pr.patterns[0]!.name, 'DEEP HOUSE');
  assert.equal(pr.patterns[1]!.name, 'MINIMAL');
  assert.equal(pr.patterns[2], null);
  assert.equal(pr.patternSets[0][1], 1);
  assert.equal(pr.samples.length, 1);
  assert.equal(pr.patterns[0]!.parts[13].motion.cutoff![20], 0.78);
  assert.equal(pr.patterns[0]!.fx.length, 3);
  assert.equal(pr.patterns[0]!.parts[0].params[38], 1, 'kick part kind = drum');
  const out = projectToJson(pr) as any;
  const pats = out.patterns as any[];
  assert.equal(out.schemaVersion, 3);
  assert.ok(project(out), 'migrated output validates against v3: ' + errs(project));
  assert.deepEqual(projectToJson(projectFromJson(JSON.parse(JSON.stringify(out)))), out);
  // ties became gate 1.0, other gates <= 0.99
  for (const p of pats.filter(Boolean)) for (const part of p.parts as any[]) for (const st of Object.values(part.steps ?? {}) as any[]) {
    assert.equal(st.t, undefined);
    assert.ok(st.g <= 1);
  }
  const pf = JSON.parse(fs.readFileSync(path.join(DIR, 'example_pattern.v2.json'), 'utf8'));
  const pat = patternFromFileJson(pf);
  assert.equal(pat.lengthBars, 2);
  assert.deepEqual(pat.parts[10].steps[2]!.notes, [33]);
  assert.equal(pat.fx[0].motion.on[28], true);
  assert.ok(patternFile(patternFileJson(pat)), errs(patternFile));
});

test('model output validates (factory, INIT, edited, resolved)', skip, () => {
  const { project, patternFile } = validators();
  const pr = factoryProject();
  const p = makePattern({ name: 'X', lengthBars: 4, key: 3, scale: 'dorian', chainTo: 5 });
  p.parts[10].steps[0] = makeStep([33, 45, 52, 57], 0.9, 1, true);
  p.parts[10].motion.cutoff = Array.from({ length: 128 }, (_, i) => (i % 4 ? null : i / 127));
  p.fx[0].motion.on[0] = true; p.fx[0].motion.x[0] = 0.4; p.fx[0].motion.y[3] = 0.2;
  p.fx.push({ ...p.fx[1], input: 1 });
  pr.songs[0] = makeSong({ name: 'S', positions: [makePosition({ pattern: 0 }), makePosition({ pattern: 0, repeat: true }), makePosition({ pattern: 7, noteOffset: 3, mutes: 5 })], events: [[2, 0, 'param', 10, 7, 0.5]] });
  pr.patterns[7] = engineAvailable().ok ? resolvePatternTables(p, engineTables()) : p;
  const j = projectToJson(pr);
  assert.ok(project(j), errs(project));
  assert.ok(project(projectToJson(makeProject())), errs(project));
  assert.ok(patternFile(patternFileJson(p)), errs(patternFile));
  void patternToJson;
});

test('files written by the server through MCP tools validate', skip, async () => {
  const { project, patternFile } = validators();
  const s = await startStdio();
  try {
    await ok(s.client, 'create_pattern', { name: 'Schema', bpm: 110, bars: 2, key: 'D dorian', mfx: 'delay', mfxOn: true, groove: 'funk' });
    await ok(s.client, 'set_part_sound', { part: 'bass', sound: 'pulse', filter: 'lpf 12', modulation: 'lfo tri > cutoff', insertFx: 'distortion', params: { cutoff: '600Hz', modDepth: 0.3, level: '-3dB', pan: 'L10' } });
    await ok(s.client, 'write_steps', { part: 'kick', grid: 'X..x..x...x.o...' });
    await ok(s.client, 'write_steps', { part: 'bass', grid: 'D2 - . F2 A2^ . C3 . | D2 - - - . . G1 .' });
    await ok(s.client, 'write_chords', { progression: 'Dm7 G7 | Cmaj7 %', rhythm: 'x.x.' , bassPart: 'pluck' });
    await ok(s.client, 'write_motion', { target: 'chord', param: 'cutoff', curve: { from: 0.2, to: 0.8, shape: 'triangle', cycles: 2 } });
    await ok(s.client, 'write_motion', { target: 'mfx', param: 'x', curve: { from: 0, to: 1, shape: 'linear', start: 0, end: 31 } });
    await ok(s.client, 'export_project', { file: 'out/p.pulse' });
    await ok(s.client, 'export_project', { file: 'out/pat.pulse', pattern: 1 });
    for (const f of ['project.pulse', 'out/p.pulse']) {
      const j = JSON.parse(fs.readFileSync(path.join(s.workspace, f), 'utf8'));
      assert.ok(project(j), `${f}: ${errs(project)}`);
    }
    const pf = JSON.parse(fs.readFileSync(path.join(s.workspace, 'out/pat.pulse'), 'utf8'));
    assert.ok(patternFile(pf), errs(patternFile));
  } finally { await s.close(); }
});
