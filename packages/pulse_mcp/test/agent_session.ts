// Acts as an agent: composes a 4-bar house track using only the MCP tools
// over stdio, iterates on the render analysis, and keeps the result:
//   examples/agent_house.wav      final render
//   examples/agent_session.md     transcript of every tool call
// Run: npm run demo
import fs from 'node:fs';
import path from 'node:path';
import { startStdio, call, PKG, tmpWorkspace } from './helpers.js';

const OUT = path.join(PKG, 'examples');
const log: string[] = [];
const s = await startStdio({ PULSEBOX_WORKSPACE: tmpWorkspace('pb-agent-') });

async function t(name: string, args: Record<string, unknown> = {}, why = '') {
  const r = await call(s.client, name, args);
  log.push(`### ${log.filter((l) => l.startsWith('###')).length + 1}. \`${name}\`${why ? ` — ${why}` : ''}`, '', '```json', JSON.stringify(args, null, 1).replace(/\n\s*/g, ' '), '```', '',
    r.isError ? '**Error:**' : 'Result:', '', '```', r.text.length > 2500 ? r.text.slice(0, 2500) + '\n…' : r.text, '```', '');
  if (r.isError) process.stderr.write(`tool error in ${name}: ${r.text}\n`);
  return r;
}

await t('pulsebox_status', {}, 'where do edits go?');
await t('list_sounds', { category: 'osc' }, 'which oscillators exist');
await t('create_pattern', { name: 'AGENT HOUSE', bpm: 124, bars: 4, key: 'A minor', swing: 0.08, groove: 'house push', grooveDepth: 0.4, mfx: 'reverb room', mfxOn: true, mfxX: 0.35, mfxY: 0.22 }, 'a 4-bar house pattern in A minor');

// drums
await t('set_part_sound', { part: 'kick', sound: 'kick punch', params: { level: 0.9, decay: 'x0.8' } });
await t('write_steps', { part: 'kick', grid: 'x...x...x...x...' }, 'four on the floor over all 4 bars');
await t('set_part_sound', { part: 'clap', sound: 'clap big', params: { level: 0.62, mfxSend: true } });
await t('write_steps', { part: 'clap', grid: '....x.......x...' });
await t('set_part_sound', { part: 'hats', sound: 'hat closed metal', params: { level: 0.42, pan: 'L15', decay: 'x0.6' } });
await t('write_steps', { part: 'hats', grid: 'o.x.o.x.o.x.o.xo' }, 'off-beat hats with ghost 16ths');
await t('set_part_sound', { part: 'open hat', sound: 'hat open metal', params: { level: 0.36, pan: 'R20', decay: 'x0.7' } });
await t('write_steps', { part: 'open hat', grid: '..x...x...x...x.', bar: 2, bars: 1 }, 'open hats only in bars 2 and 4');
await t('write_steps', { part: 'open hat', grid: '..x...x...x...x.', bar: 4, bars: 1, merge: true });
await t('set_part_sound', { part: 'shaker', params: { level: 0.25, pan: 'R35' } });
await t('write_steps', { part: 'shaker', grid: 'xoxoxoxoxoxoxoxo' });

// harmony + bass
await t('set_part_sound', { part: 'chord', sound: 'saw', filter: 'lpf 24', params: { cutoff: '1.4kHz', resonance: 0.25, egInt: 0.35, decay: '320ms', level: 0.42, mfxSend: true } });
await t('set_part_sound', { part: 'bass', sound: 'sub saw', filter: 'lpf 24', params: { cutoff: '380Hz', resonance: 0.3, egInt: 0.45, decay: '220ms', level: 0.66, voiceAssign: 'mono2', glide: '30ms' } });
await t('write_chords', { progression: 'Am7 | Fmaj7 | Dm7 | Em7', part: 'chord', rhythm: '..x...x...x..x..', baseNote: 'C3', bassPart: 'bass', bassBaseNote: 'C2', bassRhythm: '..x...x...x.x..x' }, 'stabs on the off-beats, bass follows the roots');

// hook
await t('set_part_sound', { part: 'pluck', sound: 'pluck', params: { level: 0.4, decay: '400ms', mfxSend: true, pan: 'R10' } });
await t('write_steps', { part: 'pluck', grid: 'E5 . C5 . A4 . . E5 | . . D5 . C5 . A4 . | F5 . C5 . A4 . . F5 | . . E5 . D5 . B4 .', bar: 1 }, 'a pentatonic-ish hook, 8 steps per token row');

// movement
await t('write_motion', { target: 'chord', param: 'cutoff', curve: { from: '700Hz', to: '2.6kHz', shape: 'sine', cycles: 1 } }, 'slow filter breathing over 4 bars');
await t('write_motion', { target: 'mfx', param: 'y', points: [{ step: 0, value: 0.2 }, { step: 56, value: 0.2 }, { step: 63, value: 0.55 }] }, 'reverb swell into the loop restart');

await t('get_pattern', {}, 'read back what we wrote');
await t('analyze_pattern', {}, 'symbolic check');

// listen (analysis) and iterate: measure each part solo, then balance levels
// against genre targets (loudness relative to the kick), then re-check the mix.
let r = await t('render_audio', { loops: 1, tailSeconds: 1.5, name: 'take1' }, 'first render of the full mix');
if (r.data) {
  const levels: Record<string, number> = { kick: 0.9, clap: 0.62, hats: 0.42, 'open hat': 0.36, shaker: 0.25, chord: 0.42, bass: 0.66, pluck: 0.4 };
  // target loudness relative to the kick (dB) for a house mix
  const target: Record<string, number> = { kick: 0, bass: -3, clap: -6, chord: -8, pluck: -9, hats: -12, 'open hat': -14, shaker: -16 };
  const solo: Record<string, number> = {};
  for (const part of Object.keys(target)) {
    const sr = await t('render_audio', { loops: 1, tailSeconds: 0, solo: [part], name: `solo-${part.replace(' ', '')}` }, `solo ${part} to measure its loudness`);
    solo[part] = sr.data.analysis.loudnessLufs;
  }
  // gain each part needs (dB); if a part would need level > 1, turn the kick down instead
  const need: Record<string, number> = {};
  let overflow = 0;
  for (const part of Object.keys(target)) {
    if (part === 'kick') continue;
    need[part] = target[part] - (solo[part] - solo.kick);
    overflow = Math.max(overflow, 20 * Math.log10(levels[part]) + need[part]);
  }
  if (overflow > 0.5) {
    levels.kick = Math.round(levels.kick * Math.pow(10, -overflow / 20) * 1000) / 1000;
    await t('set_part_sound', { part: 'kick', params: { level: levels.kick } }, `other parts cannot get loud enough (would need +${overflow.toFixed(1)} dB above level 1): turn the kick down instead`);
  }
  for (const part of Object.keys(need)) {
    const diff = need[part] - Math.max(0, overflow);
    if (Math.abs(diff) < 1.5) continue;
    const next = Math.min(1, Math.max(0.05, levels[part] * Math.pow(10, diff / 20)));
    if (Math.abs(next - levels[part]) < 0.01) continue;
    levels[part] = Math.round(next * 1000) / 1000;
    await t('set_part_sound', { part, params: { level: levels[part] } }, `${part} is ${(solo[part] - solo.kick).toFixed(1)} dB vs kick, target ${target[part]} dB`);
  }
  r = await t('render_audio', { loops: 1, tailSeconds: 1.5, name: 'take2' }, 'full mix after balancing');
  const a = r.data.analysis;
  if (a.peakDbfs > -1 || a.clippedSamples > 0) await t('update_pattern', { level: 0.65 }, `peak ${a.peakDbfs} dBFS: add headroom`);
  else if (a.loudnessLufs < -14 && a.peakDbfs < -3) await t('update_pattern', { level: Math.min(1, 0.8 * Math.pow(10, Math.min(-a.peakDbfs - 1.5, -14 - a.loudnessLufs) / 20)) }, `mix is ${a.loudnessLufs} LUFS with ${a.peakDbfs} dBFS peak: raise pattern level, keep 1.5 dB headroom`);
  if (a.spectrum.lowPct > 70) await t('set_part_sound', { part: 'kick', params: { decay: 'x0.6' } }, `low band still ${a.spectrum.lowPct}%: shorten the kick tail`);
  await t('analyze_pattern', {}, 'final symbolic check');
}
const final = await t('render_audio', { loops: 2, tailSeconds: 2, name: 'final' }, 'final render, 2 loops');
await t('export_project', { file: 'agent_house.pulse' }, 'save the project for the app');

fs.mkdirSync(OUT, { recursive: true });
if (final.data?.file) fs.copyFileSync(final.data.file, path.join(OUT, 'agent_house.wav'));
const header = [
  '# Agent session: 4-bar house track',
  '',
  'Recorded by `test/agent_session.ts` (`npm run demo`): an MCP client (SDK v2, stdio) drives',
  '`pulsebox-mcp` in headless mode using only tools. Final render: `examples/agent_house.wav`',
  `(${final.data?.seconds ?? '?'} s, 48 kHz stereo 16-bit; ${final.data ? `${final.data.analysis.loudnessLufs} LUFS, peak ${final.data.analysis.peakDbfs} dBFS` : 'engine unavailable'}).`,
  '',
];
fs.writeFileSync(path.join(OUT, 'agent_session.md'), header.concat(log).join('\n'));
await s.close();
process.stderr.write(`wrote ${path.join(OUT, 'agent_session.md')} and agent_house.wav\n`);
