import { createHash } from "node:crypto";
import { mkdtempSync, writeFileSync, rmSync, linkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { expect, test } from "vitest";
import { compareCdReadback, auditCluster } from "./cdAudit";
import { balanceCdSector, writeCdPayload } from "../core/optical/cd";

function block(value: number, balanced = false) {
  const data = new Uint8Array(65536);
  const target = new Uint8Array(3244).fill(value);
  for (let s = 0; s < 32; s++)
    writeCdPayload(target, s, data, 0, balanced ? 117888 : undefined);
  return data;
}

test("detects both failed symbol pools and repeated sectors", () => {
  for (const value of [0x0d, 0xa8])
    expect(auditCluster(block(value)).minimum).toBeLessThan(0.1);
  expect(auditCluster(block(0x39)).repeated).toBe(true);
  expect(auditCluster(new Uint8Array(65536)).repeated).toBe(false);
  expect(() => auditCluster(new Uint8Array(65535))).toThrow();
});
test("balanced CD retains seven of eight symbols and leaves joining choices", () => {
  for (const value of [0x39, 0x47]) {
    const data = block(value, true),
      raw = block(value);
    const check = auditCluster(data);
    expect(check.repeated).toBe(false);
    expect(check.minimum).toBeGreaterThan(0.85);
    let changed = 0;
    for (let i = 0; i < data.length; i++) if (data[i] !== raw[i]) changed++;
    expect(changed).toBeGreaterThan(8000);
    expect(changed).toBeLessThanOrEqual(8192);
  }
});

test("relief output matches the Swift reference at a prior disconnect", () => {
  const sector = new Uint8Array(2048);
  balanceCdSector(117888, sector);
  expect(createHash("sha256").update(sector).digest("hex")).toBe(
    "476c942bd9fa1f45c8ea96c672ff64468fa75f9a9c88af4b5559e783f932b7eb",
  );
});
test("file readback rejects aliases, truncation and the first differing sector", () => {
  const dir = mkdtempSync(join(tmpdir(), "cd-compare-"));
  try {
    const a = join(dir, "input"),
      b = join(dir, "capture"),
      link = join(dir, "alias");
    const bytes = Buffer.alloc(65536 + 2048, 42);
    writeFileSync(a, bytes);
    linkSync(a, link);
    expect(() => compareCdReadback(a, link)).toThrow();
    writeFileSync(b, bytes.subarray(0, 65536));
    expect(() => compareCdReadback(a, b)).toThrow();
    writeFileSync(b, bytes);
    expect(compareCdReadback(a, b)).toBe(bytes.length);
    bytes[bytes.length - 1] ^= 1;
    writeFileSync(b, bytes);
    expect(() => compareCdReadback(a, b)).toThrow(/LBA 32/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
