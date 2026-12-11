import { describe, expect, it } from "vitest";
import { analyzeBytePattern } from "./channel";
import {
  cie1931,
  classifyOrder,
  compareBdVsDvdTir,
  computeEdgePhasorSpectrum,
  diffractOrder,
  linspace,
  spectrumToCieXyzSrgb,
  trackOrderBudget,
  transitionsToUm,
  wavelengthToHex,
} from "./optics";
import { CHANNEL_BIT_LENGTH_NM, DVD_TRACK_PITCH_UM, TRACK_PITCH_UM } from "./params";

describe("classifyOrder", () => {
  it("splits escaping, TIR waveguide and evanescent at 1 and n", () => {
    expect(classifyOrder(0, 0)).toBe("escaping");
    expect(classifyOrder(0.99, 0)).toBe("escaping");
    expect(classifyOrder(1, 0)).toBe("tir_waveguide");
    expect(classifyOrder(0.8, 0.8)).toBe("tir_waveguide");
    expect(classifyOrder(1.6, 0)).toBe("evanescent");
    expect(classifyOrder(1.2, 0, 1.1)).toBe("evanescent");
  });
});

describe("diffractOrder", () => {
  it("traps the BD radial first order at normal incidence but not DVD's", () => {
    for (const nm of [400, 550, 700]) {
      expect(diffractOrder([0, 0], nm / 1000, TRACK_PITCH_UM, 1, 0, 1, 0).class).not.toBe("escaping");
      expect(diffractOrder([0, 0], nm / 1000, DVD_TRACK_PITCH_UM, 1, 0, 1, 0).class).toBe("escaping");
    }
  });

  it("follows the grating equation incl. inter-track slip", () => {
    const o = diffractOrder([0.1, -0.2], 0.5, 0.32, 1.2, 0.3, 1, 1);
    const fr = 1 / 0.32 - 0.3 / (0.32 * 1.2);
    expect(o.fr).toBeCloseTo(fr, 12);
    expect(o.ft).toBeCloseTo(1 / 1.2, 12);
    expect(o.u[0]).toBeCloseTo(0.1 + 0.5 * fr, 12);
    expect(o.u[1]).toBeCloseTo(-0.2 + 0.5 / 1.2, 12);
  });

  it("returns polar angles for escaping orders", () => {
    const o = diffractOrder([0, 0], 0.55, 0.32, 1.1, 0, 0, 1);
    expect(o.class).toBe("escaping");
    expect(o.polarDeg).toBeCloseTo((Math.asin(0.5) * 180) / Math.PI, 6);
    expect(diffractOrder([0, 0], 0.55, 0.32, 0.3, 0, 0, 1).polarDeg).toBeNull();
  });
});

describe("edge-phasor spectrum", () => {
  const w = analyzeBytePattern([0x11], { frames: 1, dcControl: false }).waveform;
  const x = transitionsToUm(w.transitions);
  const L = (w.channelBits.length * CHANNEL_BIT_LENGTH_NM) / 1000;

  it("peaks at the 6T grating frequency", () => {
    const freqs = linspace(0.2, 3, 561);
    const s = computeEdgePhasorSpectrum(x, L, 0.0, freqs);
    let best = 0;
    for (let i = 1; i < s.length; i++) if (s[i] > s[best]) best = i;
    expect(freqs[best]).toBeCloseTo(1 / (12 * 0.0745), 1);
  });

  it("is non-negative, zero at f = 0 and damped by edge jitter", () => {
    const freqs = [0, 0.5, 1.1185, 2.2];
    const sharp = computeEdgePhasorSpectrum(x, L, 0, freqs);
    const soft = computeEdgePhasorSpectrum(x, L, 0.05, freqs);
    expect(sharp[0]).toBe(0);
    for (let i = 0; i < freqs.length; i++) {
      expect(sharp[i]).toBeGreaterThanOrEqual(0);
      expect(soft[i]).toBeLessThanOrEqual(sharp[i] + 1e-12);
    }
  });

  it("matches a single step's analytic 1/(2πf)² L envelope", () => {
    const s = computeEdgePhasorSpectrum([0], 10, 0, [1]);
    expect(s[0]).toBeCloseTo(1 / ((2 * Math.PI) ** 2 * 10), 12);
  });
});

describe("colour and TIR budgets", () => {
  it("CIE 1931 fit peaks near 555 nm for ȳ", () => {
    expect(cie1931(555)[1]).toBeGreaterThan(0.99);
    expect(cie1931(700)[1]).toBeLessThan(0.01);
    expect(wavelengthToHex(650)).toMatch(/^#FF/);
  });

  it("long carriers escape more than dense 2T/3T carriers", () => {
    const run = (bytes: number[]) => {
      const wf = analyzeBytePattern(bytes, { frames: 1, dcControl: false }).waveform;
      return spectrumToCieXyzSrgb(transitionsToUm(wf.transitions), (wf.channelBits.length * CHANNEL_BIT_LENGTH_NM) / 1000);
    };
    const six = run([0x11]);
    const dense = run([0x77, 0x9d, 0xe7, 0x79, 0xde]);
    expect(six.escapingFraction).toBeGreaterThan(dense.escapingFraction);
    expect(six.escapingFraction + six.tirFraction + six.evanescentFraction).toBeCloseTo(1, 9);
    expect(six.hex).toMatch(/^#[0-9A-F]{6}$/);
    expect(six.peakWavelengthNm).toBeGreaterThanOrEqual(400);
  });

  it("BD-R track glare is far below DVD", () => {
    const bd = trackOrderBudget(TRACK_PITCH_UM);
    const dvd = trackOrderBudget(DVD_TRACK_PITCH_UM);
    expect(bd.escapingFraction).toBeLessThan(dvd.escapingFraction / 3);
    expect(bd.firstEscapeIncidenceDeg).toBeGreaterThan(0);
    expect(dvd.firstEscapeIncidenceDeg).toBe(0);
    const cmp = compareBdVsDvdTir();
    expect(cmp.glareRatio).toBeGreaterThan(3);
  });
});
