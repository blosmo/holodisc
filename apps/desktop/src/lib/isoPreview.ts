import type { ComposedStudioField } from "./studioEngine";

interface SerializedIsoPreview {
  version: 1;
  radialBins: number;
  angularBins: number;
  rMinMm: number;
  rMaxMm: number;
  fieldB64: string;
  tintB64: string;
  depthB64: string;
}

function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function base64ToBytes(b64: string): Uint8Array {
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

/**
 * Downsample and serialize a ComposedStudioField to a compact (~150-200 KB) JSON sidecar
 * stored next to an exported .iso so re-burning the .iso renders the real hologram artwork
 * inside the 3D LaserChamber animation.
 */
export function serializeFieldPreview(src: ComposedStudioField, maxR = 120, maxA = 480): string {
  const R = Math.min(src.radialBins, maxR);
  const A = Math.min(src.angularBins, maxA);
  const total = R * A;
  const fieldU8 = new Uint8Array(total);
  const tintU8 = new Uint8Array(total);
  const depthU8 = new Uint8Array(total);

  for (let ri = 0; ri < R; ri++) {
    const sri = Math.min(src.radialBins - 1, Math.floor((ri + 0.5) * (src.radialBins / R)));
    const srcRow = sri * src.angularBins;
    const dstRow = ri * A;
    for (let ai = 0; ai < A; ai++) {
      const sai = Math.min(src.angularBins - 1, Math.floor((ai + 0.5) * (src.angularBins / A)));
      const si = srcRow + sai;
      const di = dstRow + ai;
      fieldU8[di] = Math.max(0, Math.min(255, Math.round(src.field[si] * 255)));
      tintU8[di] = src.tintMap[si] ?? 0;
      const d = src.depthMap[si] ?? 0;
      depthU8[di] = Math.max(0, Math.min(255, Math.round((d * 0.5 + 0.5) * 255)));
    }
  }

  const payload: SerializedIsoPreview = {
    version: 1,
    radialBins: R,
    angularBins: A,
    rMinMm: src.rMinMm,
    rMaxMm: src.rMaxMm,
    fieldB64: bytesToBase64(fieldU8),
    tintB64: bytesToBase64(tintU8),
    depthB64: bytesToBase64(depthU8),
  };
  return JSON.stringify(payload);
}

export function deserializeFieldPreview(
  json: string,
  base: ComposedStudioField,
): ComposedStudioField | null {
  try {
    const p = JSON.parse(json) as Partial<SerializedIsoPreview>;
    if (
      p.version !== 1 ||
      typeof p.radialBins !== "number" ||
      typeof p.angularBins !== "number" ||
      typeof p.fieldB64 !== "string" ||
      typeof p.tintB64 !== "string" ||
      typeof p.depthB64 !== "string"
    ) {
      return null;
    }
    const R = Math.max(1, Math.floor(p.radialBins));
    const A = Math.max(1, Math.floor(p.angularBins));
    const total = R * A;
    const fBytes = base64ToBytes(p.fieldB64);
    const tBytes = base64ToBytes(p.tintB64);
    const dBytes = base64ToBytes(p.depthB64);
    if (fBytes.length !== total || tBytes.length !== total || dBytes.length !== total) {
      return null;
    }

    const field = new Float32Array(total);
    const depthMap = new Float32Array(total);
    for (let i = 0; i < total; i++) {
      field[i] = fBytes[i] / 255;
      depthMap[i] = (dBytes[i] / 255) * 2 - 1;
    }
    const views = Math.max(1, base.views);
    const binsPerView = Math.max(1, Math.floor(A / views));
    const viewOfBin = new Uint16Array(A);
    for (let ai = 0; ai < A; ai++) {
      viewOfBin[ai] = Math.min(views - 1, Math.floor(ai / binsPerView));
    }

    return {
      ...base,
      radialBins: R,
      angularBins: A,
      binsPerView,
      viewOfBin,
      rMinMm: typeof p.rMinMm === "number" ? p.rMinMm : base.rMinMm,
      rMaxMm: typeof p.rMaxMm === "number" ? p.rMaxMm : base.rMaxMm,
      field,
      tintMap: tBytes,
      depthMap,
    };
  } catch {
    return null;
  }
}

export function createBlankPreviewField(base: ComposedStudioField): ComposedStudioField {
  const R = 32;
  const A = 128;
  const total = R * A;
  return {
    ...base,
    radialBins: R,
    angularBins: A,
    binsPerView: Math.max(1, Math.floor(A / Math.max(1, base.views))),
    viewOfBin: new Uint16Array(A),
    field: new Float32Array(total),
    tintMap: new Uint8Array(total),
    depthMap: new Float32Array(total),
  };
}
