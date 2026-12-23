import { expect, test } from "vitest";
import { parseDiscStatus, stockLookup } from "./stockLookup";

test("drive status gives the disc type and code, and a shared code stays ambiguous", () => {
  const status =
    "Type: CD-R   Name: /dev/disk4\n Space Free: 79:57:69 blocks: 359844 / 736MB\n Space Used: 00:00:00 blocks: 0 / 0MB";
  const { kind, id, blocks } = parseDiscStatus(status, "Start of lead-in: 97:26.66");
  expect({ kind, id, blocks }).toEqual({ kind: "CD-R", id: "97:26.66", blocks: 359844 });
  expect(stockLookup({ kind, "media-id": id, blocks: "359844" })).toMatchObject({ match: "ambiguous" });
  expect(parseDiscStatus("Type: DVD-R   Name: /dev/disk4\n Media ID: TYG03")).toMatchObject({ kind: "DVD-R", id: "TYG03" });
  expect(() => parseDiscStatus(status + "\n" + status)).toThrow();
  expect(() => parseDiscStatus("Type: DVD+R DL")).toThrow();
});
