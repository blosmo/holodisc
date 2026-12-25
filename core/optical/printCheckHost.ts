// Text in, JSON out, for the Mac app. It runs this bundle in WebKit, where JavaScriptCore compiles
// it. In an app without the JIT entitlement a plain JSContext needs more than a minute.
import {
  checkPrint,
  drawReference,
  printReference,
  redraw,
  type Outline,
} from "./printCheck";
import type { DiscProfile } from "./discProfiles";

const bytes = (text: string) => {
  const raw = atob(text),
    out = new Uint8ClampedArray(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
};
const text = (data: Uint8ClampedArray) => {
  let raw = "";
  for (let i = 0; i < data.length; i += 8192)
    raw += String.fromCharCode(...data.subarray(i, i + 8192));
  return btoa(raw);
};

/** `photo` is RGBA and `kept` the copy of the burned picture, both as base64. The pictures come back the same way. */
export function check(
  photo: string,
  w: number,
  h: number,
  kept: string,
  pack: string,
  outline: string,
  size: number,
) {
  const rgba = bytes(photo),
    copy = new Uint8Array(bytes(kept)),
    disc: Outline = JSON.parse(outline),
    burned: DiscProfile = JSON.parse(pack);
  const gray = new Uint8Array(w * h);
  for (let i = 0; i < gray.length; i++)
    gray[i] =
      0.3 * rgba[4 * i] + 0.59 * rgba[4 * i + 1] + 0.11 * rgba[4 * i + 2];
  const result = checkPrint(gray, w, h, copy, burned, disc),
    { cause } = result;
  if (!cause) return JSON.stringify({ cause });
  const draw = (straight: boolean) =>
    text(redraw(rgba, w, h, disc, result, size, straight));
  return JSON.stringify({
    cause,
    before: draw(false),
    after: cause.finding.kind === "straight" ? undefined : draw(true),
    design: text(drawReference(copy, size)),
  });
}

/** For the test that compares the Mac's copy of a picture with this one. */
export function reference(
  field: number[],
  radialBins: number,
  angularBins: number,
  rMinMm: number,
  rMaxMm: number,
) {
  return Array.from(
    printReference({ field, radialBins, angularBins, rMinMm, rMaxMm }),
  );
}
