/**
 * Typed bridge to Tauri v2 Rust Win32 SCSI SPTI & project commands,
 * with a clean Virtual Dry-Run fallback when previewed in a regular browser.
 */

export interface OpticalDrive {
  id: string;
  displayName: string;
  vendor: string;
  product: string;
  revision: string;
  isVirtual: boolean;
  virtualProfile: number | null;
}

export interface DiscProbe {
  ready: boolean;
  profile: number;
  profileName: string;
  detectedFormat: "bdr" | "dvdr" | null;
  discStatus: number;
  isBlank: boolean;
  zeroSpareAreas: boolean;
  supportsStreamingWrite12: boolean;
  maxWriteSpeedKbs: number | null;
  maxWriteSpeedX: number | null;
  capacityBlocks: number | null;
  vendor: string;
  product: string;
  warning: string | null;
}

export type BurnSpeed = "x2" | "x4" | "x6" | "x8" | "max";

export interface BurnProgress {
  stage:
    | "probing"
    | "settingSpeed"
    | "calibrating"
    | "writing"
    | "synchronizing"
    | "closingTrack"
    | "finalizing"
    | "ejecting"
    | "completed"
    | "cancelled"
    | "failed";
  clustersWritten: number;
  totalClusters: number;
  bytesWritten: number;
  totalBytes: number;
  radiusMm: number;
  speedMbS: number;
  elapsedSecs: number;
  usedWrite10Fallback: boolean;
  message: string;
}

export interface HoloDiscProjectPayload {
  title: string;
  discFormat: "bdr25" | "dvdr47";
  mediaPreset: "cmcmagBA5" | "verbatimHTL" | "sonyBD" | "dvdR47";
  renderStyle: "stereoParallax3D" | "sculpted3D" | "flat2D";
  discSpan: "ring" | "full";
  lightElevationDeg: number;
  views: number;
  layers: Array<{
    id: string;
    name: string;
    kind: string;
    isVisible: boolean;
    modelId?: string;
    objText?: string;
  }>;
}

export function isTauriRuntime(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}

async function tauriInvoke<T>(cmd: string, args?: Record<string, unknown>): Promise<T> {
  const { invoke } = await import("@tauri-apps/api/core");
  return invoke<T>(cmd, args);
}

export async function listDrives(): Promise<OpticalDrive[]> {
  if (!isTauriRuntime()) {
    return [
      {
        id: "virtual://bdr",
        displayName: "Virtual Dry-Run Burner (BD-R 25 GB)",
        vendor: "HOLODISC",
        product: "VIRTUAL BD-R",
        revision: "2.1",
        isVirtual: true,
        virtualProfile: 0x0041,
      },
      {
        id: "virtual://dvdr",
        displayName: "Virtual Dry-Run Burner (DVD-R 4.7 GB)",
        vendor: "HOLODISC",
        product: "VIRTUAL DVD-R",
        revision: "2.1",
        isVirtual: true,
        virtualProfile: 0x0011,
      },
    ];
  }
  return tauriInvoke<OpticalDrive[]>("list_drives");
}

export async function probeDrive(driveId: string): Promise<DiscProbe> {
  if (!isTauriRuntime()) {
    const isDvd = driveId.includes("dvdr");
    return {
      ready: true,
      profile: isDvd ? 0x0011 : 0x0041,
      profileName: isDvd ? "DVD-R Sequential" : "BD-R SRM",
      detectedFormat: isDvd ? "dvdr" : "bdr",
      discStatus: 0,
      isBlank: true,
      zeroSpareAreas: true,
      supportsStreamingWrite12: !isDvd,
      maxWriteSpeedKbs: isDvd ? 11080 : 26970,
      maxWriteSpeedX: isDvd ? 8 : 6,
      capacityBlocks: isDvd ? 2295104 : 12219392,
      vendor: "HOLODISC",
      product: isDvd ? "VIRTUAL DVD-R" : "VIRTUAL BD-R",
      warning: null,
    };
  }
  return tauriInvoke<DiscProbe>("probe_drive", { driveId });
}

export async function ejectDrive(driveId: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("eject_drive", { driveId });
}

export async function cancelBurn(): Promise<void> {
  if (!isTauriRuntime()) return;
  await tauriInvoke<void>("cancel_burn");
}

export async function createIsoStream(path = ""): Promise<string> {
  return tauriInvoke<string>("create_iso_stream", { path });
}

export async function writeIsoChunk(path: string, chunk: Uint8Array): Promise<void> {
  await tauriInvoke<void>("write_iso_chunk", { path, bytes: Array.from(chunk) });
}

export async function closeIsoStream(path: string): Promise<void> {
  await tauriInvoke<void>("close_iso_stream", { path });
}

export async function burnIsoFile(
  driveId: string,
  isoPath: string,
  speed: BurnSpeed,
  ejectAfter: boolean,
  onProgress: (p: BurnProgress) => void,
): Promise<BurnProgress> {
  const { listen } = await import("@tauri-apps/api/event");
  const unlisten = await listen<BurnProgress>("burn-progress", (ev) => onProgress(ev.payload));
  try {
    return await tauriInvoke<BurnProgress>("burn_iso_file", {
      driveId,
      isoPath,
      speed,
      ejectAfter,
    });
  } finally {
    unlisten();
  }
}

export async function pickSaveIsoPath(defaultName: string): Promise<string | null> {
  if (!isTauriRuntime()) return null;
  const { save } = await import("@tauri-apps/plugin-dialog");
  return save({
    defaultPath: defaultName,
    filters: [{ name: "ISO Disc Image", extensions: ["iso"] }],
  });
}

export async function pickOpenProjectPath(): Promise<string | null> {
  if (!isTauriRuntime()) return null;
  const { open } = await import("@tauri-apps/plugin-dialog");
  const result = await open({
    directory: false,
    multiple: false,
    filters: [{ name: "HoloDisc Project", extensions: ["json", "holodisc"] }],
  });
  return typeof result === "string" ? result : null;
}

export async function pickSaveProjectPath(defaultName: string): Promise<string | null> {
  if (!isTauriRuntime()) return null;
  const { save } = await import("@tauri-apps/plugin-dialog");
  return save({
    defaultPath: `${defaultName}.holodisc`,
    filters: [{ name: "HoloDisc Project", extensions: ["holodisc"] }],
  });
}

export async function loadProject(path: string): Promise<HoloDiscProjectPayload> {
  return tauriInvoke<HoloDiscProjectPayload>("load_holodisc_project", { path });
}

export async function saveProject(path: string, project: HoloDiscProjectPayload): Promise<string> {
  return tauriInvoke<string>("save_holodisc_project", { path, project });
}
