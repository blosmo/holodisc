import { fileURLToPath } from "node:url";
import { expect, test } from "vitest";
import { mkdtempSync, rmSync, writeFileSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  identity,
  profile,
  savedFit,
  timingFit,
  traceCorrection,
  trialFit,
} from "./stockProfile";
import { stableDisc } from "./stockLookup";
import { parseArgs, type Flags } from "./args";
import { measurementPlan } from "./measureStock";
import { inspectCdProbe, probeTracks } from "../core/optical/cdPhoto";

const flags = {
  kind: "CD-R",
  "media-id": "97:26.66",
  blocks: "359844",
  hub: "pack-a",
  "model-id": "HL-DT-ST BD-RE BP71N",
  firmware: "1.03",
  speed: "10",
};
const key = identity(flags);
const status = ` Vendor   Product           Rev
 HL-DT-ST BD-RE BP71N       1.03
 Type: CD-R                 Name: /dev/disk4
 Space Free:   79:57:69         blocks:   359844 / 736.96MB
 Space Used:   00:00:00         blocks:        0 / 0.00MB`;
test("Mac mini ATIP settles after transient absence and rejects changed identity", () => {
  const queue = [
    status,
    status,
    "Start of lead-in: 97:26.66",
    "Type: No Media Inserted",
    status,
    status,
  ];
  expect(
    stableDisc(
      () => queue.shift()!,
      () => {},
    ),
  ).toMatchObject({
    model: key.model,
    firmware: "1.03",
    id: key.id,
    blocks: 359844,
  });
  expect(() =>
    stableDisc(
      () => "Type: No Media Inserted",
      () => {},
    ),
  ).toThrow();
  const changes = [status, status.replace("359844", "359842")];
  expect(() =>
    stableDisc(
      () => changes.shift()!,
      () => {},
    ),
  ).toThrow();
});

test("geometry measurement uses a recorded disc and fresh output only", () => {
  const args = {
    media: "cd",
    drive: "/dev/sr0",
    blocks: "359844",
    out: "test",
  };
  expect(() => measurementPlan(args, "linux")).toThrow();
  const plan = measurementPlan({ ...args, "recorded-data": true }, "linux");
  expect(plan.geo.slice(0, 3)).toEqual(["-m", "discprobe", "geo"]);
  expect(plan.exportArgs[0]).toBe("disexport");
  expect(() =>
    measurementPlan(
      { ...args, "recorded-data": true, drive: "/dev/sda" },
      "linux",
    ),
  ).toThrow();
});

test("optical correction rejects underconstrained traces and ignores camera rotation", () => {
  const points = Array.from({ length: 10 }, (_, i) => [
    28 + 3 * i,
    (355 + 6 * i) % 360,
  ]);
  expect(traceCorrection(points).slope).toBeCloseTo(2);
  expect(() => traceCorrection(points.slice(0, 5))).toThrow();
  points[4][1] += 20;
  expect(() => traceCorrection(points)).toThrow();
});

test("timing, trial, visual confirmation, exact reuse and private export", async () => {
  const dir = mkdtempSync(join(tmpdir(), "stock-"));
  try {
    const timing = join(dir, "export.json"),
      trial = join(dir, "trial.json"),
      out = join(dir, "share.json");
    const preset = {
      innerRadiusMm: 25.28,
      outerRadiusMm: 58.28,
      sectors: 359844,
      linearVelocityMmPerSecond: 1200,
      pitchLinear: 0,
      pitchQuadratic: 0,
      pitchCubic: 0,
    };
    writeFileSync(
      timing,
      JSON.stringify({ preset, fit: { max_angle_diff_deg: 5 } }),
    );
    expect(() => timingFit(key, timing)).toThrow();
    writeFileSync(
      timing,
      JSON.stringify({ preset, fit: { max_angle_diff_deg: 0.1 } }),
    );
    await profile({ ...flags, timing, trial }, dir);
    expect(savedFit(key, dir)).toBeUndefined();
    expect(trialFit(key, trial).inner).toBe(25.28);
    expect(() => trialFit({ ...key, speed: 16 }, trial)).toThrow();
    await expect(
      profile({ ...flags, input: trial, save: true, verified: true }, dir),
    ).rejects.toThrow();
    await profile(
      {
        ...flags,
        input: trial,
        save: true,
        verified: true,
        visible: true,
        export: out,
      },
      dir,
    );
    expect(readFileSync(out, "utf8")).not.toContain("BP71N");
    expect(savedFit(key, dir)?.inner).toBe(25.28);
    for (const delta of [
      { speed: 16 },
      { hub: "B" },
      { firmware: "1.05" },
      { model: "other" },
      { blocks: 359849 },
    ])
      expect(savedFit({ ...key, ...delta }, dir)).toBeUndefined();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("CD Probe 1 needs evidence across all four bands, in either orientation", () => {
  const size = 800,
    center = (size - 1) / 2;
  for (const name of ["cmc1579", "cmc1744"] as const) {
    const pixels = new Uint8Array(size * size).fill(100);
    expect(inspectCdProbe(pixels, size).candidate).toBeNull();
    for (const band of probeTracks())
      for (const row of band)
        for (let q = 0; q < 4; q++) {
          const angle =
            0.4 + (q * Math.PI) / 2 + (name === "cmc1579" ? 1 : -1) * row[name];
          for (let offset = -4; offset <= 4; offset++) {
            const a = angle + offset * 0.003,
              r = (row.radius * size) / 120;
            pixels[
              Math.round(center + Math.sin(a) * r) * size +
                Math.round(center + Math.cos(a) * r)
            ] = 150;
          }
        }
    expect(inspectCdProbe(pixels, size).candidate).toBe(name);
  }
});

test("do not use a conflicting batch or silently save a trial", async () => {
  await expect(
    profile({ ...flags, stock: "verbatim-azo-43438" }),
  ).rejects.toThrow();
  const exact = await profile({ ...flags, hub: "CD-R 80 CWLHT-1579 A034" });
  expect(exact.confirmed).toBe(false);
  expect(exact.fit?.inner).toBeCloseTo(25.2766953);
  const queue = [
    status,
    status,
    "Start of lead-in: 97:26.66\nLast possible lead-out: 79:59.74",
    status,
    status,
  ];
  expect(() =>
    stableDisc(
      () => queue.shift()!,
      () => {},
    ),
  ).toThrow(/capacity/);
});

test("Mac CD timing accepts parsed CLI flags and never selects a writer", () => {
  const { flags } = parseArgs([
    "measure",
    "--recorded-data",
    "--drive",
    "disk4",
    "--media",
    "cd",
    "--blocks",
    "359844",
    "--out",
    "test",
  ]);
  const plan = measurementPlan(flags, "darwin");
  expect(plan.geo[0]).toMatch(/measure-cd-macos\.py$/);
  expect(plan.geo.slice(1)).toEqual([
    "--recorded-data",
    "--drive",
    "disk4",
    "--out",
    plan.out,
  ]);
  expect(plan.exportArgs.slice(0, 5)).toEqual([
    "disexport",
    "--media",
    "cd",
    "--sectors",
    "359844",
  ]);
  const cases: Flags[] = [
    { drive: "disk4s1" },
    { media: ["cd", "cd"] },
    { "recorded-data": false },
    { media: ["dvd"], blocks: "2298496" },
    { burn: true },
  ];
  for (const invalid of cases) {
    expect(() => measurementPlan({ ...flags, ...invalid }, "darwin")).toThrow();
  }
});

test("CD recording strategies stay separate from legacy and other writers", async () => {
  const dir = mkdtempSync(join(tmpdir(), "cd-strategy-"));
  const native = { ...flags, speed: "16", writer: "mac-iokit-tao" };
  const trial = join(dir, "trial.json");
  try {
    expect(() => identity({ ...native, writer: "random" })).toThrow();
    expect(() =>
      identity({ ...native, kind: "DVD-R", blocks: "2298496" }),
    ).toThrow();
    const result = await profile({ ...native, stock: "cmc1579", trial }, dir);
    expect(result.key.recording?.encoding).toBe("balanced-v1");
    expect(() =>
      trialFit(identity({ ...native, writer: "windows-imapi2" }), trial),
    ).toThrow();
    await expect(
      profile(
        { ...native, input: trial, visible: true, verified: true, save: true },
        dir,
      ),
    ).rejects.toThrow(/image/);
    expect(savedFit(identity(native), dir)).toBeUndefined();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("screened CD trial binds the saved strategy to its ISO, writer and optical confirmation", async () => {
  const dir = mkdtempSync(join(tmpdir(), "cd-confirm-"));
  try {
    const args = { ...flags, speed: "16", writer: "mac-iokit-tao" };
    const trial = join(dir, "trial.json"),
      image = join(dir, "candidate.iso");
    await profile({ ...args, stock: "cmc1579", trial }, dir);
    const { execFileSync } = await import("node:child_process");
    const argv = Object.entries(args).flatMap(([k, v]) => ["--" + k, v]);
    execFileSync(process.execPath, [
      "--import",
      "tsx",
      fileURLToPath(new URL("./holodisc.ts", import.meta.url)),
      "calibrate",
      ...argv,
      "--format",
      "cdr700",
      "--trial",
      trial,
      "--clusters",
      "8",
      "--out",
      image,
    ]);
    const confirm = {
      ...args,
      input: trial,
      image,
      verified: true,
      visible: true,
      save: true,
    };
    await expect(
      profile(
        { ...args, input: trial, image, verified: true, save: true },
        dir,
      ),
    ).rejects.toThrow(/visible/);
    const data = readFileSync(image);
    data[65536] ^= 1;
    writeFileSync(image, data);
    await expect(profile(confirm, dir)).rejects.toThrow(/screened trial/);
    data[65536] ^= 1;
    writeFileSync(image, data);
    await profile(confirm, dir);
    expect(savedFit(identity(args), dir)).toEqual(
      trialFit(identity(args), trial),
    );
    expect(
      savedFit(identity({ ...args, writer: "windows-imapi2" }), dir),
    ).toBeUndefined();
    expect(savedFit(identity({ ...flags, speed: "16" }), dir)).toBeUndefined();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
