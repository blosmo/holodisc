import { describe, expect, it } from "vitest";
import goodRun from "./fixtures/timing-bdr-17984-run1.json";
import badReading from "./fixtures/timing-bdr-26976-bad-reading.json";
import dvdRun from "./fixtures/timing-dvdr-5540-run1.json";
import recorded from "./fixtures/maxell-cd-timing.json";
import { alternatingPhase, measureSpiral, SpiralSolver, TimingError, type TimingOptions, type TimingReply } from "./discTiming";
import { checkProfile, measuredProduct, measuredProfile, profileStock, withReadAhead } from "./discProfiles";
import { READ_LAG, simulatedDrive, twistBetween, type DriveFaults } from "./fixtures/simulatedDrive";
import { mediaStocks, type SpiralFit } from "./mediaStock";

function run(truth: SpiralFit, readable: number, faults: DriveFaults = {}, speeds: TimingOptions["speeds"] = [1764, 2822, 4233]) {
  const drive = simulatedDrive(truth, faults);
  const job = measureSpiral({ format: truth.format, readable, capacity: truth.sectors, speeds });
  let step = job.next();
  while (!step.done) step = job.next(step.value.type === "speed" ? [] : drive.time(step.value.lbas));
  return { ...step.value, reads: drive.reads, minutes: drive.minutes };
}

/** Feeds a real drive's recorded answers to the solver in the order they came. */
function replay(log: { readable: number; capacity: number; steps: (number | null)[][][] }, format: "dvdr" | "bdr", period: number) {
  const batches = log.steps.filter((step) => step.length === 25);
  const lag = READ_LAG[format];
  const solver = new SpiralSolver(format, batches[0][0][0]! + lag, log.capacity);
  for (const batch of batches) {
    const phase = alternatingPhase(batch.map(([, ms]) => ms), period);
    if (phase) solver.add(batch[1][0]! + lag, phase.turns, phase.sigma);
  }
  return solver;
}

describe("disc timing", () => {
  // One position of this Blu-ray answered 5° late with a small spread. The old solver kept it,
  // refused the good readings that followed, and returned a track 37° off with a low RMS.
  it("removes the one late reading that bent a real Blu-ray measurement", () => {
    const good = replay(goodRun, "bdr", 17.496), repaired = replay(badReading, "bdr", 17.496);
    const truth = { ...mediaStocks["bd-r-ritek-10x"], ...good.spiral() };
    expect(good.rejected).toHaveLength(0);
    expect(repaired.rejected).toHaveLength(1);
    expect(twistBetween(truth, repaired.spiral(), goodRun.readable)).toBeLessThan(1.5);
  });

  it("matches a real DVD to its known track", () => {
    const solver = replay(dvdRun, "dvdr", 25.1665);
    expect(solver.rejected).toHaveLength(0);
    expect(twistBetween(mediaStocks.tyg03, solver.spiral(), dvdRun.readable)).toBeLessThan(0.5);
  });

  it("matches the photographed Maxell spiral from recorded drive timings", () => {
    const { reference, capacity, batches } = recorded;
    const solver = new SpiralSolver("cdr700", reference + READ_LAG.cdr700, capacity);
    const waiting = batches.map(({ lba, ms }) => ({ at: lba + READ_LAG.cdr700, phase: alternatingPhase(ms, 18.42)! }));
    while (waiting.length) {
      waiting.sort((a, b) => solver.uncertainty(b.at) - solver.uncertainty(a.at));
      const [next] = waiting.splice(waiting.findIndex((p) => solver.uncertainty(p.at) < 0.07), 1);
      expect(solver.add(next.at, next.phase.turns, next.phase.sigma)).toBe(true);
    }
    expect(solver.rmsDeg()).toBeLessThan(0.5);
    expect(twistBetween(mediaStocks["maxell-cd-r-700"], solver.spiral(), 352000)).toBeLessThan(0.4);
  });

  const stocks = Object.entries(mediaStocks);
  it.each(stocks)("finds %s without being told what it is", (_, fit) => {
    const speeds = { cdr700: [1764, 2822, 4233], dvdr: [2770, 5540, 8310, 11080], bdr: [17984, 26976, 8992] }[fit.format];
    const readable = Math.floor(fit.sectors * 0.97);
    const result = run(fit, readable, {}, speeds);
    if (process.env.SHOW) process.stdout.write(`ROW ${_} ${twistBetween(fit, result.fit, readable).toFixed(2)}deg reads ${result.reads} min ${result.minutes.toFixed(1)}\n`);
    expect(twistBetween(fit, result.fit, readable)).toBeLessThan(1);
  });

  // The photo of a user's DVD fits a shift of exactly one block. Rings look right with it, pictures swirl by 115°.
  it.each([["tyg03", 16], ["bd-r-ritek-10x", 32]] as const)("corrects a drive that answers %s one block late", (name, extraLag) => {
    const fit = mediaStocks[name], readable = Math.floor(fit.sectors * 0.97);
    const result = run(fit, readable, { extraLag }, fit.format === "bdr" ? [17984] : [5540]);
    // A known product is corrected at once. Without one, the person sets the delay.
    const fixed = measuredProfile({ id: "a", name: "a", format: fit.format, kind: fit.kind, measuredAt: "now", result });
    const pack = withReadAhead(fixed, 0);
    expect(twistBetween(fit, profileStock(pack), readable)).toBeGreaterThan(40);
    expect(twistBetween(fit, profileStock(checkProfile(fixed)), readable)).toBeLessThan(1);
    expect(checkProfile(fixed).readAhead).toBe(1);
    expect(twistBetween(profileStock(pack), profileStock(withReadAhead(fixed, 0)), readable)).toBeLessThan(0.1);
  });

  it("corrects the pack a real late drive measured", () => {
    // hp DVDRAM GT50N, Verbatim DVD-R (MCC 03RG20), 2026-12-24.
    const fit = { format: "dvdr" as const, sectors: 2297888, inner: 23.99176231991555, outer: 57.9649516567917, pitch: [-0.0003491557901822655, 0.0007856357416431459, -0.0005362009222763715] as [number, number, number] };
    const pack = measuredProfile({ id: "a", name: "a", format: "dvdr", kind: "DVD-R", measuredAt: "now", result: { fit, rmsDeg: 1.41, positions: 28, kBps: 5540 } as never });
    expect(pack.readAhead).toBe(1);
    expect(measuredProduct(pack)?.mediaId).toBe("MCC 03RG20");
    expect(twistBetween(mediaStocks["verbatim-dvd-r-azo-43533"], profileStock(pack), 2100000)).toBeLessThan(2);
  });

  it("refuses a partly filled disc before it reads anything", () => {
    for (const name of ["maxell-cd-r-700", "tyg03", "bd-r-ritek-10x"] as const) {
      const { format, sectors } = mediaStocks[name];
      const first = (share: number) => measureSpiral({ format, readable: Math.ceil(sectors * share), capacity: sectors, speeds: [2822] }).next();
      expect(() => first(0.79)).toThrow(expect.objectContaining({ code: "unreadable" }));
      expect(first(0.8).done).toBe(false);
    }
  });

  it("handles a noisy drive with failed reads", () => {
    const fit = mediaStocks["cmc1579"];
    const result = run(fit, 300000, { jitterMs: 0.2, outliers: 0.08, failures: 0.02, drift: 0.01 });
    expect(twistBetween(fit, result.fit, 300000)).toBeLessThan(1.5);
  });

  it("never returns a wrong spiral from a badly timed drive", () => {
    let saved = 0;
    const rounds = Number(process.env.ROUNDS ?? 12);
    for (let i = 0; i < rounds; i++) {
      const fit = mediaStocks[i % 2 ? "cmc1579" : "tyg03"];
      const drive = { seed: 101 + i * 977, jitterMs: 0.1 + (i % 6) * 0.2, outliers: (i % 5) * 0.06, drift: 0.015, failures: 0.01 };
      let result;
      try { result = run(fit, fit.sectors * 0.95 | 0, drive); } catch (error) { expect(error).toBeInstanceOf(TimingError); continue; }
      saved++;
      expect(twistBetween(fit, result.fit, fit.sectors * 0.95), JSON.stringify(drive)).toBeLessThan(3);
    }
    if (process.env.SHOW) process.stdout.write(`SAVED ${saved} of ${rounds}\n`);
    expect(saved).toBeGreaterThan(0);
  });

  it("finds the track when some positions answer steadily but late", () => {
    let saved = 0;
    const rounds = Number(process.env.ROUNDS ?? 6);
    for (let i = 0; i < rounds; i++) {
      const fit = mediaStocks[(["cmc1579", "tyg03", "bd-r-ritek-12x"] as const)[i % 3]];
      const drive = { seed: 31 + i * 977, skewed: 0.05 }, readable = Math.floor(fit.sectors * 0.97);
      let result;
      try { result = run(fit, readable, drive, [2822, 5540, 17984]); } catch (error) { expect(error).toBeInstanceOf(TimingError); continue; }
      saved++;
      expect(twistBetween(fit, result.fit, readable), JSON.stringify(drive)).toBeLessThan(4);
    }
    expect(saved).toBeGreaterThan(rounds / 2);
  });

  it("refuses drives that cannot time a disc", () => {
    const fit = mediaStocks["maxell-cd-r-700"];
    expect(() => run(fit, 350000, { cached: true })).toThrow("memory");
    expect(() => run(fit, 350000, { clv: true })).toThrow("steady speed");
    expect(() => run(fit, 350000, { jitterMs: 6 })).toThrow();
  }, 30000);

  it("gives up on a drive that hardly answers", () => {
    const fit = mediaStocks["maxell-cd-r-700"];
    const ask = (answer: (lbas: number[]) => TimingReply) => {
      const job = measureSpiral({ format: "cdr700", readable: 350000, capacity: fit.sectors, speeds: [1764, 2822, 4233] });
      let asked = 0, step = job.next();
      try {
        while (!step.done) step = job.next(step.value.type === "speed" ? [] : (asked++, answer(step.value.lbas)));
      } catch (error) { return { asked, code: (error as TimingError).code }; }
      return { asked, code: "done" };
    };
    expect(ask((lbas) => lbas.map(() => null))).toEqual({ asked: 4, code: "slow" });
    let clock = 0;
    const slow = ask((lbas) => lbas.map(() => clock += 900));
    expect(slow.code).toBe("slow");
    expect(clock).toBeLessThan(9 * 60_000);
  });

  it("ignores damaged replies", () => {
    const empty: TimingReply = Array(25).fill(null);
    expect(alternatingPhase(empty, 18.4)).toBeNull();
  });
});
