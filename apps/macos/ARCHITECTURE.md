# HoloDisc Architecture

HoloDisc separates optical physics, C hot loops, SCSI burning, and native macOS UI into five Swift Package Manager targets with strict Swift 6 concurrency isolation.

## Module Graph

```mermaid
flowchart TD
    Mac["HoloDiscMac (SwiftUI + MetalKit App)"] --> Core["HoloDiscCore (Optical Engine, 3D, ISO, AI)"]
    Core --> Fast["CHoloDiscFast (C / ARM NEON Hot Loops)"]
    Core --> SCSI["CSCSIBurner (IOKit SCSITask MMC-5)"]
    Tests["HoloDiscTests (Swift Testing Suite)"] --> Core
    Tests --> Fast
```

## Targets

| Target | Language | Responsibility |
| --- | --- | --- |
| `CHoloDiscFast` | C (`-O3`) | BD-R EDC CRC, data scrambler, 1-7PP modulation, and fast radial/angular cell lookup |
| `CSCSIBurner` | C / IOKit | Direct MMC-5 SCSI transport (`WRITE(12)`, `READ DISC INFORMATION`, `CLOSE TRACK/SESSION`, tray eject) |
| `HoloDiscCore` | Swift 6 | Spiral geometry (`BluRaySpiralGeometry`), grating & multiview stereo solvers (`MultiviewProjector`), 3D importers (`ModelImporter`, `GaussianSplatImporter`, `DesignReliefImporter`, `DepthReliefBuilder`), curved 3D text, hybrid ISO-9660 + Joliet writer (`HybridISOWriter`), Metal bench renderer (`DiscRenderer`), `OpticalBurner`, Zoetrope exporter, project persistence (`ProjectStore`), local `0600` credential store, and optional AI/review clients |
| `HoloDiscMac` | Swift 6 + SwiftUI | Native macOS studio (`NavigationSplitView` + `.inspector`), full-canvas AppKit drag-and-drop, 3D camera axis locking, Burn sheet, Agent onboarding, Settings (`⌘,`) with live App Icon switcher |
| `HoloDiscTests` | Swift Testing | 460+ unit, optical parity, hybrid ISO mount, virtual dry-run burn, and mocked AI E2E tests |

## Encoding Pipeline

```mermaid
flowchart LR
    Layers["Layers (3D Mesh, Splat, Depth Relief, Text, Flipbook)"] --> Project["MultiviewProjector"]
    Project --> Field["HologramField (Polar Grid + Carrier Table)"]
    Field --> Preview["Metal DiscRenderer (60 fps Preview)"]
    Field --> ISO["HybridISOWriter (ISO-9660 + Joliet + Optical Band)"]
    ISO --> Stream["CHoloDiscFast (1-7PP + Scrambler)"]
    Stream --> Burner["OpticalBurner (CSCSIBurner or Virtual Dry-Run)"]
```

## Concurrency & Performance Design

- **UI isolation:** `StudioModel` is `@MainActor @Observable`. Heavy operations (file classification, 3D/splat parsing, field composition, ISO streaming, CLI agent runs) execute on background `Task.detached` workers using immutable value snapshots (`DiscProject`).
- **Zero-lag burn settings:** Changing `discSpan`, `trimUnusedOuterMargin`, `mediaPreset`, or `spiralShearTrimDeg` updates burn metadata in O(1) without re-merging 3D meshes or recomposing the hologram field when no playable media band changes.
- **Native AppKit drag-and-drop:** `BenchMTKView` registers directly for `.fileURL` dragging (`NSDraggingDestination`) so drag hover never triggers SwiftUI layout diffing over the 60 fps Metal canvas.
