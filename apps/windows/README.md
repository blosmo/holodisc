# HoloDisc for Windows

Native-speed Windows desktop studio for HoloDisc, built with **Tauri v2**, a **Rust Win32 SCSI Pass-Through Interface (SPTI)** MMC-5 optical burner (`IOCTL_SCSI_PASS_THROUGH_DIRECT`), and the shared HoloDisc TypeScript optical encoder.

## Capabilities

- **Direct USB Blu-ray & DVD burning on Windows**: Talks directly to `\\.\X:` optical drives over Win32 SPTI with zero external burner dependencies.
- **BD-R 25 GB (`0x0041`) + DVD-R / DVD+R 4.7 GB (`0x0011` / `0x001B`)**:
  - Enforces unformatted BD-R (zero spare areas / defect management disabled) and streams `WRITE(12)` with the MMC-5 Streaming bit (`0x80`), falling back cleanly to `WRITE(10)` on drives that omit Real-Time Streaming.
  - Supports ECMA-267 15-bit LFSR scrambler inversion for 4.7 GB DVD-R / DVD+R discs.
- **Portable `.holodisc` projects**: Opens and saves the shared `holodisc-project.v1.schema.json` bundle compatible with HoloDisc for macOS.
- **Hybrid Mixtape ISO-9660 + Joliet**: Pack real files alongside the hologram band on the same disc.
- **Virtual Dry-Run Burner**: Test the full MMC-5 probe, speed, OPC, write, cache sync, and finalize sequence without blank media.

## Prerequisites (Windows 10 / 11 x64)

1. [Node.js 22+](https://nodejs.org/)
2. [Rust stable toolchain](https://rustup.rs/) with MSVC Build Tools (`Desktop development with C++`)
3. Microsoft Edge WebView2 Runtime (pre-installed on Windows 11)

## Develop & Build

```powershell
cd apps/windows
npm ci
npm run tauri dev
```

Build release `.msi` and `.exe` (NSIS) installers:

```powershell
npm run tauri build
```

Run Rust MMC-5 CDB + burner unit tests (works on Windows, macOS, and Linux):

```powershell
cargo test --manifest-path src-tauri/Cargo.toml
```

## Notes on Windows Optical Drive Access

Windows requires Administrator privileges (or an optical drive unlocked from Explorer burn prompts) to open `\\.\X:` with `GENERIC_READ | GENERIC_WRITE` for raw `IOCTL_SCSI_PASS_THROUGH_DIRECT` commands. If a physical burn returns `Win32 error 5` (`ERROR_ACCESS_DENIED`), relaunch HoloDisc as Administrator and close any Explorer disc-burning wizard.
