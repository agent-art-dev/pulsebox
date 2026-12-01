// Schema v3 model (gate in steps, FX slots, songs/blocks, v2 migration),
// strict-input messages, stem roles, audio decoders.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  makeStep, withTie, engineGate, makePattern, patternToJson, patternFromJson, migrateV2Pattern, migrateV2Step, kindFromOscName, makeSong, makePosition,
  songToJson, songFromJson, songBlocks, projectFromJson, projectToJson, makeProject, legacyChainName, loopTicks, playedSteps,
} from '../src/domain/model.js';
import { unknownKeysMessage, S } from '../src/mcp/toolkit.js';
import { inferRole } from '../src/mcp/studio_tools.js';
import { tablesFromNames } from '../src/domain/tables.js';
import { decodeAiff, decodeWav, encodeWav, decodeAudioFile } from '../src/audio/wav.js';
import { slugify } from '../src/backends/workspace.js';

test('steps: gate in steps, tie = gate >= 1 (v3), v2 migration of ties', () => {
  const a = makeStep([60], 0.8, 0.5);
  assert.equal(a.tie, false);
  const t = makeStep([60], 0.8, 0.5, true);
  assert.equal(t.gate, 1);
  assert.equal(t.tie, true);
  const long = makeStep([60], 0.8, 6);
  assert.equal(long.gate, 6);
  assert.equal(engineGate(long), 6);
  assert.equal(engineGate(makeStep([60], 1, 500)), 128);
  assert.equal(withTie(t, false).gate, 0.75);
  assert.equal(withTie(a, true).gate, 1);
  assert.deepEqual(migrateV2Step({ n: [1], v: 1, g: 0.5, t: true }), { n: [1], v: 1, g: 1 });
  assert.deepEqual(migrateV2Step({ n: [1], v: 1, g: 1 }), { n: [1], v: 1, g: 0.99 });
});

test('patterns: 8 bars / 128 steps, lastStep, FX slots with inputs, legacy fxChain view', () => {
  const p = makePattern({ lengthBars: 8, lastStep: 12 });
  assert.equal(p.parts[0].steps.length, 128);
  assert.equal(playedSteps(p), 96);
  assert.equal(loopTicks(p), 96 * 24);
  assert.equal(p.fx.length, 3);
  p.fx[1] = { ...p.fx[1], input: 0 };
  p.fx[2] = { ...p.fx[2], input: 1 };
  const j = patternToJson(p) as any;
  assert.equal(j.fxChain, 'abc');
  assert.equal(j.fxRouting, 'slots');
  assert.equal(j.lastStep, 12);
  p.fx.push({ ...p.fx[1], input: 2 });
  assert.equal(legacyChainName(p.fx.map((f) => f.input)), 'parallel'); // not representable
  const back = patternFromJson(JSON.parse(JSON.stringify(patternToJson(p))));
  assert.deepEqual(back.fx.map((f) => f.input), [-1, 0, 1, 2]);
  // invalid (forward) inputs are dropped
  const bad = patternFromJson({ ...(patternToJson(p) as any), fx: [{ type: 0 }, { type: 0, input: 3 }] });
  assert.deepEqual(bad.fx.map((f) => f.input), [-1, -1]);
  // v3 data without the marker: 3 slots, inputs from fxChain
  const old = patternFromJson({ name: 'x', fxChain: 'a2b', fx: [{ type: 1 }, { type: 2 }, { type: 3 }, { type: 4 }] });
  assert.deepEqual(old.fx.map((f) => f.input), [-1, 0, -1]);
  // v2 pattern: mfx -> fx[0], kinds and accent groups
  const v2 = patternFromJson(migrateV2Pattern({ name: 'v2', mfxType: 3, tables: { mfx: 'Reverb Hall' }, mfxMotion: { '0': [1, 0.2, null] }, parts: [{ name: 'K', tables: { oscType: 'Kick Deep' }, steps: { '0': { n: [60], v: 1, g: 0.5, t: true } } }] } as any));
  assert.equal(v2.fx[0].type, 3);
  assert.equal(v2.fx[0].typeName, 'Reverb Hall');
  assert.equal(v2.fx[0].on, false);
  assert.equal(v2.fx[0].motion.on[0], true);
  assert.equal(v2.parts[0].params[38], 1); // drum
  assert.equal(v2.parts[0].params[33], 1); // accent group drum
  assert.equal(v2.parts[0].steps[0]!.gate, 1);
  assert.equal(kindFromOscName('saw#synth'), 'synth');
  assert.equal(kindFromOscName('Audio In'), 'generic');
  assert.equal(kindFromOscName('cowbell|conga|perc#perc'), 'drum');
});

test('songs: positions grouped into blocks, JSON with "blocks": true, legacy grouping, events', () => {
  const s = makeSong({ name: 'A very long song name', positions: [makePosition({ pattern: 1 }), makePosition({ pattern: 1, repeat: true }), makePosition({ pattern: 2, repeat: true }), makePosition({ pattern: 2, noteOffset: 3 })], events: [[1, 0, 'param', 10, 7, 0.5], [9, 0, 'mute', 1, 1]] });
  assert.equal(s.name, 'A very long song');
  assert.deepEqual(s.positions.map((p) => p.repeat), [false, true, false, false]); // invalid repeat cleared
  assert.equal(s.events.length, 1); // event of a missing position dropped
  assert.deepEqual(songBlocks(s).map((b) => [b.position.pattern, b.repeats]), [[1, 2], [2, 1], [2, 1]]);
  const j = songToJson(s) as any;
  assert.equal(j.blocks, true);
  assert.deepEqual(songToJson(songFromJson(JSON.parse(JSON.stringify(j)))), j);
  const legacy = songFromJson({ name: 'L', positions: [{ pattern: 0 }, { pattern: 0 }, { pattern: 3 }] });
  assert.deepEqual(legacy.positions.map((p) => p.repeat), [false, true, false]);
  const pr = makeProject([makePattern()]);
  pr.songs[5] = s;
  const out = projectToJson(pr) as any;
  assert.equal(out.songs[5].name, 'A very long song');
  assert.equal(out.songs[0], null);
  assert.equal(projectFromJson(out).songs[5]!.positions.length, 4);
});

test('strict inputs: helpful unknown-field messages', () => {
  assert.match(unknownKeysMessage(['index'], ['pattern', 'loops']), /unknown field 'index' — did you mean 'pattern'\?/);
  assert.match(unknownKeysMessage(['tailSecs'], ['pattern', 'tailSeconds']), /did you mean 'tailSeconds'/);
  assert.match(unknownKeysMessage(['zzz'], ['pattern']), /^unknown field 'zzz' \(valid fields: pattern\)$/);
  const schema = S({ pattern: (S({}) as any).optional() });
  const r = schema.safeParse({ patern: {} });
  assert.ok(!r.success);
  assert.match(r.error!.issues[0].message, /did you mean 'pattern'/);
});

test('stem roles from part name, oscillator name and category', () => {
  const T = tablesFromNames({ osc: [{ name: 'Kick Deep', category: 0 }, { name: 'Saw', category: 7 }, { name: 'Hat Closed Metal', category: 2 }, { name: 'Drum ROM', category: 11 }] });
  const part = (name: string, osc: number) => ({ name, params: Array.from({ length: 40 }, (_, i) => (i === 0 ? osc : 0)), tableNames: {}, waveName: '', steps: [], motion: {}, lastNote: 60 }) as any;
  assert.equal(inferRole(part('KICK', 0), T), 'kick');
  assert.equal(inferRole(part('BASS', 1), T), 'bass');
  assert.equal(inferRole(part('ZAAG', 1), T), 'lead');
  assert.equal(inferRole(part('C.HAT', 2), T), 'hats');
  assert.equal(inferRole(part('PART', 2), T), 'hats');
  assert.equal(inferRole(part('VOX CHOP', 1), T), 'vocal');
  assert.equal(inferRole(part('PAD', 1), T), 'pad');
  assert.equal(inferRole(part('THING', 3), T), 'other');
});

test('audio decoders: wav pcm16/24/float, aiff, ffmpeg fallback errors are clear', () => {
  const x = new Float32Array([0, 0.5, -0.5, 0.25, 1, -1]);
  for (const f of ['pcm16', 'pcm24', 'float32'] as const) {
    const d = decodeWav(encodeWav(x, 2, 44100, f));
    assert.equal(d.channels, 2);
    assert.equal(d.sampleRate, 44100);
    for (let i = 0; i < x.length; i++) assert.ok(Math.abs(d.data[i] - x[i]) < 1e-4, `${f} ${i}`);
  }
  // minimal AIFF: 1 ch, 2 frames, 16 bit, 48 kHz
  const comm = Buffer.alloc(18 + 8); comm.write('COMM', 0); comm.writeUInt32BE(18, 4); comm.writeUInt16BE(1, 8); comm.writeUInt32BE(2, 10); comm.writeUInt16BE(16, 14);
  comm.writeUInt16BE(0x400e, 16); comm.writeUInt32BE(0xbb800000, 18); comm.writeUInt32BE(0, 22);
  const ssnd = Buffer.alloc(8 + 8 + 4); ssnd.write('SSND', 0); ssnd.writeUInt32BE(12, 4); ssnd.writeInt16BE(16384, 16); ssnd.writeInt16BE(-16384, 18);
  const body = Buffer.concat([Buffer.from('AIFF'), comm, ssnd]);
  const head = Buffer.alloc(8); head.write('FORM', 0); head.writeUInt32BE(body.length, 4);
  const a = decodeAiff(Buffer.concat([head, body]));
  assert.equal(a.sampleRate, 48000);
  assert.deepEqual([...a.data], [0.5, -0.5]);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pbdec-'));
  fs.writeFileSync(path.join(dir, 'junk.mp3'), 'not audio');
  assert.throws(() => decodeAudioFile(path.join(dir, 'junk.mp3')), /cannot decode junk\.mp3/);
});

test('song slugs', () => {
  assert.equal(slugify('Night Drive!'), 'night-drive');
  assert.equal(slugify('  Über  Song  '), 'uber-song');
  assert.equal(slugify('!!!'), 'song');
});
