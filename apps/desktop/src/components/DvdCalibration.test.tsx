import { renderToStaticMarkup } from "react-dom/server";
import { expect, test } from "vitest";
import { DvdCalibration } from "./DvdCalibration";

test("DVD controls start unset and show both applied measurements at full precision", () => {
  const empty = renderToStaticMarkup(<DvdCalibration value={{}} onChange={() => {}} />);
  expect(empty).not.toContain("checked=");
  expect(empty).toContain('disabled=""');
  const value = { dvdContrast: true, dvdCalibration: { innerRadiusMm: 24.053927, trackPitchUm: 0.74240473 } };
  const applied = renderToStaticMarkup(<DvdCalibration value={value} onChange={() => {}} />);
  expect(applied).toContain("checked=");
  expect(applied).toContain("24.053927 mm · 0.74240473 µm");
  expect(applied).not.toContain("disabled=");
});
