import { describe, expect, it } from "vitest";
import type { ComposedStudioField } from "./studioEngine";
import {
  createBlankPreviewField,
  deserializeFieldPreview,
  serializeFieldPreview,
} from "./isoPreview";

function makeTestField(R = 16, A = 32): ComposedStudioField {
  const total = R * A;
  const field = new Float32Array(total);
  const tintMap = new Uint8Array(total);
  const depthMap = new Float32Array(total);
  for (let i = 0; i < total; i++) {
    field[i] = (i % 10) / 10;
    tintMap[i] = i % 7;
    depthMap[i] = ((i % 20) / 10) - 1;
  }
  return {
    radialBins: R,
    angularBins: A,
    views: 8,
    binsPerView: A / 8,
    viewOfBin: new Uint16Array(A),
    rMinMm: 24,
    rMaxMm: 58,
    field,
    tintMap,
    depthMap,
    layerCount: 1,
    activeCoverage: 0.5,
  } as unknown as ComposedStudioField;
}

describe("isoPreview sidecar", () => {
  it("round-trips a ComposedStudioField preview", () => {
    const src = makeTestField(16, 32);
    const json = serializeFieldPreview(src, 16, 32);
    const restored = deserializeFieldPreview(json, makeTestField(8, 16));
    expect(restored).not.toBeNull();
    expect(restored!.radialBins).toBe(16);
    expect(restored!.angularBins).toBe(32);
    expect(restored!.rMinMm).toBe(24);
    expect(restored!.rMaxMm).toBe(58);
    expect(restored!.tintMap[5]).toBe(src.tintMap[5]);
    expect(restored!.field[3]).toBeCloseTo(src.field[3], 2);
    expect(restored!.depthMap[7]).toBeCloseTo(src.depthMap[7], 1);
  });

  it("returns null on malformed or incompatible sidecar JSON", () => {
    const base = makeTestField(8, 16);
    expect(deserializeFieldPreview("not json", base)).toBeNull();
    expect(deserializeFieldPreview(JSON.stringify({ version: 2 }), base)).toBeNull();
  });

  it("creates a blank fallback field when no sidecar exists", () => {
    const blank = createBlankPreviewField(makeTestField(16, 32));
    expect(blank.field.every((v) => v === 0)).toBe(true);
    expect(blank.tintMap.every((v) => v === 0)).toBe(true);
  });
});
