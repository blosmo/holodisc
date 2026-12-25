import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  discLibrary, measurementReady, libraryFor, measuredProduct, measuredProfile, needsPlainRing, packCode, setupRings, type DiscProfile, type ProfileFormat,
} from "@holodisc/optical/discProfiles";
import type { TimingResult } from "@holodisc/optical/discTiming";
import { burnHologramStream, cancelBurn, ejectDrive, inspectFinishedDisc, probeDrive, timeDiscReads, type BurnProgress, type DiscProbe, type FinishedDisc, type OpticalDrive } from "../tauriBridge";
import { discKind, newProfileId, readStore, saveDiscProfile } from "../lib/discProfileStore";
import { formatDriveRates } from "../lib/burnRates";
import { listProducts, logProblem, measureDisc, packName, setupCopy, setupImageSpec, setupFormat, setupPreview, setupProblem, setupState, timingLog, type SetupHost, type TimingLog } from "../lib/discSetup";
import { saveJson } from "../lib/saveFile";
import { BurnProgressCard, LaserChamber, useElapsedSecs } from "./BurnStage";
import { IconCheckCircle, IconClose, IconDisc } from "./Icons";

const nativeHost: SetupHost = {
  probe: probeDrive, inspect: inspectFinishedDisc, time: timeDiscReads, eject: ejectDrive, cancelBurn,
  burn: (driveId, spec, onProgress, disc) => burnHologramStream(driveId, spec, "max", false, onProgress, undefined, undefined, disc),
};

type Step =
  | { at: "choose" }
  | { at: "list" }
  | { at: "burn"; format: ProfileFormat; progress: BurnProgress | null }
  | { at: "measure"; format: ProfileFormat; fraction: number }
  | { at: "reload" }
  | { at: "look" }
  | { at: "faint" }
  | { at: "ready" }
  | { at: "problem"; text: string; useList: boolean; log?: TimingLog };

/** The test disc as it looks under a lamp. */
function RingDisc() {
  return <svg className="setup-disc" viewBox="-60 -60 120 120" aria-hidden="true">
    <circle r="58" className="setup-disc-body" />
    {setupRings.map(([a, b]) => <circle key={a} r={(a + b) / 2} strokeWidth={b - a} className="setup-disc-ring" />)}
    <circle r="22" className="setup-disc-hub" />
    <circle r="7.5" className="setup-disc-hole" />
  </svg>;
}

/** The same live view, bar and buttons as the burn sheet, for the burn and then the measurement. */
export function WorkView({ step, rings, stopping, onStop }: {
  step: Extract<Step, { at: "burn" | "measure" }>;
  /** The disc in the drive holds the test rings. */
  rings: boolean;
  stopping: boolean;
  onStop: () => void;
}) {
  const [software, setSoftware] = useState(false);
  const field = useMemo(() => setupPreview(step.format, rings), [step.format, rings]);
  const burning = step.at === "burn";
  const progress = burning ? step.progress : null;
  const percent = burning ? undefined : Math.floor(step.fraction * 100);
  const elapsed = useElapsedSecs(progress, true);
  const rates = formatDriveRates(progress);
  return <>
    <div className="burn-mac-header"><div className="burn-mac-header-text">
      <h2 id="disc-setup-title">{burning ? setupCopy.burning : setupCopy.measuring}</h2>
      <div className="burn-mac-subtitle">{setupCopy.keep}</div>
    </div></div>
    <div className="insp-divider" />
    <div className="burn-mac-active-body">
      <LaserChamber field={field} format={step.format} startMm={field.rMinMm} endMm={field.rMaxMm}
        progress={progress} reading={!burning} percent={percent}
        readout={burning ? `Laser${rates ? "" : " · Requested Max"}` : undefined}
        software={software} onSoftware={() => setSoftware(true)} />
      <BurnProgressCard progress={progress} percent={percent} rates={rates} elapsedSecs={elapsed}
        label={burning ? undefined : setupCopy.measuring} />
    </div>
    <div className="insp-divider" />
    <div className="modal-footer burn-mac-footer">
      <button type="button" className={burning ? "btn btn-danger" : "btn"} disabled={stopping} onClick={onStop}>
        {stopping ? "Stopping…" : burning ? "Cancel Burn" : "Stop"}
      </button>
    </div>
  </>;
}

export function DiscSetup({ drives, driveId, again, host = nativeHost, onRefresh, onClose, onSaved }: {
  drives: OpticalDrive[];
  driveId: string;
  /** Measures an existing profile again and keeps its name. */
  again?: DiscProfile;
  host?: SetupHost;
  /** Lists the drives again, for one that was unplugged or connected late. */
  onRefresh?: () => Promise<void>;
  onClose: () => void;
  onSaved?: (profile: DiscProfile) => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const physical = drives.filter((d) => !d.isVirtual);
  const [selected, setSelected] = useState(() => physical.find((d) => d.id === driveId)?.id ?? physical[0]?.id ?? "");
  const [step, setStep] = useState<Step>({ at: "choose" });
  const [probe, setProbe] = useState<DiscProbe | null>(null);
  const [note, setNote] = useState("");
  const [checking, setChecking] = useState(false);
  const [query, setQuery] = useState("");
  const [type, setType] = useState<ProfileFormat | null>(null);
  const [stopping, setStopping] = useState(false);
  /** Saved as soon as the drive has measured it, so closing the app never loses a test disc. */
  const [saved, setSaved] = useState<DiscProfile | null>(null);
  const burned = useRef(false);
  const abort = useRef<AbortController | null>(null);
  const drive = physical.find((d) => d.id === selected);

  useEffect(() => {
    const node = dialog.current!;
    node.showModal();
    // Not on a button: a stray Enter must never start a burn.
    node.querySelector<HTMLElement>("#disc-setup-title")?.focus();
    return () => { abort.current?.abort(); node.close(); };
  }, []);

  // Follow the drive list only before the work starts. A test disc stays with its own drive.
  const next = step.at === "choose" && !drive ? physical[0]?.id ?? "" : selected;
  useEffect(() => { setSelected(next); }, [next]);

  const [round, setRound] = useState(0);
  const asked = useRef("");
  useEffect(() => {
    let current = true;
    if (asked.current !== selected) {
      asked.current = selected;
      setProbe(null);
      setNote("");
      setChecking(!!selected);
    }
    if (selected) void host.probe(selected)
      .then((found) => { if (current) { setProbe(found); setNote(""); } },
        (error) => { if (current) { setProbe(null); setNote(error instanceof Error ? error.message : String(error)); } })
      .finally(() => { if (current) setChecking(false); });
    return () => { current = false; };
  }, [host, selected, round]);

  const look = useCallback(async () => {
    await onRefresh?.();
    setRound((r) => r + 1);
  }, [onRefresh]);
  async function check() {
    setChecking(!!selected);
    await look();
  }

  const state = setupState({ drive: !!drive, checking, probe, note });
  // Notice a new burner or disc without a button press.
  const waiting = step.at === "choose" && (state === "noDrive" || state === "empty" || (state === "checking" && !!note));
  useEffect(() => {
    if (!waiting || checking) return;
    const timer = window.setTimeout(() => void look(), 3000);
    return () => window.clearTimeout(timer);
  }, [waiting, checking, round, look]);

  const kind = probe ? discKind(probe.profile) : null;
  const format = probe && setupFormat(probe);

  async function measure(afterBurn: boolean) {
    const control = abort.current = new AbortController();
    setStopping(false);
    setStep({ at: "measure", format: format ?? "cdr700", fraction: 0 });
    let disc: FinishedDisc;
    try { disc = await host.inspect(selected); }
    catch (error) {
      if (afterBurn) setStep({ at: "reload" });
      else setStep({ at: "problem", ...setupProblem(error) });
      return;
    }
    if (!measurementReady[disc.format]) return setStep({ at: "problem", text: setupCopy.state.list.text, useList: true });
    const log = timingLog(disc);
    try {
      const result = await measureDisc(host, selected, disc, (fraction) => setStep({ at: "measure", format: disc.format, fraction }), control.signal, log);
      const profile = save(disc, result);
      void host.eject(selected).catch(() => {});
      if (burned.current) setStep({ at: "look" });
      else ready(profile);
    } catch (error) {
      // Look at the disc again. It may have been blank the last time.
      if (control.signal.aborted) { setStep({ at: "choose" }); void check(); }
      else setStep({ at: "problem", ...setupProblem(error), log: logProblem(log, error) });
    }
  }

  async function burn() {
    if (!probe || !format) return;
    const control = abort.current = new AbortController();
    setStopping(false);
    setStep({ at: "burn", format, progress: null });
    try {
      const end = await host.burn(selected, setupImageSpec(format, drive?.displayName ?? ""),
        (progress) => setStep({ at: "burn", format, progress }), probe);
      if (end.stage !== "completed") throw new Error("The burn stopped. This disc can't be used again.");
    } catch (error) {
      setStep({ at: "problem", ...setupProblem(error) });
      return;
    }
    burned.current = true;
    // The burn finished before the drive saw the cancel. The disc is good, so offer to measure it.
    if (control.signal.aborted) setStep({ at: "reload" });
    else await measure(true);
  }

  function stop() {
    abort.current?.abort();
    setStopping(true);
    if (step.at === "burn") void host.cancelBurn();
  }

  function save(disc: FinishedDisc, result: TimingResult) {
    const profile = measuredProfile({
      id: newProfileId(), name: "New pack", format: disc.format, kind: disc.kind,
      // After a test burn, the last probe still describes the blank.
      mediaId: packCode(disc.kind, disc.mediaId, burned.current && probe?.isBlank ? probe.mediaId : null),
      drive: disc.drive, measuredAt: new Date().toISOString(), result,
    });
    return keep(profile, measuredProduct(profile)?.name ?? `${disc.kind} pack`);
  }

  /** Replaces the pack that is measured again. Otherwise adds a new one. */
  function keep(profile: DiscProfile, base: string) {
    const next = saveDiscProfile(again?.format === profile.format && again.kind === profile.kind
      ? { ...profile, id: again.id, name: again.name, plainRing: again.plainRing, mediaId: profile.mediaId || again.mediaId }
      : { ...profile, name: packName(base, readStore().profiles.map((p) => p.name)) });
    setSaved(next);
    return next;
  }

  function ready(profile: DiscProfile) {
    setSaved(profile);
    setStep({ at: "ready" });
    onSaved?.(profile);
  }

  function pick({ hub: _, ...product }: (typeof discLibrary)[number]) {
    try {
      ready(keep({ ...product, id: newProfileId(), plainRing: needsPlainRing(product.format, drive?.displayName) }, product.name));
    } catch (error) { setNote(error instanceof Error ? error.message : String(error)); }
  }

  const code = kind && packCode(kind, probe?.mediaId, probe?.isBlank ? probe.mediaId : null);
  const suggested = kind && code ? new Set(libraryFor(kind, code).map((p) => p.id)) : new Set<string>();
  const list = listProducts({ kind, format, type, query });
  const listed = list.products.sort((a, b) => Number(suggested.has(b.id)) - Number(suggested.has(a.id)));

  const busy = step.at === "burn" || step.at === "measure";
  return <dialog ref={dialog} className={busy ? "disc-setup disc-setup-work" : "disc-setup"} aria-labelledby="disc-setup-title"
    onCancel={(e) => { e.preventDefault(); if (!busy) onClose(); }}>
    {!busy && <button type="button" className="icon-btn disc-setup-close" aria-label="Close disc setup" onClick={onClose}><IconClose /></button>}

    {step.at === "choose" && <div className="disc-setup-center" aria-live="polite" aria-busy={state === "checking"}>
      {state === "blank" ? <RingDisc /> : <IconDisc size={56} aria-hidden="true" className="disc-setup-symbol" />}
      <h2 id="disc-setup-title" tabIndex={-1}>{setupCopy.state[state].title}</h2>
      <p>{state === "problem" ? note || probe?.warning : setupCopy.state[state].text}{state === "blank" && format && ` ${setupCopy.burnTime[format]}`}</p>
      {again && <p>This updates “{again.name}”.</p>}
      {physical.length > 1 && <select className="disc-setup-drives" aria-label="Drive" value={selected} onChange={(e) => setSelected(e.target.value)}>
        {physical.map((d) => <option key={d.id} value={d.id}>{d.displayName}</option>)}
      </select>}
      <div className="disc-setup-actions" key={state}>
        {state === "blank" ? <button type="button" className="btn btn-primary" onClick={() => void burn()}>{setupCopy.burnTest}</button>
          : state === "finished" ? <button type="button" className="btn btn-primary" onClick={() => { burned.current = false; void measure(false); }}>{setupCopy.measure}</button>
          : state === "list" ? <button type="button" className="btn btn-primary" onClick={() => setStep({ at: "list" })}>{setupCopy.listTitle}</button>
          : <button type="button" className="btn" disabled={state === "checking"} onClick={() => void check()}>{setupCopy.checkAgain}</button>}
      </div>
      {state !== "list" && <button type="button" className="disc-setup-link" onClick={() => setStep({ at: "list" })}>No spare disc? Choose from the list</button>}
    </div>}

    {step.at === "list" && <>
      <h2 id="disc-setup-title">{setupCopy.listTitle}</h2>
      <p>{setupCopy.list}</p>
      <input type="search" autoFocus aria-label="Search products" placeholder="Brand or code" value={query} onChange={(e) => setQuery(e.target.value)} />
      {list.types.length > 0 && <div className={`mac-seg-track mac-seg-${list.types.length + 1} disc-setup-types`} role="group" aria-label="Disc type">
        {[{ format: null, name: "All" }, ...list.types].map((t) => <button key={t.name} type="button" aria-pressed={type === t.format}
          className={`mac-seg-btn ${type === t.format ? "mac-seg-active" : ""}`} onClick={() => setType(t.format)}>{t.name}</button>)}
      </div>}
      <ul className="disc-setup-list">
        {listed.map((p) => <li key={p.id}>
          <button type="button" onClick={() => pick(p)}>
            <span><strong>{p.name}</strong><small>{[p.kind, p.hub, suggested.has(p.id) ? "same maker's code as your disc" : ""].filter(Boolean).join(" · ")}</small></span>
          </button>
        </li>)}
        {!listed.length && <li><small>No match. Burn a test disc instead.</small></li>}
      </ul>
      {note && <p role="alert">{note}</p>}
      <div className="disc-setup-actions"><button type="button" className="btn" onClick={() => setStep({ at: "choose" })}>Back</button></div>
    </>}

    {(step.at === "burn" || step.at === "measure") &&
      <WorkView key={step.at} step={step} rings={step.at === "burn" || burned.current} stopping={stopping} onStop={stop} />}

    {step.at === "reload" && <div className="disc-setup-center">
      <h2 id="disc-setup-title">Load the disc again</h2>
      <p>{setupCopy.reload}</p>
      <div className="disc-setup-actions">
        <button type="button" className="btn" onClick={() => void host.eject(selected).catch((e) => setNote(String(e)))}>Open tray</button>
        <button type="button" className="btn btn-primary" onClick={() => void measure(true)}>Measure</button>
      </div>
    </div>}

    {step.at === "look" && <div className="disc-setup-center">
      <RingDisc />
      <h2 id="disc-setup-title">Look at the disc</h2>
      <p>{setupCopy.look}</p>
      <div className="disc-setup-actions">
        <button type="button" className="btn" onClick={() => setStep({ at: "faint" })}>No, or very faint</button>
        <button type="button" className="btn btn-primary" onClick={() => ready(saveDiscProfile({ ...saved!, ringsSeen: true }))}>Yes, four rings</button>
      </div>
    </div>}

    {step.at === "faint" && <div className="disc-setup-center">
      <h2 id="disc-setup-title">Try another brand</h2>
      <p>{setupCopy.noRings}</p>
      <div className="disc-setup-actions">
        <button type="button" className="btn btn-primary" onClick={onClose}>Done</button>
      </div>
    </div>}

    {step.at === "ready" && saved && <div className="disc-setup-center">
      <IconCheckCircle size={56} aria-hidden="true" className="disc-setup-symbol" />
      <h2 id="disc-setup-title">{setupCopy.ready[saved.format]}</h2>
      <p>{setupCopy.saved(saved.name)}</p>
      <div className="disc-setup-actions"><button type="button" autoFocus className="btn btn-primary" onClick={onClose}>Done</button></div>
    </div>}

    {step.at === "problem" && <div className="disc-setup-center">
      <h2 id="disc-setup-title">Setup didn't finish</h2>
      <p role="alert">{step.text}</p>
      {!!step.log?.steps.length && <>
        <p>{setupCopy.logHint}</p>
        <button type="button" className="disc-setup-link" onClick={() => void saveJson(step.log, "holodisc-timing-log.json").catch((error) => setStep({ ...step, text: String(error) }))}>{setupCopy.saveLog}</button>
      </>}
      <div className="disc-setup-actions">
        <button type="button" className="btn" onClick={() => { setStep({ at: "choose" }); void check(); }}>Back</button>
        {step.useList && <button type="button" className="btn btn-primary" onClick={() => setStep({ at: "list" })}>Choose from the list</button>}
      </div>
    </div>}
  </dialog>;
}
