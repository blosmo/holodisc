import { createHash, randomUUID } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import {
  fittedSpiral,
  lookupStock,
  mediaStocks,
  stockFit,
  type SpiralFit,
} from "../core/optical/mediaStock";
import { inspectCdProbe } from "../core/optical/cdPhoto";
import { SECTOR_TRACK_LENGTH_MM } from "../core/optical/params";
import { str, type Flags } from "./args";
import { detect } from "./stockLookup";
import { auditCd } from "./cdAudit";
import { squarePhoto } from "./readDrivePhoto";

const formats = new Map<string, SpiralFit["format"]>([
  ["CD-R", "cdr700"],
  ["CD-RW", "cdr700"],
  ["DVD-R", "dvdr"],
  ["DVD+R", "dvdr"],
  ["BD-R", "bdr"],
]);
const clean = (s: string) => s.trim().replace(/\s+/g, " ").toUpperCase();

export function identity(flags: Flags) {
  if (
    flags.detect &&
    ["kind", "media-id", "blocks", "model-id", "firmware"].some(
      (k) => k in flags,
    )
  )
    throw Error("Do not override detected media");
  const raw = flags.detect
    ? detect()
    : {
        kind: str(flags, "kind", ""),
        id: str(flags, "media-id", ""),
        blocks: Number(flags.blocks),
        model: str(flags, "model-id", ""),
        firmware: str(flags, "firmware", ""),
      };
  const kind = clean(raw.kind),
    format = formats.get(kind);
  const blocks = raw.blocks,
    speed = Number(str(flags, "speed", ""));
  const writer = flags.writer;
  if (
    writer !== undefined &&
    (kind !== "CD-R" ||
      (writer !== "mac-iokit-tao" && writer !== "windows-imapi2"))
  )
    throw Error("Use mac-iokit-tao or windows-imapi2 with CD-R");
  const recording =
    writer === undefined
      ? undefined
      : {
          writer,
          speed,
          encoding: "balanced-v1" as const,
          mode: "mode1" as const,
          verification: "full" as const,
        };
  const key = {
    ...(recording ? { recording } : {}),
    kind,
    id: clean(raw.id),
    hub: clean(str(flags, "hub", "")),
    model: clean(raw.model ?? ""),
    firmware: clean(raw.firmware ?? ""),
    blocks,
    speed,
  };
  if (
    !format ||
    !blocks ||
    !Number.isSafeInteger(blocks) ||
    !Number.isFinite(speed) ||
    speed <= 0 ||
    ![key.id, key.hub, key.model, key.firmware].every(
      (v) => v.length > 0 && v.length <= 120,
    ) ||
    !(format === "cdr700"
      ? blocks >= 359842 && blocks <= 359850
      : format === "dvdr"
        ? blocks >= 2295104 && blocks <= 2298496
        : blocks === 12219392)
  )
    throw Error(
      "Need supported blank capacity, disc type, ID, hub or batch, drive model, firmware and speed",
    );
  return { ...key, blocks, format };
}

type Key = ReturnType<typeof identity>;
function readJson(file: string) {
  const stat = statSync(file);
  if (!stat.isFile() || stat.size > 1048576)
    throw Error("Expected a small profile file");
  return JSON.parse(readFileSync(file, "utf8"));
}

function validate(key: Key, fit: SpiralFit) {
  if (
    fit.kind !== key.kind ||
    fit.format !== key.format ||
    clean(fit.mediaId) !== key.id ||
    clean(fit.hub) !== key.hub ||
    (key.format === "dvdr"
      ? ![2295104, 2297888, 2298496].includes(fit.sectors)
      : fit.sectors !== key.blocks) ||
    !(
      fit.inner >= 23 &&
      fit.inner <= 26 &&
      fit.outer >= 56 &&
      fit.outer <= 59
    ) ||
    !Array.isArray(fit.pitch) ||
    fit.pitch.length !== 3 ||
    fit.pitch.some((v) => Math.abs(v) > 0.05) ||
    !(key.format === "cdr700"
      ? fit.sectorLengthMm === 16
      : key.format === "dvdr"
        ? fit.sectorLengthMm >= 5.1 && fit.sectorLengthMm <= 5.2
        : fit.sectorLengthMm === SECTOR_TRACK_LENGTH_MM)
  )
    throw Error("Profile does not match this disc");
  fittedSpiral(fit);
  return fit;
}

export function timingFit(key: Key, file: string): SpiralFit {
  const { preset: p, fit, derived } = readJson(file);
  if (key.format === "bdr") {
    if (
      !p ||
      p.invertMapping ||
      fit?.model !== "clv" ||
      !(fit.r2 >= 0.999 && fit.r2 <= 1) ||
      !Number.isFinite(derived?.sector_mm) ||
      Math.abs(derived.sector_mm - SECTOR_TRACK_LENGTH_MM) > 1e-8 ||
      derived.pullback_sectors !== 0 ||
      p.usableSectors < key.blocks
    )
      throw Error("Expected a complete single-layer constant-speed BD fit");
    return validate(key, {
      format: key.format,
      kind: key.kind,
      mediaId: key.id,
      hub: key.hub,
      sectors: p.totalSectors,
      sectorLengthMm: SECTOR_TRACK_LENGTH_MM,
      inner: p.innerRadiusMm,
      outer: p.outerRadiusMm,
      pitch: [p.pitchLinear ?? 0, p.pitchQuadratic ?? 0, p.pitchCubic ?? 0],
    });
  }
  if (
    !p ||
    !Number.isFinite(fit?.max_angle_diff_deg) ||
    fit.max_angle_diff_deg < 0 ||
    fit.max_angle_diff_deg > 2 ||
    p.invertMapping ||
    (key.format === "cdr700"
      ? p.linearVelocityMmPerSecond !== 1200
      : key.format === "dvdr"
        ? !Number.isFinite(p.channelBitLengthNm)
        : true)
  )
    throw Error(
      "Expected a compatible disc-probe export within 2 degrees of its measured map",
    );
  return validate(key, {
    format: key.format,
    kind: key.kind,
    mediaId: key.id,
    hub: key.hub,
    sectors: key.format === "cdr700" ? p.sectors : p.totalSectors,
    sectorLengthMm:
      key.format === "cdr700"
        ? 16
        : key.format === "dvdr"
          ? (p.channelBitLengthNm * 38688) / 1e6
          : SECTOR_TRACK_LENGTH_MM,
    inner: p.innerRadiusMm,
    outer: p.outerRadiusMm,
    pitch: [p.pitchLinear, p.pitchQuadratic, p.pitchCubic],
  });
}

// A traced radial line in a square, rim-cropped data-side photo.
// θ_actual - θ_programmed is the observed line angle plus camera rotation.
// Fit the slope only. Constant image rotation does not affect sharpness.
export function traceCorrection(points: unknown) {
  if (
    !Array.isArray(points) ||
    points.length < 8 ||
    points.length > 200 ||
    !points.every(
      (p) =>
        Array.isArray(p) &&
        p.length === 2 &&
        p.every(Number.isFinite) &&
        p[0] >= 24 &&
        p[0] <= 59 &&
        Math.abs(p[1]) <= 360,
    )
  )
    throw Error("Invalid photo trace");
  let previous = points[0][1];
  const trace = points.map(([r, a], i) => {
    const gap = i ? r - points[i - 1][0] : 0;
    const change = a - previous - 360 * Math.round((a - previous) / 360);
    if ((i && gap <= 0) || gap > 4 || Math.abs(change) > 40)
      throw Error("Trace has gaps or jumps");
    previous += change;
    return { r, angle: previous };
  });
  const mean = (f: (p: (typeof trace)[number]) => number) =>
    trace.reduce((s, p) => s + f(p), 0) / trace.length;
  const r0 = mean((p) => p.r),
    offset = mean((p) => p.angle);
  const slope =
    mean((p) => (p.r - r0) * (p.angle - offset)) / mean((p) => (p.r - r0) ** 2);
  const rms = Math.sqrt(
    mean((p) => (p.angle - offset - slope * (p.r - r0)) ** 2),
  );
  if (trace.at(-1)!.r - trace[0].r < 16 || Math.abs(slope) > 10 || rms > 1.5)
    throw Error(
      "Insufficient span or nonlinear drift. Retake the photo or measure the stock.",
    );
  return { slope, rms };
}

const directory = join(homedir(), ".holodisc", "profiles");
function profilePath(key: Key, dir: string) {
  return join(
    dir,
    createHash("sha256").update(JSON.stringify(key)).digest("hex") + ".json",
  );
}

export function savedFit(key: Key, dir = directory): SpiralFit | undefined {
  const file = profilePath(key, dir);
  if (!existsSync(file)) return;
  const entry = readJson(file);
  if (
    entry.version !== 1 ||
    entry.visible !== true ||
    (key.recording &&
      (entry.verified !== true || !/^[0-9a-f]{64}$/.test(entry.imageSha256))) ||
    JSON.stringify(entry.key) !== JSON.stringify(key)
  )
    throw Error("Invalid saved calibration");
  return validate(key, entry.fit);
}

export function trialFit(key: Key, file: string) {
  const entry = readJson(file);
  if (entry.version !== 1 || JSON.stringify(entry.key) !== JSON.stringify(key))
    throw Error("Mismatched trial");
  return validate(key, entry.fit);
}

export async function profile(flags: Flags, dir = directory) {
  const inputs = ["detect", "verified", "visible", "save"];
  const values = [
    "kind",
    "media-id",
    "blocks",
    "model-id",
    "firmware",
    "hub",
    "speed",
    "writer",
    "image",
    "timing",
    "photo",
    "stock",
    "export",
    "trace",
    "trial",
    "input",
  ];
  for (const [k, v] of Object.entries(flags)) {
    if (
      inputs.includes(k)
        ? v !== true
        : !values.includes(k) || typeof v !== "string" || !v.trim()
    )
      throw Error("Invalid profile option --" + k);
  }
  const key = identity(flags);
  if (flags.image && (!flags.save || !key.recording))
    throw Error("Use --image only to save a recording strategy");
  const candidates = lookupStock(key.kind, key.id, undefined, key.blocks);
  const exact = candidates.find((p) => clean(p.hub) === key.hub);
  const saved = savedFit(key, dir);
  let fit: SpiralFit | undefined;
  let photo;
  if (
    [flags.timing, flags.photo, flags.stock, flags.input].filter(Boolean)
      .length > 1
  )
    throw Error("Choose one source");
  if (typeof flags.input === "string") fit = trialFit(key, flags.input);
  else if (typeof flags.timing === "string") fit = timingFit(key, flags.timing);
  else if (typeof flags.photo === "string" || typeof flags.stock === "string") {
    let name = str(flags, "stock", "");
    if (typeof flags.photo === "string") {
      if (!candidates.some((p) => p.name === "cmc1579"))
        throw Error("Photo must be CD Probe 1 on matching media");
      const { data, info } = await squarePhoto(flags.photo);
      photo = inspectCdProbe(data, info.width);
      name = photo.candidate ?? "";
    }
    if (name) {
      const match = stockFit(name, key.format);
      if (
        match.kind !== key.kind ||
        (match.mediaId && !candidates.some((p) => p.name === name))
      )
        throw Error("Stock conflicts with detected medium");
      fit = validate(key, { ...match, mediaId: key.id, hub: key.hub });
    }
  } else
    fit =
      saved ??
      (exact &&
        validate(key, {
          ...mediaStocks[exact.name],
          mediaId: key.id,
          hub: key.hub,
        }));
  let correction;
  if (typeof flags.trace === "string") {
    if (!fit || photo) throw Error("Trace a single-stock radial reference");
    correction = traceCorrection(readJson(flags.trace));
    fit = validate(key, {
      ...fit,
      correctionDegPerMm: (fit.correctionDegPerMm ?? 0) + correction.slope,
    });
  }
  if (typeof flags.trial === "string") {
    if (!fit || flags.save) throw Error("A trial needs one unconfirmed fit");
    writeFileSync(
      flags.trial,
      JSON.stringify({ version: 1, key, fit }, null, 2),
      { flag: "wx", mode: 0o600 },
    );
  }
  if (flags.save) {
    if (flags.trace || flags.timing)
      throw Error("Test the trial first and confirm with --input");
    if (!fit || !flags.verified || !flags.visible)
      throw Error(
        "Save requires verified data and visible optical confirmation",
      );
    let imageSha256;
    if (key.recording) {
      if (typeof flags.image !== "string" || !flags.input)
        throw Error(
          "Recording strategy needs the tested --input trial and --image ISO",
        );
      const audit = auditCd(flags.image);
      const receipt = readJson(flags.image + ".trial.json");
      if (
        !audit.passed ||
        audit.control ||
        audit.sha256 !== receipt.sha256 ||
        JSON.stringify(receipt.key) !== JSON.stringify(key) ||
        JSON.stringify(receipt.fit) !== JSON.stringify(fit)
      )
        throw Error("Image does not match the screened trial");
      imageSha256 = audit.sha256;
    }
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const tmp = join(dir, randomUUID() + ".tmp");
    writeFileSync(
      tmp,
      JSON.stringify({
        version: 1,
        key,
        fit,
        visible: true,
        verified: true,
        imageSha256,
      }),
      { mode: 0o600, flag: "wx" },
    );
    renameSync(tmp, profilePath(key, dir));
  }
  if (typeof flags.export === "string") {
    const confirmed = savedFit(key, dir);
    if (!confirmed || JSON.stringify(confirmed) !== JSON.stringify(fit))
      throw Error("Only export saved results");
    writeFileSync(
      flags.export,
      JSON.stringify(
        { version: 1, fit: confirmed, recording: key.recording },
        null,
        2,
      ),
      { flag: "wx", mode: 0o600 },
    );
  }
  return {
    key,
    candidates: candidates.map((p) => ({
      name: p.name,
      hub: mediaStocks[p.name].hub,
    })),
    photo,
    fit,
    correction,
    confirmed:
      !!fit &&
      (flags.save === true || JSON.stringify(fit) === JSON.stringify(saved)),
    next: fit
      ? flags.save || saved === fit
        ? "reuse"
        : "verify-pattern"
      : photo
        ? "retake-photo"
        : candidates.length
          ? "check-hub"
          : "measure-recorded-disc",
  };
}
