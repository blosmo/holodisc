import { describe, expect, it } from "vitest";
import {
  analyzeBytePattern,
  applyScrambler,
  buildDataFrame,
  bytesToBits,
  checkRll17,
  clusterKeystream,
  computeBluRayEdc,
  computeBluRayEdcBitwise,
  demodulate17PP,
  insertDcControl,
  invertSectorScrambler,
  modulate17PP,
  modulate17PPDetailed,
  parseHexBytes,
  PP17_TABLE,
  PRESET_BYTE_PATTERNS,
  scramblerKeystream,
  scramblerKeystreamBitwise,
  scramblerSeed,
  scramblerStep,
  sectorKeystream,
  synthesizeWaveform,
  verifyInvertedSector,
} from "./channel";
import { FIRST_LAYER0_PSN } from "./params";

function rng(seed: number) {
  let s = seed >>> 0;
  return () => {
    s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
    return s / 2 ** 32;
  };
}

const bits = (s: string) => s.split("").map(Number);
const str = (a: ArrayLike<number>) => Array.from(a).join("");

describe("EDC", () => {
  it("matches the bit-serial CRC-32 (poly 0x80000011)", () => {
    const r = rng(1);
    const data = Uint8Array.from({ length: 2048 }, () => Math.floor(r() * 256));
    const edc = computeBluRayEdc(data);
    const v = computeBluRayEdcBitwise(data);
    expect(Array.from(edc)).toEqual([v >>> 24, (v >>> 16) & 255, (v >>> 8) & 255, v & 255]);
  });

  it("is zero for zero data and linear over XOR", () => {
    expect(Array.from(computeBluRayEdc(new Uint8Array(2048)))).toEqual([0, 0, 0, 0]);
    const a = Uint8Array.from({ length: 2048 }, (_, i) => i * 7);
    const b = Uint8Array.from({ length: 2048 }, (_, i) => i * 13 + 1);
    const x = a.map((v, i) => v ^ b[i]);
    const ea = computeBluRayEdc(a);
    const eb = computeBluRayEdc(b);
    expect(Array.from(computeBluRayEdc(x))).toEqual(Array.from(ea).map((v, i) => v ^ eb[i]));
  });

  it("detects a single flipped bit", () => {
    const d = new Uint8Array(2048).fill(0x5a);
    const before = computeBluRayEdc(d);
    d[1000] ^= 0x10;
    expect(Array.from(computeBluRayEdc(d))).not.toEqual(Array.from(before));
  });
});

describe("scrambler", () => {
  it("implements the specified 16-bit LFSR", () => {
    expect(scramblerSeed(FIRST_LAYER0_PSN)).toBe(0x8000 | ((FIRST_LAYER0_PSN >> 5) & 0x7fff));
    const s = 0x8001;
    const fb = ((s >> 15) ^ (s >> 14) ^ (s >> 12) ^ (s >> 3)) & 1;
    expect(scramblerStep(s)).toBe(((s << 1) | fb) & 0xffff);
  });

  it("table keystream equals the bit-serial reference and repeats per frame in a cluster", () => {
    for (const psn of [FIRST_LAYER0_PSN, FIRST_LAYER0_PSN + 1, FIRST_LAYER0_PSN + 31, FIRST_LAYER0_PSN + 32 * 777 + 5]) {
      expect(str(scramblerKeystream(psn, 2052))).toBe(str(scramblerKeystreamBitwise(psn, 2052)));
      expect(str(sectorKeystream(psn))).toBe(str(scramblerKeystreamBitwise(psn, 2052)));
    }
    const clusterKey = clusterKeystream(FIRST_LAYER0_PSN);
    const frameKey = sectorKeystream(FIRST_LAYER0_PSN);
    expect(clusterKey.length).toBe(2052 * 32);
    expect(str(clusterKey.subarray(0, 2052))).toBe(str(frameKey));
    expect(str(clusterKey.subarray(2052, 4104))).toBe(str(frameKey));
    expect(str(clusterKey.subarray(31 * 2052, 32 * 2052))).toBe(str(frameKey));
  });

  it("is an involution, resets per frame within a cluster, and differs between clusters", () => {
    const frame = buildDataFrame(new Uint8Array(2048).fill(0x33));
    const psn = FIRST_LAYER0_PSN + 42;
    expect(str(applyScrambler(applyScrambler(frame, psn), psn))).toBe(str(frame));
    // ISO/IEC 30190 §13.4 resets the LFSR at byte 0 of every data frame in a cluster.
    expect(str(scramblerKeystream(psn, 2052))).toBe(str(scramblerKeystream(psn + 1, 2052)));
    expect(str(scramblerKeystream(psn, 64))).not.toBe(str(scramblerKeystream(psn + 32, 64)));
  });

  it("inverts so the burner reproduces the target Q pattern verbatim", () => {
    for (const pattern of PRESET_BYTE_PATTERNS) {
      const target = Uint8Array.from({ length: 2048 }, (_, i) => pattern.bytes[i % pattern.bytes.length]);
      const psn = FIRST_LAYER0_PSN + 1234;
      const payload = invertSectorScrambler(target, psn);
      const check = verifyInvertedSector(payload, target, psn);
      expect(check.ok).toBe(true);
      expect(str(check.scrambled.subarray(0, 2048))).toBe(str(target));
      expect(str(check.edc)).toBe(str(computeBluRayEdc(payload)));
    }
  });

  it("rejects wrong-size targets and flags tampered payloads", () => {
    expect(() => invertSectorScrambler(new Uint8Array(10), FIRST_LAYER0_PSN)).toThrow(RangeError);
    const target = new Uint8Array(2048).fill(0xaa);
    const payload = invertSectorScrambler(target, FIRST_LAYER0_PSN);
    payload[0] ^= 1;
    expect(verifyInvertedSector(payload, target, FIRST_LAYER0_PSN).ok).toBe(false);
  });
});

describe("17PP modulation", () => {
  it("encodes every table word", () => {
    expect(str(modulate17PP(bits("10")))).toBe("001");
    expect(str(modulate17PP(bits("01")))).toBe("010");
    expect(str(modulate17PP(bits("11")))).toBe("101");
    expect(str(modulate17PP(bits("1011")))).toBe("001000");
    expect(str(modulate17PP(bits("0001")))).toBe("000100");
    expect(str(modulate17PP(bits("0010")))).toBe("010000");
    expect(str(modulate17PP(bits("0011")))).toBe("010100");
    expect(str(modulate17PP(bits("00000001")))).toBe("010100000010");
    expect(str(modulate17PP(bits("000001")))).toBe("010100100");
    expect(str(modulate17PP(bits("00001001")))).toBe("000100000010");
    expect(str(modulate17PP(bits("000011")))).toBe("000100100");
    expect(str(modulate17PP(bits("00000000")))).toBe("010100100100");
    expect(str(modulate17PP(bits("00001000")))).toBe("000100100100");
    expect(Object.keys(PP17_TABLE)).toHaveLength(12);
  });

  it("applies the RMTR substitution after 010 when k stays ≤ 7", () => {
    const r = modulate17PPDetailed(bits("01" + "110111" + "01"));
    expect(str(r.channelBits)).toBe("010" + "001000000" + "010");
    expect(r.rmtrSubstitutions).toBe(1);
    expect(checkRll17(r.channelBits).ok).toBe(true);
    // Followed by 10 → 001 would make 8 zeros: substitution is skipped.
    const guarded = modulate17PPDetailed(bits("01" + "110111" + "10"));
    expect(guarded.rmtrSubstitutions).toBe(0);
    expect(checkRll17(guarded.channelBits).ok).toBe(true);
  });

  it("terminates streams ending inside a zero-prefixed word", () => {
    expect(str(modulate17PP(bits("1000")))).toBe("001010");
    expect(modulate17PPDetailed(bits("100000")).terminated).toBe(true);
    expect(modulate17PP(bits("1")).length).toBe(3);
  });

  it("strictly satisfies RLL(1,7) and round-trips on random data", () => {
    const r = rng(7);
    for (let t = 0; t < 400; t++) {
      const n = 2 * (8 + Math.floor(r() * 400));
      const data = Array.from({ length: n }, () => (r() < 0.5 ? 1 : 0));
      const ch = modulate17PP(data);
      expect(ch.length).toBe((n * 3) / 2);
      const rll = checkRll17(ch);
      expect(rll.ok).toBe(true);
      expect(str(demodulate17PP(ch, n - 8))).toBe(str(data.slice(0, n - 8)));
    }
  });

  it("strictly satisfies RLL(1,7) on adversarial zero/one runs", () => {
    for (const s of ["0".repeat(200), "1".repeat(200), "110111".repeat(40), "00001000".repeat(30), "000010".repeat(40)]) {
      expect(checkRll17(modulate17PP(bits(s))).ok).toBe(true);
    }
  });
});

describe("DC control and waveform", () => {
  it("inserts 28 DC bits per 1240-bit frame", () => {
    const payload = new Uint8Array(1240 * 2).fill(1);
    const { dataBits, dcBits } = insertDcControl(payload);
    expect(dcBits).toHaveLength(56);
    expect(dataBits.length).toBe(1268 * 2);
  });

  it("DC control lowers the running digital sum", () => {
    const raw = bytesToBits(new Uint8Array(310).fill(0x44));
    const plain = synthesizeWaveform(modulate17PP(raw));
    const controlled = synthesizeWaveform(modulate17PP(insertDcControl(raw).dataBits));
    expect(Math.abs(controlled.dsv)).toBeLessThanOrEqual(Math.abs(plain.dsv));
  });

  it("synthesizes NRZI levels and run-length histograms", () => {
    const w = synthesizeWaveform(Uint8Array.from(bits("001001001001")));
    expect(Array.from(w.levels)).toEqual(bits("001110001110"));
    expect(w.runLengths).toEqual([3, 3, 3]);
    expect(w.histogram.counts[3]).toBe(3);
    expect(w.transitionDensity).toBeCloseTo(4 / 12);
    expect(w.dominantPeriodUm).toBeCloseTo(0.447, 3);
  });

  it("models the verified Q carriers", () => {
    const pure = (bytes: number[]) => analyzeBytePattern(bytes, { frames: 1, dcControl: false }).waveform;
    expect(pure([0xaa]).histogram.counts[3]).toBe(pure([0xaa]).histogram.total);
    expect(pure([0x11]).transitionDensity).toBeCloseTo(1 / 6, 3);
    expect(pure([0x11]).dominantRun).toBe(6);
    const mixed = pure([0x77, 0x9d, 0xe7, 0x79, 0xde]);
    expect(mixed.transitionDensity).toBeCloseTo(0.4667, 3);
    expect(mixed.histogram.counts[2] / mixed.histogram.counts[3]).toBeCloseTo(6, 0);
    for (const p of PRESET_BYTE_PATTERNS) {
      const a = analyzeBytePattern(p.bytes, { frames: 2 });
      expect(a.waveform.rllOk).toBe(true);
      expect(checkRll17(a.waveform.channelBits).ok).toBe(true);
      expect(p.referenceDensity).toBeGreaterThan(0.1);
    }
  });

  it("parses hex byte strings", () => {
    expect(parseHexBytes("0xAA")).toEqual([0xaa]);
    expect(parseHexBytes("0B72")).toEqual([0x0b, 0x72]);
    expect(parseHexBytes("77 9D E7 79 DE")).toEqual([0x77, 0x9d, 0xe7, 0x79, 0xde]);
    expect(() => parseHexBytes("ABC")).toThrow();
    expect(() => parseHexBytes("")).toThrow();
  });
});
