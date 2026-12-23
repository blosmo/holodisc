import { useState } from "react";
import { dvdGeometry, type DvdCalibration as Measurements } from "@holodisc/optical/dvd";

type Settings = { dvdCalibration?: Measurements; dvdContrast?: boolean };

export function DvdCalibration({ value, onChange }: {
  value: Settings;
  onChange: (patch: Settings) => void;
}) {
  const applied = value.dvdCalibration;
  const [radius, setRadius] = useState(applied?.innerRadiusMm.toString() ?? "");
  const [pitch, setPitch] = useState(applied?.trackPitchUm.toString() ?? "");
  const measurements = { innerRadiusMm: Number(radius), trackPitchUm: Number(pitch) };
  let valid = true;
  try { dvdGeometry(measurements); } catch { valid = false; }

  return <details className="burn-cal-block" open={Boolean(applied || value.dvdContrast)}>
    <summary>DVD calibration</summary>
    <label className="checkbox-row">
      <input type="checkbox" checked={Boolean(value.dvdContrast)}
        onChange={event => onChange({ dvdContrast: event.target.checked })} />
      Experimental DVD contrast
    </label>
    <p>Use only measurements from this disc batch.</p>
    <label>Inner radius (mm)
      <input type="number" min="23.9" max="24.1" step="any" placeholder="23.9–24.1"
        value={radius} onChange={event => setRadius(event.target.value)} />
    </label>
    <label>Track pitch (µm)
      <input type="number" min="0.73" max="0.75" step="any" placeholder="0.73–0.75"
        value={pitch} onChange={event => setPitch(event.target.value)} />
    </label>
    {applied && <p>Measured geometry · {applied.innerRadiusMm} mm · {applied.trackPitchUm} µm</p>}
    <div className="burn-cal-btns">
      <button type="button" className="btn btn-compact" onClick={() => {
        setRadius("");
        setPitch("");
        onChange({ dvdCalibration: undefined, dvdContrast: false });
      }}>Reset</button>
      <button type="button" className="btn btn-compact" disabled={!valid}
        onClick={() => onChange({ dvdCalibration: measurements })}>Apply</button>
    </div>
  </details>;
}
