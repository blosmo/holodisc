import { useEffect, useRef } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import { sampleField, type MultiviewField } from "@holodisc/optical/multiview";

interface OpticalDiscCanvasProps {
  field: MultiviewField;
  format: DiscFormat;
  tiltDeg: number;
  azimuthDeg: number;
  onTiltChange: (tiltDeg: number, azimuthDeg: number) => void;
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

export function OpticalDiscCanvas({
  field,
  format,
  tiltDeg,
  azimuthDeg,
  onTiltChange,
}: OpticalDiscCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const dragRef = useRef<{ x: number; y: number; tilt: number; az: number } | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const size = 480;
    canvas.width = size;
    canvas.height = size;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const img = ctx.createImageData(size, size);
    const data = img.data;
    const cx = size / 2;
    const cy = size / 2;
    const outerPx = size * 0.46;
    const mmPerPx = 60.0 / outerPx;
    const azRad = (azimuthDeg * Math.PI) / 180;
    const tiltFactor = tiltDeg / 35.0;

    for (let y = 0; y < size; y++) {
      const dy = y - cy;
      for (let x = 0; x < size; x++) {
        const dx = x - cx;
        const rPx = Math.hypot(dx, dy);
        const rMm = rPx * mmPerPx;
        const idx = (y * size + x) * 4;

        // Outside disc or inside center spindle hole (7.5 mm radius)
        if (rMm > 60.0 || rMm < 7.5) {
          data[idx + 3] = 0;
          continue;
        }

        // Clamping hub ring (7.5 - 22.5 mm)
        if (rMm < 22.5) {
          const shade = rMm < 16.5 ? 24 : 36;
          data[idx] = shade;
          data[idx + 1] = shade + 3;
          data[idx + 2] = shade + 9;
          data[idx + 3] = 230;
          continue;
        }

        const theta = Math.atan2(dy, dx);
        const relAngle = theta - azRad;

        // Subtle polycarbonate base reflectance:
        // BD-R (0.32 um) traps radial first-order glare under TIR (jet obsidian).
        // DVD-R (0.74 um) diffracts visible radial rainbow background.
        let rCol = format === "dvdr" ? 18 : 11;
        let gCol = format === "dvdr" ? 19 : 13;
        let bCol = format === "dvdr" ? 26 : 19;

        if (format === "dvdr" && rMm >= 24.0 && rMm <= 58.0) {
          const bgWave = 420 + (((Math.cos(relAngle * 2) * 0.5 + 0.5) * 240 + rMm * 3) % 260);
          const [br, bg, bb] = wavelengthToRgb(bgWave);
          const bgGlow = 0.24 * Math.pow(Math.abs(Math.cos(relAngle)), 1.6);
          rCol += br * bgGlow * 170;
          gCol += bg * bgGlow * 170;
          bCol += bb * bgGlow * 170;
        }

        if (rMm >= field.rMinMm && rMm <= field.rMaxMm) {
          const sampleTheta = theta + azRad * 0.35;
          const brightness = sampleField(field, rMm, sampleTheta);

          // Tangential grating diffraction sheen modulated by tilt angle
          const tangentialAlignment = Math.pow(Math.abs(Math.sin(relAngle)), 0.75);
          const waveNm =
            430 +
            ((Math.sin(relAngle + tiltFactor * 1.4) * 0.5 + 0.5) * 210 +
              ((rMm - 24) / 34) * 45);
          const [sr, sg, sb] = wavelengthToRgb(Math.max(400, Math.min(680, waveNm)));
          const gain = brightness * (0.45 + 0.85 * tangentialAlignment);

          rCol += sr * gain * 235;
          gCol += sg * gain * 235;
          bCol += sb * gain * 245;

          // Fine concentric spiral micro-groove shimmer
          const groove = Math.sin(rPx * 1.9) * 0.04;
          rCol += groove * 80;
          gCol += groove * 90;
          bCol += groove * 110;
        }

        // Crisp bevel on outer rim and hub boundary
        if (rMm > 58.8 || Math.abs(rMm - 23.0) < 0.5) {
          rCol += 28;
          gCol += 32;
          bCol += 44;
        }

        data[idx] = Math.max(0, Math.min(255, Math.round(rCol)));
        data[idx + 1] = Math.max(0, Math.min(255, Math.round(gCol)));
        data[idx + 2] = Math.max(0, Math.min(255, Math.round(bCol)));
        data[idx + 3] = 255;
      }
    }

    ctx.putImageData(img, 0, 0);
  }, [field, format, tiltDeg, azimuthDeg]);

  return (
    <canvas
      ref={canvasRef}
      className="disc-canvas"
      onPointerDown={(e) => {
        e.currentTarget.setPointerCapture(e.pointerId);
        dragRef.current = { x: e.clientX, y: e.clientY, tilt: tiltDeg, az: azimuthDeg };
      }}
      onPointerMove={(e) => {
        if (!dragRef.current) return;
        const dx = e.clientX - dragRef.current.x;
        const dy = e.clientY - dragRef.current.y;
        const nextAz = (dragRef.current.az + dx * 0.6 + 360) % 360;
        const nextTilt = Math.max(-25, Math.min(25, dragRef.current.tilt + dy * 0.25));
        onTiltChange(nextTilt, nextAz);
      }}
      onPointerUp={(e) => {
        e.currentTarget.releasePointerCapture(e.pointerId);
        dragRef.current = null;
      }}
    />
  );
}
