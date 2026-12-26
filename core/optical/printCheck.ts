import { discLibrary, MAX_READ_AHEAD, profileStock, withReadAhead, type DiscProfile } from "./discProfiles";
import { fittedSpiral, type SpiralFit } from "./mediaStock";

// Finds out why a printed picture came out twisted. It compares a photo of the disc with the
// picture that was burned, once for each mistake a pack can hold. It only reports. The person
// decides about the pack. No browser or Node dependencies: the Mac app runs the same file.

export const INNER_MM = 24, OUTER_MM = 58;
/** Cells of the burned picture kept with a burn: rings from the hub out, steps around the disc. */
export const PRINT_RINGS = 100, PRINT_STEPS = 360;
const N = PRINT_RINGS * PRINT_STEPS, TILE_RINGS = 4, TILE_STEPS = 24, TILES = TILE_RINGS * TILE_STEPS;

/** Where the disc is in the photo, in pixels. The radius is the outer rim, 60 mm. */
export interface Outline { x: number; y: number; radius: number }
export type Finding =
  | { kind: "straight" }
  | { kind: "delay"; readAhead: number }
  | { kind: "twist"; twistDeg: number }
  | { kind: "product"; name: string };
export interface PrintCause { finding: Finding; profile: DiscProfile }
export interface PrintCheck {
  /** Null when the photo does not settle it. */
  cause: PrintCause | null;
  score: number;
  /** Score of the best different cause. */
  next: number;
  outline: Outline;
  /** Where each part of the picture lies in the photo. For `redraw`. */
  match: { pose: number[]; side: number; start: number; turn: number[] };
}

/** Averages a burned field into the small copy a burn keeps, one byte per cell. */
export function printReference(field: { field: ArrayLike<number>; radialBins: number; angularBins: number; rMinMm: number; rMaxMm: number }): Uint8Array {
  const { radialBins: rings, angularBins: steps, rMinMm, rMaxMm } = field, sum = new Float32Array(N), out = new Uint8Array(N);
  const per = 4;
  for (let r = 0; r < PRINT_RINGS * per; r++) {
    const mm = INNER_MM + (r + 0.5) / (PRINT_RINGS * per) * (OUTER_MM - INNER_MM);
    const row = Math.floor((mm - rMinMm) / (rMaxMm - rMinMm) * rings);
    if (row < 0 || row >= rings) continue;
    for (let t = 0; t < PRINT_STEPS * per; t++) {
      sum[Math.floor(r / per) * PRINT_STEPS + Math.floor(t / per)] += field.field[row * steps + Math.floor((t + 0.5) / (PRINT_STEPS * per) * steps)];
    }
  }
  for (let i = 0; i < N; i++) out[i] = Math.round(255 * Math.max(0, Math.min(1, sum[i] / per ** 2)));
  return out;
}

/**
 * How far each ring turns when a picture made for one track lands on another, in degrees.
 * The picture cell at this extra angle is what the disc shows.
 */
export function trackTurn(burned: SpiralFit, real: SpiralFit): Float32Array {
  const a = fittedSpiral(burned, 8192), b = fittedSpiral(real, 8192);
  const end = Math.min(burned.sectors, real.sectors);
  const out = Float32Array.from({ length: PRINT_RINGS }, (_, i) => {
    const mm = INNER_MM + (i + 0.5) / PRINT_RINGS * (OUTER_MM - INNER_MM);
    let lo = 0, hi = end;
    for (let j = 0; j < 30; j++) { const mid = (lo + hi) / 2; if (b.locateSector(mid).radiusMm < mm) lo = mid; else hi = mid; }
    return (a.locateSector(lo).thetaRad - b.locateSector(lo).thetaRad) * 180 / Math.PI;
  });
  const first = out[0];
  return out.map((v) => v - first);
}

const gap = (a: Float32Array, b: Float32Array) => {
  let lo = Infinity, hi = -Infinity;
  for (let i = 0; i < a.length; i++) { const d = a[i] - b[i]; lo = Math.min(lo, d); hi = Math.max(hi, d); }
  return hi - lo;
};

/** Beyond this a picture is wound into rings, and a photo cannot tell causes apart. */
const MOST_TURN = 540;
/** Causes closer than this look the same on a disc. */
const SAME_TURN = 14;

/**
 * Every recorder writes clockwise, seen from the shiny side. So the photo has only one possible
 * direction. Trying both would let the mirror image of a symmetric design pass for the opposite fault.
 */
const PHOTO_SIDE = -1;

interface Candidate extends PrintCause { turn: Float32Array }

/** Every mistake to test, the likely ones first. Causes that look the same are listed once. */
export function printCauses(burned: DiscProfile): Candidate[] {
  const from = profileStock(burned), list: Candidate[] = [];
  const add = (finding: Finding, profile: DiscProfile) => {
    const turn = trackTurn(from, profileStock(profile));
    if (gap(turn, new Float32Array(PRINT_RINGS)) > MOST_TURN || list.some((c) => gap(c.turn, turn) < SAME_TURN)) return;
    list.push({ finding, profile, turn });
  };
  add({ kind: "straight" }, burned);
  if (burned.format !== "cdr700") for (let n = 0; n <= MAX_READ_AHEAD; n++) add({ kind: "delay", readAhead: n }, withReadAhead(burned, n));
  for (const d of [15, 30, 45]) for (const twistDeg of [burned.twistDeg - d, burned.twistDeg + d]) {
    if (Math.abs(twistDeg) <= 45) add({ kind: "twist", twistDeg }, { ...burned, twistDeg });
  }
  for (const p of discLibrary) if (p.kind === burned.kind) {
    add({ kind: "product", name: p.name }, { ...burned, sectors: p.sectors, innerMm: p.innerMm, outerMm: p.outerMm, pitch: p.pitch, twistDeg: 0, readAhead: undefined });
  }
  return list;
}

/** Subtracts the local mean and evens out the local contrast, so light and colour do not count. */
function flatten(gray: Float32Array, w: number, h: number, half: number) {
  const sums = (f: (v: number) => number) => {
    const s = new Float64Array((w + 1) * (h + 1));
    for (let y = 0; y < h; y++) { let row = 0; for (let x = 0; x < w; x++) { row += f(gray[y * w + x]); s[(y + 1) * (w + 1) + x + 1] = s[y * (w + 1) + x + 1] + row; } }
    return s;
  };
  const one = sums((v) => v), two = sums((v) => v * v), out = new Float32Array(w * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const x0 = Math.max(0, x - half), x1 = Math.min(w, x + half + 1), y0 = Math.max(0, y - half), y1 = Math.min(h, y + half + 1);
    const box = (s: Float64Array) => (s[y1 * (w + 1) + x1] - s[y0 * (w + 1) + x1] - s[y1 * (w + 1) + x0] + s[y0 * (w + 1) + x0]) / ((x1 - x0) * (y1 - y0));
    const mean = box(one), spread = Math.sqrt(Math.max(0, box(two) - mean * mean)) + 4;
    out[y * w + x] = Math.max(-2, Math.min(2, (gray[y * w + x] - mean) / spread));
  }
  return out;
}

interface View { data: Float32Array; w: number; h: number; perMm: number }
/** The photo at a fixed scale around the disc. */
function view(gray: Uint8Array, w: number, h: number, o: Outline, perMm: number): View {
  const side = Math.ceil(136 * perMm), step = o.radius / 60 / perMm, x0 = o.x - side / 2 * step, y0 = o.y - side / 2 * step;
  const out = new Float32Array(side * side).fill(-1), sub = Math.max(1, Math.min(6, Math.ceil(step)));
  /** The photo under one cell, or -1 when part of it lies outside. */
  const cell = (x: number, y: number) => {
    let s = 0;
    for (let j = 0; j < sub; j++) for (let i = 0; i < sub; i++) {
      const px = Math.floor(x0 + (x + (i + 0.5) / sub) * step), py = Math.floor(y0 + (y + (j + 0.5) / sub) * step);
      if (px < 0 || py < 0 || px >= w || py >= h) return -1;
      s += gray[py * w + px];
    }
    return s;
  };
  let sum = 0, seen = 0;
  for (let y = 0; y < side; y++) for (let x = 0; x < side; x++) {
    const s = cell(x, y);
    if (s >= 0) { out[y * side + x] = s / sub ** 2; sum += out[y * side + x]; seen++; }
  }
  const mean = sum / Math.max(1, seen), known = out.map((v) => v < 0 ? mean : v);
  const flat = flatten(known, side, side, Math.round(2.6 * perMm));
  for (let i = 0; i < flat.length; i++) if (out[i] < 0) flat[i] = NaN;
  return { data: flat, w: side, h: side, perMm };
}

/** Centre in mm from the outline, size, stretch, perspective, depth. */
type Pose = number[];
const START: Pose = [0, 0, 1, 0, 0, 0, 0, 0];

/** Rings and steps skipped in a quick look. */
function unwrap(v: View, m: Pose, skip: number, out: Float32Array) {
  const [cx, cy, s, e1, e2, px, py, k] = m;
  for (let r = skip >> 1; r < PRINT_RINGS; r += skip) {
    const mm = INNER_MM + (r + 0.5) / PRINT_RINGS * (OUTER_MM - INNER_MM), q = s * (1 + k * (mm - 41) / 17);
    for (let t = 0; t < PRINT_STEPS; t += skip) {
      const X = mm * COS[t], Y = mm * SIN[t], d = q / (1 + px * X + py * Y);
      const x = Math.floor((cx + ((1 + e1) * X + e2 * Y) * d) * v.perMm + v.w / 2), y = Math.floor((cy + (e2 * X + (1 - e1) * Y) * d) * v.perMm + v.h / 2);
      out[r * PRINT_STEPS + t] = x >= 0 && y >= 0 && x < v.w && y < v.h ? v.data[y * v.w + x] : NaN;
    }
  }
}
const COS = Float64Array.from({ length: PRINT_STEPS }, (_, t) => Math.cos((t + 0.5) / PRINT_STEPS * 2 * Math.PI));
const SIN = Float64Array.from({ length: PRINT_STEPS }, (_, t) => Math.sin((t + 0.5) / PRINT_STEPS * 2 * Math.PI));

const A = new Float64Array(TILES), B = new Float64Array(TILES), C = new Float64Array(TILES), M = new Float64Array(TILES);
/** Agreement per tile, whatever its sign: light can turn a bright line dark across the disc. */
function agree(photo: Float32Array, ref: Float32Array, turn: Float32Array, side: number, start: number, skip: number) {
  A.fill(0); B.fill(0); C.fill(0); M.fill(0);
  for (let r = skip >> 1; r < PRINT_RINGS; r += skip) {
    const tiles = Math.floor(r * TILE_RINGS / PRINT_RINGS) * TILE_STEPS, base = r * PRINT_STEPS;
    let j = Math.round(turn[r] + start) % PRINT_STEPS; if (j < 0) j += PRINT_STEPS;
    for (let t = 0; t < PRINT_STEPS; t += skip) {
      const v = photo[base + t];
      if (v === v) {
        const w = ref[base + j], n = tiles + ((t * TILE_STEPS / PRINT_STEPS) | 0);
        A[n] += v * w; B[n] += v * v; C[n] += w * w; M[n]++;
      }
      j += side * skip; if (j >= PRINT_STEPS) j -= PRINT_STEPS; else if (j < 0) j += PRINT_STEPS;
    }
  }
  let x = 0, y = 0;
  const least = 375 / skip ** 2 / 2;
  for (let n = 0; n < TILES; n++) if (M[n] > least) { x += A[n] * A[n]; y += B[n] * C[n]; }
  return y > 0 ? Math.sqrt(x / y) : 0;
}

/** The burned picture, flattened the same way as the photo. */
function flatReference(ref: Uint8Array, blur: number) {
  const perMm = 4, side = 136 * perMm, plane = new Float32Array(side * side);
  for (let y = 0; y < side; y++) for (let x = 0; x < side; x++) {
    const X = (x + 0.5 - side / 2) / perMm, Y = (y + 0.5 - side / 2) / perMm, r = Math.hypot(X, Y);
    const ring = Math.floor((r - INNER_MM) / (OUTER_MM - INNER_MM) * PRINT_RINGS);
    if (ring < 0 || ring >= PRINT_RINGS) continue;
    const step = Math.floor(((Math.atan2(Y, X) / (2 * Math.PI)) % 1 + 1) % 1 * PRINT_STEPS);
    plane[y * side + x] = ref[ring * PRINT_STEPS + step];
  }
  const flat = flatten(plane, side, side, Math.round(2.6 * perMm)), out = new Float32Array(N);
  unwrap({ data: flat, w: side, h: side, perMm }, START, 1, out);
  return blur ? soften(out) : out;
}
function soften(a: Float32Array) {
  const out = new Float32Array(N);
  for (let r = 0; r < PRINT_RINGS; r++) {
    const from = Math.max(0, r - 1), to = Math.min(PRINT_RINGS - 1, r + 1);
    for (let t = 0; t < PRINT_STEPS; t++) {
      let s = 0;
      for (let q = from; q <= to; q++) for (let e = -1; e <= 1; e++) s += a[q * PRINT_STEPS + (t + e + PRINT_STEPS) % PRINT_STEPS];
      out[r * PRINT_STEPS + t] = s / (3 * (to - from + 1));
    }
  }
  return out;
}

/** Rough positions kept for each cause, and causes that get the sharp look. */
const STARTS = 8, CLOSE_LOOKS = 4;

export interface Fit { score: number; pose: Pose; side: number; start: number }
const STEPS: Pose = [0.8, 0.8, 0.02, 0.012, 0.012, 0.0004, 0.0004, 0.02];
const LIMITS: Pose = [4, 4, 0.08, 0.12, 0.12, 0.003, 0.003, 0.08];
const MOVES = STEPS.flatMap((step, i) => [{ i, by: -step }, { i, by: step }]);

function refine(v: View, ref: Float32Array, turn: Float32Array, from: Fit, skip: number, rounds: number, first: number): Fit {
  const buffer = new Float32Array(N);
  let best = from, size = first;
  unwrap(v, best.pose, skip, buffer);
  best = { ...best, score: agree(buffer, ref, turn, best.side, best.start, skip) };
  /** The best small turn of the disc in this pose, or the fit it started from. */
  const nudge = (now: Fit, pose: Pose) => {
    let better = now;
    for (const dt of [0, -1, 1, -2, 2]) {
      const score = agree(buffer, ref, turn, now.side, now.start + dt, skip);
      if (score > better.score) better = { ...now, score, pose, start: now.start + dt };
    }
    return better;
  };
  for (let round = 0; round < rounds; round++) {
    let moved = false;
    for (const { i, by } of MOVES) for (let go = 0; go < 4; go++) {
      const pose = best.pose.slice(); pose[i] += size * by;
      if (Math.abs(pose[i] - START[i]) > LIMITS[i]) break;
      unwrap(v, pose, skip, buffer);
      const better = nudge(best, pose);
      if (better === best) break;
      best = better; moved = true;
    }
    if (!moved) size /= 2;
    if (size < 0.06) break;
  }
  return best;
}

/** The best view of the disc for each cause. Every cause gets the same freedom. */
export function fitCauses(gray: Uint8Array, w: number, h: number, reference: Uint8Array, outline: Outline, turns: readonly Float32Array[], side: number) {
  const coarse = view(gray, w, h, outline, 2), fine = view(gray, w, h, outline, 6);
  const rough = flatReference(reference, 1), sharp = flatReference(reference, 0);
  const buffer = new Float32Array(N), tops: Fit[][] = turns.map(() => []);
  for (const x of [-2, 0, 2]) for (const y of [-2, 0, 2]) for (const s of [0.96, 0.98, 1, 1.02, 1.04]) {
    const pose = [x, y, s, 0, 0, 0, 0, 0];
    unwrap(coarse, pose, 3, buffer);
    turns.forEach((turn, i) => {
      const top = tops[i];
      for (let start = 0; start < PRINT_STEPS; start += 3) {
        const score = agree(buffer, rough, turn, side, start, 3);
        if (top.length < STARTS || score > top[top.length - 1].score) {
          const near = top.findIndex((t) => Math.abs(((t.start - start + 540) % 360) - 180) <= 9 && t.pose[0] === x && t.pose[1] === y);
          if (near >= 0) { if (top[near].score >= score) continue; top.splice(near, 1); }
          const at = top.findIndex((t) => t.score < score);
          top.splice(at < 0 ? top.length : at, 0, { score, pose, side, start }); top.length = Math.min(top.length, STARTS);
        }
      }
    });
  }
  const quick = tops.map((top, i) => top.map((t) => refine(coarse, rough, turns[i], t, 3, 6, 1)).toSorted((a, b) => b.score - a.score).slice(0, 2)
    .map((t) => refine(coarse, rough, turns[i], t, 2, 6, 0.5)).toSorted((a, b) => b.score - a.score));
  // Only causes that can still win get the slow, sharp look.
  const cut = quick.map((q) => q[0].score).toSorted((a, b) => b - a)[Math.min(CLOSE_LOOKS, quick.length) - 1];
  const fits = quick.map((q, i) => q[0].score < cut ? { ...q[0], score: 0 }
    : q.map((t) => refine(fine, sharp, turns[i], t, 1, 12, 0.5)).toSorted((a, b) => b.score - a.score)[0]);
  return { fits, again: (turn: Float32Array, from: Fit) => refine(fine, sharp, turn, from, 1, 4, 0.25) };
}

/** Refuse below this score or this lead. Set with simulated and real photos: see docs/PRINT_CHECK.md. */
const LEAST_SCORE = 0.3, LEAST_LEAD = 1.35;
/** A smaller twist than this is hard to see and not worth another disc. */
const STRAIGHT_DEG = 5;
const RIVAL_TURN = 22;

export function checkPrint(gray: Uint8Array, w: number, h: number, reference: Uint8Array, burned: DiscProfile, outline: Outline): PrintCheck {
  if (gray.length !== w * h || reference.length !== N || !(outline.radius >= 200)) throw new Error("Use a larger photo of the whole disc.");
  const causes = printCauses(burned), { fits, again } = fitCauses(gray, w, h, reference, outline, causes.map((c) => c.turn), PHOTO_SIDE);
  const order = fits.map((_, i) => i).toSorted((a, b) => fits[b].score - fits[a].score);
  let best = fits[order[0]], { finding, profile, turn } = causes[order[0]];
  if (finding.kind === "straight" || finding.kind === "twist") {
    // Twist has no fixed steps, so close in on it.
    const centre = profile.twistDeg;
    let twistDeg = centre;
    for (const move of [-6, 6, -3, 3, -1, 1]) for (let go = 0; go < 3; go++) {
      const trial = twistDeg + move;
      if (Math.abs(trial) > 45 || Math.abs(trial - centre) > 12) break;
      const bent = trackTurn(profileStock(burned), profileStock({ ...burned, twistDeg: trial })), fit = again(bent, best);
      if (fit.score <= best.score) break;
      best = fit; twistDeg = trial; turn = bent;
    }
    finding = Math.abs(twistDeg - burned.twistDeg) < STRAIGHT_DEG ? { kind: "straight" } : { kind: "twist", twistDeg };
    profile = finding.kind === "straight" ? burned : { ...burned, twistDeg };
  }
  // A neighbour that turns almost the same way is the same answer, not a rival.
  const next = Math.max(0, ...causes.map((c, i) => gap(c.turn, turn) > RIVAL_TURN ? fits[i].score : 0));
  const sure = best.score >= LEAST_SCORE && best.score >= LEAST_LEAD * next;
  const [x, y, size] = best.pose, mm = outline.radius / 60;
  return {
    cause: sure ? { finding, profile } : null, score: best.score, next,
    outline: { x: outline.x + x * mm, y: outline.y + y * mm, radius: outline.radius * size },
    match: { pose: best.pose, side: best.side, start: best.start, turn: Array.from(turn) },
  };
}

/**
 * The photo drawn the way the design is drawn, `size` pixels wide, RGBA. With `straight`, each ring
 * is turned back by the fault that was found, so the person can compare it with the design.
 */
export function redraw(photo: Uint8ClampedArray, w: number, h: number, outline: Outline, { match }: PrintCheck, size: number, straight: boolean) {
  const out = new Uint8ClampedArray(size * size * 4), perMm = outline.radius / 60, [cx, cy, s, e1, e2, px, py, k] = match.pose;
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    const dx = (x + 0.5) / size * 120 - 60, dy = 60 - (y + 0.5) / size * 120, mm = Math.hypot(dx, dy);
    if (mm < INNER_MM || mm >= OUTER_MM) continue;
    const ring = Math.min(PRINT_RINGS - 1, Math.floor((mm - INNER_MM) / (OUTER_MM - INNER_MM) * PRINT_RINGS));
    const angle = match.side * (Math.atan2(dy, dx) - (match.start + (straight ? match.turn[ring] : 0)) * Math.PI / 180);
    const X = mm * Math.cos(angle), Y = mm * Math.sin(angle), d = s * (1 + k * (mm - 41) / 17) / (1 + px * X + py * Y);
    const u = Math.floor(outline.x + (cx + ((1 + e1) * X + e2 * Y) * d) * perMm), v = Math.floor(outline.y + (cy + (e2 * X + (1 - e1) * Y) * d) * perMm);
    if (u < 0 || v < 0 || u >= w || v >= h) continue;
    const from = (v * w + u) * 4, to = (y * size + x) * 4;
    out[to] = photo[from]; out[to + 1] = photo[from + 1]; out[to + 2] = photo[from + 2]; out[to + 3] = 255;
  }
  return out;
}

/** The kept copy of the burned picture, drawn the same way. */
export function drawReference(reference: Uint8Array, size: number) {
  const out = new Uint8ClampedArray(size * size * 4);
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    const dx = (x + 0.5) / size * 120 - 60, dy = 60 - (y + 0.5) / size * 120, mm = Math.hypot(dx, dy);
    if (mm < INNER_MM || mm >= OUTER_MM) continue;
    const ring = Math.floor((mm - INNER_MM) / (OUTER_MM - INNER_MM) * PRINT_RINGS), step = Math.floor((Math.atan2(dy, dx) / (2 * Math.PI) + 1) % 1 * PRINT_STEPS);
    const to = (y * size + x) * 4;
    out[to] = out[to + 1] = out[to + 2] = 28 + reference[ring * PRINT_STEPS + step] * 0.89; out[to + 3] = 255;
  }
  return out;
}
