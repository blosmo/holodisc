import { existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

const here = path.dirname(fileURLToPath(import.meta.url));
// Monorepo uses ../src/bd; standalone blosmo/holodisc OSS repo uses ../../core/optical.
const opticalCoreDir = existsSync(path.resolve(here, "../src/bd"))
  ? path.resolve(here, "../src/bd")
  : path.resolve(here, "../../core/optical");

export default defineConfig({
  plugins: [react()],
  clearScreen: false,
  server: {
    port: 4320,
    strictPort: true,
    fs: {
      allow: [here, opticalCoreDir],
    },
  },
  resolve: {
    alias: {
      "@holodisc/optical": opticalCoreDir,
    },
  },
  build: {
    outDir: "dist",
    target: ["es2022", "chrome105", "safari15"],
    emptyOutDir: true,
  },
});
