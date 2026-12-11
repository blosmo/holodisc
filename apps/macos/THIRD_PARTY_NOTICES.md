# Third-Party Notices & Research Credits

HoloDisc is licensed under the [Apache License 2.0](LICENSE) and builds as a standalone SwiftPM package with **zero external binary dependencies**. Ported code, optional runtime models, optical standards, and research foundations carry their own terms and attribution:

## Ported Open-Source Code
- **RayInk (MIT License):** Blu-ray EDC/ECC Reed-Solomon (`Sources/CHoloDiscFast/bd_ecc.c`, `include/bd_ecc.h`) and 1-7PP trellis encoder (`Sources/CHoloDiscFast/trellis_17pp.c`, `include/trellis_17pp.h`) are ported from [RayInk](https://github.com/r-value/RayInk).
  - Copyright (c) 2026 RayInk Contributors.
  - Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.

## Optional On-Device ML Models (Downloaded Only on User Request)
- **Depth Anything V2 Small (Core ML — `apple/coreml-depth-anything-v2-small`):** Model weights are downloaded directly by the user only when selecting **Depth Anything V2 · On-Device** in Settings or Create 3D Hologram, pinned to an immutable Hugging Face commit and verified against expected byte sizes before installation. Weights are licensed under the **Apache 2.0 License** and are never bundled inside this repository or release binaries.

## Optical & Channel Coding Foundations
- **ECMA-367 / ISO/IEC 30190 Blu-ray Disc Recordable (BD-R) Physical Format:** Track pitch (`0.32 µm`), 1-7PP RLL modulation, cluster framing (`65,536` payload bytes / `32` sectors per cluster), EDC, and data scrambler polynomial.
- **Optical Disc Diffraction Holography (BD-R Grating Synthesis):** Multi-viewpoint grating period modulation, radial spiral shear compensation, and binocular stereo diffraction principles.

## System Frameworks
- Built on Apple macOS SDK frameworks: `SwiftUI`, `AppKit`, `Metal`, `MetalKit`, `ModelIO`, `CoreText`, `CoreML`, `ImageIO`, `IOKit`, `AuthenticationServices`, `UserNotifications`, `WidgetKit`, and `Network`.
