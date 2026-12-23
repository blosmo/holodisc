import { useEffect, useRef, useState, type MutableRefObject, type ReactNode } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import { burnPhase, formatBurnEta } from "../lib/burnRates";
import { tintWaveShiftNm, wavelengthToRgb } from "../lib/spectralTint";
import type { ComposedStudioField } from "../lib/studioEngine";
import type { BurnProgress } from "../tauriBridge";
import { formatElapsedClock } from "./ActivityQueueDrawer";
import { BurnChamberWebGL } from "./BurnChamberWebGL";

// The live view of a disc being written. The burn sheet and disc setup both use it.

// Wheel / trackpad orbit scales from macOS LaserOrbitMTKView.scrollWheel, converted to degrees.
const WHEEL_ORBIT_DEG_PER_PX = (0.0055 * 180) / Math.PI; // precise (trackpad) scroll, ~0.32° per px
const WHEEL_ORBIT_DEG_PER_LINE = (0.03 * 180) / Math.PI; // line-based mouse wheel, ~1.7° per line
const WHEEL_ORBIT_MAX_STEP_DEG = 6; // one ~100 px mouse-wheel notch stays a gentle orbit step

function wheelOrbitStepDeg(delta: number, deltaMode: number, pageSizePx: number): number {
  if (!Number.isFinite(delta) || Math.abs(delta) < 0.01) return 0;
  const deg =
    deltaMode === 1 // DOM_DELTA_LINE
      ? delta * WHEEL_ORBIT_DEG_PER_LINE
      : deltaMode === 2 // DOM_DELTA_PAGE
        ? delta * pageSizePx * WHEEL_ORBIT_DEG_PER_PX
        : delta * WHEEL_ORBIT_DEG_PER_PX;
  return Math.max(-WHEEL_ORBIT_MAX_STEP_DEG, Math.min(WHEEL_ORBIT_MAX_STEP_DEG, deg));
}

/** Degrees. Pitch stays in the top hemisphere, 0 to 68. */
export interface ChamberCamera { pitch: number; yaw: number }
export const restingCamera: Readonly<ChamberCamera> = { pitch: 26, yaw: 0 };

/** Seconds since the burn began. It keeps counting when the drive reports nothing. */
export function useElapsedSecs(progress: Pick<BurnProgress, "elapsedSecs"> | null, running: boolean, session = running): number {
  const [local, setLocal] = useState(0);
  useEffect(() => {
    if (!running) {
      if (!session) setLocal(0);
      return;
    }
    const id = window.setInterval(() => setLocal((s) => s + 1), 1000);
    return () => window.clearInterval(id);
  }, [running, session]);
  return Math.max(Math.round(progress?.elapsedSecs ?? 0), running ? local : 0);
}

/** 0 = calibrating, 1 = writing, 2 = finalizing, 3 = completed, 4 = stopped, 5 = preparing the image. */
function stageCode(progress: BurnProgress | null): number {
  if (burnPhase(progress).preparing) return 5;
  switch (progress?.stage) {
    case undefined: case "probing": case "settingSpeed": case "calibrating": return 0;
    case "writing": return 1;
    case "synchronizing": case "closingTrack": case "finalizing": return 2;
    case "completed": return 3;
    default: return 4;
  }
}

function BurnDiscVisualizer({
  field,
  format,
  writtenRadiusMm,
  coveredStartMm,
  coveredEndMm,
  isCompleted,
  isActive,
  mediaBandMm,
}: {
  field: ComposedStudioField;
  format: DiscFormat;
  writtenRadiusMm: number;
  coveredStartMm: number;
  coveredEndMm: number;
  isCompleted: boolean;
  isActive: boolean;
  mediaBandMm?: [number, number] | null;
}) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  // Primitive band bounds keep the per-pixel redraw keyed on values, not array identity.
  const mediaLoMm = mediaBandMm ? Math.min(mediaBandMm[0], mediaBandMm[1]) : Number.NaN;
  const mediaHiMm = mediaBandMm ? Math.max(mediaBandMm[0], mediaBandMm[1]) : Number.NaN;
  // A 0.1 mm step is less than a third of a pixel on this 320 px canvas.
  // Only quantize the fallback artwork. Counters and the final radius stay exact.
  const revealRadius = isCompleted ? coveredEndMm : Math.max(coveredStartMm, Math.floor(writtenRadiusMm * 10) / 10);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const size = 320;
    if (canvas.width !== size || canvas.height !== size) {
      canvas.width = size;
      canvas.height = size;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const img = ctx.createImageData(size, size);
    const data = img.data;
    const cx = size / 2;
    const cy = size / 2;
    const outerPx = size * 0.485;
    const mmPerPx = 60.0 / outerPx;
    const R = field.radialBins;
    const A = field.angularBins;
    const rMin = field.rMinMm;
    const rSpan = Math.max(1e-6, field.rMaxMm - rMin);
    const twoPi = Math.PI * 2;
    const hasMediaBand = Number.isFinite(mediaLoMm) && Number.isFinite(mediaHiMm) && mediaHiMm > mediaLoMm;

    for (let y = 0; y < size; y++) {
      const dy = cy - y;
      for (let x = 0; x < size; x++) {
        const dx = x - cx;
        const rPx = Math.hypot(dx, dy);
        const rMm = rPx * mmPerPx;
        const off = (y * size + x) * 4;

        if (rMm > 60.0 || rMm < 7.5) {
          data[off + 3] = 0;
          continue;
        }

        // Clamping hub & inner clear polycarbonate zone
        if (rMm < 24.0) {
          const isClamp = rMm >= 16.5 && rMm <= 22.8;
          const base = isClamp ? 36 : 22;
          const rim = Math.abs(rMm - 23.6) < 0.35 || Math.abs(rMm - 16.5) < 0.35 ? 24 : 0;
          data[off] = base + rim;
          data[off + 1] = base + rim;
          data[off + 2] = base + rim + 4;
          data[off + 3] = rMm < 15.0 ? 150 : 235;
          continue;
        }

        // Base blank dye color
        const isRedLaser = format !== "bdr";
        let rr = isRedLaser ? 26 : 16;
        let gg = isRedLaser ? 16 : 18;
        let bb = isRedLaser ? 38 : 28;

        // Subtle polycarbonate radial specular sheen
        const theta = Math.atan2(dy, dx);
        const sheen = 0.5 + 0.5 * Math.cos(theta * 2 - 0.8);
        rr += sheen * 10;
        gg += sheen * 11;
        bb += sheen * 15;

        const isWritten = rMm >= coveredStartMm && rMm <= revealRadius && rMm <= coveredEndMm;
        if (isWritten && hasMediaBand && rMm >= mediaLoMm && rMm <= mediaHiMm) {
          // Written Mixtape data band: deep blue satin (macOS LaserBurnMetalView mediaBandCol)
          rr = 22 + sheen * 22;
          gg = 44 + sheen * 40;
          bb = 96 + sheen * 70;
        } else if (isWritten && rMm >= rMin && rMm <= field.rMaxMm) {
          const rf = Math.min(R - 1, Math.max(0, ((rMm - rMin) / rSpan) * R - 0.5));
          const r0 = Math.floor(rf);
          const r1 = Math.min(R - 1, r0 + 1);
          const ft = rf - r0;

          const normAngle = (((theta % twoPi) + twoPi) % twoPi) / twoPi;
          const af = normAngle * A;
          const a0 = Math.floor(af) % A;
          const a1 = (a0 + 1) % A;
          const fa = af - Math.floor(af);

          const i00 = r0 * A + a0;
          const i01 = r0 * A + a1;
          const i10 = r1 * A + a0;
          const i11 = r1 * A + a1;
          const bTop = field.field[i00] * (1 - fa) + field.field[i01] * fa;
          const bBot = field.field[i10] * (1 - fa) + field.field[i11] * fa;
          const bright = bTop * (1 - ft) + bBot * ft;

          const dTop = field.depthMap[i00] * (1 - fa) + field.depthMap[i01] * fa;
          const dBot = field.depthMap[i10] * (1 - fa) + field.depthMap[i11] * fa;
          const depth = dTop * (1 - ft) + dBot * ft;

          const tintIdx = field.tintMap[i00] ?? 0;
          const waveShift = tintWaveShiftNm(tintIdx);

          if (format === "cdr700") {
            const reflectance = bright * 190;
            rr += reflectance;
            gg += reflectance;
            bb += reflectance;
          } else if (bright > 0.015) {
            const nm = Math.min(
              690,
              Math.max(405, 515 + Math.sin(theta + (rMm - 24) * 0.045) * 95 + depth * 12 + waveShift),
            );
            const [cr, cg, cb] = wavelengthToRgb(nm);
            const glow = Math.min(1, bright * (isCompleted ? 1.18 : 1.05));
            const spec = 0.25 + 0.75 * Math.pow(0.5 + 0.5 * Math.cos(theta - 0.6), 0.7);
            rr += cr * glow * (175 + 75 * spec);
            gg += cg * glow * (175 + 75 * spec);
            bb += cb * glow * (175 + 75 * spec);
          } else {
            // Subtle written dark-field sheen differentiating etched track area from unwritten dye
            rr += 5;
            gg += 7;
            bb += 13;
          }
        }

        // Active laser frontier glow ring while burning
        if (isActive && !isCompleted) {
          const dist = Math.abs(rMm - revealRadius);
          if (dist < 1.1) {
            const k = 1 - dist / 1.1;
            if (isRedLaser) {
              rr += k * 190;
              gg += k * 45;
              bb += k * 65;
            } else {
              rr += k * 110;
              gg += k * 130;
              bb += k * 255;
            }
          }
        }

        // Crisp polycarbonate outer bevel
        if (rMm > 58.6) {
          const bevel = (rMm - 58.6) / 1.4;
          rr += bevel * 52;
          gg += bevel * 56;
          bb += bevel * 68;
        }

        data[off] = Math.min(255, Math.max(0, Math.round(rr)));
        data[off + 1] = Math.min(255, Math.max(0, Math.round(gg)));
        data[off + 2] = Math.min(255, Math.max(0, Math.round(bb)));
        data[off + 3] = 255;
      }
    }

    ctx.putImageData(img, 0, 0);
  }, [field, format, revealRadius, coveredStartMm, coveredEndMm, isCompleted, isActive, mediaLoMm, mediaHiMm]);

  return <canvas ref={canvasRef} className="laser-disc-canvas" aria-label="Burned hologram disc preview" />;
}

export function LaserChamber({ field, format, progress, busy = false, startMm, endMm, mediaBandMm, readout, reading = false, percent, camera, software, onSoftware, children }: {
  field: ComposedStudioField;
  format: DiscFormat;
  progress: BurnProgress | null;
  /** The app is still preparing the stream. */
  busy?: boolean;
  startMm: number;
  endMm: number;
  mediaBandMm?: [number, number] | null;
  /** Follows the laser wavelength. Leave it out when nothing is being written. */
  readout?: string;
  /** The drive reads a finished disc: show all of it, turning, with the laser off. */
  reading?: boolean;
  /** Replaces the share written, for work that reads the disc. */
  percent?: number;
  camera?: MutableRefObject<ChamberCamera>;
  /** WebGL is not available, so draw the flat disc. */
  software: boolean;
  onSoftware: () => void;
  /** Replaces the disc. */
  children?: ReactNode;
}) {
  const [view, setView] = useState<ChamberCamera>(() => camera?.current ?? { ...restingCamera });
  if (camera) camera.current = view;
  const stage = useRef<HTMLDivElement>(null);
  const drag = useRef<{ x: number; y: number; from: ChamberCamera; to?: ChamberCamera } | null>(null);
  const frame = useRef(0);

  // Wheel / trackpad scroll over the burn stage orbits the chamber camera (macOS
  // LaserOrbitMTKView.scrollWheel parity). React's onWheel is passive, so a native
  // non-passive listener is required to stop the dialog from scrolling underneath.
  useEffect(() => {
    const el = stage.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      if (e.ctrlKey) return; // pinch-zoom gestures stay with the webview
      e.preventDefault();
      const pageSizePx = el.clientHeight || 270;
      let yaw = wheelOrbitStepDeg(e.deltaX, e.deltaMode, pageSizePx);
      let pitch = wheelOrbitStepDeg(e.deltaY, e.deltaMode, pageSizePx);
      // Shift+wheel on a mouse orbits yaw (some webviews already remap it to deltaX).
      if (e.shiftKey && yaw === 0) [yaw, pitch] = [pitch, 0];
      // DOM wheel deltas have the opposite sign of AppKit scrollingDelta, hence the subtraction.
      if (yaw || pitch) setView((v) => ({ pitch: Math.max(0, Math.min(68, v.pitch - pitch)), yaw: v.yaw - yaw }));
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => { el.removeEventListener("wheel", onWheel); cancelAnimationFrame(frame.current); };
  }, []);

  function release(e: React.PointerEvent<HTMLDivElement>, keep: boolean) {
    cancelAnimationFrame(frame.current);
    frame.current = 0;
    if (keep && drag.current?.to) setView(drag.current.to);
    if (e.currentTarget.hasPointerCapture(e.pointerId)) e.currentTarget.releasePointerCapture(e.pointerId);
    drag.current = null;
  }

  const { preparing, percent: written } = burnPhase(progress);
  const completed = progress?.stage === "completed";
  const active = busy || (progress !== null && !["completed", "cancelled", "failed"].includes(progress.stage));
  const radius = Math.min(endMm, progress?.radiusMm ?? startMm);
  const laserPct = Math.max(0, Math.min(100, ((radius - 24) / 34) * 100));

  return <div
    ref={stage}
    className="laser-chamber"
    onPointerDown={(e) => {
      e.currentTarget.setPointerCapture(e.pointerId);
      drag.current = { x: e.clientX, y: e.clientY, from: view };
    }}
    onPointerMove={(e) => {
      const d = drag.current;
      if (!d) return;
      // Continuous yaw (no % 360 wrap, like macOS targetYaw) so the chamber's smoothed
      // camera never spins a full turn when drag and wheel orbit cross ±360°.
      d.to = {
        yaw: d.from.yaw - (e.clientX - d.x) * 0.0085 * 180 / Math.PI,
        pitch: Math.max(0, Math.min(68, d.from.pitch + (e.clientY - d.y) * 0.0075 * 180 / Math.PI)),
      };
      frame.current ||= requestAnimationFrame(() => {
        frame.current = 0;
        if (drag.current?.to) setView(drag.current.to);
      });
    }}
    onPointerUp={(e) => release(e, true)}
    onPointerCancel={(e) => release(e, false)}
    onDoubleClick={() => setView({ ...restingCamera })}
  >
    {children || (!software ? <BurnChamberWebGL
      field={field}
      format={format}
      writtenRadiusMm={completed || reading ? endMm : radius}
      innerRadiusMm={startMm}
      outerRadiusMm={endMm}
      stageCode={reading ? 3 : stageCode(progress)}
      cameraPitchDeg={view.pitch}
      cameraYawDeg={view.yaw}
      mediaBandMm={mediaBandMm}
      onFallback={onSoftware}
    /> : <div
      className={`laser-disc ${(active || reading) && !preparing ? "laser-disc-spinning" : completed ? "laser-disc-complete" : ""}`}
      style={{ transform: `rotateX(${view.pitch.toFixed(1)}deg) rotateZ(${view.yaw.toFixed(1)}deg)` }}
    >
      <BurnDiscVisualizer
        field={field}
        format={format}
        writtenRadiusMm={radius}
        coveredStartMm={startMm}
        coveredEndMm={endMm}
        isCompleted={completed || reading}
        isActive={(active || reading) && !preparing}
        mediaBandMm={mediaBandMm}
      />
      {active && !preparing && <div
        className={`laser-beam-spot ${format !== "bdr" ? "laser-beam-red" : ""}`}
        style={{ left: `${50 + (20 + laserPct * 0.27)}%` }}
      />}
    </div>)}

    {/* Minimal corner optical readouts matching macOS BurnSheetView */}
    {!preparing && readout && <>
      <div className="chamber-pill chamber-tl">
        <span className={`drive-dot ${completed ? "drive-dot-ready" : active ? "drive-dot-active" : ""}`} />
        <span>{format === "cdr700" ? "780 nm" : format === "dvdr" ? "650 nm" : "405 nm"} {readout}</span>
      </div>
      <div className="chamber-pill chamber-tr">r {radius.toFixed(1)} / {endMm.toFixed(1)} mm</div>
    </>}
    {completed && <div className="burn-confetti" aria-hidden="true">
      {Array.from({ length: 14 }, (_, i) => <span key={i} className="confetti-piece"
        style={{ left: `${8 + ((i * 7.1) % 84)}%`, animationDelay: `${(i % 5) * 0.08}s` }} />)}
    </div>}
    {!preparing && <div className="chamber-pill chamber-bl">{busy ? "Preparing stream…" : `${percent ?? written}%`}</div>}
  </div>;
}

export function BurnProgressCard({ progress, busyMessage = null, rates = null, elapsedSecs, label, percent }: {
  progress: BurnProgress | null;
  busyMessage?: string | null;
  rates?: string | null;
  elapsedSecs: number;
  /** Replaces the drive's message. */
  label?: string;
  percent?: number;
}) {
  const phase = burnPhase(progress);
  const done = percent ?? phase.percent;
  return <div className="burn-progress-card">
    <div className="burn-progress-top">
      <span className="burn-progress-stage">
        {label ?? (phase.preparing ? "No data written yet." : busyMessage ?? progress?.message ?? "Initializing burner…")}
      </span>
      <span className="burn-progress-eta">{(percent === undefined && formatBurnEta(progress)) || `${done}%`}</span>
    </div>
    <div className="progress-track"><div className="progress-fill" style={{ width: `${done}%` }} /></div>
    {rates && <div className="burn-telemetry-inline">{rates}</div>}
    {(progress || percent !== undefined) && <div className="burn-telemetry-inline">
      <span>{percent === undefined && progress && progress.speedMbS > 0 && `Measured ${progress.speedMbS.toFixed(1)} MiB/s`}</span>
      <span>{formatElapsedClock(elapsedSecs)} elapsed</span>
    </div>}
  </div>;
}
