import { expect, test } from "vitest";
import type { BurnProgress, DiscProbe } from "../tauriBridge";
import { opticalImageInfo } from "../tauriBridge";
import { burnReport, dvdCloseFailed } from "./burnReport";
import { isBdPreset } from "./driveProfiles";
import { studioStock } from "./studioIso";

test("the report keeps drive responses without sharing project names or file paths", () => {
  const probe = { product: "GT50N", revision: "1.03", profileName: "DVD-R", vendor: "hp",
    mediaId: "/home/secret/project" } as DiscProbe;
  const progress = { stage: "failed", failedAt: "finalizing", requestedKbs: 2770, driveStartKbs: 2770,
    driveEndKbs: 2770, bytesWritten: 65536,
    message: "CLOSE SESSION failed: SCSI sense 5/72/03. CLOSE TRACK failed: SCSI sense 5/24/00. C:\\Users\\secret\\personal.iso"
  } as BurnProgress;
  const text = burnReport("dvdr", "windows", undefined, probe, "x2", progress);
  for (const token of ["GT50N", "1.03", "DVD-R", "2×", "2,770", "finalizing", "CLOSE SESSION", "5/72/03", "CLOSE TRACK", "5/24/00"])
    expect(text).toContain(token);
  expect(text).not.toMatch(/secret|Users|iso|home|project/);
  expect(dvdCloseFailed("dvdr", { ...progress, message: "READ(10) LBA 0 failed" })).toBe(false);
  expect(dvdCloseFailed("bdr", progress)).toBe(false);
  expect(dvdCloseFailed("dvdr", { ...progress, failedAt: "writing", message: "Interrupted" })).toBe(false);
});

test("project and drive-test paths accept the same manual radii", () => {
  for (const stock of ["verbatIMeBX6A031", "23.985465,57.972866", "23.985465000,57.972866000"] as const) {
    expect(studioStock({ format: "bdr", mediaPreset: stock, spiralShearTrimDeg: 0 }).bdStock).toBe(stock);
    expect(opticalImageInfo(stock).mediaPreset).toBe(stock);
  }
  for (const bad of ["24,59", "23.899,58", "24, 58", "24,58.0000000001", "24e0,58", "standard", "dvdR47"])
    expect(isBdPreset(bad)).toBe(false);
});

test("the report distinguishes nominal rates, host throughput and sampled verification", () => {
  const progress = { stage: "completed", speedMbS: 2.25, requestedKbs: 2770,
    evidence: { requiredSamples: 3, verifiedSamples: 3, cacheFlushed: true, finalDiscStatus: 2 }, bytesWritten: 65536 } as BurnProgress;
  const text = burnReport("dvdr", "windows", undefined, null, "x2", progress);
  expect(text).toContain("Drive rates unavailable");
  expect(text).toContain("2.25 MiB/s");
  expect(text).toContain("Verified sectors: 3/3");
  expect(text).toContain("Visibility must be checked separately");
});

test("data transfer, closure and readback are distinct observations", () => {
  const full = { stage: "failed", failedAt: "finalizing", message: "READ(10) LBA 80 failed",
    bytesWritten: 65536, totalBytes: 65536, evidence: { cacheFlushed: true, finalDiscStatus: 2,
      verifiedSamples: 1, requiredSamples: 3 } } as BurnProgress;
  const report = (p: BurnProgress) => burnReport("bdr", "linux", undefined, null, "x2", p);
  expect(report(full)).toContain("Verified sectors: 1/3");
  expect(report(full)).toContain("Disc closure: confirmed");
  expect(report(full)).toContain("Error: READ(10)");
  expect(report({ ...full, evidence: { ...full.evidence!, finalDiscStatus: 1 } }))
    .toContain("Disc closure: unconfirmed");
  expect(report({ ...full, stage: "completed", evidence: { ...full.evidence!, requiredSamples: 0, verifiedSamples: 0 } }))
    .toContain("No readback requested");
});
