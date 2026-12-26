import { expect, test } from "vitest";
import { fittedSpiral, lookupStock, mediaStocks, stockFit } from "./mediaStock";
import { createCdGeometry } from "./cd";
import { buildIsoImage, planIso } from "./isoWriter";
import { projectMultiviewField, starMesh } from "./multiview";

test("one CD media code matches three products, never a unique calibration", () => {
  const id = "97:26.66";
  expect(lookupStock("CD-R", id, undefined, 359844).map((m) => m.name)).toEqual(["cmc1579", "cmc1744", "maxell-cd-r-700"]);
  expect(lookupStock("CD-R", "97m26s66f", "CD-R 80 CWLHT-1744 DL14")).toMatchObject([{ name: "cmc1744" }]);
  expect(lookupStock("CD-R", id, "other")).toEqual([]);
  expect(lookupStock("CD-R", id, undefined, 359845)).toEqual([]);
  expect(lookupStock("CD-RW", id)).toEqual([]);
});

test("disc type, full IDs and revisions constrain matches", () => {
  expect(lookupStock("DVD-R", "TYG03", undefined, 2298496)).toMatchObject([
    { name: "tyg03" },
  ]);
  expect(lookupStock("DVD+R", "TYG03")).toEqual([]);
  expect(lookupStock("DVD+R", "CMC MAG M01")).toHaveLength(4);
  expect(lookupStock("BD-R", "VERBAT IMe")).toHaveLength(2);
  expect(lookupStock("BD-R", "RITEK BR3-001")).toHaveLength(0);
  expect(lookupStock("BD-R", "CMC MAG BA5")).toHaveLength(1);
  expect(lookupStock("BD-R", "MAG BA5")).toHaveLength(0);
  expect(lookupStock("DVD+R", "")).toHaveLength(0);
  expect(() => stockFit("tyg03", "cdr700")).toThrow();
  expect(() => stockFit("constructor", "cdr700")).toThrow();
});

test("all fitted endpoints survive random access and remain independent of capacity", () => {
  expect(Object.keys(mediaStocks)).toHaveLength(36);
  for (const fit of Object.values(mediaStocks)) {
    const g = fittedSpiral(fit);
    expect(g.locateSector(fit.sectors).radiusMm).toBeCloseTo(fit.outer, 9);
    expect(g.locateSector(0).radiusMm).toBeCloseTo(fit.inner, 9);
    expect(() => g.locateSector(fit.sectors + 1)).toThrow();
    if (fit.mediaId)
      expect(lookupStock(fit.kind, fit.mediaId, fit.hub)).toHaveLength(1);
  }
  expect(() =>
    planIso({
      format: "dvdr",
      mode: "hologram",
      clusters: 71723,
      dvdStock: mediaStocks.tyg03,
    }),
  ).toThrow();
});

test("constant pitch CD agrees with analytic turns and CIRC lookahead", () => {
  const stock = mediaStocks.cmc1744;
  const g = createCdGeometry({ stock });
  const pitch =
    (Math.PI * (stock.outer ** 2 - stock.inner ** 2)) / (stock.sectors * 16);
  for (const frame of [359840 * 98 + 107, 1111, 15000000, 0]) {
    const r = Math.sqrt(
      stock.inner ** 2 + (pitch * 16 * (frame + 0.5)) / (98 * Math.PI),
    );
    expect(g.locateFrame(frame).thetaRad / (2 * Math.PI)).toBeCloseTo(
      -(r - stock.inner) / pitch,
      6,
    );
  }
});

test("each ISO renderer uses the requested fit for artwork", () => {
  const field = projectMultiviewField(starMesh(), {
    views: 1,
    radialBins: 16,
    angularBins: 256,
  });
  for (let i = 0; i < field.field.length; i++)
    field.field[i] = i % 16 < 8 ? 1 : 0;
  for (const options of [
    { format: "bdr", fittedBdStock: mediaStocks["bd-r-ritek-10x"] },
    { format: "cdr700", cdCalibration: { stock: mediaStocks.cmc1579 } },
    { format: "dvdr", dvdStock: mediaStocks.tyg03 },
  ] as const) {
    const base = {
      mode: "hologram",
      format: options.format,
      clusters: 8,
      field,
      createdAt: new Date(0),
    } as const;
    const standard = buildIsoImage(base);
    const fitted = buildIsoImage({ ...base, ...options });
    expect(fitted.slice(65536).some((n, i) => n !== standard[65536 + i])).toBe(
      true,
    );
  }
});

test("a picture reads on every disc the way it was drawn", () => {
  // The recorder moves clockwise, seen from the shiny side. Angles in a design grow counterclockwise.
  // So the next sector on every disc must sit at a smaller angle, or the print is mirrored.
  for (const fit of Object.values(mediaStocks)) {
    const g = fittedSpiral(fit), step = fit.sectorLengthMm / fit.inner;
    expect(g.locateSector(1).thetaRad - g.locateSector(0).thetaRad, fit.kind).toBeCloseTo(-step, 2);
  }
});

test("a DVD twist turns with its picture, so older packs stay straight", () => {
  const fit = mediaStocks.tyg03, at = (correctionDegPerMm: number) => fittedSpiral({ ...fit, correctionDegPerMm }).locateSector(1_000_000);
  const { radiusMm, thetaRad } = at(1);
  expect(thetaRad - at(0).thetaRad).toBeCloseTo((-(radiusMm - fit.inner) * Math.PI) / 180, 9);
});
