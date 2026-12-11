import { describe, expect, it } from "vitest";
import {
  BD_GEOMETRY,
  BIS_CLUSTER_BYTES,
  BluRayTrackGeometry,
  CHANNEL_BITS_PER_FRAME,
  CHANNEL_BITS_PER_RUB,
  CLUSTERS_PER_LAYER,
  FIRST_LAYER0_PSN,
  FRAME_DATA_BITS,
  INNER_RADIUS_MM,
  LDC_CLUSTER_BYTES,
  OUTER_RADIUS_MM,
  RECORDING_FRAMES_PER_RUB,
  RUN_IN_CHANNEL_BITS,
  RUN_OUT_CHANNEL_BITS,
  SECTORS_PER_CLUSTER,
  SECTORS_PER_LAYER,
  TRACK_PITCH_MM,
  wrapCentered,
} from "./params";

describe("ISO/IEC 30190 constants", () => {
  it("are internally consistent", () => {
    expect(CHANNEL_BITS_PER_FRAME).toBe(30 + 1902);
    expect(RUN_IN_CHANNEL_BITS + RECORDING_FRAMES_PER_RUB * CHANNEL_BITS_PER_FRAME + RUN_OUT_CHANNEL_BITS).toBe(CHANNEL_BITS_PER_RUB);
    expect(LDC_CLUSTER_BYTES).toBe(496 * 152);
    expect(BIS_CLUSTER_BYTES).toBe(496 * 3);
    expect(FRAME_DATA_BITS).toBe(1268);
    expect(SECTORS_PER_LAYER % SECTORS_PER_CLUSTER).toBe(0);
    expect(CLUSTERS_PER_LAYER).toBe(381_856);
    expect(FIRST_LAYER0_PSN).toBe(1_048_576);
  });

  it("fills the 24–58 mm data zone with one layer of clusters", () => {
    const rEnd = BD_GEOMETRY.radiusAfterClusters(CLUSTERS_PER_LAYER);
    expect(rEnd).toBeGreaterThan(57.9);
    expect(rEnd).toBeLessThan(OUTER_RADIUS_MM + 0.05);
  });
});

describe("BluRayTrackGeometry", () => {
  const g = new BluRayTrackGeometry();

  it("starts at the inner radius at PSN 0x00100000", () => {
    const loc = g.locatePsn(FIRST_LAYER0_PSN);
    expect(loc.radiusMm).toBeCloseTo(INNER_RADIUS_MM, 12);
    expect(loc.thetaRad).toBe(0);
    expect(loc.clusterIndex).toBe(0);
    expect(loc.circumferenceMm).toBeCloseTo(2 * Math.PI * 24, 9);
  });

  it("inverts arc length with Halley convergence in a few iterations", () => {
    for (const arc of [0.001, 1234.5, 5e6, 2.7e7]) {
      const { radiusMm, iterations } = g.radiusAtArc(arc);
      expect(iterations).toBeLessThanOrEqual(4);
      expect(g.arcLengthAtRadius(radiusMm)).toBeCloseTo(arc, 4);
    }
  });

  it("advances one track pitch per revolution", () => {
    const r1 = g.locateArc(1000);
    const arcNext = g.arcLengthAtRadius(r1.radiusMm + TRACK_PITCH_MM);
    const r2 = g.locateArc(arcNext);
    expect(r2.revolution - r1.revolution).toBe(1);
    expect(r2.thetaRad).toBeCloseTo(r1.thetaRad, 6);
  });

  it("maps cluster, sector and PSN consistently", () => {
    const c = g.locateCluster(100);
    expect(c.sectorOffset).toBe(3200);
    expect(c.psn).toBe(FIRST_LAYER0_PSN + 3200);
    expect(g.locatePsn(c.psn).radiusMm).toBeCloseTo(c.radiusMm, 12);
    expect(g.locateSector(3201).clusterIndex).toBe(100);
  });

  it("reverse-looks up (r, θ) to the nearest cluster", () => {
    for (const cluster of [0, 7, 1000, 200_000]) {
      const loc = g.locateCluster(cluster);
      const near = g.nearestCluster(loc.radiusMm, loc.thetaRad + 1e-9);
      expect(near.clusterIndex).toBe(cluster);
      expect(Math.abs(near.radialErrorUm)).toBeLessThan(1e-3);
    }
  });

  it("reports wrapped inter-track slip within ±Λt/2", () => {
    const loc = g.locateCluster(5000, 894);
    expect(Math.abs(loc.interTrackSlipNm)).toBeLessThanOrEqual(447);
    expect(wrapCentered(10, 4)).toBeCloseTo(-2);
    expect(wrapCentered(-1, 4)).toBeCloseTo(-1);
  });

  it("clamps reverse lookups inside the hub to cluster 0", () => {
    expect(g.nearestCluster(10, 1).clusterIndex).toBe(0);
    expect(g.clustersToRadius(24.31)).toBeGreaterThan(2000);
  });
});
