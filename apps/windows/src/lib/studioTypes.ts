import type { DiscFormat } from "@holodisc/optical/dvd";
import type { Mesh } from "@holodisc/optical/multiview";

export type ShapeId =
  | "star"
  | "crystal"
  | "torus"
  | "heart"
  | "crescent"
  | "saturn"
  | "cubeCrystal"
  | "sealRing";

export type RenderStyle = "stereoParallax3D" | "sculpted3D" | "crispHologram";
export type MediaPreset = "cmcmagBA5" | "verbatimHTL" | "sonyBD" | "dvdR47";
export type StereoViewPreset = "continuousFullBand8" | "ultraBrightPair" | "balancedStereo4";
export type SpanOption = "lab" | "band" | "track" | "quickRing" | "halfDisc" | "full";
export type LayerKind = "model3D" | "curvedText3D" | "design2D";
export type FillMode = "ring" | "cover";
export type SymmetryMode = "none" | "mirrorX" | "mirrorY" | "quad" | "radial" | "kaleidoscope";
export type SpectralTint =
  | "neutral"
  | "warmGold"
  | "crimson"
  | "emerald"
  | "electricBlue"
  | "prismSolar"
  | "prismNebula";

export type ViewingConfigurationPreset =
  | "benchDefault"
  | "bdWideStereo"
  | "bdTurntable360"
  | "bdNearAxis360"
  | "dvdStereo";

export interface ViewingPresetSpec {
  id: ViewingConfigurationPreset;
  label: string;
  shortLabel: string;
  viewingGuide: string;
  showsBowtieGuide: boolean;
  darkWedgeHalfAngleDeg: number;
  lightAzimuthDeg: number;
  lightElevationDeg: number;
  tiltDeg: number;
  cameraPitchDeg: number;
}

export const VIEWING_PRESETS: readonly ViewingPresetSpec[] = [
  {
    id: "benchDefault",
    label: "3D Studio",
    shortLabel: "3D Studio",
    viewingGuide:
      "Hold a point flashlight at ~35° elevation, or close to your head/disc axis to widen the bright sweet spot, and tilt gently.",
    showsBowtieGuide: false,
    darkWedgeHalfAngleDeg: 0,
    lightAzimuthDeg: 225,
    lightElevationDeg: 35,
    tiltDeg: 0,
    cameraPitchDeg: 86,
  },
  {
    id: "bdWideStereo",
    label: "BD Wide Stereo (0.32 µm)",
    shortLabel: "BD Stereo",
    viewingGuide:
      "Place a point light to the right (3:00) at 28° elevation (~62° from normal) and view from directly overhead (0°). Illuminates the 12:00/6:00 bowtie across a 48° stereo sweep.",
    showsBowtieGuide: true,
    darkWedgeHalfAngleDeg: 30,
    lightAzimuthDeg: 0,
    lightElevationDeg: 28,
    tiltDeg: 0,
    cameraPitchDeg: 82,
  },
  {
    id: "bdTurntable360",
    label: "BD 360° Turntable (0.32 µm)",
    shortLabel: "BD 360°",
    viewingGuide:
      "Place a point light on the left (9:00) at 21° elevation and look from 6:00 at 34° elevation while spinning 360° (~73% continuous visibility).",
    showsBowtieGuide: false,
    darkWedgeHalfAngleDeg: 0,
    lightAzimuthDeg: 178,
    lightElevationDeg: 21,
    tiltDeg: 8,
    cameraPitchDeg: 42,
  },
  {
    id: "bdNearAxis360",
    label: "BD Near-Axis 360° (0.32 µm)",
    shortLabel: "Near-Axis",
    viewingGuide:
      "Hold a phone LED or overhead pin LED close to the disc's rotation axis (~12° from normal) to widen the bright sweet spot; spinning on a motorized turntable sweeps the visible window around the full 360° disc (binocular 3D stereo peaks at 12:00/6:00).",
    showsBowtieGuide: false,
    darkWedgeHalfAngleDeg: 0,
    lightAzimuthDeg: 0,
    lightElevationDeg: 78,
    tiltDeg: 0,
    cameraPitchDeg: 78,
  },
  {
    id: "dvdStereo",
    label: "DVD-R Stereo (0.74 µm)",
    shortLabel: "DVD Stereo",
    viewingGuide:
      "Place a point light to the right (3:00) at 59° elevation (~31° from normal) and view from overhead across a 34° stereo sweep.",
    showsBowtieGuide: true,
    darkWedgeHalfAngleDeg: 24,
    lightAzimuthDeg: 0,
    lightElevationDeg: 59,
    tiltDeg: 0,
    cameraPitchDeg: 82,
  },
] as const;

export const SHAPE_LABELS: Record<ShapeId, string> = {
  star: "Star",
  crystal: "Crystal",
  torus: "Torus",
  heart: "Heart",
  crescent: "Crescent",
  saturn: "Saturn",
  cubeCrystal: "Cube & Crystal",
  sealRing: "Seal Ring",
};

export const SPECTRAL_TINT_LABELS: Record<SpectralTint, string> = {
  neutral: "Silver (Neutral)",
  warmGold: "Warm Gold",
  crimson: "Crimson Red",
  emerald: "Emerald",
  electricBlue: "Electric Blue",
  prismSolar: "Prism Solar",
  prismNebula: "Prism Nebula",
};

export const FONT_FAMILIES = [
  "Segoe UI",
  "Inter",
  "Helvetica Neue",
  "Georgia",
  "Consolas",
  "Impact",
] as const;

export const FONT_WEIGHTS = [
  { label: "Light", value: "300" },
  { label: "Regular", value: "400" },
  { label: "Medium", value: "500" },
  { label: "Semibold", value: "600" },
  { label: "Bold", value: "700" },
  { label: "Heavy", value: "800" },
] as const;

export interface CurvedTextSpecPayload {
  text: string;
  fontFamily: string;
  fontStyle?: string;
  fontSizeMm: number;
  trackingEm: number;
  extrusionDepthMm: number;
  bevelMm?: number;
  arcSpanDeg?: number;
  flipForBottomArc: boolean;
}

export interface StudioLayer {
  id: string;
  name: string;
  kind: LayerKind;
  isVisible: boolean;
  fillMode: FillMode;
  radiusMm: number;
  angleDeg: number;
  scale: number;
  rotationDeg: number;
  yaw3DDeg: number;
  pitch3DDeg: number;
  roll3DDeg: number;
  depthScale: number;
  zOffsetMm: number;
  curveAroundDisc: boolean;
  curveStrength: number;
  carrierPeriodUm: number;
  spectralTint: SpectralTint;
  symmetryMode: SymmetryMode;
  repeatCount: number;
  symmetrySpacing: number;
  coverZoom: number;
  coverOffsetXMm: number;
  coverOffsetYMm: number;
  // Kind-specific payloads
  modelId?: ShapeId;
  customMesh?: Mesh;
  objText?: string;
  text?: CurvedTextSpecPayload;
  imageDataUrl?: string;
  imageAlpha?: Uint8Array;
  imageLuma?: Uint8Array;
  imageWidth?: number;
  imageHeight?: number;
}

export interface StudioDocument {
  title: string;
  format: DiscFormat;
  mediaPreset: MediaPreset;
  renderStyle: RenderStyle;
  stereoViewPreset: StereoViewPreset;
  views: number;
  lightElevationDeg: number;
  lightAzimuthDeg: number;
  spiralShearTrimDeg: number;
  span: SpanOption;
  layers: StudioLayer[];
}

export type TemplateId = "starter" | "stereo_showcase" | "rotating_3d" | "calibration" | "blank";

export interface TemplateMeta {
  id: TemplateId;
  title: string;
  summary: string;
}

export const STUDIO_TEMPLATES: readonly TemplateMeta[] = [
  {
    id: "starter",
    title: "Starter Disc",
    summary: "3D sculpted star with curved top-arc typography",
  },
  {
    id: "stereo_showcase",
    title: "3D Stereo Showcase",
    summary: "Cube & Crystal floating in the 12:00 binocular stereo window",
  },
  {
    id: "rotating_3d",
    title: "Rotating 3D Turntable",
    summary: "6-way radial 3D crystals arrayed around the full disc",
  },
  {
    id: "calibration",
    title: "Spiral Calibration",
    summary: "12 clock spokes and concentric rings for shear-trim alignment",
  },
  {
    id: "blank",
    title: "Blank Disc",
    summary: "Clean dark-field canvas ready for your own 3D models and text",
  },
];

export function viewingInstructionFor(doc: StudioDocument): string {
  if (doc.format === "dvdr") {
    return "Hold a single point LED ~30° off normal (or close to your head) and tilt gently; DVD-R shows a rainbow carrier shimmer behind the hologram.";
  }
  if (doc.renderStyle === "stereoParallax3D") {
    return "Hold straight on at ~35 cm with a single white LED ~40° to the side, or bring a phone LED closer to your head/disc axis to widen the bright sweet spot.";
  }
  return "Shine a single point light (phone LED held close to your head/disc axis) onto the data side and tilt slowly.";
}
