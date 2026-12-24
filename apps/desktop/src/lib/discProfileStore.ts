import { useSyncExternalStore } from "react";
import { checkProfile, profilesFor, type DiscProfile, type ProfileFormat } from "@holodisc/optical/discProfiles";
import type { DiscProbe } from "../tauriBridge";

const key = import.meta.env.MODE === "nightly" ? "holodisc.nightly.discProfiles.v1" : "holodisc.discProfiles.v1";

/** `chosen` holds the last profile used for each disc type. `null` means the person picked none. */
export interface ProfileStore { profiles: DiscProfile[]; chosen: Partial<Record<ProfileFormat, string | null>> }
const empty: ProfileStore = { profiles: [], chosen: {} };

export function parseStore(raw: string | null): ProfileStore {
  try {
    const value = JSON.parse(raw ?? "null");
    if (!value || !Array.isArray(value.profiles)) return empty;
    // One damaged record must not hide the others.
    const profiles = value.profiles.flatMap((p: unknown) => { try { return [checkProfile(p)]; } catch { return []; } });
    const pick = (f: ProfileFormat) => value.chosen?.[f] === null || profiles.some((p: DiscProfile) => p.id === value.chosen?.[f] && p.format === f)
      ? { [f]: value.chosen[f] } : {};
    return { profiles, chosen: { ...pick("cdr700"), ...pick("dvdr"), ...pick("bdr") } };
  } catch { return empty; }
}

let cachedRaw: string | null | undefined;
let cached = empty;
const listeners = new Set<() => void>();

export function readStore(): ProfileStore {
  let raw: string | null = null;
  try { raw = localStorage.getItem(key); } catch { /* Storage unavailable. */ }
  if (raw !== cachedRaw) { cachedRaw = raw; cached = parseStore(raw); }
  return cached;
}

function write(next: ProfileStore) {
  // A failed save must reach the person, so do not catch it here.
  localStorage.setItem(key, JSON.stringify(next));
  listeners.forEach((notify) => notify());
}

export function saveDiscProfile(profile: DiscProfile) {
  const checked = checkProfile(profile);
  const { profiles, chosen } = readStore();
  write({
    profiles: profiles.some((p) => p.id === checked.id) ? profiles.map((p) => p.id === checked.id ? checked : p) : [...profiles, checked],
    chosen: { ...chosen, [checked.format]: checked.id },
  });
  return checked;
}

export function deleteDiscProfile(id: string) {
  const { profiles, chosen } = readStore();
  const left = Object.fromEntries(Object.entries(chosen).filter(([, value]) => value !== id));
  write({ profiles: profiles.filter((p) => p.id !== id), chosen: left });
}

export function chooseDiscProfile(format: ProfileFormat, id: string | null) {
  const store = readStore();
  write({ ...store, chosen: { ...store.chosen, [format]: id } });
}

/** The profile for the next burn. A disc with a different maker's code never uses the last one. */
export function activeProfile(store: ProfileStore, format: string, probe?: Pick<DiscProbe, "mediaId" | "profile"> | null) {
  if (format !== "cdr700" && format !== "dvdr" && format !== "bdr") return undefined;
  const id = store.chosen[format];
  if (!id) return undefined;
  const kind = probe ? discKind(probe.profile) : null;
  return profilesFor(store.profiles, format, kind, probe?.mediaId).find((p) => p.id === id);
}

export function discKind(profile: number): string | null {
  return ({ 0x09: "CD-R", 0x0a: "CD-RW", 0x11: "DVD-R", 0x13: "DVD-RW", 0x14: "DVD-RW", 0x1a: "DVD+RW", 0x1b: "DVD+R", 0x41: "BD-R", 0x42: "BD-R" } as Record<number, string>)[profile] ?? null;
}

export const newProfileId = () => crypto.randomUUID();

export function useProfileStore() {
  return useSyncExternalStore((notify) => {
    listeners.add(notify);
    window.addEventListener("storage", notify);
    return () => { listeners.delete(notify); window.removeEventListener("storage", notify); };
  }, readStore, () => empty);
}
