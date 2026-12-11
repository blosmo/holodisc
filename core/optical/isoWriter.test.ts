import { describe, expect, it } from "vitest";
import { applyScrambler, buildDataFrame, PRESET_BYTE_PATTERNS } from "./channel";
import {
  buildBurnCommands,
  buildIsoImage,
  calibrationBands,
  DATA_START_LBA,
  generateIsoClusters,
  ISO_SIZE_PRESETS,
  isMetadataLba,
  MAX_FILE_SECTORS,
  parseIso,
  planIso,
} from "./isoWriter";
import { projectMultiviewField, starMesh } from "./multiview";
import { FIRST_LAYER0_PSN, CLUSTERS_PER_LAYER } from "./params";

const date = new Date(Date.UTC(2026, 11, 8, 12, 0, 0));

function onDisc(image: Uint8Array, lba: number) {
  const payload = image.subarray(lba * 2048, (lba + 1) * 2048);
  return applyScrambler(buildDataFrame(payload), FIRST_LAYER0_PSN + lba).subarray(0, 2048);
}

describe("ISO plan", () => {
  it("plans cluster-aligned files and PSNs", () => {
    const plan = planIso({ mode: "hologram", clusters: 64 });
    expect(plan.totalSectors).toBe(2048);
    expect(plan.totalBytes).toBe(4 * 1024 * 1024);
    expect(plan.psnStart).toBe(0x100000);
    expect(plan.psnEnd).toBe(0x100000 + 2047);
    expect(plan.files).toEqual([{ name: "HOLO0000.BIN;1", lba: DATA_START_LBA, sectors: 2016, sizeBytes: 2016 * 2048 }]);
    expect(plan.coveredRadiusMm[1]).toBeGreaterThan(24);
  });

  it("splits full-layer images into < 4 GiB files", () => {
    const plan = planIso({ mode: "hologram", clusters: CLUSTERS_PER_LAYER });
    expect(plan.files.length).toBe(Math.ceil((plan.totalSectors - 32) / MAX_FILE_SECTORS));
    for (const f of plan.files) expect(f.sizeBytes).toBeLessThan(2 ** 32);
    expect(plan.coveredRadiusMm[1]).toBeGreaterThan(57.9);
  });

  it("rejects out-of-range sizes", () => {
    expect(() => planIso({ mode: "calibration", clusters: 1 })).toThrow(RangeError);
    expect(() => planIso({ mode: "calibration", clusters: CLUSTERS_PER_LAYER + 1 })).toThrow(RangeError);
  });

  it("offers the UI size presets", () => {
    expect(ISO_SIZE_PRESETS.map((p) => p.clusters)).toEqual([64, 1024, 2048]);
  });
});

describe("calibration image", () => {
  const clusters = 14;
  const image = buildIsoImage({ mode: "calibration", clusters, createdAt: date });

  it("is a valid ISO-9660 volume", () => {
    const iso = parseIso(image);
    expect(iso.volumeId).toBe("HOLODISC_CAL");
    expect(iso.volumeSpaceSize).toBe(clusters * 32);
    expect(iso.logicalBlockSize).toBe(2048);
    expect(iso.files).toEqual([{ name: "HOLO0000.BIN;1", lba: 32, size: (clusters * 32 - 32) * 2048 }]);
    expect(String.fromCharCode(...image.subarray(17 * 2048 + 1, 17 * 2048 + 6))).toBe("CD001");
    expect(image[17 * 2048]).toBe(255);
  });

  it("burns each concentric ring as its exact Q pattern", () => {
    const bands = calibrationBands(clusters);
    expect(bands).toHaveLength(PRESET_BYTE_PATTERNS.length);
    for (const band of bands) {
      const lba = band.firstLba + 33 < clusters * 32 ? band.firstLba + 33 : band.firstLba + 1;
      const disc = onDisc(image, lba);
      if (isMetadataLba(lba)) continue;
      const bytes = band.pattern.bytes;
      const set = new Set(bytes);
      expect(Array.from(disc).every((b) => set.has(b))).toBe(true);
      expect(band.rEndMm).toBeGreaterThan(band.rStartMm);
      expect(band.psnEnd - band.psnStart + 1).toBe(band.clusterCount * 32);
    }
  });

  it("streams identical clusters through the generator", () => {
    const chunks = [...generateIsoClusters({ mode: "calibration", clusters, createdAt: date })];
    expect(chunks).toHaveLength(clusters);
    expect(Buffer.from(chunks[3].bytes).equals(Buffer.from(image.subarray(3 * 65536, 4 * 65536)))).toBe(true);
  });
});

describe("hologram image", () => {
  const field = projectMultiviewField(starMesh(), { views: 8, radialBins: 32, angularBins: 128 });

  it("writes carrier and dark-field patterns that survive the burner scrambler", () => {
    const clusters = 16;
    const image = buildIsoImage({ mode: "hologram", clusters, field, createdAt: date });
    expect(parseIso(image).volumeId).toBe("HOLODISC");
    const allowed = new Set([...field.cell.carrier.bytes, ...field.cell.filler.bytes]);
    let carrierBytes = 0;
    let fillerBytes = 0;
    for (let lba = 32; lba < clusters * 32; lba += 7) {
      const disc = onDisc(image, lba);
      for (const b of disc) {
        expect(allowed.has(b)).toBe(true);
        if (field.cell.carrier.bytes.includes(b)) carrierBytes++;
        else fillerBytes++;
      }
    }
    expect(carrierBytes).toBeGreaterThan(0);
    expect(fillerBytes).toBeGreaterThan(carrierBytes);
  });

  it("requires a field", () => {
    expect(() => buildIsoImage({ mode: "hologram", clusters: 2 })).toThrow();
  });
});

describe("burn commands", () => {
  it("emits the exact xorriso and cdrskin lines", () => {
    const burn = buildBurnCommands("holodisc.iso", "/dev/sr0");
    expect(burn.xorriso).toBe("xorriso -as cdrecord -v dev=/dev/sr0 -dao holodisc.iso");
    expect(burn.cdrskin).toBe("cdrskin -v dev=/dev/sr0 stream_recording=on -dao holodisc.iso");
    expect(burn.findDrive).toBe("xorriso -devices");
    const checklist = burn.checklist.join(" ");
    expect(checklist).toMatch(/BU40N/);
    expect(checklist).toMatch(/IOKit SCSI/);
    expect(checklist).toMatch(/HTL/);
    const warnings = burn.warnings.join(" ");
    expect(warnings).toMatch(/Finder/);
    expect(warnings).toMatch(/hdiutil/);
    expect(warnings).toMatch(/LTH/);
    expect(warnings).toMatch(/BD-RE/);
    expect(buildBurnCommands("my disc.iso", "/dev/sr0").xorriso).toContain("'my disc.iso'");
  });
});
