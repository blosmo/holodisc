/**
 * ISO/IEC 30190:2021 single-layer 25 GB BD-R physical constants and the
 * Archimedean track geometry used to place every physical sector on the disc.
 *
 * Distances: mm for disc radii/arc lengths, µm for pitches/periods, nm for the
 * channel bit length. Angles are radians measured along the spiral from the
 * first Layer-0 data sector (PSN 0x00100000) at r = 24.0 mm.
 */

export const INNER_RADIUS_MM = 24.0;
export const OUTER_RADIUS_MM = 58.0;
export const DISC_RIM_MM = 60.0;
export const HUB_HOLE_RADIUS_MM = 7.5;
export const CLAMP_RING_OUTER_MM = 16.5;

export const TRACK_PITCH_UM = 0.32;
export const CHANNEL_BIT_LENGTH_NM = 74.5;

export const BYTES_PER_SECTOR = 2048;
export const DATA_FRAME_BYTES = 2052;
export const SECTORS_PER_CLUSTER = 32;
export const PAYLOAD_BYTES_PER_CLUSTER = 65_536;

export const SECTORS_PER_LAYER = 12_219_392;
export const CLUSTERS_PER_LAYER = SECTORS_PER_LAYER / SECTORS_PER_CLUSTER;
export const FIRST_LAYER0_PSN = 0x0010_0000;

export const RECORDING_FRAMES_PER_RUB = 496;
export const FRAME_SYNC_CHANNEL_BITS = 30;
export const FRAME_DATA_CHANNEL_BITS = 1902;
export const CHANNEL_BITS_PER_FRAME = 1932;
export const RUN_IN_CHANNEL_BITS = 2760;
export const RUN_OUT_CHANNEL_BITS = 1104;
export const GUARD3_CHANNEL_BITS = 540;
export const CHANNEL_BITS_PER_RUB = 962_136;

/** Data bits per recording frame before 1-7PP (1268 = 1240 user/ECC + 28 DC control). */
export const FRAME_DATA_BITS = (FRAME_DATA_CHANNEL_BITS * 2) / 3;
export const FRAME_PAYLOAD_BITS = 1240;
export const DC_CONTROL_BITS_PER_FRAME = 28;
export const DC_FIRST_BLOCK_BITS = 25;
export const DC_BLOCK_BITS = 45;

export const LDC_BYTES_PER_FRAME = 152;
export const BIS_BYTES_PER_FRAME = 3;
export const LDC_CLUSTER_BYTES = 75_392;
export const BIS_CLUSTER_BYTES = 1_488;

export const POLYCARBONATE_N = 1.6;
export const BD_COVER_LAYER_UM = 100;
export const BD_LASER_NM = 405;

export const DVD_TRACK_PITCH_UM = 0.74;
export const DVD_MIN_PERIOD_UM = 0.798;

/** Spiral pitch in mm per revolution. */
export const TRACK_PITCH_MM = TRACK_PITCH_UM / 1000;
/** Spiral coefficient b for r(θ) = r0 + bθ. */
export const SPIRAL_B_MM = TRACK_PITCH_MM / (2 * Math.PI);
export const CHANNEL_BIT_LENGTH_MM = CHANNEL_BIT_LENGTH_NM * 1e-6;
/** One recording unit block (cluster) incl. run-in/run-out, along the track. */
export const CLUSTER_TRACK_LENGTH_MM = CHANNEL_BITS_PER_RUB * CHANNEL_BIT_LENGTH_MM;
export const SECTOR_TRACK_LENGTH_MM = CLUSTER_TRACK_LENGTH_MM / SECTORS_PER_CLUSTER;

export interface TrackLocation {
  psn: number;
  /** Logical sector offset from the first Layer-0 data PSN. */
  sectorOffset: number;
  clusterIndex: number;
  /** Arc length along the spiral from the data-zone start (mm). */
  arcMm: number;
  radiusMm: number;
  /** Cumulative spiral angle (rad) from the data-zone start. */
  spiralAngleRad: number;
  /** Angle wrapped into [0, 2π). */
  thetaRad: number;
  circumferenceMm: number;
  /** Revolution index (0-based) at this location. */
  revolution: number;
  /**
   * Phase slip of a tangential period between this revolution and the next at
   * the same angle, wrapped into [-Λt/2, Λt/2) (nm).
   */
  interTrackSlipNm: number;
}

export interface NearestCluster {
  clusterIndex: number;
  sectorOffset: number;
  psn: number;
  trackRadiusMm: number;
  revolution: number;
  radialErrorUm: number;
}

/** Wrap a value into [-period/2, period/2). */
export function wrapCentered(value: number, period: number): number {
  const wrapped = (((value + period / 2) % period) + period) % period;
  return wrapped - period / 2;
}

/**
 * Archimedean spiral track geometry r(θ) = r0 + bθ with exact arc length
 * F(r) = [r√(r²+b²) + b² asinh(r/b)] / (2b), inverted with Halley's method
 * (cubic convergence).
 */
export class BluRayTrackGeometry {
  readonly r0: number;
  readonly b: number;
  readonly pitchMm: number;
  readonly clusterLengthMm: number;
  readonly sectorLengthMm: number;
  private readonly f0: number;

  constructor(
    options: {
      innerRadiusMm?: number;
      trackPitchUm?: number;
      channelBitLengthNm?: number;
    } = {},
  ) {
    this.r0 = options.innerRadiusMm ?? INNER_RADIUS_MM;
    this.pitchMm = (options.trackPitchUm ?? TRACK_PITCH_UM) / 1000;
    this.b = this.pitchMm / (2 * Math.PI);
    const bitMm = (options.channelBitLengthNm ?? CHANNEL_BIT_LENGTH_NM) * 1e-6;
    this.clusterLengthMm = CHANNEL_BITS_PER_RUB * bitMm;
    this.sectorLengthMm = this.clusterLengthMm / SECTORS_PER_CLUSTER;
    this.f0 = this.primitive(this.r0);
  }

  private primitive(r: number): number {
    const b = this.b;
    return (r * Math.sqrt(r * r + b * b) + b * b * Math.asinh(r / b)) / (2 * b);
  }

  /** Arc length (mm) from the data-zone start to radius r. */
  arcLengthAtRadius(radiusMm: number): number {
    return this.primitive(radiusMm) - this.f0;
  }

  /** Solve r for a given arc length with Halley iteration (cubic convergence). */
  radiusAtArc(arcMm: number): { radiusMm: number; iterations: number } {
    const b = this.b;
    // Area approximation is already accurate to ~1e-9 relative; refine anyway.
    let r = Math.sqrt(this.r0 * this.r0 + (arcMm * this.pitchMm) / Math.PI);
    let iterations = 0;
    for (; iterations < 8; iterations++) {
      const f = this.primitive(r) - this.f0 - arcMm;
      const root = Math.sqrt(r * r + b * b);
      const d1 = root / b;
      const d2 = r / (b * root);
      const step = (2 * f * d1) / (2 * d1 * d1 - f * d2);
      r -= step;
      if (Math.abs(step) < 1e-13) {
        iterations++;
        break;
      }
    }
    return { radiusMm: r, iterations };
  }

  locateArc(arcMm: number, tangentialPeriodNm = 6 * CHANNEL_BIT_LENGTH_NM): TrackLocation {
    const { radiusMm } = this.radiusAtArc(arcMm);
    const spiralAngleRad = (radiusMm - this.r0) / this.b;
    const twoPi = 2 * Math.PI;
    const thetaRad = ((spiralAngleRad % twoPi) + twoPi) % twoPi;
    const revolution = Math.floor(spiralAngleRad / twoPi);
    // One more turn lengthens the path by the arc of a full revolution.
    const nextArc = this.arcLengthAtRadius(radiusMm + this.pitchMm);
    const revolutionLengthNm = (nextArc - arcMm) * 1e6;
    const sectorOffset = Math.floor(arcMm / this.sectorLengthMm);
    return {
      psn: FIRST_LAYER0_PSN + sectorOffset,
      sectorOffset,
      clusterIndex: Math.floor(sectorOffset / SECTORS_PER_CLUSTER),
      arcMm,
      radiusMm,
      spiralAngleRad,
      thetaRad,
      circumferenceMm: twoPi * radiusMm,
      revolution,
      interTrackSlipNm: wrapCentered(revolutionLengthNm, tangentialPeriodNm),
    };
  }

  locateSector(sectorOffset: number, tangentialPeriodNm?: number): TrackLocation {
    return this.locateArc(sectorOffset * this.sectorLengthMm, tangentialPeriodNm);
  }

  locatePsn(psn: number, tangentialPeriodNm?: number): TrackLocation {
    return this.locateSector(psn - FIRST_LAYER0_PSN, tangentialPeriodNm);
  }

  locateCluster(clusterIndex: number, tangentialPeriodNm?: number): TrackLocation {
    return this.locateSector(clusterIndex * SECTORS_PER_CLUSTER, tangentialPeriodNm);
  }

  /** Reverse lookup of an arbitrary disc point onto the nearest spiral turn. */
  nearestCluster(radiusMm: number, thetaRad: number): NearestCluster {
    const twoPi = 2 * Math.PI;
    const theta = ((thetaRad % twoPi) + twoPi) % twoPi;
    const turns = Math.max(0, Math.round((radiusMm - this.r0) / this.pitchMm - theta / twoPi));
    const trackRadiusMm = this.r0 + this.pitchMm * (turns + theta / twoPi);
    const arc = this.arcLengthAtRadius(trackRadiusMm);
    const sectorOffset = Math.max(0, Math.floor(arc / this.sectorLengthMm));
    return {
      clusterIndex: Math.floor(sectorOffset / SECTORS_PER_CLUSTER),
      sectorOffset,
      psn: FIRST_LAYER0_PSN + sectorOffset,
      trackRadiusMm,
      revolution: turns,
      radialErrorUm: (radiusMm - trackRadiusMm) * 1000,
    };
  }

  /** Radius reached after writing `clusters` clusters from the data-zone start. */
  radiusAfterClusters(clusters: number): number {
    return this.radiusAtArc(clusters * this.clusterLengthMm).radiusMm;
  }

  /** Clusters required to fill the band from r0 to `radiusMm`. */
  clustersToRadius(radiusMm: number): number {
    return Math.ceil(this.arcLengthAtRadius(radiusMm) / this.clusterLengthMm);
  }
}

export const BD_GEOMETRY = new BluRayTrackGeometry();
