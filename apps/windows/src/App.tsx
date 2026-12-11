import { useEffect, useMemo, useRef, useState } from "react";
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
import {
  modelMesh,
  parseObjMesh,
  projectMultiviewField,
  type Mesh,
  type ModelId,
} from "@holodisc/optical/multiview";
import { OpticalDiscCanvas } from "./components/OpticalDiscCanvas";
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
  type OpticalDrive,
} from "./tauriBridge";

type SpanOption = "lab" | "band" | "track" | "full";

function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

export function App() {
  const [title, setTitle] = useState("Untitled HoloDisc");
  const [format, setFormat] = useState<DiscFormat>("bdr");
  const [modelId, setModelId] = useState<ModelId>("star");
  const [customMesh, setCustomMesh] = useState<Mesh | null>(null);
  const [customObjText, setCustomObjText] = useState<string | null>(null);
  const [views, setViews] = useState(16);
  const [elevationDeg, setElevationDeg] = useState(35);
  const [span, setSpan] = useState<SpanOption>("band");
  const [mediaFiles, setMediaFiles] = useState<MediaFileInput[]>([]);
  const [mediaPosition, setMediaPosition] = useState<MediaPosition>("inner");

  const [tiltDeg, setTiltDeg] = useState(6);
  const [azimuthDeg, setAzimuthDeg] = useState(32);

  const [drives, setDrives] = useState<OpticalDrive[]>([]);
  const [selectedDriveId, setSelectedDriveId] = useState("virtual://bdr");
  const [probe, setProbe] = useState<DiscProbe | null>(null);
  const [speed, setSpeed] = useState<BurnSpeed>("x4");
  const [ejectAfter, setEjectAfter] = useState(true);
  const [burnProgress, setBurnProgress] = useState<BurnProgress | null>(null);
  const [busyMessage, setBusyMessage] = useState<string | null>(null);
  const [statusNotice, setStatusNotice] = useState<{ kind: "info" | "ok" | "error"; text: string } | null>(null);

  const objInputRef = useRef<HTMLInputElement | null>(null);
  const mixtapeInputRef = useRef<HTMLInputElement | null>(null);

  const activeMesh = useMemo(
    () => customMesh ?? modelMesh(modelId),
    [customMesh, modelId],
  );

  const field = useMemo(
    () =>
      projectMultiviewField(activeMesh, {
        views,
        rMinMm: 24,
        rMaxMm: 58,
        lightElevationDeg: elevationDeg,
        radialBins: 64,
        angularBins: 256,
      }),
    [activeMesh, views, elevationDeg],
  );

  const targetClusters = useMemo(() => {
    if (span === "lab") return 64;
    if (span === "band") return 1024;
    if (span === "track") return 2048;
    return format === "dvdr" ? FULL_DVD_CLUSTERS : FULL_DISC_CLUSTERS;
  }, [span, format]);

  const isoPlan = useMemo(() => {
    try {
      return planIso({
        mode: "hologram",
        format,
        clusters: targetClusters,
        volumeId: title,
        media: mediaFiles,
        mediaPosition,
      });
    } catch {
      return null;
    }
  }, [format, targetClusters, title, mediaFiles, mediaPosition]);

  const refreshDrives = async () => {
    try {
      const list = await listDrives();
      setDrives(list);
      if (list.length > 0 && !list.some((d) => d.id === selectedDriveId)) {
        setSelectedDriveId(list[0].id);
      }
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  };

  useEffect(() => {
    void refreshDrives();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!selectedDriveId) return;
    let active = true;
    setProbe(null);
    probeDrive(selectedDriveId)
      .then((res) => {
        if (!active) return;
        setProbe(res);
        if (res.detectedFormat) {
          setFormat(res.detectedFormat);
        }
      })
      .catch((err) => {
        if (!active) return;
        setStatusNotice({ kind: "error", text: String(err) });
      });
    return () => {
      active = false;
    };
  }, [selectedDriveId]);

  const handleOpenProject = async () => {
    try {
      const path = await pickOpenProjectPath();
      if (!path) return;
      const loaded = await loadProject(path);
      setTitle(loaded.title || "Untitled HoloDisc");
      setFormat(loaded.discFormat === "dvdr47" || loaded.mediaPreset === "dvdR47" ? "dvdr" : "bdr");
      setViews(Math.max(4, Math.min(24, loaded.views || 16)));
      setElevationDeg(Math.max(15, Math.min(65, loaded.lightElevationDeg || 35)));
      const firstMeshLayer = loaded.layers.find((l) => l.kind === "model3D");
      if (firstMeshLayer?.objText) {
        setCustomMesh(parseObjMesh(firstMeshLayer.objText, firstMeshLayer.name));
        setCustomObjText(firstMeshLayer.objText);
      } else if (
        firstMeshLayer?.modelId === "star" ||
        firstMeshLayer?.modelId === "crystal" ||
        firstMeshLayer?.modelId === "torus"
      ) {
        setCustomMesh(null);
        setCustomObjText(null);
        setModelId(firstMeshLayer.modelId);
      }
      setStatusNotice({ kind: "ok", text: `Opened ${loaded.title}.` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  };

  const handleSaveProject = async () => {
    try {
      const path = await pickSaveProjectPath(title.replace(/[^A-Za-z0-9_-]+/g, "_") || "HoloDisc");
      if (!path) return;
      const savedPath = await saveProject(path, {
        title,
        discFormat: format === "dvdr" ? "dvdr47" : "bdr25",
        mediaPreset: format === "dvdr" ? "dvdR47" : "cmcmagBA5",
        renderStyle: "stereoParallax3D",
        discSpan: span === "full" ? "full" : "ring",
        lightElevationDeg: elevationDeg,
        views,
        layers: [
          {
            id: "primary-model",
            name: activeMesh.name,
            kind: "model3D",
            isVisible: true,
            modelId: customMesh ? undefined : modelId,
            objText: customObjText ?? undefined,
          },
        ],
      });
      setStatusNotice({ kind: "ok", text: `Saved project to ${savedPath}` });
    } catch (err) {
      setStatusNotice({ kind: "error", text: String(err) });
    }
  };

  const streamIsoToPath = async (targetPath: string): Promise<string> => {
    const openedPath = await createIsoStream(targetPath);
    try {
      let written = 0;
      for await (const chunk of generateIsoClustersAsync({
        mode: "hologram",
        format,
        clusters: targetClusters,
        field,
        volumeId: title,
        media: mediaFiles,
        mediaPosition,
      })) {
        await writeIsoChunk(openedPath, chunk.bytes);
        written++;
        if (written % 16 === 0 || written === targetClusters) {
          setBusyMessage(`Encoding optical ISO (${written} / ${targetClusters} clusters)...`);
        }
      }
    } finally {
      await closeIsoStream(openedPath);
    }
    return openedPath;
  };

  const handleExportIso = async () => {
    if (!isoPlan) return;
    setStatusNotice(null);
    if (!isTauriRuntime()) {
      setBusyMessage("Generating browser preview ISO...");
      try {
        const chunks: ArrayBuffer[] = [];
        for await (const chunk of generateIsoClustersAsync({
          mode: "hologram",
          format,
          clusters: Math.min(targetClusters, 256),
          field,
          volumeId: title,
          media: mediaFiles,
          mediaPosition,
        })) {
          chunks.push(chunk.bytes.slice().buffer);
        }
        const blob = new Blob(chunks, { type: "application/octet-stream" });
        const url = URL.createObjectURL(blob);
        const a = document.createElement("a");
        a.href = url;
        a.download = `${title.toLowerCase().replace(/[^a-z0-9]+/g, "-")}-${format}.iso`;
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
        `${title.replace(/[^A-Za-z0-9_-]+/g, "_") || "holodisc"}-${format}.iso`,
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
  };

  const handleBurn = async () => {
    if (!isoPlan) return;
    setStatusNotice(null);
    setBurnProgress(null);

    if (!isTauriRuntime()) {
      setStatusNotice({
        kind: "info",
        text: "Run inside the Windows Tauri desktop app (`npm run tauri dev`) for direct Win32 SCSI SPTI burning.",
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
  };

  const isBurning =
    burnProgress !== null &&
    !["completed", "cancelled", "failed"].includes(burnProgress.stage);

  const progressPct =
    burnProgress && burnProgress.totalClusters > 0
      ? Math.round((burnProgress.clustersWritten / burnProgress.totalClusters) * 100)
      : 0;

  return (
    <div className="studio-shell">
      <header className="topbar">
        <div className="topbar-brand">
          <div className="brand-mark" aria-hidden="true">
            <div className="brand-mark-hole" />
          </div>
          <input
            className="title-input"
            value={title}
            onChange={(e) => setTitle(e.target.value)}
            aria-label="Project title"
          />
        </div>

        <div className="topbar-actions">
          <button
            type="button"
            className="btn"
            onClick={() => void handleOpenProject()}
            disabled={!isTauriRuntime() || isBurning}
          >
            Open .holodisc
          </button>
          <button
            type="button"
            className="btn"
            onClick={() => void handleSaveProject()}
            disabled={!isTauriRuntime() || isBurning}
          >
            Save .holodisc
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
            className="btn btn-primary"
            onClick={() => void handleBurn()}
            disabled={!isoPlan || isBurning || busyMessage !== null || (probe !== null && !probe.ready)}
          >
            Burn Disc
          </button>
        </div>
      </header>

      <div className="studio-body">
        <aside className="sidebar">
          <section className="section">
            <h2>Disc Format</h2>
            <div className="segmented">
              <button
                type="button"
                className={`btn ${format === "bdr" ? "btn-active" : ""}`}
                onClick={() => setFormat("bdr")}
              >
                BD-R 25 GB
              </button>
              <button
                type="button"
                className={`btn ${format === "dvdr" ? "btn-active" : ""}`}
                onClick={() => setFormat("dvdr")}
              >
                DVD-R 4.7 GB
              </button>
            </div>
            {format === "dvdr" ? (
              <div className="notice notice-warn">
                DVD-R uses a 0.74 µm track pitch (ECMA-267), so it reflects a rainbow background
                instead of BD-R&apos;s jet-black TIR dark field. Tilt ~90° under a point LED for
                highest contrast.
              </div>
            ) : (
              <div className="notice">
                25 GB single-layer HTL BD-R (0.32 µm pitch) traps radial glare under TIR for bright
                3D holograms on a jet-black disc.
              </div>
            )}
          </section>

          <section className="section">
            <h2>3D Model</h2>
            <div className="segmented segmented-3">
              {(["star", "crystal", "torus"] as const).map((id) => (
                <button
                  key={id}
                  type="button"
                  className={`btn ${!customMesh && modelId === id ? "btn-active" : ""}`}
                  onClick={() => {
                    setCustomMesh(null);
                    setCustomObjText(null);
                    setModelId(id);
                  }}
                >
                  {id[0].toUpperCase() + id.slice(1)}
                </button>
              ))}
            </div>
            <button
              type="button"
              className="btn"
              onClick={() => objInputRef.current?.click()}
            >
              {customMesh ? `Loaded: ${customMesh.name}` : "Import .OBJ Mesh"}
            </button>
            <input
              ref={objInputRef}
              type="file"
              accept=".obj"
              hidden
              onChange={(e) => {
                const file = e.target.files?.[0];
                if (!file) return;
                file.text().then((txt) => {
                  try {
                    const parsed = parseObjMesh(txt, file.name);
                    setCustomMesh(parsed);
                    setCustomObjText(txt);
                    setStatusNotice({
                      kind: "ok",
                      text: `Imported ${parsed.name} (${parsed.indices.length / 3} triangles).`,
                    });
                  } catch (err) {
                    setStatusNotice({ kind: "error", text: String(err) });
                  }
                });
              }}
            />
          </section>

          <section className="section">
            <h2>Optical Geometry</h2>
            <div className="field-row">
              <div className="field-header">
                <span>Parallax views</span>
                <strong>{views}</strong>
              </div>
              <input
                type="range"
                min={4}
                max={24}
                step={2}
                value={views}
                onChange={(e) => setViews(Number(e.target.value))}
              />
            </div>

            <div className="field-row">
              <div className="field-header">
                <span>Light elevation</span>
                <strong>{elevationDeg}°</strong>
              </div>
              <input
                type="range"
                min={15}
                max={65}
                step={1}
                value={elevationDeg}
                onChange={(e) => setElevationDeg(Number(e.target.value))}
              />
            </div>

            <div className="field-row">
              <div className="field-header">
                <span>Burn span</span>
                <strong>{isoPlan ? formatBytes(isoPlan.totalBytes) : "Overflow"}</strong>
              </div>
              <select
                value={span}
                onChange={(e) => setSpan(e.target.value as SpanOption)}
              >
                <option value="lab">Lab sample (64 clusters · 4 MB)</option>
                <option value="band">Test band (1,024 clusters · 64 MB)</option>
                <option value="track">Wide band (2,048 clusters · 128 MB)</option>
                <option value="full">
                  {format === "dvdr"
                    ? "Full DVD-R (71,722 clusters · 4.7 GB)"
                    : "Full BD-R (381,856 clusters · 25 GB)"}
                </option>
              </select>
            </div>
          </section>

          <section className="section">
            <h2>Hybrid Mixtape Files</h2>
            <button
              type="button"
              className="btn"
              onClick={() => mixtapeInputRef.current?.click()}
            >
              Add Audio / Photos / Files
            </button>
            <input
              ref={mixtapeInputRef}
              type="file"
              multiple
              hidden
              onChange={(e) => {
                const picked = Array.from(e.target.files ?? []);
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
                        className="btn"
                        onClick={() =>
                          setMediaFiles((prev) => prev.filter((_, i) => i !== idx))
                        }
                      >
                        Remove
                      </button>
                    </div>
                  ))}
                </div>
              </>
            )}
          </section>
        </aside>

        <main className="stage">
          <div className="canvas-wrap">
            <OpticalDiscCanvas
              field={field}
              format={format}
              tiltDeg={tiltDeg}
              azimuthDeg={azimuthDeg}
              onTiltChange={(t, a) => {
                setTiltDeg(t);
                setAzimuthDeg(a);
              }}
            />
            <div className="stage-hint">
              Drag the disc to sweep LED light angle ({Math.round(azimuthDeg)}° · tilt{" "}
              {tiltDeg >= 0 ? "+" : ""}
              {tiltDeg.toFixed(0)}°)
            </div>
          </div>

          <div className="telemetry-bar">
            <div className="metric">
              <span className="metric-label">Dark field ratio</span>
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
                {format === "dvdr" ? "0x030000" : "0x00100000"}
              </span>
            </div>
            <div className="metric">
              <span className="metric-label">Burn band radius</span>
              <span className="metric-value">
                {isoPlan
                  ? `${isoPlan.coveredRadiusMm[0].toFixed(1)}–${isoPlan.coveredRadiusMm[1].toFixed(1)} mm`
                  : "—"}
              </span>
            </div>
          </div>
        </main>

        <aside className="inspector">
          <section className="section">
            <h2>Optical Drive (Win32 SPTI)</h2>
            <select
              value={selectedDriveId}
              onChange={(e) => setSelectedDriveId(e.target.value)}
              disabled={isBurning}
            >
              {drives.map((d) => (
                <option key={d.id} value={d.id}>
                  {d.displayName}
                </option>
              ))}
            </select>
            <div className="segmented">
              <button
                type="button"
                className="btn"
                onClick={() => void refreshDrives()}
                disabled={isBurning}
              >
                Refresh Drives
              </button>
              <button
                type="button"
                className="btn"
                onClick={() => void ejectDrive(selectedDriveId)}
                disabled={isBurning || !isTauriRuntime()}
              >
                Eject Tray
              </button>
            </div>
          </section>

          {probe && (
            <section className="section">
              <h2>Media Status</h2>
              <div className="probe-grid">
                <div>
                  <div className="metric-label">Profile</div>
                  <div className="metric-value">{probe.profileName}</div>
                </div>
                <div>
                  <div className="metric-label">Blank media</div>
                  <div className="metric-value">{probe.isBlank ? "Ready" : "Not blank"}</div>
                </div>
                <div>
                  <div className="metric-label">Spare areas</div>
                  <div className="metric-value">
                    {probe.zeroSpareAreas ? "None (valid)" : "Formatted"}
                  </div>
                </div>
                <div>
                  <div className="metric-label">Max speed</div>
                  <div className="metric-value">
                    {probe.maxWriteSpeedX ? `${probe.maxWriteSpeedX}×` : "Auto"}
                  </div>
                </div>
              </div>
              {probe.warning && <div className="notice notice-warn">{probe.warning}</div>}
            </section>
          )}

          <section className="section">
            <h2>Burn Settings</h2>
            <div className="field-row">
              <div className="field-header">
                <span>Write speed</span>
                <strong>{speed.toUpperCase()}</strong>
              </div>
              <select
                value={speed}
                onChange={(e) => setSpeed(e.target.value as BurnSpeed)}
                disabled={isBurning}
              >
                <option value="x2">2× (highest optical clarity)</option>
                <option value="x4">4× (recommended)</option>
                <option value="x6">6×</option>
                <option value="x8">8× (DVD-R)</option>
                <option value="max">Drive maximum</option>
              </select>
            </div>

            <label className="checkbox-row">
              <input
                type="checkbox"
                checked={ejectAfter}
                onChange={(e) => setEjectAfter(e.target.checked)}
                disabled={isBurning}
              />
              Eject disc when burn completes
            </label>

            {isBurning && (
              <button
                type="button"
                className="btn btn-danger"
                onClick={() => void cancelBurn()}
              >
                Cancel Burn
              </button>
            )}
          </section>

          {(busyMessage || burnProgress) && (
            <section className="section">
              <h2>Burn Progress</h2>
              {busyMessage && <div className="notice">{busyMessage}</div>}
              {burnProgress && (
                <>
                  <div className="progress-track">
                    <div className="progress-fill" style={{ width: `${progressPct}%` }} />
                  </div>
                  <div className="field-header">
                    <span>{burnProgress.message}</span>
                    <strong>{progressPct}%</strong>
                  </div>
                  <div className="probe-grid">
                    <div>
                      <div className="metric-label">Clusters</div>
                      <div className="metric-value">
                        {burnProgress.clustersWritten} / {burnProgress.totalClusters}
                      </div>
                    </div>
                    <div>
                      <div className="metric-label">Laser radius</div>
                      <div className="metric-value">{burnProgress.radiusMm.toFixed(2)} mm</div>
                    </div>
                  </div>
                </>
              )}
            </section>
          )}

          {statusNotice && (
            <div
              className={`notice ${
                statusNotice.kind === "error"
                  ? "notice-error"
                  : statusNotice.kind === "ok"
                    ? "notice-ok"
                    : ""
              }`}
            >
              {statusNotice.text}
            </div>
          )}
        </aside>
      </div>
    </div>
  );
}
