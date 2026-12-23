import { execFileSync } from "node:child_process";
import { mkdirSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { str, type Flags } from "./args";

// Optional installed measurement backend. No installation, random ISO,
// recording, interactive menus, preset installation or "latest" result reuse.
export function measurementPlan(flags: Flags, platform = process.platform) {
  const drive = str(flags, "drive", "");
  // The encode command accepts repeated media files. A measurement has one format.
  const media = Array.isArray(flags.media) && flags.media.length === 1
    ? flags.media[0]
    : str(flags, "media", "");
  const sectors = Number(flags.blocks);
  const supported =
    platform === "win32"
      ? /^[A-Za-z]:$/.test(drive)
      : platform === "darwin"
        ? media === "cd" && /^disk[0-9]+$/.test(drive)
        : platform === "linux" && /^\/dev\/sr\d+$/.test(drive);
  if (
    !supported ||
    flags["recorded-data"] !== true ||
    !Number.isInteger(sectors) ||
    !(media === "bd"
      ? sectors === 12219392
      : media === "dvd"
        ? sectors >= 2295104 && sectors <= 2298496
        : media === "cd" && sectors >= 359842 && sectors <= 359850) ||
    !str(flags, "out", "") ||
    Object.keys(flags).some(
      (k) => !["media", "blocks", "out", "drive", "recorded-data"].includes(k),
    )
  )
    throw Error(
      "Use measure --recorded-data --drive /dev/sr0 or D: --media cd|dvd|bd --blocks N --out NEW_DIRECTORY on Linux or Windows, or --drive diskN --media cd on macOS",
    );
  const out = resolve(str(flags, "out", ""));
  return {
    out,
    geo: platform === "darwin"
      ? [fileURLToPath(new URL("../../scripts/measure-cd-macos.py", import.meta.url)),
         "--recorded-data", "--drive", drive, "--out", out]
      : ["-m", "discprobe", "geo", "--drive", drive, "--media", media, "--out", out],
    exportArgs: [
      "disexport",
      "--media",
      media,
      "--sectors",
      String(sectors),
      "--output",
      join(out, "timing.json"),
    ],
  };
}

export function measureStock(flags: Flags) {
  const plan = measurementPlan(flags);
  mkdirSync(plan.out, { mode: 0o700 });
  const run = (args: string[]) =>
    execFileSync(
      process.platform === "win32" ? "python" : "python3",
      ["-I", ...args],
      {
        cwd: plan.out,
        stdio: ["ignore", "inherit", "inherit"],
        timeout: 1800000,
      },
    );
  run(plan.geo);
  const folders = readdirSync(plan.out, { withFileTypes: true }).filter(
    (d) => d.isDirectory() && d.name.startsWith("geo-"),
  );
  if (folders.length !== 1)
    throw Error("Expected one fresh geometry measurement");
  run([
    "-m", "discprobe", ...plan.exportArgs,
    "--geo",
    join(plan.out, folders[0].name, "summary.json"),
  ]);
}
