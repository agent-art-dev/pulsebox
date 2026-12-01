// Song workflow demo: an "agent" builds a 3-block song with the new tools
// only (set_fx_slots, load_sample, arrange_song, render_song, mix_check,
// render_stems) in a fresh workspace and copies the song folder to
//   examples/studio_demo/  (song.json, mix.wav, stems/*.wav, stems/manifest.json, session.md)
// Run: npm run demo:studio
import fs from 'node:fs';
import path from 'node:path';
import { startStdio, call, PKG, tmpWorkspace } from './helpers.js';
import { encodeWav } from '../src/audio/wav.js';

const OUT = path.join(PKG, 'examples', 'studio_demo');
const ws = tmpWorkspace('pb-studio-');
const log: string[] = ['# Song workflow demo session', '', `Workspace: a fresh PULSEBOX_STUDIO directory (${path.basename(ws)}). Every step is one MCP tool call.`, ''];
const s = await startStdio({ PULSEBOX_STUDIO: ws });

async function t(name: string, args: Record<string, unknown> = {}, why = '') {
  const r = await call(s.client, name, args);
  log.push(`### ${log.filter((l) => l.startsWith('###')).length + 1}. \`${name}\`${why ? ` — ${why}` : ''}`, '', '```json', JSON.stringify(args), '```', '',
    r.isError ? '**Error:**' : 'Result:', '', '```', r.text.length > 3000 ? r.text.slice(0, 3000) + '\n…' : r.text, '```', '');
  if (r.isError) process.stderr.write(`tool error in ${name}: ${r.text}\n`);
  return r;
}

// a synthetic "own audio" file: a short detuned minor stab (E minor), mono 44.1 kHz
{
  const sr = 44100, n = Math.round(sr * 0.6);
  const notes = [64, 67, 71].map((m) => 440 * Math.pow(2, (m - 69) / 12));
  const x = new Float32Array(n).map((_, i) => {
    const t = i / sr, env = Math.exp(-t * 5) * Math.min(1, t * 400);
    return 0.25 * env * notes.reduce((a, f) => a + Math.sin(2 * Math.PI * f * t) + 0.5 * Math.sin(2 * Math.PI * f * 1.007 * t + 1), 0);
  });
  fs.mkdirSync(path.join(ws, 'sources'), { recursive: true });
  fs.writeFileSync(path.join(ws, 'sources', 'stab-em.wav'), encodeWav(x, 1, sr, 'pcm24'));
}

await t('pulsebox_status', {}, 'engine + workspace');
// ---- DROP pattern
const drop = await t('create_pattern', { name: 'DROP', bpm: 155, bars: 2, key: 'E minor' }, 'the main pattern (2 bars)');
const D = drop.data.index;
await t('set_part_sound', { pattern: D, part: 'kick', sound: 'kick hardtekk', params: { level: 0.95, decay: 'x1.2' } });
await t('write_steps', { pattern: D, part: 'kick', grid: 'X...x...x...x...|X...x...x...x.x.' });
await t('write_steps', { pattern: D, part: 'clap', grid: '....x.......x...' });
await t('write_steps', { pattern: D, part: 'hats', grid: '..x...x...x...x.' });
await t('write_steps', { pattern: D, part: 'shaker', grid: 'o.o.o.o.o.o.o.o.' });
await t('set_part_sound', { pattern: D, part: 'bass', sound: 'reese', filter: 'lpf 24', params: { cutoff: '700Hz', resonance: 0.3, decay: '180ms', level: 0.85, voiceAssign: 'mono2' } });
await t('write_steps', { pattern: D, part: 'bass', grid: '. . E2 . . . E2 . . . E2 . . . E2 .' }, 'off-beat bass');
await t('set_part_sound', { pattern: D, part: 'lead', name: 'ZAAG', sound: 'supersaw', filter: 'lpf 12', params: { cutoff: '5kHz', resonance: 0.2, decay: '220ms', level: 0.6 } });
await t('write_steps', { pattern: D, part: 'lead', grid: 'E5 . E5 . G5 . E5 . B5 . A5 . G5 . F#5 . | E5 . E5 . G5 . E5 . D6 . B5 . A5 . G5 .' }, 'zaag hook');
await t('set_fx_slots', { pattern: D, count: 4, slots: [{ slot: 4, type: 'plate reverb', p1: 0.55, p2: 0.3 }, { slot: 3, type: 'dotted delay', p1: 0.5, p2: 0.35, input: 2 }],
  parts: [{ part: 'lead', target: 2 }, { part: 'clap', target: 4 }] }, 'reverb on the zaag, plate on the clap, delay after the reverb');
await t('load_sample', { pattern: D, file: 'sources/stab-em.wav', part: 'fx', name: 'STAB', rootNote: 'E4' }, 'own audio file into part 15');
await t('write_steps', { pattern: D, part: 'fx', grid: '. . . . . . . . . . . . . . E4 . | . . . . . . . . . . . . . . . .' });
await t('set_part_sound', { pattern: D, part: 'fx', params: { level: 0.7, mfxSend: true } });
await t('mix_check', { pattern: D, loops: 1 }, 'balance of the drop before arranging');
// ---- BREAK pattern = DROP without kick/bass, pad instead
await t('copy_pattern', { from: D, to: D + 1, name: 'BREAK' });
const B = D + 1;
await t('write_chords', { pattern: B, part: 'pad', progression: 'Em | C', baseNote: 'E3' });
await t('set_part_sound', { pattern: B, part: 'pad', params: { level: 0.55 } });

// ---- the song
await t('arrange_song', {
  name: 'Studio Demo',
  blocks: [
    { pattern: B, repeats: 2, label: 'intro', mute: ['kick', 'bass', 'fx'], filter: { part: 'master', from: '400Hz', to: '16kHz' } },
    { pattern: D, repeats: 4, label: 'drop' },
    { pattern: B, repeats: 1, label: 'outro', mute: ['bass', 'lead', 'fx'] },
  ],
}, '3 blocks: intro (filter up) → drop → outro');
await t('get_song', { song: 'Studio Demo' });
const rs = await t('render_song', { song: 'Studio Demo', tailSeconds: 2.5, format: 'pcm24' }, 'one continuous pass + per-section analysis');
await t('mix_check', { song: 'Studio Demo' }, 'song-wide balance');
const st = await t('render_stems', { song: 'Studio Demo', tailSeconds: 2.5, format: 'pcm24' }, 'stems + manifest for mixing elsewhere');
await s.close();

const src = path.join(ws, 'songs', st.data?.slug ?? 'studio-demo');
fs.rmSync(OUT, { recursive: true, force: true });
fs.mkdirSync(OUT, { recursive: true });
fs.cpSync(src, OUT, { recursive: true });
fs.copyFileSync(path.join(ws, 'project.pulse'), path.join(OUT, 'project.pulse'));
fs.mkdirSync(path.join(OUT, 'sources'), { recursive: true });
fs.copyFileSync(path.join(ws, 'sources', 'stab-em.wav'), path.join(OUT, 'sources', 'stab-em.wav'));
fs.writeFileSync(path.join(OUT, 'session.md'), log.join('\n'));
process.stderr.write(`song demo → ${OUT}\n  mix: ${rs.data?.seconds} s, ${rs.data?.overall?.lufs} LUFS; stems: ${st.data?.stems?.length}; residual ${st.data?.verify?.residualDb} dB\n`);
