import { expect, test } from "vitest";
import { discLibrary, withReadAhead } from "./discProfiles";
import { checkPrint, drawReference, fitCauses, printCauses, printReference, redraw, PRINT_RINGS, PRINT_STEPS, INNER_MM, OUTER_MM } from "./printCheck";

const pack = discLibrary.find((p) => p.kind === "DVD-R")!;
/** A lopsided design: thin spokes at uneven angles, cut by arcs. */
const design = (mm: number, deg: number) => {
  const a = ((deg % 360) + 360) % 360;
  return [10, 47, 71, 128, 190, 214, 301].some((s, i) => Math.abs(a - s) * mm < 60 && mm > 26 + i * 2) || (Math.abs(mm - 40) < 1 && a > 100 && a < 230) || (Math.abs(mm - 50) < 1 && a < 80) ? 1 : 0;
};
const reference = (draw = design) => {
  const radialBins = 200, angularBins = 720;
  const field = Float32Array.from({ length: radialBins * angularBins }, (_, i) => draw(24 + (Math.floor(i / angularBins) + 0.5) * 0.17, (i % angularBins + 0.5) / 2));
  return printReference({ field, radialBins, angularBins, rMinMm: 24, rMaxMm: 58 });
};
/** A tilted, unevenly lit photo of that design on a disc whose track differs by `turn`. */
function photo(turn: Float32Array, side: number, draw = design, light = (a: number) => Math.cos(a - 1)) {
  const size = 760, gray = new Uint8Array(size * size);
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    let X = (x - 386) / 6, Y = (y - 372) / 6; const d = 1 / (1 - 0.0005 * X); X *= d * 0.98; Y *= d * 1.02;
    const mm = Math.hypot(X, Y), a = Math.atan2(Y, X), ring = Math.floor((mm - INNER_MM) / (OUTER_MM - INNER_MM) * PRINT_RINGS);
    let v = 90 + 40 * Math.cos(2 * a) + (x * 7919 + y * 104729) % 17;
    // The light turns bright lines dark on the far side.
    if (ring >= 0 && ring < PRINT_RINGS) v += 50 * light(a) * draw(mm, side * a * 180 / Math.PI + 33 + turn[ring]);
    gray[y * size + x] = v;
  }
  return { gray, size };
}
const outline = { x: 380, y: 380, radius: 366 };
const causes = printCauses(pack), late = causes.find((c) => c.finding.kind === "delay" && c.finding.readAhead === 1)!;

test("a pack without its drive delay is found and corrected", () => {
  const { gray, size } = photo(late.turn, -1), check = checkPrint(gray, size, size, reference(), pack, outline);
  expect(check.cause?.finding).toEqual({ kind: "delay", readAhead: 1 });
  expect(check.cause!.profile).toEqual(withReadAhead(pack, 1));
  // Straightened, an evenly lit photo is bright where the design is bright.
  const even = photo(late.turn, -1, design, () => 1).gray, want = drawReference(reference(), 200);
  const rgba = Uint8ClampedArray.from({ length: even.length * 4 }, (_, i) => even[i >> 2]);
  const contrast = (straight: boolean) => {
    const got = redraw(rgba, size, size, outline, check, 200, straight), sum = [0, 0], count = [0, 0];
    for (let i = 0; i < got.length; i += 4) if (got[i + 3] && want[i + 3]) { const on = want[i] > 150 ? 1 : 0; sum[on] += got[i]; count[on]++; }
    return sum[1] / count[1] - sum[0] / count[0];
  };
  // Arcs around the hub stay in place under any fault, so the bent photo keeps some contrast.
  expect(contrast(true)).toBeGreaterThan(1.5 * contrast(false));
}, 60_000);

test("plain rings settle nothing, because every track draws them the same", () => {
  const rings = (mm: number) => mm % 10 < 3 ? 1 : 0, { gray, size } = photo(late.turn, -1, rings);
  const turns = [causes[0].turn, late.turn], { fits } = fitCauses(gray, size, size, reference(rings), outline, turns, -1);
  expect(Math.abs(fits[0].score - fits[1].score)).toBeLessThan(0.05);
}, 60_000);

test("the causes start with a right pack and never repeat one", () => {
  expect(causes[0].finding.kind).toBe("straight");
  expect(causes.map((c) => c.finding)).toContainEqual({ kind: "delay", readAhead: 3 });
  expect(printCauses(discLibrary.find((p) => p.kind === "CD-R")!).some((c) => c.finding.kind === "delay")).toBe(false);
  expect(reference().length).toBe(PRINT_RINGS * PRINT_STEPS);
});
