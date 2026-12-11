import { describe, expect, it } from "vitest";
import { applyScrambler, buildDataFrame } from "./channel";
import { decodeUcs2, JOLIET_MAX_NAME, readPathTable } from "./isoFs";
import {
  autoFitClusters,
  buildIsoImage,
  generateIsoClusters,
  generateIsoClustersAsync,
  MAX_EXTENT_BYTES,
  mediaFromBytes,
  parseIso,
  planIso,
  type MediaFileInput,
} from "./isoWriter";
import { projectMultiviewField, starMesh } from "./multiview";
import { CLUSTERS_PER_LAYER, FIRST_LAYER0_PSN } from "./params";

const date = new Date(Date.UTC(2026, 11, 8, 12, 0, 0));
const field = projectMultiviewField(starMesh(), { views: 8, radialBins: 32, angularBins: 128 });

function rand(n: number, seed: number): Uint8Array {
  const out = new Uint8Array(n);
  let x = seed >>> 0 || 1;
  for (let i = 0; i < n; i++) {
    x ^= x << 13;
    x ^= x >>> 17;
    x ^= x << 5;
    out[i] = x & 0xff;
  }
  return out;
}

function onDisc(image: Uint8Array, lba: number) {
  const payload = image.subarray(lba * 2048, (lba + 1) * 2048);
  return applyScrambler(buildDataFrame(payload), FIRST_LAYER0_PSN + lba).subarray(0, 2048);
}

const fixture = () => {
  const files: Record<string, Uint8Array> = {
    "BDMV/index.bdmv": rand(1000, 1),
    "BDMV/STREAM/00000.m2ts": rand(3 * 65536 + 77, 2),
    "Bad Apple (Test) 星.txt": new TextEncoder().encode("bad apple ✓\n"),
    "bad apple (test) two.txt": rand(5, 3),
    "dir with space/Ünïcode Fïle.mkv": rand(4096, 4),
    "clip.bin": rand(150_000, 5),
    "empty.dat": new Uint8Array(0),
  };
  return { files, media: Object.entries(files).map(([p, b]) => mediaFromBytes(p, b, date)) };
};

describe("hybrid media plan", () => {
  const { media } = fixture();

  it.each(["inner", "outer"] as const)("places cluster-aligned bands (%s)", (mediaPosition) => {
    const plan = planIso({ mode: "hologram", clusters: 32, media, mediaPosition });
    const { metadataClusters: meta, mediaRegion, hologramRegion } = plan;
    expect(meta).toBe(Math.ceil(plan.metadataRegion.clusterCount));
    expect(mediaRegion).toBeDefined();
    const mr = mediaRegion!;
    expect(mr.clusterCount).toBe(Math.ceil(plan.mediaFiles.reduce((s, f) => s + f.sectors, 0) / 32));
    expect(meta + mr.clusterCount + hologramRegion.clusterCount).toBe(32);
    if (mediaPosition === "inner") {
      expect(mr.firstCluster).toBe(meta);
      expect(hologramRegion.firstCluster).toBe(meta + mr.clusterCount);
      expect(hologramRegion.rStartMm).toBeCloseTo(mr.rEndMm, 9);
    } else {
      expect(hologramRegion.firstCluster).toBe(meta);
      expect(mr.firstCluster).toBe(32 - mr.clusterCount);
      expect(mr.rStartMm).toBeCloseTo(hologramRegion.rEndMm, 9);
      expect(mr.rEndMm).toBeCloseTo(plan.coveredRadiusMm[1], 9);
    }
    expect(mr.firstLba).toBe(mr.firstCluster * 32);
    expect(mr.psnStart).toBe(FIRST_LAYER0_PSN + mr.firstLba);
    for (const f of plan.mediaFiles) {
      expect(f.lba).toBeGreaterThanOrEqual(mr.firstLba);
      expect(f.lba + f.sectors).toBeLessThanOrEqual(mr.firstLba + mr.clusterCount * 32);
    }
    expect(plan.files).toEqual([]);
    expect(plan.mediaBytes).toBe(media.reduce((s, m) => s + m.sizeBytes, 0));
  });

  it("auto-fits metadata + media + a generous hologram band", () => {
    const n = autoFitClusters(media);
    const plan = planIso({ mode: "hologram", clusters: n, media });
    expect(plan.hologramRegion.clusterCount).toBeGreaterThanOrEqual(2048);
    expect(autoFitClusters([])).toBe(64);
  });

  it("throws descriptive capacity errors", () => {
    expect(() => planIso({ mode: "hologram", clusters: 4, media })).toThrow(/use at least \d+ clusters/);
    const huge: MediaFileInput = { path: "huge.mkv", sizeBytes: 26e9, readSlice: () => new Uint8Array(0) };
    expect(() => planIso({ mode: "hologram", clusters: CLUSTERS_PER_LAYER, media: [huge] })).toThrow(/single-layer BD-R/);
    expect(() => autoFitClusters([huge])).toThrow(/single-layer BD-R/);
  });

  it("rejects unsafe or conflicting paths", () => {
    const b = new Uint8Array(1);
    expect(() => planIso({ mode: "hologram", clusters: 8, media: [mediaFromBytes("a/../b", b)] })).toThrow(/not allowed/);
    expect(() => planIso({ mode: "hologram", clusters: 8, media: [mediaFromBytes("a//b", b)] })).toThrow(/empty path segment/);
    expect(() => planIso({ mode: "hologram", clusters: 8, media: [mediaFromBytes("///", b)] })).toThrow(/empty/);
    expect(() => planIso({ mode: "hologram", clusters: 8, media: [mediaFromBytes("/x/y/", b), mediaFromBytes("x/y", b)] })).toThrow(/duplicate/);
    expect(() => planIso({ mode: "hologram", clusters: 8, media: [mediaFromBytes("x", b), mediaFromBytes("x/y", b)] })).toThrow(/both a file and a folder/);
  });
});

describe.each(["inner", "outer"] as const)("hybrid media image (%s)", (mediaPosition) => {
  const { files, media } = fixture();
  const clusters = 16;
  const image = buildIsoImage({ mode: "hologram", clusters, field, createdAt: date, media, mediaPosition, volumeId: "Holo Media ✦" });
  const plan = planIso({ mode: "hologram", clusters, media, mediaPosition, createdAt: date, volumeId: "Holo Media ✦" });

  it("writes PVD, Joliet SVD (%/E) and terminator spanning the whole disc", () => {
    expect(image[16 * 2048]).toBe(1);
    expect(image[17 * 2048]).toBe(2);
    expect(Array.from(image.subarray(17 * 2048 + 88, 17 * 2048 + 91))).toEqual([0x25, 0x2f, 0x45]);
    expect(decodeUcs2(image.subarray(17 * 2048 + 8, 17 * 2048 + 40)).trimEnd()).toBe("MACOS");
    expect(image[18 * 2048]).toBe(255);
    const iso = parseIso(image);
    expect(iso.volumeSpaceSize).toBe(clusters * 32);
    expect(iso.volumeId).toBe("HOLO_MEDIA__");
    expect(iso.jolietVolumeId).toBe("Holo Media ✦");
  });

  it("lists only real media with exact Joliet names and unique 8.3 primary names", () => {
    const iso = parseIso(image);
    expect(iso.jolietFiles!.map((f) => f.path).sort()).toEqual(Object.keys(files).sort());
    expect(iso.files.some((f) => f.name.includes("HOLO0000"))).toBe(false);
    for (const f of iso.jolietFiles!) expect(f.size).toBe(files[f.path].length);
    const names = iso.files.map((f) => f.name);
    expect(new Set(names).size).toBe(names.length);
    for (const n of names) expect(n).toMatch(/^([A-Z0-9_]{1,8}\/)*[A-Z0-9_]{1,8}\.[A-Z0-9_]{0,3};1$/);
    expect(names).toContain("BAD_APPL.TXT;1");
    expect(names).toContain("BAD_AP_1.TXT;1");
    expect(names).toContain("BDMV/STREAM/00000.M2T;1");
  });

  it("emits matching L/M path tables with ECMA-119 parent numbers", () => {
    for (const [lba, joliet] of [[16, false], [17, true]] as const) {
      const vd = image.subarray(lba * 2048, (lba + 1) * 2048);
      const dv = new DataView(vd.buffer, vd.byteOffset);
      const size = dv.getUint32(132, true);
      const l = readPathTable(image, dv.getUint32(140, true), size, true, joliet);
      const m = readPathTable(image, dv.getUint32(148, false), size, false, joliet);
      expect(m).toEqual(l);
      const names = l.map((e) => e.name);
      expect(names).toEqual(joliet ? ["", "BDMV", "dir with space", "STREAM"] : ["", "BDMV", "DIR_WITH", "STREAM"]);
      expect(l.map((e) => e.parent)).toEqual([1, 1, 1, 2]);
      expect(l[0].lba).toBe(dv.getUint32(156 + 2, true));
    }
  });

  it("reads every media file back byte-exact with zero padding", () => {
    for (const f of plan.mediaFiles) {
      const src = files[f.path];
      expect(Buffer.from(image.subarray(f.lba * 2048, f.lba * 2048 + src.length)).equals(Buffer.from(src))).toBe(true);
      const pad = image.subarray(f.lba * 2048 + src.length, (f.lba + f.sectors) * 2048);
      expect(pad.every((b) => b === 0)).toBe(true);
    }
  });

  it("keeps hologram-band sectors scrambler-inverted carrier / dark-field patterns", () => {
    const allowed = new Set([...field.cell.carrier.bytes, ...field.cell.filler.bytes]);
    const h = plan.hologramRegion;
    let carrier = 0;
    for (let lba = h.firstLba; lba < h.firstLba + h.clusterCount * 32; lba += 5) {
      for (const b of onDisc(image, lba)) {
        expect(allowed.has(b)).toBe(true);
        if (field.cell.carrier.bytes.includes(b)) carrier++;
      }
    }
    expect(carrier).toBeGreaterThan(0);
  });

  it("streams identical clusters through the async generator", async () => {
    const asyncMedia = media.map((m) => ({ ...m, readSlice: async (o: number, l: number) => m.readSlice(o, l) as Uint8Array }));
    const kinds = new Set<string>();
    let i = 0;
    for await (const chunk of generateIsoClustersAsync({ mode: "hologram", clusters, field, createdAt: date, media: asyncMedia, mediaPosition, volumeId: "Holo Media ✦" })) {
      expect(chunk.clusterIndex).toBe(i);
      expect(chunk.lba).toBe(i * 32);
      expect(chunk.psn).toBe(FIRST_LAYER0_PSN + i * 32);
      kinds.add(chunk.kind);
      expect(Buffer.from(chunk.bytes).equals(Buffer.from(image.subarray(i * 65536, (i + 1) * 65536)))).toBe(true);
      i++;
    }
    expect(i).toBe(clusters);
    expect([...kinds].sort()).toEqual(["hologram", "media", "metadata"]);
    expect(() => [...generateIsoClusters({ mode: "hologram", clusters, field, media: asyncMedia, mediaPosition })]).toThrow(/generateIsoClustersAsync/);
  });
});

describe("large directories and files", () => {
  it("spreads >60 entries over multiple sectors without straddling records", () => {
    const media = Array.from({ length: 140 }, (_, i) => mediaFromBytes(`Season 01/Episode ${String(i).padStart(3, "0")} — A Rather Long Title.mkv`, Uint8Array.of(i)));
    const plan = planIso({ mode: "calibration", clusters: 64, media });
    const image = buildIsoImage({ mode: "calibration", clusters: 64, media, createdAt: date });
    const iso = parseIso(image);
    expect(iso.jolietFiles).toHaveLength(140);
    expect(new Set(iso.files.map((f) => f.name)).size).toBe(140);
    for (const f of plan.mediaFiles) expect(image[f.lba * 2048]).toBe(Number(f.path.match(/(\d{3}) —/)![1]));
    // Inspect the Joliet sub-directory extent byte-by-byte.
    const jl = parseIso(image).jolietRootLba!;
    const root = image.subarray(jl * 2048, jl * 2048 + 2048);
    const sub = root.subarray(68);
    const dv = new DataView(sub.buffer, sub.byteOffset);
    const lba = dv.getUint32(2, true);
    const size = dv.getUint32(10, true);
    expect(size / 2048).toBeGreaterThan(2);
    const dir = image.subarray(lba * 2048, lba * 2048 + size);
    let records = 0;
    for (let s = 0; s < size / 2048; s++) {
      let o = 0;
      while (o < 2048 && dir[s * 2048 + o] > 0) {
        expect(o + dir[s * 2048 + o]).toBeLessThanOrEqual(2048);
        o += dir[s * 2048 + o];
        records++;
      }
      expect(dir.subarray(s * 2048 + o, (s + 1) * 2048).every((b) => b === 0)).toBe(true);
    }
    expect(records).toBe(142);
  });

  it("writes multi-extent (flag 0x80) records for files above 4 GiB", () => {
    const size = 5 * 2 ** 30 + 123;
    const big: MediaFileInput = { path: "Movies/4K Feature.m2ts", sizeBytes: size, readSlice: (_o, l) => new Uint8Array(l) };
    const plan = planIso({ mode: "calibration", clusters: 90_000, media: [big] });
    expect(plan.mediaRegion!.clusterCount).toBe(Math.ceil(Math.ceil(size / 2048) / 32));
    // Only materialise the metadata clusters — the generator is lazy.
    const head = new Uint8Array(plan.metadataClusters * 65536);
    for (const chunk of generateIsoClusters({ mode: "calibration", clusters: 90_000, media: [big], createdAt: date })) {
      if (chunk.kind !== "metadata") break;
      head.set(chunk.bytes, chunk.clusterIndex * 65536);
    }
    const iso = parseIso(head);
    expect(iso.jolietFiles).toEqual([{ path: "Movies/4K Feature.m2ts", lba: plan.mediaFiles[0].lba, size }]);
    expect(iso.files).toEqual([{ name: "MOVIES/4K_FEATU.M2T;1", lba: plan.mediaFiles[0].lba, size }]);
    for (const vd of [16, 17]) {
      const v = new DataView(head.buffer, vd * 2048);
      const rootLba = v.getUint32(156 + 2, true);
      const root = head.subarray(rootLba * 2048, rootLba * 2048 + 2048);
      const moviesLba = new DataView(root.buffer, root.byteOffset + 68).getUint32(2, true);
      const dir = head.subarray(moviesLba * 2048, moviesLba * 2048 + 2048);
      const recs: { flags: number; lba: number; size: number }[] = [];
      for (let o = 68; dir[o] > 0; o += dir[o]) {
        const d = new DataView(dir.buffer, dir.byteOffset + o);
        recs.push({ flags: dir[o + 25], lba: d.getUint32(2, true), size: d.getUint32(10, true) });
        expect(d.getUint32(6, false)).toBe(d.getUint32(2, true));
      }
      expect(recs).toEqual([
        { flags: 0x80, lba: plan.mediaFiles[0].lba, size: MAX_EXTENT_BYTES },
        { flags: 0, lba: plan.mediaFiles[0].lba + MAX_EXTENT_BYTES / 2048, size: size - MAX_EXTENT_BYTES },
      ]);
    }
  });

  it("normalises Joliet names to NFC, caps at 64 UTF-16 units incl. ;1 without splitting surrogates, and handles standalone 0-byte files", () => {
    const nfdName = "Cafe\u0301.txt";
    const emojiTail = `${"a".repeat(57)}😀😀😀.txt`;
    const media = [
      mediaFromBytes(nfdName, Uint8Array.of(1), date),
      mediaFromBytes(emojiTail, Uint8Array.of(2), date),
    ];
    const image = buildIsoImage({ mode: "calibration", clusters: 8, media, createdAt: date });
    const iso = parseIso(image);
    expect(iso.jolietFiles).toHaveLength(2);
    const paths = iso.jolietFiles!.map((f) => f.path);
    expect(paths).toContain("Café.txt");
    const clipped = paths.find((p) => p !== "Café.txt")!;
    // 64 UTF-16 units max including `;1` -> <= 62 units for the base+ext name.
    expect(clipped.length).toBeLessThanOrEqual(JOLIET_MAX_NAME - 2);
    // Must not contain any lone lead or trail surrogate.
    for (let i = 0; i < clipped.length; i++) {
      const c = clipped.charCodeAt(i);
      if (c >= 0xd800 && c <= 0xdbff) {
        const next = clipped.charCodeAt(i + 1);
        expect(next).toBeGreaterThanOrEqual(0xdc00);
        expect(next).toBeLessThanOrEqual(0xdfff);
        i++;
      } else {
        expect(c < 0xdc00 || c > 0xdfff).toBe(true);
      }
    }

    // Standalone 0-byte file in both inner and outer media positions gets a valid media sector.
    for (const mediaPosition of ["inner", "outer"] as const) {
      const emptyOnly = [mediaFromBytes("empty.dat", new Uint8Array(0), date)];
      const plan = planIso({ mode: "calibration", clusters: 8, media: emptyOnly, mediaPosition });
      expect(plan.mediaRegion!.clusterCount).toBe(1);
      expect(plan.mediaRegion!.psnEnd).toBeGreaterThanOrEqual(plan.mediaRegion!.psnStart);
      expect(plan.mediaFiles[0].sectors).toBe(1);
      expect(plan.mediaFiles[0].lba).toBe(plan.mediaRegion!.firstLba);
      const emptyImg = buildIsoImage({ mode: "calibration", clusters: 8, media: emptyOnly, mediaPosition, createdAt: date });
      const parsed = parseIso(emptyImg);
      expect(parsed.jolietFiles).toEqual([{ path: "empty.dat", lba: plan.mediaFiles[0].lba, size: 0 }]);
    }
  });
});
