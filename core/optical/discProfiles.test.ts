import { createHash } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  checkProfile, discLibrary, libraryFor, measuredProduct, measuredProfile, packCode, profileImageOptions, profilesFor, profileStock,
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
    [{ ...product("mkm-bd-r-verbatim-ime"), twistDeg: 1.25 }, 370000, []],
  ] as const).map(([profile, clusters, pick]) => {
    const spiral = fittedSpiral(profileStock(profile));
    const positions = [0, 1, 999.5, 50000, 123456, ...(clusters > 300000 ? [6000000] : []), clusters * 32 - 1].map((sector) => {
      const { radiusMm, thetaRad } = spiral.locateSector(sector);
      return { sector, radiusMm, thetaRad };
    });
    // Blu-ray clusters depend on the ones before them, so only the track positions are shared.
    if (!pick.length) return { profile, clusters, positions, field: "wedges", hashes: {} };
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
    expect(discLibrary).toHaveLength(35);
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

  it("trusts a DVD-R's code only while the disc is blank", () => {
    // Real numbers: the first test DVD, measured again after the drive reported another code.
    const measured = { ...product("tyg03"), innerMm: 23.93409, outerMm: 57.98717, source: "measured" as const };
    const reloaded = { ...measured, mediaId: packCode("DVD-R", "CMC MAG. AM3") };
    expect(reloaded.mediaId).toBe("");
    expect(profilesFor([reloaded], "dvdr", "DVD-R", "TYG03")).toEqual([reloaded]);
    expect(measuredProduct(reloaded)?.name).toBe(product("tyg03").name);
    expect(measuredProduct({ ...measured, mediaId: "CMC MAG. AM3" })?.name).toBe(product("tyg03").name);
    expect(measuredProduct({ ...measured, outerMm: 57.9 })).toBeUndefined();
    expect(packCode("DVD-R", "CMC MAG. AM3", "TYG03")).toBe("TYG03");
    expect(packCode("DVD+R", "RITEK-F16-01", "OTHER")).toBe("RITEK-F16-01");
    expect(packCode("CD-R", "97:26.66")).toBe("97:26.66");
  });

  it("names a measured pack after its track, never after its code", () => {
    const { innerMm, outerMm } = { innerMm: 23.986975, outerMm: 57.987942 }; // The first real Blu-ray test disc.
    const [verbatim] = libraryFor("BD-R", "CMCMAG BA5");
    expect(measuredProduct({ ...verbatim, innerMm, outerMm, pitch: [0, 0, 0] })).toBeUndefined();
    expect(measuredProduct(verbatim)?.name).toBe(verbatim.name);
    expect(measuredProduct(product("maxell-cd-r-700"))?.name).toBe("Maxell CD-R 700 MB");
    // These two DVD+R products differ by 4°, so neither name is certain.
    expect(measuredProduct(product("philips-dvd-plus-r"))).toBeUndefined();
  });

  it("refuses values that no disc could have", () => {
    const good = product("tyg03");
    for (const bad of [null, {}, { ...good, name: " " }, { ...good, innerMm: 30 }, { ...good, outerMm: NaN }, { ...good, twistDeg: 90 },
      { ...good, sectors: 1.5 }, { ...good, pitch: [0, 0] }, { ...good, kind: "CD-R" }, { ...good, format: "bdr" }, { ...product("ime-bx6a031"), kind: "BD-RE" }]) {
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
