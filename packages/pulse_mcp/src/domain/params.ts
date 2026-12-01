// Plain-unit <-> engine-unit conversion for part parameters. Formulas mirror
// packages/pulse_engine/src/engine/dsp_math.h exactly.
//
// Accepted input forms (number or string):
//   cutoff     "800Hz", "1.2kHz", 0..1 (engine), or a number > 1 = Hz
//   attack     "10ms", "0.5s", 0..1, or a number > 1 = ms     (0..2 s)
//   decay      "250ms", "1.5s", 0..1, or a number > 1 = ms    (synth 5 ms..4 s; drums: "x2" = 2x natural length)
//   glide      "80ms", 0..1, number > 1 = ms                   (0..500 ms)
//   level      0..1, "-6dB", "70%"
//   pan        -1..1, "L30" / "R50" / "C", "-30%"
//   pitch      semitones -24..24, "+7st", "-12"
//   modSpeed   0..1, "2Hz" (free-running LFO types; synced types use 0..1 = 4 bars .. 1/32 bar)
//   others     0..1 or "50%" (resonance, oscEdit, modDepth, ifxEdit), egInt -1..1 or "-40%"
//   on/off     ampEg, mfxSend, ifxOn, mute: true/false/"on"/"off"/0/1
//   voiceAssign "mono1" | "mono2" (legato) | "poly1" | "poly2" | "mono" | "legato" | "poly"
//   motionSeq   "off" | "smooth" | "hold" ("triggerHold")

import { PART_PARAM_BY_NAME, VOICE_ASSIGN, type PartParamName } from './constants.js';

export const cutoffToHz = (c: number) => 20 * Math.pow(2, c * 9.965784);
export const hzToCutoff = (hz: number) => Math.min(1, Math.max(0, Math.log2(Math.max(20, hz) / 20) / 9.965784));
export const attackSeconds = (p: number) => (2 * (Math.pow(1000, p) - 1)) / 999;
export const secondsToAttack = (s: number) => Math.min(1, Math.max(0, Math.log(1 + (Math.max(0, s) * 999) / 2) / Math.log(1000)));
export const decaySeconds = (p: number) => 0.005 * Math.pow(800, p);
export const secondsToDecay = (s: number) => Math.min(1, Math.max(0, Math.log(Math.max(0.005, s) / 0.005) / Math.log(800)));
export const drumDecayScale = (p: number) => 0.25 * Math.pow(16, p);
export const scaleToDrumDecay = (x: number) => Math.min(1, Math.max(0, Math.log(Math.max(0.25, x) / 0.25) / Math.log(16)));
export const modSpeedHz = (p: number) => 0.05 * Math.pow(400, p);
export const hzToModSpeed = (hz: number) => Math.min(1, Math.max(0, Math.log(Math.max(0.05, hz) / 0.05) / Math.log(400)));
export const glideSeconds = (p: number) => 0.5 * p;
export const dbToLin = (db: number) => Math.pow(10, db / 20);
export const linToDb = (l: number) => (l <= 0 ? -Infinity : 20 * Math.log10(l));

export class ParamValueError extends Error {}

export type ParamInput = number | string | boolean;

const unit = (s: string) => /^\s*([+-]?\d*\.?\d+)\s*([a-z%%]*)\s*$/i.exec(s);

/** Converts a plain-unit input to the engine value of `param`. `isDrum` affects decay. */
export function toEngineValue(param: PartParamName, input: ParamInput, isDrum = false): number {
  const def = PART_PARAM_BY_NAME[param];
  if (!def) throw new ParamValueError(`unknown parameter "${param}"`);
  if (typeof input === 'boolean') return input ? 1 : 0;
  if (param === 'voiceAssign') {
    if (typeof input === 'number') return input;
    const k = input.toLowerCase().replace(/[^a-z0-9]/g, '');
    const map: Record<string, number> = { mono1: 0, mono: 0, retrig: 0, mono2: 1, legato: 1, poly1: 2, poly: 2, poly2: 3 };
    if (k in map) return map[k];
    throw new ParamValueError(`voiceAssign must be one of ${VOICE_ASSIGN.join(', ')} (or mono/legato/poly), got "${input}"`);
  }
  if (param === 'motionSeq') {
    if (typeof input === 'number') return input;
    const k = input.toLowerCase().replace(/[^a-z]/g, '');
    const map: Record<string, number> = { off: 0, smooth: 1, on: 1, hold: 2, triggerhold: 2, trigger: 2 };
    if (k in map) return map[k];
    throw new ParamValueError(`motionSeq must be off, smooth or hold, got "${input}"`);
  }
  if (def.discrete && typeof input === 'string' && param !== 'sampleSlot') {
    const k = input.toLowerCase().trim();
    if (['on', 'true', 'yes', '1'].includes(k)) return 1;
    if (['off', 'false', 'no', '0'].includes(k)) return 0;
  }
  if (typeof input === 'number') return numericHeuristic(param, input, isDrum);
  const s = input.trim();
  if (param === 'pan') {
    const m = /^([LR])\s*(\d*\.?\d+)?$/i.exec(s);
    if (m) return (m[1].toUpperCase() === 'L' ? -1 : 1) * Math.min(100, Number(m[2] ?? 100)) / 100;
    if (/^c(enter|entre)?$/i.test(s)) return 0;
  }
  if (param === 'decay' && isDrum) {
    const m = /^x\s*(\d*\.?\d+)$/i.exec(s) ?? /^(\d*\.?\d+)\s*x$/i.exec(s);
    if (m) return scaleToDrumDecay(Number(m[1]));
  }
  const u = unit(s);
  if (!u) throw new ParamValueError(`cannot parse value "${input}" for ${param}`);
  const v = Number(u[1]);
  const un = u[2].toLowerCase();
  switch (un) {
    case '': return numericHeuristic(param, v, isDrum);
    case '%':
      return param === 'pan' || param === 'egInt' ? v / 100 : param === 'level' ? v / 100 : v / 100;
    case 'hz': case 'khz': {
      const hz = un === 'khz' ? v * 1000 : v;
      if (param === 'cutoff') return hzToCutoff(hz);
      if (param === 'modSpeed') return hzToModSpeed(hz);
      break;
    }
    case 'ms': case 's': {
      const sec = un === 'ms' ? v / 1000 : v;
      if (param === 'attack') return secondsToAttack(sec);
      if (param === 'decay') return isDrum ? scaleToDrumDecay(sec / 0.25) : secondsToDecay(sec);
      if (param === 'glide') return Math.min(1, sec / 0.5);
      break;
    }
    case 'db':
      if (param === 'level') return Math.min(1, dbToLin(v));
      if (param === 'sampleGain') return v;
      break;
    case 'st': case 'semi': case 'semitones':
      if (param === 'pitch') return v;
      break;
  }
  throw new ParamValueError(`unit "${u[2]}" is not valid for ${param} (${UNIT_HELP[param] ?? 'engine units'})`);
}

function numericHeuristic(param: PartParamName, v: number, isDrum: boolean): number {
  if (param === 'cutoff' && v > 1) return hzToCutoff(v);
  if (param === 'attack' && v > 1) return secondsToAttack(v / 1000);
  if (param === 'decay' && v > 1) return isDrum ? scaleToDrumDecay(v / 250) : secondsToDecay(v / 1000);
  if (param === 'glide' && v > 1) return Math.min(1, v / 500);
  return v;
}

export const UNIT_HELP: Partial<Record<PartParamName, string>> = {
  level: '0..1 or dB, e.g. "-6dB"', pan: '-1..1 or "L30"/"R30"/"C"', pitch: 'semitones -24..24',
  glide: '"80ms" (0..500 ms) or 0..1', oscEdit: '0..1 (model dependent timbre)', cutoff: '"800Hz", "2kHz" or 0..1',
  resonance: '0..1', egInt: '-1..1 filter envelope amount', modDepth: '0..1', modSpeed: '0..1 or "2Hz" (free LFO)',
  attack: '"5ms".."2s" or 0..1', decay: 'synth "5ms".."4s"; drums "x0.5".."x4" natural length; or 0..1',
  ifxEdit: '0..1', sampleGain: 'dB 0..12',
};

/** Human readable value of a part param (engine units -> plain). */
export function formatParam(param: PartParamName, v: number, isDrum = false): string {
  switch (param) {
    case 'cutoff': { const hz = cutoffToHz(v); return hz >= 1000 ? `${(hz / 1000).toFixed(hz >= 10000 ? 0 : 1)}kHz` : `${Math.round(hz)}Hz`; }
    case 'attack': { const s = attackSeconds(v); return s >= 1 ? `${s.toFixed(2)}s` : `${Math.round(s * 1000)}ms`; }
    case 'decay': {
      if (isDrum) return `x${drumDecayScale(v).toFixed(2)}`;
      const s = decaySeconds(v); return s >= 1 ? `${s.toFixed(2)}s` : `${Math.round(s * 1000)}ms`;
    }
    case 'glide': return `${Math.round(glideSeconds(v) * 1000)}ms`;
    case 'level': return v <= 0 ? '-inf dB' : `${linToDb(v).toFixed(1)}dB`;
    case 'pan': return Math.abs(v) < 0.005 ? 'C' : `${v < 0 ? 'L' : 'R'}${Math.round(Math.abs(v) * 100)}`;
    case 'pitch': return `${v > 0 ? '+' : ''}${Math.round(v * 100) / 100}st`;
    case 'modSpeed': return `${Math.round(v * 100) / 100} (${modSpeedHz(v).toFixed(2)}Hz if free)`;
    case 'voiceAssign': return VOICE_ASSIGN[Math.round(v)] ?? String(v);
    case 'motionSeq': return ['off', 'smooth', 'hold'][Math.round(v)] ?? String(v);
    case 'ampEg': case 'mfxSend': case 'ifxOn': case 'mute': return v >= 0.5 ? 'on' : 'off';
    default: return String(Math.round(v * 1000) / 1000);
  }
}

/** Aliases agents might use for parameter names. */
export const PARAM_ALIASES: Record<string, PartParamName> = {
  volume: 'level', vol: 'level', gain: 'level', level: 'level', pan: 'pan', pitch: 'pitch', tune: 'pitch', transpose: 'pitch',
  glide: 'glide', portamento: 'glide', osc_edit: 'oscEdit', oscedit: 'oscEdit', timbre: 'oscEdit', tone: 'oscEdit', edit: 'oscEdit',
  cutoff: 'cutoff', freq: 'cutoff', filter_cutoff: 'cutoff', resonance: 'resonance', reso: 'resonance', q: 'resonance',
  eg_int: 'egInt', egint: 'egInt', env_amount: 'egInt', envamount: 'egInt', filter_env: 'egInt', mod_depth: 'modDepth',
  moddepth: 'modDepth', lfo_depth: 'modDepth', mod_speed: 'modSpeed', modspeed: 'modSpeed', lfo_rate: 'modSpeed', lforate: 'modSpeed',
  attack: 'attack', decay: 'decay', release: 'decay', length: 'decay', amp_eg: 'ampEg', ampeg: 'ampEg', mfx_send: 'mfxSend',
  mfxsend: 'mfxSend', fx_send: 'mfxSend', send: 'mfxSend', ifx_on: 'ifxOn', ifxon: 'ifxOn', ifx_edit: 'ifxEdit', ifxedit: 'ifxEdit',
  drive: 'ifxEdit', mute: 'mute', voice: 'voiceAssign', voice_assign: 'voiceAssign', voiceassign: 'voiceAssign',
  motion: 'motionSeq', motion_seq: 'motionSeq', motionseq: 'motionSeq', sample_gain: 'sampleGain',
};

export function resolveParamName(name: string): PartParamName | null {
  if (PART_PARAM_BY_NAME[name]) return name as PartParamName;
  const k = name.toLowerCase().replace(/[\s-]+/g, '_');
  return PARAM_ALIASES[k] ?? PARAM_ALIASES[k.replace(/_/g, '')] ?? null;
}
