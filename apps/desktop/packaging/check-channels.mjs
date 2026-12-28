// Check the emitted code, including lazy chunks and Vite worker assets.
import { strict as assert } from "node:assert";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

// Both bundles contain the full Japanese dictionary. Exclude only exact
// key/value pairs so a separate UI use of the same words still fails.
const japanese = JSON.parse(readFileSync("src/i18n/ja.json", "utf8"));
const labels = ["Experimental DVD contrast", "Nightly — Experimental build", "Center a 532 nm point light 530 mm above the disc."];

for (const [dir, nightly] of [["dist", false], ["src-tauri/target/nightly-web", true]]) {
  const assets = join(dir, "assets");
  const scripts = readdirSync(assets).filter(name => name.endsWith(".js"));
  assert.ok(scripts.length, dir);
  const code = scripts.map(name => readFileSync(join(assets, name), "utf8")).join("\n");
  for (const label of labels) {
    assert.ok(japanese[label], label);
    const entry = JSON.stringify(label) + ":" + JSON.stringify(japanese[label]);
    assert.equal(code.replaceAll(entry, "").includes(label), nightly, dir + " / " + label);
  }
  for (const marker of ["org.holodisc.nightly.visible", "HD_REF_LINES", "HD_FP_RADIAL"]) {
    assert.equal(code.includes(marker), nightly, `${dir} / ${marker}`);
  }
  for (const marker of ["Full parallax preview", "Drive calibration", "HD_FP_EXPERIMENT", "HD_FP_CAL"]) {
    assert.ok(code.includes(marker), dir + " / " + marker);
  }
  assert.ok(scripts.some(name => name.startsWith("pupil.worker-")), dir);
}

// Validate each channel's native resources as well as the emitted web code.
const config = name => JSON.parse(readFileSync(join("src-tauri", name), "utf8"));
const stableIcons = config("tauri.conf.json").bundle.icon;
const nightlyIcons = config("tauri.nightly.conf.json").bundle.icon;
for (const stable of stableIcons) {
  const nightly = stable.replace("icons/", "icons/nightly/");
  assert.ok(nightlyIcons.includes(nightly), nightly);
  const bytes = readFileSync(join("src-tauri", nightly));
  assert.ok(bytes.length > 0 && !bytes.equals(readFileSync(join("src-tauri", stable))), nightly);
}
assert.ok(nightlyIcons.every(path => path.startsWith("icons/nightly/")));
