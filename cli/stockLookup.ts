import { execFileSync } from "node:child_process";
import { lookupStock, mediaStocks } from "../core/optical/mediaStock";
import { str, type Flags } from "./args";

export function parseDiscStatus(status: string, atip = "") {
  const types = [...status.matchAll(/^\s*Type:\s*(\S+)(.*?)$/gim)];
  if (types.length !== 1 || /\b(?:DL|XL|TL|QL)\b/i.test(types[0][2]))
    throw Error("Expected one single-layer disc");
  const kind = types[0][1].toUpperCase();
  const free = /Space Free:.*?blocks:\s*(\d+)/i.exec(status);
  const blocks =
    free && /Space Used:.*?blocks:\s*0\b/i.test(status)
      ? Number(free[1])
      : undefined;
  const id = kind.startsWith("CD")
    ? /\b97[:.]\d{2}[:.]\d{2}\b/.exec(atip)?.[0]
    : /^\s*Media ID:[ \t]*(.+)$/im.exec(status)?.[1].trim();
  const drive = /^\s*Vendor[ \t]+Product[ \t]+Rev[^\n]*\n([^\n]+)/im
    .exec(status)?.[1]
    .trim()
    .split(/\s+/);
  const firmware = drive?.pop();
  return { kind, id: id ?? "", blocks, model: drive?.join(" "), firmware };
}

// ATIP can briefly make a loaded drive report no media. Never infer blank
// status from an earlier read, or carry an ID across a media change.
export function stableDisc(
  read: (command: "status" | "atip") => string,
  settle: (ms: number) => void,
) {
  function stable() {
    let last: string | undefined;
    for (let n = 0; n < 6; n++) {
      if (n) settle(10000);
      const raw = read("status");
      if (/No Media Inserted/i.test(raw)) {
        last = undefined;
        continue;
      }
      const signature = JSON.stringify(parseDiscStatus(raw));
      if (last && last !== signature)
        throw Error("Disc changed during detection");
      if (last) return raw;
      last = signature;
    }
    throw Error("No stable media detected");
  }
  const before = parseDiscStatus(stable());
  if (!before.kind.startsWith("CD")) return before;
  const atip = read("atip");
  settle(15000);
  const after = stable();
  if (JSON.stringify(before) !== JSON.stringify(parseDiscStatus(after)))
    throw Error("Disc changed during ATIP read");
  const result = parseDiscStatus(after, atip);
  const leadout = /Last possible lead-out:\s*(\d+):(\d+)\.(\d+)/i.exec(atip);
  if (
    leadout &&
    result.blocks &&
    (+leadout[1] * 60 + +leadout[2]) * 75 + +leadout[3] - 150 !== result.blocks
  )
    throw Error("ATIP capacity differs from reported blank capacity");
  return result;
}

export function detect() {
  if (process.platform !== "darwin")
    throw Error("Use --kind and --media-id outside macOS");
  return stableDisc(
    (command) =>
      execFileSync("/usr/bin/drutil", [command], {
        encoding: "utf8",
        timeout: 15000,
      }),
    (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms),
  );
}

export function stockLookup(flags: Flags) {
  if (
    Object.keys(flags).some(
      (k) =>
        !["detect", "kind", "media-id", "hub", "blocks"].includes(k) ||
        (k === "detect" ? flags[k] !== true : typeof flags[k] !== "string"),
    )
  )
    throw Error(
      "Use stocks [--detect | --kind CD-R --media-id 97:26.66 [--blocks 359844]] [--hub CODE]",
    );
  if (!Object.keys(flags).length) return mediaStocks;
  if (flags.detect && ["kind", "media-id", "blocks"].some((k) => k in flags))
    throw Error("Do not override detected media");
  const { kind, id, blocks } = flags.detect
    ? detect()
    : {
        kind: str(flags, "kind", "").trim().toUpperCase(),
        id: str(flags, "media-id", ""),
        blocks: flags.blocks === undefined ? undefined : Number(flags.blocks),
      };
  if (
    !kind ||
    !id.trim() ||
    (blocks !== undefined && (!Number.isSafeInteger(blocks) || blocks <= 0))
  )
    throw Error(
      "Need disc kind and ATIP or media ID. Supply total blocks only for a blank disc.",
    );
  const hub = str(flags, "hub", "").trim();
  const candidates = lookupStock(kind, id, hub, blocks);
  return {
    kind,
    id,
    blocks,
    hub,
    candidates,
    match: !candidates.length
      ? "unknown"
      : candidates.length > 1
        ? "ambiguous"
        : hub
          ? "hub"
          : "candidate",
  };
}
