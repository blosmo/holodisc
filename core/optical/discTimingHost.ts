// JSON in, JSON out, for hosts that run this bundle in a script engine (macOS).
import { measureSpiral, TimingError, type TimingOptions, type TimingReply } from "./discTiming";

let job: ReturnType<typeof measureSpiral> | undefined;

function advance(run: () => ReturnType<NonNullable<typeof job>["next"]>): string {
  try {
    const step = run();
    if (!step.done) return JSON.stringify(step.value);
    job = undefined;
    return JSON.stringify({ type: "done", result: step.value });
  } catch (error) {
    job = undefined;
    return JSON.stringify({
      type: "failed", code: error instanceof TimingError ? error.code : "mismatch",
      message: error instanceof Error ? error.message : String(error),
    });
  }
}

export function begin(options: string) {
  const parsed: TimingOptions = JSON.parse(options);
  job = measureSpiral(parsed);
  return advance(() => job!.next());
}

export function next(reply: string) {
  const times: TimingReply = JSON.parse(reply);
  return advance(() => job!.next(times));
}
