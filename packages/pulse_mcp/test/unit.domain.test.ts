import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseNote, noteName, parseChordSymbol, voiceChord, parseKey, findScale, scaleByName, inScale } from '../src/domain/music.js';
import { parseGrid, cellsToSteps, stepsToCharGrid, stepsToTokenGrid, isTokenGrid, GridParseError } from '../src/domain/grid.js';
import { layoutProgression, parseProgression } from '../src/domain/chords.js';
import { generateCurve } from '../src/domain/motion.js';
import { resolveTable, suggest, resolveOrThrow, NameResolutionError, levenshtein, tablesFromNames, FALLBACK_TABLES } from '../src/domain/tables.js';
import { toEngineValue, formatParam, hzToCutoff, cutoffToHz, secondsToAttack, attackSeconds, secondsToDecay, decaySeconds, resolveParamName } from '../src/domain/params.js';
import {
  makePattern, makeStep, patternToJson, patternFromJson, projectToJson, projectFromJson, makeProject, partToJson, partFromJson,
  lengthSteps, loopSeconds, patternFileJson, patternFromFileJson, ProjectFormatError,
} from '../src/domain/model.js';
import { resolvePart, analyzePatternMusic } from '../src/domain/describe.js';
import { writeGrid, writeChords, writeMotion, writeStepList, setMfxConstant } from '../src/mcp/ops.js';
import { resolvePatternTables } from '../src/engine/render.js';

// Engine-like tables (names as in the v2 engine, but this test does not depend on it).
const T = tablesFromNames({
  osc: [
    { name: 'Kick Deep', category: 0 }, { name: 'Kick Punch', category: 0 }, { name: 'Kick Hard', category: 0 }, { name: 'Snare Tight', category: 1 },
    { name: 'Hat Closed Metal', category: 2 }, { name: 'Hat Open Metal', category: 2 }, { name: 'Clap Classic', category: 3 }, { name: 'Tom Lo', category: 4 },
    { name: 'Cowbell', category: 5 }, { name: 'Rim', category: 5 }, { name: 'Shaker', category: 5 }, { name: 'Crash', category: 6 },
    { name: 'Saw', category: 7 }, { name: 'Pulse', category: 7 }, { name: 'Triangle', category: 7 }, { name: 'Supersaw', category: 7 }, { name: 'Sub Saw', category: 7 },
    { name: 'Noise White', category: 8 }, { name: 'User Sample', category: 9 },
  ],
  filter: [{ name: 'Off', category: 0 }, { name: 'LPF 12dB', category: 1 }, { name: 'LPF 24dB', category: 1 }, { name: 'HPF 12dB', category: 2 }, { name: 'BPF Narrow', category: 3 }],
  mod: ['Off', 'LFO Tri > Cutoff', 'Sync Saw > Cutoff', 'EG > Pitch Down'],
  ifx: ['Distortion', 'Bitcrusher', 'Compressor'],
  mfx: ['Delay', 'Ping-Pong Delay', 'Tape Delay', 'Reverb Hall', 'Reverb Room'],
  groove: ['Off', 'Shuffle', 'House Push', 'Hip-Hop'],
  arp: ['Up', 'Down', 'Chord Gate'],
});

test('note names: MIDI 60 = C4 like the app', () => {
  assert.equal(parseNote('C4'), 60);
  assert.equal(parseNote('A4'), 69);
  assert.equal(parseNote('C#3'), 49);
  assert.equal(parseNote('Db3'), 49);
  assert.equal(parseNote('Bb1'), 34);
  assert.equal(parseNote('C-1'), 0);
  assert.equal(parseNote('g9'), 127);
  assert.equal(parseNote(36), 36);
  assert.equal(parseNote('48'), 48);
  assert.equal(noteName(60), 'C4');
  assert.equal(noteName(49), 'C#3');
  assert.throws(() => parseNote('H2'));
  assert.throws(() => parseNote('C'));
  assert.throws(() => parseNote(128));
  for (let m = 0; m < 128; m++) assert.equal(parseNote(noteName(m)), m);
});

test('keys and scales', () => {
  assert.deepEqual(parseKey('A minor'), { key: 9, scale: 'minor' });
  assert.deepEqual(parseKey('F# dorian'), { key: 6, scale: 'dorian' });
  assert.deepEqual(parseKey('Eb'), { key: 3 });
  assert.equal(findScale('Minor Pentatonic')?.name, 'minorPentatonic');
  assert.equal(findScale('aeolian')?.name, 'minor');
  assert.ok(inScale(scaleByName('minor'), 9, parseNote('C4')));
  assert.ok(!inScale(scaleByName('minor'), 9, parseNote('C#4')));
});

test('chord symbols and voicing', () => {
  assert.deepEqual(parseChordSymbol('Am7').intervals, [0, 3, 7, 10]);
  assert.equal(parseChordSymbol('F#m7b5').root, 6);
  assert.deepEqual(parseChordSymbol('Bbmaj7').intervals, [0, 4, 7, 11]);
  assert.equal(parseChordSymbol('C/E').bass, 4);
  assert.throws(() => parseChordSymbol('Cxyz'));
  assert.deepEqual(voiceChord(parseChordSymbol('C'), 48), [48, 52, 55]);
  const ce = voiceChord(parseChordSymbol('C/E'), 48);
  assert.equal(ce[0] % 12, 4);
  assert.ok(ce[0] < 48);
});

test('progressions: bars, splits, repeats, roman numerals, tiling', () => {
  const minor = scaleByName('minor');
  const items = parseProgression('Am7 Em7 | F G', { key: 9, scale: minor });
  assert.equal(items.length, 4);
  assert.deepEqual(items[1].frac, [0.5, 1]);
  assert.equal(items[2].bar, 1);
  assert.equal(parseProgression('Am F C G', { key: 9, scale: minor }).length, 4);
  assert.equal(parseProgression('Am | %', { key: 9, scale: minor })[1].chords.symbol, 'Am');
  const roman = parseProgression('i VI III VII', { key: 9, scale: minor });
  assert.deepEqual(roman.map((r) => r.chords.root), [9, 5, 0, 7]); // Am F C G
  assert.deepEqual(roman[0].chords.intervals, [0, 3, 7]);
  const spans = layoutProgression('Am | F', { key: 9, scale: minor, totalSteps: 64, baseNote: 48 });
  assert.equal(spans.length, 4);
  assert.deepEqual(spans.map((s) => s.startStep), [0, 16, 32, 48]);
});

test('grid parsing: velocities, ties, bars, errors', () => {
  const c = parseGrid('X.x-|o...');
  assert.deepEqual(c.map((x) => x.kind), ['hit', 'off', 'hit', 'tie', 'hit', 'off', 'off', 'off']);
  assert.equal(c[0].velocity, 1);
  assert.equal(c[4].velocity, 0.45);
  assert.throws(() => parseGrid('x..q'), GridParseError);
  const steps = cellsToSteps(parseGrid('x--.'), { defaultNotes: [45] });
  assert.ok(steps[0]!.tie && steps[1]!.tie && !steps[2]!.tie);
  assert.deepEqual(steps[2]!.notes, [45]);
  assert.equal(steps[3], null);
  assert.equal(stepsToCharGrid(steps), 'x--.');
});

test('token grid round-trip', () => {
  const src = 'A1 . C2^ - E2_ G2@0.6 C3+Eb3+G3 . | A1 . . . . . . . . . . . . . . .';
  assert.ok(isTokenGrid(src));
  assert.ok(!isTokenGrid('x...x...'));
  const steps = cellsToSteps(parseGrid(src), { defaultNotes: [60] });
  assert.equal(steps.length, 24);
  assert.deepEqual(steps[6]!.notes, [48, 51, 55]);
  assert.equal(steps[2]!.velocity, 1);
  const printed = stepsToTokenGrid(steps);
  assert.deepEqual(cellsToSteps(parseGrid(printed), { defaultNotes: [60] }), steps);
});

test('table resolution: app algorithm, tokens, levenshtein, suggestions, queries', () => {
  const name = (t: Parameters<typeof resolveTable>[1], q: string) => { const i = resolveTable(T, t, q); return i === null ? null : T[t][i].name; };
  assert.equal(name('osc', 'kick punch'), 'Kick Punch');
  assert.equal(name('osc', 'KICK-PUNCH'), 'Kick Punch');
  assert.equal(name('osc', 'punch kick'), 'Kick Punch');
  assert.equal(name('osc', 'kik pnch'), 'Kick Punch');
  assert.equal(name('osc', 'closed hat'), 'Hat Closed Metal');
  assert.equal(name('filter', 'lpf 24'), 'LPF 24dB');
  assert.equal(name('filter', 'lp24'), 'LPF 24dB');
  assert.equal(name('mfx', 'reverb hall'), 'Reverb Hall');
  assert.equal(name('mfx', 'pingpong'), 'Ping-Pong Delay');
  assert.equal(name('mfx', 'revrb hal'), 'Reverb Hall');
  assert.equal(name('osc', 'hat open|open hat#hat'), 'Hat Open Metal');
  assert.equal(name('osc', 'nonexistent#kick'), 'Kick Deep');
  assert.equal(name('osc', 'trombone'), null);
  assert.ok(suggest(T, 'osc', 'kik').some((s) => s.startsWith('Kick')));
  assert.throws(() => resolveOrThrow(T, 'osc', 'trombone'), (e: unknown) => e instanceof NameResolutionError && /Did you mean/.test((e as Error).message));
  assert.equal(levenshtein('kitten', 'sitting'), 3);
});

test('default kit queries resolve against engine-style tables', () => {
  const p = resolvePatternTables(makePattern(), T);
  const osc = p.parts.map((pt) => pt.tableNames.oscType);
  assert.equal(osc[0], 'Kick Deep');
  assert.equal(osc[3], 'Hat Closed Metal');
  assert.equal(osc[4], 'Hat Open Metal');
  assert.equal(osc[10], 'Saw');
  assert.equal(osc[12], 'Supersaw');
  assert.equal(p.parts[10].tableNames.filterType, 'LPF 24dB');
  assert.equal(p.fx[0].typeName, 'Delay'); // v3: FX slot 0 = the v2 master FX
  assert.equal(p.fx[1].typeName, 'Reverb Hall');
  assert.equal(p.tableNames.arp, 'Up');
  // fallback tables are usable too
  assert.ok(resolvePatternTables(makePattern(), FALLBACK_TABLES).parts[0].tableNames.oscType?.startsWith('Kick'));
});

test('plain-unit parameter conversion mirrors dsp_math.h', () => {
  assert.ok(Math.abs(cutoffToHz(hzToCutoff(800)) - 800) < 0.5);
  assert.ok(Math.abs(cutoffToHz(1) - 20000) < 20);
  assert.ok(Math.abs(attackSeconds(secondsToAttack(0.25)) - 0.25) < 1e-6);
  assert.ok(Math.abs(decaySeconds(secondsToDecay(0.3)) - 0.3) < 1e-6);
  assert.ok(Math.abs(toEngineValue('cutoff', '1kHz') - hzToCutoff(1000)) < 1e-9);
  assert.ok(Math.abs(toEngineValue('cutoff', 1000) - hzToCutoff(1000)) < 1e-9);
  assert.equal(toEngineValue('cutoff', 0.5), 0.5);
  assert.ok(Math.abs(toEngineValue('level', '-6dB') - 0.501) < 0.001);
  assert.equal(toEngineValue('pan', 'L30'), -0.3);
  assert.equal(toEngineValue('pan', 'C'), 0);
  assert.equal(toEngineValue('pitch', '+7st'), 7);
  assert.equal(toEngineValue('glide', '250ms'), 0.5);
  assert.equal(toEngineValue('voiceAssign', 'legato'), 1);
  assert.equal(toEngineValue('mfxSend', true), 1);
  assert.equal(toEngineValue('motionSeq', 'hold'), 2);
  assert.ok(Math.abs(toEngineValue('decay', 'x1', true) - 0.5) < 1e-9);
  assert.throws(() => toEngineValue('cutoff', '3ms'));
  assert.equal(formatParam('cutoff', hzToCutoff(800)), '800Hz');
  assert.equal(formatParam('pan', -0.3), 'L30');
  assert.equal(resolveParamName('reso'), 'resonance');
  assert.equal(resolveParamName('filter env'), 'egInt');
});

test('motion curves', () => {
  const lin = generateCurve({ from: 0, to: 1, shape: 'linear', start: 0, end: 4 });
  assert.deepEqual(lin.map((p) => p.value), [0, 0.25, 0.5, 0.75, 1]);
  const exp = generateCurve({ from: 0, to: 1, shape: 'exp', start: 0, end: 15 });
  assert.equal(exp[0].value, 0); assert.equal(exp[15].value, 1);
  assert.ok(exp[8].value < 0.5);
  const sine = generateCurve({ from: 0, to: 1, shape: 'sine', start: 0, end: 15, cycles: 1 });
  assert.ok(Math.abs(sine[8].value - 1) < 1e-9);
  const r1 = generateCurve({ from: 0, to: 1, shape: 'random', start: 0, end: 15, seed: 7 });
  const r2 = generateCurve({ from: 0, to: 1, shape: 'random', start: 0, end: 15, seed: 7 });
  assert.deepEqual(r1, r2);
  assert.ok(r1.every((p) => p.value >= 0 && p.value <= 1));
});

test('model: JSON layout and lossless round-trip like the app', () => {
  const p = makePattern({ name: 'RT', bpm: 123.456789, lengthBars: 2, key: 9, scale: 'dorian', swing: 0.1 });
  p.parts[0].steps[0] = makeStep([60], 1, 0.5);
  p.parts[10].steps[3] = makeStep([33, 45], 0.7, 1, true);
  p.parts[10].motion.cutoff = Array.from({ length: 64 }, (_, i) => (i % 8 === 0 ? i / 64 : null));
  p.fx[0].motion.on[0] = true; p.fx[0].motion.x[0] = 0.3;
  const j = patternToJson(p) as any;
  assert.equal(j.bpm, 123.4568);
  assert.deepEqual(j.parts[10].steps['3'], { n: [33, 45], v: 0.7, g: 1 }); // v3: gate in steps, 1.0 = tie
  assert.deepEqual(j.fx[0].motion['0'], [1, 0.3, null]);
  assert.equal(j.fxRouting, 'slots');
  assert.equal(j.parts[0].p.level, 0.95); // non-default param written
  assert.equal(j.parts[0].p.cutoff, undefined); // default omitted
  const back = patternToJson(patternFromJson(JSON.parse(JSON.stringify(j))));
  assert.deepEqual(back, j);
  assert.equal(lengthSteps(p), 32);
  assert.ok(Math.abs(loopSeconds(makePattern({ bpm: 120 })) - 2) < 1e-9);
  // unknown keys survive
  const withExtra = { ...j, futureField: { a: 1 }, parts: j.parts.map((x: any, i: number) => (i === 0 ? { ...x, partExtra: true } : x)) };
  assert.deepEqual(patternToJson(patternFromJson(withExtra)), withExtra);
});

test('model: app-written part JSON (lenient parsing + clamping)', () => {
  const part = partFromJson({ name: 'X', p: { level: 2, pan: -0.5, voiceAssign: 2.4, bogus: 1 }, tables: { oscType: 'Saw', level: 'nope' }, steps: { '0': { n: [200, 40, 40], v: 3 }, '99': { n: [1] } }, motion: { cutoff: { '0': 0.5 }, oscType: { '0': 1 } } } as any);
  assert.equal(part.params[1], 1); // clamped
  assert.equal(part.params[21], 2); // rounded
  assert.deepEqual(part.tableNames, { oscType: 'Saw' });
  assert.deepEqual(part.steps[0]!.notes, [40]);
  assert.equal(part.steps[0]!.velocity, 1);
  assert.equal(Object.keys(part.motion).join(), 'cutoff');
  assert.deepEqual(partToJson(partFromJson(partToJson(part))), partToJson(part));
});

test('model: project files', () => {
  const pr = makeProject([makePattern({ name: 'A' })]);
  const j = projectToJson(pr) as any;
  assert.equal(j.schemaVersion, 3);
  assert.equal(j.patterns.length, 256);
  assert.equal(j.songs.length, 64);
  assert.equal(j.patterns[1], null);
  assert.deepEqual(projectToJson(projectFromJson(JSON.parse(JSON.stringify(j)))), j);
  assert.throws(() => projectFromJson({ schemaVersion: 4, patterns: [null] }), ProjectFormatError);
  assert.throws(() => projectFromJson({ patterns: [] }), ProjectFormatError);
  const pf = patternFileJson(makePattern({ name: 'P' }));
  assert.equal(patternFromFileJson(pf).name, 'P');
  assert.equal(patternFromFileJson(j).name, 'A');
});

test('part references', () => {
  const p = makePattern();
  assert.equal(resolvePart(p, 'kick'), 0);
  assert.equal(resolvePart(p, 'hats'), 3);
  assert.equal(resolvePart(p, 'open hat'), 4);
  assert.equal(resolvePart(p, 'Bass'), 10);
  assert.equal(resolvePart(p, 'chords'), 13);
  assert.equal(resolvePart(p, '#12'), 12);
  assert.equal(resolvePart(p, 7), 7);
  assert.throws(() => resolvePart(p, 'banjo'));
  assert.throws(() => resolvePart(p, 16));
});

test('ops: writeGrid tiles, extends, merges', () => {
  const p = resolvePatternTables(makePattern({ lengthBars: 2 }), T);
  const r = writeGrid(p, { part: 0, grid: 'x...', startBar: 1, isDrum: true });
  assert.equal(r.hits, 8);
  assert.equal(p.parts[0].steps.filter(Boolean).length, 8);
  writeGrid(p, { part: 0, grid: 'x...x...x...x...|x...x...x...x...|x.x.x.x.x.x.x.x.', startBar: 1, isDrum: true });
  assert.equal(p.lengthBars, 3);
  writeGrid(p, { part: 0, grid: '..x.', startBar: 1, bars: 1, merge: true, isDrum: true });
  assert.ok(p.parts[0].steps[0] && p.parts[0].steps[2]);
  writeGrid(p, { part: 10, grid: 'x.x.', startBar: 1, bars: 1, notes: ['A1', 'C2'], isDrum: false });
  assert.deepEqual([p.parts[10].steps[0]!.notes, p.parts[10].steps[2]!.notes, p.parts[10].steps[4]!.notes], [[33], [36], [33]]);
  assert.throws(() => writeGrid(p, { part: 0, grid: 'x'.repeat(32), startBar: 8, isDrum: true }));
});

test('ops: step list, chords (poly switch, bass), motion, mfx', () => {
  const p = resolvePatternTables(makePattern(), T);
  writeStepList(p, 11, [{ step: 0, notes: ['C4', 'E4'] }, { step: 20, notes: ['G4'] }], false);
  assert.equal(p.lengthBars, 2);
  const c = writeChords(p, { part: 13, progression: 'Am | F', baseNote: 48, startBar: 1, bassPart: 10, bassBaseNote: 36 });
  assert.equal(c.spans.length, 2);
  assert.ok(p.parts[13].steps[0]!.tie && !p.parts[13].steps[15]!.tie);
  assert.equal(p.parts[10].steps[0]!.notes[0] % 12, 9);
  assert.equal(p.parts[10].steps[16]!.notes[0] % 12, 5);
  const p2 = resolvePatternTables(makePattern(), T);
  writeChords(p2, { part: 11, progression: 'C', baseNote: 48, startBar: 1, rhythm: 'x...' });
  assert.equal(p2.parts[11].params[21], 2); // lead switched to poly1
  const m = writeMotion(p2, { target: 10, param: 'cutoff', curve: { from: '200Hz', to: '2kHz', shape: 'linear' }, isDrum: false });
  assert.equal(m.points.length, 16);
  assert.equal(p2.parts[10].params[22], 1);
  assert.throws(() => writeMotion(p2, { target: 10, param: 'oscType', points: [{ step: 0, value: 1 }], isDrum: false }));
  const mm = writeMotion(p2, { target: 'mfx', param: 'x', points: [{ step: 0, value: 0.2 }], isDrum: false });
  assert.equal(p2.fx[0].motion.on[0], true);
  assert.ok(mm.notes.length);
  setMfxConstant(p2, false);
  assert.ok(p2.fx[0].motion.x.every((v) => v === null));
});

test('analyze_pattern finds out-of-scale notes, chords on mono, clashes', () => {
  const p = resolvePatternTables(makePattern({ key: 9, scale: 'minor' }), T);
  p.parts[11].steps[0] = makeStep([61, 64]); // C# out of A minor, chord on mono lead
  p.parts[13].steps[0] = makeStep([62]); // D vs C# -> minor 2nd
  const a = analyzePatternMusic(p, T);
  const lead = a.parts.find((x) => x.part === 11)!;
  assert.equal(lead.outOfScale.length, 1);
  assert.ok(lead.issues.some((i) => /mono/.test(i)));
  assert.ok(a.issues.some((i) => /clash/.test(i)));
});
