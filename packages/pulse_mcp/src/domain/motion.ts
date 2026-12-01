// Motion-curve generator for write_motion.
//   curve {from, to, shape, start, end}: one value per step from `start` to
//   `end` (inclusive). Shapes:
//     linear  straight ramp from -> to
//     exp     exponential ramp (slow start, fast end) — natural for filter sweeps
//     log     fast start, slow end
//     sine    `cycles` full LFO cycles between from and to (starts at from)
//     triangle  up/down `cycles` times
//     square  alternates from/to every half cycle
//     random  seeded random values between from and to (sample & hold per step)

export type CurveShape = 'linear' | 'exp' | 'log' | 'sine' | 'triangle' | 'square' | 'random';
export const CURVE_SHAPES: CurveShape[] = ['linear', 'exp', 'log', 'sine', 'triangle', 'square', 'random'];

export interface CurveSpec { from: number; to: number; shape: CurveShape; start: number; end: number; cycles?: number; seed?: number }

export function generateCurve(c: CurveSpec): { step: number; value: number }[] {
  const n = c.end - c.start + 1;
  if (n <= 0) return [];
  const cycles = c.cycles ?? 1;
  let seed = (c.seed ?? 12345) >>> 0 || 1;
  const rnd = () => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed / 4294967296; };
  const out: { step: number; value: number }[] = [];
  for (let i = 0; i < n; i++) {
    const t = n === 1 ? 1 : i / (n - 1);
    const ph = n === 1 ? 0 : (i / n) * cycles;
    let k: number;
    switch (c.shape) {
      case 'linear': k = t; break;
      case 'exp': k = (Math.pow(16, t) - 1) / 15; break;
      case 'log': k = 1 - (Math.pow(16, 1 - t) - 1) / 15; break;
      case 'sine': k = 0.5 - 0.5 * Math.cos(2 * Math.PI * ph); break;
      case 'triangle': { const f = ph - Math.floor(ph); k = f < 0.5 ? f * 2 : 2 - f * 2; break; }
      case 'square': k = ph - Math.floor(ph) < 0.5 ? 0 : 1; break;
      case 'random': k = rnd(); break;
      default: k = t;
    }
    out.push({ step: c.start + i, value: c.from + (c.to - c.from) * k });
  }
  return out;
}
