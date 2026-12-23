import { createHash } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  checkProfile, discLibrary, libraryFor, measuredProfile, profileImageOptions, profilesFor, profileStock,
  setupRingField, type DiscProfile,
} from "./discProfiles";
import { generateIsoClusters } from "./isoWriter";
import { fittedSpiral } from "./mediaStock";
import type { MultiviewField } from "./multiview";

const product = (id: string): DiscProfile => {
  const { hub, ...profile } = discLibrary.find((p) => p.id === `library:${id}`)!;
  return profile;
};
const golden = new URL("../../core/schema/fixtures/disc-profiles.json", import.meta.url);

/** Eight wide wedges between 30 and 53 mm, with solid rings outside them. */
function wedges(rMinMm: number) {
  const radialBins = 330, angularBins = 960, rMaxMm = 58;
  const field = new Float32Array(radialBins * angularBins);
  for (let i = 0; i < radialBins; i++) for (let j = 0; j < angularBins; j++) {
    const r = rMinMm + (i + 0.5) / radialBins * (rMaxMm - rMinMm);
    field[i * angularBins + j] = r < 30 || r > 53 ? 1 : Math.floor(j / 60) % 2 ? 0 : 1;
  }
  return { field, radialBins, angularBins, rMinMm, rMaxMm };
}

// macOS and Rust read this file. A profile must mean the same disc on every platform.
function goldenCases() {
  return ([
    [{ ...product("maxell-cd-r-700"), twistDeg: 1.5, plainRing: true }, 10000, [40, 1600, 3520, 9000]],
    [{ ...product("tyg03"), twistDeg: -2 }, 60000, [40, 9000, 33000, 59000]],
  ] as const).map(([profile, clusters, pick]) => {
    const spiral = fittedSpiral(profileStock(profile));
    const positions = [0, 1, 999.5, 50000, 123456, clusters * 32 - 1].map((sector) => {
      const { radiusMm, thetaRad } = spiral.locateSector(sector);
      return { sector, radiusMm, thetaRad };
    });
    const shape = wedges(profile.format === "cdr700" ? 25 : 24);
    const field = { ...shape, cell: { carrier: { bytes: [0xaa] }, filler: { bytes: [0] } } } as unknown as MultiviewField;
    const wanted = new Set<number>(pick);
    const hashes: Record<string, string> = {};
    for (const { clusterIndex, bytes } of generateIsoClusters({
      mode: "hologram", format: profile.format, clusters, volumeId: "PROFILE", field, radialMapping: "physical",
      ...profileImageOptions(profile), createdAt: new Date("2026-12-22T00:00:00Z"), onlyClusters: wanted,
    })) hashes[clusterIndex] = createHash("sha256").update(bytes).digest("hex");
    return { profile, clusters, positions, field: "wedges", hashes };
  });
}

describe("disc profiles", () => {
  it("names every library product and accepts each one", () => {
    expect(discLibrary).toHaveLength(29);
    for (const { hub, ...profile } of discLibrary) expect(checkProfile(profile)).toEqual(profile);
    expect(product("verbatim-dvd-plus-r-azo-43498").name).toBe("Verbatim DVD+R AZO 43498");
    expect(product("ritek-cd-rw-excellent-x").name).toBe("Ritek CD-RW Excellent X");
  });

  it("keeps an ambiguous media code ambiguous", () => {
    expect(libraryFor("CD-R", "97:26.66").map((p) => p.name)).toHaveLength(3);
    expect(libraryFor("CD-R", "97:99.99")).toEqual([]);
  });

  it("offers only profiles that can fit the inserted disc, newest first", () => {
    const a = { ...product("maxell-cd-r-700"), id: "a", measuredAt: "2026-12-01" };
    const b = { ...a, id: "b", measuredAt: "2026-12-20" };
    const other = { ...product("verbatim-azo-43438"), id: "c" };
    const dvd = { ...product("tyg03"), id: "d" };
    expect(profilesFor([a, other, b, dvd], "cdr700", "CD-R", "97M26S66F".replace(/[MSF]/g, ":").slice(0, 8)).map((p) => p.id)).toEqual(["b", "a"]);
    expect(profilesFor([a, other, b, dvd], "cdr700").map((p) => p.id)).toHaveLength(3);
    expect(profilesFor([a, b], "dvdr", "DVD-R", "TYG03")).toEqual([]);
    // The drive can fail to read the code. The type of disc still decides.
    expect(profilesFor([dvd], "dvdr", "DVD+R")).toEqual([]);
    expect(profilesFor([dvd], "dvdr", "DVD-R")).toEqual([dvd]);
    expect(profilesFor([a], "cdr700", "CD-RW", null)).toEqual([]);
  });

  it("turns a measurement into a saved profile, unconfirmed until the rings are seen", () => {
    const { sectors, innerMm, outerMm, pitch } = product("maxell-cd-r-700");
    const saved = measuredProfile({
      id: "x", name: " Shelf pack ", format: "cdr700", kind: "CD-R", mediaId: "97:26.66", drive: "HL-DT-ST BD-RE BP71N",
      measuredAt: "2026-12-22T10:00:00Z",
      result: { fit: { sectors, sectorLengthMm: 16, inner: innerMm, outer: outerMm, pitch }, rmsDeg: 0.3, positions: 30, kBps: 2822 },
    });
    expect(saved).toMatchObject({ name: "Shelf pack", ringsSeen: false, plainRing: true, source: "measured" });
    expect(checkProfile(JSON.parse(JSON.stringify(saved)))).toEqual(saved);
  });

  it("refuses values that no disc could have", () => {
    const good = product("tyg03");
    for (const bad of [null, {}, { ...good, name: " " }, { ...good, innerMm: 30 }, { ...good, outerMm: NaN }, { ...good, twistDeg: 90 },
      { ...good, sectors: 1.5 }, { ...good, pitch: [0, 0] }, { ...good, kind: "CD-R" }, { ...good, format: "bdr" }]) {
      expect(() => checkProfile(bad)).toThrow();
    }
  });

  it("draws setup rings without any angle", () => {
    const ring = setupRingField("cdr700");
    expect(ring.angularBins).toBe(1);
    expect(ring.field[Math.round((29 - ring.rMinMm) * 10)]).toBe(1);
    expect(ring.field[Math.round((33 - ring.rMinMm) * 10)]).toBe(0);
  });

  it("matches the file every platform is tested against", () => {
    const now = goldenCases();
    if (process.env.UPDATE_GOLDEN || !existsSync(golden)) writeFileSync(golden, JSON.stringify(now, null, 1) + "\n");
    expect(JSON.parse(readFileSync(golden, "utf8"))).toEqual(JSON.parse(JSON.stringify(now)));
  });
});
