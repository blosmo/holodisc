import measurements from "./stockMeasurements.json";
import { SECTOR_TRACK_LENGTH_MM } from "./params";

// Effective geometry fits, not drive capacities. See docs/STOCK_CALIBRATION.md.
export interface SpiralFit {
  format: "cdr700" | "dvdr" | "bdr";
  kind: string;
  mediaId: string;
  hub: string;
  sectors: number;
  sectorLengthMm: number;
  inner: number;
  outer: number;
  correctionDegPerMm?: number;
  pitch: readonly [number, number, number];
}

// Each row keeps the coefficients tied to the endpoints and sector count
// used to measure them. Blank identifiers are manual selection only.
export const mediaStocks: Record<string, SpiralFit> = Object.fromEntries(
  measurements.map((row) => {
    const [name, kind, mediaId, hub] = row.slice(0, 4).map(String);
    const [sectors, inner, outer, a, b, c] = row.slice(4).map(Number);
    const format = kind.startsWith("CD")
      ? "cdr700"
      : kind.startsWith("DVD")
        ? "dvdr"
        : "bdr";
    const sectorLengthMm =
      format === "cdr700"
        ? 16
        : format === "dvdr"
          ? 38688 * 0.0001333
          : SECTOR_TRACK_LENGTH_MM;
    return [
      name,
      {
        format,
        kind,
        mediaId,
        hub,
        sectors,
        sectorLengthMm,
        inner,
        outer,
        pitch: [a, b, c],
      } satisfies SpiralFit,
    ];
  }),
);

function normalize(raw: string, kind: string) {
  const id = raw.trim().toUpperCase();
  if (kind.startsWith("CD")) {
    const match = /^(97)[M:.](\d{2})[S:.](\d{2})F?$/.exec(id);
    return match ? match.slice(1).join("") : "";
  }
  // An explicit nonzero revision stays significant.
  return id.replace(/[- /_]000?$/, "").replace(/[- ./_]/g, "");
}

export function lookupStock(
  kind: string,
  id: string,
  hub?: string,
  blocks?: number,
) {
  const key = normalize(id, kind);
  const code = hub?.trim().toUpperCase().replace(/\s+/g, " ");
  return Object.entries(mediaStocks)
    .filter(
      ([, fit]) =>
        key &&
        fit.kind === kind &&
        key === normalize(fit.mediaId, kind) &&
        (!code || code === fit.hub.toUpperCase()) &&
        // DVD geometry can exclude the border area. Never use free space as its fitted length.
        (blocks === undefined ||
          (kind.startsWith("DVD")
            ? blocks >= 2295104 && blocks <= 2298496
            : blocks === fit.sectors)),
    )
    .map(([name, fit]) => ({ name, ...fit }));
}

export function stockFit(name: string, format: SpiralFit["format"]): SpiralFit {
  const fit =
    Object.hasOwn(mediaStocks, name) &&
    mediaStocks[name as keyof typeof mediaStocks];
  if (!fit || fit.format !== format)
    throw Error(`Unknown ${format} stock: ${name}`);
  return fit;
}

// Integrate turns and arc together, then normalize total arc to the fitted
// sector count. Interpolate by distance so CIRC lookahead can seek backwards.
export function fittedSpiral(fit: SpiralFit, steps = 262144) {
  const {
    inner,
    outer,
    sectors,
    sectorLengthMm,
    pitch: [a, b, c],
  } = fit;
  const span = outer - inner;
  const correction = fit.correctionDegPerMm ?? 0;
  if (!Number.isFinite(correction) || Math.abs(correction) > 10)
    throw RangeError("Invalid phase correction");
  if (
    ![inner, outer, sectorLengthMm, a, b, c].every(Number.isFinite) ||
    inner < 20 ||
    outer > 60 ||
    span <= 0 ||
    !Number.isSafeInteger(sectors) ||
    sectors <= 0 ||
    sectorLengthMm <= 0 ||
    sectorLengthMm > 25 ||
    Math.abs(a) + Math.abs(b) + Math.abs(c) >= 1
  )
    throw RangeError("Invalid spiral fit");
  const distance = new Float64Array(steps + 1);
  const turns = new Float64Array(steps + 1);
  for (let i = 0; i < steps; i++) {
    const x = (i + 0.5) / steps;
    const dt = span / steps / (1 + x * (a + x * (b + x * c)));
    turns[i + 1] = turns[i] + dt;
    distance[i + 1] = distance[i] + 2 * Math.PI * (inner + span * x) * dt;
  }
  const scale = distance[steps] / (sectorLengthMm * sectors);
  // Every recorder writes clockwise, seen from the shiny side. DVD images before 2.3.5 wound the other
  // way and printed mirrored. DVD packs and trims were set on those, so their twist turns with the picture.
  const twist = fit.format === "dvdr" ? -correction : correction;
  let i = 0;
  function locateSector(sector: number) {
    if (!(sector >= 0 && sector <= sectors))
      throw RangeError("Outside fitted spiral");
    const d = sector * sectorLengthMm * scale;
    if (i < steps - 1 && distance[i + 1] < d) i++;
    if (d < distance[i] || d > distance[i + 1]) {
      let lo = 0,
        hi = steps;
      while (hi - lo > 1) {
        const mid = (lo + hi) >>> 1;
        if (distance[mid] < d) lo = mid;
        else hi = mid;
      }
      i = lo;
    }
    const u = (d - distance[i]) / (distance[i + 1] - distance[i]);
    const radiusMm = inner + span * ((i + u) / steps);
    return {
      radiusMm,
      thetaRad:
        -2 *
          Math.PI *
          ((turns[i] + u * (turns[i + 1] - turns[i])) / scale) +
        (twist * (radiusMm - inner) * Math.PI) / 180,
    };
  }
  return {
    locateSector,
    sectorLengthMm,
    radiusAfterClusters: (n: number) => locateSector(n * 32).radiusMm,
  };
}
