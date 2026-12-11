# HoloDisc Multi-Platform Architecture

HoloDisc is organized around a shared optical encoding core and a portable `.holodisc` project package so macOS, Windows, CLI/MCP automation, and a planned iOS companion stay interoperable.

## Repository Layout

```text
holodisc/
├── core/
│   ├── optical/          # TypeScript optical physics, spiral geometry, BD-R (1-7PP) & DVD-R (EFMPlus) encoders, ISO-9660/Joliet writer
│   └── schema/           # Canonical .holodisc project.json JSON Schema (v1)
├── cli/                  # Cross-platform Node.js CLI (spectrum, calibrate, encode)
├── apps/
│   ├── macos/            # Native macOS Studio (Swift 6, SwiftUI, Metal, IOKit SCSI MMC-5, Live Activities, holodisc-mcp)
│   ├── windows/          # Native Windows Studio (Tauri v2, WebGL2 preview, Rust Win32 SCSI SPTI BD-R/DVD-R burner)
│   └── ios/              # Planned iOS companion (imports HoloDiscCore SwiftPM library from apps/macos/)
└── docs/                 # Architecture, optical physics, and hardware guides
```

## Shared Contracts

1. **`.holodisc` Project Bundle (`core/schema/holodisc-project.v1.schema.json`)**
   - Every platform reads and writes the same directory bundle (`project.json` + embedded binary mesh/artwork assets).
   - A project created on iOS or Windows opens directly on macOS Studio (and vice versa) with identical layer geometry, disc format (`bdr25` or `dvdr47`), and optical presets.
2. **Optical Parity (`core/optical/` ↔ `apps/macos/Sources/HoloDiscCore/`)**
   - Physical constants, Archimedean spiral arc-length inversion, BD-R ISO/IEC 30190 1-7PP modulation, and DVD-R ECMA-267 EFMPlus modulation are kept in parity across the TypeScript core (used by CLI and Windows) and Swift `HoloDiscCore` (used by macOS and future iOS).
3. **Direct SCSI MMC-5 Burning**
   - **macOS (`apps/macos/Sources/CSCSIBurner` + `OpticalBurner.swift`)**: `IOKit` `SCSITaskUserClient` exclusive authoring transport.
   - **Windows (`apps/windows/src-tauri/src/scsi_burner.rs`)**: Win32 `DeviceIoControl` with `IOCTL_SCSI_PASS_THROUGH_DIRECT` (SPTI), issuing the exact same MMC-5 CDBs (`TEST UNIT READY`, `GET CONFIGURATION`, `READ DISC INFORMATION`, `READ TRACK INFORMATION`, `SET STREAMING`, `SEND OPC`, `WRITE(12)`/`WRITE(10)`, `SYNCHRONIZE CACHE`, `CLOSE TRACK/SESSION`).
4. **Future iOS Companion (`apps/ios/`)**
   - `HoloDiscCore` is structured as a standalone SwiftPM library inside `apps/macos/Package.swift` with hardware-specific IOKit SCSI code isolated behind `CSCSIBurner` so an iOS target can directly import `HoloDiscCore` for on-device 3D capture, photo-to-depth preview, and AirDrop/iCloud handoff of `.holodisc` packages to a desktop burner.
