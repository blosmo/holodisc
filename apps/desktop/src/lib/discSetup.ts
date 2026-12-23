import { measureSpiral, TimingError, type TimingReply, type TimingResult } from "@holodisc/optical/discTiming";
import { dvdTimingReady, needsPlainRing, setupRingField, type ProfileFormat } from "@holodisc/optical/discProfiles";
import type { ComposedStudioField } from "./studioEngine";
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
  dvdr: [8310, 11080, 5540, 2770],
};

/** Runs the shared planner. It picks every sector; the host only times the reads. */
export async function measureDisc(
  host: Pick<SetupHost, "time">, driveId: string, disc: Pick<FinishedDisc, "format" | "readable" | "capacity">,
  onProgress: (fraction: number) => void, signal?: AbortSignal,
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
      step = job.next([]);
    } else {
      // The first read after a speed change carries it, in the same drive session.
      step = job.next(await host.time(driveId, value.lbas, kbps));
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
    format, totalClusters: format === "cdr700" ? 11000 : 64512, radialBins, angularBins, rMinMm, rMaxMm,
    rCov0Mm: rMinMm, rCov1Mm: rMaxMm, usesDirectPhysicalRadius: true,
    ...(format === "cdr700"
      ? { cdCalibration: { encoding: "balanced-v1", plainRing: needsPlainRing(format, drive) } }
      : { dvdEncoding: "balanced-v1" }),
    carrierBytes: [0xaa], fillerBytes: [0], fieldU8: Array.from(field, (v) => v * 255), metadataCluster0: [],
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
    return { text: setupCopy.cannotMeasure, useList: true };
  }
  return { text: error instanceof Error ? error.message : String(error), useList: false };
}

/** What the person can do now. The disc in the drive decides, so nobody has to choose a method. */
export type SetupState = "noDrive" | "checking" | "empty" | "blank" | "finished" | "dvd" | "other" | "problem";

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
  // A closed disc can answer as CD-ROM (0x08) or DVD-ROM (0x10).
  const cd = probe.detectedFormat === "cdr700" || probe.profile === 0x08;
  if (!cd && probe.detectedFormat !== "dvdr" && probe.profile !== 0x10) return "other";
  if (!cd && !dvdTimingReady) return "dvd";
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
  welcome: "Design a picture, then burn it onto a disc. HoloDisc helps you set up CDs and DVDs when you burn.",
  state: {
    noDrive: { title: "Connect your disc burner", text: "HoloDisc finds it on its own." },
    checking: { title: "Checking the disc…", text: "This takes a few seconds." },
    empty: { title: "Put in a blank CD", text: "Use one from the pack you want to print on." },
    blank: { title: "Burn a test disc", text: "It shows HoloDisc how this pack is made, so your pictures come out straight. You do this once per pack. It takes about 10 minutes." },
    finished: { title: "Measure this CD", text: "Use a full CD from the pack you want to print on. This takes about 2 minutes and changes nothing on it." },
    dvd: { title: "Choose your DVD", text: "HoloDisc can't measure DVDs yet, so pick yours from the list." },
    other: { title: "Put in a blank CD", text: "Only CDs and DVDs need this setup." },
    problem: { title: "HoloDisc can't use this disc", text: "" },
  } satisfies Record<SetupState, { title: string; text: string }>,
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
  ready: { cdr700: "Your CDs are ready", dvdr: "Your DVDs are ready" } satisfies Record<ProfileFormat, string>,
  saved: (name: string) => `HoloDisc saved this pack as “${name}” and uses it when you burn.`,
  noRings: "HoloDisc measured this pack, but its discs don't show a clear picture in this drive. Try another brand.",
  cannotMeasure: "This drive couldn't measure the disc. Choose the product from the list.",
  tooShort: "The disc has too little data to measure. Use a full disc from the same pack.",
  setUpFirst: "Set up this pack first",
  setUpFirstText: "Without it, your picture can come out twisted.",
  adjust: "Adjust",
  twist: "Straight lines still curve? Move Twist a few degrees and burn again.",
  plainRing: "Leaves a thin plain ring in the picture. Some CD drives disconnect without it.",
};
