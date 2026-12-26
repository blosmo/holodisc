import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { discLibrary, withReadAhead } from "@holodisc/optical/discProfiles";
import type { PrintCheck } from "@holodisc/optical/printCheck";
import { saveHistory } from "./burnHistory";
import { fixedPack, keepPrint, readAnswer, readPrint } from "./printCheck";

const pack = { ...discLibrary.find((p) => p.kind === "DVD-R")!, id: "mine", name: "My DVDs" };
const field = { field: new Float32Array(240 * 960).fill(0.5), radialBins: 240, angularBins: 960, rMinMm: 24, rMaxMm: 58 };
const image = (discProfile?: typeof pack) => ({ doc: { format: "dvdr", discProfile }, field }) as unknown as Parameters<typeof keepPrint>[1];
const receipt = (id: string) => ({ id, when: 1, format: "dvdr" as const, completed: true, report: "" });
let store: Map<string, string>;
beforeEach(() => {
  store = new Map();
  vi.stubGlobal("localStorage", { getItem: (k: string) => store.get(k) ?? null, setItem: (k: string, v: string) => store.set(k, v), removeItem: (k: string) => store.delete(k) });
  vi.stubGlobal("window", new EventTarget());
});
afterEach(() => vi.unstubAllGlobals());

test("a burn keeps its picture and pack until it leaves the history", () => {
  keepPrint("none", image());
  expect(readPrint("none")).toBeNull();
  for (let n = 0; n < 12; n++) keepPrint(`b${n}`, image(pack));
  expect(readPrint("b11")).toMatchObject({ pack: { name: "My DVDs" } });
  expect(readPrint("b11")!.reference[500]).toBe(128);
  expect(readPrint("b1")).toBeNull();
  saveHistory([receipt("b11")]);
  expect(readPrint("b11")).not.toBeNull();
  expect(readPrint("b10")).toBeNull();
  saveHistory([]);
  expect(store.size).toBe(0);
});

test("a DVD copy from before 2.3.5 is turned around, because that disc printed mirrored", () => {
  const half = { ...field, field: Float32Array.from(field.field, (_, i) => i % 960 < 240 ? 1 : 0) };
  keepPrint("new", { ...image(pack), field: half } as Parameters<typeof keepPrint>[1]);
  const [saved] = JSON.parse(store.get("holodisc.prints.v1")!);
  delete saved.clockwise;
  store.set("holodisc.prints.v1", JSON.stringify([...JSON.parse(store.get("holodisc.prints.v1")!), { ...saved, id: "old" }]));
  const row = (id: string) => Array.from(readPrint(id)!.reference.subarray(360 * 50, 360 * 51));
  expect([row("new")[10], row("new")[350]]).toEqual([255, 0]);
  expect(row("old")).toEqual(row("new").toReversed());
});

test("full storage never disturbs a finished burn", () => {
  vi.stubGlobal("localStorage", { getItem: () => null, setItem: () => { throw new Error("QuotaExceededError"); } });
  expect(() => keepPrint("a", image(pack))).not.toThrow();
});

test("a fix replaces the burned pack, but never a pack the person changed since", () => {
  const print = { id: "b", pack, reference: new Uint8Array(36000) }, profile = withReadAhead(pack, 1);
  const check = (finding: object) => ({ cause: { finding, profile } }) as unknown as PrintCheck, late = check({ kind: "delay", readAhead: 1 });
  expect(fixedPack(print, late, { ...pack, name: "Renamed" }, () => "new")).toMatchObject({ isNew: false, pack: { id: "mine", name: "Renamed", readAhead: 1 } });
  expect(fixedPack(print, late, { ...pack, twistDeg: 4 }, () => "new")).toMatchObject({ isNew: true, pack: { id: "new", name: "My DVDs (fixed)" } });
  expect(fixedPack(print, late, undefined, () => "new")).toMatchObject({ isNew: true });
  expect(fixedPack(print, check({ kind: "straight" }), pack, () => "new")).toBeNull();
  expect(fixedPack(print, { cause: null } as PrintCheck, pack, () => "new")).toBeNull();
});

test("an agent's answer is only a position and a short list of words", () => {
  expect(readAnswer('```json\n{"seen":"picture","x":400,"y":300,"radius":290}\n```', 800, 600)).toEqual({ outline: { x: 400, y: 300, radius: 290 }, advice: null });
  expect(readAnswer('{"seen":"rings","x":400,"y":300,"radius":290}', 800, 600).advice).toContain("only rings");
  expect(readAnswer('{"seen":"picture","x":9000,"y":300,"radius":290}', 800, 600).outline).toBeNull();
  for (const bad of ["Sorry", '{"seen":"burn another disc"}', '{"seen":"constructor"}']) expect(() => readAnswer(bad, 800, 600)).toThrow("Fit the circles yourself");
});
