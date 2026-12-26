/**
 * ECMA-267 / ISO/IEC 16448 single-layer 4.7 GB DVD-R / DVD+R physical constants,
 * Archimedean spiral geometry, exact 15-bit LFSR data-frame scrambler (and XOR inverse),
 * and EFMPlus optical contrast / diffraction carrier ladder.
 */

export type DiscFormat = "bdr" | "dvdr" | "cdr700";

export const DVD_INNER_RADIUS_MM = 24.0;
export const DVD_OUTER_RADIUS_MM = 58.0;
export const DVD_TRACK_PITCH_UM = 0.74;
export const DVD_CHANNEL_BIT_LENGTH_NM = 133.333_333_333_333_34;
export const DVD_BYTES_PER_SECTOR = 2048;
export const DVD_SECTORS_PER_ECC_BLOCK = 16;
export const DVD_PAYLOAD_BYTES_PER_ECC_BLOCK = DVD_BYTES_PER_SECTOR * DVD_SECTORS_PER_ECC_BLOCK; // 32 KiB
/** Paired 64 KiB cluster = 2 exact 16-sector DVD ECC blocks (matches BD-R streaming chunk size). */
export const DVD_SECTORS_PER_CLUSTER_PAIR = 32;
export const DVD_SECTORS_PER_LAYER = 2_295_104;
export const DVD_ECC_BLOCKS_PER_LAYER = DVD_SECTORS_PER_LAYER / DVD_SECTORS_PER_ECC_BLOCK; // 143,444
export const DVD_CLUSTERS_PER_LAYER = DVD_SECTORS_PER_LAYER / DVD_SECTORS_PER_CLUSTER_PAIR; // 71,722
export const DVD_FIRST_LAYER0_PSN = 0x03_0000;
/** 26 sync frames/sector × (32 sync + 91×16 data channel bits) × 16 sectors/ECC block. */
export const DVD_CHANNEL_BITS_PER_ECC_BLOCK = 619_008;
export const DVD_CHANNEL_BITS_PER_CLUSTER_PAIR = DVD_CHANNEL_BITS_PER_ECC_BLOCK * 2;
export const DVD_ECC_BLOCK_TRACK_LENGTH_MM = DVD_CHANNEL_BITS_PER_ECC_BLOCK * DVD_CHANNEL_BIT_LENGTH_NM * 1e-6;
export const DVD_CLUSTER_PAIR_TRACK_LENGTH_MM = DVD_ECC_BLOCK_TRACK_LENGTH_MM * 2;
export const DVD_ONE_X_KBS = 1385;

/**
 * Official ECMA-267 §13.3 Table 3 initial 15-bit LFSR preset seeds (indexed by
 * Data Frame ID bits b7..b4, i.e. `(psn >> 4) & 0x0F`).
 */
export const DVD_SCRAMBLER_PRESETS: readonly number[] = [
  0x0001, 0x5500, 0x0002, 0x2a00,
  0x0004, 0x5400, 0x0008, 0x2800,
  0x0010, 0x5000, 0x0020, 0x2001,
  0x0040, 0x4002, 0x0080, 0x0005,
];

/** One ECMA-267 15-bit LFSR step: x^15 + x^11 + 1 (`fb = r14 ^ r10`, shift left). */
export function dvdScramblerStep(state: number): number {
  const fb = ((state >>> 14) ^ (state >>> 10)) & 1;
  return ((state << 1) | fb) & 0x7fff;
}

export function dvdScramblerPresetIndex(psn: number): number {
  return (psn >>> 4) & 0x0f;
}

/** Generate the 2048-byte ECMA-267 scrambling keystream for a given preset index (0..15). */
export function dvdPresetKeystream(presetIndex: number): Uint8Array {
  let state = DVD_SCRAMBLER_PRESETS[presetIndex & 0x0f];
  const out = new Uint8Array(DVD_BYTES_PER_SECTOR);
  for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
    out[i] = state & 0xff;
    for (let b = 0; b < 8; b++) {
      state = dvdScramblerStep(state);
    }
  }
  return out;
}

const CACHED_DVD_KEYSTREAMS: readonly Uint8Array[] = Array.from({ length: 16 }, (_, idx) =>
  dvdPresetKeystream(idx),
);

/** Returns the cached 2048-byte ECMA-267 keystream for a physical sector number (PSN). */
export function dvdSectorKeystream(psn: number): Uint8Array {
  return CACHED_DVD_KEYSTREAMS[dvdScramblerPresetIndex(psn)];
}

/**
 * Invert the ECMA-267 DVD data-frame scrambler so that when the DVD writer
 * scrambles `dest`, the EFMPlus modulator receives `desiredBytes` verbatim.
 */
export function invertDvdSectorScramblerInto(
  desiredBytes: Uint8Array,
  psn: number,
  dest: Uint8Array,
  destOffset = 0,
): void {
  const key = dvdSectorKeystream(psn);
  const patternLen = desiredBytes.length;
  for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
    dest[destOffset + i] = desiredBytes[i % patternLen] ^ key[i];
  }
}

// Legacy artwork bytes. EFMPlus is stateful, so these do not imply fixed run lengths.
export const DVD_CARRIER_LADDER = [0x00, 0x01, 0x11, 0x33, 0x55, 0xaa] as const;

// ECMA-267 Annex G. All four main states give two or five transitions,
// respectively. Neither byte is in the substitution table. Visibility is media dependent.
export const DVD_LOW_DENSITY = 0x92;
export const DVD_HIGH_DENSITY = 0xa5;

export const DVD_DARK_FILLER_BYTE = 0x00;
export const DVD_CHUNK_BYTES = 128;

/** Apply the same dark cutoff as the preview and Smart Trim before rounding for native IPC. */
export function quantizeDvdBrightness(value: number): number {
  return value >= 0.05 ? Math.min(255, Math.round(value * 255)) : 0;
}

/** Match DVDChannel.swift and the native stream. A Blu-ray grating is not an EFMPlus pattern. */
export function dvdCarrierByte(brightness: number): number {
  if (!(brightness >= 0.05)) return DVD_DARK_FILLER_BYTE;
  const last = DVD_CARRIER_LADDER.length - 1;
  return DVD_CARRIER_LADDER[Math.min(last, Math.max(1, Math.round(brightness * last)))];
}

/** Evaluate sixteen chunk centers with a single spiral inversion per sector.
 * The second-order angular advance also gives the radius change b * advance.
 * Use the real band for direct mapping and the planned band for compressed images.
 */
// ECMA-359 G.1. Each low byte has 2–3 transitions and each high byte 4–5 across
// the four states. None is in substitution table G.2. The mix was visible on a
// real disc (Probe 8) and read back in full; two fixed bytes did not.
const BALANCED_LOW = [141, 146, 147, 149, 150, 151, 154, 213];
const BALANCED_HIGH = [98, 99, 101, 103, 116, 117, 156, 165];

/** One symbol of the balanced treatment. Every fourth lets the drive correct its running sum. */
export function balancedDvdByte(lba: number, index: number, bright: boolean): number {
  let h = Math.imul(lba * 2048 + index + 1, 0x9e3779b9);
  h = Math.imul(h ^ (h >>> 16), 0x85ebca6b);
  h = (h ^ (h >>> 13)) >>> 24;
  return index % 4 === 3 ? h % 88 : (bright ? BALANCED_HIGH : BALANCED_LOW)[h & 7];
}

export function fillDvdArtworkSector(
  target: Uint8Array, lba: number, lo: number, hi: number, shearRad: number,
  field: { radialBins: number; angularBins: number; field: Float32Array },
  geometry = DVD_GEOMETRY, contrast: boolean | "balanced-v1" = false,
  fit?: { locateSector(lba: number): { radiusMm: number; thetaRad: number } },
): void {
  const { radiusMm: r, thetaRad } = geometry.locateSector(lba);
  const b = geometry.b;
  const speed2 = r * r + b * b;
  const angleStep = geometry.sectorLengthMm / (DVD_BYTES_PER_SECTOR / DVD_CHUNK_BYTES) / Math.sqrt(speed2);
  const curvature = 0.5 * b * r / speed2;
  const span = Math.max(hi - lo, 1e-9);
  const twoPi = 2 * Math.PI;
  for (let offset = 0; offset < DVD_BYTES_PER_SECTOR; offset += DVD_CHUNK_BYTES) {
    const step = (offset / DVD_CHUNK_BYTES + 0.5) * angleStep;
    const advance = step * (1 - curvature * step);
    const point = fit?.locateSector(lba + (offset + DVD_CHUNK_BYTES / 2) / DVD_BYTES_PER_SECTOR);
    const frac = point ? (point.radiusMm - lo) / span : (r - lo + b * advance) / span;
    let brightness = 0;
    if (frac >= 0 && frac <= 1) {
      const theta = ((point?.thetaRad ?? thetaRad - advance) - shearRad * frac) % twoPi;
      const row = Math.min(field.radialBins - 1, Math.floor(frac * field.radialBins));
      const col = Math.min(field.angularBins - 1,
        Math.floor((theta < 0 ? theta + twoPi : theta) / twoPi * field.angularBins));
      const value = field.field[row * field.angularBins + col];
      // The desktop bridge transmits brightness at eight-bit precision.
      brightness = quantizeDvdBrightness(value) / 255;
    }
    const split = offset + Math.round(brightness * DVD_CHUNK_BYTES);
    if (contrast === "balanced-v1") {
      for (let i = offset; i < offset + DVD_CHUNK_BYTES; i++) target[i] = balancedDvdByte(lba, i, i < split);
    } else if (contrast) {
      target.fill(DVD_HIGH_DENSITY, offset, split);
      target.fill(DVD_LOW_DENSITY, split, offset + DVD_CHUNK_BYTES);
    } else {
      target.fill(dvdCarrierByte(brightness), offset, offset + DVD_CHUNK_BYTES);
    }
  }
}

/**
 * Archimedean spiral geometry for a 4.7 GB single-layer DVD-R / DVD+R
 * (`r0 = 24.0 mm`, `r1 = 58.0 mm`, `p = 0.74 um`).
 */
export class DvdTrackGeometry {
  readonly r0: number;
  readonly b: number;
  readonly pitchMm: number;
  readonly eccBlockLengthMm: number;
  readonly clusterPairLengthMm: number;
  readonly sectorLengthMm: number;
  private readonly f0: number;

  constructor(
    options: {
      innerRadiusMm?: number;
      trackPitchUm?: number;
      channelBitLengthNm?: number;
    } = {},
  ) {
    this.r0 = options.innerRadiusMm ?? DVD_INNER_RADIUS_MM;
    this.pitchMm = (options.trackPitchUm ?? DVD_TRACK_PITCH_UM) / 1000;
    this.b = this.pitchMm / (2 * Math.PI);
    const bitMm = (options.channelBitLengthNm ?? DVD_CHANNEL_BIT_LENGTH_NM) * 1e-6;
    this.eccBlockLengthMm = DVD_CHANNEL_BITS_PER_ECC_BLOCK * bitMm;
    this.clusterPairLengthMm = this.eccBlockLengthMm * 2;
    this.sectorLengthMm = this.eccBlockLengthMm / DVD_SECTORS_PER_ECC_BLOCK;
    this.f0 = DvdTrackGeometry.primitive(this.r0, this.b);
  }

  private static primitive(r: number, b: number): number {
    return (r * Math.hypot(r, b) + b * b * Math.asinh(r / b)) / (2 * b);
  }

  arcLengthToRadius(arcMm: number): number {
    if (arcMm <= 0) return this.r0;
    const target = this.f0 + arcMm;
    let r = Math.sqrt(this.r0 * this.r0 + 2 * this.b * arcMm);
    for (let i = 0; i < 6; i++) {
      const f = DvdTrackGeometry.primitive(r, this.b) - target;
      const fp = Math.hypot(r, this.b) / this.b;
      const fpp = r / (this.b * Math.hypot(r, this.b));
      const step = f / (fp - (f * fpp) / (2 * fp));
      r -= step;
      if (Math.abs(step) < 1e-12) break;
    }
    return r;
  }

  radiusAfterClusters(clusterPairs: number): number {
    return this.arcLengthToRadius(Math.max(0, clusterPairs) * this.clusterPairLengthMm);
  }

  locateSector(sectorOffset: number): {
    psn: number;
    sectorOffset: number;
    clusterIndex: number;
    arcMm: number;
    radiusMm: number;
    spiralAngleRad: number;
    thetaRad: number;
  } {
    const arcMm = Math.max(0, sectorOffset) * this.sectorLengthMm;
    const radiusMm = this.arcLengthToRadius(arcMm);
    const spiralAngleRad = (radiusMm - this.r0) / this.b;
    const twoPi = 2 * Math.PI;
    // The track runs clockwise, seen from the shiny side.
    const thetaRad = (twoPi - (spiralAngleRad % twoPi)) % twoPi;
    return {
      psn: DVD_FIRST_LAYER0_PSN + sectorOffset,
      sectorOffset,
      clusterIndex: Math.floor(sectorOffset / DVD_SECTORS_PER_CLUSTER_PAIR),
      arcMm,
      radiusMm,
      spiralAngleRad,
      thetaRad,
    };
  }

  radiusAfterEccBlocks(eccBlocks: number): number {
    return this.arcLengthToRadius(Math.max(0, eccBlocks) * this.eccBlockLengthMm);
  }
}

export const DVD_GEOMETRY = new DvdTrackGeometry();

export interface DvdCalibration {
  innerRadiusMm: number;
  trackPitchUm: number;
}

export function dvdGeometry(settings?: DvdCalibration): DvdTrackGeometry {
  if (settings === undefined) return DVD_GEOMETRY;
  const { innerRadiusMm, trackPitchUm } = settings;
  if (!Number.isFinite(innerRadiusMm) || innerRadiusMm < 23.9 || innerRadiusMm > 24.1 ||
      !Number.isFinite(trackPitchUm) || trackPitchUm < 0.73 || trackPitchUm > 0.75) {
    throw new Error("DVD radius must be 23.9–24.1 mm and pitch must be 0.73–0.75 µm.");
  }
  return new DvdTrackGeometry({ innerRadiusMm, trackPitchUm });
}
