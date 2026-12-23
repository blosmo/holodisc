import { createHash } from "node:crypto";
import { closeSync, fstatSync, openSync, readSync, lstatSync } from "node:fs";
import { CD_CLUSTERS, unmaskCdSector } from "../core/optical/cd";
import type { Flags } from "./args";

// Counts of leading and trailing zeros, respectively, in ECMA-130 table D.1.
// Test Annex E's run-length constraint only. Sync exclusions, parity, actual
// merge choices and the drive's DSV control cannot be determined from an ISO.
const ends =
  "15080505185435281606060616763626050707251767372714040404144434248503452513531523130303031373332358030304136333231303030313433323120202021282322212020202127232220202022212623222120202021242322211010101118112211101010111713121010101211161312111430101114131211000000010803020100000001070302000000020106030201004000014403024400014501050102010000000107030205500002410603020100000001040302015000442105034204000424610506420520000051060302010000000104030201151012111511121010240411252312251010141116131211101010111413121";
const flexible = new Uint8Array(65536);
for (let x = 0; x < 256; x++)
  for (let y = 0; y < 256; y++) {
    const tail = Number(ends[2 * x + 1]),
      head = Number(ends[2 * y]);
    if (tail + 3 + head > 10) continue;
    for (let k = 0; k < 3; k++) {
      if (
        tail + k >= 2 &&
        tail + k <= 10 &&
        head + 2 - k >= 2 &&
        head + 2 - k <= 10
      )
        flexible[x * 256 + y] = 1;
    }
  }

// Precompute complete groups of 12 known CIRC slots within each 32-sector
// window. No inference across the missing parity, headers or window edges.
function pairs(phase: number) {
  const words = [0, 4, 8, 1, 5, 9, 2, 6, 10, 3, 7, 11];
  const slots = new Int32Array((32 * 98 + 109) * 24).fill(-1);
  for (let i = 0; i < 65536; i++) {
    const n = (i % 2048) + 16 + phase * 4;
    const slot = 2 * words.indexOf(Math.floor((n % 24) / 2)) + 1 - (n % 2);
    const frame =
      Math.floor(i / 2048) * 98 +
      Math.floor(n / 24) +
      (slot < 12 ? 2 : 0) +
      4 * (slot < 12 ? slot : slot + 4) +
      (1 - (slot % 2));
    slots[frame * 24 + slot] = i;
  }
  const joins = [];
  for (let i = 109 * 24; i < 32 * 98 * 24; i += 12) {
    if (slots.subarray(i, i + 12).includes(-1)) continue;
    for (let j = i; j < i + 11; j++) joins.push(slots[j], slots[j + 1]);
  }
  return Uint16Array.from(joins);
}
let indexes: Uint16Array[] | undefined;
export function auditCluster(
  data: Uint8Array,
  scratch = new Uint8Array(65536),
) {
  if (data.length !== 65536) throw Error("Expected 32 CD sectors");
  let repeated = true;
  for (let i = 0; i < data.length; i += 2048) {
    unmaskCdSector(data.subarray(i, i + 2048), scratch.subarray(i, i + 2048));
    if (i && repeated)
      for (let j = 0; j < 2048; j++)
        if (data[i + j] !== data[j]) {
          repeated = false;
          break;
        }
  }
  // Blank filesystem padding also repeats. It becomes ordinary scrambled
  // data, unlike sectors deliberately forced to a dominant symbol.
  if (repeated) {
    const histogram = new Uint16Array(256);
    for (let i = 0; i < 2048; i++) histogram[scratch[i]]++;
    repeated = histogram.some((count) => count > 512);
  }
  indexes ??= Array.from({ length: 6 }, (_, i) => pairs(i));
  let minimum = 1;
  for (const idx of indexes) {
    let n = 0;
    for (let j = 0; j < idx.length; j += 2)
      n += flexible[scratch[idx[j]] * 256 + scratch[idx[j + 1]]];
    minimum = Math.min(minimum, (2 * n) / idx.length);
  }
  return { minimum, repeated };
}

export const controlHash =
  "331de8395a56d1bd8e5eb7182d04932db98ed15b0eb71764764060242e531fce";
// Screening policy, not a physical limit. The historical control and ordinary
// data score above 60%, both failing images have sustained bands below 10%.
export function auditCd(file: string, control = false) {
  if (!lstatSync(file).isFile()) throw Error("Expected a regular ISO file");
  const fd = openSync(file, "r");
  try {
    const stat = fstatSync(fd);
    if (
      !stat.isFile() ||
      stat.size % 65536 ||
      stat.size < 131072 ||
      stat.size > CD_CLUSTERS * 65536
    )
      throw Error("Expected a cluster-aligned Mode 1 CD ISO");
    const sha = createHash("sha256"),
      buf = Buffer.alloc(65536),
      scratch = new Uint8Array(65536);
    let minimum = 1,
      worstLba = 32,
      repeatedClusters = 0,
      constrainedClusters = 0;
    const regions: { firstLba: number; lastLba: number }[] = [];
    for (let lba = 0; lba < stat.size / 2048; lba += 32) {
      if (readSync(fd, buf, 0, buf.length, lba * 2048) !== buf.length)
        throw Error("Short ISO read");
      sha.update(buf);
      if (!lba) {
        const p = buf.subarray(32768);
        if (
          p[0] !== 1 ||
          p.toString("ascii", 1, 6) !== "CD001" ||
          p[6] !== 1 ||
          p.readUInt32LE(80) !== stat.size / 2048 ||
          p.readUInt32BE(84) !== stat.size / 2048 ||
          p.readUInt16LE(128) !== 2048 ||
          p.readUInt16BE(130) !== 2048
        )
          throw Error("Invalid CD image descriptor");
        continue;
      }
      const result = auditCluster(buf, scratch);
      if (result.minimum < minimum) {
        minimum = result.minimum;
        worstLba = lba;
      }
      if (result.repeated) repeatedClusters++;
      if (result.minimum < 0.4) constrainedClusters++;
      if (result.repeated || result.minimum < 0.4) {
        const prev = regions.at(-1);
        if (prev && prev.lastLba + 1 === lba) prev.lastLba += 32;
        else regions.push({ firstLba: lba, lastLba: lba + 31 });
      }
    }
    const sha256 = sha.digest("hex");
    if (control && sha256 !== controlHash)
      throw Error("Expected the exact verified Probe 1B control");
    return {
      sha256,
      bytes: stat.size,
      control: sha256 === controlHash,
      minimum,
      worstLba,
      repeatedClusters,
      constrainedClusters,
      regions: regions.slice(0, 20),
      regionCount: regions.length,
      passed: regions.length === 0,
    };
  } finally {
    closeSync(fd);
  }
}

// Compare a regular file captured separately. Never open a device path here.
export function compareCdReadback(image: string, readback: string) {
  const first = lstatSync(image),
    second = lstatSync(readback);
  if (
    !first.isFile() ||
    !second.isFile() ||
    (first.dev === second.dev && first.ino === second.ino) ||
    first.size !== second.size ||
    first.size % 2048 ||
    first.size === 0 ||
    first.size > CD_CLUSTERS * 65536
  )
    throw Error("Expected separate complete regular files");
  const a = Buffer.alloc(65536),
    b = Buffer.alloc(65536);
  const fd = openSync(image, "r");
  try {
    const other = openSync(readback, "r");
    try {
      for (let offset = 0; offset < first.size; offset += a.length) {
        const n = Math.min(a.length, first.size - offset);
        if (
          readSync(fd, a, 0, n, offset) !== n ||
          readSync(other, b, 0, n, offset) !== n
        )
          throw Error("Short read during comparison");
        if (!a.equals(b)) {
          const index = a.findIndex((v, i) => v !== b[i]);
          throw Error(
            "Data mismatch at LBA " + Math.floor((offset + index) / 2048),
          );
        }
      }
      return first.size;
    } finally {
      closeSync(other);
    }
  } finally {
    closeSync(fd);
  }
}

export function cdAuditCommand(flags: Flags) {
  if (
    typeof flags.input !== "string" ||
    Object.keys(flags).some(
      (k) => k !== "input" && k !== "control" && k !== "readback",
    ) ||
    (flags.readback !== undefined && typeof flags.readback !== "string") ||
    (flags.control !== undefined && flags.control !== true)
  )
    throw Error(
      "Use cd-audit --input FILE.iso [--control] [--readback FILE.iso]",
    );
  const report = auditCd(flags.input, flags.control === true);
  const comparedBytes =
    typeof flags.readback === "string"
      ? compareCdReadback(flags.input, flags.readback)
      : undefined;
  console.log(JSON.stringify({ ...report, comparedBytes }, null, 2));
  if (!report.passed) process.exitCode = 1;
}
