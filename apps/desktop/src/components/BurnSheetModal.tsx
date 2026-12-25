import { imageForSubmission, type StudioImage } from "../lib/studioBurn";
import { BurnDetails } from "./BurnHistory";
import { blankArtwork, stagingBytes, storageIssue } from "../lib/burnPreflight";
import type { DiscProfile } from "@holodisc/optical/discProfiles";
import { DiscProfilePicker } from "./DiscProfiles";
import { MediaStock } from "./MediaStock";
import { setupCopy, unknownBluray } from "../lib/discSetup";
import { burnReport, compatibilityUrl, discAdvice, dvdCloseFailed } from "../lib/burnReport";
import { blankForJob, effectiveWriteSpeed, writeSpeedOptions, type PrintQueueControls } from "../lib/printQueue";
import { guidedTestPlan } from "../lib/guidedTest";
import { profileKey, type DriveProfile } from "../lib/driveProfiles";
import { driveReadiness } from "../lib/driveReadiness";
import { CalibrationSteps, FiveRingDiagram, ConfirmPhotoTrial, useDriveCalibration, RecordDriveTest, type DriveTestResult } from "./DriveCalibration";
import { parallaxSummary, type ParallaxReport } from "../lib/parallax";
import { batchHint, bdGeometry, matchMediaId } from "@holodisc/optical/bdStock";
import { CD_CALIBRATION_SPOKE } from "@holodisc/optical/cd";
import { useEffect, useMemo, useRef, useState } from "react";
import { BurnProgressCard, LaserChamber, restingCamera, useElapsedSecs, type ChamberCamera } from "./BurnStage";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { IsoPlan, MediaPosition } from "@holodisc/optical/isoWriter";
import type { ComposedStudioField } from "../lib/studioEngine";
import type { MediaPreset, RenderStyle, SpanOption, TileGridConfig } from "../lib/studioTypes";
import {
  computeTileWallMetrics,
  findNextPendingTile,
  isTileWallActive,
  tileLabel,
  type TileInfo,
} from "../lib/tileWall";
import {
  openExternalUrl,
  stagingFreeBytes,
  isTauriRuntime,
  opticalImageInfo,
  type BurnProgress,
  type BurnSpeed,
  type DiscProbe,
  type HostPlatformInfo,
  type OpticalDrive,
} from "../tauriBridge";
import { fullCoverageLabel, fullCoverageMm } from "../lib/burnCoverage";
import { studioTargetClusters } from "../lib/studioIso";
import { PAYLOAD_BYTES_PER_CLUSTER } from "@holodisc/optical/params";
import { burnPhase, estimateBurnSeconds, formatBytes, formatDriveRates } from "../lib/burnRates";
import { formatElapsedClock } from "./ActivityQueueDrawer";
import {
  IconArrowUpRight,
  IconCheckCircle,
  IconChevronDown,
  IconChevronRight,
  IconCopy,
  IconDisc,
  IconEject,
  IconHelp,
  IconImport,
  IconListChecks,
  IconPlayCircle,
  IconRefresh,
  IconWarning,
} from "./Icons";

export { writeSpeedOptions };

interface BurnSheetModalProps {
  printImage?: StudioImage | null;
  onApplyToProject?: () => void;
  printQueue: Pick<PrintQueueControls, "canAdd" | "addHint" | "add">;
  parallax?: ParallaxReport;
  open: boolean;
  calibrationOrigin?: "setup" | "drive" | "fromBurn";
  reviewing?: boolean;
  onCalibrate: () => void;
  onReturnToBurn: () => void;
  title: string;
  field: ComposedStudioField;
  format: DiscFormat;
  dvdFrame?: number;
  emptyDvd?: boolean;
  emptyArtwork?: boolean;
  filesOnly?: boolean;
  packsFiles?: boolean;
  mediaPreset?: MediaPreset;
  spiralShearTrimDeg?: number;
  smartTrimOuterBlank?: boolean;
  renderStyle: RenderStyle;
  has3DModel: boolean;
  hasRadial3DTopArcMismatch?: boolean;
  span: SpanOption;
  isoPlan: IsoPlan | null;
  mediaBytes: number;
  mediaPosition: MediaPosition;
  drives: OpticalDrive[];
  selectedDriveId: string;
  probe: DiscProbe | null;
  probeError?: string | null;
  speed: BurnSpeed;
  ejectAfter: boolean;
  busyMessage: string | null;
  testPreparation?: number | null;
  testReview?: { details: string; approve: () => void } | null;
  burnProgress: BurnProgress | null;
  viewingInstruction: string;
  isTauri: boolean;
  hostPlatform: HostPlatformInfo | null;
  /** Physical radii of the Mixtape data band, in millimetres. */
  mediaBandMm?: [number, number] | null;
  tileGrid?: TileGridConfig | null;
  tileInfos?: TileInfo[];
  onSelectTile?: (col: number, row: number) => void;
  onToggleTileStatus?: (label: string, status: "burned" | "skipped" | "clear") => void;
  onExportAssemblyMap?: () => void;
  onSpanChange: (span: SpanOption) => void;
  onMediaPresetChange?: (preset: MediaPreset) => void;
  discProfile?: DiscProfile;
  onSetupDiscs?: () => void;
  onSpiralShearChange?: (deg: number) => void;
  onSmartTrimChange?: (enabled: boolean) => void;
  onPreviewCalibrationSpokes?: () => void;
  completedPhotoTrial?: DriveProfile | null;
  driveTest?: DriveTestResult | null;
  onDriveTest?: (speed: BurnSpeed, key: string | null, guided: boolean) => void;
  onBurnCalibrationRing?: (speed: BurnSpeed, profile?: DriveProfile) => void;
  onOpenReview?: (image?: StudioImage | null) => void;
  onUseStereo3D: () => void;
  onUseRadial360?: () => void;
  onSelectDrive: (id: string) => void;
  onRefreshDrives: () => void;
  onEjectDrive: () => void;
  onSpeedChange: (speed: BurnSpeed) => void;
  onEjectAfterChange: (v: boolean) => void;
  onExportIso: (image?: StudioImage | null) => void;
  onStartBurn: (speed: BurnSpeed, profile?: DriveProfile, image?: StudioImage | null) => void;
  onCancelBurn: () => void;
  onClearBurnSession: () => void;
  onClose: () => void;
}

const RENDER_STYLE_LABELS: Record<RenderStyle, string> = {
  stereoParallax3D: "3D Stereo",
  sculpted3D: "3D Sculpted",
  crispHologram: "2D Crisp",
};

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

type CliHostPlatform = "linux" | "windows" | "macos";

/** Host OS for CLI hints: `<html data-platform>` (App sets it from getHostPlatform), else the probed host OS. */
function cliHostPlatform(hostOs?: string | null): CliHostPlatform {
  const attr = typeof document !== "undefined" ? document.documentElement.dataset.platform : undefined;
  for (const candidate of [attr, hostOs]) {
    if (candidate === "linux" || candidate === "windows" || candidate === "macos") return candidate;
  }
  return "linux";
}

/**
 * `dev=` argument for the CLI fallback: the selected real drive's device path in the host's naming
 * (Linux /dev/srN, Windows \\.\E:, macOS /dev/diskN BSD name), else that platform's placeholder.
 */
function cliFallbackDevice(platform: CliHostPlatform, drive: OpticalDrive | undefined): string {
  const id = drive && !drive.isVirtual ? drive.id.trim() : "";
  if (platform === "windows") {
    const letter = /^(?:\\\\[.?]\\)?([A-Za-z]):\\?$/.exec(id)?.[1];
    return `\\\\.\\${(letter ?? "D").toUpperCase()}:`;
  }
  if (platform === "macos") {
    const bsdName = /^(?:\/dev\/)?r?(disk\d+)$/.exec(id)?.[1];
    return bsdName ? `/dev/${bsdName}` : "/dev/diskN";
  }
  return id.startsWith("/dev/") ? id : "/dev/sr0";
}

export function BurnSheetModal({
  printQueue,
  printImage,
  onApplyToProject,
  parallax,
  open,
  calibrationOrigin,
  reviewing,
  onCalibrate,
  onReturnToBurn,
  title,
  field: baseField,
  format,
  dvdFrame,
  emptyDvd = false,
  emptyArtwork = false,
  filesOnly = false,
  packsFiles = false,
  mediaPreset: projectPreset = "cmcmagBA5",
  spiralShearTrimDeg: projectTrim = 0,
  smartTrimOuterBlank = false,
  renderStyle,
  has3DModel,
  hasRadial3DTopArcMismatch = false,
  span,
  isoPlan: basePlan,
  mediaBytes,
  mediaPosition,
  drives,
  selectedDriveId,
  probe,
  probeError,
  speed,
  ejectAfter,
  busyMessage,
  testPreparation,
  testReview,
  burnProgress,
  viewingInstruction,
  isTauri,
  hostPlatform,
  mediaBandMm: baseBand = null,
  tileGrid,
  tileInfos = [],
  onSelectTile,
  onToggleTileStatus,
  onExportAssemblyMap,
  onSpanChange,
  onMediaPresetChange,
  discProfile,
  onSetupDiscs,
  onSpiralShearChange,
  onSmartTrimChange,
  onPreviewCalibrationSpokes,
  onBurnCalibrationRing,
  onDriveTest,
  completedPhotoTrial,
  driveTest: pendingTest,
  onOpenReview,
  onUseStereo3D,
  onUseRadial360,
  onSelectDrive,
  onRefreshDrives,
  onEjectDrive,
  onSpeedChange,
  onEjectAfterChange,
  onExportIso,
  onStartBurn,
  onCancelBurn,
  onClearBurnSession,
  onClose,
}: BurnSheetModalProps) {
  // Kept here so the view stays put when the sheet closes and opens again.
  const camera = useRef<ChamberCamera>({ ...restingCamera });
  const [webglFallback, setWebglFallback] = useState(false);
  const [tool, setTool] = useState<"advanced" | "spokes" | null>(null);
  const toolPanel = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) setTool(null);
    else if (tool) toolPanel.current?.scrollIntoView({ block: "nearest" });
  }, [open, tool]);
  const isCompleted = burnProgress?.stage === "completed";
  const isFailed = burnProgress?.stage === "failed";
  const isCancelled = burnProgress?.stage === "cancelled";
  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);
  const preparingTest = testPreparation != null;
  const review = preparingTest ? testReview : null;
  const isActive = isBurning || busyMessage !== null || preparingTest;
  const sessionActive = isActive || burnProgress !== null;
  const displayElapsedSecs = useElapsedSecs(burnProgress, open && isActive, sessionActive);

  const selectedDrive = drives.find((d) => d.id === selectedDriveId);
  const isVirtual = burnProgress?.isVirtual ?? selectedDrive?.isVirtual ?? selectedDriveId.startsWith("virtual://");
  const readiness = driveReadiness(selectedDrive, probe, format, probeError);
  const fullCoverage = fullCoverageLabel(format);
  const speedProbe = probe?.detectedFormat === format ? probe : null;
  const advertised = format === "bdr" && !selectedDrive?.isVirtual ? speedProbe?.advertisedBdSpeeds ?? [] : undefined;
  // CD drives start at 10× or more, so the fixed choices would not be what the drive does.
  const speedOpts: BurnSpeed[] = format === "cdr700" ? ["max"] : writeSpeedOptions(speedProbe?.maxWriteSpeedX, speed, advertised);

  // A review can temporarily replace the sheet before a one-time trial.
  const allowCalibration = (open || reviewing) && !sessionActive && isTauri && format === "bdr";
  const calibrating = allowCalibration && !!calibrationOrigin;
  // Test speed is local. Opening the guide must not overwrite the project’s burn settings.
  const [testSpeed, setTestSpeed] = useState<BurnSpeed | null>(null);
  useEffect(() => {
    if (!open || !calibrationOrigin) setTestSpeed(null);
  }, [open, calibrationOrigin]);
  const testing = !!calibrating && testSpeed !== null;
  const effectiveSpeed = effectiveWriteSpeed(testing ? testSpeed : speed, speedOpts);
  const changeSpeed = testing ? setTestSpeed : onSpeedChange;
  const backToBurn = calibrating && calibrationOrigin === "fromBurn";
  const dismiss = backToBurn ? onReturnToBurn : onClose;
  const driveTest = pendingTest;
  const image = driveTest ? opticalImageInfo(driveTest.tag ?? driveTest.mediaPreset) : null;
  const viewingTip = image?.viewing ?? viewingInstruction;
  const required = basePlan ? stagingBytes(format, isVirtual, packsFiles, basePlan.totalBytes) : 0;
  const [free, setFree] = useState<number | null | undefined>();
  const [refresh, setRefresh] = useState(0);
  const checkSpace = open && !sessionActive && isTauriRuntime() && (required > 0 || (!isVirtual && format === "bdr"));
  useEffect(() => {
    if (!checkSpace) return;
    let cancelled = false;
    setFree(undefined);
    void stagingFreeBytes().catch(() => null).then(value => { if (!cancelled) setFree(value); });
    return () => { cancelled = true; };
  }, [checkSpace, refresh, required]);
  const issue = (bytes: number) => !bytes || !checkSpace ? null : free === undefined
    ? "Checking temporary space…" : storageIssue(bytes, free);
  const manualTest = allowCalibration && readiness.canStart && !isVirtual && onDriveTest &&
    probe?.profile === 0x41 && effectiveSpeed !== "max"
    ? () => onDriveTest(effectiveSpeed, profileKey(selectedDrive, probe, effectiveSpeed), false) : undefined;
  const plan = testing && manualTest ? guidedTestPlan(selectedDrive, probe, effectiveSpeed) : null;
  const testIssue = plan ? issue(stagingBytes("bdr", false, false, plan.clusters * 65536)) : null;
  const calibration = useDriveCalibration(
    allowCalibration && readiness.canStart ? profileKey(selectedDrive, probe, effectiveSpeed) : null,
    projectPreset, projectTrim, span === "full" && renderStyle === "stereoParallax3D",
    {
      testing, setTesting: openTest => setTestSpeed(openTest ? "x2" : null),
      chooseTest: manualTest,
      setUp: testing && !isVirtual && !matchMediaId(probe?.mediaId ?? "") && probe?.ready && probe.profile === 0x41 ? onSetupDiscs : undefined,
      prepare: plan && !testIssue && onDriveTest ? () => onDriveTest(effectiveSpeed, plan.key, true) : undefined,
      hint: testIssue ?? (plan ? `${probe?.mediaId} · ${speedLabel(effectiveSpeed)} · Uses one blank BD-R.`
        : manualTest ? batchHint(probe?.mediaId ?? "") ?? "This drive or disc could not be matched to a test preset. Check the media ID before continuing."
        : effectiveSpeed === "max" ? "Choose a fixed write speed." : "Select your burner and insert a blank HTL BD-R."),
    },
    effectiveSpeed === "max" ? "Choose a fixed write speed." : "Select your burner and load a matching blank BD-R.",
  );
  // A measured pack replaces the older drive calibration.
  const profile = discProfile && !calibrating ? undefined : calibration.active ?? undefined;
  const unknownDisc = format === "bdr" && !isVirtual && !calibrating && !profile && !discProfile && !!onSetupDiscs && unknownBluray(probe, projectPreset);
  const [askFirst, setAskFirst] = useState<"burn" | "queue" | null>(null);
  const asking = unknownDisc ? askFirst : null;
  useEffect(() => setAskFirst(null), [open, unknownDisc, probe?.mediaId]);
  const effectiveImage = useMemo(() => {
    if (!printImage || !profile) return printImage;
    try {
      return imageForSubmission(printImage.doc, printImage, false, profile);
    } catch {
      return null;
    }
  }, [printImage, profile]);
  const isoPlan = effectiveImage === undefined ? basePlan : effectiveImage?.plan ?? null;
  const field = effectiveImage?.preview.field ?? baseField;
  const mediaBandMm = effectiveImage ? effectiveImage.preview.mediaBandMm : baseBand;
  const mediaPreset = profile?.mediaPreset ?? projectPreset;
  const spiralShearTrimDeg = profile?.spiralShearTrimDeg ?? projectTrim;
  const addToQueue = () => {
    if (calibration.choice && printQueue.add({ speed: effectiveSpeed, calibration: calibration.choice, unknownDiscOk: unknownDisc })) onClose();
  };

  if (!open) return null;
  const storageProblem = issue(required);
  const invalidWriter = !calibrating && isTauriRuntime() && !isVirtual && readiness.canStart && isoPlan &&
    (!probe || !selectedDrive || !blankForJob({ drive: selectedDrive, format, blocks: Math.ceil(isoPlan.totalBytes / 2048),
      speed: effectiveSpeed, profile }, probe));

  const { preparing, percent: progressPct } = burnPhase(burnProgress);

  const stock = driveTest?.mediaPreset;
  const geometry = driveTest ? bdGeometry(stock === "sonyBD" || stock === "dvdR47" || stock === "cdR700" ? "standard" : stock) : null;
  const coveredStartMm = geometry?.r0 ?? isoPlan?.coveredRadiusMm[0] ?? 24.0;
  const coveredEndMm = geometry?.radiusAfterClusters(image?.clusters ?? 131072) ?? isoPlan?.coveredRadiusMm[1] ?? 58.0;
  const coveredWidthMm = Math.max(0, coveredEndMm - coveredStartMm);
  const rates = !isVirtual && formatDriveRates(burnProgress);
  const holoWidthPct = Math.max(10, Math.min(76, (coveredWidthMm / fullCoverageMm[format]) * 76));

  const spokeBytes = studioTargetClusters({ format, span: format === "cdr700" ? "halfDisc" : "quickRing" }) *
    PAYLOAD_BYTES_PER_CLUSTER;
  const spokeProblem = issue(stagingBytes(format, isVirtual, false, spokeBytes));
  const spokeTime = formatDuration(estimateBurnSeconds(spokeBytes, format, effectiveSpeed, probe));
  const estSeconds = isoPlan ? estimateBurnSeconds(isoPlan.totalBytes, format, effectiveSpeed, probe) : 0;
  const estDuration = isoPlan ? formatDuration(estSeconds) : "—";
  const estSize = isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow";
  const effectiveSpeedLabel = speedLabel(effectiveSpeed, speedProbe?.maxWriteSpeedX);
  // Segmented Write Speed track: one column per remaining option (classes from styles C8).
  const speedSegClass =
    speedOpts.length <= 4 ? `mac-seg-track mac-seg-${speedOpts.length}` : "mac-seg-track";
  const speedSegStyle =
    speedOpts.length > 4 ? { gridTemplateColumns: `repeat(${speedOpts.length}, minmax(0, 1fr))` } : undefined;
  // Sharpest speed the drive still offers for the Max bloom banner shortcut (4×, else 2×).
  const sharpSpeed: BurnSpeed | null = speedOpts.includes("x4")
    ? "x4"
    : speedOpts.includes("x2")
      ? "x2"
      : null;
  const cliCommand = `cdrskin -v dev=${cliFallbackDevice(
    cliHostPlatform(hostPlatform?.os),
    selectedDrive,
  )} stream_recording=on -dao holodisc.iso`;

  const calibrationFlow = calibrating || preparingTest ||
    (sessionActive && !!driveTest && !image?.parallax && !image?.reference);
  const headerTitle = preparing ? "Preparing disc image" : sessionActive
    ? isCompleted
      ? isVirtual
        ? "Virtual Dry-Run Complete"
        : "Burn Complete"
      : isFailed
        ? (isVirtual ? "Dry Run Failed" : "Burn Failed")
        : isCancelled
          ? (isVirtual ? "Dry Run Cancelled" : "Burn Cancelled")
          : isVirtual
            ? "Virtual Laser Dry-Run"
            : "Burning Hologram Disc"
    : "Burn Disc";
  const wallActive = isTileWallActive(tileGrid);
  const wallMetrics = wallActive ? computeTileWallMetrics(tileGrid) : null;
  const activeTileLabel = wallActive ? tileLabel(tileGrid.activeCol, tileGrid.activeRow) : null;
  const activeTileInfo = wallActive
    ? tileInfos.find((t) => t.col === tileGrid.activeCol && t.row === tileGrid.activeRow) ?? null
    : null;
  const wallActiveCount = tileInfos.filter((t) => t.hasContent).length;
  const wallBurnedCount = tileInfos.filter((t) => t.status === "burned").length;
  const nextPendingTile = wallActive
    ? findNextPendingTile(tileInfos, tileGrid.activeCol, tileGrid.activeRow, tileGrid.cols)
    : null;

  return (
    <div
      className={sessionActive && webglFallback ? "modal-backdrop burn-software" : "modal-backdrop"}
      role="dialog"
      aria-modal="true"
      aria-label={calibrationFlow ? "Drive Calibration" : "Burn Disc"}
      onMouseDown={(e) => {
        if (!isActive && e.target === e.currentTarget) dismiss();
      }}
    >
      <div className="modal-card modal-burn-mac" data-calibration={calibrationFlow || undefined}
        data-preflight={(!sessionActive && !calibrationFlow) || undefined}>
        {/* Header — clean left-aligned typography without redundant disc icon */}
        <div className="burn-mac-header hover-tools-container">
          <div className="burn-mac-header-text">
            <h2>{calibrationFlow ? "Drive Calibration" : headerTitle}</h2>
            {calibrationFlow && sessionActive && !preparingTest && (
              <div className="burn-mac-subtitle" role="status">{headerTitle}</div>
            )}
            {!calibrationFlow && <div className="burn-mac-subtitle">
              <span>
                {image ? image.label : <>{title || "HOLODISC"} · {format === "dvdr" ? "DVD still" : format === "cdr700" ? "CD reflective etching" : `Blu-ray · ${RENDER_STYLE_LABELS[renderStyle]}`} · {estSize}</>}
              </span>
              {sessionActive && !isVirtual && <button
                type="button"
                className="icon-ghost hover-only-tool"
                title={viewingTip}
                aria-label="Viewing tip"
              >
                <IconHelp size={12} />
              </button>}
            </div>}
          </div>
          {!sessionActive && !calibrating && onOpenReview && (
            <button type="button" className="btn" onClick={() => onOpenReview(effectiveImage)}
              title="Multi-angle preview, anaglyph &amp; optical checks">
              <IconListChecks size={14} /> Run Review…
            </button>
          )}
        </div>

        <div className="insp-divider" />

        {/* Body swaps cleanly between Pre-Burn Setup and Full-Width Immersive Laser Chamber */}
        {preparingTest ? (
          <div className="burn-mac-setup-body">
            <CalibrationSteps current={review ? 1 : 0} />
            <strong>{review ? "Burn test disc?" : "Preparing five-ring test"}</strong>
            <FiveRingDiagram />
            {review ? <>
              <strong>Five-ring test · 8 GiB</strong>
              <span>{review.details}</span>
              <span>This permanently uses one blank BD-R. Your project will not be burned.</span>
            </> : <>
            <progress aria-label="Preparing five-ring test" value={testPreparation} max={1} style={{width: "100%"}} />
            <span>{Math.floor(testPreparation * 100)}% · Nothing has been written. You’ll confirm before burning.</span>
            </>}
          </div>
        ) : sessionActive ? (
          isCompleted && !isVirtual && driveTest && !image?.parallax && !image?.reference ?
          <div className="burn-mac-active-body">
            <RecordDriveTest key={JSON.stringify([driveTest.key, driveTest.tag])}
              result={driveTest} verificationTrim={image?.verificationTrim}
              reportActions={<BurnDetails fixedResult="rings" historyId={burnProgress.historyId} report={burnProgress.unsavedReport ?? burnReport(format, hostPlatform?.os, selectedDrive, probe, speed, burnProgress)} />} />
          </div> :
          <div className="burn-mac-active-body">
            {driveTest && !image?.parallax && !image?.reference && <CalibrationSteps current={1} />}
            <LaserChamber
              field={field}
              format={format}
              progress={burnProgress}
              busy={busyMessage !== null}
              startMm={coveredStartMm}
              endMm={coveredEndMm}
              mediaBandMm={mediaBandMm}
              readout={`${isVirtual ? "Dry-Run" : "Laser"}${rates ? "" : ` · Requested ${effectiveSpeedLabel}`}`}
              camera={camera}
              software={webglFallback}
              onSoftware={() => setWebglFallback(true)}
            >
              {image && (image.parallax || image.reference
                ? <strong>{image.label} · {progressPct}%</strong>
                : <FiveRingDiagram extraBars={image.verificationTrim != null} />)}
            </LaserChamber>

            {/* Progress / Completion / Error Card */}
            {isCompleted && burnProgress ? (
              <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                <div className="notice notice-ok">
                  <div className="banner-row-lead">
                    <IconCheckCircle size={15} />
                    <strong>{burnProgress.message}</strong>
                  </div>
                  {!isVirtual && (
                    <div style={{ marginTop: 4 }}>
                      {viewingTip}
                      {completedPhotoTrial && <ConfirmPhotoTrial profile={completedPhotoTrial} />}
                    </div>
                  )}
                </div>
                <div className="burn-complete-telemetry">
                  <div className="burn-complete-cell">
                    <span className="burn-complete-label">Drive</span>
                    <span className="burn-complete-val" title={selectedDrive?.displayName}>
                      {selectedDrive?.displayName ?? "Optical Drive"}
                    </span>
                  </div>
                  <div className="burn-complete-cell">
                    <span className="burn-complete-label">{isVirtual ? "Simulated band" : "Physical Band"}</span>
                    <span className="burn-complete-val">
                      {coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm
                    </span>
                  </div>
                  <div className="burn-complete-cell">
                    <span className="burn-complete-label">{isVirtual ? "Dry run time · Avg" : "Burn Time · Avg"}</span>
                    <span className="burn-complete-val">
                      {formatElapsedClock(displayElapsedSecs)} · {burnProgress.speedMbS.toFixed(1)} MiB/s
                    </span>
                  </div>
                </div>
              </div>
            ) : isFailed && burnProgress ? (
              <div className="notice notice-error">
                <strong>{isVirtual ? "Dry run failed" : "Burn failed"}</strong>
                <div style={{ marginTop: 4 }}>{burnProgress.message}</div>
                {!isVirtual && dvdCloseFailed(format, burnProgress) &&
                  <div>The drive couldn’t finish the DVD. Share the burn details before trying another disc.</div>}
              </div>
            ) : isCancelled && burnProgress ? (
              <div className="notice">
                <strong>{burnProgress.message}</strong>
              </div>
            ) : (
              <BurnProgressCard progress={burnProgress} busyMessage={busyMessage} rates={rates || null} elapsedSecs={displayElapsedSecs} />
            )}
            {!isVirtual && burnProgress && (isCompleted || isFailed) &&
              <>
                {isCompleted && <div className="burn-caption">Tilt under one white LED to view.</div>}
                <BurnDetails format={format} fixedResult={isFailed ? "failed" : undefined} historyId={burnProgress.historyId} report={burnProgress.unsavedReport ?? burnReport(format, hostPlatform?.os, selectedDrive, probe, speed, burnProgress)} />
              </>}
          </div>
        ) : (
          <div className="burn-mac-setup-body" key={calibrating ? "calibration" : "burn"}>
            <div className="burn-writer">
              <div className="burn-drive-row">
                <span className="inline-label">Optical Drive</span>
                <select
                  aria-label="Optical Drive"
                  value={selectedDriveId}
                  onChange={(e) => onSelectDrive(e.target.value)}
                  style={{ flex: 1 }}
                >
                  {drives.filter((d) => !d.isVirtual || d.id === `virtual://${format}`).map((d) => (
                    <option key={d.id} value={d.id}>
                      {d.displayName}
                    </option>
                  ))}
                </select>
                <button
                  type="button"
                  className="icon-btn"
                  onClick={() => { setRefresh(n => n + 1); onRefreshDrives(); }}
                  title="Refresh optical drives"
                  aria-label="Refresh drives"
                >
                  <IconRefresh size={18} />
                </button>
                {selectedDrive && !isVirtual && (
                  <button type="button" className="icon-btn" onClick={onEjectDrive}
                    title="Eject disc tray" aria-label="Eject disc">
                    <IconEject size={18} />
                  </button>
                )}
              </div>
              <div className="burn-drive-meta burn-caption">
                {isTauri && readiness.canStart && !invalidWriter && !isVirtual && (
                  <span className="burn-ready" role="status">
                    <IconCheckCircle size={14} />Ready · Blank {probe?.profileName}
                  </span>
                )}
                {allowCalibration && !calibrating && !discProfile && (
                  <button type="button" className="disclosure-btn" aria-label="Drive calibration" onClick={onCalibrate}>
                    Calibrate…{profile && ` · ${profile.spiralShearTrimDeg}°`}
                  </button>
                )}
                <button type="button" className="disclosure-btn" aria-label="Drive compatibility" title={discAdvice[format]}
                  onClick={() => void openExternalUrl(compatibilityUrl)}>
                  {calibrating ? <IconHelp size={18} /> : <>Drive compatibility <IconArrowUpRight size={14} /></>}
                </button>
              </div>
            </div>

            <div className="burn-checks">
            {!calibrating && !sessionActive && onSetupDiscs &&
              <DiscProfilePicker format={format} active={discProfile} onSetup={onSetupDiscs} />}
            {!isTauri ? (
              <div className="notice">
                Browser preview mode — run HoloDisc Desktop (Windows or Linux) for direct SCSI optical burning.
              </div>
            ) : !readiness.canStart || invalidWriter ? (
              <div className="banner-row banner-warn" role="status">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>{readiness.message || "Check the selected drive, speed and disc capacity, then refresh drives."}</span>
                </span>
              </div>
            ) : isVirtual ? (
              !calibrating && <span className="burn-caption" role="status">Dry run only. No disc will be written.</span>
            ) : format === "bdr" && !probe?.bdPolarity && (
              <div className="banner-row banner-warn" role="status">
                <span className="banner-row-lead">
                  <IconWarning size={14} />
                  <span>Check the label for HTL. This drive could not confirm the disc type.</span>
                </span>
              </div>
            )}

            {!calibrating && parallax?.warning && <div className="banner-row banner-warn" role="status">
              {parallaxSummary(parallax)}
            </div>}
            {!calibrating && !emptyDvd && (emptyArtwork || filesOnly) &&
              <div className="notice" role="status">{filesOnly ? "This disc contains files only. No image will appear." : blankArtwork}</div>}
            {storageProblem && !calibrating && <div className="banner-row banner-warn" role="status">
              {storageProblem}
              {free !== undefined && <button className="btn btn-compact" type="button" onClick={() => setRefresh(n => n + 1)}>Check again</button>}
            </div>}
            {format === "dvdr" && (emptyDvd || dvdFrame !== undefined || renderStyle === "stereoParallax3D") && (
              <div className={emptyDvd ? "banner-row banner-warn" : "notice"} role="status">
                {emptyDvd
                  ? "This DVD has no visible artwork. Add a visible layer or choose another frame."
                  : dvdFrame !== undefined
                    ? `DVD writes frame ${dvdFrame + 1} as a still. Use BD-R for motion.`
                    : "DVD writes a still image. Use BD-R for stereo depth."}
              </div>
            )}

            {!calibrating && format === "bdr" && hasRadial3DTopArcMismatch && onUseRadial360 && (
              <div className="banner-row banner-warn">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>
                    Radial 3D array uses Top-Arc projection — side copies will nod up–down instead of
                    tilting left–right.
                  </span>
                </span>
                <button type="button" className="btn btn-compact" onClick={onUseRadial360}>
                  Use 360° Radial
                </button>
              </div>
            )}

            {!calibrating && title !== "HOLODISC_CAL_V1" && format === "bdr" && renderStyle !== "stereoParallax3D" && has3DModel && (
              <div className="banner-row banner-warn">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>
                    Disc style is {RENDER_STYLE_LABELS[renderStyle]} — switch to 3D Stereo for
                    binocular depth parallax.
                  </span>
                </span>
                <button type="button" className="btn btn-compact" onClick={onUseStereo3D}>
                  Use 3D Stereo
                </button>
              </div>
            )}

            {/* Only while 4× is offered: on media rated 4× or less, Max is itself the sharp speed (macOS parity). */}
            {!isVirtual && effectiveSpeed === "max" && speedOpts.includes("x4") && (
              <div className="banner-row banner-warn">
                <span className="banner-row-lead">
                  <IconWarning size={14} style={{ flexShrink: 0 }} />
                  <span>
                    Max write speed can soften fine 3D diffraction gratings.
                  </span>
                </span>
                {sharpSpeed && (
                  <button
                    type="button"
                    className="btn btn-compact"
                    onClick={() => changeSpeed(sharpSpeed)}
                  >
                    Use {speedLabel(sharpSpeed)}
                  </button>
                )}
              </div>
            )}

            {/* BD-R Media ID Stock Mismatch Banner (matches macOS BurnSheetView) */}
            {unknownDisc && <div className="banner-row banner-warn" role="status">
              <span className="banner-row-lead">
                <IconWarning size={14} style={{ flexShrink: 0 }} />
                <span><strong>{probe?.mediaId}</strong> {setupCopy.unknownDiscBurn}</span>
              </span>
            </div>}
            {!isVirtual && !profile && !discProfile && !unknownDisc &&
              format === "bdr" &&
              probe?.ready && probe.bdPolarity !== "lth" &&
              (() => {
                const recommended = matchMediaId(probe.mediaId ?? "");
                const caution = !recommended && testing && onSetupDiscs ? null : !recommended
                  ? batchHint(probe.mediaId ?? "") ?? "No verified preset for this media ID. Check contrast with calibration rings before a full burn."
                  : recommended === "cmcmagBA5" && probe.product.toUpperCase().includes("BDR-UD03")
                    ? "A BDR-UD03 with CMC BA5 produced no visible image in a reported burn. Check contrast with calibration rings first."
                    : null;
                const change = !testing && recommended && recommended !== mediaPreset && onMediaPresetChange;
                if (!change && !caution) return null;
                const label = recommended && {
                  verbatimMKM: "Verbatim MKM", verbatimHTL: "Verbatim HTL",
                  ritekHTL: "Ritek HTL", cmcmagBA5: "CMC Mag BA5",
                }[recommended];
                return (
                  <div className="banner-row banner-warn">
                    <span className="banner-row-lead">
                      <IconWarning size={14} style={{ flexShrink: 0 }} />
                      <span>
                        <strong>{probe.mediaId}</strong> {caution}
                        {change && ` Match spiral calibration to ${label}.`}
                      </span>
                    </span>
                    {change && recommended && (
                      <button type="button" className="btn btn-compact" onClick={() => change(recommended)}>
                        Auto-Match
                      </button>
                    )}
                  </div>
                );
              })()}

            </div>
            {hostPlatform?.os === "linux" && isTauri && (isVirtual || !selectedDrive || probeError) && (
              <details className="burn-caption linux-drive-help">
                <summary>Can’t see your burner?</summary>
                <p>Connect your drive, then select Refresh drives. If you just installed the DEB or RPM, reconnect your USB drive to apply the included access rules.</p>
                <p>The AppImage doesn’t install drive rules. If Linux denies access, check your drive permissions.</p>
                <button type="button" className="btn btn-compact"
                  onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc/blob/main/docs/LINUX.md#optical-drive-permissions-udev")}>
                  Linux drive setup <IconArrowUpRight size={11} />
                </button>
              </details>
            )}

            {!calibrating && <>
            {calibration.temporary && <span className="burn-caption" role="status">This burn only · {spiralShearTrimDeg}°</span>}
            {wallActive && wallMetrics && activeTileLabel && (
              <div
                style={{
                  padding: "10px 12px",
                  borderRadius: "var(--radius-card)",
                  background: "var(--panel-2)",
                  border: "1px solid var(--border)",
                  display: "flex",
                  flexDirection: "column",
                  gap: 8,
                }}
              >
                <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 8 }}>
                  <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                    <strong style={{ fontSize: 13 }}>
                      Tile {activeTileLabel} · {wallMetrics.cols}×{wallMetrics.rows} Wall
                    </strong>
                    <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                      {wallBurnedCount}/{wallActiveCount} active burned
                    </span>
                  </div>
                  <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                    {onToggleTileStatus && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() =>
                          onToggleTileStatus(
                            activeTileLabel,
                            activeTileInfo?.status === "burned" ? "clear" : "burned",
                          )
                        }
                      >
                        {activeTileInfo?.status === "burned" ? "Unmark" : "Mark Burned"}
                      </button>
                    )}
                    {onExportAssemblyMap && (
                      <button type="button" className="btn btn-compact" onClick={onExportAssemblyMap}>
                        Assembly Map
                      </button>
                    )}
                  </div>
                </div>

                {tileInfos.length > 0 && (
                  <div
                    style={{
                      display: "grid",
                      gridTemplateColumns: `repeat(${wallMetrics.cols}, minmax(0, 1fr))`,
                      gap: wallMetrics.cols > 8 ? 2 : 4,
                      maxHeight: 168,
                      overflowY: "auto",
                    }}
                  >
                    {tileInfos.map((t) => {
                      const isSel = t.col === tileGrid.activeCol && t.row === tileGrid.activeRow;
                      const bg =
                        t.status === "burned"
                          ? "rgba(34, 197, 94, 0.25)"
                          : t.status === "empty" || t.status === "skipped"
                            ? "rgba(100, 116, 139, 0.12)"
                            : "var(--accent-soft)";
                      const border = isSel
                        ? "1.5px solid var(--accent)"
                        : t.status === "burned"
                          ? "1px solid rgba(74, 222, 128, 0.55)"
                          : "1px solid var(--border)";
                      return (
                        <button
                          key={t.label}
                          type="button"
                          title={`Tile ${t.label} (${t.status})`}
                          onClick={() => onSelectTile?.(t.col, t.row)}
                          style={{
                            padding: wallMetrics.cols > 8 ? "2px 0" : "4px 2px",
                            borderRadius: 4,
                            background: bg,
                            border,
                            color: isSel
                              ? "var(--text)"
                              : t.status === "empty"
                                ? "var(--muted)"
                                : "var(--text)",
                            fontSize: wallMetrics.cols > 8 ? 9 : 10.5,
                            fontWeight: isSel ? 700 : 500,
                            cursor: "pointer",
                            lineHeight: 1.15,
                          }}
                        >
                          {t.label}
                        </button>
                      );
                    })}
                  </div>
                )}

                {activeTileInfo?.status === "empty" && (
                  <div style={{ fontSize: 11.5, color: "var(--warn)" }}>
                    Tile {activeTileLabel} has no artwork in its active ring — you can skip burning it.
                  </div>
                )}
              </div>
            )}

            <div className="burn-coverage" role="group" aria-label="Coverage">
              <span>Coverage</span>
              <div className="burn-rings">
                {(
                  [
                    ["quickRing", "Quick 7 mm"],
                    ["halfDisc", "Half 20 mm"],
                    ["full", fullCoverage],
                  ] as const
                ).map(([opt, label]) => (
                  <button
                    key={opt}
                    type="button"
                    aria-pressed={span === opt}
                    onClick={() => onSpanChange(opt)}
                  >
                    <svg aria-hidden="true" viewBox="0 0 40 40" width="36" height="36">
                      <circle cx="20" cy="20" r="18" fill="none" stroke="currentColor" opacity=".45" />
                      <circle cx="20" cy="20" r="3" fill="none" stroke="currentColor" opacity=".65" />
                      <circle cx="20" cy="20" r={opt === "quickRing" ? 9 : opt === "halfDisc" ? 11 : 13}
                        strokeWidth={opt === "quickRing" ? 2 : opt === "halfDisc" ? 6 : 10}
                        fill="none" stroke="currentColor" />
                    </svg>
                    {label}
                  </button>
                ))}
              </div>
              {span === "quickRing" && (
                <div className="burn-caption">
                  The design fits inside the test ring. Choose Full for true proportions.
                </div>
              )}
            </div>

            </>}
            {/* 4. Write Speed Segmented Row (dedupes fixed speeds >= drive max) */}
            {speedOpts.length > 1 && <div className="burn-choice hover-tools-container">
              <div className="field-header">
                <span className="field-label-group">
                  <span>Write Speed</span>
                </span>
              </div>
              <div className={speedSegClass} style={speedSegStyle} role="group" aria-label="Write Speed">
                {speedOpts.map((sp) => (
                  <button
                    key={sp}
                    type="button"
                    className={`mac-seg-btn ${effectiveSpeed === sp ? "mac-seg-active" : ""}`}
                    aria-pressed={effectiveSpeed === sp}
                    onClick={() => changeSpeed(sp)}
                  >
                    {speedLabel(sp, speedProbe?.maxWriteSpeedX)}
                  </button>
                ))}
              </div>
            </div>}

            {calibrating && calibration.panel}
            {!calibrating && <>
            {coveredWidthMm < 3.0 && !isVirtual && (
              <div className="banner-row banner-warn">
                <span>
                  Written band is only {coveredWidthMm.toFixed(2)} mm wide — choose Quick 7 mm, Half
                  20 mm, or {fullCoverage} for a wider band.
                </span>
              </div>
            )}

            <div className="burn-tools" ref={toolPanel}>
              <div className="burn-tools-row">
                {onSpiralShearChange && !(discProfile && format === "bdr") && (
                  <button type="button" className="disclosure-btn" aria-expanded={tool === "spokes"}
                    onClick={() => setTool(tool === "spokes" ? null : "spokes")}>
                    {tool === "spokes" ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
                    Test spokes
                  </button>
                )}
                <button type="button" className="disclosure-btn" aria-expanded={tool === "advanced"}
                  onClick={() => setTool(tool === "advanced" ? null : "advanced")}>
                  {tool === "advanced" ? <IconChevronDown size={16} /> : <IconChevronRight size={16} />}
                  Advanced
                </button>
              </div>
              {tool === "spokes" && onSpiralShearChange && !(discProfile && format === "bdr") && (
                <div className="burn-advanced-box">
                  <div className="burn-cal-block">
                    <div className="field-header">
                      <span>Spiral Straightness Trim</span>
                      <strong style={{ fontVariantNumeric: "tabular-nums" }}>
                        {discProfile ? discProfile.name : spiralShearTrimDeg >= 0 ? `+${spiralShearTrimDeg}°` : `${spiralShearTrimDeg}°`}
                      </strong>
                    </div>
                    {discProfile ? <div className="burn-caption">{setupCopy.packSetsTrack}</div> : <input
                      type="range"
                      min={Math.min(-45, profile?.spiralShearTrimDeg ?? 0)}
                      max={Math.max(45, profile?.spiralShearTrimDeg ?? 0)}
                      step={1}
                      value={spiralShearTrimDeg}
                      aria-label="Spiral Straightness Trim"
                      disabled={!!profile}
                      onChange={(e) => onSpiralShearChange(Number(e.target.value))}
                    />}
                  </div>
                  {onBurnCalibrationRing && spokeProblem && <span className="burn-caption">{spokeProblem}</span>}
                  {onBurnCalibrationRing && (
                    <div className="burn-caption">
                      {isVirtual ? "Simulate the calibration spokes without writing a disc."
                        : `Burn calibration spokes only. This uses a blank disc. Your project and files are excluded. ${formatBytes(spokeBytes)} (${spokeTime} to write at ${effectiveSpeedLabel}).`}
                    </div>
                  )}
                  <div className="burn-cal-btns">
                    {!profile && !discProfile && spiralShearTrimDeg !== 0 && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => onSpiralShearChange(0)}
                      >
                        Reset 0°
                      </button>
                    )}
                    {onPreviewCalibrationSpokes && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={onPreviewCalibrationSpokes}
                      >
                        {format === "cdr700" ? CD_CALIBRATION_SPOKE : "Preview Spokes"}
                      </button>
                    )}
                    {onBurnCalibrationRing && (
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => onBurnCalibrationRing(effectiveSpeed, profile)}
                        disabled={!isTauri || !readiness.canStart || !!spokeProblem}
                      >
                        {isVirtual ? "Simulate Spokes" : "Burn Spokes"}
                      </button>
                    )}
                  </div>
                </div>
              )}
              {tool === "advanced" && (
                <div className="burn-advanced-box">
                  <div className="burn-drive-row">
                    <span className="burn-caption" style={{ flex: 1 }}>{discAdvice[format]}</span>
                    {onApplyToProject && !calibration.temporary && (
                      <button type="button" className="btn btn-compact" onClick={onApplyToProject}>Apply to project</button>
                    )}
                    <button type="button" className="btn btn-compact" onClick={() => onExportIso(effectiveImage)} disabled={!isoPlan || emptyDvd}>
                      <IconImport size={13} /> Export .iso…
                    </button>
                  </div>
                  <div className="burn-caption">{viewingTip}</div>
                  {parallax && !parallax.warning && <div className="burn-caption">{parallaxSummary(parallax)}</div>}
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
                      <div
                        className="radial-seg radial-holo"
                        style={{ width: `${holoWidthPct}%`, padding: "0 4px", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}
                        title={`Hologram (${coveredWidthMm.toFixed(1)} mm)`}
                      >
                        {coveredWidthMm < 12 ? `${coveredWidthMm.toFixed(1)} mm` : `Hologram (${coveredWidthMm.toFixed(1)} mm)`}
                      </div>
                      {mediaBytes > 0 && mediaPosition === "outer" && (
                        <div className="radial-seg radial-media" style={{ width: "14%" }}>
                          Media
                        </div>
                      )}
                    </div>
                  </div>

                  <label className="checkbox-row">
                    <input
                      type="checkbox"
                      checked={ejectAfter}
                      onChange={(e) => onEjectAfterChange(e.target.checked)}
                    />
                    <span>Eject disc when burn completes</span>
                  </label>

                  {onSmartTrimChange && span === "full" && (
                    <label className="checkbox-row">
                      <input
                        type="checkbox"
                        checked={smartTrimOuterBlank}
                        onChange={(e) => onSmartTrimChange(e.target.checked)}
                      />
                      <span>Smart Trim Outer Blank Ring (stops laser past outermost artwork)</span>
                    </label>
                  )}

                  {onMediaPresetChange && !(discProfile && format === "bdr") && <MediaStock key={mediaPreset} value={mediaPreset}
                    disabled={!!profile} onChange={onMediaPresetChange} />}

                  {(probe || hostPlatform) && (
                    <div className="scsi-chip-row">
                      {hostPlatform && <span className="scsi-chip">{hostPlatform.transportName}</span>}
                      {probe && <span className="scsi-chip">{probe.profileName}</span>}
                      {probe?.mediaId && <span className="scsi-chip">MID: {probe.mediaId}</span>}
                      {probe && (
                        <span className={`scsi-chip ${probe.zeroSpareAreas ? "scsi-chip-ok" : "scsi-chip-warn"}`}>
                          Spare Areas:{" "}
                          {probe.zeroSpareAreas
                            ? "0 (Valid)"
                            : probe.capacityBlocks == null
                              ? "Unknown"
                              : "Formatted"}
                        </span>
                      )}
                      {probe?.trackStartLba !== undefined && probe.trackStartLba !== null && (
                        <span className={`scsi-chip ${probe.trackStartLba === 0 ? "scsi-chip-ok" : "scsi-chip-warn"}`}>
                          LBA {probe.trackStartLba}
                        </span>
                      )}
                      {probe?.nextWritableAddress !== undefined && probe.nextWritableAddress !== null && (
                        <span
                          className={`scsi-chip ${probe.nwaValid && probe.nextWritableAddress === 0 ? "scsi-chip-ok" : "scsi-chip-warn"}`}
                        >
                          NWA {probe.nextWritableAddress}
                        </span>
                      )}
                      {probe && (
                        <span className="scsi-chip">
                          {probe.supportsStreamingWrite12 ? "WRITE(12)" : "WRITE(10)"}
                        </span>
                      )}
                    </div>
                  )}

                  <div className="burn-cli-box">
                    <div className="field-header">
                      <span className="inline-label">CLI Fallback</span>
                      <button
                        type="button"
                        className="btn btn-compact"
                        onClick={() => {
                          void navigator.clipboard?.writeText(cliCommand);
                        }}
                      >
                        <IconCopy size={15} />
                        <span>Copy</span>
                      </button>
                    </div>
                    <code>{cliCommand}</code>
                  </div>
                </div>
              )}
            </div>
            </>}
          </div>
        )}

        <div className="insp-divider" />

        {/* Footer Bar — exact macOS BurnSheetView.swift alignment (Export .iso left; Cancel + Primary CTA right) */}
        <div className="modal-footer burn-mac-footer">
          {preparingTest ? (
            <div className="burn-mac-footer-right" style={{marginLeft: "auto"}}>
              <button type="button" className="btn" onClick={onCancelBurn}>Cancel</button>
              {review && <button type="button" className="btn btn-primary" onClick={review.approve}>Burn test disc</button>}
            </div>
          ) : calibrating ? (
            <div className="burn-mac-footer-right" style={{ marginLeft: "auto" }}>
              <button type="button" className={calibration.temporary ? "btn btn-primary" : "btn"}
                onClick={backToBurn || calibration.temporary ? onReturnToBurn : onClose}>
                {backToBurn ? "Back to Burn Disc" : calibration.temporary ? "Continue to Burn Disc" : "Done"}
              </button>
            </div>
          ) : isActive ? (
            <>
              <button type="button" className="btn btn-danger" onClick={onCancelBurn}>
                {isVirtual ? "Cancel Dry Run" : "Cancel Burn"}
              </button>
              <div style={{ flex: 1 }} />
              <button type="button" className="btn btn-primary" onClick={onClose}>
                Show Queue
              </button>
            </>
          ) : isCompleted ? (
            <>
              <div style={{ flex: 1 }} />
              <div className="burn-mac-footer-right">
                {!isVirtual && (
                  <button type="button" className="btn" onClick={onEjectDrive}>
                    <IconEject size={13} />
                    <span>Eject Disc</span>
                  </button>
                )}
                {wallActive && nextPendingTile && onSelectTile && (
                  <button
                    type="button"
                    className="btn btn-primary"
                    onClick={() => {
                      onSelectTile(nextPendingTile.col, nextPendingTile.row);
                      onClearBurnSession();
                    }}
                  >
                    Next Tile ({nextPendingTile.label})
                  </button>
                )}
                <button
                  type="button"
                  className={wallActive && nextPendingTile ? "btn" : "btn btn-primary"}
                  onClick={() => {
                    onClearBurnSession();
                    onClose();
                  }}
                >
                  Done
                </button>
              </div>
            </>
          ) : sessionActive ? (
            <>
              <div style={{ flex: 1 }} />
              <div className="burn-mac-footer-right">
                <button type="button" className="btn" onClick={onClearBurnSession}>
                  Back to Setup
                </button>
                <button
                  type="button"
                  className="btn btn-primary"
                  onClick={() => {
                    onClearBurnSession();
                    onClose();
                  }}
                >
                  Close
                </button>
              </div>
            </>
          ) : (
            <>
              <button type="button" className="btn" onClick={onClose}>
                Cancel
              </button>
              {isoPlan && <span className="burn-estimate" role="status">{estDuration} · {effectiveSpeedLabel}</span>}
              <div className="burn-mac-footer-right">
                {!asking && <button
                  type="button"
                  className="btn"
                  disabled={calibration.temporary || !printQueue.canAdd || !isoPlan || emptyDvd}
                  title={printQueue.addHint}
                  onClick={() => unknownDisc ? setAskFirst("queue") : addToQueue()}
                >
                  Add to Queue
                </button>}
                {asking && <button type="button" className="btn" onClick={() => {
                    setAskFirst(null);
                    if (asking === "queue") addToQueue(); else onStartBurn(effectiveSpeed, profile, effectiveImage);
                  }}
                  disabled={!isTauri || !isoPlan || !readiness.canStart || !!invalidWriter || !!storageProblem || emptyArtwork}>
                  {asking === "queue" ? setupCopy.queueAnyway : setupCopy.burnAnyway}
                </button>}
                {asking ? <button type="button" className="btn btn-primary btn-pill-cta" onClick={onSetupDiscs}>
                  <IconDisc size={14} /><span>{setupCopy.setUp}</span>
                </button> : <button
                  type="button"
                  className="btn btn-primary btn-pill-cta"
                  onClick={() => unknownDisc ? setAskFirst("burn") : onStartBurn(effectiveSpeed, profile, effectiveImage)}
                  disabled={!isTauri || !isoPlan || !readiness.canStart || !!invalidWriter || !!storageProblem || emptyDvd || (emptyArtwork && !isVirtual)}
                >
                  {isVirtual ? <IconPlayCircle size={14} /> : <IconDisc size={14} />}
                  <span>
                    {wallActive && activeTileLabel
                      ? isVirtual
                        ? `Simulate tile ${activeTileLabel}`
                        : `Burn Tile ${activeTileLabel}`
                      : isVirtual
                        ? "Simulate"
                        : "Burn Disc"}
                  </span>
                </button>}
              </div>
            </>
          )}
        </div>
      </div>
    </div>
  );
}

// Schematic of the generated test, independent of the project's artwork.
