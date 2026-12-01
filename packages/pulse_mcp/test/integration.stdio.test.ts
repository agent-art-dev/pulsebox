// End-to-end over stdio with the SDK v2 client, headless mode: every tool,
// resources, prompts, and render-analysis sanity checks.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { startStdio, call, ok, engineAvailable, type Session } from './helpers.js';
import { decodeWav } from '../src/audio/wav.js';

let s: Session;
const eng = engineAvailable();
const needEngine = eng.ok ? {} : { skip: `engine wasm is not ABI 3 (${eng.reason})` };

before(async () => { s = await startStdio(); });
after(async () => { await s?.close(); });

test('lists the documented tools with titles, schemas and annotations', async () => {
  const { tools } = await s.client.listTools();
  const names = tools.map((t) => t.name).sort();
  const expected = ['analyze_pattern', 'arrange_song', 'clear_part', 'copy_pattern', 'create_pattern', 'delete_pattern', 'export_project', 'get_pattern', 'get_song',
    'import_project', 'init_pattern', 'link_app', 'list_patterns', 'list_songs', 'list_sounds', 'load_sample', 'mix_check', 'play', 'play_notes', 'pulsebox_status',
    'render_audio', 'render_song', 'render_stems', 'set_fx_slots', 'set_part_sound', 'stop', 'update_pattern', 'write_chords', 'write_motion', 'write_steps'];
  assert.deepEqual(names, expected);
  for (const t of tools) {
    assert.ok(t.title, `${t.name} title`);
    assert.ok((t.description ?? '').length > 60, `${t.name} description`);
    assert.ok(t.outputSchema, `${t.name} outputSchema`);
    assert.ok(t.annotations && typeof t.annotations.readOnlyHint === 'boolean', `${t.name} annotations`);
    assert.equal((t.inputSchema as any).additionalProperties, false, `${t.name} input is strict`);
  }
  const by = Object.fromEntries(tools.map((t) => [t.name, t]));
  assert.equal(by.get_pattern.annotations!.readOnlyHint, true);
  assert.equal(by.clear_part.annotations!.destructiveHint, true);
  assert.equal(by.delete_pattern.annotations!.destructiveHint, true);
  assert.equal(by.import_project.annotations!.destructiveHint, true);
});

test('status, sounds, patterns (fresh workspace gets a factory project)', async () => {
  const st = await ok(s.client, 'pulsebox_status');
  assert.equal(st.data.mode, 'headless');
  assert.equal(st.data.appConnected, false);
  assert.ok(fs.existsSync(path.join(s.workspace, 'project.pulse')));
  const snd = await ok(s.client, 'list_sounds', { category: 'osc', filter: 'kick' });
  assert.ok(snd.data.osc.length >= 1 && snd.data.osc.every((o: any) => /kick/i.test(o.name) || o.category === 'kick'));
  const all = await ok(s.client, 'list_sounds');
  for (const k of ['osc', 'filter', 'mod', 'ifx', 'mfx', 'groove', 'arp', 'scales', 'chordSets']) assert.ok(all.data[k]?.length, k);
  assert.ok(all.data.mfx[0].x && all.data.mfx[0].y);
  const lp = await ok(s.client, 'list_patterns');
  assert.equal(lp.data.patterns.length, 1);
});

test('compose: create → sounds → steps → chords → motion → read back', async () => {
  const c = await ok(s.client, 'create_pattern', { name: 'IT House', bpm: 124, bars: 2, key: 'A minor', swing: 0.1, mfx: 'reverb hall', mfxOn: true, mfxX: 0.3, mfxY: 0.25 });
  const idx = c.data.index;
  assert.equal(idx, 1);
  const st = await ok(s.client, 'pulsebox_status');
  assert.equal(st.data.currentPattern, idx);
  const snd = await ok(s.client, 'set_part_sound', { part: 'bass', sound: 'sub saw', filter: 'lpf 24', params: { cutoff: '400Hz', resonance: 0.3, decay: '200ms', voiceAssign: 'mono2', level: '-4dB' } });
  assert.equal(snd.data.part, 10);
  assert.match(snd.data.sound, /400Hz/);
  const bad = await call(s.client, 'set_part_sound', { part: 'kick', sound: 'trombone' });
  assert.ok(bad.isError);
  assert.match(bad.text, /Did you mean/);
  const badParam = await call(s.client, 'set_part_sound', { part: 'kick', params: { cutoff: '3 parsecs' } });
  assert.ok(badParam.isError);
  await ok(s.client, 'write_steps', { part: 'kick', grid: 'x...x...x...x...' });
  await ok(s.client, 'write_steps', { part: 'clap', grid: '....x.......x...' });
  await ok(s.client, 'write_steps', { part: 'hats', grid: '..x...x...x...x.' });
  const b = await ok(s.client, 'write_steps', { part: 'bass', grid: '..x...x...x..x.x', notes: ['A1', 'A1', 'C2', 'G1'] });
  assert.match(b.data.grid, /A1/);
  const lead = await ok(s.client, 'write_steps', { part: 'lead', grid: 'A4 - . C5 E5^ . D5 C5_ | A4 - - - . . . .', bar: 1, bars: 1 });
  assert.match(lead.data.grid, /A4 - \. C5 E5\^/);
  await ok(s.client, 'write_steps', { part: 'perc', steps: [{ step: 7, velocity: 0.6 }, { step: 23 }] });
  const ch = await ok(s.client, 'write_chords', { progression: 'Am7 | Fmaj7', rhythm: '..x...x...x...x.' });
  assert.equal(ch.data.chords.length, 2);
  const mo = await ok(s.client, 'write_motion', { target: 'bass', param: 'cutoff', curve: { from: '300Hz', to: '1.5kHz', shape: 'exp' } });
  assert.equal(mo.data.points.length, 32);
  await ok(s.client, 'write_motion', { target: 'mfx', param: 'y', points: [{ step: 0, value: 0.2 }, { step: 28, value: 0.6 }] });
  const badMo = await call(s.client, 'write_motion', { target: 'bass', param: 'voiceAssign', points: [{ step: 0, value: 1 }] });
  assert.ok(badMo.isError);
  const g = await ok(s.client, 'get_pattern', { raw: true });
  assert.equal(g.data.index, idx);
  assert.match(g.text, /x\.\.\.x\.\.\.x\.\.\.x\.\.\.\|x\.\.\.x/);
  assert.equal(g.data.raw.parts[0].steps['4'].v, 0.8);
  assert.ok(g.data.raw.parts[10].motion.cutoff);
  assert.deepEqual(g.data.raw.fx[0].motion['0'][0], 1);
  const up = await ok(s.client, 'update_pattern', { bpm: 126, groove: 'house push', chordSet: 'seventh' });
  assert.equal(up.data.bpm, 126);
  const an = await ok(s.client, 'analyze_pattern');
  assert.ok(an.data.partsUsed >= 6);
});

test('render_audio: WAV + analysis + resource blob', needEngine, async () => {
  const r = await ok(s.client, 'render_audio', { loops: 1, tailSeconds: 0.5 });
  assert.match(r.data.uri, /^pulsebox:\/\/renders\/.+\.wav$/);
  assert.ok(fs.existsSync(r.data.file));
  const wav = decodeWav(fs.readFileSync(r.data.file));
  assert.equal(wav.sampleRate, 48000);
  assert.equal(wav.channels, 2);
  assert.ok(r.data.analysis.loudnessLufs > -40 && r.data.analysis.loudnessLufs < 0);
  assert.ok(r.data.analysis.peakDbfs <= 0);
  const link = r.raw.content.find((c: any) => c.type === 'resource_link');
  assert.equal(link.mimeType, 'audio/wav');
  const res: any = await s.client.readResource({ uri: r.data.uri });
  assert.equal(res.contents[0].mimeType, 'audio/wav');
  assert.ok(Buffer.from(res.contents[0].blob, 'base64').length > 44);
  await ok(s.client, 'update_pattern', { pattern: 1, bars: 3 });
  const tooLong = await call(s.client, 'render_audio', { pattern: 1, loops: 32 });
  await ok(s.client, 'update_pattern', { pattern: 1, bars: 2 });
  assert.ok(tooLong.isError);
});

test('analysis sanity: kick-only pattern = dominant low band, onsets on the kick steps', needEngine, async () => {
  const c = await ok(s.client, 'create_pattern', { name: 'Kick only', bpm: 120, bars: 1 });
  await ok(s.client, 'write_steps', { pattern: c.data.index, part: 'kick', grid: 'x...x...x...x...' });
  const r = await ok(s.client, 'render_audio', { pattern: c.data.index, loops: 2, tailSeconds: 0 });
  const a = r.data.analysis;
  assert.ok(a.spectrum.lowPct > 70, `lowPct ${a.spectrum.lowPct}`);
  assert.ok(a.spectrum.lowPct > a.spectrum.midPct + a.spectrum.highPct);
  assert.deepEqual(a.onsetStepsInLoop, [0, 4, 8, 12]);
  assert.equal(a.onsets.count, 8);
  // hats only: high band dominates over low
  const h = await ok(s.client, 'create_pattern', { name: 'Hats only', bpm: 120, bars: 1 });
  await ok(s.client, 'write_steps', { pattern: h.data.index, part: 'hats', grid: 'x.x.x.x.x.x.x.x.' });
  const rh = await ok(s.client, 'render_audio', { pattern: h.data.index, loops: 1, tailSeconds: 0 });
  assert.ok(rh.data.analysis.spectrum.highPct > rh.data.analysis.spectrum.lowPct, JSON.stringify(rh.data.analysis.spectrum));
  // solo/mute
  const solo = await ok(s.client, 'render_audio', { pattern: 1, solo: ['kick'], loops: 1, tailSeconds: 0 });
  assert.deepEqual(solo.data.analysis.onsetStepsInLoop.filter((x: number) => x < 16), [0, 4, 8, 12]);
  const silent = await ok(s.client, 'render_audio', { pattern: c.data.index, mute: ['kick'], loops: 1, tailSeconds: 0 });
  assert.ok(silent.data.analysis.silent);
});

test('copy, clear, init, delete, export/import, play errors headless', async () => {
  const cp = await ok(s.client, 'copy_pattern', { from: 1, to: 10, name: 'Copy' });
  assert.equal(cp.data.index, 10);
  const again = await call(s.client, 'copy_pattern', { from: 1, to: 10 });
  assert.ok(again.isError);
  await ok(s.client, 'clear_part', { pattern: 10, part: 'kick', what: 'steps' });
  const g = await ok(s.client, 'get_pattern', { pattern: 10, parts: ['kick'] });
  assert.match(g.data.parts[0].grid, /^\.+\|\.+$/);
  await ok(s.client, 'clear_part', { pattern: 10, part: 'bass', what: 'sound' });
  const ex = await ok(s.client, 'export_project', { file: 'exports/song.pulse' });
  assert.ok(fs.existsSync(ex.data.file));
  const exP = await ok(s.client, 'export_project', { file: 'exports/p1.pulse', pattern: 1 });
  assert.equal(JSON.parse(fs.readFileSync(exP.data.file, 'utf8')).type, 'pattern');
  const trav = await call(s.client, 'export_project', { file: '../escape.pulse' });
  assert.ok(trav.isError);
  assert.match(trav.text, /outside the workspace/);
  const exists = await call(s.client, 'export_project', { file: 'exports/song.pulse' });
  assert.ok(exists.isError);
  await ok(s.client, 'import_project', { file: 'exports/p1.pulse', into: 20 });
  const p20 = await ok(s.client, 'get_pattern', { pattern: 20 });
  assert.equal(p20.data.name, 'IT House');
  await ok(s.client, 'init_pattern', { index: 20, name: 'Fresh' });
  assert.equal((await ok(s.client, 'get_pattern', { pattern: 20 })).data.parts.length, 0);
  await ok(s.client, 'delete_pattern', { index: 20 });
  const lp = await ok(s.client, 'list_patterns');
  assert.ok(!lp.data.patterns.some((p: any) => p.index === 20));
  await ok(s.client, 'import_project', { file: 'exports/song.pulse' });
  for (const t of ['play', 'stop']) {
    const r = await call(s.client, t);
    assert.ok(r.isError);
    assert.match(r.text, /render_audio/);
  }
  assert.ok((await call(s.client, 'play_notes', { part: 'pad', notes: ['C4'] })).isError);
  const link = await ok(s.client, 'link_app');
  assert.equal(link.data.connected, false);
});

test('resources: project, pattern template (+list), tables, guide', async () => {
  const proj: any = await s.client.readResource({ uri: 'pulsebox://project' });
  const pj = JSON.parse(proj.contents[0].text);
  assert.equal(pj.schemaVersion, 3);
  const pat: any = await s.client.readResource({ uri: 'pulsebox://patterns/1' });
  assert.equal(JSON.parse(pat.contents[0].text).name, 'IT House');
  assert.match(pat.contents[1].text, /IT House/);
  const list = await s.client.listResources();
  assert.ok(list.resources.some((r) => r.uri === 'pulsebox://patterns/1'));
  assert.ok(list.resources.some((r) => r.uri === 'pulsebox://guide'));
  const templates = await s.client.listResourceTemplates();
  assert.ok(templates.resourceTemplates.some((t) => t.uriTemplate === 'pulsebox://patterns/{index}'));
  assert.ok(templates.resourceTemplates.some((t) => t.uriTemplate === 'pulsebox://renders/{id}.wav'));
  const tables: any = await s.client.readResource({ uri: 'pulsebox://tables' });
  assert.ok(JSON.parse(tables.contents[0].text).osc.length > 10);
  const guide: any = await s.client.readResource({ uri: 'pulsebox://guide' });
  assert.match(guide.contents[0].text, /Genre recipes/);
  assert.match(guide.contents[0].text, /MIDI 60 = C4/);
});

test('prompts', async () => {
  const { prompts } = await s.client.listPrompts();
  assert.deepEqual(prompts.map((p) => p.name).sort(), ['compose_pattern', 'remix_pattern', 'sound_design']);
  const p: any = await s.client.getPrompt({ name: 'compose_pattern', arguments: { style: 'deep house', bpm: '122' } });
  assert.match(p.messages[0].content.text, /deep house/);
  const r: any = await s.client.getPrompt({ name: 'remix_pattern', arguments: { index: '1', direction: 'darker' } });
  assert.match(r.messages[0].content.text, /#1/);
  const d: any = await s.client.getPrompt({ name: 'sound_design', arguments: { part: 'bass', description: 'warm sub' } });
  assert.match(d.messages[0].content.text, /warm sub/);
});

test('input validation errors are isError results', async () => {
  const r = await call(s.client, 'write_steps', { part: 'kick', grid: 'x..q' });
  assert.ok(r.isError);
  assert.match(r.text, /unexpected character/);
  const r2 = await call(s.client, 'get_pattern', { pattern: 999 });
  assert.ok(r2.isError);
  const r3 = await call(s.client, 'write_steps', { part: 'banjo', grid: 'x...' });
  assert.ok(r3.isError);
  assert.match(r3.text, /unknown part/);
});
