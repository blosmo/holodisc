import { useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { IsoPlan } from "@holodisc/optical/isoWriter";
import type { BurnProgress, BurnSpeed, DiscProbe, OpticalDrive } from "../tauriBridge";
import { IconClose, IconFlame, IconHelp } from "./Icons";

interface BurnSheetModalProps {
  open: boolean;
  title: string;
  format: DiscFormat;
  isoPlan: IsoPlan | null;
  drives: OpticalDrive[];
  selectedDriveId: string;
  probe: DiscProbe | null;
  speed: BurnSpeed;
  ejectAfter: boolean;
  busyMessage: string | null;
  burnProgress: BurnProgress | null;
  viewingInstruction: string;
  isTauri: boolean;
  onSelectDrive: (id: string) => void;
  onRefreshDrives: () => void;
  onEjectDrive: () => void;
  onSpeedChange: (speed: BurnSpeed) => void;
  onEjectAfterChange: (v: boolean) => void;
  onStartBurn: () => void;
  onCancelBurn: () => void;
  onClose: () => void;
}

function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

function estimateBurnTime(totalBytes: number, format: DiscFormat, speed: BurnSpeed): string {
  const baseMBs = format === "dvdr" ? 1.385 : 4.495;
  const mult =
    speed === "x2" ? 2 : speed === "x4" ? 4 : speed === "x6" ? 6 : speed === "x8" ? 8 : 6;
  const secs = Math.max(2, Math.round(totalBytes / (baseMBs * mult * 1_000_000)));
  if (secs < 60) return `~${secs}s`;
  const mins = Math.round(secs / 60);
  return `~${mins}m`;
}

export function BurnSheetModal({
  open,
  title,
  format,
  isoPlan,
  drives,
  selectedDriveId,
  probe,
  speed,
  ejectAfter,
  busyMessage,
  burnProgress,
  viewingInstruction,
  isTauri,
  onSelectDrive,
  onRefreshDrives,
  onEjectDrive,
  onSpeedChange,
  onEjectAfterChange,
  onStartBurn,
  onCancelBurn,
  onClose,
}: BurnSheetModalProps) {
  // Interactive camera angle for simulated laser burn view (clamped to top hemisphere: never shows underside)
  const [camRotX, setCamRotX] = useState(42);
  const [camRotZ, setCamRotZ] = useState(0);
  const dragRef = useRef<{ x: number; y: number; rx: number; rz: number } | null>(null);

  if (!open) return null;

  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);
  const isActive = isBurning || busyMessage !== null;
  const progressPct =
    burnProgress && burnProgress.totalClusters > 0
      ? Math.min(100, Math.round((burnProgress.clustersWritten / burnProgress.totalClusters) * 100))
      : 0;
  const currentRadius = burnProgress?.radiusMm ?? 24.0;
  const laserPct = Math.max(0, Math.min(100, ((currentRadius - 24) / 34) * 100));
  const selectedDrive = drives.find((d) => d.id === selectedDriveId);

  return (
    <div className="modal-backdrop" role="dialog" aria-modal="true" aria-label="Burn Disc">
      <div className="modal-card modal-burn">
        <div className="modal-header">
          <h2>{isActive ? `Burning ${title}` : `Burn ${title}`}</h2>
          <button
            type="button"
            className="icon-btn"
            onClick={onClose}
            disabled={isActive}
            aria-label="Close burn sheet"
          >
            <IconClose />
          </button>
        </div>

        <div className="burn-modal-body">
          {/* Interactive Simulated Laser Burn Stage (top-hemisphere clamped, never shows underside) */}
          <div
            className="laser-stage"
            onPointerDown={(e) => {
              e.currentTarget.setPointerCapture(e.pointerId);
              dragRef.current = { x: e.clientX, y: e.clientY, rx: camRotX, rz: camRotZ };
            }}
            onPointerMove={(e) => {
              if (!dragRef.current) return;
              const dx = e.clientX - dragRef.current.x;
              const dy = e.clientY - dragRef.current.y;
              setCamRotZ((dragRef.current.rz + dx * 0.5) % 360);
              // Clamp tilt strictly inside [10°, 74°] so the underside of the disc is never visible
              setCamRotX(Math.max(10, Math.min(74, dragRef.current.rx + dy * 0.35)));
            }}
            onPointerUp={(e) => {
              e.currentTarget.releasePointerCapture(e.pointerId);
              dragRef.current = null;
            }}
          >
            <div
              className={`laser-disc ${isActive ? "laser-disc-spinning" : ""}`}
              style={{
                transform: `rotateX(${camRotX.toFixed(1)}deg) rotateZ(${camRotZ.toFixed(1)}deg)`,
              }}
            >
              <div
                className="laser-written-band"
                style={{
                  inset: `${Math.max(4, 30 - laserPct * 0.26)}%`,
                  opacity: isActive || burnProgress?.stage === "completed" ? 0.9 : 0.25,
                }}
              />
              <div className="laser-hub" />
              {isActive && (
                <div
                  className="laser-beam-spot"
                  style={{
                    left: `${50 + (20 + laserPct * 0.27)}%`,
                  }}
                />
              )}
            </div>
            <div className="laser-stage-caption">
              Drag to orbit laser view · {currentRadius.toFixed(1)} mm ·{" "}
              {format === "dvdr" ? "650 nm DVD-R" : "405 nm BD-R"}
            </div>
          </div>

          {/* Drive & Media Configuration */}
          <div className="burn-controls-col">
            <div className="section">
              <div className="field-header hover-tools-container">
                <span className="field-label-group">
                  <span>Optical Drive (Win32 SPTI)</span>
                  <button
                    type="button"
                    className="icon-ghost hover-only-tool"
                    title="Select a physical USB Blu-ray/DVD writer or Virtual Dry-Run burner"
                  >
                    <IconHelp size={12} />
                  </button>
                </span>
              </div>
              <select
                value={selectedDriveId}
                onChange={(e) => onSelectDrive(e.target.value)}
                disabled={isActive}
              >
                {drives.map((d) => (
                  <option key={d.id} value={d.id}>
                    {d.displayName}
                  </option>
                ))}
              </select>
              <div className="segmented">
                <button type="button" className="btn" onClick={onRefreshDrives} disabled={isActive}>
                  Refresh Drives
                </button>
                <button
                  type="button"
                  className="btn"
                  onClick={onEjectDrive}
                  disabled={isActive || !isTauri || selectedDrive?.isVirtual}
                >
                  Eject Tray
                </button>
              </div>
            </div>

            {probe && (
              <div className="probe-grid">
                <div>
                  <div className="metric-label">Profile</div>
                  <div className="metric-value">{probe.profileName}</div>
                </div>
                <div>
                  <div className="metric-label">Disc</div>
                  <div className="metric-value">{probe.isBlank ? "Blank (Ready)" : "Not Blank"}</div>
                </div>
                <div>
                  <div className="metric-label">Size / Est. Time</div>
                  <div className="metric-value">
                    {isoPlan
                      ? `${formatBytes(isoPlan.totalBytes)} · ${estimateBurnTime(isoPlan.totalBytes, format, speed)}`
                      : "—"}
                  </div>
                </div>
                <div>
                  <div className="metric-label">Spare Areas</div>
                  <div className="metric-value">
                    {probe.zeroSpareAreas ? "None (Valid)" : "Formatted"}
                  </div>
                </div>
              </div>
            )}

            {probe?.warning && <div className="notice notice-warn">{probe.warning}</div>}

            <div className="burn-speed-row">
              <div className="field-row">
                <div className="field-header">
                  <span>Write Speed</span>
                </div>
                <select
                  value={speed}
                  onChange={(e) => onSpeedChange(e.target.value as BurnSpeed)}
                  disabled={isActive}
                >
                  <option value="x2">2× (Highest clarity)</option>
                  <option value="x4">4× (Recommended)</option>
                  <option value="x6">6×</option>
                  <option value="x8">8× (DVD-R)</option>
                  <option value="max">Drive maximum</option>
                </select>
              </div>

              <label className="checkbox-row">
                <input
                  type="checkbox"
                  checked={ejectAfter}
                  onChange={(e) => onEjectAfterChange(e.target.checked)}
                  disabled={isActive}
                />
                Eject disc when done
              </label>
            </div>

            {(busyMessage || burnProgress) && (
              <div className="burn-progress-card">
                {busyMessage && <div className="metric-label">{busyMessage}</div>}
                {burnProgress && (
                  <>
                    <div className="progress-track">
                      <div className="progress-fill" style={{ width: `${progressPct}%` }} />
                    </div>
                    <div className="field-header">
                      <span>{burnProgress.message}</span>
                      <strong>{progressPct}%</strong>
                    </div>
                    <div className="burn-telemetry-inline">
                      <span>
                        {burnProgress.clustersWritten} / {burnProgress.totalClusters} clusters
                      </span>
                      <span>{burnProgress.speedMbS.toFixed(1)} MB/s</span>
                      <span>{burnProgress.radiusMm.toFixed(2)} mm</span>
                    </div>
                  </>
                )}
              </div>
            )}

            {burnProgress?.stage === "completed" && (
              <div className="notice notice-ok">{viewingInstruction}</div>
            )}
          </div>
        </div>

        <div className="modal-footer">
          {isBurning ? (
            <button type="button" className="btn btn-danger" onClick={onCancelBurn}>
              Cancel Burn
            </button>
          ) : (
            <button type="button" className="btn" onClick={onClose} disabled={busyMessage !== null}>
              Close
            </button>
          )}
          <button
            type="button"
            className="btn btn-primary"
            onClick={onStartBurn}
            disabled={!isoPlan || isActive || (probe !== null && !probe.ready)}
          >
            <IconFlame size={14} />
            {selectedDrive?.isVirtual ? "Run Virtual Dry-Run" : "Burn Physical Disc"}
          </button>
        </div>
      </div>
    </div>
  );
}
