import { beforeEach, describe, expect, it, vi } from "vitest";
import { discLibrary, measuredProfile, measurementReady, profileStock, type DiscProfile } from "@holodisc/optical/discProfiles";
import { simulatedDrive, twistBetween, type DriveFaults } from "@holodisc/optical/fixtures/simulatedDrive";
import { mediaStocks } from "@holodisc/optical/mediaStock";
import { TimingError } from "@holodisc/optical/discTiming";
import { carrierLibrary } from "@holodisc/optical/gratingSolver";
import { activeProfile, chooseDiscProfile, deleteDiscProfile, parseStore, readStore, saveDiscProfile } from "./discProfileStore";
import { listProducts, logProblem, measureDisc, packName, setupCopy, setupImageSpec, setupProblem, setupState, timingLog } from "./discSetup";

const truth = mediaStocks["maxell-cd-r-700"];
const disc = { format: "cdr700" as const, readable: 352000, capacity: truth.sectors };

function host(faults: DriveFaults = {}) {
  const drive = simulatedDrive(truth, faults);
  const speeds: (number | undefined)[] = [];
  return { speeds, time: async (_: string, lbas: number[], kbps?: number) => { speeds.push(kbps); return drive.time(lbas); } };
}
const product = (id: string, name = id): DiscProfile => {
  const { hub: _, ...p } = discLibrary.find((entry) => entry.id === `library:${id}`)!;
  return { ...p, id: name, name };
};

beforeEach(() => {
  const data = new Map<string, string>();
  vi.stubGlobal("localStorage", { getItem: (k: string) => data.get(k) ?? null, setItem: (k: string, v: string) => data.set(k, v) });
});

describe("disc setup", () => {
  it("measures a disc and saves a profile that draws straight lines", async () => {
    const drive = host(), seen: number[] = [];
    const result = await measureDisc(drive, "d", disc, (f) => seen.push(f));
    const saved = saveDiscProfile(measuredProfile({ id: "a", name: "My pack", format: "cdr700", kind: "CD-R", mediaId: "97:26.66", drive: "BP71N", measuredAt: "2026-12-22T00:00:00Z", result }));
    expect(twistBetween(truth, profileStock(readStore().profiles[0]), 352000)).toBeLessThan(1);
    expect(saved.plainRing).toBe(true);
    expect(seen.at(-1)).toBe(1);
    // A speed command goes out once per attempt, never with every batch.
    expect(drive.speeds[0]).toBe(2822);
    expect(drive.speeds.filter(Boolean).length).toBeLessThan(4);
  });

  it("stops between batches", async () => {
    const stop = new AbortController(), drive = host();
    await expect(measureDisc(drive, "d", disc, (f) => { if (f > 0.2) stop.abort(); }, stop.signal)).rejects.toThrow();
    expect(drive.speeds.length).toBeGreaterThan(0);
  });

  it("sends people to the list when the drive cannot measure", async () => {
    const error = await measureDisc(host({ cached: true }), "d", disc, () => {}).catch((e) => e);
    expect(error).toBeInstanceOf(TimingError);
    expect(setupProblem(error).useList).toBe(true);
    expect(setupProblem("Drive unplugged")).toEqual({ text: "Drive unplugged", useList: false });
  });

  it("keeps every read of a failed measurement for the timing log", async () => {
    const found = { ...disc, kind: "CD-R", mediaId: "97:26.66", drive: "BP71N" };
    const log = timingLog(found, "Linux");
    const error = await measureDisc({ time: async (_, lbas) => lbas.map(() => null) }, "d", found, () => {}, undefined, log).catch((e) => e);
    expect(setupProblem(error)).toEqual({ text: setupCopy.tooSlow, useList: true });
    const saved = JSON.parse(JSON.stringify(logProblem(log, error)));
    expect(saved).toMatchObject({ system: "Linux", disc: found, error: { code: "slow" } });
    expect(saved.steps[0]).toEqual({ kBps: 2822 });
    expect(saved.steps[1].ms).toHaveLength(saved.steps[1].lbas.length);
    expect(logProblem(log, "Drive unplugged").error).toEqual({ code: "drive", message: "Drive unplugged" });
  });

  it("burns four full rings with the plain ring only on the drive that needs it", () => {
    const spec = setupImageSpec("cdr700", "HL-DT-ST BD-RE BP71N");
    expect(spec.fieldU8).toHaveLength(spec.radialBins * spec.angularBins);
    expect(new Set(spec.fieldU8)).toEqual(new Set([0, 255]));
    expect(spec.cdCalibration?.plainRing).toBe(true);
    expect(setupImageSpec("cdr700", "ASUS BW-16D1HT").cdCalibration?.plainRing).toBe(false);
  });

  it("draws bright rings on a dark Blu-ray", () => {
    const spec = setupImageSpec("bdr", "");
    const light = (bytes: number[]) => carrierLibrary().find((carrier) => String([...carrier.bytes]) === String(bytes))!.escapingFraction;
    expect(light(spec.carrierBytes)).toBeGreaterThan(light(spec.fillerBytes) * 5);
  });
});

describe("the next step", () => {
  const cd = { ready: true, isBlank: true, profile: 0x09, detectedFormat: "cdr700" as const };
  const now = (probe: Parameters<typeof setupState>[0]["probe"], note = "", more = {}) =>
    setupState({ drive: true, checking: false, probe, note, ...more });

  it("follows the disc in the drive", () => {
    expect(now(null, "", { drive: false })).toBe("noDrive");
    expect(now(null, "", { checking: true })).toBe("checking");
    expect(now(cd)).toBe("blank");
    expect(now({ ...cd, ready: false })).toBe("problem");
    expect(now({ ready: true, isBlank: true, profile: 0x11, detectedFormat: "dvdr" })).toBe(measurementReady.dvdr ? "blank" : "list");
    expect(now({ ready: true, isBlank: true, profile: 0x41, detectedFormat: "bdr" })).toBe(measurementReady.bdr ? "blank" : "list");
    // Rewritable Blu-ray.
    expect(now({ ready: true, isBlank: true, profile: 0x43, detectedFormat: "bdr" })).toBe("other");
  });

  it("measures a finished disc, which is never ready to burn", () => {
    expect(now({ ...cd, ready: false, isBlank: false })).toBe("finished");
    expect(now({ ready: false, isBlank: false, profile: 0x08, detectedFormat: null })).toBe("finished");
    expect(now({ ready: false, isBlank: false, profile: 0x10, detectedFormat: null })).toBe(measurementReady.dvdr ? "finished" : "list");
    expect(now({ ready: false, isBlank: false, profile: 0x40, detectedFormat: null })).toBe(measurementReady.bdr ? "finished" : "list");
  });

  it("tells an empty drive from a broken one", () => {
    for (const note of ["", "No disc in drive", "Medium not present"]) expect(now(null, note)).toBe("empty");
    expect(now(null, "Drive is becoming ready")).toBe("checking");
    expect(now(null, "Access denied")).toBe("problem");
  });

  it("gives every pack its own name", () => {
    expect(packName("CD-R pack", [])).toBe("CD-R pack");
    expect(packName("CD-R pack", ["cd-r pack", "CD-R pack 2"])).toBe("CD-R pack 3");
  });
});

describe("the product list", () => {
  const list = (more = {}) => listProducts({ kind: null, format: null, type: null, query: "", ...more });

  it("filters by disc type", () => {
    expect(list().types.map((t) => t.name)).toEqual(["CD", "DVD", "Blu-ray"]);
    expect(list().products).toHaveLength(discLibrary.length);
    const parts = list().types.map((t) => list({ type: t.format }).products);
    for (const part of parts) expect(new Set(part.map((p) => p.format)).size).toBe(1);
    expect(parts.flat()).toHaveLength(discLibrary.length);
    expect(list({ type: "dvdr", query: "verbatim" }).products.every((p) => p.format === "dvdr")).toBe(true);
  });

  it("lets the disc in the drive decide", () => {
    const dvd = list({ kind: "DVD-R", format: "dvdr", type: "bdr" });
    expect(dvd.types).toEqual([]);
    expect(new Set(dvd.products.map((p) => p.kind))).toEqual(new Set(["DVD-R"]));
  });
});

describe("saved disc profiles", () => {
  it("keeps good records when one is damaged", () => {
    const good = product("tyg03");
    const store = parseStore(JSON.stringify({ profiles: [good, { ...good, id: "bad", innerMm: "x" }, null], chosen: { dvdr: "bad", cdr700: null } }));
    expect(store.profiles.map((p) => p.id)).toEqual(["tyg03"]);
    expect(store.chosen).toEqual({ cdr700: null });
    expect(parseStore("{")).toEqual({ profiles: [], chosen: {} });
  });

  it("uses the last profile only for a disc it can match", () => {
    const cd = saveDiscProfile(product("maxell-cd-r-700"));
    const dvd = saveDiscProfile(product("tyg03"));
    expect(activeProfile(readStore(), "cdr700", null)?.id).toBe(cd.id);
    expect(activeProfile(readStore(), "dvdr", { profile: 0x11, mediaId: "TYG03" })?.id).toBe(dvd.id);
    expect(activeProfile(readStore(), "dvdr", { profile: 0x11, mediaId: "MCC 03RG20" })).toBeUndefined();
    expect(activeProfile(readStore(), "bdr", null)).toBeUndefined();
    chooseDiscProfile("dvdr", null);
    expect(activeProfile(readStore(), "dvdr", null)).toBeUndefined();
    deleteDiscProfile(cd.id);
    expect(readStore()).toEqual({ profiles: [dvd], chosen: { dvdr: null } });
  });

  it("changes in place", () => {
    const cd = saveDiscProfile(product("maxell-cd-r-700"));
    saveDiscProfile({ ...cd, name: "Blue box", twistDeg: 3 });
    expect(readStore().profiles).toHaveLength(1);
    expect(readStore().profiles[0]).toMatchObject({ name: "Blue box", twistDeg: 3 });
    expect(() => saveDiscProfile({ ...cd, twistDeg: Number.NaN })).toThrow();
  });
});
