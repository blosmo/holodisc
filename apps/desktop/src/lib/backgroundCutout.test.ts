import assert from "node:assert/strict";
import { test } from "vitest";
import { cutSolidBackdrop, extrudePlacement, extrudeSilhouetteTo3DMesh, isDiscArtwork } from "./backgroundCutout";
import { fitParallax, placeFaceInDiscPlane } from "./parallax";
import { composeBurnField } from "./studioBurn";
import { createDocumentFromTemplate, createShapeLayer } from "./studioEngine";

const SIZE = 256;
type Colour = [number, number, number];

function draw(paint: (x: number, y: number) => Colour) {
  const rgba = new Uint8ClampedArray(SIZE * SIZE * 4);
  for (let i = 0; i < SIZE * SIZE; i++) {
    rgba.set([...paint(i % SIZE - SIZE / 2 + 0.5, SIZE / 2 - 0.5 - Math.floor(i / SIZE)), 255], i * 4);
  }
  return rgba;
}

const black: Colour = [0, 0, 0], white: Colour = [255, 255, 255];
const onBlack = { bgR: 0, bgG: 0, bgB: 0 }, onWhite = { bgR: 255, bgG: 255, bgB: 255 };
/** A disc label: a closed outer ring, and a bar at the top right only. */
const label = draw((x, y) => {
  const r = Math.hypot(x, y);
  return (r > 112 && r < 120) || (x > 20 && x < 70 && y > 60 && y < 80) ? white : black;
});
const alphaAt = (cut: { rgba: Uint8ClampedArray; width: number; height: number }, x: number, y: number) =>
  cut.rgba[((Math.round(cut.height / 2 - y)) * cut.width + Math.round(cut.width / 2 + x)) * 4 + 3];

test("a closed outer ring does not fill the picture inside it", () => {
  const cut = cutSolidBackdrop(label, SIZE, SIZE, onBlack);
  assert.equal(cut.recommendedMode, "extrude3D");
  assert.equal(alphaAt(cut, 116, 0), 255);
  assert.equal(alphaAt(cut, 45, 70), 255);
  assert.equal(alphaAt(cut, -45, 70), 0);
});

test("the middle of a letter O stays open in a dark logo on white", () => {
  const cut = cutSolidBackdrop(draw((x, y) => {
    const r = Math.hypot(x / 1.4, y);
    return r > 40 && r < 70 ? black : white;
  }), SIZE, SIZE, onWhite);
  assert.equal(alphaAt(cut, 0, 0), 0);
  assert.equal(alphaAt(cut, 0, 55), 255);
});

test("a tiny spot in the backdrop colour is noise, not a gap", () => {
  const cut = cutSolidBackdrop(draw((x, y) =>
    Math.max(Math.abs(x), Math.abs(y)) < 60 && !(Math.abs(x) < 1 && Math.abs(y) < 1) ? white : black), SIZE, SIZE, onBlack);
  assert.equal(alphaAt(cut, 0, 0), 255);
});

test("a photo keeps an area that matches its backdrop", () => {
  const cut = cutSolidBackdrop(draw((x, y) => {
    const r = Math.hypot(x, y);
    if (r > 100 || r < 30) return white;
    return [110 + x, 110 + y, 60 + 40 * Math.sin(x / 9) + 40 * Math.cos(y / 7)];
  }), SIZE, SIZE, onWhite);
  assert.equal(cut.recommendedMode, "photoDepth");
  assert.equal(alphaAt(cut, 0, 0), 255);
});

test("a disc label lies flat over the whole disc, other graphics keep their pose", () => {
  const cut = cutSolidBackdrop(label, SIZE, SIZE, onBlack);
  assert.ok(isDiscArtwork(cut));
  assert.deepEqual(extrudePlacement(cut).pose, { coverZoom: 1, yaw3DDeg: 0, pitch3DDeg: 0 });
  const badge = cutSolidBackdrop(draw((x, y) => Math.hypot(x, y) < 110 ? white : black), SIZE, SIZE, onBlack);
  const frame = cutSolidBackdrop(draw((x, y) =>
    Math.max(Math.abs(x), Math.abs(y)) < 100 && Math.max(Math.abs(x), Math.abs(y)) > 90 ? white : black), SIZE, SIZE, onBlack);
  for (const cutout of [badge, frame]) assert.equal(extrudePlacement(cutout).pose.coverZoom, 0.72);
});

test("the face of a disc label lies in the disc plane, so every Blu-ray view shows it in the same place", () => {
  const cut = cutSolidBackdrop(label, SIZE, SIZE, onBlack);
  const { cut: settings, pose, depth } = extrudePlacement(cut);
  assert.equal(depth, "face");
  const customMesh = extrudeSilhouetteTo3DMesh(cut.rgba, cut.width, cut.height, { ...settings, thickness: 0.3, bevel: 0 });
  const layer = createShapeLayer("star", { kind: "model3D", modelId: undefined, fillMode: "cover", ...pose, customMesh });
  const doc = { ...createDocumentFromTemplate("starter"), format: "bdr" as const };
  const placed = placeFaceInDiscPlane(doc, layer);
  assert.deepEqual(placeFaceInDiscPlane({ ...doc, format: "dvdr" }, layer), placed);
  let front = -Infinity;
  for (let i = 2; i < customMesh.positions.length; i += 3) front = Math.max(front, customMesh.positions[i]);
  assert.equal(placed.depthScale, layer.depthScale);
  assert.ok(Math.abs(placed.zOffsetMm + front * 58 * 0.2) < 0.05);
  assert.ok(fitParallax(doc, layer).depthScale > 2);
});

for (const format of ["dvdr", "bdr"] as const) {
  test(`a disc label stays readable and upright in the ${format} image`, () => {
    const cut = cutSolidBackdrop(label, SIZE, SIZE, onBlack);
    const { cut: settings, pose } = extrudePlacement(cut);
    const layer = createShapeLayer("star", {
      kind: "model3D", modelId: undefined, fillMode: "cover", ...pose,
      customMesh: extrudeSilhouetteTo3DMesh(cut.rgba, cut.width, cut.height, { ...settings, thickness: 0.3, bevel: 0 }),
    });
    const field = composeBurnField({
      ...createDocumentFromTemplate("starter"), layers: [layer], format, span: "full",
      ...(format === "dvdr" ? { mediaPreset: "dvdR47" as const } : {}),
    });
    const at = (x: number, y: number) => {
      const ri = Math.floor((Math.hypot(x, y) - field.rMinMm) / (field.rMaxMm - field.rMinMm) * field.radialBins);
      const turn = (Math.atan2(y, x) / (2 * Math.PI) + 1) % 1;
      return field.field[ri * field.angularBins + Math.floor(turn * field.angularBins)];
    };
    const mm = 58 / 120;
    assert.ok(at(45 * mm, 70 * mm) > 0.4);
    assert.equal(at(-45 * mm, 70 * mm), 0);
    assert.equal(at(45 * mm, -70 * mm), 0);
    assert.ok(at(116 * mm, 0) > 0.3);
    assert.equal(at(95 * mm, 0), 0);
  });
}
