import { profileImageOptions } from "@holodisc/optical/discProfiles";
import { parseStock } from "@holodisc/optical/bdStock";
import { CD_CALIBRATION_SPOKE, CD_CLUSTERS, cdClustersToRadius } from "@holodisc/optical/cd";
import {
  FULL_DISC_CLUSTERS,
  FULL_DVD_CLUSTERS,
  generateIsoClustersAsync,
  type IsoBuildOptions,
  type IsoPlan,
} from "@holodisc/optical/isoWriter";
import type { ComposedStudioField, MediaBandPlan } from "./studioEngine";
import type { StudioDocument } from "./studioTypes";

function hasVisibleCdCalibrationSpoke(doc: StudioDocument): boolean {
  return doc.format === "cdr700" && doc.layers.some(
    (layer) => layer.isVisible && layer.name === CD_CALIBRATION_SPOKE,
  );
}

/** With a saved pack the track's true edges are known, so a full disc needs no stretch to fit. */
export function usesProfileRadius(doc: StudioDocument): boolean {
  return doc.span === "full" && !!doc.discProfile && doc.discProfile.format === doc.format;
}

export function usesDirectCdRadius(doc: StudioDocument): boolean {
  return doc.format === "cdr700" && (
    (doc.span === "full" && Boolean(doc.smartTrimOuterBlank)) || usesProfileRadius(doc) || hasVisibleCdCalibrationSpoke(doc)
  );
}

/** Place the preview texture on the disc without changing any source pixels.
 * The native stream maps the entire covered band, even for file-backed media.
 * With in-memory files the ISO writer maps only the separate hologram region.
 */
export function burnPreviewLayout(
  doc: StudioDocument,
  field: ComposedStudioField,
  plan: IsoPlan | null,
  mediaPlan: MediaBandPlan | null = plan,
): { field: ComposedStudioField; mediaBandMm: [number, number] | null } {
  const media = mediaPlan?.mediaRegion;
  const mediaBandMm: [number, number] | null = media ? [media.rStartMm, media.rEndMm] : null;
  const nativeTrim = !plan?.mediaRegion && doc.span === "full" && doc.smartTrimOuterBlank;
  if (!plan || nativeTrim || usesDirectCdRadius(doc) || usesProfileRadius(doc)) return { field, mediaBandMm };

  const [rMinMm, rMaxMm] = plan.mediaRegion
    ? [plan.hologramRegion.rStartMm, plan.hologramRegion.rEndMm]
    : plan.coveredRadiusMm;
  return { field: { ...field, rMinMm, rMaxMm }, mediaBandMm };
}

export function studioTargetClusters({ span, format }: Pick<StudioDocument, "span" | "format">): number {
  if (span === "lab") return 64;
  if (span === "band") return 1024;
  if (span === "track") return 2048;
  if (format === "cdr700") {
    if (span === "quickRing") return cdClustersToRadius(32);
    if (span === "halfDisc") return cdClustersToRadius(45);
    return CD_CLUSTERS;
  }
  if (span === "quickRing") return format === "dvdr" ? 9_000 : 56_000;
  if (span === "halfDisc") return format === "dvdr" ? 34_000 : 190_928;
  return format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS;
}

export function studioStock(doc: Pick<StudioDocument, "format" | "mediaPreset" | "spiralShearTrimDeg" | "dvdCalibration" | "dvdContrast" | "discProfile">):
  Pick<IsoBuildOptions, "cdCalibration" | "dvdStock" | "dvdEncoding" | "fittedBdStock" | "dvdCalibration" | "dvdContrast" | "bdStock" | "spiralShearTrimDeg"> {
  const stock = doc.mediaPreset;
  // A profile carries the whole track, its own twist and its own symbols.
  if (doc.discProfile?.format === doc.format) return profileImageOptions(doc.discProfile);
  return {
    ...(doc.format === "dvdr" ? { dvdCalibration: doc.dvdCalibration, dvdContrast: doc.dvdContrast } : {}),
    bdStock: doc.format === "bdr" && stock !== "sonyBD" ? parseStock(stock) : "standard" as const,
    spiralShearTrimDeg: doc.spiralShearTrimDeg,
  };
}

export function generateBrowserIsoClusters(
  doc: StudioDocument,
  plannedClusters: number,
  options: Pick<IsoBuildOptions, "field" | "media" | "mediaPosition" | "createdAt">,
) {
  return generateIsoClustersAsync({
    ...options,
    mode: "hologram",
    format: doc.format,
    clusters: hasVisibleCdCalibrationSpoke(doc) ? plannedClusters : Math.min(plannedClusters, 256),
    volumeId: doc.title,
    ...studioStock(doc),
    radialMapping: usesDirectCdRadius(doc) ? "physical" : "compressed",
  });
}
