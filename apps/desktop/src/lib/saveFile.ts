import { isTauriRuntime, saveExport } from "../tauriBridge";

/** Saves an exported file. The app asks where. A browser downloads it. Returns where it went, or null when cancelled. */
export async function saveFile(blob: Blob, name: string): Promise<string | null> {
  if (isTauriRuntime()) return saveExport(name, new Uint8Array(await blob.arrayBuffer()));
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 4000);
  return `Downloads/${name}`;
}

export const saveJson = (value: unknown, name: string) =>
  saveFile(new Blob([JSON.stringify(value, null, 2)], { type: "application/json" }), name);
