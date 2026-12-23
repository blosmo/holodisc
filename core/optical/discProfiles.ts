import { fittedSpiral, lookupStock, mediaStocks, type SpiralFit } from "./mediaStock";
import type { TimingResult } from "./discTiming";

// One saved record per pack of discs. The same JSON works on macOS, Windows and
// Linux. A media code names a dye or a stamper family, not a pack: 97:26.66 covers
// three products whose tracks differ by many turns. So a code only suggests a
// profile. The person confirms which discs are in the drive.

/** Turn on after one real DVD confirms the drive timing. */
export const dvdTimingReady: boolean = false;

export type ProfileFormat = "cdr700" | "dvdr";

export interface DiscProfile {
  version: 1;
  id: string;
  /** What the person calls the pack. */
  name: string;
  format: ProfileFormat;
  /** CD-R, CD-RW, DVD-R or DVD+R. */
  kind: string;
  /** ATIP or DVD manufacturer code, when the drive reports one. */
  mediaId: string;
  source: "measured" | "library";
  sectors: number;
  innerMm: number;
  outerMm: number;
  pitch: [number, number, number];
  /** Fine adjustment: extra rotation at the outer edge compared with the inner edge. */
  twistDeg: number;
  /** Keeps a thin band of plain data where some CD drives lose their USB connection. */
  plainRing: boolean;
  /** Set only after the person saw the test rings. */
  ringsSeen: boolean;
  drive?: string;
  measuredAt?: string;
  rmsDeg?: number;
}

const KINDS: Record<ProfileFormat, readonly string[]> = {
  cdr700: ["CD-R", "CD-RW"],
  dvdr: ["DVD-R", "DVD+R", "DVD-RW", "DVD+RW"],
};
const NAMES: Record<string, string> = {
  "maxell-cd-r-700": "Maxell CD-R 700 MB",
  tyg03: "Maxell DVD-R 16× (TYG03)",
  cmc1579: "CMC CD-R (CWLHT-1579)",
  cmc1744: "CMC CD-R (CWLHT-1744)",
};
const words: Record<string, string> = { cd: "CD", dvd: "DVD", rw: "RW", r: "R", azo: "AZO", hp: "HP", mrd: "MRD", vpl: "VPL", mcc: "MCC", cmcmag: "CMC MAG" };
const libraryName = (slug: string) => NAMES[slug] ?? slug.split("-")
  .map((word) => words[word] ?? word[0].toUpperCase() + word.slice(1)).join(" ")
  .replace(/\b(CD|DVD) Plus (RW|R)\b/, "$1+$2").replace(/\b(CD|DVD) (RW|R)\b/, "$1-$2");

/** Published and measured products a person can pick instead of burning a test disc. */
export const discLibrary: readonly (DiscProfile & { hub: string })[] = Object.entries(mediaStocks)
  .filter(([, fit]) => fit.format !== "bdr")
  .map(([slug, fit]) => ({
    version: 1 as const, id: `library:${slug}`, name: libraryName(slug), format: fit.format as ProfileFormat,
    kind: fit.kind, mediaId: fit.mediaId, hub: fit.hub, source: "library" as const, sectors: fit.sectors,
    innerMm: fit.inner, outerMm: fit.outer, pitch: [...fit.pitch] as [number, number, number],
    twistDeg: 0, plainRing: false, ringsSeen: false,
  }))
  .sort((a, b) => a.name.localeCompare(b.name));

/** Seen on this drive: burns lose the USB link near LBA 117888 while the pattern is written. */
export const needsPlainRing = (format: ProfileFormat, drive = "") => format === "cdr700" && /BP71N/i.test(drive);

const SECTOR_MM: Record<ProfileFormat, number> = { cdr700: 16, dvdr: 38688 * 0.0001333 };

/** The geometry every encoder reads. */
export function profileStock(profile: DiscProfile): SpiralFit {
  return {
    format: profile.format, kind: profile.kind, mediaId: profile.mediaId, hub: "",
    sectors: profile.sectors, sectorLengthMm: SECTOR_MM[profile.format],
    inner: profile.innerMm, outer: profile.outerMm, pitch: profile.pitch,
    correctionDegPerMm: profile.twistDeg / (profile.outerMm - profile.innerMm),
  };
}

/** Image options for a burn that uses this profile. */
export function profileImageOptions(profile: DiscProfile) {
  const stock = profileStock(profile);
  return profile.format === "cdr700"
    ? { cdCalibration: { stock, encoding: "balanced-v1" as const, ...(profile.plainRing ? { plainRing: true } : {}) } }
    : { dvdStock: stock, dvdEncoding: "balanced-v1" as const };
}

/** Rejects anything an encoder could not use. Imported files pass through here too. */
export function checkProfile(value: unknown): DiscProfile {
  const p = value as DiscProfile;
  const fail = (reason: string): never => { throw new Error(reason); };
  if (!p || typeof p !== "object" || p.version !== 1) fail("This is not a HoloDisc disc pack.");
  const text = (s: unknown, max: number) => typeof s === "string" && s.length <= max;
  if (!text(p.id, 100) || !p.id || !text(p.name, 80) || !p.name.trim()) fail("Give the pack a name.");
  if (!(p.format in KINDS) || !KINDS[p.format].includes(p.kind) || !text(p.mediaId, 40)) fail("This pack is for an unsupported disc type.");
  if (p.source !== "measured" && p.source !== "library") fail("This is not a HoloDisc disc pack.");
  const inRange = (v: unknown, lo: number, hi: number) => typeof v === "number" && v >= lo && v <= hi;
  if (!inRange(p.innerMm, 22, 27)) fail("The inner edge must be between 22 and 27 mm.");
  if (!inRange(p.outerMm, 55, 60)) fail("The outer edge must be between 55 and 60 mm.");
  if (!inRange(p.twistDeg, -45, 45)) fail("Twist must be between −45° and 45°.");
  const [low, high] = p.format === "cdr700" ? [250000, 420000] : [2200000, 2400000];
  if (!Number.isInteger(p.sectors) || !inRange(p.sectors, low, high)) fail("The disc length is out of range.");
  if (!Array.isArray(p.pitch) || p.pitch.length !== 3 || !p.pitch.every((v) => inRange(v, -0.05, 0.05))) fail("The track spacing is out of range.");
  if (typeof p.plainRing !== "boolean" || typeof p.ringsSeen !== "boolean") fail("This is not a HoloDisc disc pack.");
  const clean: DiscProfile = {
    version: 1, id: p.id, name: p.name.trim(), format: p.format, kind: p.kind, mediaId: p.mediaId, source: p.source,
    sectors: p.sectors, innerMm: p.innerMm, outerMm: p.outerMm, pitch: [...p.pitch],
    twistDeg: p.twistDeg, plainRing: p.plainRing, ringsSeen: p.ringsSeen,
    ...(text(p.drive, 80) && p.drive ? { drive: p.drive } : {}),
    ...(text(p.measuredAt, 40) && p.measuredAt ? { measuredAt: p.measuredAt } : {}),
    ...(inRange(p.rmsDeg, 0, 10) ? { rmsDeg: p.rmsDeg } : {}),
  };
  fittedSpiral(profileStock(clean), 64);
  return clean;
}

export function measuredProfile(input: {
  id: string; name: string; format: ProfileFormat; kind: string; mediaId?: string | null;
  drive?: string; measuredAt: string; result: TimingResult;
}): DiscProfile {
  const { fit, rmsDeg } = input.result;
  return checkProfile({
    version: 1, id: input.id, name: input.name, format: input.format, kind: input.kind,
    mediaId: input.mediaId ?? "", source: "measured", sectors: fit.sectors, innerMm: fit.inner, outerMm: fit.outer,
    pitch: fit.pitch, twistDeg: 0, plainRing: needsPlainRing(input.format, input.drive), ringsSeen: false,
    drive: input.drive, measuredAt: input.measuredAt, rmsDeg,
  });
}

const sameCode = (a: DiscProfile, kind: string, mediaId: string) => {
  if (!a.mediaId || !mediaId) return false;
  const digits = (s: string) => s.toUpperCase().replace(/[^A-Z0-9]/g, "");
  return a.kind === kind && digits(a.mediaId) === digits(mediaId);
};

/**
 * The person's own profiles for the inserted disc, most recent first. Another type of disc
 * (DVD+R for a DVD-R) or another code is never offered.
 */
export function profilesFor(profiles: readonly DiscProfile[], format: ProfileFormat, kind?: string | null, mediaId?: string | null) {
  return profiles.filter((p) => p.format === format && (!kind || p.kind === kind)
    && (!mediaId || !p.mediaId || !kind || sameCode(p, kind, mediaId)))
    .sort((a, b) => (b.measuredAt ?? "").localeCompare(a.measuredAt ?? ""));
}

/** Library products that share the inserted disc's code. More than one is normal. */
export const libraryFor = (kind: string, mediaId: string) =>
  lookupStock(kind, mediaId).map(({ name }) => discLibrary.find((p) => p.id === `library:${name}`)!);

/** Rings alone. They look the same with any track geometry, so they test contrast only. */
export const setupRings = [[28, 31], [36, 39], [44, 47], [52, 55]] as const;
export function setupRingField(format: ProfileFormat) {
  const rMinMm = format === "cdr700" ? 25 : 24, rMaxMm = 58, radialBins = (rMaxMm - rMinMm) * 10;
  const field = Float32Array.from({ length: radialBins }, (_, i) => {
    const r = rMinMm + (i + 0.5) / 10;
    return setupRings.some(([a, b]) => r >= a && r < b) ? 1 : 0;
  });
  return { field, radialBins, angularBins: 1, rMinMm, rMaxMm };
}
