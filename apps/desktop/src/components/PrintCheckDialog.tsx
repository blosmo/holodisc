import { useEffect, useRef, useState } from "react";
import { drawReference, redraw, type Outline, type PrintCheck } from "@holodisc/optical/printCheck";
import { loadAgentModels, agentModels, type AgentModelProvider } from "../lib/agentModels";
import { newProfileId, readStore, saveDiscProfile } from "../lib/discProfileStore";
import { askAboutPhoto, explain, fixedPack, printCheckCopy as copy, type Print } from "../lib/printCheck";
import { IconCheckCircle, IconClose, IconDisc } from "./Icons";
import { loadStoredApiKeys } from "./SettingsModal";

interface Photo { url: string; w: number; h: number; rgba: Uint8ClampedArray<ArrayBuffer>; small: { png: string; w: number; h: number } }
type Step = { at: "photo" } | { at: "outline" } | { at: "working" } | { at: "result"; check: PrintCheck } | { at: "fixed"; name: string };
/** Longest side in pixels: for the match, for the agent, and of the drawn results. */
const LONGEST = 1400, SENT = 800, SHOWN = 440;

async function readPhoto(file: File): Promise<Photo> {
  const bitmap = await createImageBitmap(file, { imageOrientation: "from-image" });
  const scale = Math.min(1, LONGEST / Math.max(bitmap.width, bitmap.height));
  const canvas = Object.assign(document.createElement("canvas"), { width: Math.round(bitmap.width * scale), height: Math.round(bitmap.height * scale) });
  const context = canvas.getContext("2d", { willReadFrequently: true })!;
  context.imageSmoothingQuality = "high";
  context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close();
  const { width: w, height: h } = canvas;
  if (Math.min(w, h) < 500) throw new Error("Use a larger photo of the whole disc.");
  const rgba = context.getImageData(0, 0, w, h).data as Uint8ClampedArray<ArrayBuffer>, url = canvas.toDataURL("image/jpeg", 0.9);
  const less = Math.min(1, SENT / Math.max(w, h));
  const small = Object.assign(document.createElement("canvas"), { width: Math.round(w * less), height: Math.round(h * less) });
  small.getContext("2d")!.drawImage(canvas, 0, 0, small.width, small.height);
  return { url, w, h, rgba, small: { png: small.toDataURL("image/png").split(",")[1], w: small.width, h: small.height } };
}

function connectedAgent(): { provider: AgentModelProvider; key: string; name: string } | null {
  const keys = loadStoredApiKeys(), models = loadAgentModels();
  for (const provider of ["anthropic", "openai"] as const) if (keys[provider]) {
    const model = agentModels[provider].find((m) => m.id === models[provider])!;
    return { provider, key: keys[provider], name: provider === "anthropic" ? `Claude ${model.name}` : model.name };
  }
  return null;
}

function Pixels({ data, label }: { data: Uint8ClampedArray<ArrayBuffer>; label: string }) {
  const canvas = useRef<HTMLCanvasElement>(null), size = Math.sqrt(data.length / 4);
  useEffect(() => { canvas.current?.getContext("2d")?.putImageData(new ImageData(data, size, size), 0, 0); }, [data, size]);
  return <figure><canvas ref={canvas} width={size} height={size} role="img" aria-label={label} /><figcaption>{label}</figcaption></figure>;
}

export function PrintCheckDialog({ print, onClose }: { print: Print; onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null), file = useRef<HTMLInputElement>(null), picture = useRef<SVGSVGElement>(null);
  const [step, setStep] = useState<Step>({ at: "photo" });
  const [photo, setPhoto] = useState<Photo | null>(null);
  const [outline, setOutline] = useState<Outline>({ x: 0, y: 0, radius: 1 });
  const [note, setNote] = useState("");
  const [asking, setAsking] = useState(false);
  const [agent] = useState(connectedAgent);
  const stop = useRef<() => void>(undefined);
  const drag = useRef<{ x: number; y: number; from: Outline } | null>(null);

  useEffect(() => {
    const node = dialog.current!;
    node.showModal();
    return () => { stop.current?.(); node.close(); };
  }, []);
  useEffect(() => { dialog.current?.querySelector<HTMLElement>("h2")?.focus(); }, [step.at]);

  async function choose(picked: File | undefined) {
    if (!picked) return;
    try {
      const next = await readPhoto(picked);
      setPhoto(next);
      setOutline({ x: next.w / 2, y: next.h / 2, radius: Math.min(next.w, next.h) * 0.47 });
      setNote("");
      setStep({ at: "outline" });
    } catch (error) { setNote(error instanceof DOMException ? "HoloDisc can't open this photo. Try a JPEG or PNG." : (error as Error).message); }
  }

  async function ask() {
    if (!photo || !agent) return;
    const abort = new AbortController();
    stop.current = () => abort.abort();
    setAsking(true);
    setNote("");
    try {
      const answer = await askAboutPhoto(agent.provider, agent.key, photo.small.png, photo.small.w, photo.small.h, abort.signal);
      const more = photo.w / photo.small.w, found = answer.outline;
      if (found) setOutline({ x: found.x * more, y: found.y * more, radius: found.radius * more });
      setNote(answer.advice ?? (answer.outline ? copy.placed : "The agent couldn't find the edge. Fit the circles yourself."));
    } catch (error) { if (!abort.signal.aborted) setNote((error as Error).message); }
    finally { if (!abort.signal.aborted) setAsking(false); }
  }

  function run() {
    if (!photo) return;
    const gray = new Uint8Array(photo.w * photo.h);
    for (let i = 0; i < gray.length; i++) gray[i] = 0.3 * photo.rgba[4 * i] + 0.59 * photo.rgba[4 * i + 1] + 0.11 * photo.rgba[4 * i + 2];
    const worker = new Worker(new URL("./printCheck.worker.ts", import.meta.url), { type: "module" });
    stop.current = () => worker.terminate();
    const fail = (text: string) => { worker.terminate(); setNote(text); setStep({ at: "outline" }); };
    worker.onmessage = ({ data }: MessageEvent<{ check?: PrintCheck; error?: string }>) => {
      if (!data.check) return fail(data.error ?? "The check stopped. Try again.");
      worker.terminate();
      setStep({ at: "result", check: data.check });
    };
    worker.onerror = () => fail("The check stopped. Try again.");
    setNote("");
    setStep({ at: "working" });
    worker.postMessage({ gray, w: photo.w, h: photo.h, reference: print.reference, pack: print.pack, outline }, [gray.buffer]);
  }

  const point = (e: React.PointerEvent) => {
    const box = picture.current!.getBoundingClientRect();
    return { x: (e.clientX - box.left) / box.width * photo!.w, y: (e.clientY - box.top) / box.height * photo!.h };
  };
  const nudge = (e: React.KeyboardEvent) => {
    const by = ({ ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] } as Record<string, number[]>)[e.key];
    if (!by) return;
    e.preventDefault();
    const far = e.shiftKey ? 10 : 2;
    setOutline((o) => ({ ...o, x: o.x + by[0] * far, y: o.y + by[1] * far }));
  };

  const check = step.at === "result" ? step.check : null, cause = check?.cause;
  const stored = readStore().profiles.find((p) => p.id === print.pack.id);
  const fix = check && fixedPack(print, check, stored, newProfileId);
  const words = cause && explain(cause.finding, print.pack.format);
  function apply() {
    if (!fix) return;
    try { setStep({ at: "fixed", name: saveDiscProfile(fix.pack).name }); }
    catch { setNote("HoloDisc couldn't save the pack. Try again."); }
  }

  return <dialog ref={dialog} className={step.at === "outline" || cause ? "disc-setup print-check print-check-wide" : "disc-setup print-check"} aria-labelledby="print-check-title"
    onCancel={(e) => { e.preventDefault(); e.stopPropagation(); onClose(); }}>
    <button type="button" className="icon-btn disc-setup-close" aria-label="Close print check" onClick={onClose}><IconClose /></button>
    <input ref={file} type="file" accept="image/*" hidden onChange={(e) => { void choose(e.target.files?.[0]); e.target.value = ""; }} />

    {step.at === "photo" && <div className="disc-setup-center">
      <IconDisc size={56} aria-hidden="true" className="disc-setup-symbol" />
      <h2 id="print-check-title" tabIndex={-1}>{copy.photoTitle}</h2>
      <p>{copy.photo}</p>
      {note && <p role="alert">{note}</p>}
      <div className="disc-setup-actions"><button type="button" className="btn btn-primary" onClick={() => file.current?.click()}>{copy.choose}</button></div>
    </div>}

    {step.at === "outline" && photo && <div className="disc-setup-center">
      <h2 id="print-check-title" tabIndex={-1}>{copy.outlineTitle}</h2>
      <p>{copy.outline}</p>
      <svg ref={picture} className="print-check-photo" viewBox={`0 0 ${photo.w} ${photo.h}`} tabIndex={0} role="application"
        aria-label="Photo of the disc. Move the circles with the arrow keys." onKeyDown={nudge}
        onPointerDown={(e) => { e.currentTarget.setPointerCapture(e.pointerId); drag.current = { ...point(e), from: outline }; }}
        onPointerMove={(e) => { if (drag.current) { const p = point(e), d = drag.current; setOutline({ ...d.from, x: d.from.x + p.x - d.x, y: d.from.y + p.y - d.y }); } }}
        onPointerUp={() => { drag.current = null; }} onPointerCancel={() => { drag.current = null; }}>
        <image href={photo.url} width={photo.w} height={photo.h} />
        {[60, 7.5].map((mm) => <g key={mm} fill="none" vectorEffect="non-scaling-stroke">
          <circle cx={outline.x} cy={outline.y} r={outline.radius * mm / 60} className="print-check-shade" />
          <circle cx={outline.x} cy={outline.y} r={outline.radius * mm / 60} className="print-check-ring" />
        </g>)}
      </svg>
      <label className="print-check-size">{copy.size}<input type="range" min={Math.min(photo.w, photo.h) * 0.2} max={Math.min(photo.w, photo.h)} step={1}
        value={outline.radius} onChange={(e) => setOutline({ ...outline, radius: e.target.valueAsNumber })} /></label>
      {(note || asking) && <p role="status">{asking ? copy.asking(agent!.name) : note}</p>}
      <div className="disc-setup-actions">
        <button type="button" className="btn" onClick={() => file.current?.click()}>Other photo</button>
        <button type="button" className="btn btn-primary" disabled={asking || outline.radius < 200} onClick={run}>{copy.check}</button>
      </div>
      {agent && !asking && <><button type="button" className="disc-setup-link" onClick={() => void ask()}>{copy.ask(agent.name)}</button>
        <br /><small>{copy.askNote(agent.provider === "anthropic" ? "Anthropic" : "OpenAI")}</small></>}
    </div>}

    {step.at === "working" && <div className="disc-setup-center" aria-busy="true">
      <IconDisc size={56} aria-hidden="true" className="disc-setup-symbol print-check-turning" />
      <h2 id="print-check-title" tabIndex={-1}>{copy.working}</h2>
      <p>{copy.workingText}</p>
      <div className="disc-setup-actions"><button type="button" className="btn" onClick={() => { stop.current?.(); setStep({ at: "outline" }); }}>Stop</button></div>
    </div>}

    {check && !cause && <div className="disc-setup-center">
      <h2 id="print-check-title" tabIndex={-1}>{copy.unsureTitle}</h2>
      <p>{copy.unsure}</p>
      <div className="disc-setup-actions">
        <button type="button" className="btn" onClick={() => setStep({ at: "outline" })}>Fit the circles again</button>
        <button type="button" className="btn btn-primary" onClick={() => file.current?.click()}>{copy.choose}</button>
      </div>
    </div>}

    {check && words && photo && <div className="disc-setup-center">
      <h2 id="print-check-title" tabIndex={-1}>{words.title}</h2>
      <p>{words.text}</p>
      <Compare photo={photo} outline={outline} check={check} print={print} />
      {fix?.isNew && <p>{copy.changed}</p>}
      {note && <p role="alert">{note}</p>}
      <div className="disc-setup-actions">
        {fix ? <><button type="button" className="btn" onClick={onClose}>Not now</button>
          <button type="button" className="btn btn-primary" onClick={apply}>{copy.fix}</button></>
          : <button type="button" className="btn btn-primary" onClick={onClose}>Done</button>}
      </div>
    </div>}

    {step.at === "fixed" && <div className="disc-setup-center">
      <IconCheckCircle size={56} aria-hidden="true" className="disc-setup-symbol" />
      <h2 id="print-check-title" tabIndex={-1}>{copy.fixed}</h2>
      <p>{copy.fixedText(step.name)}</p>
      <div className="disc-setup-actions"><button type="button" className="btn btn-primary" onClick={onClose}>Done</button></div>
    </div>}
  </dialog>;
}

function Compare({ photo, outline, check, print }: { photo: Photo; outline: Outline; check: PrintCheck; print: Print }) {
  const [views] = useState(() => {
    const draw = (straight: boolean) => redraw(photo.rgba, photo.w, photo.h, outline, check, SHOWN, straight);
    return { before: draw(false), after: check.cause?.finding.kind === "straight" ? null : draw(true), design: drawReference(print.reference, SHOWN) };
  });
  return <div className="print-check-compare">
    <Pixels data={views.before} label="Your photo" />
    {views.after && <Pixels data={views.after} label="Your photo, straightened" />}
    <Pixels data={views.design} label="Your design" />
  </div>;
}
