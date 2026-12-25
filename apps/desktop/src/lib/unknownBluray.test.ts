import { expect, test } from "vitest";
import { unknownBluray } from "./discSetup";

test("only a blank Blu-ray without a built-in track asks for a pack", () => {
  const disc = { ready: true, profile: 0x41, mediaId: "VERBAT IMe", bdPolarity: "htl" } as const;
  expect(unknownBluray(disc, "cmcmagBA5")).toBe(true);
  expect(unknownBluray({ ...disc, mediaId: null }, "cmcmagBA5")).toBe(true);
  expect(unknownBluray(disc, "verbatIMeBX6A031")).toBe(false);
  expect(unknownBluray({ ...disc, mediaId: "CMCMAG BA5" }, "cmcmagBA5")).toBe(false);
  expect(unknownBluray({ ...disc, profile: 0x11 }, "cmcmagBA5")).toBe(false);
  expect(unknownBluray({ ...disc, ready: false }, "cmcmagBA5")).toBe(false);
  expect(unknownBluray(null, "cmcmagBA5")).toBe(false);
});
