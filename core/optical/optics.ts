/**
 * Grating optics of the recorded mark pattern: order classification at the
 * cover-layer interface, 2-D grating equation for the spiral track lattice,
 * the NRZI edge-phasor power spectrum and CIE 1931 colour synthesis.
 */
import {
  CHANNEL_BIT_LENGTH_NM,
  DVD_TRACK_PITCH_UM,
  POLYCARBONATE_N,
  TRACK_PITCH_UM,
} from "./params";

export type OrderClass = "escaping" | "tir_waveguide" | "evanescent";

/**
 * |u∥| < 1 leaves into air; 1 ≤ |u∥| < n is trapped by total internal
 * reflection in the polycarbonate cover (dark field); ≥ n is evanescent.
 */
export function classifyOrder(uParallelX: number, uParallelY: number, n = POLYCARBONATE_N): OrderClass {
  const u = Math.hypot(uParallelX, uParallelY);
  if (u < 1) return "escaping";
  if (u < n) return "tir_waveguide";
  return "evanescent";
}

export interface DiffractedOrder {
  mr: number;
  mt: number;
  /** Grating frequency (1/µm) along radial and tangential axes. */
  fr: number;
  ft: number;
  u: [number, number];
  magnitude: number;
  class: OrderClass;
  /** Polar angle from the disc normal in air (deg) for escaping orders. */
  polarDeg: number | null;
  /** Polar angle inside the polycarbonate (deg) for non-evanescent orders. */
  internalPolarDeg: number | null;
  /** Azimuth of the order in the (radial, tangential) frame (deg). */
  azimuthDeg: number;
}

/**
 * u∥,d = u∥,i + λ0 (f_r, f_t) with f_r = m_r/Λr − m_t Δs/(Λr Λt) and
 * f_t = m_t/Λt (all lengths in µm). Δs is the inter-track slip of the
 * tangential pattern between neighbouring turns, which tilts the lattice.
 */
export function diffractOrder(
  incidentU: [number, number],
  lambdaUm: number,
  radialPitchUm: number,
  tangentialPeriodUm: number,
  interTrackSlipUm: number,
  mr: number,
  mt: number,
  n = POLYCARBONATE_N,
): DiffractedOrder {
  const fr = mr / radialPitchUm - (mt * interTrackSlipUm) / (radialPitchUm * tangentialPeriodUm);
  const ft = mt / tangentialPeriodUm;
  const u: [number, number] = [incidentU[0] + lambdaUm * fr, incidentU[1] + lambdaUm * ft];
  const magnitude = Math.hypot(u[0], u[1]);
  const cls = classifyOrder(u[0], u[1], n);
  const deg = 180 / Math.PI;
  return {
    mr,
    mt,
    fr,
    ft,
    u,
    magnitude,
    class: cls,
    polarDeg: magnitude < 1 ? Math.asin(magnitude) * deg : null,
    internalPolarDeg: magnitude < n ? Math.asin(magnitude / n) * deg : null,
    azimuthDeg: Math.atan2(u[1], u[0]) * deg,
  };
}

/** Transition positions (µm) of an NRZI channel stream. */
export function transitionsToUm(transitions: number[], channelBitNm = CHANNEL_BIT_LENGTH_NM): number[] {
  return transitions.map((index) => (index * channelBitNm) / 1000);
}

/**
 * Edge-phasor spectrum of a binary mark track: each NRZI edge x_k contributes
 * a step of alternating sign, so the reflectance spectrum is
 * S(f) = |Σ_k (−1)^k e^{−2πi f x_k}|² / ((2πf)² L) · exp(−(2πf σ_edge)²).
 */
export function computeEdgePhasorSpectrum(
  nrziTransitionsUm: number[],
  totalLenUm: number,
  edgeSigmaUm: number,
  freqsPerUm: number[],
): Float64Array {
  const out = new Float64Array(freqsPerUm.length);
  for (let j = 0; j < freqsPerUm.length; j++) {
    const f = freqsPerUm[j];
    if (f <= 0) {
      out[j] = 0;
      continue;
    }
    const w = 2 * Math.PI * f;
    let re = 0;
    let im = 0;
    for (let k = 0; k < nrziTransitionsUm.length; k++) {
      const sign = k % 2 === 0 ? 1 : -1;
      const phase = -w * nrziTransitionsUm[k];
      re += sign * Math.cos(phase);
      im += sign * Math.sin(phase);
    }
    out[j] = ((re * re + im * im) / (w * w * totalLenUm)) * Math.exp(-((w * edgeSigmaUm) ** 2));
  }
  return out;
}

export function linspace(start: number, stop: number, count: number): number[] {
  if (count === 1) return [start];
  return Array.from({ length: count }, (_, i) => start + ((stop - start) * i) / (count - 1));
}

/* ---------------------------------------------------------- Colour ---- */

function piecewiseGaussian(x: number, mu: number, s1: number, s2: number): number {
  const t = (x - mu) / (x < mu ? s1 : s2);
  return Math.exp(-0.5 * t * t);
}

/**
 * CIE 1931 2° standard observer colour-matching functions, using the
 * Wyman–Sloan–Shirley (2013) multi-lobe fit (max error < 1% of peak).
 */
export function cie1931(lambdaNm: number): [number, number, number] {
  const x =
    1.056 * piecewiseGaussian(lambdaNm, 599.8, 37.9, 31.0) +
    0.362 * piecewiseGaussian(lambdaNm, 442.0, 16.0, 26.7) -
    0.065 * piecewiseGaussian(lambdaNm, 501.1, 20.4, 26.2);
  const y = 0.821 * piecewiseGaussian(lambdaNm, 568.8, 46.9, 40.5) + 0.286 * piecewiseGaussian(lambdaNm, 530.9, 16.3, 31.1);
  const z = 1.217 * piecewiseGaussian(lambdaNm, 437.0, 11.8, 36.0) + 0.681 * piecewiseGaussian(lambdaNm, 459.0, 26.0, 13.8);
  return [x, y, z];
}

export function xyzToLinearSrgb([x, y, z]: [number, number, number]): [number, number, number] {
  return [
    3.2406 * x - 1.5372 * y - 0.4986 * z,
    -0.9689 * x + 1.8758 * y + 0.0415 * z,
    0.0557 * x - 0.204 * y + 1.057 * z,
  ];
}

function encodeSrgb(c: number): number {
  const v = Math.min(1, Math.max(0, c));
  return v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055;
}

export function linearToHex(rgb: [number, number, number]): string {
  return (
    "#" +
    rgb
      .map((c) =>
        Math.round(encodeSrgb(c) * 255)
          .toString(16)
          .padStart(2, "0"),
      )
      .join("")
      .toUpperCase()
  );
}

/** Hex preview of a single spectral line, normalised to its brightest channel. */
export function wavelengthToHex(lambdaNm: number): string {
  const rgb = xyzToLinearSrgb(cie1931(lambdaNm)).map((c) => Math.max(0, c)) as [number, number, number];
  const max = Math.max(...rgb, 1e-9);
  return linearToHex(rgb.map((c) => c / max) as [number, number, number]);
}

export const VISIBLE_NM = linspace(400, 700, 61);

export interface SpectrumColor {
  xyz: [number, number, number];
  linearRgb: [number, number, number];
  hex: string;
  peakWavelengthNm: number;
  /** Fraction of first-order spectral energy that escapes into air. */
  escapingFraction: number;
  /** Fraction trapped as a TIR waveguide mode (dark field). */
  tirFraction: number;
  evanescentFraction: number;
  /** Per-wavelength diffracted power toward the observer (normalised). */
  spectralPower: number[];
}

export interface SpectrumColorOptions {
  /** |Δu∥| between illumination and observer (sets f = Δu/λ). */
  deltaU?: number;
  edgeSigmaUm?: number;
  n?: number;
  /** Frequency samples per wavelength for the energy-fraction integral. */
  fractionSamples?: number;
}

/**
 * Colour of the tangential first order seen at |Δu∥| = deltaU: each visible
 * wavelength picks spatial frequency f = Δu/λ of S(f), weighted by the CIE
 * observer under an equal-energy illuminant. Energy fractions integrate S(f)
 * over f ∈ (0, n/λ] at normal incidence, splitting at 1/λ (air escape) and n/λ.
 */
export function spectrumToCieXyzSrgb(
  nrziTransitionsUm: number[],
  totalLenUm: number,
  options: SpectrumColorOptions = {},
): SpectrumColor {
  const deltaU = options.deltaU ?? 0.6;
  const sigma = options.edgeSigmaUm ?? 0.02;
  const n = options.n ?? POLYCARBONATE_N;
  const samples = options.fractionSamples ?? 48;
  const lambdasUm = VISIBLE_NM.map((nm) => nm / 1000);
  const power = Array.from(computeEdgePhasorSpectrum(nrziTransitionsUm, totalLenUm, sigma, lambdasUm.map((l) => deltaU / l)));
  const xyz: [number, number, number] = [0, 0, 0];
  let peak = 0;
  let peakNm = VISIBLE_NM[0];
  for (let i = 0; i < VISIBLE_NM.length; i++) {
    const [x, y, z] = cie1931(VISIBLE_NM[i]);
    xyz[0] += x * power[i];
    xyz[1] += y * power[i];
    xyz[2] += z * power[i];
    if (power[i] > peak) {
      peak = power[i];
      peakNm = VISIBLE_NM[i];
    }
  }
  const norm = Math.max(xyz[1], 1e-12);
  const xyzN: [number, number, number] = [xyz[0] / norm, xyz[1] / norm, xyz[2] / norm];
  const linear = xyzToLinearSrgb(xyzN);
  const maxC = Math.max(...linear.map((c) => Math.max(c, 0)), 1e-9);
  const display = linear.map((c) => Math.max(0, c) / maxC) as [number, number, number];

  let escaping = 0;
  let trapped = 0;
  let evanescent = 0;
  for (const lambda of lambdasUm) {
    const fMax = (n * 1.35) / lambda;
    const freqs = linspace(fMax / samples, fMax, samples);
    const spec = computeEdgePhasorSpectrum(nrziTransitionsUm, totalLenUm, sigma, freqs);
    for (let k = 0; k < freqs.length; k++) {
      const u = freqs[k] * lambda;
      if (u < 1) escaping += spec[k];
      else if (u < n) trapped += spec[k];
      else evanescent += spec[k];
    }
  }
  const total = Math.max(escaping + trapped + evanescent, 1e-12);
  const peakPower = Math.max(...power, 1e-12);
  return {
    xyz: xyzN,
    linearRgb: display,
    hex: linearToHex(display),
    peakWavelengthNm: peakNm,
    escapingFraction: escaping / total,
    tirFraction: trapped / total,
    evanescentFraction: evanescent / total,
    spectralPower: power.map((p) => p / peakPower),
  };
}

export interface TrackOrderBudget {
  pitchUm: number;
  escapingFraction: number;
  tirFraction: number;
  evanescentFraction: number;
  /** Incidence (deg from normal, radial plane) where visible light first escapes. */
  firstEscapeIncidenceDeg: number | null;
}

/**
 * Radial first-order budget of the track lattice over the visible band and a
 * cone of illumination angles (0–80°, in the radial plane, both signs).
 */
export function trackOrderBudget(pitchUm: number, n = POLYCARBONATE_N): TrackOrderBudget {
  let escaping = 0;
  let trapped = 0;
  let evanescent = 0;
  let firstEscape: number | null = null;
  for (let deg = 0; deg <= 80; deg += 2) {
    const ui = Math.sin((deg * Math.PI) / 180);
    for (const sign of [-1, 1]) {
      for (const nm of VISIBLE_NM) {
        const order = diffractOrder([sign * ui, 0], nm / 1000, pitchUm, 1, 0, 1, 0, n);
        const weight = Math.cos((deg * Math.PI) / 180) * cie1931(nm)[1];
        if (order.class === "escaping") {
          escaping += weight;
          if (firstEscape === null) firstEscape = deg;
        } else if (order.class === "tir_waveguide") trapped += weight;
        else evanescent += weight;
      }
    }
  }
  const total = escaping + trapped + evanescent;
  return {
    pitchUm,
    escapingFraction: escaping / total,
    tirFraction: trapped / total,
    evanescentFraction: evanescent / total,
    firstEscapeIncidenceDeg: firstEscape,
  };
}

export interface BdDvdComparison {
  bd: TrackOrderBudget;
  dvd: TrackOrderBudget;
  /** DVD escaping energy divided by BD escaping energy (glare ratio). */
  glareRatio: number;
  /** Tangential pattern fractions (same carrier, BD vs DVD channel bit). */
  pattern?: { bd: SpectrumColor; dvd: SpectrumColor };
}

/** Compare BD-R (0.32 µm) and DVD (0.74 µm) track glare / TIR trapping. */
export function compareBdVsDvdTir(transitions?: number[], channelBits?: number): BdDvdComparison {
  const bd = trackOrderBudget(TRACK_PITCH_UM);
  const dvd = trackOrderBudget(DVD_TRACK_PITCH_UM);
  const result: BdDvdComparison = {
    bd,
    dvd,
    glareRatio: dvd.escapingFraction / Math.max(bd.escapingFraction, 1e-9),
  };
  if (transitions && channelBits) {
    const DVD_CHANNEL_BIT_NM = 133.3;
    result.pattern = {
      bd: spectrumToCieXyzSrgb(transitionsToUm(transitions), (channelBits * CHANNEL_BIT_LENGTH_NM) / 1000),
      dvd: spectrumToCieXyzSrgb(transitionsToUm(transitions, DVD_CHANNEL_BIT_NM), (channelBits * DVD_CHANNEL_BIT_NM) / 1000),
    };
  }
  return result;
}
