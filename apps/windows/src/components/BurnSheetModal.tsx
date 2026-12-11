import { useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { IsoPlan, MediaPosition } from "@holodisc/optical/isoWriter";
import type { RenderStyle, SpanOption } from "../lib/studioTypes";
import { openExternalUrl, type BurnProgress, type BurnSpeed, type DiscProbe, type OpticalDrive } from "../tauriBridge";
import {
  IconArrowUpRight,
  IconChevronDown,
  IconChevronRight,
  IconDisc,
  IconFlame,
  IconHelp,
  IconReset,
} from "./Icons";

interface BurnSheetModalProps {
  open: boolean;
  title: string;
  format: DiscFormat;
  renderStyle: RenderStyle;
  has3DModel: boolean;
  span: SpanOption;
  isoPlan: IsoPlan | null;
  mediaBytes: number;
  mediaPosition: MediaPosition;
  drives: OpticalDrive[];
  selectedDriveId: string;
  probe: DiscProbe | null;
  speed: BurnSpeed;
  ejectAfter: boolean;
  busyMessage: string | null;
  burnProgress: BurnProgress | null;
  viewingInstruction: string;
  isTauri: boolean;
  onSpanChange: (span: SpanOption) => void;
  onUseStereo3D: () => void;
  onSelectDrive: (id: string) => void;
  onRefreshDrives: () => void;
  onEjectDrive: () => void;
  onSpeedChange: (speed: BurnSpeed) => void;
  onEjectAfterChange: (v: boolean) => void;
  onExportIso: () => void;
  onStartBurn: () => void;
  onCancelBurn: () => void;
  onClose: () => void;
}

const RENDER_STYLE_LABELS: Record<RenderStyle, string> = {
  stereoParallax3D: "3D Stereo",
  sculpted3D: "3D Sculpted",
  crispHologram: "2D Crisp",
};

function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

function estimateBurnSeconds(
  totalBytes: number,
  format: DiscFormat,
  speed: BurnSpeed,
  probe: DiscProbe | null,
): number {
  const oneX = format === "dvdr" ? 1.385 : 4.495;
  const maxX = probe?.maxWriteSpeedX ?? (format === "dvdr" ? 8 : 6);
  const mult =
    speed === "x2" ? 2 : speed === "x4" ? 4 : speed === "x6" ? 6 : speed === "x8" ? 8 : maxX;
  const mbps = oneX * mult;
  return Math.max(1, totalBytes / 1_048_576 / mbps);
}

function formatDuration(secs: number): string {
  if (secs < 90) return `~${Math.max(1, Math.round(secs))} sec`;
  if (secs >= 600) return `~${Math.round(secs / 60)} min`;
  const halves = Math.round(secs / 30) / 2;
  return halves === Math.floor(halves) ? `~${halves} min` : `~${halves.toFixed(1)} min`;
}

function speedLabel(speed: BurnSpeed, maxX?: number | null): string {
  if (speed === "x2") return "2×";
  if (speed === "x4") return "4×";
  if (speed === "x6") return "6×";
  if (speed === "x8") return "8×";
  return maxX ? `Max (${maxX}×)` : "Max";
}

export function BurnSheetModal({
  open,
  title,
  format,
  renderStyle,
  has3DModel,
  span,
  isoPlan,
  mediaBytes,
  mediaPosition,
  drives,
  selectedDriveId,
  probe,
  speed,
  ejectAfter,
  busyMessage,
  burnProgress,
  viewingInstruction,
  isTauri,
  onSpanChange,
  onUseStereo3D,
  onSelectDrive,
  onRefreshDrives,
  onEjectDrive,
  onSpeedChange,
  onEjectAfterChange,
  onExportIso,
  onStartBurn,
  onCancelBurn,
  onClose,
}: BurnSheetModalProps) {
  // Interactive 3D laser stage camera strictly clamped to top hemisphere (10..74 deg)
  const [camRotX, setCamRotX] = useState(52);
  const [camRotZ, setCamRotZ] = useState(-16);
  const [showAdvanced, setShowAdvanced] = useState(false);
  const dragRef = useRef<{ x: number; y: number; rx: number; rz: number } | null>(null);

  if (!open) return null;

  const isCompleted = burnProgress?.stage === "completed";
  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);
  const isActive = isBurning || busyMessage !== null;
  const sessionActive = isActive || burnProgress !== null;

  const selectedDrive = drives.find((d) => d.id === selectedDriveId);
  const isVirtual = selectedDrive?.isVirtual ?? true;

  const progressPct =
    isCompleted
      ? 100
      : burnProgress && burnProgress.totalClusters > 0
        ? Math.min(100, Math.round((burnProgress.clustersWritten / burnProgress.totalClusters) * 100))
        : 0;

  const coveredStartMm = isoPlan?.coveredRadiusMm[0] ?? 24.0;
  const coveredEndMm = isoPlan?.coveredRadiusMm[1] ?? 58.0;
  const coveredWidthMm = Math.max(0, coveredEndMm - coveredStartMm);
  const currentRadius = burnProgress?.radiusMm ?? coveredStartMm;
  const laserPct = Math.max(0, Math.min(100, ((currentRadius - 24) / 34) * 100));
  const holoWidthPct = Math.max(10, Math.min(76, (coveredWidthMm / 34) * 76));

  const estSeconds = isoPlan ? estimateBurnSeconds(isoPlan.totalBytes, format, speed, probe) : 0;
  const estDuration = isoPlan ? formatDuration(estSeconds) : "—";
  const estSize = isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow";

  const headerTitle = sessionActive
    ? isCompleted
      ? isVirtual
        ? "Virtual Dry-Run Complete"
        : "Burn Complete"
      : isVirtual
        ? "Virtual Laser Dry-Run"
        : "Burning Hologram Disc"
    : "Burn Disc";

  return (
    <div className="modal-backdrop" role="dialog" aria-modal="true" aria-label="Burn Disc">
      <div className="modal-card modal-burn-mac">
        {/* Header — matches macOS BurnSheetView.swift */}
        <div className="burn-mac-header hover-tools-container">
          <div className="burn-mac-icon">
            <IconDisc size={18} />
          </div>
          <div className="burn-mac-header-text">
            <h2>{headerTitle}</h2>
            <div className="burn-mac-subtitle">
              <span>
                {title || "HOLODISC"} · {RENDER_STYLE_LABELS[renderStyle]} · {estSize} (
                {estDuration} at {speedLabel(speed, probe?.maxWriteSpeedX)})
              </span>
              <button
                type="button"
                className="icon-ghost hover-only-tool"
                title={viewingInstruction}
                aria-label="Viewing tip"
              >
                <IconHelp size={12} />
              </button>
            </div>
          </div>
        </div>

        <div className="insp-divider" />

        {/* Body swaps cleanly between Pre-Burn Setup and Full-Width Immersive Laser Chamber */}
        {sessionActive ? (
          <div className="burn-mac-active-body">
            <div
              className="laser-chamber"
              onPointerDown={(e) => {
                e.currentTarget.setPointerCapture(e.pointerId);
                dragRef.current = { x: e.clientX, y: e.clientY, rx: camRotX, rz: camRotZ };
              }}
              onPointerMove={(e) => {
                if (!dragRef.current) return;
                const dx = e.clientX - dragRef.current.x;
                const dy = e.clientY - dragRef.current.y;
                setCamRotZ((dragRef.current.rz + dx * 0.5) % 360);
                setCamRotX(Math.max(10, Math.min(74, dragRef.current.rx + dy * 0.35)));
              }}
              onPointerUp={(e) => {
                e.currentTarget.releasePointerCapture(e.pointerId);
                dragRef.current = null;
              }}
            >
              {/* Minimal corner optical readouts matching macOS BurnSheetView */}
              <div className="chamber-pill chamber-tl">
                <span
                  className={`drive-dot ${isCompleted ? "drive-dot-ready" : isActive ? "drive-dot-active" : ""}`}
                />
                <span>
                  {format === "dvdr" ? "650 nm" : "405 nm"} {isVirtual ? "Dry-Run" : "Laser"} ·{" "}
                  {speedLabel(speed, probe?.maxWriteSpeedX)}
                </span>
              </div>

              <div className="chamber-pill chamber-tr">
                r {currentRadius.toFixed(1)} / {coveredEndMm.toFixed(1)} mm
              </div>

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
                    opacity: isActive || isCompleted ? 0.92 : 0.25,
                  }}
                />
                <div className="laser-hub" />
                {isActive && (
                  <div
                    className="laser-beam-spot"
                    style={{ left: `${50 + (20 + laserPct * 0.27)}%` }}
                  />
                )}
              </div>

              <div className="chamber-pill chamber-bl">
                {busyMessage ? "Preparing stream…" : `${progressPct}%`}
              </div>
            </div>

            {/* Progress / Completion Card */}
            {isCompleted && burnProgress ? (
              <div className="notice notice-ok">
                <strong>{burnProgress.message}</strong>
                <div style={{ marginTop: 4 }}>{viewingInstruction}</div>
              </div>
            ) : (
              <div className="burn-progress-card">
                <div className="progress-track">
                  <div className="progress-fill" style={{ width: `${progressPct}%` }} />
                </div>
                <div className="field-header">
                  <span>{busyMessage ?? burnProgress?.message ?? "Initializing burner…"}</span>
                  <strong>{progressPct}%</strong>
                </div>
                {burnProgress && (
                  <div className="burn-telemetry-inline">
                    <span>
                      {burnProgress.clustersWritten.toLocaleString()} /{" "}
                      {burnProgress.totalClusters.toLocaleString()} clusters
                    </span>
                    <span>{burnProgress.speedMbS.toFixed(1)} MB/s</span>
                    <span>{Math.round(burnProgress.elapsedSecs)}s elapsed</span>
                  </div>
                )}
              </div>
            )}
          </div>
        ) : (
          <div className="burn-mac-setup-body">
            {/* 1. Readiness Banners */}
            {!isTauri ? (
              <div className="notice">
                Browser preview mode — run the Windows desktop app for direct Win32 SCSI SPTI burning.
              </div>
            ) : isVirtual ? (
              <div className="banner-row banner-warn">
                <span>No USB BD-R drive — Dry-Run simulates the burn in memory.</span>
                <button
                  type="button"
                  className="btn btn-compact"
                  onClick={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
                >
                  <span>Hardware Guide</span>
                  <IconArrowUpRight size={11} />
                </button>
              </div>
            ) : probe?.ready ? (
              <div className="banner-row banner-ok">
                <span>
                  Ready · Blank {probe.profileName} in {selectedDrive?.displayName}.
                </span>
              </div>
            ) : (
              <div className="banner-row banner-warn">
                <span>
                  {probe?.warning ??
                    `Insert a blank 25 GB BD-R or 4.7 GB DVD-R into ${selectedDrive?.displayName ?? "your optical drive"}.`}
                </span>
              </div>
            )}

            {renderStyle !== "stereoParallax3D" && has3DModel && (
              <div className="banner-row banner-warn">
                <span>
                  Render style is {RENDER_STYLE_LABELS[renderStyle]} — switch to 3D Stereo for
                  binocular depth parallax.
                </span>
                <button type="button" className="btn btn-compact" onClick={onUseStereo3D}>
                  Use 3D Stereo
                </button>
              </div>
            )}

            {!isVirtual && speed === "max" && (
              <div className="banner-row banner-warn">
                <span>
                  Max write speed can soften fine 3D diffraction gratings. 2× or 4× gives the
                  sharpest holograms.
                </span>
                <button
                  type="button"
                  className="btn btn-compact"
                  onClick={() => onSpeedChange("x4")}
                >
                  Use 4×
                </button>
              </div>
            )}

            {/* 2. Optical Drive Picker Row */}
            <div className="burn-drive-row">
              <span className="inline-label">Optical Drive</span>
              <select
                aria-label="Optical Drive"
                value={selectedDriveId}
                onChange={(e) => onSelectDrive(e.target.value)}
                style={{ flex: 1 }}
              >
                {drives.map((d) => (
                  <option key={d.id} value={d.id}>
                    {d.displayName}
                  </option>
                ))}
              </select>
              <button
                type="button"
                className="icon-btn"
                onClick={onRefreshDrives}
                title="Refresh optical drives"
                aria-label="Refresh drives"
              >
                <IconReset size={13} />
              </button>
              {!isVirtual && (
                <button
                  type="button"
                  className="btn btn-compact"
                  onClick={onEjectDrive}
                  title="Eject disc tray"
                >
                  Eject
                </button>
              )}
            </div>

            {/* 3. Burn Coverage Segmented Row (Quick 7 mm | Half 20 mm | Full 34 mm) */}
            <div className="field-row hover-tools-container">
              <div className="field-header">
                <span className="field-label-group">
                  <span>Burn Coverage</span>
                  <button
                    type="button"
                    className="icon-ghost hover-only-tool"
                    title="How wide a ring of the disc gets written. Full 34 mm gives true 1:1 proportions."
                    aria-label="Help: Burn Coverage"
                  >
                    <IconHelp size={12} />
                  </button>
                </span>
                <strong>{estSize}</strong>
              </div>
              <div className="mac-seg-track mac-seg-3">
                {(
                  [
                    ["quickRing", "Quick 7 mm"],
                    ["halfDisc", "Half 20 mm"],
                    ["full", "Full 34 mm"],
                  ] as const
                ).map(([opt, label]) => (
                  <button
                    key={opt}
                    type="button"
                    className={`mac-seg-btn ${span === opt ? "mac-seg-active" : ""}`}
                    onClick={() => onSpanChange(opt)}
                  >
                    {label}
                  </button>
                ))}
              </div>
              {span === "quickRing" && (
                <div className="burn-caption">
                  Fits the full disc design radially into a {coveredWidthMm.toFixed(1)} mm test ring
                  ({estDuration}). Choose Full 34 mm for true 1:1 proportions.
                </div>
              )}
            </div>

            {/* 4. Write Speed Segmented Row (2x | 4x | 6x | Max) */}
            <div className="field-row hover-tools-container">
              <div className="field-header">
                <span className="field-label-group">
                  <span>Write Speed</span>
                  <button
                    type="button"
                    className="icon-ghost hover-only-tool"
                    title="2× gives the sharpest diffraction; 4× is recommended for clean BD-R burns."
                    aria-label="Help: Write Speed"
                  >
                    <IconHelp size={12} />
                  </button>
                </span>
                {probe?.maxWriteSpeedX && <span>Drive max {probe.maxWriteSpeedX}×</span>}
              </div>
              <div className="mac-seg-track mac-seg-4">
                {(["x2", "x4", "x6", "max"] as const).map((sp) => (
                  <button
                    key={sp}
                    type="button"
                    className={`mac-seg-btn ${speed === sp ? "mac-seg-active" : ""}`}
                    onClick={() => onSpeedChange(sp)}
                  >
                    {speedLabel(sp, probe?.maxWriteSpeedX)}
                  </button>
                ))}
              </div>
            </div>

            {coveredWidthMm < 3.0 && !isVirtual && (
              <div className="banner-row banner-warn">
                <span>
                  Written band is only {coveredWidthMm.toFixed(2)} mm wide — choose Quick 7 mm, Half
                  20 mm, or Full 34 mm for a visible hologram.
                </span>
              </div>
            )}

            {/* 5. Radial Disc Map Card */}
            <div className="burn-map-card">
              <div className="field-header" style={{ marginBottom: 6 }}>
                <span>Radial Disc Map</span>
                <strong>
                  {coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm
                </strong>
              </div>
              <div className="radial-bar" aria-label="Radial disc map">
                <div className="radial-seg radial-hub" style={{ width: "22%" }}>
                  Hub
                </div>
                {mediaBytes > 0 && mediaPosition === "inner" && (
                  <div className="radial-seg radial-media" style={{ width: "14%" }}>
                    Media
                  </div>
                )}
                <div className="radial-seg radial-holo" style={{ width: `${holoWidthPct}%` }}>
                  Hologram ({coveredWidthMm.toFixed(1)} mm)
                </div>
                {mediaBytes > 0 && mediaPosition === "outer" && (
                  <div className="radial-seg radial-media" style={{ width: "14%" }}>
                    Media
                  </div>
                )}
              </div>
            </div>

            {/* 6. Collapsible Advanced Options */}
            <div>
              <button
                type="button"
                className="disclosure-btn"
                onClick={() => setShowAdvanced((v) => !v)}
                aria-expanded={showAdvanced}
              >
                {showAdvanced ? <IconChevronDown size={12} /> : <IconChevronRight size={12} />}
                <span>Advanced Options &amp; Diagnostics</span>
              </button>

              {showAdvanced && (
                <div className="burn-advanced-box">
                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={ejectAfter}
                      onChange={(e) => onEjectAfterChange(e.target.checked)}
                    />
                    Eject disc when burn completes
                  </label>
                  {probe && (
                    <div className="burn-telemetry-inline">
                      <span>Profile: {probe.profileName}</span>
                      <span>Spare Areas: {probe.zeroSpareAreas ? "None (Valid)" : "Formatted"}</span>
                    </div>
                  )}
                  <button
                    type="button"
                    className="btn btn-compact"
                    onClick={onExportIso}
                    disabled={!isoPlan}
                    style={{ alignSelf: "flex-start" }}
                  >
                    Export .ISO Image Instead…
                  </button>
                </div>
              )}
            </div>
          </div>
        )}

        <div className="insp-divider" />

        {/* Footer Bar — matches macOS BurnSheetView.swift */}
        <div className="modal-footer burn-mac-footer">
          {isActive ? (
            <button type="button" className="btn btn-danger" onClick={onCancelBurn}>
              Cancel Burn
            </button>
          ) : (
            <button type="button" className="btn" onClick={onClose}>
              {isCompleted ? "Done" : "Close"}
            </button>
          )}
          {!sessionActive && (
            <button
              type="button"
              className="btn btn-primary"
              onClick={onStartBurn}
              disabled={!isoPlan || (probe !== null && !probe.ready)}
            >
              <IconFlame size={14} />
              {isVirtual ? "Run Dry-Run" : "Burn Disc"}
            </button>
          )}
        </div>
      </div>
    </div>
  );
}
