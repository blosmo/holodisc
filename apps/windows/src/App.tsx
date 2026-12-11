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
  IconArrowUp,
  IconArrowUpRight,
  IconBowtie,
  IconChevronDown,
  IconChevronLeft,
  IconChevronRight,
  IconCopy,
  IconCube,
  IconDisc,
  IconEye,
  IconEyeOff,
  IconFilm,
  IconFolderPlus,
  IconGrid,
  IconHelp,
  IconHome,
  IconImage,
  IconImport,
  IconLock,
  IconMessageSquare,
  IconMirror,
  IconMoreHorizontal,
  IconMusic,
  IconPause,
  IconPen,
  IconPlay,
  IconRedo,
  IconReset,
  IconSettings,
  IconSnap,
  IconSparkles,
  IconStar,
  IconSun,
  IconSymKaleid,
  IconSymLR,
  IconSymOff,
  IconSymQuad,
  IconSymRadial,
  IconSymTB,
  IconTrash,
  IconTray,
  IconUndo,
  IconUnlock,
} from "./components/Icons";
import { InspectorField } from "./components/InspectorControl";
import { OpticalDiscCanvas } from "./components/OpticalDiscCanvas";
import { SavedAssetsModal, type SavedAssetEntry } from "./components/SavedAssetsModal";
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
  burnHologramStream,
  burnIsoFile,
  cancelBurn,
  closeIsoStream,
  createIsoStream,
  ejectDrive,
  exportHologramIso,
  isTauriRuntime,
  listDrives,
  loadProject,
  openExternalUrl,
  pickOpenProjectPath,
  pickSaveIsoPath,
  pickSaveProjectPath,
  probeDrive,
  saveProject,
  writeIsoChunk,
  type BurnProgress,
  type BurnSpeed,
  type DiscProbe,
  type HologramStreamSpec,
  type HoloDiscProjectPayload,
  type OpticalDrive,
} from "./tauriBridge";

type WorkspaceMode = "design" | "animate" | "mixtape";
type RightInspectorTab = "inspector" | "optical";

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

  // macOS-matched workspace mode & inspector navigation
  const [workspaceMode, setWorkspaceMode] = useState<WorkspaceMode>("design");
  const [inspectorTab, setInspectorTab] = useState<RightInspectorTab>("inspector");
  const [showLayerDetails, setShowLayerDetails] = useState(false);
  const [editingTitle, setEditingTitle] = useState(false);

  // Popovers
  const [showShapeMenu, setShowShapeMenu] = useState(false);
  const [showOverflowMenu, setShowOverflowMenu] = useState(false);
  const [showLightPopover, setShowLightPopover] = useState(false);

  // Hybrid mixtape files
  const [mediaFiles, setMediaFiles] = useState<MediaFileInput[]>([]);
  const [mediaPosition, setMediaPosition] = useState<MediaPosition>("inner");

  // Stage & viewing bench state
  const [viewingPresetId, setViewingPresetId] = useState<ViewingConfigurationPreset>("benchDefault");
  const [showBowtieGuide, setShowBowtieGuide] = useState(false);
  const [showGridGuide, setShowGridGuide] = useState(false);
  const [snapEnabled, setSnapEnabled] = useState(false);
  const [cameraLocked, setCameraLocked] = useState(false);
  const [tiltDeg, setTiltDeg] = useState(0);
  const [azimuthDeg, setAzimuthDeg] = useState(225);
  const [cameraPitchDeg, setCameraPitchDeg] = useState(86);
  const [spinDeg, setSpinDeg] = useState(0);
  const [autoSpin, setAutoSpin] = useState(false);

  // Modals & Saved 3D Assets library
  const [showHome, setShowHome] = useState(false);
  const [showSettings, setShowSettings] = useState(false);
  const [showBurnSheet, setShowBurnSheet] = useState(false);
  const [showSavedAssets, setShowSavedAssets] = useState(false);
  const [savedAssets, setSavedAssets] = useState<SavedAssetEntry[]>(() => {
    try {
      const raw = localStorage.getItem("holodisc.saved3dAssets.v1");
      if (!raw) return [];
      const parsed = JSON.parse(raw);
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  });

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
  const unifiedImportRef = useRef<HTMLInputElement | null>(null);
  const mixtapeInputRef = useRef<HTMLInputElement | null>(null);

  const closePopovers = useCallback(() => {
    setShowShapeMenu(false);
    setShowOverflowMenu(false);
    setShowLightPopover(false);
  }, []);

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

  // Explicitly allow null selection so "< Disc Settings" reveals Disc Settings cleanly
  const selectedLayer = useMemo(
    () => (selectedLayerId ? doc.layers.find((l) => l.id === selectedLayerId) ?? null : null),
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
    () => composeStudioField(doc, { radialBins: 240, angularBins: 960 }),
    [doc],
  );

  const targetClusters = useMemo(() => {
    if (doc.span === "lab") return 64;
    if (doc.span === "band") return 1024;
    if (doc.span === "track") return 2048;
    if (doc.span === "quickRing") return doc.format === "dvdr" ? 9_000 : 48_000;
    if (doc.span === "halfDisc") return doc.format === "dvdr" ? 34_000 : 182_000;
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
      const preferredPhysical =
        list.find(
          (d) =>
            !d.isVirtual &&
            !d.product.toUpperCase().includes("VIRTUAL") &&
            !d.displayName.toUpperCase().includes("VIRTUAL"),
        ) ?? list.find((d) => !d.isVirtual);
      if (list.length > 0) {
        const current = list.find((d) => d.id === selectedDriveId);
        if (!current) {
          setSelectedDriveId((preferredPhysical ?? list[0]).id);
        } else if (current.isVirtual && preferredPhysical) {
          setSelectedDriveId(preferredPhysical.id);
        }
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

  const addLayer = useCallback(
    (layer: StudioLayer) => {
      commitDoc((prev) => ({ ...prev, layers: [...prev.layers, layer] }));
      setSelectedLayerId(layer.id);
      setWorkspaceMode("design");
      setInspectorTab("inspector");
    },
    [commitDoc],
  );

  const importMeshFromFile = useCallback(
    async (file: File) => {
      try {
        const buf = await file.arrayBuffer();
        const { mesh, objText } = parseMeshFile(file.name, buf);
        const cleanName = file.name.replace(/\.(obj|stl)$/i, "");
        const triCount = Math.round(mesh.indices.length / 3);
        addLayer(
          createShapeLayer("star", {
            name: cleanName,
            customMesh: mesh,
            objText,
          }),
        );
        // Save lightweight OBJ meshes (< 1.5 MB) to local Saved 3D Assets library
        if (objText.length < 1_500_000) {
          setSavedAssets((prev) => {
            const entry: SavedAssetEntry = {
              id: nextLayerId("asset"),
              name: cleanName,
              triangles: triCount,
              savedAt: new Date().toISOString(),
              objText,
            };
            const next = [entry, ...prev.filter((a) => a.name !== cleanName)].slice(0, 12);
            try {
              localStorage.setItem("holodisc.saved3dAssets.v1", JSON.stringify(next));
            } catch {
              // Ignore quota errors
            }
            return next;
          });
        }
        setStatusNotice({
          kind: "ok",
          text: `Imported ${mesh.name} (${triCount} triangles).`,
        });
      } catch (err) {
        setStatusNotice({ kind: "error", text: String(err) });
      }
    },
    [addLayer],
  );

  const exportZoetropeDecalSvg = useCallback(() => {
    closePopovers();
    const safeTitle = (doc.title || "HOLODISC").replace(/[<>&"]/g, "");
    const ticks: string[] = [];
    for (let i = 0; i < 24; i++) {
      const a = (i / 24) * Math.PI * 2;
      const r0 = i % 2 === 0 ? 53.5 : 55.2;
      const r1 = 58.2;
      ticks.push(
        `<line x1="${(60 + Math.cos(a) * r0).toFixed(2)}" y1="${(60 + Math.sin(a) * r0).toFixed(2)}" x2="${(60 + Math.cos(a) * r1).toFixed(2)}" y2="${(60 + Math.sin(a) * r1).toFixed(2)}" stroke="#111" stroke-width="${i % 2 === 0 ? "0.45" : "0.25"}" />`,
      );
    }
    const svg = `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="120mm" height="120mm" viewBox="0 0 120 120">
  <circle cx="60" cy="60" r="59.5" fill="#ffffff" stroke="#111111" stroke-width="0.4" />
  <circle cx="60" cy="60" r="22.5" fill="none" stroke="#999999" stroke-width="0.3" stroke-dasharray="1.5 1.5" />
  <circle cx="60" cy="60" r="7.5" fill="none" stroke="#111111" stroke-width="0.4" />
  ${ticks.join("\n  ")}
  <text x="60" y="34" text-anchor="middle" font-family="Segoe UI, Helvetica, Arial, sans-serif" font-size="4.4" font-weight="700" letter-spacing="0.6" fill="#111111">${safeTitle}</text>
  <text x="60" y="92" text-anchor="middle" font-family="Segoe UI, Helvetica, Arial, sans-serif" font-size="2.6" letter-spacing="0.4" fill="#555555">HOLODISC · ${doc.format === "dvdr" ? "DVD-R 4.7 GB" : "BD-R 25 GB"} · ${RENDER_STYLE_LABELS[doc.renderStyle].toUpperCase()}</text>
</svg>`;
    const blob = new Blob([svg], { type: "image/svg+xml;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `${(doc.title || "holodisc").toLowerCase().replace(/[^a-z0-9]+/g, "-")}-zoetrope-decal.svg`;
    a.click();
    URL.revokeObjectURL(url);
    setStatusNotice({ kind: "ok", text: "Exported 120 mm Zoetrope top-label SVG decal." });
  }, [closePopovers, doc.title, doc.format, doc.renderStyle]);

  const importImageFromFile = useCallback(
    (file: File) => {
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
    },
    [addLayer],
  );

  const handleOpenProject = useCallback(
    async (pickFolder = false) => {
      closePopovers();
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
              // Fall back to starter shape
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
    [commitDoc, closePopovers],
  );

  const handleSaveProject = useCallback(async () => {
    closePopovers();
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
  }, [doc, closePopovers]);

  const buildNativeStreamSpec = useCallback(async (): Promise<HologramStreamSpec> => {
    if (!isoPlan) throw new Error("ISO plan is unavailable.");
    // Generate only cluster 0 (64 KiB ISO-9660 volume descriptors + root directory) in <1 ms;
    // native Rust streams clusters 1..totalClusters directly in RAM at >400 MB/s.
    let cluster0: Uint8Array | null = null;
    for await (const chunk of generateIsoClustersAsync({
      mode: "hologram",
      format: doc.format,
      clusters: targetClusters,
      field,
      volumeId: doc.title,
      media: [],
      mediaPosition,
    })) {
      cluster0 = chunk.bytes;
      break;
    }
    if (!cluster0) throw new Error("Failed to build ISO-9660 cluster 0 metadata.");

    const fieldU8 = new Array<number>(field.field.length);
    for (let i = 0; i < field.field.length; i++) {
      fieldU8[i] = Math.max(0, Math.min(255, Math.round(field.field[i] * 255)));
    }
    return {
      format: doc.format,
      totalClusters: targetClusters,
      radialBins: field.radialBins,
      angularBins: field.angularBins,
      rMinMm: field.rMinMm,
      rMaxMm: field.rMaxMm,
      rCov0Mm: isoPlan.coveredRadiusMm[0],
      rCov1Mm: isoPlan.coveredRadiusMm[1],
      carrierBytes: field.cell ? [...field.cell.carrier.bytes] : [0xaa],
      fillerBytes: field.cell ? [...field.cell.filler.bytes] : [0x00],
      fieldU8,
      metadataCluster0: Array.from(cluster0),
    };
  }, [isoPlan, doc.format, doc.title, targetClusters, field, mediaPosition]);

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
    closePopovers();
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
      setBusyMessage("Writing optical ISO (native Rust encoder)...");
      const outPath =
        mediaFiles.length === 0
          ? await exportHologramIso(savePath, await buildNativeStreamSpec())
          : await streamIsoToPath(savePath);
      setStatusNotice({ kind: "ok", text: `Exported ISO image to ${outPath}` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    } finally {
      setBusyMessage(null);
    }
  }, [
    closePopovers,
    isoPlan,
    doc.format,
    doc.title,
    targetClusters,
    field,
    mediaFiles,
    mediaPosition,
    buildNativeStreamSpec,
    streamIsoToPath,
  ]);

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
      let result: BurnProgress;
      if (mediaFiles.length === 0) {
        // Direct native Rust streaming into Win32 SCSI SPTI — zero temp ISO file, instant start.
        setBusyMessage("Starting direct optical stream...");
        const spec = await buildNativeStreamSpec();
        setBusyMessage(null);
        result = await burnHologramStream(
          selectedDriveId,
          spec,
          speed,
          ejectAfter,
          (progress) => setBurnProgress(progress),
        );
      } else {
        setBusyMessage("Packing Hybrid Mixtape ISO stream...");
        const tempIso = await streamIsoToPath("");
        setBusyMessage(null);
        result = await burnIsoFile(
          selectedDriveId,
          tempIso,
          speed,
          ejectAfter,
          (progress) => setBurnProgress(progress),
          true,
        );
      }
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
  }, [
    isoPlan,
    mediaFiles.length,
    buildNativeStreamSpec,
    streamIsoToPath,
    selectedDriveId,
    speed,
    ejectAfter,
  ]);

  // Global keyboard shortcuts matching macOS Studio ergonomics
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        closePopovers();
        setEditingTitle(false);
        return;
      }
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
  }, [
    closePopovers,
    handleUndo,
    handleRedo,
    handleSaveProject,
    handleOpenProject,
    showBurnSheet,
    showHome,
    showSettings,
  ]);

  const isBurning =
    burnProgress !== null && !["completed", "cancelled", "failed"].includes(burnProgress.stage);

  const handleSelectTemplate = (tpl: TemplateId) => {
    const next = createDocumentFromTemplate(tpl);
    commitDoc(() => next);
    setSelectedLayerId(next.layers[0]?.id ?? null);
    setWorkspaceMode("design");
    setInspectorTab("inspector");
    setShowHome(false);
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

  const mirrorSelectedLayer = () => {
    if (!selectedLayer) return;
    if (selectedLayer.symmetryMode === "none") {
      updateSelectedLayer({ symmetryMode: "mirrorX" });
    } else {
      updateSelectedLayer({ angleDeg: (540 - selectedLayer.angleDeg) % 360 });
    }
  };

  const snapSelectedLayer = () => {
    if (!selectedLayer) return;
    const rings = [30, 34, 41, 50];
    const snappedR = rings.reduce((best, r) =>
      Math.abs(r - selectedLayer.radiusMm) < Math.abs(best - selectedLayer.radiusMm) ? r : best,
    );
    const snappedAngle = (Math.round(selectedLayer.angleDeg / 45) * 45) % 360;
    updateSelectedLayer({ radiusMm: snappedR, angleDeg: snappedAngle });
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

  // Drive badge state matching macOS top-right capsule
  const selectedDrive = drives.find((d) => d.id === selectedDriveId) ?? null;
  const isPhysicalDriveReady =
    selectedDrive !== null && !selectedDrive.isVirtual && Boolean(probe?.ready) && Boolean(probe?.isBlank);
  const burnPct =
    burnProgress && burnProgress.totalClusters > 0
      ? Math.round((burnProgress.clustersWritten / burnProgress.totalClusters) * 100)
      : 0;
  const driveStatusText = isBurning
    ? `Burning ${burnPct}%`
    : selectedDrive && !selectedDrive.isVirtual
      ? probe?.ready
        ? probe.isBlank
          ? `${probe.profileName} Ready`
          : "Disc Not Blank"
        : "Drive Empty"
      : "Drive Empty";

  // Radial disc map proportions (0 -> 60 mm physical disc)
  const coveredStartMm = isoPlan?.coveredRadiusMm[0] ?? 24;
  const coveredEndMm = isoPlan?.coveredRadiusMm[1] ?? 58;
  const mediaBytes = mediaFiles.reduce((acc, f) => acc + f.sizeBytes, 0);
  const holoWidthPct = Math.max(8, ((coveredEndMm - coveredStartMm) / 34) * 100);
  const selectedIndex = selectedLayer
    ? doc.layers.findIndex((l) => l.id === selectedLayer.id)
    : -1;

  return (
    <div
      className="studio-shell"
      onClick={() => {
        if (showShapeMenu || showOverflowMenu || showLightPopover) closePopovers();
      }}
    >
      {/* Hidden unified file inputs */}
      <input
        ref={meshInputRef}
        type="file"
        accept=".obj,.stl"
        hidden
        onChange={(e) => {
          const file = e.target.files?.[0];
          e.target.value = "";
          if (file) void importMeshFromFile(file);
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
          if (file) importImageFromFile(file);
        }}
      />
      <input
        ref={unifiedImportRef}
        type="file"
        accept=".obj,.stl,.png,.jpg,.jpeg,.webp,.svg"
        hidden
        onChange={(e) => {
          const file = e.target.files?.[0];
          e.target.value = "";
          if (!file) return;
          if (/\.(obj|stl)$/i.test(file.name)) {
            void importMeshFromFile(file);
          } else {
            importImageFromFile(file);
          }
        }}
      />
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

      {/* LEFT SIDEBAR — Full height, matches macOS SidebarView.swift */}
      <aside className="sidebar">
        <div className="sidebar-top">
          {/* Disc Overview Card */}
          <div
            className={`disc-overview-card ${selectedLayer === null && workspaceMode === "design" ? "disc-overview-active" : ""}`}
            onClick={() => {
              setSelectedLayerId(null);
              setWorkspaceMode("design");
              setInspectorTab("inspector");
            }}
            onDoubleClick={() => setEditingTitle(true)}
            role="button"
            tabIndex={0}
            onKeyDown={(e) => {
              if (e.key === "Enter" || e.key === " ") {
                e.preventDefault();
                setSelectedLayerId(null);
                setWorkspaceMode("design");
                setInspectorTab("inspector");
              }
            }}
          >
            <div className="disc-overview-meta">
              {editingTitle ? (
                <input
                  className="disc-overview-input"
                  value={doc.title}
                  autoFocus
                  onClick={(e) => e.stopPropagation()}
                  onChange={(e) => {
                    setDoc((prev) => ({ ...prev, title: e.target.value }));
                  }}
                  onBlur={() => setEditingTitle(false)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") setEditingTitle(false);
                  }}
                  aria-label="Project title"
                />
              ) : (
                <div className="disc-overview-title">{doc.title || "Untitled Disc"}</div>
              )}
              <div className="disc-overview-sub">{RENDER_STYLE_LABELS[doc.renderStyle]}</div>
            </div>
          </div>

          {/* Add Element 2x2 + Import File */}
          <div className="quick-add-section">
            <div className="sidebar-label">Add Element</div>
            <div className="quick-add-grid">
              <button
                type="button"
                className="quick-tile"
                onClick={() => addLayer(createCurvedTextLayer("HOLODISC"))}
              >
                <span className="quick-glyph">Aa</span>
                <span>Text</span>
              </button>

              <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
                <button
                  type="button"
                  className="quick-tile quick-tile-dropdown"
                  onClick={() => {
                    setShowOverflowMenu(false);
                    setShowLightPopover(false);
                    setShowShapeMenu((v) => !v);
                  }}
                >
                  <span className="quick-tile-left">
                    <IconStar size={13} />
                    <span>Shape</span>
                  </span>
                  <IconChevronDown size={11} className="muted-icon" />
                </button>
                {showShapeMenu && (
                  <div className="menu-popover shape-popover">
                    {(Object.keys(SHAPE_LABELS) as ShapeId[]).map((sid) => (
                      <button
                        key={sid}
                        type="button"
                        className="menu-item"
                        onClick={() => {
                          addLayer(createShapeLayer(sid));
                          setShowShapeMenu(false);
                        }}
                      >
                        <IconCube size={13} />
                        <span>{SHAPE_LABELS[sid]}</span>
                      </button>
                    ))}
                  </div>
                )}
              </div>

              <button
                type="button"
                className="quick-tile"
                onClick={() => imageInputRef.current?.click()}
              >
                <IconImage size={13} />
                <span>Photo</span>
              </button>

              <button
                type="button"
                className="quick-tile"
                onClick={() => meshInputRef.current?.click()}
              >
                <IconCube size={13} />
                <span>3D Model</span>
              </button>
            </div>

            <button
              type="button"
              className="quick-tile quick-tile-full"
              onClick={() => unifiedImportRef.current?.click()}
            >
              <IconImport size={13} />
              <span>Import File…</span>
            </button>
          </div>
        </div>

        <div className="sidebar-divider" />

        {/* Independently scrolling Layers list */}
        <div className="sidebar-layers">
          <div className="sidebar-label-row">
            <span className="sidebar-label">Layers</span>
            <span className="sidebar-count">{doc.layers.length}</span>
          </div>

          <div className="layer-list">
            {doc.layers.length === 0 ? (
              <div className="empty-layer-hint">Add text, a 3D shape, or a file above.</div>
            ) : (
              doc.layers.map((layer) => {
                const active = selectedLayer?.id === layer.id;
                return (
                  <div
                    key={layer.id}
                    className={`layer-row hover-tools-container ${active ? "layer-row-active" : ""} ${!layer.isVisible ? "layer-row-dim" : ""}`}
                    onClick={() => {
                      setSelectedLayerId(layer.id);
                      setWorkspaceMode("design");
                      setInspectorTab("inspector");
                    }}
                    role="button"
                    tabIndex={0}
                    onKeyDown={(e) => {
                      if (e.key === "Enter" || e.key === " ") {
                        e.preventDefault();
                        setSelectedLayerId(layer.id);
                        setWorkspaceMode("design");
                        setInspectorTab("inspector");
                      }
                    }}
                  >
                    <span className={`layer-icon ${active ? "layer-icon-active" : ""}`}>
                      {layer.kind === "curvedText3D" ? (
                        <span className="layer-glyph-aa">Aa</span>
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
                        {layer.isVisible ? <IconEye size={12} /> : <IconEyeOff size={12} />}
                      </button>
                      <button
                        type="button"
                        className="icon-ghost hover-only-tool icon-danger"
                        title="Delete layer"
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
        </div>

        {/* Pinned Sidebar Footer (exact 5-item macOS SidebarView parity) */}
        <div className="sidebar-footer">
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => setShowHome(true)}
            title="Load a ready-to-customize holographic disc template"
          >
            <span className="sidebar-footer-left">
              <IconSparkles size={13} className="accent-icon" />
              <span>Templates</span>
            </span>
            <IconChevronRight size={12} className="muted-icon" />
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => setShowSavedAssets(true)}
            title="Browse imported 3D models saved for reuse"
          >
            <span className="sidebar-footer-left">
              <IconTray size={13} className="muted-icon" />
              <span>Saved 3D Assets</span>
            </span>
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
            title="Recommended USB BD-R burners, blank discs & viewing lights"
          >
            <span className="sidebar-footer-left">
              <IconDisc size={13} className="muted-icon" />
              <span>Hardware Guide</span>
            </span>
            <IconArrowUpRight size={11} className="muted-icon" />
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc/issues")}
            title="Send feedback, ideas, or bug reports"
          >
            <span className="sidebar-footer-left">
              <IconMessageSquare size={13} className="muted-icon" />
              <span>Send Feedback</span>
            </span>
          </button>
          <button
            type="button"
            className="sidebar-footer-btn"
            onClick={() => setShowSettings(true)}
            title="Open Settings"
          >
            <span className="sidebar-footer-left">
              <IconSettings size={13} className="muted-icon" />
              <span>Settings</span>
            </span>
          </button>
        </div>
      </aside>

      {/* CENTER STAGE — Pure obsidian canvas with floating macOS top bar & bottom control dock */}
      <main className="stage">
        <header className="stage-header">
          <div className="stage-header-left">
            <button
              type="button"
              className="stage-icon-btn"
              onClick={() => setShowHome(true)}
              title="Home & Templates"
              aria-label="Home and Templates"
            >
              <IconHome size={14} />
            </button>
            <span className="stage-sep" />
            <button
              type="button"
              className="stage-icon-btn"
              onClick={handleUndo}
              disabled={undoStack.length === 0}
              title="Undo (Ctrl+Z)"
              aria-label="Undo"
            >
              <IconUndo size={14} />
            </button>
            <button
              type="button"
              className="stage-icon-btn"
              onClick={handleRedo}
              disabled={redoStack.length === 0}
              title="Redo (Ctrl+Shift+Z)"
              aria-label="Redo"
            >
              <IconRedo size={14} />
            </button>
            <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
              <button
                type="button"
                className="stage-icon-btn"
                onClick={() => {
                  setShowShapeMenu(false);
                  setShowLightPopover(false);
                  setShowOverflowMenu((v) => !v);
                }}
                title="More Tools"
                aria-label="More Tools"
              >
                <IconMoreHorizontal size={14} />
              </button>
              {showOverflowMenu && (
                <div className="menu-popover overflow-popover-left">
                  <button
                    type="button"
                    className="menu-item"
                    disabled={!isTauriRuntime() || isBurning}
                    onClick={() => void handleOpenProject(true)}
                  >
                    Open .holodisc Folder…
                  </button>
                  <button
                    type="button"
                    className="menu-item"
                    disabled={!isTauriRuntime() || isBurning}
                    onClick={() => void handleOpenProject(false)}
                  >
                    Open project.json…
                  </button>
                  <button
                    type="button"
                    className="menu-item"
                    disabled={!isTauriRuntime() || isBurning}
                    onClick={() => void handleSaveProject()}
                  >
                    Save Project…
                  </button>
                  <div className="menu-sep" />
                  <button
                    type="button"
                    className="menu-item"
                    onClick={exportZoetropeDecalSvg}
                  >
                    Zoetrope Decal (SVG)…
                  </button>
                  <button
                    type="button"
                    className="menu-item"
                    disabled={!isoPlan || isBurning || busyMessage !== null}
                    onClick={() => void handleExportIso()}
                  >
                    Export .ISO Image…
                  </button>
                  <button
                    type="button"
                    className="menu-item"
                    onClick={() => {
                      closePopovers();
                      setShowSavedAssets(true);
                    }}
                  >
                    Saved 3D Assets
                  </button>
                  <button
                    type="button"
                    className="menu-item"
                    onClick={() => {
                      closePopovers();
                      void refreshDrives();
                    }}
                  >
                    Refresh Optical Drives
                  </button>
                  <div className="menu-sep" />
                  <button
                    type="button"
                    className="menu-item"
                    onClick={() => {
                      closePopovers();
                      setShowSettings(true);
                    }}
                  >
                    Settings…
                  </button>
                </div>
              )}
            </div>
          </div>

          {/* Center 3-Mode Pill: Design | Animate | Mixtape */}
          <div className="mode-pill" role="tablist" aria-label="Studio mode">
            <button
              type="button"
              role="tab"
              aria-selected={workspaceMode === "design"}
              className={`mode-tab ${workspaceMode === "design" ? "mode-tab-active" : ""}`}
              onClick={() => setWorkspaceMode("design")}
            >
              <IconPen size={12} className={workspaceMode === "design" ? "accent-icon" : ""} />
              <span>Design</span>
            </button>
            <button
              type="button"
              role="tab"
              aria-selected={workspaceMode === "animate"}
              className={`mode-tab ${workspaceMode === "animate" ? "mode-tab-active" : ""}`}
              onClick={() => setWorkspaceMode("animate")}
            >
              <IconFilm size={12} className={workspaceMode === "animate" ? "accent-icon" : ""} />
              <span>Animate</span>
            </button>
            <button
              type="button"
              role="tab"
              aria-selected={workspaceMode === "mixtape"}
              className={`mode-tab ${workspaceMode === "mixtape" ? "mode-tab-active" : ""}`}
              onClick={() => setWorkspaceMode("mixtape")}
            >
              <IconMusic size={12} className={workspaceMode === "mixtape" ? "accent-icon" : ""} />
              <span>Mixtape{mediaFiles.length > 0 ? ` (${mediaFiles.length})` : ""}</span>
            </button>
          </div>

          {/* Right Drive Status + Burn Disc Pill */}
          <div className="stage-header-right">
            <button
              type="button"
              className="drive-pill"
              onClick={() => setShowBurnSheet(true)}
              title="Optical drive status & burn settings"
            >
              <span
                className={`drive-dot ${isPhysicalDriveReady ? "drive-dot-ready" : isBurning ? "drive-dot-active" : ""}`}
              />
              <span>{driveStatusText}</span>
            </button>

            <button
              type="button"
              className={`burn-pill ${isBurning ? "burn-pill-active" : ""}`}
              onClick={() => setShowBurnSheet(true)}
              disabled={!isoPlan}
            >
              <span>{isBurning ? "Burning…" : "Burn Disc"}</span>
              <IconArrowUp size={12} />
            </button>
          </div>
        </header>

        {/* Unobstructed 120mm Disc Canvas */}
        <div className="canvas-wrap">
          <OpticalDiscCanvas
            field={field}
            format={doc.format}
            tiltDeg={tiltDeg}
            azimuthDeg={azimuthDeg}
            spinDeg={spinDeg}
            cameraPitchDeg={cameraPitchDeg}
            showBowtieGuide={showBowtieGuide}
            showGridGuide={showGridGuide}
            cameraLocked={cameraLocked}
            darkWedgeHalfAngleDeg={activeViewingPreset.darkWedgeHalfAngleDeg}
            spiralShearTrimDeg={doc.spiralShearTrimDeg}
            onCameraChange={(t, a, p) => {
              setTiltDeg(t);
              setAzimuthDeg(a);
              setCameraPitchDeg(p);
            }}
          />
        </div>

        {/* Transient status toast */}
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

        {/* Bottom Centered Floating Glass Control Dock (exact macOS layout) */}
        <div className="stage-bottom-dock-wrap">
          <div className="stage-bottom-dock" onClick={(e) => e.stopPropagation()}>
            <button
              type="button"
              className={`dock-icon-btn ${autoSpin ? "dock-icon-active" : ""}`}
              onClick={() => setAutoSpin((s) => !s)}
              title={autoSpin ? "Pause turntable spin (Space)" : "Spin turntable (Space)"}
              aria-label={autoSpin ? "Pause turntable spin" : "Spin turntable"}
            >
              {autoSpin ? <IconPause size={12} /> : <IconPlay size={12} />}
            </button>

            <span className="dock-sep" />

            <button
              type="button"
              className={`dock-circle-btn ${showGridGuide ? "dock-circle-active" : ""}`}
              onClick={() => setShowGridGuide((v) => !v)}
              title="Show Radial Guides"
              aria-label="Show Radial Guides"
            >
              <IconGrid size={13} />
            </button>

            <button
              type="button"
              className={`dock-circle-btn ${snapEnabled ? "dock-circle-active" : ""}`}
              onClick={() => setSnapEnabled((v) => !v)}
              title="Snap to Guide Rings & Angles"
              aria-label="Snap to Grid"
            >
              <IconSnap size={13} />
            </button>

            <button
              type="button"
              className={`dock-circle-btn ${showBowtieGuide ? "dock-circle-active" : ""}`}
              onClick={() => setShowBowtieGuide((v) => !v)}
              title="Toggle 12:00 / 6:00 Bowtie Sweet-Spot Guide"
              aria-label="Toggle Bowtie Guide"
            >
              <IconBowtie size={13} />
            </button>

            <div className="popover-anchor">
              <button
                type="button"
                className={`dock-circle-btn ${showLightPopover ? "dock-circle-active" : ""}`}
                onClick={() => {
                  setShowShapeMenu(false);
                  setShowOverflowMenu(false);
                  setShowLightPopover((v) => !v);
                }}
                title="Adjust Studio Point Light"
                aria-label="Studio Light Settings"
              >
                <IconSun size={13} />
              </button>

              {showLightPopover && (
                <div className="light-popover">
                  <InspectorField
                    label="Light Elevation"
                    valueLabel={`${Math.round(doc.lightElevationDeg)}°`}
                    canReset={doc.lightElevationDeg !== 35}
                    onReset={() => setDoc((prev) => ({ ...prev, lightElevationDeg: 35 }))}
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
                    label="Light Azimuth"
                    valueLabel={`${Math.round(azimuthDeg)}°`}
                    canReset={azimuthDeg !== 225}
                    onReset={() => setAzimuthDeg(225)}
                  >
                    <input
                      type="range"
                      min={0}
                      max={360}
                      step={1}
                      value={azimuthDeg}
                      onChange={(e) => setAzimuthDeg(Number(e.target.value))}
                    />
                  </InspectorField>
                </div>
              )}
            </div>

            <select
              className="dock-preset-select"
              aria-label="Viewing Preset"
              value={viewingPresetId}
              onChange={(e) => applyViewingPreset(e.target.value as ViewingConfigurationPreset)}
            >
              {VIEWING_PRESETS.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.shortLabel}
                </option>
              ))}
            </select>

            <span className="dock-sep" />

            <button
              type="button"
              className={`dock-circle-btn ${cameraLocked ? "dock-circle-active" : ""}`}
              onClick={() => setCameraLocked((v) => !v)}
              title={cameraLocked ? "Unlock Camera Orbit" : "Lock Camera Orbit"}
              aria-label={cameraLocked ? "Unlock Camera Orbit" : "Lock Camera Orbit"}
            >
              {cameraLocked ? <IconLock size={13} /> : <IconUnlock size={13} />}
            </button>

            <button
              type="button"
              className="dock-icon-btn"
              onClick={() => {
                setAutoSpin(false);
                setSpinDeg(0);
                setCameraLocked(false);
                applyViewingPreset(viewingPresetId);
              }}
              title="Reset camera & light"
              aria-label="Reset camera"
            >
              <IconReset size={13} />
            </button>
          </div>
        </div>
      </main>

      {/* RIGHT INSPECTOR — Full height, matches macOS InspectorView.swift */}
      <aside className="inspector">
        {workspaceMode === "design" && (
          <div className="inspector-top-tabs">
            <div className="mac-seg-track">
              <button
                type="button"
                className={`mac-seg-btn ${inspectorTab === "inspector" ? "mac-seg-active" : ""}`}
                onClick={() => setInspectorTab("inspector")}
              >
                Inspector
              </button>
              <button
                type="button"
                className={`mac-seg-btn ${inspectorTab === "optical" ? "mac-seg-active" : ""}`}
                onClick={() => setInspectorTab("optical")}
              >
                Optical
              </button>
            </div>
          </div>
        )}

        <div className="inspector-scroll">
          {/* MIXTAPE MODE INSPECTOR */}
          {workspaceMode === "mixtape" && (
            <div className="inspector-stack">
              <section className="insp-section">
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

                <div className="mac-seg-track">
                  <button
                    type="button"
                    className={`mac-seg-btn ${mediaPosition === "inner" ? "mac-seg-active" : ""}`}
                    onClick={() => setMediaPosition("inner")}
                  >
                    Inner Ring
                  </button>
                  <button
                    type="button"
                    className={`mac-seg-btn ${mediaPosition === "outer" ? "mac-seg-active" : ""}`}
                    onClick={() => setMediaPosition("outer")}
                  >
                    Outer Ring
                  </button>
                </div>
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Radial Disc Map</h2>
                <div className="radial-bar" aria-label="Radial disc band map">
                  <div className="radial-seg radial-hub" style={{ width: "22%" }}>
                    Hub
                  </div>
                  {mediaBytes > 0 && mediaPosition === "inner" && (
                    <div className="radial-seg radial-media" style={{ width: "16%" }}>
                      Media
                    </div>
                  )}
                  <div
                    className="radial-seg radial-holo"
                    style={{ width: `${Math.min(78, Math.max(36, holoWidthPct * 0.72))}%` }}
                  >
                    {coveredStartMm.toFixed(1)}–{coveredEndMm.toFixed(1)} mm
                  </div>
                  {mediaBytes > 0 && mediaPosition === "outer" && (
                    <div className="radial-seg radial-media" style={{ width: "16%" }}>
                      Media
                    </div>
                  )}
                </div>

                <div className="telemetry-grid">
                  <div className="metric-card">
                    <span className="metric-label">Attached Files</span>
                    <span className="metric-value">{mediaFiles.length}</span>
                  </div>
                  <div className="metric-card">
                    <span className="metric-label">Media Size</span>
                    <span className="metric-value">{formatBytes(mediaBytes)}</span>
                  </div>
                </div>
              </section>

              {mediaFiles.length > 0 && (
                <>
                  <div className="insp-divider" />
                  <section className="insp-section">
                    <h2>Disc Files ({mediaFiles.length})</h2>
                    <div className="media-list">
                      {mediaFiles.map((m, idx) => (
                        <div key={`${m.path}-${idx}`} className="media-item">
                          <span title={m.path}>{m.path}</span>
                          <button
                            type="button"
                            className="icon-ghost icon-danger"
                            title="Remove file"
                            onClick={() =>
                              setMediaFiles((prev) => prev.filter((_, i) => i !== idx))
                            }
                          >
                            <IconTrash size={12} />
                          </button>
                        </div>
                      ))}
                    </div>
                  </section>
                </>
              )}
            </div>
          )}

          {/* ANIMATE MODE INSPECTOR */}
          {workspaceMode === "animate" && (
            <div className="inspector-stack">
              <section className="insp-section">
                <h2>Turntable & Viewing</h2>
                <button
                  type="button"
                  className={`btn ${autoSpin ? "btn-active" : ""}`}
                  onClick={() => setAutoSpin((s) => !s)}
                >
                  {autoSpin ? <IconPause size={13} /> : <IconPlay size={13} />}
                  {autoSpin ? "Pause Turntable" : "Start 360° Turntable"}
                </button>

                <div className="inline-control-row">
                  <span className="inline-label">Viewing Preset</span>
                  <select
                    className="inline-select"
                    aria-label="Viewing Preset"
                    value={viewingPresetId}
                    onChange={(e) =>
                      applyViewingPreset(e.target.value as ViewingConfigurationPreset)
                    }
                  >
                    {VIEWING_PRESETS.map((p) => (
                      <option key={p.id} value={p.id}>
                        {p.label}
                      </option>
                    ))}
                  </select>
                </div>

                <div className="notice">{activeViewingPreset.viewingGuide}</div>
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Studio Point Light</h2>
                <InspectorField
                  label="Light Elevation"
                  valueLabel={`${Math.round(doc.lightElevationDeg)}°`}
                  canReset={doc.lightElevationDeg !== 35}
                  onReset={() => setDoc((prev) => ({ ...prev, lightElevationDeg: 35 }))}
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
                  label="Light Azimuth"
                  valueLabel={`${Math.round(azimuthDeg)}°`}
                  canReset={azimuthDeg !== 225}
                  onReset={() => setAzimuthDeg(225)}
                >
                  <input
                    type="range"
                    min={0}
                    max={360}
                    step={1}
                    value={azimuthDeg}
                    onChange={(e) => setAzimuthDeg(Number(e.target.value))}
                  />
                </InspectorField>

                <InspectorField
                  label="Disc Tilt"
                  valueLabel={`${tiltDeg >= 0 ? "+" : ""}${tiltDeg.toFixed(0)}°`}
                  canReset={tiltDeg !== 0}
                  onReset={() => setTiltDeg(0)}
                >
                  <input
                    type="range"
                    min={-25}
                    max={25}
                    step={1}
                    value={tiltDeg}
                    onChange={(e) => setTiltDeg(Number(e.target.value))}
                  />
                </InspectorField>
              </section>
            </div>
          )}

          {/* DESIGN MODE -> OPTICAL TAB */}
          {workspaceMode === "design" && inspectorTab === "optical" && (
            <div className="inspector-stack">
              <section className="insp-section">
                <h2>Optical Telemetry</h2>
                <div className="telemetry-grid">
                  <div className="metric-card">
                    <span className="metric-label">Dark Field</span>
                    <span className="metric-value">
                      {(field.darkFieldRatio * 100).toFixed(1)}%
                    </span>
                  </div>
                  <div className="metric-card">
                    <span className="metric-label">+1 Lobe</span>
                    <span className="metric-value">
                      {field.lobes.plusOneDeg === null
                        ? "TIR trapped"
                        : `${field.lobes.plusOneDeg.toFixed(1)}°`}
                    </span>
                  </div>
                  <div className="metric-card">
                    <span className="metric-label">PSN Start</span>
                    <span className="metric-value">
                      {doc.format === "dvdr" ? "0x030000" : "0x00100000"}
                    </span>
                  </div>
                  <div className="metric-card">
                    <span className="metric-label">Burn Image</span>
                    <span className="metric-value">
                      {isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}
                    </span>
                  </div>
                </div>
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Encoding & Span</h2>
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
                    onChange={(e) =>
                      setDoc((prev) => ({ ...prev, views: Number(e.target.value) }))
                    }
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
                    <option value="quickRing">Quick 7 mm</option>
                    <option value="halfDisc">Half 20 mm</option>
                    <option value="full">
                      {doc.format === "dvdr"
                        ? "Full 34 mm DVD-R (4.7 GB)"
                        : "Full 34 mm BD-R (25 GB)"}
                    </option>
                    <option value="band">Lab test band (64 MB)</option>
                  </select>
                </InspectorField>
              </section>

              <div className="insp-divider" />

              <section className="insp-section">
                <h2>Viewing Guide</h2>
                <div className="notice">{viewingInstructionFor(doc)}</div>
              </section>
            </div>
          )}

          {/* DESIGN MODE -> INSPECTOR TAB (Exact macOS InspectorView.swift layout) */}
          {workspaceMode === "design" && inspectorTab === "inspector" && (
            selectedLayer ? (
              <div className="inspector-stack">
                {/* Breadcrumb Row: < Disc Settings    3D Stereo */}
                <div className="insp-breadcrumb-row">
                  <button
                    type="button"
                    className="breadcrumb-link"
                    onClick={() => setSelectedLayerId(null)}
                  >
                    <IconChevronLeft size={13} />
                    <span>Disc Settings</span>
                  </button>
                  <span className="breadcrumb-style">{RENDER_STYLE_LABELS[doc.renderStyle]}</span>
                </div>

                {/* Layer Identity Row + Visibility & Delete */}
                <div className="insp-layer-header">
                  <div className="insp-layer-identity">
                    <span className="insp-layer-icon">
                      {selectedLayer.kind === "curvedText3D" ? (
                        <span className="layer-glyph-aa">Aa</span>
                      ) : selectedLayer.kind === "design2D" ? (
                        <IconImage size={14} />
                      ) : (
                        <IconCube size={14} />
                      )}
                    </span>
                    <span className="insp-layer-title">{selectedLayer.name}</span>
                  </div>
                  <div className="insp-layer-header-actions">
                    <button
                      type="button"
                      className="icon-ghost"
                      title={selectedLayer.isVisible ? "Hide layer" : "Show layer"}
                      onClick={() => updateSelectedLayer({ isVisible: !selectedLayer.isVisible })}
                    >
                      {selectedLayer.isVisible ? <IconEye size={14} /> : <IconEyeOff size={14} />}
                    </button>
                    <button
                      type="button"
                      className="icon-ghost icon-danger"
                      title="Delete layer"
                      onClick={() => removeLayer(selectedLayer.id)}
                    >
                      <IconTrash size={14} />
                    </button>
                  </div>
                </div>

                {/* 3-Button Action Row: Duplicate | Mirror | Snap */}
                <div className="action-trio">
                  <button
                    type="button"
                    className="trio-btn"
                    onClick={() => duplicateLayer(selectedLayer)}
                  >
                    <IconCopy size={12} />
                    <span>Duplicate</span>
                  </button>
                  <button type="button" className="trio-btn" onClick={mirrorSelectedLayer}>
                    <IconMirror size={12} />
                    <span>Mirror</span>
                  </button>
                  <button type="button" className="trio-btn" onClick={snapSelectedLayer}>
                    <IconSnap size={12} />
                    <span>Snap</span>
                  </button>
                </div>

                <div className="insp-divider" />

                {/* TEXT SECTION (for Curved Text layers) */}
                {selectedLayer.kind === "curvedText3D" && selectedLayer.text && (
                  <>
                    <section className="insp-section">
                      <h2>Text</h2>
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

                      <div className="mac-seg-track">
                        <button
                          type="button"
                          className={`mac-seg-btn ${!selectedLayer.text.flipForBottomArc ? "mac-seg-active" : ""}`}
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
                          className={`mac-seg-btn ${selectedLayer.text.flipForBottomArc ? "mac-seg-active" : ""}`}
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
                        canReset={selectedLayer.text.fontSizeMm !== 5.6}
                        onReset={() =>
                          updateSelectedLayer({
                            text: { ...selectedLayer.text!, fontSizeMm: 5.6 },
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
                              text: {
                                ...selectedLayer.text!,
                                fontSizeMm: Number(e.target.value),
                              },
                            })
                          }
                        />
                      </InspectorField>
                    </section>
                    <div className="insp-divider" />
                  </>
                )}

                {/* SHAPE SECTION (for 3D Model layers) */}
                {selectedLayer.kind === "model3D" && (
                  <>
                    <section className="insp-section">
                      <h2>3D Model</h2>
                      <div className="inline-control-row">
                        <span className="inline-label">Shape</span>
                        <select
                          className="inline-select"
                          aria-label="3D Shape"
                          value={selectedLayer.customMesh ? "__custom__" : (selectedLayer.modelId ?? "star")}
                          onChange={(e) => {
                            const val = e.target.value;
                            if (val === "__custom__") return;
                            const sid = val as ShapeId;
                            updateSelectedLayer({
                              modelId: sid,
                              customMesh: undefined,
                              objText: undefined,
                              name: SHAPE_LABELS[sid],
                            });
                          }}
                        >
                          {selectedLayer.customMesh && (
                            <option value="__custom__">{selectedLayer.name} (Custom)</option>
                          )}
                          {(Object.keys(SHAPE_LABELS) as ShapeId[]).map((sid) => (
                            <option key={sid} value={sid}>
                              {SHAPE_LABELS[sid]}
                            </option>
                          ))}
                        </select>
                      </div>
                    </section>
                    <div className="insp-divider" />
                  </>
                )}

                {/* PLACEMENT SECTION */}
                <section className="insp-section">
                  <h2>Placement</h2>

                  {selectedLayer.kind !== "curvedText3D" && (
                    <div className="mac-seg-track">
                      <button
                        type="button"
                        className={`mac-seg-btn ${selectedLayer.fillMode === "ring" ? "mac-seg-active" : ""}`}
                        onClick={() => updateSelectedLayer({ fillMode: "ring" })}
                      >
                        Ring
                      </button>
                      <button
                        type="button"
                        className={`mac-seg-btn ${selectedLayer.fillMode === "cover" ? "mac-seg-active" : ""}`}
                        onClick={() => updateSelectedLayer({ fillMode: "cover" })}
                      >
                        Full Disc
                      </button>
                    </div>
                  )}

                  {selectedLayer.fillMode === "ring" || selectedLayer.kind === "curvedText3D" ? (
                    <>
                      <InspectorField
                        label="Ring Radius"
                        valueLabel={`${selectedLayer.radiusMm.toFixed(1)} mm`}
                        help="Radial position on the 24–58 mm writable optical annulus."
                        canReset={selectedLayer.radiusMm !== 50}
                        onReset={() => updateSelectedLayer({ radiusMm: 50 })}
                      >
                        <input
                          type="range"
                          min={26}
                          max={55}
                          step={snapEnabled ? 2 : 0.5}
                          value={selectedLayer.radiusMm}
                          onChange={(e) => {
                            let val = Number(e.target.value);
                            if (snapEnabled) {
                              for (const r of [30, 34, 41, 50]) {
                                if (Math.abs(val - r) <= 1.2) {
                                  val = r;
                                  break;
                                }
                              }
                            }
                            updateSelectedLayer({ radiusMm: val });
                          }}
                        />
                      </InspectorField>

                      <InspectorField
                        label="Angle"
                        valueLabel={`${Math.round(selectedLayer.angleDeg)}°`}
                        help="Polar angle CCW from 3:00 (90° = 12:00 top, 270° = 6:00 bottom)."
                        canReset={selectedLayer.angleDeg !== 90}
                        onReset={() => updateSelectedLayer({ angleDeg: 90 })}
                      >
                        <input
                          type="range"
                          min={0}
                          max={360}
                          step={snapEnabled ? 15 : 1}
                          value={selectedLayer.angleDeg}
                          onChange={(e) =>
                            updateSelectedLayer({ angleDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>

                      {selectedLayer.kind !== "curvedText3D" && (
                        <InspectorField
                          label="Scale"
                          valueLabel={`${selectedLayer.scale.toFixed(1)} mm`}
                          canReset={selectedLayer.scale !== 12}
                          onReset={() => updateSelectedLayer({ scale: 12 })}
                        >
                          <input
                            type="range"
                            min={3}
                            max={24}
                            step={0.5}
                            value={selectedLayer.scale}
                            onChange={(e) =>
                              updateSelectedLayer({ scale: Number(e.target.value) })
                            }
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
                        onChange={(e) =>
                          updateSelectedLayer({ coverZoom: Number(e.target.value) })
                        }
                      />
                    </InspectorField>
                  )}
                </section>

                <div className="insp-divider" />

                {/* 3D DEPTH SECTION */}
                <section className="insp-section">
                  <h2>3D Depth</h2>
                  <InspectorField
                    label="Float Depth"
                    valueLabel={`${selectedLayer.zOffsetMm >= 0 ? "+" : ""}${selectedLayer.zOffsetMm.toFixed(1)} mm`}
                    help="Positive floats above the disc surface; negative recesses behind the mirror plane."
                    canReset={selectedLayer.zOffsetMm !== 0}
                    onReset={() => updateSelectedLayer({ zOffsetMm: 0 })}
                  >
                    <input
                      type="range"
                      min={-15}
                      max={15}
                      step={0.5}
                      value={selectedLayer.zOffsetMm}
                      onChange={(e) =>
                        updateSelectedLayer({ zOffsetMm: Number(e.target.value) })
                      }
                    />
                  </InspectorField>

                  <div className="inline-control-row">
                    <span className="inline-label">Shimmer Tint</span>
                    <select
                      className="inline-select"
                      aria-label="Shimmer Tint"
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
                  </div>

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
                          onChange={(e) =>
                            updateSelectedLayer({ yaw3DDeg: Number(e.target.value) })
                          }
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
                          onChange={(e) =>
                            updateSelectedLayer({ pitch3DDeg: Number(e.target.value) })
                          }
                        />
                      </InspectorField>
                    </>
                  )}
                </section>

                <div className="insp-divider" />

                {/* SYMMETRY 3x2 VISUAL ICON TILE GRID (exact macOS match) */}
                <section className="insp-section">
                  <h2>Symmetry</h2>
                  <div className="symmetry-grid">
                    {(
                      [
                        ["none", "Off", IconSymOff],
                        ["mirrorX", "L↔R", IconSymLR],
                        ["mirrorY", "T↕B", IconSymTB],
                        ["quad", "Quad", IconSymQuad],
                        ["radial", "Radial", IconSymRadial],
                        ["kaleidoscope", "Kaleid", IconSymKaleid],
                      ] as const
                    ).map(([mode, label, Icon]) => {
                      const active = selectedLayer.symmetryMode === mode;
                      return (
                        <button
                          key={mode}
                          type="button"
                          className={`sym-tile ${active ? "sym-tile-active" : ""}`}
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
                          <Icon size={15} />
                          <span>{label}</span>
                        </button>
                      );
                    })}
                  </div>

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
                        onChange={(e) =>
                          updateSelectedLayer({ repeatCount: Number(e.target.value) })
                        }
                      />
                    </InspectorField>
                  )}
                </section>

                <div className="insp-divider" />

                {/* COLLAPSIBLE LAYER DETAILS & GRATING */}
                <section className="insp-section">
                  <button
                    type="button"
                    className="disclosure-btn"
                    onClick={() => setShowLayerDetails((v) => !v)}
                    aria-expanded={showLayerDetails}
                  >
                    {showLayerDetails ? (
                      <IconChevronDown size={12} />
                    ) : (
                      <IconChevronRight size={12} />
                    )}
                    <span>Layer Details & Grating</span>
                  </button>

                  {showLayerDetails && (
                    <div className="disclosure-body">
                      {selectedLayer.kind === "curvedText3D" && selectedLayer.text && (
                        <>
                          {/* Equal-height Font Family & Weight dropdowns */}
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
                              value={selectedLayer.text.fontStyle ?? "700"}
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
                                  text: {
                                    ...selectedLayer.text!,
                                    trackingEm: Number(e.target.value),
                                  },
                                })
                              }
                            />
                          </InspectorField>
                        </>
                      )}

                      <InspectorField
                        label="Grating Carrier"
                        valueLabel={`${selectedLayer.carrierPeriodUm.toFixed(2)} µm`}
                        canReset={selectedLayer.carrierPeriodUm !== 1.19}
                        onReset={() => updateSelectedLayer({ carrierPeriodUm: 1.19 })}
                      >
                        <input
                          type="range"
                          min={0.95}
                          max={2.4}
                          step={0.01}
                          value={selectedLayer.carrierPeriodUm}
                          onChange={(e) =>
                            updateSelectedLayer({ carrierPeriodUm: Number(e.target.value) })
                          }
                        />
                      </InspectorField>

                      <div className="equal-row">
                        <button
                          type="button"
                          className="btn btn-compact"
                          style={{ flex: 1 }}
                          disabled={selectedIndex <= 0}
                          onClick={() => moveLayer(selectedIndex, -1)}
                        >
                          Move Up
                        </button>
                        <button
                          type="button"
                          className="btn btn-compact"
                          style={{ flex: 1 }}
                          disabled={selectedIndex < 0 || selectedIndex >= doc.layers.length - 1}
                          onClick={() => moveLayer(selectedIndex, 1)}
                        >
                          Move Down
                        </button>
                      </div>
                    </div>
                  )}
                </section>
              </div>
            ) : (
              /* DISC SETTINGS VIEW (shown when clicking Disc Overview or "< Disc Settings") */
              <div className="inspector-stack">
                <section className="insp-section">
                  <div className="section-title-row hover-tools-container">
                    <h2>Disc Settings</h2>
                    <button
                      type="button"
                      className="icon-ghost hover-only-tool"
                      title="BD-R 25 GB (0.32 µm) gives a jet-black TIR dark field; DVD-R 4.7 GB (0.74 µm) reflects a rainbow shimmer background."
                      aria-label="Help: Disc Settings"
                    >
                      <IconHelp size={12} />
                    </button>
                  </div>

                  <input
                    className="text-input"
                    value={doc.title}
                    onChange={(e) => {
                      setDoc((prev) => ({ ...prev, title: e.target.value }));
                    }}
                    aria-label="Disc title"
                  />

                  <div className="mac-seg-track">
                    <button
                      type="button"
                      className={`mac-seg-btn ${doc.format === "bdr" ? "mac-seg-active" : ""}`}
                      onClick={() =>
                        commitDoc((prev) => ({
                          ...prev,
                          format: "bdr",
                          mediaPreset:
                            prev.mediaPreset === "dvdR47" ? "cmcmagBA5" : prev.mediaPreset,
                        }))
                      }
                    >
                      BD-R 25 GB
                    </button>
                    <button
                      type="button"
                      className={`mac-seg-btn ${doc.format === "dvdr" ? "mac-seg-active" : ""}`}
                      onClick={() =>
                        commitDoc((prev) => ({ ...prev, format: "dvdr", mediaPreset: "dvdR47" }))
                      }
                    >
                      DVD-R 4.7 GB
                    </button>
                  </div>
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Render Style</h2>
                  <div className="mac-seg-track mac-seg-3">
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
                        className={`mac-seg-btn ${doc.renderStyle === styleId ? "mac-seg-active" : ""}`}
                        onClick={() =>
                          commitDoc((prev) => ({ ...prev, renderStyle: styleId as RenderStyle }))
                        }
                      >
                        {label}
                      </button>
                    ))}
                  </div>

                  <div className="inline-control-row">
                    <span className="inline-label">Media Stock</span>
                    <select
                      className="inline-select"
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
                      <option value="cmcmagBA5">CMCMAG BA5</option>
                      <option value="verbatimHTL">Verbatim HTL</option>
                      <option value="sonyBD">Sony BD-R 25 GB</option>
                      <option value="dvdR47">DVD-R 4.7 GB</option>
                    </select>
                  </div>
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Calibration & Burn</h2>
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

                  <InspectorField
                    label="Burn Span"
                    valueLabel={isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}
                    canReset={doc.span !== "full"}
                    onReset={() => commitDoc((prev) => ({ ...prev, span: "full" }))}
                  >
                    <select
                      value={doc.span}
                      onChange={(e) =>
                        commitDoc((prev) => ({ ...prev, span: e.target.value as SpanOption }))
                      }
                    >
                      <option value="quickRing">Quick 7 mm</option>
                      <option value="halfDisc">Half 20 mm</option>
                      <option value="full">
                        {doc.format === "dvdr" ? "Full 34 mm DVD-R (4.7 GB)" : "Full 34 mm BD-R (25 GB)"}
                      </option>
                      <option value="band">Lab test band (64 MB)</option>
                    </select>
                  </InspectorField>
                </section>

                <div className="insp-divider" />

                <section className="insp-section">
                  <h2>Optical Summary</h2>
                  <div className="telemetry-grid">
                    <div className="metric-card">
                      <span className="metric-label">Dark Field</span>
                      <span className="metric-value">
                        {(field.darkFieldRatio * 100).toFixed(1)}%
                      </span>
                    </div>
                    <div className="metric-card">
                      <span className="metric-label">+1 Lobe</span>
                      <span className="metric-value">
                        {field.lobes.plusOneDeg === null
                          ? "TIR trapped"
                          : `${field.lobes.plusOneDeg.toFixed(1)}°`}
                      </span>
                    </div>
                  </div>
                </section>
              </div>
            )
          )}
        </div>
      </aside>

      {/* Dedicated Modals */}
      <BurnSheetModal
        open={showBurnSheet}
        title={doc.title}
        format={doc.format}
        renderStyle={doc.renderStyle}
        has3DModel={doc.layers.some((l) => l.isVisible && l.kind === "model3D")}
        span={doc.span}
        isoPlan={isoPlan}
        mediaBytes={mediaBytes}
        mediaPosition={mediaPosition}
        drives={drives}
        selectedDriveId={selectedDriveId}
        probe={probe}
        speed={speed}
        ejectAfter={ejectAfter}
        busyMessage={busyMessage}
        burnProgress={burnProgress}
        viewingInstruction={viewingInstructionFor(doc)}
        isTauri={isTauriRuntime()}
        onSpanChange={(s) => commitDoc((prev) => ({ ...prev, span: s }))}
        onUseStereo3D={() => commitDoc((prev) => ({ ...prev, renderStyle: "stereoParallax3D" }))}
        onSelectDrive={setSelectedDriveId}
        onRefreshDrives={() => void refreshDrives()}
        onEjectDrive={() => void ejectDrive(selectedDriveId)}
        onSpeedChange={setSpeed}
        onEjectAfterChange={setEjectAfter}
        onExportIso={() => void handleExportIso()}
        onStartBurn={() => void handleStartBurn()}
        onCancelBurn={() => void cancelBurn()}
        onClose={() => {
          setShowBurnSheet(false);
          if (burnProgress && ["completed", "cancelled", "failed"].includes(burnProgress.stage)) {
            setBurnProgress(null);
          }
        }}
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

      <SavedAssetsModal
        open={showSavedAssets}
        assets={savedAssets}
        onInsertAsset={(asset) => {
          try {
            const mesh = parseObjMesh(asset.objText, asset.name);
            addLayer(
              createShapeLayer("star", {
                name: asset.name,
                customMesh: mesh,
                objText: asset.objText,
              }),
            );
            setShowSavedAssets(false);
            setStatusNotice({ kind: "ok", text: `Added ${asset.name} from Saved 3D Assets.` });
          } catch (err) {
            setStatusNotice({ kind: "error", text: String(err) });
          }
        }}
        onDeleteAsset={(id) => {
          setSavedAssets((prev) => {
            const next = prev.filter((a) => a.id !== id);
            try {
              localStorage.setItem("holodisc.saved3dAssets.v1", JSON.stringify(next));
            } catch {
              // ignore
            }
            return next;
          });
        }}
        onImportNew={() => {
          setShowSavedAssets(false);
          meshInputRef.current?.click();
        }}
        onClose={() => setShowSavedAssets(false)}
      />
    </div>
  );
}
