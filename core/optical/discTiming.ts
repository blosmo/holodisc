import { fittedSpiral, type SpiralFit } from "./mediaStock";

// Measures a recorded disc's spiral with the drive alone. The spindle turns at
// a constant rate, so the time between two finished sector reads gives the angle
// between the sectors, less whole turns. A widening set of positions counts the
// whole turns. The host supplies only timed, uncached single-sector reads.
// See docs/STOCK_CALIBRATION.md.

export type TimedFormat = "cdr700" | "dvdr";
export type TimingStep =
  | { type: "speed"; kBps: number; progress: number }
  | { type: "read"; lbas: number[]; progress: number };
/** Read steps answer with one completion time in ms per LBA, or null for a failed read. */
export type TimingReply = readonly (number | null)[];

export interface TimingOptions {
  format: TimedFormat;
  /** Recorded sectors that can be read back. */
  readable: number;
  /** Sectors of the whole blank, used as the fitted length. */
  capacity: number;
  /** Read speeds the drive offers, in kB/s. */
  speeds: readonly number[];
}

export interface TimingResult {
  fit: Pick<SpiralFit, "sectors" | "sectorLengthMm" | "inner" | "outer" | "pitch">;
  /** RMS disagreement between the reads and the fitted spiral. */
  rmsDeg: number;
  positions: number;
  kBps: number;
}

export class TimingError extends Error {
  constructor(readonly code: "cached" | "speed" | "unsteady" | "unreadable" | "mismatch", message: string) {
    super(message);
  }
}

/**
 * How far past the start of a sector the drive must read before it can answer.
 * CD: its 98 frames plus the 108-frame error-correction interleave, and 5 frames
 * measured from a photographed Maxell disc. DVD: the whole 16-sector ECC block.
 */
const READ_LAG = { cdr700: 211 / 98, dvdr: 16 } as const;
/** Sectors the drive always reads together. Positions start on this boundary. */
const READ_BLOCK = { cdr700: 1, dvdr: 16 } as const;

const MEDIA = {
  cdr700: { sectorMm: 16, inner: [25.05, 0.5], pitch: [0.00152, 0.00006], shape: 0.3, preferred: 2822 },
  dvdr: { sectorMm: 38688 * 0.0001333, inner: [24, 0.2], pitch: [0.00074, 0.000008], shape: 8, preferred: 8310 },
} as const;

const PAIRS = 12;
const POSITIONS = 28;
/** Largest predicted uncertainty, in turns, at which the whole-turn count is safe. */
const SAFE_TURNS = 0.07;
const PHASE_FLOOR = 0.4 / 360;

const median = (values: number[]) => values.slice().sort((a, b) => a - b)[values.length >> 1];

/** Longest rotation period that explains every gap between reads of one sector. */
export function rotationPeriod(gaps: readonly number[]): { period: number; jitterTurns: number } | null {
  if (gaps.length < 8) return null;
  const score = (period: number) => {
    let x = 0, y = 0;
    for (const gap of gaps) {
      const a = 2 * Math.PI * gap / period;
      x += Math.cos(a); y += Math.sin(a);
    }
    // Whole turns land on angle zero, so only the cosine side counts.
    return x / gaps.length - Math.abs(y) / gaps.length;
  };
  const search = (from: number, to: number) => {
    let best = -1, period = from;
    for (let t = from; t > to; t *= 0.9997) {
      const s = score(t);
      if (s > best) { best = s; period = t; }
    }
    return { best, period };
  };
  let { best, period } = search(80, 4.5);
  // Half or a third of the true period fits equally well, so test the longer ones.
  for (const times of [4, 3, 2]) {
    if (period * times > 80) continue;
    const longer = search(period * times * 1.004, period * times * 0.996);
    if (longer.best > 0.6 * best) { ({ best, period } = longer); break; }
  }
  if (best < 0.6) return null;
  const turns = gaps.map((gap) => Math.max(1, Math.round(gap / period)));
  period = gaps.reduce((sum, gap, i) => sum + gap * turns[i], 0) / turns.reduce((sum, n) => sum + n * n, 0);
  const off = gaps.map((gap, i) => Math.abs(gap / period - turns[i]));
  return { period, jitterTurns: 1.48 * median(off) };
}

export interface Phase { turns: number; sigma: number; period: number }

/** Angle from the reference sector to the target, from reads ordered ref, target, ref, … */
export function alternatingPhase(times: TimingReply, period: number): Phase | null {
  const samples: number[] = [], periods: number[] = [];
  for (let i = 0; i + 2 < times.length; i += 2) {
    const a = times[i], t = times[i + 1], b = times[i + 2];
    if (a === null || t === null || b === null) continue;
    const turns = Math.round((b - a) / period);
    if (turns < 1 || Math.abs((b - a) / period - turns) > 0.12) continue;
    // The two surrounding reference reads cancel slow spindle drift.
    samples.push((t - a) * turns / (b - a));
    periods.push((b - a) / turns);
  }
  if (samples.length < 5) return null;
  let x = 0, y = 0;
  for (const s of samples) { x += Math.cos(2 * Math.PI * s); y += Math.sin(2 * Math.PI * s); }
  const start = Math.atan2(y, x) / (2 * Math.PI);
  const wrap = (v: number) => v - Math.round(v);
  const off = samples.map((s) => wrap(s - start));
  const centre = median(off);
  const spread = Math.max(1.48 * median(off.map((v) => Math.abs(v - centre))), 0.0005);
  const kept = off.filter((v) => Math.abs(v - centre) < 3.5 * spread);
  if (kept.length < 5) return null;
  const mean = kept.reduce((sum, v) => sum + v, 0) / kept.length;
  const variance = kept.reduce((sum, v) => sum + (v - mean) ** 2, 0) / (kept.length - 1);
  return {
    turns: wrap(start + mean),
    sigma: Math.sqrt(variance / kept.length),
    period: median(periods),
  };
}

function solve(matrix: number[][], rhs: number[][]) {
  const n = matrix.length;
  const a = matrix.map((row, i) => [...row, ...rhs[i]]);
  for (let i = 0; i < n; i++) {
    let p = i;
    for (let j = i + 1; j < n; j++) if (Math.abs(a[j][i]) > Math.abs(a[p][i])) p = j;
    [a[i], a[p]] = [a[p], a[i]];
    for (let j = 0; j < n; j++) {
      if (j === i) continue;
      const f = a[j][i] / a[i][i];
      for (let k = i; k < a[j].length; k++) a[j][k] -= f * a[i][k];
    }
  }
  return a.map((row, i) => row.slice(n).map((v) => v / row[i]));
}

/** Fitted turns between the reference and any track position in sectors, with its uncertainty. */
export class SpiralSolver {
  private readonly prior: number[];
  private readonly priorSigma: number[];
  private values: number[];
  private covariance: number[][] = [];
  readonly points: { at: number; turns: number; sigma: number }[] = [];

  constructor(readonly format: TimedFormat, readonly reference: number, readonly capacity: number) {
    const m = MEDIA[format];
    this.prior = [m.inner[0], m.pitch[0], 0, 0, 0];
    this.priorSigma = [m.inner[1], m.pitch[1], m.shape, m.shape, m.shape / 2];
    this.values = this.prior.slice();
    this.fit();
  }

  /** Constant-pitch turns plus a small smooth pitch variation. */
  turnsAt(at: number, values = this.values) {
    const [inner, pitch, ...shape] = values;
    const { sectorMm, inner: [typical] } = MEDIA[this.format];
    const base = (n: number) => (Math.sqrt(inner * inner + pitch * sectorMm * n / Math.PI) - inner) / pitch;
    const bend = (n: number) => {
      // Radius across the program area, −1 to 1, from the nominal layout.
      const r = Math.sqrt(typical ** 2 + (58 ** 2 - typical ** 2) * n / this.capacity);
      const x = 2 * (r - typical) / (58 - typical) - 1;
      return shape[0] * (x * x - 1) + shape[1] * (x * x - 1) * x + shape[2] * (x * x - 1) * x * x;
    };
    return base(at) - base(this.reference) + bend(at) - bend(this.reference);
  }

  private gradient(at: number) {
    return this.values.map((value, i) => {
      const step = this.priorSigma[i] * 1e-3;
      const up = this.values.slice(), down = this.values.slice();
      up[i] = value + step; down[i] = value - step;
      return (this.turnsAt(at, up) - this.turnsAt(at, down)) / (2 * step);
    });
  }

  fit() {
    const size = this.values.length;
    for (let pass = 0; pass < 6; pass++) {
      const normal = this.values.map((_, i) => this.values.map((_, j) => i === j ? 1 : 0));
      const right = this.values.map((v, i) => [(this.prior[i] - v) / this.priorSigma[i]]);
      for (const point of this.points) {
        const g = this.gradient(point.at).map((v, i) => v * this.priorSigma[i] / point.sigma);
        const miss = (point.turns - this.turnsAt(point.at)) / point.sigma;
        for (let i = 0; i < size; i++) {
          right[i][0] += g[i] * miss;
          for (let j = 0; j < size; j++) normal[i][j] += g[i] * g[j];
        }
      }
      const identity = this.values.map((_, i) => this.values.map((_, j) => i === j ? 1 : 0));
      const solved = solve(normal, right.map((row, i) => [...row, ...identity[i]]));
      this.covariance = solved.map((row) => row.slice(1));
      this.values = this.values.map((v, i) => v + solved[i][0] * this.priorSigma[i]);
    }
  }

  uncertainty(at: number) {
    const g = this.gradient(at).map((v, i) => v * this.priorSigma[i]);
    let sum = 0;
    for (let i = 0; i < g.length; i++) for (let j = 0; j < g.length; j++) sum += g[i] * g[j] * this.covariance[i][j];
    return Math.sqrt(Math.max(sum, 0));
  }

  /** Adds a measured phase. False means the whole-turn count or the reading is not trustworthy. */
  add(at: number, phase: number, sigma: number) {
    const total = Math.hypot(sigma, PHASE_FLOOR);
    const predicted = this.turnsAt(at);
    const turns = predicted + (phase - predicted) - Math.round(phase - predicted);
    const allowed = 4.5 * Math.hypot(this.uncertainty(at), total);
    if (allowed > 0.45 || Math.abs(turns - predicted) > allowed) return false;
    this.points.push({ at, turns, sigma: total });
    this.fit();
    return true;
  }

  rmsDeg() {
    return 360 * Math.sqrt(this.points.reduce((sum, p) => sum + (p.turns - this.turnsAt(p.at)) ** 2, 0) / this.points.length);
  }

  /** The same curve in the form every HoloDisc encoder uses. */
  spiral(): TimingResult["fit"] {
    const { sectorMm } = MEDIA[this.format];
    const sectors = this.capacity;
    const samples = Array.from({ length: 49 }, (_, i) => sectors * i / 48);
    const target = samples.map((n) => this.turnsAt(n));
    let v = [this.values[0], Math.sqrt(this.values[0] ** 2 + this.values[1] * sectorMm * sectors / Math.PI), 0, 0, 0];
    const make = (q: number[]) => ({
      format: this.format, kind: "", mediaId: "", hub: "", sectors, sectorLengthMm: sectorMm,
      inner: q[0], outer: q[1], pitch: [q[2], q[3], q[4]] as const,
    });
    const curve = (q: number[]) => {
      const track = fittedSpiral(make(q), 8192);
      const turns = samples.map((n) => Math.abs(track.locateSector(n).thetaRad) / (2 * Math.PI));
      const middle = turns.reduce((a, b) => a + b) / turns.length;
      return turns.map((t) => t - middle);
    };
    const middle = target.reduce((a, b) => a + b) / target.length;
    const steps = [1e-4, 1e-4, 1e-6, 1e-6, 1e-6];
    let worst = Infinity;
    for (let pass = 0; pass < 6; pass++) {
      const now = curve(v);
      const miss = now.map((t, i) => target[i] - middle - t);
      worst = Math.max(...miss.map(Math.abs));
      if (worst < 1e-5) break;
      const columns = v.map((_, k) => {
        const q = v.slice(); q[k] += steps[k];
        return curve(q).map((t, i) => t - now[i]);
      });
      const normal = columns.map((a, i) => columns.map((b, j) =>
        a.reduce((sum, x, k) => sum + x * b[k], 0) * (i === j ? 1 + 1e-10 : 1)));
      const change = solve(normal, columns.map((a) => [a.reduce((sum, x, k) => sum + x * miss[k], 0)]));
      v = v.map((q, k) => q + change[k][0] * steps[k]);
    }
    if (!(worst < 0.003)) throw new TimingError("mismatch", "The measured track does not match a disc spiral.");
    const { inner, outer, pitch } = make(v);
    return { sectors, sectorLengthMm: sectorMm, inner, outer, pitch };
  }
}

function alternate(reference: number, target: number, pairs = PAIRS) {
  const lbas = [reference];
  for (let i = 0; i < pairs; i++) lbas.push(target, reference);
  return lbas;
}

function gapsOf(times: TimingReply) {
  const gaps: number[] = [];
  for (let i = 0; i + 2 < times.length; i += 2) {
    const a = times[i], b = times[i + 2];
    if (a !== null && b !== null) gaps.push(b - a);
  }
  return gaps;
}

/** Drives one measurement. Run each yielded step, pass back its times, and repeat until done. */
export function* measureSpiral(options: TimingOptions): Generator<TimingStep, TimingResult, TimingReply> {
  const { format, readable, capacity } = options;
  const { preferred } = MEDIA[format];
  const lag = READ_LAG[format], block = READ_BLOCK[format];
  const align = (lba: number) => Math.round(lba / block) * block;
  const first = align(readable * 0.01), last = align(readable * 0.985);
  if (!(readable > 20000 && capacity >= readable)) throw new TimingError("unreadable", "This disc has too little data to measure.");
  const reference = align(readable * 0.5);

  // Find a read speed that keeps the spindle at one rate across the disc.
  const speeds = [...new Set(options.speeds)].filter((s) => s > 0)
    .sort((a, b) => Math.abs(Math.log(a / preferred)) - Math.abs(Math.log(b / preferred)));
  let period = 0, kBps = 0, sawCache = false;
  for (const speed of speeds.slice(0, 5)) {
    yield { type: "speed", kBps: speed, progress: 0.01 };
    yield { type: "read", lbas: alternate(reference, last, 6), progress: 0.02 };
    const found: number[] = [];
    for (const centre of [first, reference, last].map((n, i) => align(n + (1 - i) * 9000))) {
      const lbas = [centre];
      for (let i = 0; i < 24; i++) lbas.push(align(centre + (i % 2 ? -1 : 1) * (400 + (i * 2909) % 8000)), centre);
      let rotation: ReturnType<typeof rotationPeriod> = null;
      for (let attempt = 0; attempt < 3 && !rotation; attempt++) {
        const gaps = gapsOf(yield { type: "read", lbas, progress: 0.04 });
        // No disc turns in under 5 ms at these speeds; faster answers came from memory.
        if (gaps.length && median(gaps) < 5) { sawCache = true; break; }
        rotation = rotationPeriod(gaps);
        if (rotation && rotation.jitterTurns > 0.06) rotation = null;
      }
      if (!rotation) break;
      found.push(rotation.period);
    }
    if (found.length === 3 && Math.max(...found) / Math.min(...found) < 1.02) {
      period = found[1]; kBps = speed;
      break;
    }
  }
  if (!kBps) {
    throw sawCache
      ? new TimingError("cached", "This drive answers from its memory, so it cannot time the disc.")
      : new TimingError("speed", "This drive did not hold a steady speed.");
  }

  const solver = new SpiralSolver(format, reference + lag, capacity);
  const candidates: number[] = [];
  for (let step = 6; step < readable; step = Math.ceil(step * 1.12)) {
    for (const lba of [align(reference + step), align(reference - step)]) if (lba >= first && lba <= last) candidates.push(lba);
  }
  candidates.push(first, last);
  const spread = Array.from({ length: POSITIONS }, (_, i) => {
    // Even steps in radius, not in sectors.
    const r = 25 + 33 * i / (POSITIONS - 1);
    const share = (r * r - 625) / (58 * 58 - 625);
    return align(first + (last - first) * share);
  });
  let misses = 0, limit = SAFE_TURNS;
  const tried = new Set<number>();
  for (let count = 0; count < 90; count++) {
    const open = candidates.filter((lba) => !tried.has(lba))
      .map((lba) => ({ lba, sigma: solver.uncertainty(lba + lag) }));
    const ends = Math.max(solver.uncertainty(first + lag), solver.uncertainty(last + lag));
    let lba: number | undefined;
    if (ends > 0.01) {
      // Reach as far as the whole-turn count stays certain.
      lba = open.filter((c) => c.sigma < limit).sort((a, b) => b.sigma - a.sigma)[0]?.lba;
      if (lba === undefined) throw new TimingError("unsteady", "The drive's timing changed too much during the measurement.");
    } else {
      const gap = (n: number) => Math.min(...solver.points.map((p) => Math.abs(p.at - lag - n)));
      lba = spread.filter((n) => !tried.has(n) && gap(n) > readable * 0.008).sort((a, b) => gap(b) - gap(a))[0];
      if (lba === undefined) break;
    }
    tried.add(lba);
    const times: TimingReply = yield {
      type: "read", lbas: alternate(reference, lba),
      progress: Math.min(0.97, 0.06 + 0.9 * solver.points.length / (POSITIONS + 8)),
    };
    const phase = alternatingPhase(times, period);
    if (phase && Math.abs(phase.period / period - 1) < 0.03) period = phase.period;
    if (!phase || phase.sigma > 0.02 || !solver.add(lba + lag, phase.turns, phase.sigma)) {
      // One marked or badly timed area must not decide the whole result.
      if (++misses > 10) throw new TimingError("unsteady", "The drive's timing changed too much during the measurement.");
      limit = Math.max(0.03, limit * 0.8);
    }
  }
  const rmsDeg = solver.rmsDeg();
  if (solver.points.length < 14 || rmsDeg > 2.5) {
    throw new TimingError("mismatch", "The measured track does not match a disc spiral.");
  }
  return { fit: solver.spiral(), rmsDeg, positions: solver.points.length, kBps };
}
