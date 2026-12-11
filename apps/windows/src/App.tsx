import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import {
  FULL_DISC_CLUSTERS,
  FULL_DVD_CLUSTERS,
  generateIsoClustersAsync,
  mediaFromBytes,
  planIso,
  type MediaFileInput,
  type MediaPosition,
} from "@holodisc/optical/isoWriter";
import { parseObjMesh } from "@holodisc/optical/multiview";
import { BurnSheetModal } from "./components/BurnSheetModal";
import { HomeModal } from "./components/HomeModal";
import {
  IconCopy,
  IconCube,
  IconEye,
  IconEyeOff,
  IconFlame,
  IconFolderPlus,
  IconHelp,
  IconHome,
  IconImage,
  IconPause,
  IconPlay,
  IconRedo,
  IconReset,
  IconSettings,
  IconTrash,
  IconType,
  IconUndo,
} from "./components/Icons";
import { InspectorField } from "./components/InspectorControl";
import { OpticalDiscCanvas } from "./components/OpticalDiscCanvas";
import { SettingsModal } from "./components/SettingsModal";
import {
  composeStudioField,
  createCurvedTextLayer,
  createDocumentFromTemplate,
  createShapeLayer,
  nextLayerId,
  parseMeshFile,
  rasterizeImageDataUrl,
} from "./lib/studioEngine";
import {
  FONT_FAMILIES,
  FONT_WEIGHTS,
  SHAPE_LABELS,
  SPECTRAL_TINT_LABELS,
  VIEWING_PRESETS,
  viewingInstructionFor,
  type MediaPreset,
  type RenderStyle,
  type ShapeId,
  type SpanOption,
  type SpectralTint,
  type StudioDocument,
  type StudioLayer,
  type SymmetryMode,
  type TemplateId,
  type ViewingConfigurationPreset,
} from "./lib/studioTypes";
import {
  burnIsoFile,
  cancelBurn,
  closeIsoStream,
  createIsoStream,
  ejectDrive,
  isTauriRuntime,
  listDrives,
  loadProject,
  pickOpenProjectPath,
  pickSaveIsoPath,
  pickSaveProjectPath,
  probeDrive,
  saveProject,
  writeIsoChunk,
  type BurnProgress,
  type BurnSpeed,
  type DiscProbe,
  type HoloDiscProjectPayload,
  type OpticalDrive,
} from "./tauriBridge";

function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

function serializeDocument(doc: StudioDocument): HoloDiscProjectPayload {
  return {
    schemaVersion: 1,
    title: doc.title,
    discFormat: doc.format === "dvdr" ? "dvdr47" : "bdr25",
    mediaPreset: doc.format === "dvdr" ? "dvdR47" : doc.mediaPreset,
    renderStyle: doc.renderStyle,
    discSpan: doc.span,
    lightElevationDeg: doc.lightElevationDeg,
    lightAzimuthDeg: doc.lightAzimuthDeg,
    spiralShearTrimDeg: doc.spiralShearTrimDeg,
    stereoViewPreset: doc.stereoViewPreset,
    views: doc.views,
    layers: doc.layers.map((l) => ({
      id: l.id,
      name: l.name,
      kind: l.kind,
      isVisible: l.isVisible,
      fillMode: l.fillMode,
      radiusMm: l.radiusMm,
      angleDeg: l.angleDeg,
      scale: l.scale,
      rotationDeg: l.rotationDeg,
      yaw3DDeg: l.yaw3DDeg,
      pitch3DDeg: l.pitch3DDeg,
      roll3DDeg: l.roll3DDeg,
      depthScale: l.depthScale,
      zOffsetMm: l.zOffsetMm,
      curveAroundDisc: l.curveAroundDisc,
      curveStrength: l.curveStrength,
      carrierPeriodUm: l.carrierPeriodUm,
      spectralTint: l.spectralTint,
      symmetryMode: l.symmetryMode,
      repeatCount: l.repeatCount,
      symmetrySpacing: l.symmetrySpacing,
      coverZoom: l.coverZoom,
      coverOffsetXMm: l.coverOffsetXMm,
      coverOffsetYMm: l.coverOffsetYMm,
      modelId: l.customMesh ? undefined : l.modelId,
      objText: l.objText,
      text: l.text,
      imageDataUrl: l.imageDataUrl,
    })),
  };
}

export function App() {
  const [doc, setDoc] = useState<StudioDocument>(() => createDocumentFromTemplate("starter"));
  const [undoStack, setUndoStack] = useState<StudioDocument[]>([]);
  const [redoStack, setRedoStack] = useState<StudioDocument[]>([]);
  const [selectedLayerId, setSelectedLayerId] = useState<string | null>(
    () => doc.layers[0]?.id ?? null,
  );

  const [mediaFiles, setMediaFiles] = useState<MediaFileInput[]>([]);
  const [mediaPosition, setMediaPosition] = useState<MediaPosition>("inner");

  // Stage & viewing bench state
  const [viewingPresetId, setViewingPresetId] = useState<ViewingConfigurationPreset>("benchDefault");
  const [showBowtieGuide, setShowBowtieGuide] = useState(false);
  const [tiltDeg, setTiltDeg] = useState(6);
  const [azimuthDeg, setAzimuthDeg] = useState(225);
  const [cameraPitchDeg, setCameraPitchDeg] = useState(58);
  const [spinDeg, setSpinDeg] = useState(0);
  const [autoSpin, setAutoSpin] = useState(false);

  // Modals
  const [showHome, setShowHome] = useState(false);
  const [showSettings, setShowSettings] = useState(false);
  const [showBurnSheet, setShowBurnSheet] = useState(false);

  // Drive & burn state
  const [drives, setDrives] = useState<OpticalDrive[]>([]);
  const [selectedDriveId, setSelectedDriveId] = useState("virtual://bdr");
  const [probe, setProbe] = useState<DiscProbe | null>(null);
  const [speed, setSpeed] = useState<BurnSpeed>("x4");
  const [ejectAfter, setEjectAfter] = useState(true);
  const [burnProgress, setBurnProgress] = useState<BurnProgress | null>(null);
  const [busyMessage, setBusyMessage] = useState<string | null>(null);
  const [statusNotice, setStatusNotice] = useState<{
    kind: "info" | "ok" | "error";
    text: string;
  } | null>(null);

  const meshInputRef = useRef<HTMLInputElement | null>(null);
  const imageInputRef = useRef<HTMLInputElement | null>(null);
  const mixtapeInputRef = useRef<HTMLInputElement | null>(null);

  const commitDoc = useCallback((updater: (prev: StudioDocument) => StudioDocument) => {
    setDoc((prev) => {
      const next = updater(prev);
      setUndoStack((hist) => [...hist.slice(-29), prev]);
      setRedoStack([]);
      return next;
    });
  }, []);

  const handleUndo = useCallback(() => {
    setUndoStack((hist) => {
      if (hist.length === 0) return hist;
      const previous = hist[hist.length - 1];
      setDoc((curr) => {
        setRedoStack((r) => [curr, ...r.slice(0, 29)]);
        return previous;
      });
      return hist.slice(0, -1);
    });
  }, []);

  const handleRedo = useCallback(() => {
    setRedoStack((hist) => {
      if (hist.length === 0) return hist;
      const next = hist[0];
      setDoc((curr) => {
        setUndoStack((u) => [...u.slice(-29), curr]);
        return next;
      });
      return hist.slice(1);
    });
  }, []);

  const selectedLayer = useMemo(
    () => doc.layers.find((l) => l.id === selectedLayerId) ?? doc.layers[0] ?? null,
    [doc.layers, selectedLayerId],
  );

  const updateSelectedLayer = useCallback(
    (patch: Partial<StudioLayer>) => {
      if (!selectedLayer) return;
      commitDoc((prev) => ({
        ...prev,
        layers: prev.layers.map((l) => (l.id === selectedLayer.id ? { ...l, ...patch } : l)),
      }));
    },
    [selectedLayer, commitDoc],
  );

  const activeViewingPreset = useMemo(
    () => VIEWING_PRESETS.find((p) => p.id === viewingPresetId) ?? VIEWING_PRESETS[0],
    [viewingPresetId],
  );

  const applyViewingPreset = useCallback((id: ViewingConfigurationPreset) => {
    const spec = VIEWING_PRESETS.find((p) => p.id === id);
    if (!spec) return;
    setViewingPresetId(id);
    setAzimuthDeg(spec.lightAzimuthDeg);
    setTiltDeg(spec.tiltDeg);
    setCameraPitchDeg(spec.cameraPitchDeg);
    setShowBowtieGuide(spec.showsBowtieGuide);
    setDoc((prev) => ({ ...prev, lightElevationDeg: spec.lightElevationDeg }));
    setStatusNotice({ kind: "info", text: `${spec.label} · ${spec.viewingGuide}` });
  }, []);

  // Smooth auto-spin turntable loop
  useEffect(() => {
    if (!autoSpin) return;
    let raf = 0;
    let last = performance.now();
    const tick = (now: number) => {
      const dt = (now - last) / 1000;
      last = now;
      setSpinDeg((prev) => (prev + dt * 28) % 360);
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [autoSpin]);

  // Compose multi-layer optical field for live preview + ISO encoder
  const field = useMemo(
    () => composeStudioField(doc, { radialBins: 144, angularBins: 576 }),
    [doc],
  );

  const targetClusters = useMemo(() => {
    if (doc.span === "lab") return 64;
    if (doc.span === "band") return 1024;
    if (doc.span === "track") return 2048;
    return doc.format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS;
  }, [doc.span, doc.format]);

  const isoPlan = useMemo(() => {
    try {
      return planIso({
        mode: "hologram",
        format: doc.format,
        clusters: targetClusters,
        volumeId: doc.title,
        media: mediaFiles,
        mediaPosition,
      });
    } catch {
      return null;
    }
  }, [doc.format, targetClusters, doc.title, mediaFiles, mediaPosition]);

  const refreshDrives = useCallback(async () => {
    try {
      const list = await listDrives();
      setDrives(list);
      if (list.length > 0 && !list.some((d) => d.id === selectedDriveId)) {
        setSelectedDriveId(list[0].id);
      }
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  }, [selectedDriveId]);

  useEffect(() => {
    void refreshDrives();
  }, [refreshDrives]);

  useEffect(() => {
    if (!selectedDriveId) return;
    let active = true;
    setProbe(null);
    probeDrive(selectedDriveId)
      .then((res) => {
        if (!active) return;
        setProbe(res);
      })
      .catch((err) => {
        if (!active) return;
        setStatusNotice({ kind: "error", text: String(err) });
      });
    return () => {
      active = false;
    };
  }, [selectedDriveId]);

  const handleOpenProject = useCallback(
    async (pickFolder = false) => {
      try {
        const path = await pickOpenProjectPath(pickFolder);
        if (!path) return;
        const loaded = await loadProject(path);
        const restoredLayers: StudioLayer[] = [];
        for (const l of loaded.layers) {
          const baseLayer: StudioLayer = {
            id: l.id || nextLayerId("layer"),
            name: l.name || "Layer",
            kind:
              l.kind === "curvedText3D"
                ? "curvedText3D"
                : l.kind === "design2D"
                  ? "design2D"
                  : "model3D",
            isVisible: l.isVisible ?? true,
            fillMode: l.fillMode === "cover" ? "cover" : "ring",
            radiusMm: l.radiusMm ?? 41,
            angleDeg: l.angleDeg ?? 90,
            scale: l.scale ?? 10,
            rotationDeg: l.rotationDeg ?? 0,
            yaw3DDeg: l.yaw3DDeg ?? 0,
            pitch3DDeg: l.pitch3DDeg ?? 0,
            roll3DDeg: l.roll3DDeg ?? 0,
            depthScale: l.depthScale ?? 1,
            zOffsetMm: l.zOffsetMm ?? 0,
            curveAroundDisc: l.curveAroundDisc ?? l.kind === "curvedText3D",
            curveStrength: l.curveStrength ?? 1,
            carrierPeriodUm: l.carrierPeriodUm ?? 1.19,
            spectralTint: (l.spectralTint as SpectralTint) || "neutral",
            symmetryMode: (l.symmetryMode as SymmetryMode) || "none",
            repeatCount: l.repeatCount ?? 1,
            symmetrySpacing: l.symmetrySpacing ?? 1,
            coverZoom: l.coverZoom ?? 1,
            coverOffsetXMm: l.coverOffsetXMm ?? 0,
            coverOffsetYMm: l.coverOffsetYMm ?? 0,
            modelId: (l.modelId as ShapeId) || "star",
            objText: l.objText,
            text: l.text,
            imageDataUrl: l.imageDataUrl,
          };
          if (baseLayer.kind === "model3D" && l.objText) {
            try {
              baseLayer.customMesh = parseObjMesh(l.objText, baseLayer.name);
            } catch {
              // Fall back to starter shape if OBJ failed
            }
          }
          if (baseLayer.kind === "design2D" && l.imageDataUrl) {
            try {
              const ras = await rasterizeImageDataUrl(l.imageDataUrl);
              baseLayer.imageWidth = ras.width;
              baseLayer.imageHeight = ras.height;
              baseLayer.imageLuma = ras.luma;
              baseLayer.imageAlpha = ras.alpha;
            } catch {
              // Ignore invalid bitmap data
            }
          }
          restoredLayers.push(baseLayer);
        }

        const nextDoc: StudioDocument = {
          title: loaded.title || "Untitled HoloDisc",
          format:
            loaded.discFormat === "dvdr47" || loaded.mediaPreset === "dvdR47" ? "dvdr" : "bdr",
          mediaPreset: (loaded.mediaPreset as MediaPreset) || "cmcmagBA5",
          renderStyle:
            loaded.renderStyle === "sculpted3D" || loaded.renderStyle === "crispHologram"
              ? loaded.renderStyle
              : "stereoParallax3D",
          stereoViewPreset:
            loaded.stereoViewPreset === "ultraBrightPair" ||
            loaded.stereoViewPreset === "balancedStereo4"
              ? loaded.stereoViewPreset
              : "continuousFullBand8",
          views: Math.max(4, Math.min(24, loaded.views || 16)),
          lightElevationDeg: Math.max(15, Math.min(82, loaded.lightElevationDeg || 35)),
          lightAzimuthDeg: loaded.lightAzimuthDeg ?? 225,
          spiralShearTrimDeg: loaded.spiralShearTrimDeg ?? -3,
          span:
            loaded.discSpan === "lab" ||
            loaded.discSpan === "band" ||
            loaded.discSpan === "track" ||
            loaded.discSpan === "full"
              ? loaded.discSpan
              : "band",
          layers: restoredLayers,
        };
        commitDoc(() => nextDoc);
        setSelectedLayerId(restoredLayers[0]?.id ?? null);
        setShowHome(false);
        setStatusNotice({
          kind: "ok",
          text: `Opened ${nextDoc.title} (${restoredLayers.length} layers).`,
        });
      } catch (err) {
        setStatusNotice({ kind: "error", text: String(err) });
      }
    },
    [commitDoc],
  );

  const handleSaveProject = useCallback(async () => {
    try {
      const path = await pickSaveProjectPath(
        doc.title.replace(/[^A-Za-z0-9_-]+/g, "_") || "HoloDisc",
      );
      if (!path) return;
      const savedPath = await saveProject(path, serializeDocument(doc));
      setStatusNotice({ kind: "ok", text: `Saved project to ${savedPath}` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  }, [doc]);

  const streamIsoToPath = useCallback(
    async (targetPath: string): Promise<string> => {
      const openedPath = await createIsoStream(targetPath);
      try {
        let written = 0;
        const batch: Uint8Array[] = [];
        let batchBytes = 0;
        const flushBatch = async () => {
          if (batch.length === 0) return;
          const merged = new Uint8Array(batchBytes);
          let off = 0;
          for (const b of batch) {
            merged.set(b, off);
            off += b.length;
          }
          batch.length = 0;
          batchBytes = 0;
          await writeIsoChunk(openedPath, merged);
        };

        for await (const chunk of generateIsoClustersAsync({
          mode: "hologram",
          format: doc.format,
          clusters: targetClusters,
          field,
          volumeId: doc.title,
          media: mediaFiles,
          mediaPosition,
        })) {
          batch.push(chunk.bytes);
          batchBytes += chunk.bytes.length;
          written++;
          // Batch 16 clusters (~1 MB) per zero-copy binary IPC write
          if (batch.length >= 16) {
            await flushBatch();
            setBusyMessage(`Encoding optical ISO (${written} / ${targetClusters} clusters)...`);
          }
        }
        await flushBatch();
      } finally {
        await closeIsoStream(openedPath);
      }
      return openedPath;
    },
    [doc.format, doc.title, targetClusters, field, mediaFiles, mediaPosition],
  );

  const handleExportIso = useCallback(async () => {
    if (!isoPlan) return;
    setStatusNotice(null);
    if (!isTauriRuntime()) {
      setBusyMessage("Generating preview ISO...");
      try {
        const chunks: ArrayBuffer[] = [];
        for await (const chunk of generateIsoClustersAsync({
          mode: "hologram",
          format: doc.format,
          clusters: Math.min(targetClusters, 256),
          field,
          volumeId: doc.title,
          media: mediaFiles,
          mediaPosition,
        })) {
          chunks.push(chunk.bytes.slice().buffer);
        }
        const blob = new Blob(chunks, { type: "application/octet-stream" });
        const url = URL.createObjectURL(blob);
        const a = document.createElement("a");
        a.href = url;
        a.download = `${doc.title.toLowerCase().replace(/[^a-z0-9]+/g, "-")}-${doc.format}.iso`;
        a.click();
        URL.revokeObjectURL(url);
        setStatusNotice({ kind: "ok", text: "Exported preview ISO." });
      } finally {
        setBusyMessage(null);
      }
      return;
    }

    try {
      const savePath = await pickSaveIsoPath(
        `${doc.title.replace(/[^A-Za-z0-9_-]+/g, "_") || "holodisc"}-${doc.format}.iso`,
      );
      if (!savePath) return;
      setBusyMessage("Encoding optical ISO...");
      const outPath = await streamIsoToPath(savePath);
      setStatusNotice({ kind: "ok", text: `Exported ISO image to ${outPath}` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    } finally {
      setBusyMessage(null);
    }
  }, [isoPlan, doc.format, doc.title, targetClusters, field, mediaFiles, mediaPosition, streamIsoToPath]);

  const handleStartBurn = useCallback(async () => {
    if (!isoPlan) return;
    setStatusNotice(null);
    setBurnProgress(null);

    if (!isTauriRuntime()) {
      setStatusNotice({
        kind: "info",
        text: "Run inside the Windows desktop app for direct Win32 SCSI SPTI burning.",
      });
      return;
    }

    try {
      setBusyMessage("Encoding hologram stream for optical burner...");
      const tempIso = await streamIsoToPath("");
      setBusyMessage(null);
      const result = await burnIsoFile(
        selectedDriveId,
        tempIso,
        speed,
        ejectAfter,
        (progress) => setBurnProgress(progress),
        true,
      );
      setBurnProgress(result);
      setStatusNotice({
        kind: result.stage === "completed" ? "ok" : "info",
        text: result.message,
      });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    } finally {
      setBusyMessage(null);
    }
  }, [isoPlan, streamIsoToPath, selectedDriveId, speed, ejectAfter]);

  // Global keyboard shortcuts matching macOS Studio ergonomics
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement | null)?.tagName;
      const editing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "z") {
        if (editing) return;
        e.preventDefault();
        if (e.shiftKey) handleRedo();
        else handleUndo();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "y") {
        if (editing) return;
        e.preventDefault();
        handleRedo();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "s") {
        e.preventDefault();
        if (isTauriRuntime()) void handleSaveProject();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "o") {
        e.preventDefault();
        if (isTauriRuntime()) void handleOpenProject(false);
      } else if (e.code === "Space" && !editing && !showBurnSheet && !showHome && !showSettings) {
        e.preventDefault();
        setAutoSpin((s) => !s);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [handleUndo, handleRedo, handleSaveProject, handleOpenProject, showBurnSheet, showHome, showSettings]);

  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);

  const handleSelectTemplate = (tpl: TemplateId) => {
    const next = createDocumentFromTemplate(tpl);
    commitDoc(() => next);
    setSelectedLayerId(next.layers[0]?.id ?? null);
    setShowHome(false);
    setStatusNotice({ kind: "ok", text: `Loaded ${next.title}.` });
  };

  const addLayer = (layer: StudioLayer) => {
    commitDoc((prev) => ({ ...prev, layers: [...prev.layers, layer] }));
    setSelectedLayerId(layer.id);
  };

  const duplicateLayer = (layer: StudioLayer) => {
    const copy: StudioLayer = {
      ...layer,
      id: nextLayerId(layer.kind),
      name: `${layer.name} Copy`,
      angleDeg: (layer.angleDeg + 30) % 360,
      text: layer.text ? { ...layer.text } : undefined,
    };
    addLayer(copy);
  };

  const removeLayer = (id: string) => {
    commitDoc((prev) => {
      const remaining = prev.layers.filter((l) => l.id !== id);
      if (selectedLayerId === id) {
        setSelectedLayerId(remaining[0]?.id ?? null);
      }
      return { ...prev, layers: remaining };
    });
  };

  const moveLayer = (index: number, delta: -1 | 1) => {
    const target = index + delta;
    if (target < 0 || target >= doc.layers.length) return;
    commitDoc((prev) => {
      const next = [...prev.layers];
      const [item] = next.splice(index, 1);
      next.splice(target, 0, item);
      return { ...prev, layers: next };
    });
  };

  // Radial disc map proportions (0 -> 60 mm physical disc)
  const coveredStartMm = isoPlan?.coveredRadiusMm[0] ?? 24;
  const coveredEndMm = isoPlan?.coveredRadiusMm[1] ?? 58;
  const mediaBytes = mediaFiles.reduce((acc, f) => acc + f.sizeBytes, 0);
  const holoWidthPct = Math.max(8, ((coveredEndMm - coveredStartMm) / 34) * 100);

  return (
    <div className="studio-shell">
      <header className="topbar">
        <div className="topbar-brand">
          <div className="brand-mark" aria-hidden="true">
            <div className="brand-mark-hole" />
          </div>
          <button
            type="button"
            className="icon-btn"
            onClick={() => setShowHome(true)}
            title="Templates & Home"
            aria-label="Templates and Home"
          >
            <IconHome size={15} />
          </button>
          <input
            className="title-input"
            value={doc.title}
            onChange={(e) => setDoc((prev) => ({ ...prev, title: e.target.value }))}
            aria-label="Project title"
          />
          <div className="history-group">
            <button
              type="button"
              className="icon-btn"
              onClick={handleUndo}
              disabled={undoStack.length === 0}
              title="Undo (Ctrl+Z)"
              aria-label="Undo"
            >
              <IconUndo size={14} />
            </button>
            <button
              type="button"
              className="icon-btn"
              onClick={handleRedo}
              disabled={redoStack.length === 0}
              title="Redo (Ctrl+Shift+Z)"
              aria-label="Redo"
            >
              <IconRedo size={14} />
            </button>
          </div>
        </div>

        <div className="topbar-actions">
          <button
            type="button"
            className="btn"
            onClick={() => void handleOpenProject(false)}
            disabled={!isTauriRuntime() || isBurning}
          >
            Open
          </button>
          <button
            type="button"
            className="btn"
            onClick={() => void handleSaveProject()}
            disabled={!isTauriRuntime() || isBurning}
          >
            Save
          </button>
          <button
            type="button"
            className="btn"
            onClick={() => void handleExportIso()}
            disabled={!isoPlan || isBurning || busyMessage !== null}
          >
            Export .ISO
          </button>
          <button
            type="button"
            className="icon-btn"
            onClick={() => setShowSettings(true)}
            title="Settings"
            aria-label="Settings"
          >
            <IconSettings size={15} />
          </button>
          <button
            type="button"
            className="btn btn-primary"
            onClick={() => setShowBurnSheet(true)}
            disabled={!isoPlan}
          >
            <IconFlame size={14} />
            {isBurning ? "Burning..." : "Burn Disc"}
          </button>
        </div>
      </header>

      <div className="studio-body">
        {/* LEFT SIDEBAR: Disc Format, Layers Stack, Hybrid Mixtape */}
        <aside className="sidebar">
          <section className="section">
            <div className="section-title-row hover-tools-container">
              <h2>Disc & Style</h2>
              <button
                type="button"
                className="icon-ghost hover-only-tool"
                title="BD-R 25 GB (0.32 µm) gives a jet-black TIR dark field; DVD-R 4.7 GB (0.74 µm) reflects a rainbow shimmer background."
                aria-label="Help: Disc and Style"
              >
                <IconHelp size={12} />
              </button>
            </div>
            <div className="segmented">
              <button
                type="button"
                className={`btn ${doc.format === "bdr" ? "btn-active" : ""}`}
                onClick={() =>
                  commitDoc((prev) => ({
                    ...prev,
                    format: "bdr",
                    mediaPreset: prev.mediaPreset === "dvdR47" ? "cmcmagBA5" : prev.mediaPreset,
                  }))
                }
              >
                BD-R 25 GB
              </button>
              <button
                type="button"
                className={`btn ${doc.format === "dvdr" ? "btn-active" : ""}`}
                onClick={() =>
                  commitDoc((prev) => ({ ...prev, format: "dvdr", mediaPreset: "dvdR47" }))
                }
              >
                DVD-R 4.7 GB
              </button>
            </div>

            <div className="segmented segmented-3">
              {(
                [
                  ["stereoParallax3D", "3D Stereo"],
                  ["sculpted3D", "3D Sculpted"],
                  ["crispHologram", "2D Crisp"],
                ] as const
              ).map(([styleId, label]) => (
                <button
                  key={styleId}
                  type="button"
                  className={`btn ${doc.renderStyle === styleId ? "btn-active" : ""}`}
                  onClick={() => commitDoc((prev) => ({ ...prev, renderStyle: styleId as RenderStyle }))}
                >
                  {label}
                </button>
              ))}
            </div>

            <div className="equal-row">
              <select
                aria-label="Media Stock Preset"
                value={doc.format === "dvdr" ? "dvdR47" : doc.mediaPreset}
                onChange={(e) => {
                  const val = e.target.value as MediaPreset;
                  commitDoc((prev) => ({
                    ...prev,
                    mediaPreset: val,
                    format: val === "dvdR47" ? "dvdr" : "bdr",
                  }));
                }}
              >
                <option value="cmcmagBA5">CMCMAG BA5 (BD-R)</option>
                <option value="verbatimHTL">Verbatim HTL (BD-R)</option>
                <option value="sonyBD">Sony BD-R 25 GB</option>
                <option value="dvdR47">DVD-R 4.7 GB</option>
              </select>
            </div>

            <InspectorField
              label="Spiral Shear Trim"
              valueLabel={`${doc.spiralShearTrimDeg >= 0 ? "+" : ""}${doc.spiralShearTrimDeg.toFixed(1)}°`}
              help="Per-spindle straightness trim compensating radial spiral lean."
              canReset={doc.spiralShearTrimDeg !== -3}
              onReset={() => commitDoc((prev) => ({ ...prev, spiralShearTrimDeg: -3 }))}
            >
              <input
                type="range"
                min={-30}
                max={30}
                step={0.5}
                value={doc.spiralShearTrimDeg}
                onChange={(e) =>
                  setDoc((prev) => ({ ...prev, spiralShearTrimDeg: Number(e.target.value) }))
                }
              />
            </InspectorField>
          </section>

          <section className="section layers-section">
            <div className="section-title-row">
              <h2>Layers ({doc.layers.length})</h2>
            </div>

            <div className="add-layer-grid">
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => addLayer(createShapeLayer("star"))}
              >
                <IconCube size={13} />
                3D Shape
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => addLayer(createCurvedTextLayer("HOLODISC"))}
              >
                <IconType size={13} />
                Curved Text
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => meshInputRef.current?.click()}
              >
                <IconCube size={13} />
                .OBJ / .STL
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => imageInputRef.current?.click()}
              >
                <IconImage size={13} />
                Image / SVG
              </button>
            </div>

            <input
              ref={meshInputRef}
              type="file"
              accept=".obj,.stl"
              hidden
              onChange={(e) => {
                const file = e.target.files?.[0];
                e.target.value = "";
                if (!file) return;
                file.arrayBuffer().then((buf) => {
                  try {
                    const { mesh, objText } = parseMeshFile(file.name, buf);
                    addLayer(
                      createShapeLayer("star", {
                        name: file.name.replace(/\.(obj|stl)$/i, ""),
                        customMesh: mesh,
                        objText,
                      }),
                    );
                    setStatusNotice({
                      kind: "ok",
                      text: `Imported ${mesh.name} (${Math.round(mesh.indices.length / 3)} triangles).`,
                    });
                  } catch (err) {
                    setStatusNotice({ kind: "error", text: String(err) });
                  }
                });
              }}
            />

            <input
              ref={imageInputRef}
              type="file"
              accept=".png,.jpg,.jpeg,.webp,.svg"
              hidden
              onChange={(e) => {
                const file = e.target.files?.[0];
                e.target.value = "";
                if (!file) return;
                const reader = new FileReader();
                reader.onload = async () => {
                  try {
                    const dataUrl = String(reader.result);
                    const ras = await rasterizeImageDataUrl(dataUrl);
                    addLayer({
                      id: nextLayerId("img"),
                      name: file.name.replace(/\.[^.]+$/, ""),
                      kind: "design2D",
                      isVisible: true,
                      fillMode: "ring",
                      radiusMm: 41,
                      angleDeg: 90,
                      scale: 12,
                      rotationDeg: 0,
                      yaw3DDeg: 0,
                      pitch3DDeg: 0,
                      roll3DDeg: 0,
                      depthScale: 1,
                      zOffsetMm: 0.4,
                      curveAroundDisc: false,
                      curveStrength: 0,
                      carrierPeriodUm: 1.19,
                      spectralTint: "neutral",
                      symmetryMode: "none",
                      repeatCount: 1,
                      symmetrySpacing: 1,
                      coverZoom: 1,
                      coverOffsetXMm: 0,
                      coverOffsetYMm: 0,
                      imageDataUrl: dataUrl,
                      imageWidth: ras.width,
                      imageHeight: ras.height,
                      imageLuma: ras.luma,
                      imageAlpha: ras.alpha,
                    });
                    setStatusNotice({ kind: "ok", text: `Imported 2D artwork ${file.name}.` });
                  } catch (err) {
                    setStatusNotice({ kind: "error", text: String(err) });
                  }
                };
                reader.readAsDataURL(file);
              }}
            />

            <div className="layer-list">
              {doc.layers.length === 0 ? (
                <div className="empty-layer-hint">Add a 3D shape, curved text, or artwork above.</div>
              ) : (
                doc.layers.map((layer, index) => {
                  const active = selectedLayer?.id === layer.id;
                  return (
                    <div
                      key={layer.id}
                      className={`layer-row hover-tools-container ${active ? "layer-row-active" : ""} ${!layer.isVisible ? "layer-row-dim" : ""}`}
                      onClick={() => setSelectedLayerId(layer.id)}
                      role="button"
                      tabIndex={0}
                      onKeyDown={(e) => {
                        if (e.key === "Enter" || e.key === " ") {
                          e.preventDefault();
                          setSelectedLayerId(layer.id);
                        }
                      }}
                    >
                      <span className="layer-icon">
                        {layer.kind === "curvedText3D" ? (
                          <IconType size={13} />
                        ) : layer.kind === "design2D" ? (
                          <IconImage size={13} />
                        ) : (
                          <IconCube size={13} />
                        )}
                      </span>
                      <span className="layer-name">{layer.name}</span>
                      <div className="layer-actions" onClick={(e) => e.stopPropagation()}>
                        <button
                          type="button"
                          className="icon-ghost hover-only-tool"
                          title="Move up"
                          disabled={index === 0}
                          onClick={() => moveLayer(index, -1)}
                        >
                          ↑
                        </button>
                        <button
                          type="button"
                          className="icon-ghost hover-only-tool"
                          title="Move down"
                          disabled={index === doc.layers.length - 1}
                          onClick={() => moveLayer(index, 1)}
                        >
                          ↓
                        </button>
                        <button
                          type="button"
                          className="icon-ghost hover-only-tool"
                          title="Duplicate layer"
                          onClick={() => duplicateLayer(layer)}
                        >
                          <IconCopy size={12} />
                        </button>
                        <button
                          type="button"
                          className="icon-ghost"
                          title={layer.isVisible ? "Hide layer" : "Show layer"}
                          onClick={() =>
                            commitDoc((prev) => ({
                              ...prev,
                              layers: prev.layers.map((item) =>
                                item.id === layer.id ? { ...item, isVisible: !item.isVisible } : item,
                              ),
                            }))
                          }
                        >
                          {layer.isVisible ? <IconEye size={13} /> : <IconEyeOff size={13} />}
                        </button>
                        <button
                          type="button"
                          className="icon-ghost hover-only-tool icon-danger"
                          title="Remove layer"
                          onClick={() => removeLayer(layer.id)}
                        >
                          <IconTrash size={12} />
                        </button>
                      </div>
                    </div>
                  );
                })
              )}
            </div>
          </section>

          <section className="section">
            <div className="section-title-row hover-tools-container">
              <h2>Hybrid Mixtape</h2>
              <button
                type="button"
                className="icon-ghost hover-only-tool"
                title="Pack playable audio, photos, or project files onto the same ISO-9660 + Joliet disc alongside the hologram."
                aria-label="Help: Hybrid Mixtape"
              >
                <IconHelp size={12} />
              </button>
            </div>
            <button
              type="button"
              className="btn btn-folder-accent"
              onClick={() => mixtapeInputRef.current?.click()}
            >
              <IconFolderPlus size={15} className="accent-folder-icon" />
              Add Disc Files
            </button>
            <input
              ref={mixtapeInputRef}
              type="file"
              multiple
              hidden
              onChange={(e) => {
                const picked = Array.from(e.target.files ?? []);
                e.target.value = "";
                if (picked.length === 0) return;
                Promise.all(
                  picked.map(async (f) => {
                    const bytes = new Uint8Array(await f.arrayBuffer());
                    return mediaFromBytes(f.name, bytes, new Date(f.lastModified));
                  }),
                ).then((added) => setMediaFiles((prev) => [...prev, ...added]));
              }}
            />
            {mediaFiles.length > 0 && (
              <>
                <div className="segmented">
                  <button
                    type="button"
                    className={`btn ${mediaPosition === "inner" ? "btn-active" : ""}`}
                    onClick={() => setMediaPosition("inner")}
                  >
                    Inner Ring
                  </button>
                  <button
                    type="button"
                    className={`btn ${mediaPosition === "outer" ? "btn-active" : ""}`}
                    onClick={() => setMediaPosition("outer")}
                  >
                    Outer Ring
                  </button>
                </div>
                <div className="media-list">
                  {mediaFiles.map((m, idx) => (
                    <div key={`${m.path}-${idx}`} className="media-item">
                      <span>{m.path}</span>
                      <button
                        type="button"
                        className="icon-ghost icon-danger"
                        title="Remove file"
                        onClick={() => setMediaFiles((prev) => prev.filter((_, i) => i !== idx))}
                      >
                        <IconTrash size={12} />
                      </button>
                    </div>
                  ))}
                </div>
              </>
            )}
          </section>
        </aside>

        {/* CENTER OPTICAL STAGE */}
        <main className="stage">
          <div className="stage-toolbar">
            <div className="stage-pill">
              <select
                className="stage-preset-select"
                aria-label="Viewing Preset"
                value={viewingPresetId}
                onChange={(e) => applyViewingPreset(e.target.value as ViewingConfigurationPreset)}
              >
                {VIEWING_PRESETS.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.label}
                  </option>
                ))}
              </select>

              <button
                type="button"
                className={`btn btn-pill ${showBowtieGuide ? "btn-active" : ""}`}
                onClick={() => setShowBowtieGuide((v) => !v)}
                title="Toggle 12:00 / 6:00 Bowtie Sweet-Spot Guide"
              >
                Bowtie Guide
              </button>

              <button
                type="button"
                className={`btn btn-pill ${autoSpin ? "btn-active" : ""}`}
                onClick={() => setAutoSpin((s) => !s)}
                title="Toggle Turntable Spin (Space)"
              >
                {autoSpin ? <IconPause size={12} /> : <IconPlay size={12} />}
                {autoSpin ? "Pause" : "Spin"}
              </button>

              <button
                type="button"
                className="btn btn-pill"
                onClick={() => {
                  setAutoSpin(false);
                  setSpinDeg(0);
                  applyViewingPreset(viewingPresetId);
                }}
                title="Reset Camera"
              >
                <IconReset size={12} />
                Reset
              </button>
            </div>
          </div>

          <div className="canvas-wrap">
            <OpticalDiscCanvas
              field={field}
              format={doc.format}
              tiltDeg={tiltDeg}
              azimuthDeg={azimuthDeg}
              spinDeg={spinDeg}
              cameraPitchDeg={cameraPitchDeg}
              showBowtieGuide={showBowtieGuide}
              darkWedgeHalfAngleDeg={activeViewingPreset.darkWedgeHalfAngleDeg}
              spiralShearTrimDeg={doc.spiralShearTrimDeg}
              onCameraChange={(t, a, p) => {
                setTiltDeg(t);
                setAzimuthDeg(a);
                setCameraPitchDeg(p);
              }}
            />
            <div className="stage-hint">
              Drag disc to orbit light & elevation ({Math.round(azimuthDeg)}° · tilt{" "}
              {tiltDeg >= 0 ? "+" : ""}
              {tiltDeg.toFixed(0)}° · pitch {Math.round(cameraPitchDeg)}°)
            </div>
          </div>

          {statusNotice && (
            <div
              className={`stage-toast ${
                statusNotice.kind === "error"
                  ? "notice-error"
                  : statusNotice.kind === "ok"
                    ? "notice-ok"
                    : ""
              }`}
            >
              <span>{statusNotice.text}</span>
              <button
                type="button"
                className="icon-ghost"
                onClick={() => setStatusNotice(null)}
                aria-label="Dismiss notice"
              >
                ×
              </button>
            </div>
          )}

          {/* Radial Disc Map + Optical Telemetry */}
          <div className="radial-map-strip">
            <div className="radial-bar" aria-label="Radial disc band map">
              <div className="radial-seg radial-hub" style={{ width: "22%" }} title="Clamping Hub (0–24 mm)">
                Hub
              </div>
              {mediaBytes > 0 && mediaPosition === "inner" && (
                <div className="radial-seg radial-media" style={{ width: "12%" }} title={`Mixtape Files (${formatBytes(mediaBytes)})`}>
                  Media
                </div>
              )}
              <div
                className="radial-seg radial-holo"
                style={{ width: `${Math.min(76, Math.max(18, holoWidthPct * 0.72))}%` }}
                title={`Hologram Band (${coveredStartMm.toFixed(1)}–${coveredEndMm.toFixed(1)} mm)`}
              >
                Hologram ({coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm)
              </div>
              {mediaBytes > 0 && mediaPosition === "outer" && (
                <div className="radial-seg radial-media" style={{ width: "12%" }} title={`Mixtape Files (${formatBytes(mediaBytes)})`}>
                  Media
                </div>
              )}
            </div>
          </div>

          <div className="telemetry-bar">
            <div className="metric">
              <span className="metric-label">Dark field</span>
              <span className="metric-value">{(field.darkFieldRatio * 100).toFixed(1)}%</span>
            </div>
            <div className="metric">
              <span className="metric-label">+1 diffraction lobe</span>
              <span className="metric-value">
                {field.lobes.plusOneDeg === null
                  ? "TIR trapped"
                  : `${field.lobes.plusOneDeg.toFixed(1)}°`}
              </span>
            </div>
            <div className="metric">
              <span className="metric-label">PSN start</span>
              <span className="metric-value">
                {doc.format === "dvdr" ? "0x030000" : "0x00100000"}
              </span>
            </div>
            <div className="metric">
              <span className="metric-label">Burn image</span>
              <span className="metric-value">
                {isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}
              </span>
            </div>
          </div>
        </main>

        {/* RIGHT INSPECTOR: Selected Layer Geometry + Optical Lighting & Span */}
        <aside className="inspector">
          {selectedLayer ? (
            <>
              <section className="section">
                <h2>Layer: {selectedLayer.name}</h2>

                {selectedLayer.kind === "model3D" && (
                  <div className="shape-chip-grid">
                    {(Object.keys(SHAPE_LABELS) as ShapeId[]).map((sid) => (
                      <button
                        key={sid}
                        type="button"
                        className={`btn btn-compact ${
                          !selectedLayer.customMesh && selectedLayer.modelId === sid
                            ? "btn-active"
                            : ""
                        }`}
                        onClick={() =>
                          updateSelectedLayer({
                            modelId: sid,
                            customMesh: undefined,
                            objText: undefined,
                            name: SHAPE_LABELS[sid],
                          })
                        }
                      >
                        {SHAPE_LABELS[sid]}
                      </button>
                    ))}
                  </div>
                )}

                {selectedLayer.kind === "curvedText3D" && selectedLayer.text && (
                  <>
                    <div className="field-row">
                      <div className="field-header">
                        <span>Text</span>
                      </div>
                      <input
                        className="text-input"
                        value={selectedLayer.text.text}
                        onChange={(e) => {
                          const v = e.target.value;
                          updateSelectedLayer({
                            name: v || "Curved Text",
                            text: { ...selectedLayer.text!, text: v },
                          });
                        }}
                      />
                    </div>

                    {/* Equal-height Font Family & Weight dropdowns (macOS parity rule) */}
                    <div className="font-picker-row">
                      <select
                        aria-label="Font family"
                        value={selectedLayer.text.fontFamily}
                        onChange={(e) =>
                          updateSelectedLayer({
                            text: { ...selectedLayer.text!, fontFamily: e.target.value },
                          })
                        }
                      >
                        {FONT_FAMILIES.map((f) => (
                          <option key={f} value={f}>
                            {f}
                          </option>
                        ))}
                      </select>
                      <select
                        aria-label="Font weight"
                        value={selectedLayer.text.fontStyle ?? "600"}
                        onChange={(e) =>
                          updateSelectedLayer({
                            text: { ...selectedLayer.text!, fontStyle: e.target.value },
                          })
                        }
                      >
                        {FONT_WEIGHTS.map((w) => (
                          <option key={w.value} value={w.value}>
                            {w.label}
                          </option>
                        ))}
                      </select>
                    </div>

                    <div className="segmented">
                      <button
                        type="button"
                        className={`btn ${!selectedLayer.text.flipForBottomArc ? "btn-active" : ""}`}
                        onClick={() =>
                          updateSelectedLayer({
                            angleDeg: 90,
                            text: { ...selectedLayer.text!, flipForBottomArc: false },
                          })
                        }
                      >
                        Top Arc
                      </button>
                      <button
                        type="button"
                        className={`btn ${selectedLayer.text.flipForBottomArc ? "btn-active" : ""}`}
                        onClick={() =>
                          updateSelectedLayer({
                            angleDeg: 270,
                            text: { ...selectedLayer.text!, flipForBottomArc: true },
                          })
                        }
                      >
                        Bottom Arc
                      </button>
                    </div>

                    <InspectorField
                      label="Font Size"
                      valueLabel={`${selectedLayer.text.fontSizeMm.toFixed(1)} mm`}
                      canReset={selectedLayer.text.fontSizeMm !== 5}
                      onReset={() =>
                        updateSelectedLayer({
                          text: { ...selectedLayer.text!, fontSizeMm: 5 },
                        })
                      }
                    >
                      <input
                        type="range"
                        min={2.2}
                        max={12}
                        step={0.1}
                        value={selectedLayer.text.fontSizeMm}
                        onChange={(e) =>
                          updateSelectedLayer({
                            text: { ...selectedLayer.text!, fontSizeMm: Number(e.target.value) },
                          })
                        }
                      />
                    </InspectorField>

                    <InspectorField
                      label="Tracking"
                      valueLabel={`${selectedLayer.text.trackingEm.toFixed(2)} em`}
                      canReset={selectedLayer.text.trackingEm !== 0.14}
                      onReset={() =>
                        updateSelectedLayer({
                          text: { ...selectedLayer.text!, trackingEm: 0.14 },
                        })
                      }
                    >
                      <input
                        type="range"
                        min={-0.05}
                        max={0.45}
                        step={0.01}
                        value={selectedLayer.text.trackingEm}
                        onChange={(e) =>
                          updateSelectedLayer({
                            text: { ...selectedLayer.text!, trackingEm: Number(e.target.value) },
                          })
                        }
                      />
                    </InspectorField>
                  </>
                )}

                {selectedLayer.kind !== "curvedText3D" && (
                  <div className="segmented">
                    <button
                      type="button"
                      className={`btn ${selectedLayer.fillMode === "ring" ? "btn-active" : ""}`}
                      onClick={() => updateSelectedLayer({ fillMode: "ring" })}
                    >
                      Ring
                    </button>
                    <button
                      type="button"
                      className={`btn ${selectedLayer.fillMode === "cover" ? "btn-active" : ""}`}
                      onClick={() => updateSelectedLayer({ fillMode: "cover" })}
                    >
                      Full Disc
                    </button>
                  </div>
                )}

                {selectedLayer.fillMode === "ring" || selectedLayer.kind === "curvedText3D" ? (
                  <>
                    <InspectorField
                      label="Radius"
                      valueLabel={`${selectedLayer.radiusMm.toFixed(1)} mm`}
                      help="Radial position on the 24–58 mm writable optical annulus."
                      canReset={selectedLayer.radiusMm !== 41}
                      onReset={() => updateSelectedLayer({ radiusMm: 41 })}
                    >
                      <input
                        type="range"
                        min={26}
                        max={55}
                        step={0.5}
                        value={selectedLayer.radiusMm}
                        onChange={(e) => updateSelectedLayer({ radiusMm: Number(e.target.value) })}
                      />
                    </InspectorField>

                    <InspectorField
                      label="Angle"
                      valueLabel={`${Math.round(selectedLayer.angleDeg)}°`}
                      help="Polar position CCW from 3:00 (90° = 12:00 top, 270° = 6:00 bottom)."
                      canReset={selectedLayer.angleDeg !== 90}
                      onReset={() => updateSelectedLayer({ angleDeg: 90 })}
                    >
                      <input
                        type="range"
                        min={0}
                        max={360}
                        step={1}
                        value={selectedLayer.angleDeg}
                        onChange={(e) => updateSelectedLayer({ angleDeg: Number(e.target.value) })}
                      />
                    </InspectorField>

                    {selectedLayer.kind !== "curvedText3D" && (
                      <InspectorField
                        label="Scale"
                        valueLabel={`${selectedLayer.scale.toFixed(1)} mm`}
                        canReset={selectedLayer.scale !== 10}
                        onReset={() => updateSelectedLayer({ scale: 10 })}
                      >
                        <input
                          type="range"
                          min={3}
                          max={24}
                          step={0.5}
                          value={selectedLayer.scale}
                          onChange={(e) => updateSelectedLayer({ scale: Number(e.target.value) })}
                        />
                      </InspectorField>
                    )}
                  </>
                ) : (
                  <InspectorField
                    label="Cover Zoom"
                    valueLabel={`${selectedLayer.coverZoom.toFixed(2)}×`}
                    canReset={selectedLayer.coverZoom !== 1}
                    onReset={() => updateSelectedLayer({ coverZoom: 1 })}
                  >
                    <input
                      type="range"
                      min={0.4}
                      max={2.2}
                      step={0.05}
                      value={selectedLayer.coverZoom}
                      onChange={(e) => updateSelectedLayer({ coverZoom: Number(e.target.value) })}
                    />
                  </InspectorField>
                )}

                <InspectorField
                  label="Z-Offset (Depth)"
                  valueLabel={`${selectedLayer.zOffsetMm >= 0 ? "+" : ""}${selectedLayer.zOffsetMm.toFixed(1)} mm`}
                  help="Positive floats above the disc surface; negative recesses behind the mirror plane. Keep between -5 and +7 mm for crisp white-LED stereo."
                  canReset={selectedLayer.zOffsetMm !== 0}
                  onReset={() => updateSelectedLayer({ zOffsetMm: 0 })}
                >
                  <input
                    type="range"
                    min={-15}
                    max={15}
                    step={0.5}
                    value={selectedLayer.zOffsetMm}
                    onChange={(e) => updateSelectedLayer({ zOffsetMm: Number(e.target.value) })}
                  />
                </InspectorField>

                {selectedLayer.kind === "model3D" && (
                  <>
                    <InspectorField
                      label="3D Yaw"
                      valueLabel={`${Math.round(selectedLayer.yaw3DDeg)}°`}
                      canReset={selectedLayer.yaw3DDeg !== 0}
                      onReset={() => updateSelectedLayer({ yaw3DDeg: 0 })}
                    >
                      <input
                        type="range"
                        min={-180}
                        max={180}
                        step={1}
                        value={selectedLayer.yaw3DDeg}
                        onChange={(e) => updateSelectedLayer({ yaw3DDeg: Number(e.target.value) })}
                      />
                    </InspectorField>
                    <InspectorField
                      label="3D Pitch"
                      valueLabel={`${Math.round(selectedLayer.pitch3DDeg)}°`}
                      canReset={selectedLayer.pitch3DDeg !== 0}
                      onReset={() => updateSelectedLayer({ pitch3DDeg: 0 })}
                    >
                      <input
                        type="range"
                        min={-90}
                        max={90}
                        step={1}
                        value={selectedLayer.pitch3DDeg}
                        onChange={(e) => updateSelectedLayer({ pitch3DDeg: Number(e.target.value) })}
                      />
                    </InspectorField>
                  </>
                )}

                <InspectorField
                  label="Symmetry"
                  help="Replicate this layer across mirror axes or radially around the disc."
                  canReset={selectedLayer.symmetryMode !== "none"}
                  onReset={() =>
                    updateSelectedLayer({ symmetryMode: "none", repeatCount: 1, symmetrySpacing: 1 })
                  }
                >
                  <div className="segmented segmented-3">
                    {(
                      [
                        ["none", "Off"],
                        ["mirrorX", "L↔R"],
                        ["mirrorY", "T↕B"],
                        ["quad", "Quad"],
                        ["radial", "Radial"],
                        ["kaleidoscope", "Kaleid"],
                      ] as const
                    ).map(([mode, label]) => (
                      <button
                        key={mode}
                        type="button"
                        className={`btn btn-compact ${selectedLayer.symmetryMode === mode ? "btn-active" : ""}`}
                        onClick={() =>
                          updateSelectedLayer({
                            symmetryMode: mode,
                            repeatCount:
                              mode === "radial" || mode === "kaleidoscope"
                                ? Math.max(2, selectedLayer.repeatCount)
                                : 1,
                          })
                        }
                      >
                        {label}
                      </button>
                    ))}
                  </div>
                </InspectorField>

                {(selectedLayer.symmetryMode === "radial" ||
                  selectedLayer.symmetryMode === "kaleidoscope") && (
                  <InspectorField
                    label="Copies"
                    valueLabel={`${selectedLayer.repeatCount}×`}
                    canReset={selectedLayer.repeatCount !== 6}
                    onReset={() => updateSelectedLayer({ repeatCount: 6 })}
                  >
                    <input
                      type="range"
                      min={2}
                      max={selectedLayer.symmetryMode === "kaleidoscope" ? 8 : 12}
                      step={1}
                      value={selectedLayer.repeatCount}
                      onChange={(e) => updateSelectedLayer({ repeatCount: Number(e.target.value) })}
                    />
                  </InspectorField>
                )}

                <InspectorField
                  label="Spectral Tint"
                  help="Shifts grating carrier energy across warm gold, neutral silver, emerald, or prism combs."
                  canReset={selectedLayer.spectralTint !== "neutral"}
                  onReset={() => updateSelectedLayer({ spectralTint: "neutral" })}
                >
                  <select
                    value={selectedLayer.spectralTint}
                    onChange={(e) =>
                      updateSelectedLayer({ spectralTint: e.target.value as SpectralTint })
                    }
                  >
                    {(Object.keys(SPECTRAL_TINT_LABELS) as SpectralTint[]).map((t) => (
                      <option key={t} value={t}>
                        {SPECTRAL_TINT_LABELS[t]}
                      </option>
                    ))}
                  </select>
                </InspectorField>
              </section>
            </>
          ) : (
            <section className="section">
              <h2>Inspector</h2>
              <div className="empty-layer-hint">Select or add a layer to edit geometry and depth.</div>
            </section>
          )}

          <section className="section">
            <h2>Optical Encoding & Span</h2>
            <InspectorField
              label="Parallax Views"
              valueLabel={`${doc.views}`}
              canReset={doc.views !== 16}
              onReset={() => commitDoc((prev) => ({ ...prev, views: 16 }))}
            >
              <input
                type="range"
                min={4}
                max={24}
                step={2}
                value={doc.views}
                onChange={(e) => setDoc((prev) => ({ ...prev, views: Number(e.target.value) }))}
              />
            </InspectorField>

            <InspectorField
              label="Light Elevation"
              valueLabel={`${Math.round(doc.lightElevationDeg)}°`}
              canReset={doc.lightElevationDeg !== 35}
              onReset={() => commitDoc((prev) => ({ ...prev, lightElevationDeg: 35 }))}
            >
              <input
                type="range"
                min={15}
                max={82}
                step={1}
                value={doc.lightElevationDeg}
                onChange={(e) =>
                  setDoc((prev) => ({ ...prev, lightElevationDeg: Number(e.target.value) }))
                }
              />
            </InspectorField>

            <InspectorField
              label="Burn Span"
              valueLabel={isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}
              help="Choose a quick test band or a full 24–58 mm disc burn."
              canReset={doc.span !== "full"}
              onReset={() => commitDoc((prev) => ({ ...prev, span: "full" }))}
            >
              <select
                value={doc.span}
                onChange={(e) =>
                  commitDoc((prev) => ({ ...prev, span: e.target.value as SpanOption }))
                }
              >
                <option value="lab">Lab sample (64 clusters · 4 MB)</option>
                <option value="band">Test band (1,024 clusters · 64 MB)</option>
                <option value="track">Wide band (2,048 clusters · 128 MB)</option>
                <option value="full">
                  {doc.format === "dvdr"
                    ? "Full DVD-R (71,722 clusters · 4.7 GB)"
                    : "Full BD-R (381,856 clusters · 25 GB)"}
                </option>
              </select>
            </InspectorField>
          </section>
        </aside>
      </div>

      {/* Dedicated Modals */}
      <BurnSheetModal
        open={showBurnSheet}
        title={doc.title}
        format={doc.format}
        isoPlan={isoPlan}
        drives={drives}
        selectedDriveId={selectedDriveId}
        probe={probe}
        speed={speed}
        ejectAfter={ejectAfter}
        busyMessage={busyMessage}
        burnProgress={burnProgress}
        viewingInstruction={viewingInstructionFor(doc)}
        isTauri={isTauriRuntime()}
        onSelectDrive={setSelectedDriveId}
        onRefreshDrives={() => void refreshDrives()}
        onEjectDrive={() => void ejectDrive(selectedDriveId)}
        onSpeedChange={setSpeed}
        onEjectAfterChange={setEjectAfter}
        onStartBurn={() => void handleStartBurn()}
        onCancelBurn={() => void cancelBurn()}
        onClose={() => setShowBurnSheet(false)}
      />

      <HomeModal
        open={showHome}
        isTauri={isTauriRuntime()}
        onSelectTemplate={handleSelectTemplate}
        onOpenProjectFile={() => void handleOpenProject(false)}
        onOpenProjectFolder={() => void handleOpenProject(true)}
        onOpenSettings={() => {
          setShowHome(false);
          setShowSettings(true);
        }}
        onClose={() => setShowHome(false)}
      />

      <SettingsModal
        open={showSettings}
        defaultFormat={doc.format}
        defaultSpeed={speed}
        ejectAfter={ejectAfter}
        onDefaultFormatChange={(fmt: DiscFormat) =>
          commitDoc((prev) => ({
            ...prev,
            format: fmt,
            mediaPreset: fmt === "dvdr" ? "dvdR47" : "cmcmagBA5",
          }))
        }
        onDefaultSpeedChange={setSpeed}
        onEjectAfterChange={setEjectAfter}
        onClose={() => setShowSettings(false)}
      />
    </div>
  );
}
