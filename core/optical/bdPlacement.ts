import type { fittedSpiral } from "./mediaStock";
import { FrameWriter } from "./frameWriter";
import { sampleField, type MultiviewField } from "./multiview";
import {
  type BluRayTrackGeometry,
  CHANNEL_BITS_PER_FRAME,
  CHANNEL_BIT_LENGTH_MM,
  FRAME_DATA_CHANNEL_BITS,
  FRAME_SYNC_CHANNEL_BITS,
  RUN_IN_CHANNEL_BITS,
} from "./params";

const frames = 216 * 2;
const frameArcs = Float64Array.from(
  { length: frames },
  (_, frame) =>
    (RUN_IN_CHANNEL_BITS + frame * CHANNEL_BITS_PER_FRAME + FRAME_SYNC_CHANNEL_BITS + FRAME_DATA_CHANNEL_BITS / 2) *
    CHANNEL_BIT_LENGTH_MM,
);

// A frame spans 0.144 mm. Dither in physical order, then scatter into user
// sectors before pre-inverting the scrambler. Angles are clockwise on the data side.
export function placeBdCluster(
  out: Uint8Array,
  cluster: number,
  geometry: BluRayTrackGeometry | ReturnType<typeof fittedSpiral>,
  field: MultiviewField,
  compressed: boolean,
  start: number,
  end: number,
  error: number,
  writer = new FrameWriter({ bright: field.cell.carrier.bytes, dark: field.cell.filler.bytes }),
  firstPsn?: number,
) {
  const standard = "b" in geometry ? geometry : undefined;
  const r0 = standard ? standard.radiusAtArc(cluster * standard.clusterLengthMm).radiusMm : 0;
  const theta0 = standard ? -(r0 - standard.r0) / standard.b : 0;
  const scale = (field.rMaxMm - field.rMinMm) / (end - start);
  for (let frame = 0; frame < frames; frame++) {
    const ds = frameArcs[frame];
    let r: number, theta: number;
    if (standard) {
      const turn = (2 * ds) / (r0 + Math.sqrt(r0 * r0 + 2 * standard.b * ds));
      r = r0 + standard.b * turn;
      theta = theta0 - turn;
    } else {
      const point = geometry.locateSector(cluster * 32 + ds / geometry.sectorLengthMm);
      r = point.radiusMm;
      theta = point.thetaRad;
    }
    const design = compressed ? field.rMinMm + (r - start) * scale : r;
    error += sampleField(field, design, theta);
    const lit = error >= 0.5;
    if (lit) error--;
    writer.frames[frame] = lit ? 255 : 0;
  }
  writer.write(out, firstPsn);
  return error;
}
