import { fittedSpiral, lookupStock, mediaStocks, type SpiralFit } from "./mediaStock";
import { READ_BLOCK, type TimingResult } from "./discTiming";
import { SECTOR_TRACK_LENGTH_MM } from "./params";

// One saved record per pack of discs. The same JSON works on macOS, Windows and
// Linux. A media code names a dye or a stamper family, not a pack: 97:26.66 covers
// three products whose tracks differ by many turns. So a code only suggests a
// profile. The person confirms which discs are in the drive.

/** Turn a disc type on after one real disc confirms its read delay. See docs/DISC_SETUP.md. */
export const measurementReady: Record<ProfileFormat, boolean> = { cdr700: true, dvdr: true, bdr: true };

export type ProfileFormat = SpiralFit["format"];

export interface DiscProfile {
  version: 1;
  id: string;
  /** What the person calls the pack. */
  name: string;
  format: ProfileFormat;
  /** CD-R, CD-RW, DVD-R, DVD+R or BD-R. */
  kind: string;
  /** ATIP, DVD or Blu-ray manufacturer code, when the drive reports one. */
  mediaId: string;
  source: "measured" | "library";
  sectors: number;
  innerMm: number;
  outerMm: number;
  pitch: [number, number, number];
  /** Fine adjustment: extra rotation at the outer edge compared with the inner edge. */
  twistDeg: number;
  /** Data blocks the drive reads past the one it is asked for. Already part of the edges. */
  readAhead?: number;
  /** Keeps a thin band of plain data where some CD drives lose their USB connection. */
  plainRing: boolean;
  /** Set only after the person saw the test rings. */
  ringsSeen: boolean;
  drive?: string;
  measuredAt?: string;
  rmsDeg?: number;
}

export const MAX_READ_AHEAD = 3;

const KINDS: Record<ProfileFormat, readonly string[]> = {
  cdr700: ["CD-R", "CD-RW"],
  dvdr: ["DVD-R", "DVD+R", "DVD-RW", "DVD+RW"],
  bdr: ["BD-R"],
};
const NAMES: Record<string, string> = {
  "maxell-cd-r-700": "Maxell CD-R 700 MB",
  tyg03: "Maxell DVD-R 16× (TYG03)",
  cmc1579: "CMC CD-R (CWLHT-1579)",
  cmc1744: "CMC CD-R (CWLHT-1744)",
  "ime-bx6a031": "Verbatim BD-R (MK-BX6A031)",
};
const words: Record<string, string> = { cd: "CD", dvd: "DVD", bd: "BD", mkm: "MKM", ime: "IMe", br3: "BR3", rw: "RW", r: "R", azo: "AZO", hp: "HP", mrd: "MRD", vpl: "VPL", mcc: "MCC", cmcmag: "CMC MAG" };
const libraryName = (slug: string) => NAMES[slug] ?? slug.split("-")
  .map((word) => words[word] ?? word[0].toUpperCase() + word.slice(1)).join(" ")
  .replace(/\b(CD|DVD) Plus (RW|R)\b/, "$1+$2").replace(/\b(CD|DVD|BD) (RW|R)\b/, "$1-$2");

/** Published and measured products a person can pick instead of burning a test disc. */
export const discLibrary: readonly (DiscProfile & { hub: string })[] = Object.entries(mediaStocks)
  .filter(([, fit]) => fit.kind !== "BD-RE")
  .map(([slug, fit]) => ({
    version: 1 as const, id: `library:${slug}`, name: libraryName(slug), format: fit.format,
    kind: fit.kind, mediaId: fit.mediaId, hub: fit.hub, source: "library" as const, sectors: fit.sectors,
    innerMm: fit.inner, outerMm: fit.outer, pitch: [...fit.pitch] as [number, number, number],
    twistDeg: 0, plainRing: false, ringsSeen: false,
  }))
  .sort((a, b) => a.name.localeCompare(b.name));

/** Seen on this drive: burns lose the USB link near LBA 117888 while the pattern is written. */
export const needsPlainRing = (format: ProfileFormat, drive = "") => format === "cdr700" && /BP71N/i.test(drive);

const SECTOR_MM: Record<ProfileFormat, number> = { cdr700: 16, dvdr: 38688 * 0.0001333, bdr: SECTOR_TRACK_LENGTH_MM };

/** The geometry every encoder reads. */
export function profileStock(profile: DiscProfile): SpiralFit {
  return {
    format: profile.format, kind: profile.kind, mediaId: profile.mediaId, hub: "",
    sectors: profile.sectors, sectorLengthMm: SECTOR_MM[profile.format],
    inner: profile.innerMm, outer: profile.outerMm, pitch: profile.pitch,
    correctionDegPerMm: profile.twistDeg / (profile.outerMm - profile.innerMm),
  };
}

/**
 * Corrects a pack from a drive that answers some data blocks late. Timing cannot show this delay.
 * It moves the whole track along itself, which bends straight lines most near the hub: about 115°
 * for one DVD block. Moving both edges by the same track length undoes it in every encoder.
 */
export function withReadAhead(profile: DiscProfile, blocks: number): DiscProfile {
  if (profile.format === "cdr700") return profile;
  const moved = (blocks - (profile.readAhead ?? 0)) * READ_BLOCK[profile.format];
  const { readAhead: _, ...rest } = profile;
  const track = fittedSpiral(profileStock(profile), 4096), probe = 4096;
  const perSector = (a: number, b: number) => (track.locateSector(b).radiusMm - track.locateSector(a).radiusMm) / (b - a);
  return {
    ...rest,
    innerMm: profile.innerMm - moved * perSector(0, probe),
    outerMm: profile.outerMm - moved * perSector(profile.sectors - probe, profile.sectors),
    ...(blocks ? { readAhead: blocks } : {}),
  };
}

/** Image options for a burn that uses this profile. */
export function profileImageOptions(profile: DiscProfile) {
  const stock = profileStock(profile);
  if (profile.format === "bdr") return { fittedBdStock: stock };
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
  const [low, high] = { cdr700: [250000, 420000], dvdr: [2200000, 2400000], bdr: [12000000, 12300000] }[p.format];
  if (!Number.isInteger(p.sectors) || !inRange(p.sectors, low, high)) fail("The disc length is out of range.");
  if (!Array.isArray(p.pitch) || p.pitch.length !== 3 || !p.pitch.every((v) => inRange(v, -0.05, 0.05))) fail("The track spacing is out of range.");
  if (typeof p.plainRing !== "boolean" || typeof p.ringsSeen !== "boolean") fail("This is not a HoloDisc disc pack.");
  const clean: DiscProfile = {
    version: 1, id: p.id, name: p.name.trim(), format: p.format, kind: p.kind, mediaId: p.mediaId, source: p.source,
    sectors: p.sectors, innerMm: p.innerMm, outerMm: p.outerMm, pitch: [...p.pitch],
    twistDeg: p.twistDeg, plainRing: p.plainRing, ringsSeen: p.ringsSeen,
    ...(p.format !== "cdr700" && Number.isInteger(p.readAhead) && inRange(p.readAhead, 1, MAX_READ_AHEAD) ? { readAhead: p.readAhead } : {}),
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
  return matchReadAhead(checkProfile({
    version: 1, id: input.id, name: input.name, format: input.format, kind: input.kind,
    mediaId: input.mediaId ?? "", source: "measured", sectors: fit.sectors, innerMm: fit.inner, outerMm: fit.outer,
    pitch: fit.pitch, twistDeg: 0, plainRing: needsPlainRing(input.format, input.drive), ringsSeen: false,
    drive: input.drive, measuredAt: input.measuredAt, rmsDeg,
  }));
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

/**
 * A drive can report another code for a DVD-R after the burn. One disc gave TYG03 before it was
 * loaded again and CMC MAG. AM3 after, with the same track. See docs/STOCK_CALIBRATION.md.
 */
const codeChanges = (kind: string) => kind === "DVD-R" || kind === "DVD-RW";

/** The code to save with a measured disc. An empty code lets the type of disc decide. */
export const packCode = (kind: string, finishedCode?: string | null, blankCode?: string | null) =>
  (codeChanges(kind) ? blankCode : finishedCode) ?? "";

/** How far two tracks turn away from each other. A constant turn does not count. */
function trackGapDeg(a: SpiralFit, b: SpiralFit) {
  const [x, y] = [fittedSpiral(a, 4096), fittedSpiral(b, 4096)], end = Math.min(a.sectors, b.sectors) * 0.93;
  const gaps = Array.from({ length: 41 }, (_, i) => x.locateSector((end * i) / 40).thetaRad - y.locateSector((end * i) / 40).thetaRad);
  return ((Math.max(...gaps) - Math.min(...gaps)) * 180) / Math.PI;
}

/**
 * The product to name a measured pack after: the only one with the same track. The code cannot
 * tell. A CMCMAG BA5 disc missed the one library product with that code by 47°.
 */
export function measuredProduct(profile: DiscProfile) {
  const same = discLibrary.filter((p) => p.kind === profile.kind && trackGapDeg(profileStock(p), profileStock(profile)) <= 30);
  return same.length === 1 ? same[0] : undefined;
}

/**
 * Finds a late drive without asking: a known product fits closely, but only after whole blocks are
 * removed. Different products lie hundreds of degrees apart, so a close fit is no accident.
 */
export function matchReadAhead(profile: DiscProfile): DiscProfile {
  if (profile.format === "cdr700") return profile;
  const products = discLibrary.filter((p) => p.kind === profile.kind).map(profileStock);
  const nearest = (p: DiscProfile) => Math.min(...products.map((product) => trackGapDeg(product, profileStock(p))));
  if (nearest(profile) <= 30) return profile;
  for (let blocks = 1; blocks <= MAX_READ_AHEAD; blocks++) {
    const moved = withReadAhead(profile, blocks);
    if (nearest(moved) <= 10) return moved;
  }
  return profile;
}

/** Where a pack's track comes from, in words. */
export function packSource(profile: DiscProfile): string {
  if (profile.source === "measured") return profile.drive ? `Measured in ${profile.drive}` : "Measured in your drive";
  const product = discLibrary.find((p) => p.kind === profile.kind && p.sectors === profile.sectors && trackGapDeg(profileStock(p), profileStock(withReadAhead({ ...profile, twistDeg: 0 }, 0))) < 1);
  return product ? `From the list: ${product.name}` : "From the list";
}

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
