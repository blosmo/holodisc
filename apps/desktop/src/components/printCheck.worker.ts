import { checkPrint, type Outline } from "@holodisc/optical/printCheck";
import type { DiscProfile } from "@holodisc/optical/discProfiles";

self.onmessage = ({ data }: MessageEvent<{ gray: Uint8Array; w: number; h: number; reference: Uint8Array; pack: DiscProfile; outline: Outline }>) => {
  try { self.postMessage({ check: checkPrint(data.gray, data.w, data.h, data.reference, data.pack, data.outline) }); }
  catch (error) { self.postMessage({ error: error instanceof Error ? error.message : String(error) }); }
};
