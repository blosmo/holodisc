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
    const logical = 540;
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
    const outerPx = size * 0.465;
    const mmPerPx = 60.0 / outerPx;
    const azRad = (azimuthDeg * Math.PI) / 180;
    const spinRad = (spinDeg * Math.PI) / 180;
    const shearRad = (spiralShearTrimDeg * Math.PI) / 180;
    const tiltFactor = tiltDeg / 32.0;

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

        // Clamping hub ring (7.5 - 22.5 mm) with crisp polycarbonate rim
        if (rMm < 22.5) {
          const ringRim = Math.abs(rMm - 16.5) < 0.45 || Math.abs(rMm - 7.9) < 0.4;
          const shade = rMm < 16.5 ? 18 : 29;
          const boost = ringRim ? 26 : 0;
          data[idx] = shade + boost;
          data[idx + 1] = shade + 3 + boost;
          data[idx + 2] = shade + 9 + boost;
          data[idx + 3] = 236;
          continue;
        }

        // Math angle: +X = 0, +Y (up on screen = -dy) = +pi/2 (12 o'clock)
        const theta = Math.atan2(-dy, dx);
        const relAngle = theta - azRad;

        let rCol = format === "dvdr" ? 17 : 8;
        let gCol = format === "dvdr" ? 18 : 10;
        let bCol = format === "dvdr" ? 26 : 15;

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
          const ri = Math.min(R - 1, Math.max(0, Math.floor(rNorm * R)));
          let sampleTheta = (theta - spinRad + shearRad * rNorm * 0.12) % twoPi;
          if (sampleTheta < 0) sampleTheta += twoPi;
          const ai = Math.min(A - 1, Math.floor((sampleTheta / twoPi) * A));
          const cellIdx = ri * A + ai;
          const brightness = field.field[cellIdx];

          if (brightness > 0.02) {
            const tintCode = field.tintMap[cellIdx] ?? 0;
            const zMm = field.depthMap[cellIdx] ?? 0;
            const tangentialAlignment = Math.pow(Math.abs(Math.sin(relAngle)), 0.62);
            const waveRaw =
              455 +
              Math.sin(relAngle + tiltFactor * 1.45 + zMm * 0.045) * 95 +
              rNorm * 38 +
              (TINT_WAVE_SHIFT_NM[tintCode] ?? 0);
            const [sr, sg, sb] = wavelengthToRgb(Math.max(400, Math.min(690, waveRaw)));
            const gain = brightness * (0.48 + 0.88 * tangentialAlignment);
            // Neutral silver mixes spectral highlight with crisp white luminance
            const whiteMix = tintCode === 0 ? 0.34 : 0.12;
            rCol += (sr * (1 - whiteMix) + whiteMix) * gain * 242;
            gCol += (sg * (1 - whiteMix) + whiteMix) * gain * 242;
            bCol += (sb * (1 - whiteMix) + whiteMix) * gain * 250;
          }

          // Fine concentric optical spiral shimmer
          const groove = Math.sin(rPx * 1.65) * 0.028;
          rCol += groove * 72;
          gCol += groove * 84;
          bCol += groove * 104;
        }

        // Specular bevel on outer edge and hub ring
        if (rMm > 58.9 || Math.abs(rMm - 23.0) < 0.45) {
          rCol += 30;
          gCol += 36;
          bCol += 48;
        }

        data[idx] = Math.max(0, Math.min(255, Math.round(rCol)));
        data[idx + 1] = Math.max(0, Math.min(255, Math.round(gCol)));
        data[idx + 2] = Math.max(0, Math.min(255, Math.round(bCol)));
        data[idx + 3] = 255;
      }
    }

    ctx.putImageData(img, 0, 0);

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
          // Vertical drag tilts camera elevation smoothly inside top hemisphere [24°, 86°]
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
