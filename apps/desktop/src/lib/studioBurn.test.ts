import assert from "node:assert/strict";
import { test } from "vitest";
import { discLibrary } from "@holodisc/optical/discProfiles";
import { mediaFromBytes } from "@holodisc/optical/isoWriter";
import { applyPrintOverrides, printClusters, buildNativeStreamSpec, composeBurnField, imageForSubmission, planSpokesImage, planStudioImage } from "./studioBurn";
import { documentHistory, newHistory } from "./documentHistory";
import { createCalibrationDocument } from "./opticalParity";
import { composeStudioField, composeStudioFramePreviewField, createDocumentFromTemplate, createShapeLayer } from "./studioEngine";
import { studioTargetClusters } from "./studioIso";
import { attachFrames, defaultMotion } from "./projectArtwork";
import { DEFAULT_TILE_GRID } from "./tileWall";

test("DVD writes the selected visible frame instead of the transparent base or a Blu-ray LUT", async () => {
  const layer = createShapeLayer("star", {
    kind: "design2D", modelId: undefined, imageWidth: 4, imageHeight: 4,
    imageAlpha: new Uint8Array(16), imageLuma: new Uint8Array(16), imageInvert: false,
  });
  const original = {
    ...createDocumentFromTemplate("starter"), layers: [layer], format: "dvdr" as const,
    span: "full" as const, smartTrimOuterBlank: true, mediaPreset: "dvdR47" as const,
  };
  const doc = attachFrames(original, [255, 96].map(v => ({
    name: String(v), width: 4, height: 4,
    luma: new Uint8Array(16).fill(v), alpha: new Uint8Array(16).fill(255),
  })), layer.id);
  const selection = { clusters: 9000, mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "outer" as const };
  const blank = planStudioImage({ ...selection, doc: original, field: composeBurnField(original) });
  assert.ok(blank.emptyDvd);
  assert.equal(imageForSubmission(original, blank, false), null);
  assert.equal(imageForSubmission(original, blank, true)?.doc.title, "CALIBRATION");
  const filesOnly = planStudioImage({
    ...selection, doc: original, field: blank.field,
    mediaFiles: [mediaFromBytes("DATA.TXT", Uint8Array.of(42))],
  });
  assert.equal(imageForSubmission(original, filesOnly, false), filesOnly);
  const levels = [];
  for (const dvdFrame of [0, 1]) {
    const field = composeBurnField(doc, dvdFrame);
    const image = planStudioImage({ ...selection, doc, field, dvdFrame });
    assert.ok(!image.emptyDvd);
    const preview = composeStudioFramePreviewField(doc, doc.animation!, dvdFrame, { radialBins: 240, angularBins: 960 });
    const spec = await buildNativeStreamSpec(image);
    assert.ok(spec.fieldU8.every((v, i) => v === Math.round(preview.field[i] * 255)));
    assert.deepEqual(spec.carrierBytes, [0xaa]);
    assert.deepEqual(spec.fillerBytes, [0]);
    assert.equal(spec.usesDirectPhysicalRadius, true);
    assert.equal(spec.animPatternWeights, undefined);
    assert.equal(spec.cellKind, undefined);
    levels.push(spec.fieldU8.reduce((sum, v) => sum + v, 0));
  }
  assert.ok(levels[0] > levels[1] && levels[1] > 0);
  assert.ok(layer.imageAlpha?.every(v => v === 0));
});

test("the calibration shortcut cannot write the open project, animation, wall or either kind of file", async () => {
  const project = {
    ...createDocumentFromTemplate("starter"),
    title: "Private project",
    format: "bdr" as const, mediaPreset: "cmcmagBA5" as const, spiralShearTrimDeg: -10,
    tileGrid: { ...DEFAULT_TILE_GRID, enabled: true },
    smartTrimOuterBlank: true, animation: { ...defaultMotion, mode: "turntable" as const },
    mediaFiles: [mediaFromBytes("PRIVATE.BIN", new Uint8Array(100))],
    diskMixtapeFiles: [{ path: "/private/secret.mov", isoName: "SECRET.MOV", sizeBytes: 12345 }],
  };
  const image = planSpokesImage(project);
  assert.equal(image.doc.title, "CALIBRATION");
  assert.equal(image.doc.spiralShearTrimDeg, -10);
  assert.equal(image.doc.mediaPreset, "cmcmagBA5");
  assert.equal(image.doc.renderStyle, "crispHologram");
  assert.equal(image.doc.tileGrid, undefined);
  assert.equal(image.doc.animation, undefined);
  assert.equal(image.doc.smartTrimOuterBlank, false);
  assert.equal(image.mediaFiles.length + image.diskMixtapeFiles.length, 0);
  assert.equal(image.preview.mediaBandMm, null);
  const spec = await buildNativeStreamSpec(image);
  assert.equal(spec.totalClusters, 56_000);
  assert.equal(spec.volumeId, "CALIBRATION");
  assert.equal(spec.spiralShearTrimDeg, -10);
  assert.equal(spec.mixtapeFiles, undefined);
  assert.deepEqual([spec.rCov0Mm, spec.rCov1Mm], image.plan.coveredRadiusMm);
  assert.ok(spec.rCov1Mm < 32);
  assert.equal(spec.rCov1Mm, image.preview.field.rMaxMm);
  assert.equal(spec.metadataCluster0.length, 65536);
  assert.equal(spec.animPatternIndex, undefined);
  assert.ok(spec.fieldU8.some(b => b > 0));
  assert.equal(project.title, "Private project");
  assert.equal(project.tileGrid.enabled, true);
  assert.equal(project.diskMixtapeFiles.length, 1);
}, 20_000);

test("spokes, ticks and bounding rings use the Mac dimensions, on the selected medium", async () => {
  const image = planSpokesImage({ format: "dvdr", mediaPreset: "dvdR47", spiralShearTrimDeg: 8 });
  const doc = image.doc;
  assert.equal(doc.format, "dvdr");
  assert.equal(doc.mediaPreset, "dvdR47");
  assert.equal(doc.spiralShearTrimDeg, 8);
  assert.equal(doc.span, "quickRing");
  assert.deepEqual(doc.layers.map(l => [l.radiusMm, l.angleDeg, l.scale, l.carrierPeriodUm]), [
    [41, 0, 15, 1.19], [53, 15, 3, 1.02], [26, 15, 6.85, 0.90], [56, 15, 14.70, 0.90],
  ]);
  assert.ok(doc.layers.every(l => l.repeatCount === 12 && l.symmetryMode === "radial" && l.customMesh));
  assert.deepEqual(doc.layers.map(l => l.curveAroundDisc), [false, false, true, true]);
  const spec = await buildNativeStreamSpec(image);
  assert.equal(spec.totalClusters, 9_000);
  assert.equal(spec.format, "dvdr");
  assert.equal(spec.rCov1Mm, image.preview.field.rMaxMm);
  assert.ok(spec.fieldU8.some(b => b > 0));
  const cd = createCalibrationDocument({ format: "cdr700", mediaPreset: "cdR700", spiralShearTrimDeg: 7 });
  assert.equal(cd.spiralShearTrimDeg, 7);
  assert.equal(cd.layers[0].name, "CD-RW Calibration Spoke");
  assert.equal(cd.span, "halfDisc");
}, 20_000);

test("test spokes follow the disc pack, like every other burn", async () => {
  const { hub: _, ...pack } = discLibrary.find((p) => p.id === "library:tyg03")!;
  const project = { ...createDocumentFromTemplate("starter"), format: "dvdr" as const, mediaPreset: "dvdR47" as const,
    spiralShearTrimDeg: 20, discProfile: { ...pack, twistDeg: 12 } };
  const spec = await buildNativeStreamSpec(imageForSubmission(project, null, true)!);
  assert.equal(spec.dvdStock?.inner, pack.innerMm);
  assert.ok(spec.dvdStock!.correctionDegPerMm! > 0);
  assert.equal(spec.dvdEncoding, "balanced-v1");
  assert.equal(spec.spiralShearTrimDeg, 0);
  const other = await buildNativeStreamSpec(imageForSubmission({ ...project, format: "bdr", mediaPreset: "cmcmagBA5" }, null, true)!);
  assert.equal(other.fittedBdStock, undefined);
}, 20_000);

test("ordinary project image keeps file placement, artwork and trim even after a test job is planned", async () => {
  const doc = { ...createCalibrationDocument({ format: "cdr700", mediaPreset: "cdR700", spiralShearTrimDeg: -3 }),
    title: "MY_PROJECT", span: "full" as const, smartTrimOuterBlank: true };
  const field = composeStudioField(doc, { radialBins: 120, angularBins: 240 });
  const diskMixtapeFiles = [{ path: "/local/track.wav", isoName: "TRACK.WAV", sizeBytes: 81920 }];
  const image = planStudioImage({
    doc, field, clusters: studioTargetClusters(doc), mediaPosition: "outer",
    mediaFiles: [], diskMixtapeFiles,
  });
  assert.ok(image.preview.mediaBandMm);
  assert.equal(image.preview.field, field);
  const first = await buildNativeStreamSpec(image);
  const test = planSpokesImage(doc);
  assert.equal(test.preview.mediaBandMm, null);
  const second = await buildNativeStreamSpec(image);
  assert.equal(second.volumeId, doc.title);
  assert.equal(second.usesDirectPhysicalRadius, true);
  assert.equal(second.rCov1Mm, field.rMaxMm);
  assert.deepEqual(second.mixtapeFiles, diskMixtapeFiles);
  assert.deepEqual(first.fieldU8, second.fieldU8);
  assert.equal(second.mediaPosition, "outer");
});

test("Preview Spokes, export and Undo keep all original files separate, including duplicate names", async () => {
  const doc = createCalibrationDocument({ format: "cdr700", mediaPreset: "cdR700", spiralShearTrimDeg: 7 });
  const initial = newHistory({ ...doc, title: "Music", span: "full" });
  const diskMixtapeFiles = ["song.wav", "2_song.wav", "song.wav"].map((isoName, i) => ({
    path: "/" + i + "/" + isoName, isoName, sizeBytes: 81920,
  }));
  const selection = documentHistory(initial, {
    type: "media", target: initial.media, patch: { diskMixtapeFiles, mediaPosition: "outer" },
  });
  const preview = documentHistory(selection, { type: "calibration", doc });
  const field = composeStudioField(doc, { radialBins: 120, angularBins: 240 });
  const submit = (state: typeof initial) => planStudioImage({
    doc: state.doc, field, clusters: studioTargetClusters(state.doc), ...state.media,
  });
  const test = submit(preview);
  assert.equal(test.preview.mediaBandMm, null);
  assert.equal((await buildNativeStreamSpec(test)).mixtapeFiles, undefined);
  const undone = documentHistory(preview, { type: "undo" });
  const restored = submit(undone);
  assert.ok(restored.preview.mediaBandMm);
  assert.equal(restored.mediaPosition, "outer");
  assert.deepEqual((await buildNativeStreamSpec(restored)).mixtapeFiles, diskMixtapeFiles);
  assert.equal(submit(documentHistory(undone, { type: "redo" })).preview.mediaBandMm, null);
});

test("a full project blocks its own write but still permits a separate calibrated test", () => {
  const doc = { ...createDocumentFromTemplate("starter"), format: "bdr" as const, span: "lab" as const };
  const field = composeStudioField(doc, { radialBins: 32, angularBins: 64 });
  assert.throws(() => planStudioImage({
    doc, field, clusters: studioTargetClusters(doc), mediaPosition: "outer",
    diskMixtapeFiles: [{ path: "/video.mp4", isoName: "video.mp4", sizeBytes: 10 * 1024 * 1024 }],
    mediaFiles: [],
  }), /64 clusters cannot hold/);
  assert.equal(imageForSubmission(doc, null, false), null);
  const calibration = imageForSubmission(doc, null, true, { mediaPreset: "cmcmagBA5", spiralShearTrimDeg: -10 });
  assert.equal(calibration?.doc.title, "CALIBRATION");
  assert.equal(calibration?.doc.spiralShearTrimDeg, -10);
  assert.equal(calibration?.diskMixtapeFiles.length, 0);
  assert.equal(calibration?.plan.clusters, 56000);
}, 20_000);

test("a confirmed six-bar trim only reaches the matching burn, never the editable preview", async () => {
  const project = { ...createDocumentFromTemplate("starter"), format: "bdr" as const,
    mediaPreset: "cmcmagBA5" as const, spiralShearTrimDeg: 0 };
  const preview = createCalibrationDocument(project);
  const match = { mediaPreset: "cmcmagBA5" as const, spiralShearTrimDeg: -56 };
  const selected = imageForSubmission(preview, null, true, match)!;
  assert.equal((await buildNativeStreamSpec(selected)).spiralShearTrimDeg, -56);
  assert.equal(preview.spiralShearTrimDeg, 0);
  const otherSpeed = imageForSubmission(preview, null, true)!;
  assert.equal((await buildNativeStreamSpec(otherSpeed)).spiralShearTrimDeg, 0);
  assert.equal(project.spiralShearTrimDeg, 0);
}, 20_000);

test("a photo trial replaces the project trim for one artwork stream without editing the source", async () => {
  const doc = { ...createDocumentFromTemplate("starter"), format: "bdr" as const,
    mediaPreset: "cmcmagBA5" as const, spiralShearTrimDeg: -3 };
  const current = planStudioImage({
    doc, field: composeStudioField(doc, { radialBins: 32, angularBins: 64 }),
    clusters: studioTargetClusters(doc), mediaPosition: "outer", mediaFiles: [], diskMixtapeFiles: [],
  });
  const trial = { mediaPreset: doc.mediaPreset, spiralShearTrimDeg: -56, photoTrial: true };
  const corrected = imageForSubmission(doc, current, false, trial)!;
  assert.equal((await buildNativeStreamSpec(corrected)).spiralShearTrimDeg, -56);
  assert.equal(corrected.field, current.field);
  assert.equal(doc.spiralShearTrimDeg, -3);
  assert.equal(imageForSubmission(doc, current, false), current);
  assert.equal((await buildNativeStreamSpec(current)).spiralShearTrimDeg, -3);
});

test("preflight rejects a dark static field for each medium but distinguishes intentional files-only images", () => {
  for (const format of ["bdr", "dvdr", "cdr700"] as const) {
    const doc = { ...createDocumentFromTemplate("blank"), format };
    const field = composeBurnField(doc);
    const input = { doc, field, clusters: 9000, mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "outer" as const };
    assert.equal(planStudioImage(input).emptyArtwork, true);
    const file = mediaFromBytes("DATA.TXT", Uint8Array.of(42));
    const filesOnly = planStudioImage({ ...input, mediaFiles: [file] });
    assert.equal(filesOnly.emptyArtwork, false);
    assert.equal(filesOnly.hasArtwork, false);
  }
});

test("DVD spokes and native stream retain only the selected DVD settings", async () => {
  const dvdCalibration = { innerRadiusMm: 24.053927, trackPitchUm: 0.74240473 };
  const image = planSpokesImage({ format: "dvdr", mediaPreset: "dvdR47", spiralShearTrimDeg: 0, dvdCalibration, dvdContrast: true });
  const spec = await buildNativeStreamSpec(image);
  assert.deepEqual(spec.dvdCalibration, dvdCalibration);
  assert.equal(spec.rCov0Mm, dvdCalibration.innerRadiusMm);
  assert.equal(spec.dvdContrast, true);
});

test("temporary print settings leave history intact and explicit apply creates one undoable edit", () => {
  const doc = createDocumentFromTemplate("starter");
  const initial = newHistory(doc);
  const overrides = { span: "quickRing", format: "dvdr", mediaPreset: "dvdR47",
    smartTrimOuterBlank: true, spiralShearTrimDeg: -11 } as const;
  const draft = applyPrintOverrides(doc, overrides);
  assert.equal(printClusters(draft, composeBurnField(draft)), 9000);
  assert.equal(initial.doc.format, "bdr");
  assert.equal(initial.undoStack.length, 0);
  assert.equal(applyPrintOverrides(doc, {}), doc);
  const applied = documentHistory(initial, { type: "edit", edit: prev => applyPrintOverrides(prev, overrides) });
  assert.deepEqual(applied.doc, draft);
  assert.equal(applied.undoStack.length, 1);
  assert.equal(documentHistory(applied, { type: "undo" }).doc, doc);
});

/** Half white, half black: the left side of the picture is bright. */
const flatPicture = (width: number, height: number, more = {}) => createShapeLayer("star", {
  kind: "design2D", modelId: undefined, fillMode: "cover", coverZoom: 1, coverOffsetXMm: 0, coverOffsetYMm: 0,
  rotationDeg: 0, angleDeg: 90, imageWidth: width, imageHeight: height, imageAlpha: new Uint8Array(width * height).fill(255),
  imageLuma: Uint8Array.from({ length: width * height }, (_, i) => i % width < width / 2 ? 255 : 0), ...more,
});
const cdProject = (layer: ReturnType<typeof flatPicture>) => ({
  ...createDocumentFromTemplate("starter"), title: "PICTURE", layers: [layer], format: "cdr700" as const, mediaPreset: "cdR700" as const,
  span: "full" as const, smartTrimOuterBlank: false,
});

test("a flat picture on a CD keeps black dark, its shape and its size", () => {
  const at = (layer: ReturnType<typeof flatPicture>, xMm: number, yMm: number, format: "cdr700" | "bdr" = "cdr700") => {
    const f = composeStudioField({ ...cdProject(layer), format }, { radialBins: 340, angularBins: 1440 });
    const ri = Math.floor((Math.hypot(xMm, yMm) - f.rMinMm) / (f.rMaxMm - f.rMinMm) * 340);
    const ai = Math.floor((Math.atan2(yMm, xMm) / (2 * Math.PI) + 1) % 1 * 1440);
    return f.field[ri * 1440 + ai];
  };
  const square = flatPicture(64, 64);
  assert.equal(at(square, -30, 5), 1);
  assert.equal(at(square, 30, 5), 0);
  // Relief on a Blu-ray keeps its floor.
  assert.ok(at(square, 30, 5, "bdr") > 0.2);
  // Zoom makes the picture bigger, as on the Mac. At 0.5 the left edge is at -29 mm.
  const half = flatPicture(64, 64, { coverZoom: 0.5 });
  assert.equal(at(half, -28, 5), 1);
  assert.equal(at(half, -31, 5), 0);
  // The short side of a 2:1 picture fills 116 mm x zoom, so this one is 116 mm wide and 58 mm high.
  const wide = flatPicture(128, 64, { coverZoom: 0.5 });
  assert.equal(at(wide, -50, 5), 1);
  assert.equal(at(wide, -5, 40), 0);
});

test("the upper picture covers the lower one, and its black lets the lower one through", () => {
  const upper = flatPicture(2, 1, { imageLuma: Uint8Array.of(100, 0) }), lower = flatPicture(2, 2, { imageLuma: new Uint8Array(4).fill(255) });
  const { field } = composeStudioField({ ...cdProject(lower), layers: [lower, upper] }, { radialBins: 16, angularBins: 360 });
  assert.ok(Math.abs(field[8 * 360 + 180] - 100 / 255) < 1e-6);
  assert.equal(field[8 * 360 + 10], 1);
});

test("a saved pack burns a full CD at true size and in full detail, and changes nothing else", async () => {
  const { hub: _, ...product } = discLibrary.find((p) => p.id === "library:maxell-cd-r-700")!;
  const doc = cdProject(flatPicture(64, 64));
  const spec = (project: Parameters<typeof composeBurnField>[0]) => buildNativeStreamSpec(planStudioImage({
    doc: project, field: composeBurnField(project), clusters: studioTargetClusters(project),
    mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "inner",
  }));
  const [saved, none, half] = [
    await spec({ ...doc, discProfile: product }), await spec(doc), await spec({ ...doc, discProfile: product, span: "halfDisc" }),
  ];
  assert.deepEqual([saved, none, half].map((s) => s.usesDirectPhysicalRadius), [true, false, false]);
  assert.deepEqual([saved.radialBins, saved.angularBins, saved.fieldU8.length], [680, 4096, 680 * 4096]);
});

test("a saved Blu-ray pack burns on its measured track, at true size and without the older presets", async () => {
  const { hub: _, ...product } = discLibrary.find((p) => p.format === "bdr")!;
  const doc = { ...cdProject(flatPicture(64, 64)), format: "bdr" as const, mediaPreset: "cmcmagBA5" as const, spiralShearTrimDeg: 7 };
  const spec = (project: Parameters<typeof composeBurnField>[0]) => buildNativeStreamSpec(planStudioImage({
    doc: project, field: composeBurnField(project), clusters: studioTargetClusters(project),
    mediaFiles: [], diskMixtapeFiles: [], mediaPosition: "inner",
  }));
  const [saved, none] = [await spec({ ...doc, discProfile: product }), await spec(doc)];
  assert.deepEqual([saved.fittedBdStock?.inner, saved.fittedBdStock?.outer], [product.innerMm, product.outerMm]);
  assert.equal(saved.spiralShearTrimDeg, 0);
  assert.deepEqual([saved.rCov0Mm, saved.rCov1Mm], [saved.rMinMm, saved.rMaxMm]);
  assert.equal(none.fittedBdStock, undefined);
  assert.equal(none.spiralShearTrimDeg, 7);
});
