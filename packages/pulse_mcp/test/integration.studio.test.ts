// Song/mix tools (docs/MCP.md) end-to-end over stdio, headless,
// on the ABI-3 engine: strict inputs, FX slots, songs (arrange/render), stems
// (+ manifest contract, sum ≈ mix), mix_check, load_sample, v2 import.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { Ajv2020 } from 'ajv/dist/2020.js';
import { startStdio, call, ok, engineAvailable, REPO, type Session } from './helpers.js';
import { decodeWav, encodeWav } from '../src/audio/wav.js';

let s: Session;
const eng = engineAvailable();
const needEngine = eng.ok ? {} : { skip: `engine wasm is not ABI 3 (${eng.reason})` };
const readJson = (rel: string) => JSON.parse(fs.readFileSync(path.join(s.workspace, rel), 'utf8'));
const wav = (rel: string) => decodeWav(fs.readFileSync(path.join(s.workspace, rel)));

before(async () => { s = await startStdio(); });
after(async () => { await s?.close(); });

test('strict inputs: unknown fields are rejected with a suggestion (top level and nested)', async () => {
  const r = await call(s.client, 'render_audio', { index: 1, loops: 1 });
  assert.ok(r.isError);
  assert.match(r.text, /unknown field 'index' — did you mean 'pattern'\?/);
  const r2 = await call(s.client, 'write_steps', { part: 'kick', steps: [{ stepp: 1 }] });
  assert.ok(r2.isError);
  assert.match(r2.text, /unknown field 'stepp' — did you mean 'step'\?/);
  const r3 = await call(s.client, 'arrange_song', { name: 'x', blocks: [{ pattern: 0, repeat: 2 }] });
  assert.ok(r3.isError);
  assert.match(r3.text, /unknown field 'repeat' — did you mean 'repeats'\?/);
  const r4 = await call(s.client, 'pulsebox_status', { verbose: true });
  assert.ok(r4.isError);
  assert.match(r4.text, /unknown field 'verbose'/);
});

test('set_fx_slots: 1..8 slots, per-slot input routing, part targets; written as v3 "slots" routing', async () => {
  const c = await ok(s.client, 'create_pattern', { name: 'FX', bpm: 125 });
  const idx = c.data.index;
  const r = await ok(s.client, 'set_fx_slots', {
    pattern: idx, count: 5,
    slots: [{ slot: 4, type: 'plate reverb', p1: 0.6, p2: 0.35 }, { slot: 3, input: 2 }, { slot: 5, type: 'pump', on: false }],
    parts: [{ part: 'snare', target: 4 }, { part: 'lead', target: 2 }, { part: 'clap', target: 'off' }],
  });
  assert.equal(r.data.slots.length, 5);
  assert.match(r.data.slots[3].type, /Plate/);
  assert.equal(r.data.slots[2].input, 2);
  assert.equal(r.data.slots[1].mixed, false); // slot 2 feeds slot 3
  assert.ok(r.data.slots[3].parts.some((x: string) => /SNARE/.test(x)));
  const g = await ok(s.client, 'get_pattern', { pattern: idx, raw: true });
  assert.equal(g.data.raw.fxRouting, 'slots');
  assert.equal(g.data.raw.fx.length, 5);
  assert.equal(g.data.raw.fx[2].input, 1);
  assert.equal(g.data.raw.parts[1].p.fxSelect, 3);
  assert.equal(g.data.raw.parts[2].p.mfxSend, undefined); // clap off (default 0)
  const bad = await call(s.client, 'set_fx_slots', { pattern: idx, slots: [{ slot: 2, input: 3 }] });
  assert.ok(bad.isError);
  assert.match(bad.text, /LOWER slot/);
  const shrink = await ok(s.client, 'set_fx_slots', { pattern: idx, count: 2 });
  assert.equal(shrink.data.slots.length, 2);
  assert.ok(shrink.data.notes.some((n: string) => /SNARE.*FX off/.test(n)));
});

test('v2 project files are imported (migrated) and exported as v3', async () => {
  fs.mkdirSync(path.join(s.workspace, 'projects'), { recursive: true });
  fs.copyFileSync(path.join(REPO, 'docs/schema/example_pattern.v2.json'), path.join(s.workspace, 'projects/old.pulse'));
  await ok(s.client, 'import_project', { file: 'projects/old.pulse', into: 40 });
  const g = await ok(s.client, 'get_pattern', { pattern: 40, raw: true });
  assert.equal(g.data.raw.fx.length, 3);
  assert.ok(g.data.raw.parts.every((p: any) => Object.values(p.steps ?? {}).every((st: any) => st.t === undefined)));
});

async function buildSongPatterns() {
  const a = await ok(s.client, 'create_pattern', { name: 'Drop', bpm: 160, bars: 1, key: 'E minor' });
  const A = a.data.index;
  await ok(s.client, 'set_part_sound', { pattern: A, part: 'bass', sound: 'saw', filter: 'lpf 24', params: { cutoff: '900Hz', level: 0.8, decay: '300ms' } });
  await ok(s.client, 'write_steps', { pattern: A, part: 'kick', grid: 'X...x...x...x...' });
  await ok(s.client, 'write_steps', { pattern: A, part: 'clap', grid: '....x.......x...' });
  await ok(s.client, 'write_steps', { pattern: A, part: 'hats', grid: '..x...x...x...x.' });
  await ok(s.client, 'write_steps', { pattern: A, part: 'bass', grid: '..x...x...x...x.', note: 'E2' });
  await ok(s.client, 'write_steps', { pattern: A, part: 'lead', grid: 'E4 . G4 . B4 . G4 . E4 . D4 . B3 . D4 .' });
  await ok(s.client, 'set_fx_slots', { pattern: A, parts: [{ part: 'lead', target: 2 }, { part: 'clap', target: 2 }] }); // reverb hall
  const b = await ok(s.client, 'copy_pattern', { from: A, to: A + 1, name: 'Break' });
  return { A, B: b.data.index };
}

let song: { A: number; B: number; slug: string };

test('arrange_song writes the app song model (blocks) + songs/<song>/song.json; list/get', needEngine, async () => {
  const { A, B } = await buildSongPatterns();
  const r = await ok(s.client, 'arrange_song', {
    name: 'Studio Test',
    blocks: [
      { pattern: B, repeats: 2, label: 'intro', solo: ['hats'], filter: { part: 'master', from: '400Hz', to: '16kHz' } },
      { pattern: A, repeats: 3, label: 'drop' },
      { pattern: A, repeats: 1, label: 'outro', mute: ['bass', 'lead'], transpose: 2 },
    ],
  });
  assert.equal(r.data.slug, 'studio-test');
  assert.equal(r.data.positions, 6);
  assert.ok(r.data.events > 10, 'filter sweep events');
  const meta = readJson('songs/studio-test/song.json');
  assert.equal(meta.blocks.length, 3);
  assert.equal(meta.blocks[1].startBar, 2);
  const pj = readJson('project.pulse');
  const sj = pj.songs[r.data.song];
  assert.equal(sj.blocks, true);
  assert.deepEqual(sj.positions.map((p: any) => !!p.repeat), [false, true, false, true, true, false]);
  assert.equal(sj.positions[5].noteOffset, 2);
  assert.equal(sj.positions[5].mutes, (1 << 10) | (1 << 11));
  assert.equal(sj.positions[0].mutes, 0xffff & ~(1 << 3));
  assert.ok(sj.events.every((e: any[]) => e[2] === 'param' && e[0] < 2));
  const ls = await ok(s.client, 'list_songs');
  assert.equal(ls.data.songs.length, 1);
  assert.match(ls.data.songs[0].summary, /x2/);
  const gs = await ok(s.client, 'get_song', { song: 'Studio Test' });
  assert.deepEqual(gs.data.blocks.map((b: any) => b.name), ['intro', 'drop', 'outro']);
  assert.deepEqual(gs.data.blocks[2].mutedParts, [10, 11]);
  // the whole project still validates against the app schema v3
  const schema = JSON.parse(fs.readFileSync(path.join(REPO, 'docs/schema/pulse_project.v3.schema.json'), 'utf8'));
  const v = new Ajv2020({ allErrors: true, strict: false }).compile(schema);
  assert.ok(v(pj), JSON.stringify(v.errors)?.slice(0, 1500));
  song = { A, B, slug: 'studio-test' };
});

test('render_song: one continuous pass, sample-accurate block boundaries, tails, per-section analysis + warnings', needEngine, async () => {
  const r = await ok(s.client, 'render_song', { song: 'studio-test', tailSeconds: 1.5 });
  const loop = Math.round((60 / 160) * 4 * 48000); // 1 bar @160 BPM = 72000 frames
  assert.equal(r.data.endSec, (6 * loop) / 48000);
  assert.equal(r.data.lengthSamples, 6 * loop + 72000);
  const w = wav('songs/studio-test/mix.wav');
  assert.equal(w.sampleRate, 48000);
  assert.equal(w.data.length / 2, r.data.lengthSamples);
  assert.equal(r.data.sections.length, 3);
  assert.deepEqual(r.data.sections.map((x: any) => x.name), ['intro', 'drop', 'outro']);
  assert.equal(r.data.sections[1].startSec, (2 * loop) / 48000);
  const [intro, drop] = r.data.sections;
  assert.ok(drop.lufs > intro.lufs + 6, `drop ${drop.lufs} vs intro ${intro.lufs}`);
  assert.ok(intro.highPct > drop.highPct, 'hats-only intro is brighter');
  assert.ok(r.data.warnings.some((x: string) => /intro.*quieter than the drop/.test(x)), r.data.warnings.join('|'));
  // tail: audio continues after the last loop (release / FX), then decays
  let tailPeak = 0;
  for (let i = 6 * loop * 2; i < (6 * loop + 4800) * 2; i++) tailPeak = Math.max(tailPeak, Math.abs(w.data[i]));
  assert.ok(tailPeak > 1e-4, 'tail rings');
  // no restart click: the drop boundary has the kick of the new block exactly at its start
  let pre = 0, post = 0;
  for (let i = (2 * loop - 480) * 2; i < 2 * loop * 2; i++) pre = Math.max(pre, Math.abs(w.data[i]));
  for (let i = 2 * loop * 2; i < (2 * loop + 480) * 2; i++) post = Math.max(post, Math.abs(w.data[i]));
  assert.ok(post > pre * 2, `kick at the drop start (${post} vs ${pre})`);
});

test('render_stems: one stem per playing part + MFX return, same length, manifest contract, sum ≈ mix', needEngine, async () => {
  const r = await ok(s.client, 'render_stems', { song: 'studio-test', tailSeconds: 1.5 });
  const m = readJson('songs/studio-test/stems/manifest.json');
  assert.equal(m.version, 1);
  assert.equal(m.song, 'studio-test');
  assert.equal(m.sampleRate, 48000);
  assert.equal(m.bpm, 160);
  assert.equal(m.key, 'E minor');
  assert.equal(m.bars, 6);
  assert.deepEqual(m.sections, [{ name: 'intro', startBar: 0, bars: 2 }, { name: 'drop', startBar: 2, bars: 3 }, { name: 'outro', startBar: 5, bars: 1 }]);
  const roles = Object.fromEntries(m.stems.map((x: any) => [x.name, x.role]));
  assert.equal(roles.KICK, 'kick');
  assert.equal(roles.BASS, 'bass');
  assert.equal(roles['C.HAT'], 'hats');
  assert.equal(roles.CLAP, 'clap');
  assert.equal(roles.LEAD, 'lead');
  assert.equal(roles.MFX, 'fx-return');
  for (const st of m.stems) {
    assert.match(st.file, /^stems\/\d\d_[a-z0-9-]+\.wav$/);
    for (const k of ['file', 'part', 'name', 'role', 'lufs', 'peakDbfs', 'fxSend']) assert.ok(k in st, `${st.file}: ${k}`);
  }
  assert.equal(m.stems.find((x: any) => x.name === 'KICK').file, 'stems/00_kick.wav');
  const mix = wav('songs/studio-test/mix.wav');
  assert.equal(m.lengthSamples, mix.data.length / 2);
  const sum = new Float64Array(mix.data.length);
  for (const st of m.stems) {
    const a = wav(`songs/studio-test/${st.file}`);
    assert.equal(a.data.length, mix.data.length, `${st.file} length`);
    for (let i = 0; i < a.data.length; i++) sum[i] += a.data[i];
  }
  let err = 0, ref = 0;
  for (let i = 0; i < sum.length; i++) { const d = sum[i] - mix.data[i]; err += d * d; ref += mix.data[i] * mix.data[i]; }
  const residualDb = 10 * Math.log10(err / ref);
  assert.ok(residualDb < -40, `sum of stems vs mix residual ${residualDb.toFixed(1)} dB`);
  assert.ok(r.data.verify.residualDb < -40);
  // lead + clap feed the reverb (FX slot 2): their stems are dry, the reverb is in the MFX stem
  const mfx = m.stems.find((x: any) => x.role === 'fx-return');
  assert.ok(mfx && mfx.lufs > -70, 'fx return audible');
  assert.equal(mfx.part, null);
  assert.equal(m.stems.find((x: any) => x.name === 'LEAD').fxSend, true);
});

test('mix_check: buried key part, kick/bass overlap, suggestions', needEngine, async () => {
  const c = await ok(s.client, 'create_pattern', { name: 'Mix', bpm: 150 });
  const i = c.data.index;
  await ok(s.client, 'write_steps', { pattern: i, part: 'kick', grid: 'X...X...X...X...' });
  await ok(s.client, 'set_part_sound', { pattern: i, part: 'bass', sound: 'sub saw', filter: 'lpf 24', params: { level: 0.02, cutoff: '300Hz', decay: '1s' } });
  await ok(s.client, 'write_steps', { pattern: i, part: 'bass', grid: 'x...x...x...x...', note: 'E1' });
  const r = await ok(s.client, 'mix_check', { pattern: i, loops: 1 });
  assert.equal(r.data.reference.name, 'KICK');
  assert.ok(r.data.warnings.some((w: string) => /bass part 10 BASS is .* LU below KICK/.test(w)), r.data.warnings.join('|'));
  assert.ok(r.data.suggestions.some((x: string) => /raise part 10 BASS level \+[\d.]+ dB/.test(x)), r.data.suggestions.join('|'));
  await ok(s.client, 'set_part_sound', { pattern: i, part: 'bass', params: { level: 0.9 } });
  const r2 = await ok(s.client, 'mix_check', { pattern: i, loops: 1 });
  assert.ok(r2.data.kickBassOverlapPct > 25, `overlap ${r2.data.kickBassOverlapPct}`);
  assert.ok(r2.data.warnings.some((w: string) => /kick\/bass overlap/.test(w)));
  assert.ok(!r2.data.warnings.some((w: string) => /LU below/.test(w)));
  // song mode works too
  const rs = await ok(s.client, 'mix_check', { song: 'studio-test' });
  assert.match(rs.data.target, /song S01/);
  assert.ok(rs.data.parts.length >= 5);
});

test('load_sample: a workspace WAV plays in headless renders and is persisted in the project', needEngine, async () => {
  // 0.5 s 440 Hz tone, mono 44.1 kHz pcm16
  const sr = 44100, n = sr / 2;
  const tone = new Float32Array(n).map((_, k) => 0.5 * Math.sin((2 * Math.PI * 440 * k) / sr) * (1 - k / n));
  fs.mkdirSync(path.join(s.workspace, 'sources'), { recursive: true });
  fs.writeFileSync(path.join(s.workspace, 'sources/tone.wav'), encodeWav(tone, 1, sr, 'pcm16'));
  const c = await ok(s.client, 'create_pattern', { name: 'Sampler', bpm: 120 });
  const i = c.data.index;
  await ok(s.client, 'write_steps', { pattern: i, part: 'fx', grid: 'C4 . . . . . . . C4 . . . . . . .' });
  const before = await ok(s.client, 'render_audio', { pattern: i, loops: 1, tailSeconds: 0, solo: ['fx'] });
  const l = await ok(s.client, 'load_sample', { file: 'sources/tone.wav', part: 'fx', pattern: i, rootNote: 'C4' });
  assert.equal(l.data.slot, 0);
  assert.equal(l.data.sampleRate, 44100);
  const r = await ok(s.client, 'render_audio', { pattern: i, loops: 1, tailSeconds: 0, solo: ['fx'] });
  assert.equal(r.data.silentSampleParts.length, 0);
  assert.ok(r.data.analysis.loudnessLufs > -40, `sample audible: ${r.data.analysis.loudnessLufs}`);
  assert.ok(Math.abs(r.data.analysis.spectrum.centroidHz - 440) < 250, `centroid ${r.data.analysis.spectrum.centroidHz}`);
  assert.notEqual(before.data.analysis.loudnessLufs, r.data.analysis.loudnessLufs);
  const pj = readJson('project.pulse');
  assert.deepEqual(pj.samples.find((x: any) => x.slot === 0), { slot: 0, name: 'tone', audioKey: 'studio:sources/tone.wav', frames: n, channels: 1, sampleRate: sr, start: 0, end: n, loopStart: -1, rootNote: 60 });
  assert.equal(pj.patterns[i].parts[15].p.sampleSlot, 0);
  // export / import keep the reference
  await ok(s.client, 'export_project', { file: 'projects/with-sample.pulse' });
  assert.equal(readJson('projects/with-sample.pulse').samples[0].audioKey, 'studio:sources/tone.wav');
  const missing = await call(s.client, 'load_sample', { file: 'sources/nope.wav', part: 'fx' });
  assert.ok(missing.isError);
});
