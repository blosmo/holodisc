/**
 * ISO-9660 + Joliet (UCS-2 Level 3) filesystem builder for hybrid media discs.
 *
 * Sizes are computed first (they only depend on names and file sizes), LBAs
 * are assigned afterwards, and the descriptor/path-table/directory sectors are
 * serialised last. Directory records never straddle a 2048-byte sector; files
 * larger than `MAX_EXTENT_BYTES` are split into multi-extent records
 * (flag 0x80 on every extent except the last).
 */
import { BYTES_PER_SECTOR } from "./params";

/** Largest sector-aligned extent below the 32-bit ISO-9660 size field. */
export const MAX_EXTENT_BYTES = 0xffff_f800;
/** Joliet identifier limit (UTF-16 code units, including any `;1` version). */
export const JOLIET_MAX_NAME = 64;
export const JOLIET_ESCAPE = [0x25, 0x2f, 0x45] as const;

export const FS_PVD_LBA = 16;
export const FS_SVD_LBA = 17;
export const FS_TERMINATOR_LBA = 18;
export const FS_FIRST_TABLE_LBA = 19;

/* ---------------------------------------------------------- encoding --- */

export function both32(buf: Uint8Array, off: number, v: number): void {
  const dv = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
  dv.setUint32(off, v, true);
  dv.setUint32(off + 4, v, false);
}

export function both16(buf: Uint8Array, off: number, v: number): void {
  const dv = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
  dv.setUint16(off, v, true);
  dv.setUint16(off + 2, v, false);
}

export function writeText(buf: Uint8Array, off: number, len: number, text: string): void {
  for (let i = 0; i < len; i++) buf[off + i] = i < text.length ? text.charCodeAt(i) & 0x7f : 0x20;
}

/** UCS-2BE text padded with U+0020 (Joliet descriptor fields). */
export function writeUcs2(buf: Uint8Array, off: number, lenBytes: number, text: string): void {
  for (let i = 0; i + 1 < lenBytes; i += 2) {
    const c = i / 2 < text.length ? text.charCodeAt(i / 2) : 0x20;
    buf[off + i] = c >> 8;
    buf[off + i + 1] = c & 0xff;
  }
}

export function decDate(buf: Uint8Array, off: number, d: Date | null): void {
  if (!d) {
    writeText(buf, off, 16, "0000000000000000");
    buf[off + 16] = 0;
    return;
  }
  const p = (n: number, w = 2) => String(n).padStart(w, "0");
  writeText(
    buf,
    off,
    16,
    `${p(d.getUTCFullYear(), 4)}${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}${p(d.getUTCHours())}${p(d.getUTCMinutes())}${p(d.getUTCSeconds())}00`,
  );
  buf[off + 16] = 0;
}

export function dirDate(buf: Uint8Array, off: number, d: Date): void {
  const year = Math.min(255, Math.max(0, d.getUTCFullYear() - 1900));
  buf[off] = year;
  buf[off + 1] = d.getUTCMonth() + 1;
  buf[off + 2] = d.getUTCDate();
  buf[off + 3] = d.getUTCHours();
  buf[off + 4] = d.getUTCMinutes();
  buf[off + 5] = d.getUTCSeconds();
  buf[off + 6] = 0;
}

export function dirRecordLength(idLength: number): number {
  return 33 + idLength + (idLength % 2 === 0 ? 1 : 0);
}

export function dirRecord(id: Uint8Array, lba: number, size: number, flags: number, date: Date): Uint8Array {
  const len = dirRecordLength(id.length);
  const rec = new Uint8Array(len);
  rec[0] = len;
  both32(rec, 2, lba);
  both32(rec, 10, size);
  dirDate(rec, 18, date);
  rec[25] = flags;
  both16(rec, 28, 1);
  rec[32] = id.length;
  rec.set(id, 33);
  return rec;
}

const asciiBytes = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0) & 0x7f);

function ucs2Bytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length * 2);
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    out[i * 2] = c >> 8;
    out[i * 2 + 1] = c & 0xff;
  }
  return out;
}

export function decodeUcs2(bytes: Uint8Array): string {
  let s = "";
  for (let i = 0; i + 1 < bytes.length; i += 2) s += String.fromCharCode((bytes[i] << 8) | bytes[i + 1]);
  return s;
}

/* ------------------------------------------------------------- paths --- */

/** Normalise a POSIX media path into segments, rejecting unsafe input. */
export function normalizeMediaPath(path: string): string[] {
  if (typeof path !== "string") throw new TypeError("media path must be a string");
  const trimmed = path.replace(/^\/+/, "").replace(/\/+$/, "");
  if (!trimmed) throw new Error(`invalid media path "${path}": path is empty`);
  const segments = trimmed.split("/");
  for (const s of segments) {
    if (s === "") throw new Error(`invalid media path "${path}": empty path segment`);
    if (s === "." || s === "..") throw new Error(`invalid media path "${path}": "${s}" segments are not allowed`);
    // eslint-disable-next-line no-control-regex
    if (/[\u0000-\u001f\u007f]/.test(s)) throw new Error(`invalid media path "${path}": control characters are not allowed`);
  }
  return segments;
}

function splitExt(name: string): [string, string] {
  const dot = name.lastIndexOf(".");
  return dot > 0 ? [name.slice(0, dot), name.slice(dot + 1)] : [name, ""];
}

const dChars = (s: string) => s.toUpperCase().replace(/[^A-Z0-9_]/g, "_");

/** Uppercase 8.3 d-character identifier, de-duplicated against `taken`. */
function primaryIdentifier(name: string, isDir: boolean, taken: Set<string>): string {
  const [rawBase, rawExt] = isDir ? [name, ""] : splitExt(name);
  const base = dChars(rawBase).slice(0, 8) || "_";
  const ext = dChars(rawExt).slice(0, 3);
  const key = (b: string) => (isDir ? b : `${b}.${ext}`);
  let candidate = base;
  for (let n = 1; taken.has(key(candidate)); n++) {
    const suffix = `_${n}`;
    candidate = base.slice(0, 8 - suffix.length) + suffix;
    if (n > 99_999) throw new Error(`too many colliding ISO-9660 names for "${name}"`);
  }
  taken.add(key(candidate));
  return isDir ? candidate : `${candidate}.${ext};1`;
}

/** Truncate `s` to at most `maxUnits` UTF-16 code units without splitting a surrogate pair. */
function clipUtf16(s: string, maxUnits: number): string {
  const limit = Math.max(0, maxUnits);
  if (s.length <= limit) return s;
  let end = limit;
  if (end > 0) {
    const code = s.charCodeAt(end - 1);
    if (code >= 0xd800 && code <= 0xdbff) end--;
  }
  return s.slice(0, end);
}

/** Joliet identifier: NFC-normalised name minus forbidden characters, ≤ 64 UTF-16 units incl. `;1`. */
function jolietIdentifier(name: string, isDir: boolean, taken: Set<string>): string {
  const suffix = isDir ? "" : ";1";
  const limit = JOLIET_MAX_NAME - suffix.length;
  // eslint-disable-next-line no-control-regex
  const clean = name.normalize("NFC").replace(/[*/:;?\\\u0000-\u001f]/g, "_");
  const [rawBase, rawExt] = isDir ? [clean, ""] : splitExt(clean);
  const fit = (base: string, ext: string, tag = "") => {
    const maxExt = Math.max(0, Math.min(16, limit - tag.length - 2));
    const shortExt = ext ? clipUtf16(ext, maxExt) : "";
    const tail = shortExt ? `${tag}.${shortExt}` : tag;
    return clipUtf16(base, Math.max(1, limit - tail.length)) + tail;
  };
  let candidate = clean.length <= limit ? clean : fit(rawBase, rawExt);
  for (let n = 1; taken.has(candidate); n++) {
    candidate = fit(rawBase, rawExt, `~${n}`);
    if (n > 99_999) throw new Error(`too many colliding Joliet names for "${name}"`);
  }
  taken.add(candidate);
  return `${candidate}${suffix}`;
}

/** ECMA-119 §9.3 ordering: name then extension, both padded with spaces. */
function compareIdentifiers(a: string, b: string): number {
  const strip = (s: string) => s.replace(/;\d+$/, "");
  const [an, ae] = splitAtDot(strip(a));
  const [bn, be] = splitAtDot(strip(b));
  return comparePadded(an, bn) || comparePadded(ae, be);
}

function splitAtDot(s: string): [string, string] {
  const dot = s.indexOf(".");
  return dot >= 0 ? [s.slice(0, dot), s.slice(dot + 1)] : [s, ""];
}

function comparePadded(a: string, b: string): number {
  const n = Math.max(a.length, b.length);
  for (let i = 0; i < n; i++) {
    const ca = i < a.length ? a.charCodeAt(i) : 0x20;
    const cb = i < b.length ? b.charCodeAt(i) : 0x20;
    if (ca !== cb) return ca - cb;
  }
  return 0;
}

/* ------------------------------------------------------------- tree ---- */

export interface FsFileSpec {
  path: string;
  sizeBytes: number;
  mtime: Date;
  sourceIndex: number;
}

export interface FsFileNode {
  kind: "file";
  name: string;
  path: string;
  spec: FsFileSpec;
  sectors: number;
  lba: number;
}

export interface FsDirNode {
  kind: "dir";
  name: string;
  path: string;
  parent: FsDirNode | null;
  dirs: Map<string, FsDirNode>;
  files: Map<string, FsFileNode>;
}

type Child = FsDirNode | FsFileNode;

interface TreeEntry {
  node: Child;
  id: Uint8Array;
  idText: string;
}

export interface TreeDir {
  node: FsDirNode;
  number: number;
  parentNumber: number;
  id: Uint8Array;
  entries: TreeEntry[];
  sectors: number;
  lba: number;
}

export interface TreeLayout {
  kind: "primary" | "joliet";
  dirs: TreeDir[];
  byNode: Map<FsDirNode, TreeDir>;
  pathTableBytes: number;
  pathTableSectors: number;
  lPathLba: number;
  mPathLba: number;
}

export interface IsoFilesystem {
  root: FsDirNode;
  primary: TreeLayout;
  joliet: TreeLayout;
  /** Files in on-disc order (primary path-table order, then name order). */
  files: FsFileNode[];
  /** First LBA after all metadata sectors. */
  metadataEndLba: number;
  mediaSectors: number;
}

export function extentCount(sizeBytes: number): number {
  return Math.max(1, Math.ceil(sizeBytes / MAX_EXTENT_BYTES));
}

function buildTree(files: FsFileSpec[]): FsDirNode {
  const root: FsDirNode = { kind: "dir", name: "", path: "", parent: null, dirs: new Map(), files: new Map() };
  for (const spec of files) {
    if (!Number.isSafeInteger(spec.sizeBytes) || spec.sizeBytes < 0) {
      throw new Error(`invalid size for media file "${spec.path}": ${spec.sizeBytes}`);
    }
    const segments = normalizeMediaPath(spec.path);
    let dir = root;
    for (let i = 0; i < segments.length - 1; i++) {
      const seg = segments[i];
      if (dir.files.has(seg)) throw new Error(`media path conflict: "${segments.slice(0, i + 1).join("/")}" is both a file and a folder`);
      let next = dir.dirs.get(seg);
      if (!next) {
        next = { kind: "dir", name: seg, path: segments.slice(0, i + 1).join("/"), parent: dir, dirs: new Map(), files: new Map() };
        dir.dirs.set(seg, next);
      }
      dir = next;
    }
    const leaf = segments[segments.length - 1];
    const path = segments.join("/");
    if (dir.files.has(leaf)) throw new Error(`duplicate media path "${path}"`);
    if (dir.dirs.has(leaf)) throw new Error(`media path conflict: "${path}" is both a file and a folder`);
    dir.files.set(leaf, {
      kind: "file",
      name: leaf,
      path,
      spec: { ...spec, path },
      sectors: Math.max(1, Math.ceil(spec.sizeBytes / BYTES_PER_SECTOR)),
      lba: 0,
    });
  }
  return root;
}

function packSectors(lengths: number[]): number {
  let sector = 0;
  let off = 0;
  for (const len of lengths) {
    if (off + len > BYTES_PER_SECTOR) {
      sector++;
      off = 0;
    }
    off += len;
  }
  return sector + 1;
}

function layoutTree(root: FsDirNode, kind: "primary" | "joliet"): TreeLayout {
  const dirs: TreeDir[] = [];
  const byNode = new Map<FsDirNode, TreeDir>();
  const encode = kind === "primary" ? asciiBytes : ucs2Bytes;
  const makeEntries = (node: FsDirNode): TreeEntry[] => {
    const taken = new Set<string>();
    const named = (child: Child) => {
      const isDir = child.kind === "dir";
      const idText = kind === "primary" ? primaryIdentifier(child.name, isDir, taken) : jolietIdentifier(child.name, isDir, taken);
      return { node: child, id: encode(idText), idText };
    };
    // Deterministic naming: directories then files, each by exact name.
    const byName = (a: Child, b: Child) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
    const entries = [...[...node.dirs.values()].sort(byName).map(named), ...[...node.files.values()].sort(byName).map(named)];
    const cmp = kind === "primary" ? compareIdentifiers : (a: string, b: string) => comparePadded(a, b);
    return entries.sort((a, b) => cmp(a.idText, b.idText));
  };
  const rootDir: TreeDir = { node: root, number: 1, parentNumber: 1, id: Uint8Array.of(0), entries: makeEntries(root), sectors: 0, lba: 0 };
  dirs.push(rootDir);
  byNode.set(root, rootDir);
  // Breadth-first in path-table order: level, then parent number, then name.
  for (let i = 0; i < dirs.length; i++) {
    const parent = dirs[i];
    for (const entry of parent.entries) {
      if (entry.node.kind !== "dir") continue;
      const td: TreeDir = { node: entry.node, number: dirs.length + 1, parentNumber: parent.number, id: entry.id, entries: makeEntries(entry.node), sectors: 0, lba: 0 };
      dirs.push(td);
      byNode.set(entry.node, td);
    }
  }
  let pathTableBytes = 0;
  for (const d of dirs) {
    d.sectors = packSectors([34, 34, ...d.entries.flatMap((e) => Array(e.node.kind === "file" ? extentCount(e.node.spec.sizeBytes) : 1).fill(dirRecordLength(e.id.length)) as number[])]);
    pathTableBytes += 8 + d.id.length + (d.id.length % 2);
  }
  return { kind, dirs, byNode, pathTableBytes, pathTableSectors: Math.ceil(pathTableBytes / BYTES_PER_SECTOR), lPathLba: 0, mPathLba: 0 };
}

/** Build the filesystem layout (sizes and metadata LBAs; media LBAs come later). */
export function layoutFilesystem(files: FsFileSpec[]): IsoFilesystem {
  const root = buildTree(files);
  const primary = layoutTree(root, "primary");
  const joliet = layoutTree(root, "joliet");
  let lba = FS_FIRST_TABLE_LBA;
  for (const t of [primary, joliet]) {
    t.lPathLba = lba;
    lba += t.pathTableSectors;
    t.mPathLba = lba;
    lba += t.pathTableSectors;
  }
  for (const t of [primary, joliet]) {
    for (const d of t.dirs) {
      d.lba = lba;
      lba += d.sectors;
    }
  }
  const ordered: FsFileNode[] = [];
  for (const d of primary.dirs) for (const e of d.entries) if (e.node.kind === "file") ordered.push(e.node);
  return { root, primary, joliet, files: ordered, metadataEndLba: lba, mediaSectors: ordered.reduce((s, f) => s + f.sectors, 0) };
}

/** Pack files sector-contiguously from `startLba`. */
export function assignFileLbas(fs: IsoFilesystem, startLba: number): void {
  let lba = startLba;
  for (const f of fs.files) {
    f.lba = lba;
    lba += f.sectors;
  }
}

/* ------------------------------------------------------ serialisation -- */

export interface VolumeInfo {
  totalSectors: number;
  volumeId: string;
  jolietVolumeId: string;
  date: Date;
}

function rootRecord(t: TreeLayout, date: Date): Uint8Array {
  const root = t.dirs[0];
  return dirRecord(Uint8Array.of(0), root.lba, root.sectors * BYTES_PER_SECTOR, 2, date);
}

function volumeDescriptor(t: TreeLayout, vol: VolumeInfo): Uint8Array {
  const s = new Uint8Array(BYTES_PER_SECTOR);
  const joliet = t.kind === "joliet";
  const text = joliet ? (off: number, len: number, v: string) => writeUcs2(s, off, len, v) : (off: number, len: number, v: string) => writeText(s, off, len, v);
  s[0] = joliet ? 2 : 1;
  writeText(s, 1, 5, "CD001");
  s[6] = 1;
  text(8, 32, "MACOS");
  text(40, 32, joliet ? vol.jolietVolumeId : vol.volumeId);
  both32(s, 80, vol.totalSectors);
  if (joliet) s.set(JOLIET_ESCAPE, 88);
  both16(s, 120, 1);
  both16(s, 124, 1);
  both16(s, 128, BYTES_PER_SECTOR);
  both32(s, 132, t.pathTableBytes);
  const dv = new DataView(s.buffer);
  dv.setUint32(140, t.lPathLba, true);
  dv.setUint32(148, t.mPathLba, false);
  s.set(rootRecord(t, vol.date), 156);
  text(190, 128, "HOLODISC");
  text(318, 128, "HOLODISC");
  text(446, 128, "HOLODISC BD-R HOLOGRAM FORGE");
  text(574, 128, "HOLODISC 0.2 ISO/IEC 30190 HYBRID MEDIA + HOLOGRAM");
  text(702, 37, "");
  text(739, 37, "");
  text(776, 37, "");
  decDate(s, 813, vol.date);
  decDate(s, 830, vol.date);
  decDate(s, 847, null);
  decDate(s, 864, null);
  s[881] = 1;
  return s;
}

function pathTable(t: TreeLayout, littleEndian: boolean): Uint8Array {
  const buf = new Uint8Array(t.pathTableSectors * BYTES_PER_SECTOR);
  const dv = new DataView(buf.buffer);
  let o = 0;
  for (const d of t.dirs) {
    buf[o] = d.id.length;
    dv.setUint32(o + 2, d.lba, littleEndian);
    dv.setUint16(o + 6, d.parentNumber, littleEndian);
    buf.set(d.id, o + 8);
    o += 8 + d.id.length + (d.id.length % 2);
  }
  return buf;
}

function directoryExtent(t: TreeLayout, d: TreeDir, date: Date): Uint8Array {
  const buf = new Uint8Array(d.sectors * BYTES_PER_SECTOR);
  let parent = d;
  if (d.node.parent) {
    const resolved = t.byNode.get(d.node.parent);
    if (!resolved) throw new Error(`missing parent directory "${d.node.parent.path}" in ${t.kind} layout`);
    parent = resolved;
  }
  const records: Uint8Array[] = [
    dirRecord(Uint8Array.of(0), d.lba, d.sectors * BYTES_PER_SECTOR, 2, date),
    dirRecord(Uint8Array.of(1), parent.lba, parent.sectors * BYTES_PER_SECTOR, 2, date),
  ];
  for (const e of d.entries) {
    if (e.node.kind === "dir") {
      const sub = t.byNode.get(e.node);
      if (!sub) throw new Error(`missing subdirectory "${e.node.path}" in ${t.kind} layout`);
      records.push(dirRecord(e.id, sub.lba, sub.sectors * BYTES_PER_SECTOR, 2, date));
      continue;
    }
    const f = e.node;
    const n = extentCount(f.spec.sizeBytes);
    let remaining = f.spec.sizeBytes;
    for (let k = 0; k < n; k++) {
      const size = Math.min(remaining, MAX_EXTENT_BYTES);
      const lba = f.lba + (k * MAX_EXTENT_BYTES) / BYTES_PER_SECTOR;
      records.push(dirRecord(e.id, lba, size, k < n - 1 ? 0x80 : 0, f.spec.mtime));
      remaining -= size;
    }
  }
  let sector = 0;
  let off = 0;
  for (const rec of records) {
    if (off + rec.length > BYTES_PER_SECTOR) {
      sector++;
      off = 0; // the remainder of the previous sector stays zero-padded
    }
    buf.set(rec, sector * BYTES_PER_SECTOR + off);
    off += rec.length;
  }
  return buf;
}

/** Serialise every metadata sector (LBA 16 … metadataEndLba − 1). */
export function serializeFilesystem(fs: IsoFilesystem, vol: VolumeInfo): Map<number, Uint8Array> {
  const sectors = new Map<number, Uint8Array>();
  const put = (lba: number, bytes: Uint8Array) => {
    for (let i = 0; i * BYTES_PER_SECTOR < bytes.length; i++) sectors.set(lba + i, bytes.subarray(i * BYTES_PER_SECTOR, (i + 1) * BYTES_PER_SECTOR));
  };
  put(FS_PVD_LBA, volumeDescriptor(fs.primary, vol));
  put(FS_SVD_LBA, volumeDescriptor(fs.joliet, vol));
  const term = new Uint8Array(BYTES_PER_SECTOR);
  term[0] = 255;
  writeText(term, 1, 5, "CD001");
  term[6] = 1;
  put(FS_TERMINATOR_LBA, term);
  for (const t of [fs.primary, fs.joliet]) {
    put(t.lPathLba, pathTable(t, true));
    put(t.mPathLba, pathTable(t, false));
    for (const d of t.dirs) put(d.lba, directoryExtent(t, d, vol.date));
  }
  return sectors;
}

/* ------------------------------------------------------------ parsing -- */

export interface ParsedTreeFile {
  path: string;
  lba: number;
  size: number;
  extents: number;
}

export interface ParsedPathTableEntry {
  name: string;
  lba: number;
  parent: number;
}

/** Recursively read a directory tree (merging multi-extent records). */
export function readDirectoryTree(image: Uint8Array, rootLba: number, rootSize: number, joliet: boolean): ParsedTreeFile[] {
  const out: ParsedTreeFile[] = [];
  const seen = new Set<number>();
  const decode = (b: Uint8Array) => (joliet ? decodeUcs2(b) : String.fromCharCode(...b)).replace(/;1$/, "");
  const walk = (lba: number, size: number, prefix: string) => {
    if (seen.has(lba)) throw new Error(`directory loop at LBA ${lba}`);
    seen.add(lba);
    const start = lba * BYTES_PER_SECTOR;
    if (start + size > image.length) throw new Error(`directory at LBA ${lba} lies beyond the supplied image bytes`);
    const dir = image.subarray(start, start + size);
    const dv = new DataView(dir.buffer, dir.byteOffset, dir.byteLength);
    let pending: ParsedTreeFile | null = null;
    for (let o = 0; o < dir.length; ) {
      const len = dir[o];
      if (len === 0) {
        o = (Math.floor(o / BYTES_PER_SECTOR) + 1) * BYTES_PER_SECTOR;
        continue;
      }
      if ((o % BYTES_PER_SECTOR) + len > BYTES_PER_SECTOR) throw new Error(`directory record straddles a sector boundary at LBA ${lba} + ${o}`);
      const idLen = dir[o + 32];
      const id = dir.subarray(o + 33, o + 33 + idLen);
      const flags = dir[o + 25];
      const recLba = dv.getUint32(o + 2, true);
      const recSize = dv.getUint32(o + 10, true);
      o += len;
      if (idLen === 1 && (id[0] === 0 || id[0] === 1)) continue;
      const path = prefix + decode(id);
      if (flags & 2) {
        walk(recLba, recSize, `${path}/`);
        continue;
      }
      if (pending && pending.path === path) {
        pending.size += recSize;
        pending.extents++;
      } else {
        if (pending) out.push(pending);
        pending = { path, lba: recLba, size: recSize, extents: 1 };
      }
      if (!(flags & 0x80)) {
        out.push(pending);
        pending = null;
      }
    }
    if (pending) out.push(pending);
  };
  walk(rootLba, rootSize, "");
  return out;
}

export function readPathTable(image: Uint8Array, lba: number, size: number, littleEndian: boolean, joliet: boolean): ParsedPathTableEntry[] {
  const t = image.subarray(lba * BYTES_PER_SECTOR, lba * BYTES_PER_SECTOR + size);
  const dv = new DataView(t.buffer, t.byteOffset, t.byteLength);
  const out: ParsedPathTableEntry[] = [];
  for (let o = 0; o < t.length; ) {
    const n = t[o];
    const id = t.subarray(o + 8, o + 8 + n);
    out.push({
      name: n === 1 && id[0] === 0 ? "" : joliet ? decodeUcs2(id) : String.fromCharCode(...id),
      lba: dv.getUint32(o + 2, littleEndian),
      parent: dv.getUint16(o + 6, littleEndian),
    });
    o += 8 + n + (n % 2);
  }
  return out;
}
