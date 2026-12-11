import { describe, expect, it } from "vitest";
import {
  crystalMesh,
  isWatertight,
  lobeGeometry,
  modelMesh,
  parseObjMesh,
  projectMultiviewField,
  renderView,
  sampleField,
  starMesh,
  torusMesh,
  type Mesh,
} from "./multiview";

function maxRadius(m: Mesh) {
  let r = 0;
  for (let i = 0; i < m.positions.length; i += 3) r = Math.max(r, Math.hypot(m.positions[i], m.positions[i + 1], m.positions[i + 2]));
  return r;
}

describe("procedural meshes", () => {
  it.each([
    ["star", starMesh()],
    ["crystal", crystalMesh()],
    ["torus", torusMesh()],
  ])("%s is watertight and unit-normalised", (_, mesh) => {
    expect(isWatertight(mesh)).toBe(true);
    expect(maxRadius(mesh)).toBeCloseTo(1, 5);
    expect(mesh.indices.length % 3).toBe(0);
    for (const i of mesh.indices) expect(i).toBeLessThan(mesh.positions.length / 3);
  });

  it("star has 5 points × 2 rims", () => {
    expect(starMesh().positions.length / 3).toBe(2 + 20);
    expect(modelMesh("torus").name).toBe("torus");
  });
});

describe("parseObjMesh", () => {
  it("parses triangles, quads, polygons, v/vt/vn and negative indices", () => {
    const obj = `# cube-ish
v 0 0 0
v 2 0 0
v 2 2 0
v 0 2 0
v 1 1 3
vt 0 0
vn 0 0 1
f 1/1/1 2/1/1 3/1/1 4/1/1
f -5 -4 -1
f 2//1 3//1 5//1
f 3 4 5
f 4 1 5`;
    const m = parseObjMesh(obj);
    expect(m.indices.length / 3).toBe(6);
    expect(maxRadius(m)).toBeCloseTo(1, 5);
  });

  it("rejects empty or out-of-range input", () => {
    expect(() => parseObjMesh("v 0 0 0")).toThrow();
    expect(() => parseObjMesh("v 0 0 0\nf 1 2 3")).toThrow();
    expect(() => parseObjMesh("v a b c\nf 1 1 1")).toThrow();
  });
});

describe("multi-view projection", () => {
  it("renders views with coverage that changes with yaw", () => {
    const a = renderView(starMesh(), 0, 64, 64);
    const b = renderView(starMesh(), Math.PI / 2, 64, 64);
    expect(a.coverage).toBeGreaterThan(0.2);
    expect(b.coverage).toBeLessThan(a.coverage);
  });

  it("maps N views onto equal azimuthal sectors in [rMin, rMax]", () => {
    const f = projectMultiviewField(crystalMesh(), { views: 12, rMinMm: 30, rMaxMm: 50, radialBins: 40, angularBins: 240 });
    expect(f.angularBins % 12).toBe(0);
    expect(f.viewOfBin[0]).toBe(0);
    expect(f.viewOfBin[f.angularBins - 1]).toBe(11);
    expect(f.field.length).toBe(40 * f.angularBins);
    expect(sampleField(f, 20, 0)).toBe(0);
    expect(sampleField(f, 60, 0)).toBe(0);
    expect(f.darkFieldRatio).toBeGreaterThan(0);
    expect(f.darkFieldRatio).toBeLessThan(1);
    expect(f.viewSlotDeg).toBeCloseTo(30);
  });

  it("warns about angular blur above 28 views", () => {
    const mesh = torusMesh(24, 8);
    expect(projectMultiviewField(mesh, { views: 24, radialBins: 16, angularBins: 96 }).blurWarning).toBe(false);
    const dense = projectMultiviewField(mesh, { views: 40, radialBins: 16, angularBins: 160 });
    expect(dense.blurWarning).toBe(true);
    expect(dense.crosstalk).toBeGreaterThan(0.9);
  });

  it("evaluates +1 and −1 orders from the same incident ray", () => {
    const deg = 180 / Math.PI;
    const q = 0.55 / 0.894;

    // Normal incidence (90°): mirror-symmetric twins, |+1| === |-1|, separated by 2·asin(λ/Λ).
    const normal = lobeGeometry(90, 0.894);
    expect(normal.plusOneDeg).toBeCloseTo(Math.asin(q) * deg, 9);
    expect(normal.minusOneDeg).toBeCloseTo(normal.plusOneDeg!, 9);
    expect(Math.abs(normal.plusOneDeg! - normal.minusOneDeg!)).toBeCloseTo(0, 9);
    expect(normal.twinSeparationDeg).toBeCloseTo(2 * normal.plusOneDeg!, 9);
    expect(normal.plusOneClass).toBe("escaping");
    expect(normal.minusOneClass).toBe("escaping");

    // Steep off-axis incidence (80°): asymmetric orders with non-zero polar difference and twin separation.
    const ui = -Math.cos((80 * Math.PI) / 180);
    const steep = lobeGeometry(80, 0.894);
    expect(steep.plusOneDeg).toBeCloseTo(Math.asin(ui + q) * deg, 9);
    expect(steep.minusOneDeg).toBeCloseTo(Math.asin(q - ui) * deg, 9);
    expect(Math.abs(steep.plusOneDeg! - steep.minusOneDeg!)).toBeGreaterThan(20);
    expect(steep.twinSeparationDeg).toBeCloseTo((Math.asin(ui + q) + Math.asin(q - ui)) * deg, 9);

    // Raking light (35°): +1 escapes, −1 is trapped in TIR.
    const raking = lobeGeometry(35, 0.894);
    expect(raking.plusOneDeg).toBeCloseTo(Math.asin(Math.cos((35 * Math.PI) / 180) - q) * deg, 9);
    expect(raking.plusOneClass).toBe("escaping");
    expect(raking.minusOneClass).toBe("tir_waveguide");
    expect(raking.minusOneDeg).toBeNull();
    expect(raking.twinSeparationDeg).toBeNull();
    expect(raking.conjugateAzimuthOffsetDeg).toBe(180);
    expect(raking.plusOneDispersionDeg).toBeGreaterThan(5);
  });

  it("rejects an inverted annulus", () => {
    expect(() => projectMultiviewField(starMesh(), { views: 8, rMinMm: 40, rMaxMm: 30 })).toThrow(RangeError);
  });
});
