import { useRef, useState } from "react";
import { checkProfile, MAX_READ_AHEAD, packSource, withReadAhead, type DiscProfile, type ProfileFormat } from "@holodisc/optical/discProfiles";
import { chooseDiscProfile, deleteDiscProfile, newProfileId, saveDiscProfile, useProfileStore } from "../lib/discProfileStore";
import { setupCopy } from "../lib/discSetup";
import { saveJson } from "../lib/saveFile";

function Editor({ profile, onMeasure }: { profile: DiscProfile; onMeasure: (p: DiscProfile) => void }) {
  const [edit, setEdit] = useState(profile);
  const [deleting, setDeleting] = useState(false);
  const [failed, setFailed] = useState("");
  const [savedTo, setSavedTo] = useState("");
  let problem = "";
  try { checkProfile(edit); } catch (error) { problem = (error as Error).message; }
  const changed = JSON.stringify(edit) !== JSON.stringify(profile);
  const number = (field: "twistDeg" | "innerMm" | "outerMm") => (e: React.ChangeEvent<HTMLInputElement>) =>
    setEdit({ ...edit, [field]: e.target.valueAsNumber });
  const shown = (value: number) => Number.isFinite(value) ? Number(value.toFixed(2)) : "";

  const share = async () => {
    setSavedTo("");
    try {
      const path = await saveJson(profile, `${profile.name.toLowerCase().replace(/[^a-z0-9]+/g, "-") || "disc"}.holodisc-disc.json`);
      setFailed("");
      if (path) setSavedTo(path);
    } catch (error) { setFailed(String(error)); }
  };

  return <div className="disc-profile-editor">
    <p className="disc-profile-source">{packSource(profile)}{profile.source === "measured" && profile.measuredAt ? ` on ${new Date(profile.measuredAt).toLocaleDateString()}` : ""}</p>
    <label>Name<input value={edit.name} maxLength={80} onChange={(e) => setEdit({ ...edit, name: e.target.value })} /></label>
    <details>
      <summary>{setupCopy.adjust}</summary>
      <label>Twist<span className="disc-profile-number"><input type="range" aria-label="Twist slider" min={-45} max={45} step={0.5} value={edit.twistDeg || 0} onChange={number("twistDeg")} />
        <input type="number" aria-label="Twist in degrees" min={-45} max={45} step={0.1} value={shown(edit.twistDeg)} onChange={number("twistDeg")} />°</span></label>
      <small>{setupCopy.twist}</small>
      {edit.format !== "cdr700" && <>
        <label>{setupCopy.readAhead}<select value={edit.readAhead ?? 0} onChange={(e) => setEdit(withReadAhead(edit, Number(e.target.value)))}>
          {Array.from({ length: MAX_READ_AHEAD + 1 }, (_, n) => <option key={n} value={n}>{n === 0 ? "Normal" : n === 1 ? "1 block" : `${n} blocks`}</option>)}
        </select></label>
        <small>{setupCopy.readAheadText}</small>
      </>}
      {edit.format === "cdr700" && <>
        <label className="checkbox-row"><input type="checkbox" checked={edit.plainRing} onChange={(e) => setEdit({ ...edit, plainRing: e.target.checked })} />
          <span>Prevent disconnects</span></label>
        <small>{setupCopy.plainRing}</small>
      </>}
      <label>Inner edge (mm)<input type="number" step="any" value={shown(edit.innerMm)} onChange={number("innerMm")} /></label>
      <label>Outer edge (mm)<input type="number" step="any" value={shown(edit.outerMm)} onChange={number("outerMm")} /></label>
      <small>{[edit.mediaId && `Code ${edit.mediaId}`, edit.rmsDeg !== undefined && `±${edit.rmsDeg.toFixed(1)}°`].filter(Boolean).join(" · ")}</small>
    </details>
    {(problem || failed) && <p role="alert">{problem || failed}</p>}
    <div className="disc-profile-actions">
      <button type="button" className="btn btn-compact btn-primary" disabled={!changed || !!problem} onClick={() => saveDiscProfile(edit)}>Save changes</button>
      <button type="button" className="btn btn-compact" onClick={() => onMeasure(profile)}>Measure again</button>
      <button type="button" className="btn btn-compact" onClick={() => void share()}>Export…</button>
      {deleting
        ? <button type="button" className="btn btn-compact btn-danger" onClick={() => deleteDiscProfile(profile.id)}>Delete this pack?</button>
        : <button type="button" className="btn btn-compact" onClick={() => setDeleting(true)}>Delete</button>}
    </div>
    {savedTo && <p role="status">Pack saved to {savedTo}</p>}
  </div>;
}

/** Settings → Optical Drive. Every saved pack, editable. */
export function DiscProfiles({ onSetup }: { onSetup: (again?: DiscProfile) => void }) {
  const { profiles } = useProfileStore();
  const [open, setOpen] = useState<string | null>(null);
  const [problem, setProblem] = useState("");
  const file = useRef<HTMLInputElement>(null);

  async function load(picked: File | undefined) {
    if (!picked) return;
    try {
      const profile = saveDiscProfile({ ...checkProfile(JSON.parse(await picked.text())), id: newProfileId() });
      setProblem("");
      setOpen(profile.id);
    } catch (error) { setProblem(error instanceof SyntaxError ? "This file is not a disc pack." : (error as Error).message); }
  }

  return <div className="settings-group">
    <h3>Disc packs</h3>
    <div className="boxed-list disc-profiles">
      {!profiles.length && <p>Set up a pack of discs once. HoloDisc remembers it.</p>}
      {profiles.map((p) => <div key={p.id} className="disc-profile">
        <button type="button" aria-expanded={open === p.id} onClick={() => setOpen(open === p.id ? null : p.id)}>
          <strong>{p.name}</strong>
          <small>{p.kind} · {p.source === "measured" ? p.ringsSeen ? "Measured and seen" : "Measured" : "From the list"}</small>
        </button>
        {open === p.id && <Editor key={JSON.stringify(p)} profile={p} onMeasure={onSetup} />}
      </div>)}
      <div className="disc-profile-actions">
        <button type="button" className="btn btn-compact btn-primary" onClick={() => onSetup()}>Set up a pack</button>
        <button type="button" className="btn btn-compact" onClick={() => file.current?.click()}>Import</button>
        <input ref={file} type="file" accept=".json,application/json" hidden onChange={(e) => { void load(e.target.files?.[0]); e.target.value = ""; }} />
      </div>
      {problem && <p role="alert">{problem}</p>}
    </div>
  </div>;
}

/** Burn sheet: which pack is in the drive. */
export function DiscProfilePicker({ format, active, onSetup }: {
  format: ProfileFormat; active: DiscProfile | undefined; onSetup: () => void;
}) {
  const { profiles, chosen } = useProfileStore();
  const mine = profiles.filter((p) => p.format === format);
  const missed = !active && !!chosen[format];
  if (!mine.length) return <div className="disc-picker-first">
    <span><strong>{setupCopy.setUpFirst}</strong><small>{setupCopy.setUpFirstText}</small></span>
    <button type="button" className="btn btn-compact btn-primary" onClick={onSetup}>Set up</button>
  </div>;
  return <div className={`disc-picker ${active ? "" : "disc-picker-empty"}`}>
    <label htmlFor="disc-profile-choice">Disc pack</label>
    <select id="disc-profile-choice" value={active?.id ?? ""} onChange={(e) => e.target.value === "setup" ? onSetup() : chooseDiscProfile(format, e.target.value || null)}>
      <option value="">None</option>
      {mine.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
      <option value="setup">Set up a pack…</option>
    </select>
    {!active && <small role="status">{missed
      ? "The pack you used last is a different disc. Pick the one that matches."
      : setupCopy.setUpFirstText.replace("Without it", "Without a pack")}</small>}
  </div>;
}
