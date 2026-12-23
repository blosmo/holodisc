import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import type { BurnProgress } from "../tauriBridge";
import { setupPreview } from "../lib/discSetup";
import { BurnSheetModal } from "./BurnSheetModal";
import { WorkView } from "./DiscSetup";

const progress: BurnProgress = {
  stage: "writing", bytesWritten: 300 * 65536, totalBytes: 1000 * 65536, clustersWritten: 300, totalClusters: 1000,
  radiusMm: 41, elapsedSecs: 20, speedMbS: 3.4, requestedKbs: 4234, driveStartKbs: 4234, driveEndKbs: 4234,
  usedWrite10Fallback: false, message: "Writing track",
};
const work = (step: Parameters<typeof WorkView>[0]["step"], extra = {}) =>
  renderToStaticMarkup(createElement(WorkView, { step, rings: true, stopping: false, onStop() {}, ...extra }));
const from = (html: string, start: string) => html.slice(html.indexOf(start), html.indexOf('<div class="modal-footer'));

describe("disc setup at work", () => {
  it("shows the test burn exactly as the burn sheet shows any other burn", () => {
    const sheet = renderToStaticMarkup(createElement(BurnSheetModal, {
      printQueue: { canAdd: true, add: () => true }, field: setupPreview("cdr700", true), open: true, isTauri: true, title: "Test",
      format: "cdr700", renderStyle: "stereoParallax3D", drives: [{ id: "E:", isVirtual: false }], selectedDriveId: "E:", speed: "max",
      isoPlan: { totalBytes: progress.totalBytes, coveredRadiusMm: [25, 58] }, probe: null, busyMessage: null, burnProgress: progress,
    } as unknown as Parameters<typeof BurnSheetModal>[0]));
    const setup = work({ at: "burn", format: "cdr700", progress });
    expect(from(setup, '<div class="burn-mac-active-body')).toContain("780 nm");
    expect(from(setup, '<div class="burn-mac-active-body')).toBe(from(sheet, '<div class="burn-mac-active-body'));
    for (const html of [setup, sheet]) expect(html).toContain(">Cancel Burn</button>");
  });

  it("never claims that a laser writes while it measures", () => {
    const html = work({ at: "measure", format: "cdr700", fraction: 0.426 });
    expect(html).toContain("42%");
    expect(html).toContain(">Stop</button>");
    expect(html).not.toMatch(/nm|Cancel Burn|Laser|MiB/);
  });

  it("does not draw rings on a disc with unknown contents", () => {
    expect(new Set(setupPreview("cdr700", true).field)).toEqual(new Set([0, 1]));
    expect(new Set(setupPreview("cdr700", false).field)).toEqual(new Set([0.5]));
  });

  it("disables Stop once it is pressed", () => {
    expect(work({ at: "burn", format: "dvdr", progress: null }, { stopping: true })).toMatch(/disabled="">Stopping…/);
  });
});
