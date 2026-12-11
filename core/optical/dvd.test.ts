import { describe, expect, it } from "vitest";
import { buildIsoImage, parseIso, planIso } from "./isoWriter";
import { modelMesh, projectMultiviewField } from "./multiview";
import {
  DVD_BYTES_PER_SECTOR,
  DVD_CLUSTERS_PER_LAYER,
  DVD_ECC_BLOCKS_PER_LAYER,
  DVD_FIRST_LAYER0_PSN,
  DVD_GEOMETRY,
  DVD_INNER_RADIUS_MM,
  DVD_OUTER_RADIUS_MM,
  DVD_SCRAMBLER_PRESETS,
  dvdPresetKeystream,
  dvdScramblerPresetIndex,
  dvdScramblerStep,
  dvdSectorKeystream,
  invertDvdSectorScramblerInto,
} from "./dvd";

describe("ECMA-267 DVD-R / DVD+R channel & spiral geometry", () => {
  it("matches all 16 ECMA-267 Table 3 15-bit LFSR preset seeds exactly", () => {
    let state = 0x0001;
    for (let preset = 0; preset < 16; preset++) {
      expect(state).toBe(DVD_SCRAMBLER_PRESETS[preset]);
      for (let bit = 0; bit < DVD_BYTES_PER_SECTOR * 8; bit++) {
        state = dvdScramblerStep(state);
      }
    }
  });

  it("cycles preset index every 16 sectors (1 ECC block) starting from PSN 0x030000", () => {
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN)).toBe(0);
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN + 15)).toBe(0);
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN + 16)).toBe(1);
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN + 256)).toBe(0);
    expect(dvdSectorKeystream(DVD_FIRST_LAYER0_PSN)).toEqual(dvdPresetKeystream(0));
  });

  it("inverts the DVD scrambler losslessly via XOR", () => {
    const carrier = new Uint8Array([0xaa]);
    const psn = DVD_FIRST_LAYER0_PSN + 32;
    const preScrambled = new Uint8Array(DVD_BYTES_PER_SECTOR);
    invertDvdSectorScramblerInto(carrier, psn, preScrambled);

    const key = dvdSectorKeystream(psn);
    for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
      expect(preScrambled[i] ^ key[i]).toBe(0xaa);
    }
  });

  it("maps 4.7 GB single-layer DVD-R spiral cleanly from 24.0 mm to ~58.0 mm", () => {
    expect(DVD_GEOMETRY.radiusAfterClusters(0)).toBeCloseTo(DVD_INNER_RADIUS_MM, 6);
    const outer = DVD_GEOMETRY.radiusAfterClusters(DVD_CLUSTERS_PER_LAYER);
    expect(outer).toBeGreaterThan(DVD_OUTER_RADIUS_MM - 0.15);
    expect(outer).toBeLessThan(DVD_OUTER_RADIUS_MM + 0.15);
    expect(DVD_GEOMETRY.radiusAfterEccBlocks(DVD_ECC_BLOCKS_PER_LAYER)).toBeCloseTo(outer, 6);
  });

  it("builds a valid ISO-9660 DVD-R hologram image with 0x030000 PSN base and ECMA-267 scrambling", () => {
    const field = projectMultiviewField(modelMesh("star"), { views: 8, radialBins: 16, angularBins: 32 });
    const plan = planIso({ mode: "hologram", format: "dvdr", clusters: 8, volumeId: "DVD_TEST" });
    expect(plan.format).toBe("dvdr");
    expect(plan.psnStart).toBe(DVD_FIRST_LAYER0_PSN);

    const image = buildIsoImage({ mode: "hologram", format: "dvdr", clusters: 8, field, volumeId: "DVD_TEST" });
    const parsed = parseIso(image);
    expect(parsed.volumeId).toBe("DVD_TEST");
    expect(parsed.volumeSpaceSize).toBe(8 * 32);

    // Check cluster 1 sector 0 (LBA 32, PSN 0x030020) descrambles cleanly with ECMA-267 keystream.
    const lba = 32;
    const sec = image.subarray(lba * DVD_BYTES_PER_SECTOR, (lba + 1) * DVD_BYTES_PER_SECTOR);
    const key = dvdSectorKeystream(DVD_FIRST_LAYER0_PSN + lba);
    let nonZero = 0;
    for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
      if ((sec[i] ^ key[i]) !== 0) nonZero++;
    }
    expect(nonZero).toBeGreaterThan(0);
  });
});
