import { version as stableVersion } from "../../package.json";
import { version as nightlyVersion } from "../../src-tauri/tauri.nightly.conf.json";

export const appVersion = import.meta.env.MODE === "nightly" ? nightlyVersion : stableVersion;
