import { useEffect, useRef } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { ComposedStudioField } from "../lib/studioEngine";

interface OpticalDiscCanvasProps {
  field: ComposedStudioField;
  format: DiscFormat;
  tiltDeg: number;
  azimuthDeg: number;
  spinDeg: number;
  cameraPitchDeg: number;
  showBowtieGuide: boolean;
  showGridGuide: boolean;
  cameraLocked: boolean;
  darkWedgeHalfAngleDeg: number;
  spiralShearTrimDeg: number;
  onCameraChange: (tiltDeg: number, azimuthDeg: number, pitchDeg: number) => void;
}

function wavelengthToRgb(nm: number): [number, number, number] {
  let r = 0;
  let g = 0;
  let b = 0;
  if (nm >= 380 && nm < 440) {
    r = -(nm - 440) / 60;
    b = 1;
  } else if (nm >= 440 && nm < 490) {
    g = (nm - 440) / 50;
    b = 1;
  } else if (nm >= 490 && nm < 510) {
    g = 1;
    b = -(nm - 510) / 20;
  } else if (nm >= 510 && nm < 580) {
    r = (nm - 510) / 70;
    g = 1;
  } else if (nm >= 580 && nm < 645) {
    r = 1;
    g = -(nm - 645) / 65;
  } else if (nm >= 645 && nm <= 720) {
    r = 1;
  }
  return [r, g, b];
}

// Per-layer spectral tint wavelength offset (nm) matching macOS LayerSpectralTint
const TINT_WAVE_SHIFT_NM = [0, 58, 105, -24, -75, 42, -52];

export function OpticalDiscCanvas({
  field,
  format,
  tiltDeg,
  azimuthDeg,
  spinDeg,
  cameraPitchDeg,
  showBowtieGuide,
  showGridGuide,
  cameraLocked,
  darkWedgeHalfAngleDeg,
  spiralShearTrimDeg,
  onCameraChange,
}: OpticalDiscCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const dragRef = useRef<{
    x: number;
    y: number;
    tilt: number;
    az: number;
    pitch: number;
  } | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const logical = 620;
    const size = Math.round(logical * dpr);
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
    const outerPx = size * 0.478;
    const mmPerPx = 60.0 / outerPx;
    const azRad = (azimuthDeg * Math.PI) / 180;
    const spinRad = (spinDeg * Math.PI) / 180;
    const shearRad = (spiralShearTrimDeg * Math.PI) / 180;
    const tiltFactor = tiltDeg / 30.0;

    const R = field.radialBins;
    const A = field.angularBins;
    const rMin = field.rMinMm;
    const rSpan = Math.max(1e-6, field.rMaxMm - rMin);
    const twoPi = Math.PI * 2;

    for (let y = 0; y < size; y++) {
      const dy = y - cy;
      for (let x = 0; x < size; x++) {
        const dx = x - cx;
        const rPx = Math.hypot(dx, dy);
        const rMm = rPx * mmPerPx;
        const idx = (y * size + x) * 4;

        if (rMm > 60.0 || rMm < 7.5) {
          data[idx + 3] = 0;
          continue;
        }

        // Clamping hub ring (7.5 - 22.8 mm) matching macOS Metal disc polycarbonate look
        if (rMm < 22.8) {
          if (rMm < 14.8) {
            const innerRim = Math.abs(rMm - 7.9) < 0.4 || Math.abs(rMm - 14.5) < 0.45;
            const shade = innerRim ? 92 : 52;
            data[idx] = shade;
            data[idx + 1] = shade + 2;
            data[idx + 2] = shade + 6;
            data[idx + 3] = 245;
          } else {
            const midRim = Math.abs(rMm - 16.4) < 0.4 || Math.abs(rMm - 22.3) < 0.4;
            const shade = midRim ? 64 : 26;
            data[idx] = shade;
            data[idx + 1] = shade + 2;
            data[idx + 2] = shade + 7;
            data[idx + 3] = 250;
          }
          continue;
        }

        // Math angle: +X = 0, +Y (up on screen = -dy) = +pi/2 (12 o'clock)
        const theta = Math.atan2(-dy, dx);
        const relAngle = theta - azRad;

        // Crisp neutral-slate polycarbonate dark field (matches macOS Metal disc substrate)
        let rCol = format === "dvdr" ? 26 : 22;
        let gCol = format === "dvdr" ? 27 : 24;
        let bCol = format === "dvdr" ? 38 : 34;

        // Subtle anisotropic light sheen ray across the disc like real BD-R polycarbonate
        const sheen = Math.pow(Math.max(0, Math.cos(relAngle + 0.55)), 9.0) * 0.22;
        rCol += sheen * 92;
        gCol += sheen * 76;
        bCol += sheen * 168;

        // DVD-R 0.74 um radial rainbow shimmer
        if (format === "dvdr" && rMm >= 24.0 && rMm <= 58.0) {
          const bgWave = 420 + (((Math.cos(relAngle * 2) * 0.5 + 0.5) * 240 + rMm * 3) % 260);
          const [br, bg, bb] = wavelengthToRgb(bgWave);
          const bgGlow = 0.24 * Math.pow(Math.abs(Math.cos(relAngle)), 1.5);
          rCol += br * bgGlow * 165;
          gCol += bg * bgGlow * 165;
          bCol += bb * bgGlow * 170;
        }

        if (rMm >= rMin && rMm <= field.rMaxMm) {
          const rNorm = (rMm - rMin) / rSpan;
          const rf = Math.max(0, Math.min(R - 1.001, rNorm * (R - 1)));
          const r0 = Math.floor(rf);
          const r1 = Math.min(R - 1, r0 + 1);
          const tr = rf - r0;

          let sampleTheta = (theta - spinRad + shearRad * rNorm * 0.12) % twoPi;
          if (sampleTheta < 0) sampleTheta += twoPi;
          const af = (sampleTheta / twoPi) * A;
          const a0 = Math.floor(af) % A;
          const a1 = (a0 + 1) % A;
          const ta = af - Math.floor(af);

          const c00 = r0 * A + a0;
          const c01 = r0 * A + a1;
          const c10 = r1 * A + a0;
          const c11 = r1 * A + a1;

          const b0 = field.field[c00] * (1 - ta) + field.field[c01] * ta;
          const b1 = field.field[c10] * (1 - ta) + field.field[c11] * ta;
          const brightness = b0 * (1 - tr) + b1 * tr;

          if (brightness > 0.015) {
            const nearestIdx = (tr < 0.5 ? r0 : r1) * A + (ta < 0.5 ? a0 : a1);
            const tintCode = field.tintMap[nearestIdx] ?? 0;
            const z0 = (field.depthMap[c00] ?? 0) * (1 - ta) + (field.depthMap[c01] ?? 0) * ta;
            const z1 = (field.depthMap[c10] ?? 0) * (1 - ta) + (field.depthMap[c11] ?? 0) * ta;
            const zMm = z0 * (1 - tr) + z1 * tr;
            const tangentialAlignment = Math.pow(Math.abs(Math.sin(relAngle)), 0.52);
            const waveRaw =
              462 +
              Math.sin(relAngle * 1.15 + tiltFactor * 1.45 + zMm * 0.045) * 95 +
              rNorm * 42 +
              (TINT_WAVE_SHIFT_NM[tintCode] ?? 0);
            const [sr, sg, sb] = wavelengthToRgb(Math.max(400, Math.min(690, waveRaw)));
            const gain = brightness * (0.56 + 0.82 * tangentialAlignment);
            // Neutral silver mixes iridescent pastel diffraction with luminous highlight
            const whiteMix = tintCode === 0 ? 0.36 : 0.14;
            rCol += (sr * (1 - whiteMix) + whiteMix) * gain * 238;
            gCol += (sg * (1 - whiteMix) + whiteMix) * gain * 238;
            bCol += (sb * (1 - whiteMix) + whiteMix) * gain * 246;
          }

          // Fine concentric optical groove shimmer
          const groove = Math.sin(rPx * 1.55) * 0.018;
          rCol += groove * 60;
          gCol += groove * 68;
          bCol += groove * 88;
        }

        // Sleek outer polycarbonate silver bevel (58.6 - 60.0 mm) matching macOS disc rim
        if (rMm >= 58.6) {
          const rimFactor = 1 - Math.abs(rMm - 59.35) / 0.85;
          const rimLift = Math.max(0.25, rimFactor) * 98;
          rCol = Math.min(255, rCol + rimLift);
          gCol = Math.min(255, gCol + rimLift + 4);
          bCol = Math.min(255, bCol + rimLift + 12);
        }

        data[idx] = Math.max(0, Math.min(255, Math.round(rCol)));
        data[idx + 1] = Math.max(0, Math.min(255, Math.round(gCol)));
        data[idx + 2] = Math.max(0, Math.min(255, Math.round(bCol)));
        data[idx + 3] = 255;
      }
    }

    ctx.putImageData(img, 0, 0);

    // Optional radial alignment rings & cardinal ticks
    if (showGridGuide) {
      ctx.save();
      ctx.translate(cx, cy);
      ctx.strokeStyle = "rgba(148, 163, 184, 0.24)";
      ctx.lineWidth = 1 * dpr;
      ctx.setLineDash([4 * dpr, 4 * dpr]);
      for (const ringMm of [24, 34, 41, 50, 58]) {
        ctx.beginPath();
        ctx.arc(0, 0, (ringMm / 60) * outerPx, 0, twoPi);
        ctx.stroke();
      }
      ctx.setLineDash([]);
      ctx.strokeStyle = "rgba(148, 163, 184, 0.2)";
      const rIn = (24 / 60) * outerPx;
      const rOut = (58 / 60) * outerPx;
      for (const aDeg of [0, 90, 180, 270]) {
        const a = (aDeg * Math.PI) / 180;
        ctx.beginPath();
        ctx.moveTo(Math.cos(a) * rIn, Math.sin(a) * rIn);
        ctx.lineTo(Math.cos(a) * rOut, Math.sin(a) * rOut);
        ctx.stroke();
      }
      ctx.restore();
    }

    // Optional Bowtie Sweet-Spot Overlay Guide (12:00 / 6:00 bright arcs vs 3:00 / 9:00 dim wedges)
    if (showBowtieGuide) {
      const wedge = Math.max(18, darkWedgeHalfAngleDeg || 28);
      const rInPx = (24 / 60) * outerPx;
      const rOutPx = (58 / 60) * outerPx;
      ctx.save();
      ctx.translate(cx, cy);
      ctx.fillStyle = "rgba(248, 113, 113, 0.14)";
      ctx.strokeStyle = "rgba(56, 189, 248, 0.55)";
      ctx.lineWidth = 1.5 * dpr;
      ctx.setLineDash([5 * dpr, 4 * dpr]);

      for (const centerDeg of [0, 180]) {
        const a0 = ((centerDeg - wedge) * Math.PI) / 180;
        const a1 = ((centerDeg + wedge) * Math.PI) / 180;
        ctx.beginPath();
        ctx.arc(0, 0, rOutPx, a0, a1);
        ctx.arc(0, 0, rInPx, a1, a0, true);
        ctx.closePath();
        ctx.fill();
        ctx.stroke();
      }
      ctx.restore();
    }
  }, [
    field,
    format,
    tiltDeg,
    azimuthDeg,
    spinDeg,
    showBowtieGuide,
    showGridGuide,
    darkWedgeHalfAngleDeg,
    spiralShearTrimDeg,
  ]);

  // Clamp 3D perspective tilt strictly to top hemisphere (never reveals underside of disc)
  const clampedPitch = Math.max(24, Math.min(86, cameraPitchDeg));
  const rotateXDeg = (86 - clampedPitch) * 0.58;
  const rotateYDeg = Math.max(-22, Math.min(22, tiltDeg * 0.65));

  return (
    <div className="disc-perspective-frame">
      <canvas
        ref={canvasRef}
        className="disc-canvas"
        style={{
          transform: `rotateX(${rotateXDeg.toFixed(1)}deg) rotateY(${rotateYDeg.toFixed(1)}deg)`,
        }}
        onPointerDown={(e) => {
          if (cameraLocked) return;
          e.currentTarget.setPointerCapture(e.pointerId);
          dragRef.current = {
            x: e.clientX,
            y: e.clientY,
            tilt: tiltDeg,
            az: azimuthDeg,
            pitch: clampedPitch,
          };
        }}
        onPointerMove={(e) => {
          if (!dragRef.current) return;
          const dx = e.clientX - dragRef.current.x;
          const dy = e.clientY - dragRef.current.y;
          const nextAz = (dragRef.current.az + dx * 0.55 + 360) % 360;
          const nextTilt = Math.max(-25, Math.min(25, dragRef.current.tilt + dx * 0.14));
          const nextPitch = Math.max(24, Math.min(86, dragRef.current.pitch - dy * 0.22));
          onCameraChange(nextTilt, nextAz, nextPitch);
        }}
        onPointerUp={(e) => {
          e.currentTarget.releasePointerCapture(e.pointerId);
          dragRef.current = null;
        }}
      />
    </div>
  );
}
