/**
 * Phase-1 grating solver: maps a desired tangential period, brilliance and a
 * TIR dark-field mask onto verified 1-7PP Q byte carriers. Phase 1 treats the
 * scrambled user bytes as the modulator input (the LDC/BIS interleave is
 * modelled as a fixed permutation); Phase 2 is specified by the
 * `Tier2LdcBisPlanner` interface below.
 */
import { analyzeBytePattern, PRESET_BYTE_PATTERNS, type BytePattern } from "./channel";
import { diffractOrder, spectrumToCieXyzSrgb, transitionsToUm } from "./optics";
import { CHANNEL_BIT_LENGTH_NM, TRACK_PITCH_UM } from "./params";

export interface CarrierProfile {
  id: string;
  label: string;
  bytes: number[];
  /** Dominant tangential period (mark + space) in µm. */
  periodUm: number;
  dominantRun: number;
  /** Share of runs equal to the dominant run (grating purity). */
  purity: number;
  transitionDensity: number;
  /** Fraction of first-order spectral energy escaping into air. */
  escapingFraction: number;
  tirFraction: number;
  /** First-order colour at Δu = 0.6. */
  hex: string;
  preset: boolean;
}

function profileOf(id: string, label: string, bytes: number[], preset: boolean, withSpectrum: boolean): CarrierProfile {
  const { waveform } = analyzeBytePattern(bytes, { frames: 1, dcControl: false });
  const counts = waveform.histogram.counts;
  const purity = waveform.histogram.total ? counts[waveform.dominantRun] / waveform.histogram.total : 0;
  const spectrum = withSpectrum
    ? spectrumToCieXyzSrgb(transitionsToUm(waveform.transitions), (waveform.channelBits.length * CHANNEL_BIT_LENGTH_NM) / 1000, {
        fractionSamples: 24,
      })
    : null;
  const periodUm = (2 * waveform.meanRunT * CHANNEL_BIT_LENGTH_NM) / 1000;
  // Without the full spectrum, estimate: visible first order escapes when λ < Λ.
  const escapeEstimate = Math.min(1, Math.max(0, (periodUm * 1000 - 400) / 300));
  return {
    id,
    label,
    bytes,
    periodUm,
    dominantRun: waveform.dominantRun,
    purity,
    transitionDensity: waveform.transitionDensity,
    escapingFraction: spectrum ? spectrum.escapingFraction : escapeEstimate,
    tirFraction: spectrum ? spectrum.tirFraction : 1 - escapeEstimate,
    hex: spectrum ? spectrum.hex : "#000000",
    preset,
  };
}

let presetCache: CarrierProfile[] | null = null;
let libraryCache: CarrierProfile[] | null = null;

export function presetCarrierProfiles(): CarrierProfile[] {
  presetCache ??= PRESET_BYTE_PATTERNS.map((p: BytePattern) => profileOf(p.id, p.label, [...p.bytes], true, true));
  return presetCache;
}

/** Presets plus every repeated single byte whose 17PP stream is a clean grating. */
export function carrierLibrary(): CarrierProfile[] {
  if (libraryCache) return libraryCache;
  const singles: CarrierProfile[] = [];
  for (let b = 0; b < 256; b++) {
    const p = profileOf(`b${b.toString(16).padStart(2, "0")}`, `0x${b.toString(16).toUpperCase().padStart(2, "0")}`, [b], false, false);
    if (p.purity >= 0.95) singles.push(p);
  }
  libraryCache = [...presetCarrierProfiles(), ...singles];
  return libraryCache;
}

/** The carrier with the least escaping first-order energy (TIR black). */
export function darkFieldCarrier(): CarrierProfile {
  return presetCarrierProfiles().reduce((a, b) => (b.escapingFraction < a.escapingFraction ? b : a));
}

/** The longest clean period: brightest, widest escaping +1 order. */
export function brightCarrier(): CarrierProfile {
  return carrierLibrary().reduce((a, b) => (b.periodUm * b.purity > a.periodUm * a.purity ? b : a));
}

export interface GratingCellRequest {
  /** Desired tangential period Λt (µm). */
  targetPeriodUm: number;
  /** 0 = black, 1 = full carrier duty. */
  brilliance: number;
  /** Force the TIR dark field regardless of brilliance. */
  dark?: boolean;
}

export interface GratingCell {
  carrier: CarrierProfile;
  filler: CarrierProfile;
  /** Fraction of bytes taken from the carrier (rest is dark filler). */
  duty: number;
  periodErrorUm: number;
  /** +1 order polar angle (deg) at 550 nm, normal incidence, or null if trapped. */
  plusOneAngleDeg: number | null;
}

export function solveGratingCell(request: GratingCellRequest): GratingCell {
  const filler = darkFieldCarrier();
  if (request.dark || request.brilliance <= 0) {
    return { carrier: filler, filler, duty: 0, periodErrorUm: 0, plusOneAngleDeg: null };
  }
  let best = carrierLibrary()[0];
  let bestScore = Infinity;
  for (const c of carrierLibrary()) {
    const score = Math.abs(c.periodUm - request.targetPeriodUm) / request.targetPeriodUm + (1 - c.purity) * 0.5 - (c.preset ? 0.02 : 0);
    if (score < bestScore) {
      bestScore = score;
      best = c;
    }
  }
  const order = diffractOrder([0, 0], 0.55, TRACK_PITCH_UM, best.periodUm, 0, 0, 1);
  return {
    carrier: best,
    filler,
    duty: Math.min(1, Math.max(0, request.brilliance)),
    periodErrorUm: best.periodUm - request.targetPeriodUm,
    plusOneAngleDeg: order.polarDeg,
  };
}

/**
 * Write `bytesPerCell` Q bytes per cell. Carrier and filler alternate in whole
 * pattern repeats (error-diffused by duty) so neither carrier is broken mid-run.
 */
export function generateCarrierStream(cells: GratingCell[], bytesPerCell: number): Uint8Array {
  const out = new Uint8Array(cells.length * bytesPerCell);
  let o = 0;
  for (const cell of cells) {
    let error = 0;
    let written = 0;
    while (written < bytesPerCell) {
      error += cell.duty;
      const useCarrier = error >= 0.5;
      if (useCarrier) error -= 1;
      const bytes = useCarrier ? cell.carrier.bytes : cell.filler.bytes;
      const reps = Math.max(1, Math.round(8 / bytes.length));
      for (let r = 0; r < reps; r++) {
        for (const b of bytes) {
          if (written >= bytesPerCell) break;
          out[o++] = b;
          written++;
        }
      }
    }
  }
  return out;
}

/* --------------------------------------------- Phase 2 (specification) -- */

/**
 * Phase-2 full-stack planner. A BD-R cluster is 496 recording frames; the
 * 64 KiB payload + EDC is spread by the RS(248, 216) long-distance code
 * (LDC, 304 codewords → 75 392 bytes) and interleaved with the 1 488-byte
 * burst-indicator subcode (BIS, RS(62, 30)). Every frame carries 1240 bits
 * plus 28 DC-control bits that the drive chooses, so only the frames whose
 * channel bits are reachable through the trellis can be designed.
 *
 * The planner searches the inverse problem: choose 216 information bytes per
 * LDC codeword so the 32 parity bytes, the BIS bytes and the drive's DC bits
 * still land on the desired run-length grating. In practice 431 of the 496
 * frames can be designed; the remaining frames hold BIS/parity-dominated
 * columns and are treated as noise in the hologram budget.
 */
export interface Tier2LdcBisPlanner {
  readonly framesPerCluster: 496;
  readonly designedFrames: 431;
  readonly ldcCode: { n: 248; k: 216 };
  /** Channel bits per BIS column the trellis must traverse. */
  readonly bisChannelBitsPerColumn: 69;
  /** Desired channel waveform for one cluster (962 136 bits incl. run-in/out). */
  planCluster(targetChannelBits: Uint8Array, psn: number): Tier2ClusterPlan;
}

export interface Tier2ClusterPlan {
  psn: number;
  /** 65 536-byte user payload to hand to the burner. */
  payload: Uint8Array;
  /** Per-frame Hamming distance between target and predicted channel bits. */
  frameErrors: Uint16Array;
  designedFrameMask: Uint8Array;
}
