import { fittedSpiral, mediaStocks } from "./mediaStock";

// Probe 1 alternates A/B/A/B. On A stock, the B bands wind by A-B
// at the same sector. Match all four bands, allowing rotation and reflection.
export function probeTracks() {
  const a = fittedSpiral(mediaStocks.cmc1579),
    b = fittedSpiral(mediaStocks.cmc1744);
  return Array.from({ length: 4 }, (_, band) =>
    Array.from({ length: 25 }, (_, i) => {
      const radius = 29 + band * 7 + (i * 5) / 24;
      let lo = 0,
        hi = 352000;
      for (let j = 0; j < 32; j++) {
        const mid = (lo + hi) / 2;
        if (a.locateSector(mid).radiusMm < radius) lo = mid;
        else hi = mid;
      }
      const delta = a.locateSector(lo).thetaRad - b.locateSector(lo).thetaRad;
      return {
        radius,
        cmc1579: band % 2 ? delta : 0,
        cmc1744: band % 2 ? 0 : -delta,
      };
    }),
  );
}

export function inspectCdProbe(pixels: Uint8Array, size: number) {
  if (pixels.length !== size ** 2 || size < 640)
    throw Error("Crop a square to the full disc rim");
  const center = (size - 1) / 2;
  const bins = 720;
  const tracks = probeTracks().map((band) =>
    band.map((point) => {
      const contrast = new Float64Array(bins);
      const read = (a: number) => {
        const r = (point.radius * size) / 120;
        return pixels[
          Math.round(center + r * Math.sin(a)) * size +
            Math.round(center + r * Math.cos(a))
        ];
      };
      for (let j = 0; j < bins; j++) {
        const a = (j * 2 * Math.PI) / bins;
        const side = 2 / point.radius;
        contrast[j] = Math.max(
          -25,
          Math.min(25, read(a) - (read(a + side) + read(a - side)) / 2),
        );
      }
      return { ...point, contrast };
    }),
  );
  function score(name: "cmc1579" | "cmc1744") {
    let best = 0;
    for (const sign of [-1, 1])
      for (let j = 0; j < bins / 4; j++) {
        const values = tracks.map((band) => {
          let sum = 0;
          for (const row of band) {
            const index = Math.round(
              j + (sign * row[name] * bins) / (2 * Math.PI),
            );
            const rays = [0, 1, 2, 3]
              .map(
                (q) =>
                  row.contrast[
                    (((index + (q * bins) / 4) % bins) + bins) % bins
                  ],
              )
              .sort((a, b) => a - b);
            // Require multiple rays so a single glint cannot select a profile.
            sum += (rays[1] + rays[2]) / 2;
          }
          return sum / band.length;
        });
        best = Math.max(best, Math.min(...values), -Math.max(...values));
      }
    return best;
  }
  const scores = { cmc1579: score("cmc1579"), cmc1744: score("cmc1744") };
  const top = Math.max(...Object.values(scores)),
    low = Math.min(...Object.values(scores));
  const candidate =
    top >= 4 && top > low * 1.7
      ? top === scores.cmc1579
        ? "cmc1579"
        : "cmc1744"
      : null;
  return { candidate, scores };
}
