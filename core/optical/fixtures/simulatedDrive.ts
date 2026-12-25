import { fittedSpiral, type SpiralFit } from "../mediaStock";

/** How long after a sector starts its read completes, in sectors. */
export const READ_LAG = { cdr700: 211 / 98, dvdr: 16, bdr: 32 };
export const spiralDegrees = (fit: Pick<SpiralFit, "format">, spiral: ReturnType<typeof fittedSpiral>, n: number) =>
  (fit.format === "dvdr" ? 1 : -1) * spiral.locateSector(n).thetaRad * 180 / Math.PI;

/** Largest angle error after removing whole-disc rotation, which has no visible effect. */
export function twistBetween(truth: SpiralFit, fit: object, readable: number) {
  const a = fittedSpiral(truth), b = fittedSpiral({ ...truth, ...fit });
  const off = Array.from({ length: 60 }, (_, i) => readable * (0.02 + 0.95 * i / 59))
    .map((n) => spiralDegrees(truth, b, n) - spiralDegrees(truth, a, n));
  const middle = (Math.max(...off) + Math.min(...off)) / 2;
  return Math.max(...off.map((v) => Math.abs(v - middle)));
}

export interface DriveFaults { jitterMs?: number; clv?: boolean; cached?: boolean; outliers?: number; drift?: number; failures?: number; skewed?: number; seed?: number; extraLag?: number }

/** A drive holding a disc with a known spiral. It times reads the way a real one does. */
export function simulatedDrive(truth: SpiralFit, drive: DriveFaults = {}) {
  const track = fittedSpiral(truth);
  let seed = drive.seed ?? 7;
  const random = () => (seed = (seed * 48271) % 2147483647) / 2147483647;
  const noise = () => Math.sqrt(-2 * Math.log(random())) * Math.cos(2 * Math.PI * random());
  const { jitterMs = 0.06, outliers = 0.03, drift = 0.002, failures = 0, skewed = 0 } = drive;
  const lag = READ_LAG[truth.format] + (drive.extraLag ?? 0);
  let clock = 0, turned = 0, reads = 0;
  return {
    get reads() { return reads; },
    get minutes() { return clock / 60000; },
    time: (lbas: number[]) => {
      // A real drive once answered steadily but 5° late at one position. The spread cannot show that.
      const late = skewed && random() < skewed ? (4 + 11 * random()) / 360 * 18.4 * (random() < 0.5 ? -1 : 1) : 0;
      return lbas.map((lba, i): number | null => {
      reads++;
      if (drive.cached) return clock += 0.4;
      const base = drive.clv ? 18.4 * track.locateSector(lba + lag).radiusMm / 40 : 18.4;
      const period = base * (1 + drift * Math.sin(clock / 60000));
      // A seek takes 1.2 to 6 turns, then the drive waits for the sector to pass.
      const earliest = turned + 1.2 + 4.5 * random();
      const angle = spiralDegrees(truth, track, lba + lag) / 360;
      const next = Math.ceil(earliest - angle) + angle;
      clock += (next - turned) * period;
      turned = next;
      if (random() < failures) return null;
      return clock + noise() * jitterMs + (random() < outliers ? 3 + 9 * random() : 0) + (i % 2 ? late : 0);
      });
    },
  };
}
