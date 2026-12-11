# HoloDisc for iOS (Planned Companion)

A native iOS companion app is planned for capturing 3D subjects (LiDAR / Depth Anything V2 / Gaussian Splats), previewing real-time Metal optical diffraction in your hand, and sending `.holodisc` bundles directly to macOS or Windows Studio for burning.

## Planned Architecture

- Imports the shared Swift 6 + Metal `HoloDiscCore` library directly from `../macos/Package.swift` (with macOS-only IOKit SCSI burning excluded on iOS).
- Exchanges portable `.holodisc` project bundles matching `../../core/schema/holodisc-project.v1.schema.json`.
