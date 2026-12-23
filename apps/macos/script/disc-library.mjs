#!/usr/bin/env node
// Copies the CD and DVD rows of src/bd/stockMeasurements.json into Swift.
// Run it after that file changes. `--check` fails when the copy is out of date.
import { readFileSync, writeFileSync } from "node:fs";

const source = new URL("../../src/bd/stockMeasurements.json", import.meta.url);
const target = new URL(
  "../Sources/HoloDiscCore/DiscLibraryData.swift",
  import.meta.url,
);
const rows = JSON.parse(readFileSync(source, "utf8")).filter(
  ([, kind]) => !kind.startsWith("BD"),
);
const lines = rows.map(
  ([slug, kind, mediaId, hub, sectors, inner, outer, a, b, c]) =>
    `    .init(${[slug, kind, mediaId, hub].map((s) => JSON.stringify(s)).join(", ")}, ${sectors}, ${inner}, ${outer}, [${a}, ${b}, ${c}]),`,
);
const swift = `// Generated from src/bd/stockMeasurements.json by script/disc-library.mjs. Do not edit.

let discLibraryRows: [DiscLibraryRow] = [
${lines.join("\n")}
]
`;
if (process.argv.includes("--check")) {
  if (readFileSync(target, "utf8") !== swift) {
    console.error(
      "DiscLibraryData.swift is out of date. Run: node script/disc-library.mjs",
    );
    process.exit(1);
  }
} else {
  writeFileSync(target, swift);
}
