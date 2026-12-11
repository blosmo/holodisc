# HoloDisc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-0EA5E9?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/blosmo/holodisc?style=flat-square&color=8B5CF6)](https://github.com/blosmo/holodisc/releases/latest)
[![macOS 14+ Apple Silicon](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111827?style=flat-square&logo=apple&logoColor=white)](https://github.com/blosmo/holodisc/releases/latest)
[![GitHub Stars](https://img.shields.io/github/stars/blosmo/holodisc?style=flat-square&color=F59E0B)](https://github.com/blosmo/holodisc/stargazers)
[![Local-First: Zero Telemetry](https://img.shields.io/badge/Local--First-Zero%20Telemetry-10B981?style=flat-square)](https://www.holodisc.app/privacy/)

**Burn real 3D rainbow holograms onto blank 25 GB Blu-ray discs (and 4.7 GB DVD-R discs)** using an off-the-shelf USB optical writer.

Every bright pixel on a HoloDisc is a physical diffraction grating etched directly into the disc's spiral data track (`0.32 µm` ISO/IEC 30190 `1-7PP` on BD-R, or `0.74 µm` ECMA-267 `EFMPlus` on DVD-R), splitting white LED light into full-spectrum optical patterns and 3D stereo depth—no lasers or optical tables required.

Website: [holodisc.app](https://www.holodisc.app) · [Recommended Hardware Kit](https://www.holodisc.app/#hardware) · [Architecture](docs/ARCHITECTURE.md)

<p align="center">
  <img src="apps/macos/docs/media/holodisc-studio.png" width="900" alt="HoloDisc macOS Metal Studio showing a real-time 3D Blu-ray hologram preview, layer stack, and optical inspector" />
</p>

---

## Repository Layout

```text
holodisc/
├── core/
│   ├── optical/          # Shared TypeScript optical physics, spiral geometry, BD-R & DVD-R encoders, ISO-9660/Joliet writer
│   └── schema/           # Canonical .holodisc project schema shared across macOS, Windows, iOS, CLI, and MCP
├── cli/                  # Cross-platform Node.js CLI (`holodisc`)
├── apps/
│   ├── macos/            # Native macOS Studio (Swift 6, SwiftUI, Metal, IOKit SCSI, Live Activities, holodisc-mcp)
│   ├── windows/          # Native Windows Studio (Tauri v2, WebGL2 preview, Rust Win32 SCSI SPTI burner)
│   └── ios/              # Planned iOS companion sharing HoloDiscCore from apps/macos/
└── docs/                 # Multi-platform architecture and optical physics docs
```

---

## Download

- **macOS (Apple Silicon, macOS 14.0+):** [HoloDisc-macOS.dmg](https://github.com/blosmo/holodisc/releases/latest/download/HoloDisc-macOS.dmg)
- **All releases:** [GitHub Releases](https://github.com/blosmo/holodisc/releases)

---

## Build from Source

### macOS Studio (`apps/macos/`)

Requires macOS 14.0+ and Xcode / Swift 6 toolchain:

```bash
cd apps/macos

# Build, sign, and launch HoloDisc.app
./script/build_and_run.sh

# Install Release build into /Applications/HoloDisc.app
./script/build_and_run.sh --install --release

# Run full E2E verification (hygiene checks, Swift tests, and GUI smoke test)
./script/e2e.sh
```

See [apps/macos/README.md](apps/macos/README.md) for architecture details, `.holodisc` project bundles, `holodisc-mcp`, and optional Bring-Your-Own-Key (BYOK) AI configuration.

### Core Optical Engine & CLI (`core/optical/`, `cli/`)

Requires Node.js 22+:

```bash
npm install
npm test
npm run typecheck
npm run holodisc -- --help
```

### Windows Studio (`apps/windows/`)

Requires Windows 10/11 (x64), Rust stable toolchain, WebView2, and Node.js 22+:

```powershell
cd apps/windows
npm ci
npm run tauri dev
```

Build `.msi` and `.exe` (NSIS) installers with `npm run tauri build`. See [apps/windows/README.md](apps/windows/README.md) and [docs/DVD_VS_BLURAY.md](docs/DVD_VS_BLURAY.md).

---

## Hardware You Need

**Recommended setup:** Browse the full [HoloDisc Hardware Kit](https://www.holodisc.app/#hardware) (USB Blu-ray writer, 25 GB HTL discs, 5000K point LED, acrylic stands, EVA storage binder, slim jewel cases, desk LED spotlight, and USB-C display turntable).

1. **USB Blu-ray or DVD writer** (e.g., Buffalo `BRXL-PUS6U3-BK/N`, LG `BU40N` / `BP71N`)
2. **25 GB single-layer BD-R HTL discs** for sharpest jet-black dark field and full 3D stereo depth (never LTH organic-dye, dual-layer BD-R DL, or BD-RE), or **4.7 GB DVD-R / DVD+R** for lower-cost contrast-modulated optical patterns
3. **Single-LED point light** (white penlight or phone LED — **never use lasers**)

### Viewing & Lighting Guide

- **Handheld 3D stereo:** Hold a phone LED or 5000K penlight ~40° off-axis for crisp 12:00 / 6:00 horizontal-track binocular parallax, or bring the LED closer to your head and the disc's rotation axis (small off-axis angle) to widen the bright viewing sweet spot across more of the disc.
- **Full-disc 360° turntable display:** Place a disc on a slow motorized USB-C turntable beneath a near-axis overhead pin LED. A small angle between the light and rotation axis lets the bright diffraction window sweep around the full 360° disc (planned dedicated 360° motorized display mode; binocular 3D stereo still peaks where tracks run horizontally at 12:00 and 6:00).

---

## How the Physics Works

1. **Track pitch & grating equation:** Blank BD-R tracks sit `0.32 µm` apart. Varying mark lengths encoded as `1-7PP` channel runs (`2T`–`8T`+) tunes the tangential period `Λ_t` along each track, steering escaping first-order wavelengths into calibrated rainbow hues across the CIE 1931 spectrum.
2. **Total internal reflection dark field:** High-frequency `2T`/`3T` carrier runs diffract light above the polycarbonate/air critical angle (`n = 1.62`), trapping stray reflections inside the disc cover so dark areas stay ink-black.
3. **3D binocular stereo parallax:** Azimuthal projection maps multi-view depth fields onto sectors around the spiral so your left and right eyes intercept slightly shifted parallax perspectives as you tilt the disc.

| Physical CIE 1931 Diffraction Simulation | `0.32 µm` BD-R Optical Bench |
| :---: | :---: |
| <img src="apps/macos/docs/media/holodisc-diffraction-preview.png" width="440" alt="Real-time 3D CIE 1931 diffraction simulation on a 25 GB Blu-ray disc" /> | <img src="apps/macos/docs/media/holodisc-optical-bench.png" width="440" alt="Interactive 0.32 um BD-R optical bench cross-section and 1-7PP grating solver" /> |

---

## License

Licensed under the **Apache License, Version 2.0** — see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
