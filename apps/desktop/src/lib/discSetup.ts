import { matchMediaId } from "@holodisc/optical/bdStock";
import { measureSpiral, TimingError, type TimingReply, type TimingResult } from "@holodisc/optical/discTiming";
import { discLibrary, measurementReady, needsPlainRing, setupRingField, type ProfileFormat } from "@holodisc/optical/discProfiles";
import type { ComposedStudioField } from "./studioEngine";
import { appVersion } from "./appVersion";
import type { BurnProgress, DiscProbe, FinishedDisc, HologramStreamSpec } from "../tauriBridge";

/** Everything setup needs from the drive. Tests supply a simulated one. */
export interface SetupHost {
  probe(driveId: string): Promise<DiscProbe>;
  inspect(driveId: string): Promise<FinishedDisc>;
  time(driveId: string, lbas: number[], kbps?: number): Promise<TimingReply>;
  burn(driveId: string, spec: HologramStreamSpec, onProgress: (p: BurnProgress) => void, disc: DiscProbe): Promise<BurnProgress>;
  cancelBurn(): Promise<void>;
  eject(driveId: string): Promise<void>;
}

export const readSpeeds: Record<ProfileFormat, readonly number[]> = {
  cdr700: [2822, 4233, 1764, 1411],
  dvdr: [5540, 8310, 2770, 11080],
  bdr: [17984, 26976, 8992],
};

/** One measurement for a bug report. It holds no serial number and stays on this computer until the person saves it. */
export interface TimingLog {
  holodisc: string;
  system: string;
  disc: FinishedDisc;
  steps: ({ kBps: number } | { lbas: number[]; ms: TimingReply })[];
  error?: { code: string; message: string };
}

export const timingLog = (disc: FinishedDisc, system = navigator.userAgent): TimingLog =>
  ({ holodisc: appVersion, system, disc, steps: [] });

export function logProblem(log: TimingLog, error: unknown): TimingLog {
  const message = error instanceof Error ? error.message : String(error);
  return { ...log, error: { code: error instanceof TimingError ? error.code : "drive", message } };
}

/** Runs the shared planner. It picks every sector; the host only times the reads. */
export async function measureDisc(
  host: Pick<SetupHost, "time">, driveId: string, disc: Pick<FinishedDisc, "format" | "readable" | "capacity">,
  onProgress: (fraction: number) => void, signal?: AbortSignal, log?: TimingLog,
): Promise<TimingResult> {
  const job = measureSpiral({ format: disc.format, readable: disc.readable, capacity: disc.capacity, speeds: readSpeeds[disc.format] });
  let kbps: number | undefined;
  let step = job.next();
  while (!step.done) {
    signal?.throwIfAborted();
    const value = step.value;
    onProgress(value.progress);
    if (value.type === "speed") {
      kbps = value.kBps;
      log?.steps.push({ kBps: value.kBps });
      step = job.next([]);
    } else {
      // The first read after a speed change carries it, in the same drive session.
      const ms = await host.time(driveId, value.lbas, kbps);
      log?.steps.push({ lbas: value.lbas, ms });
      step = job.next(ms);
      kbps = undefined;
    }
  }
  onProgress(1);
  return step.value;
}

/** Four plain rings over the whole disc. The native writer adds the filesystem. */
export function setupImageSpec(format: ProfileFormat, drive: string): HologramStreamSpec {
  const { field, radialBins, angularBins, rMinMm, rMaxMm } = setupRingField(format);
  return {
    format, totalClusters: { cdr700: 11000, dvdr: 64512, bdr: 370000 }[format], radialBins, angularBins, rMinMm, rMaxMm,
    rCov0Mm: rMinMm, rCov1Mm: rMaxMm, usesDirectPhysicalRadius: true,
    ...(format === "cdr700"
      ? { cdCalibration: { encoding: "balanced-v1", plainRing: needsPlainRing(format, drive) } }
      : format === "dvdr" ? { dvdEncoding: "balanced-v1" } : {}),
    // On a Blu-ray 0xAA is the dark pattern; on a CD or DVD it is the bright one.
    ...(format === "bdr" ? { carrierBytes: [0x44], fillerBytes: [0xaa] } : { carrierBytes: [0xaa], fillerBytes: [0] }),
    fieldU8: Array.from(field, (v) => v * 255), metadataCluster0: [],
    volumeId: "HOLODISC_SETUP",
  };
}

/** What the live view draws: the four rings, or an even disc when nobody knows what is on it. */
export function setupPreview(format: ProfileFormat, rings: boolean): ComposedStudioField {
  const { field, radialBins, angularBins, rMinMm, rMaxMm } = setupRingField(format);
  const cells = radialBins * angularBins;
  return {
    radialBins, angularBins, rMinMm, rMaxMm, field: rings ? field : new Float32Array(cells).fill(0.5),
    tintMap: new Uint8Array(cells), depthMap: new Float32Array(cells),
  } as ComposedStudioField;
}

/** What to tell the person, by cause. */
export function setupProblem(error: unknown): { text: string; useList: boolean } {
  if (error instanceof TimingError) {
    if (error.code === "unreadable") return { text: setupCopy.tooShort, useList: false };
    return { text: error.code === "slow" ? setupCopy.tooSlow : setupCopy.cannotMeasure, useList: true };
  }
  return { text: error instanceof Error ? error.message : String(error), useList: false };
}

/**
 * A blank Blu-ray that no built-in track fits. With the wrong track a picture wraps around the hub many times
 * and turns into rings. A track the person picked in Media Stock counts as their answer.
 */
export const unknownBluray = (probe: Pick<DiscProbe, "ready" | "profile" | "mediaId" | "bdPolarity"> | null, mediaPreset: string) =>
  !!probe?.ready && probe.profile === 0x41 && probe.bdPolarity !== "lth" && mediaPreset === "cmcmagBA5" && !matchMediaId(probe.mediaId ?? "");

/** The disc types of the product list, for its filter. */
export const discTypes: { format: ProfileFormat; name: string }[] = [
  { format: "cdr700", name: "CD" }, { format: "dvdr", name: "DVD" }, { format: "bdr", name: "Blu-ray" },
];

/** The products to choose from. A disc in the drive allows only its own type. */
export function listProducts({ kind, format, type, query }: {
  kind: string | null; format: ProfileFormat | null; type: ProfileFormat | null; query: string;
}) {
  const known = discLibrary.some((p) => p.kind === kind);
  const words = query.trim().toLowerCase();
  const fits = discLibrary.filter((p) => (!known || p.kind === kind) && (!format || p.format === format));
  const types = discTypes.filter((t) => fits.some((p) => p.format === t.format));
  return {
    /** Empty when there is nothing to filter. */
    types: types.length > 1 ? types : [],
    products: fits.filter((p) => (types.length < 2 || !type || p.format === type)
      && `${p.name} ${p.hub} ${p.mediaId} ${p.kind}`.toLowerCase().includes(words)),
  };
}

/** The disc type setup works with. A closed disc can answer as CD-ROM, DVD-ROM or BD-ROM. */
export function setupFormat(probe: Pick<DiscProbe, "profile" | "detectedFormat">): ProfileFormat | null {
  // Rewritable Blu-rays use another recording layer, so no pack can describe them.
  if (probe.profile === 0x43) return null;
  if (probe.detectedFormat === "cdr700" || probe.detectedFormat === "dvdr" || probe.detectedFormat === "bdr") return probe.detectedFormat;
  return ({ 0x08: "cdr700", 0x10: "dvdr", 0x40: "bdr" } as const)[probe.profile] ?? null;
}

/** What the person can do now. The disc in the drive decides, so nobody has to choose a method. */
export type SetupState = "noDrive" | "checking" | "empty" | "blank" | "finished" | "list" | "other" | "problem";

export function setupState({ drive, checking, probe, note }: {
  drive: boolean; checking: boolean; note: string;
  probe: Pick<DiscProbe, "ready" | "isBlank" | "profile" | "detectedFormat"> | null;
}): SetupState {
  if (checking) return "checking";
  if (!drive) return "noDrive";
  if (!probe) {
    if (/becoming ready/i.test(note)) return "checking";
    return !note || /not present|no (medium|media|disc)/i.test(note) ? "empty" : "problem";
  }
  if (probe.profile === 0) return "empty";
  const format = setupFormat(probe);
  if (!format) return "other";
  if (!measurementReady[format]) return "list";
  if (!probe.isBlank) return "finished";
  return probe.ready ? "blank" : "problem";
}

/** The pack's name, with a number when the person already has one like it. */
export function packName(base: string, taken: readonly string[]): string {
  const used = new Set(taken.map((name) => name.toLowerCase()));
  for (let n = 1; ; n++) {
    const name = n === 1 ? base : `${base} ${n}`;
    if (!used.has(name.toLowerCase())) return name;
  }
}

export const setupCopy = {
  welcomeTitle: "Welcome to HoloDisc",
  welcome: "Design a picture, then burn it onto a disc. HoloDisc helps you set up your discs when you burn.",
  state: {
    noDrive: { title: "Connect your disc burner", text: "HoloDisc finds it on its own." },
    checking: { title: "Checking the disc…", text: "This takes a few seconds." },
    empty: { title: "Put in a blank disc", text: "Use one from the pack you want to print on." },
    blank: { title: "Burn a test disc", text: "It shows HoloDisc how this pack is made, so your pictures come out straight. You do this once per pack." },
    finished: { title: "Measure this disc", text: "Use a full disc from the pack you want to print on. This takes 2 to 3 minutes and changes nothing on it." },
    list: { title: "Choose your disc", text: "HoloDisc can't measure this type of disc yet, so pick yours from the list." },
    other: { title: "Put in a blank disc", text: "Use a CD-R, DVD-R, DVD+R or BD-R. This disc is another type." },
    problem: { title: "HoloDisc can't use this disc", text: "" },
  } satisfies Record<SetupState, { title: string; text: string }>,
  /** How long the test burn and the measurement take together. */
  burnTime: { cdr700: "It takes about 10 minutes.", dvdr: "It takes about 15 minutes.", bdr: "It takes about 30 minutes." } satisfies Record<ProfileFormat, string>,
  burnTest: "Burn test disc",
  measure: "Measure",
  checkAgain: "Check again",
  listTitle: "Choose from the list",
  list: "Pick the exact same product. The code near the center hole tells you which one you have.",
  burning: "Burning the test disc",
  measuring: "Measuring the disc",
  keep: "Leave the drive connected. Leave the disc in.",
  reload: "Open the tray, close it again, then measure. The drive needs to see the finished disc.",
  look: "Tilt the disc under one lamp. Do you see four bright rings?",
  ready: { cdr700: "Your CDs are ready", dvdr: "Your DVDs are ready", bdr: "Your Blu-rays are ready" } satisfies Record<ProfileFormat, string>,
  saved: (name: string) => `HoloDisc saved this pack as “${name}” and uses it when you burn.`,
  noRings: "HoloDisc measured this pack, but its discs don't show a clear picture in this drive. Try another brand.",
  cannotMeasure: "This drive couldn't measure the disc. Choose the product from the list.",
  tooSlow: "This drive couldn't read the disc fast enough to measure it. Choose the product from the list.",
  logHint: "Send us the timing log so we can find out why.",
  saveLog: "Save timing log",
  packSetsTrack: "The disc pack sets the track. To change Twist, open Settings → Optical Drive → Disc packs → Adjust.",
  tooShort: "This disc is only partly filled, so HoloDisc can't measure it. Use a full disc from the same pack, or put in a blank one to burn a test disc.",
  setUpFirst: "Set up this pack first",
  setUpFirstText: "Without it, your picture can come out twisted.",
  setUp: "Set up a pack",
  unknownDisc: "HoloDisc doesn't know this disc. Set up a pack so it can measure one.",
  unknownDiscBurn: "HoloDisc doesn't know this disc. Without a pack, your picture will probably come out as thin rings.",
  unknownDiscQueue: "HoloDisc doesn't know this disc. Set up a pack, or choose Print Next again to burn anyway.",
  burnAnyway: "Burn anyway",
  queueAnyway: "Add anyway",
  adjust: "Adjust",
  readAhead: "Drive delay",
  readAheadText: "Is the whole picture swirled around the hub? Choose 1 block and burn again.",
  twist: "Straight lines still curve? Move Twist a few degrees and burn again.",
  plainRing: "Leaves a thin plain ring in the picture. Some CD drives disconnect without it.",
};
