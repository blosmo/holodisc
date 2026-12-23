import { expect, test } from "vitest";
import type { BurnProgress, DiscProbe } from "../tauriBridge";
import { opticalImageInfo } from "../tauriBridge";
import { burnReportUrl, shareableBurnDetails } from "./burnReportLink";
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
  expect(shareableBurnDetails(text)).toBe(text);
  expect(text).toContain(import.meta.env.MODE === "nightly" ? "HoloDisc 2.3.1-nightly" : "HoloDisc 2.3.0");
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

test("the web draft keeps sanitized diagnostics in the fragment and only the symptom in the query", () => {
  const probe = { product: "WH14NS40", revision: "1.03", profileName: "BD-R SRM", vendor: "LG",
    mediaId: "CMCMAG BA5", bdPolarity: "htl", maxWriteSpeedKbs: 26970, capacityBlocks: 12219392 } as DiscProbe;
  const progress = { stage: "completed", bytesWritten: 65536, requestedKbs: 8990, driveStartKbs: 8990,
    driveEndKbs: 8990, usedWrite10Fallback: true } as BurnProgress;
  const receipt = [
    burnReport("bdr", "windows", undefined, probe, "x2", progress),
    "Drive test · cmcmagBA5 · Trim -10°",
    "Light: 135° / 60°",
    "5 s · 8.5 MiB/s · 65536 / 65536 bytes",
    "Result: completed · ejected",
  ].join("\n");
  const link = new URL(burnReportUrl(receipt, "Only rings"));
  expect(link.origin + link.pathname).toBe("https://www.holodisc.app/report");
  expect(link.search).toBe("?result=rings");
  expect(new URLSearchParams(link.hash.slice(1)).get("details")).toBe(receipt);
  expect(link.href).not.toMatch(/[\r\n"`$;|&]/);
  expect(burnReportUrl("", "Only rings")).toBe("https://www.holodisc.app/report?result=rings");
  expect(burnReportUrl("")).toBe("https://www.holodisc.app/report");
});

test("legacy receipts retain the device response, never paths, arbitrary setting values or raw errors", () => {
  const receipt = [
    "Error: CLOSE SESSION failed: SCSI sense 5/72/03. C:\\Users\\secret\\personal.iso",
    "Drive: /dev/sr0 · Firmware: 1.03", "Disc: DVD-R · Media ID: /home/secret",
    "Serial: 12345", "Project: private", "private · Trim 2°", "https://example.com/?token=secret",
    "Selected speed: Max",
  ].join("\n");
  const url = new URL(burnReportUrl(receipt, "Clear image", true));
  expect(url.search).toBe("?result=failed");
  expect(new URLSearchParams(url.hash.slice(1)).get("details"))
    .toBe("Error: CLOSE SESSION · SCSI sense 5/72/03\nSelected speed: Max");
  expect(shareableBurnDetails("Error: " + "WRITE(10) ".repeat(1000)).length).toBeLessThanOrEqual(1500);
});
