import AppKit
import HoloDiscCore
import simd
import SwiftUI

/// Session payload opening `SplatImportPrepSheet` either on `.ply`/`.splat` import
/// or when clicking "Trim & Straighten…" on an existing `.model3D` layer in the Inspector.
struct SplatPrepSession: Identifiable {
    enum Source {
        case splats(
            url: URL,
            name: String,
            rawSplats: [GaussianSplatPoint],
            includeOnDisc: Bool,
            centerpiece: Bool
        )
        case mesh(
            name: String,
            mesh: TriangleMesh,
            existingLayerID: UUID?,
            sourceURL: URL?,
            includeOnDisc: Bool,
            centerpiece: Bool
        )
    }

    let id = UUID()
    let source: Source

    var title: String {
        switch source {
        case .splats(_, let name, _, _, _): name
        case .mesh(let name, _, _, _, _, _): name
        }
    }

    var isEditingExistingLayer: Bool {
        if case .mesh(_, _, let layerID, _, _, _) = source { return layerID != nil }
        return false
    }

    var isSplatSource: Bool {
        if case .splats = source { return true }
        return false
    }
}

private struct PrepPreviewSample {
    var position: SIMD3<Float>   // centered, normalized by robust half-extent
    var luminance: Float
    var opacity: Float
}

private enum SplatDetailPreset: Int, CaseIterable, Identifiable {
    case fast = 4_000
    case balanced = 12_000
    case high = 24_000

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .fast: "4K"
        case .balanced: "12K"
        case .high: "24K"
        }
    }
}

private enum PrepCanvasTool: String, CaseIterable, Identifiable {
    case orbitView = "Orbit"
    case rotateModel = "Rotate"
    case marquee = "Marquee"
    case brush = "Brush"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .orbitView: "camera.rotate"
        case .rotateModel: "rotate.3d"
        case .marquee: "rectangle.dashed"
        case .brush: "eraser"
        }
    }
}

private enum MarqueeAction: String, CaseIterable, Identifiable {
    case keep = "Keep Inside"
    case erase = "Erase Inside"
    var id: String { rawValue }
}

/// Interactive `.ply` / `.splat` & 3D mesh orientation + crop preparation sheet.
/// Lets the user orbit the view camera around the model & 3D crop box, straighten
/// upside-down captures, marquee-crop or brush-erase background floaters from any
/// angle, slice away room floors/walls with a live 3D crop wireframe, and drop a
/// clean centered hologram onto the disc.
struct SplatImportPrepSheet: View {
    @Bindable var model: StudioModel
    let session: SplatPrepSession
    @Environment(\.dismiss) private var dismiss

    @State private var yawDeg: Double = 0
    @State private var pitchDeg: Double = 0
    @State private var rollDeg: Double = 0

    /// Preview camera orbit angles (orbits around BOTH the model and 3D crop box).
    @State private var camYawDeg: Double = 24
    @State private var camPitchDeg: Double = 16

    @State private var activeTool: PrepCanvasTool = .orbitView
    @State private var marqueeAction: MarqueeAction = .keep
    @State private var brushRadiusNorm: Double = 0.14
    @State private var masks: [SplatPrepMaskOp] = []
    @State private var activeMarqueeRect: CGRect?
    @State private var activeBrushPoints: [SIMD2<Float>] = []
    @State private var pointerLocation: CGPoint?

    @State private var minX: Double = -1.0
    @State private var maxX: Double = 1.0
    @State private var minY: Double = -1.0
    @State private var maxY: Double = 1.0
    @State private var minZ: Double = -1.0
    @State private var maxZ: Double = 1.0
    @State private var radialRadius: Double = 1.8

    @State private var minOpacity: Double = 0.18
    @State private var detailPreset: SplatDetailPreset = .balanced

    @State private var samples: [PrepPreviewSample] = []
    @State private var totalPointCount: Int = 0
    @State private var dragStartAngles: (yaw: Double, pitch: Double)?
    @State private var isApplying = false
    @State private var errorText: String?

    private var currentCrop: SplatCropBox {
        SplatCropBox(
            minX: Float(minX),
            maxX: Float(maxX),
            minY: Float(minY),
            maxY: Float(maxY),
            minZ: Float(minZ),
            maxZ: Float(maxZ),
            radialRadius: Float(radialRadius)
        )
    }

    private var effectiveMasks: [SplatPrepMaskOp] {
        guard !activeBrushPoints.isEmpty else { return masks }
        return masks + [
            .brushErase(
                points: activeBrushPoints,
                radius: Float(brushRadiusNorm),
                camYawDeg: camYawDeg,
                camPitchDeg: camPitchDeg
            )
        ]
    }

    private var keptSampleCount: Int {
        guard !samples.isEmpty else { return 0 }
        let rot = GaussianSplatImporter.eulerRotationMatrix(yawDeg: yawDeg, pitchDeg: pitchDeg, rollDeg: rollDeg)
        let crop = currentCrop
        let compiled = SplatPrepMaskOp.compile(effectiveMasks)
        let minOp = Float(minOpacity)
        let isSplat = session.isSplatSource
        var kept = 0
        for s in samples {
            if isSplat && s.opacity < minOp { continue }
            let pRot = rot * s.position
            if crop.contains(pRot) && SplatPrepMaskOp.keeps(pRot, compiled: compiled) { kept += 1 }
        }
        return kept
    }

    private var hasAnyEdit: Bool {
        abs(yawDeg) > 0.1 || abs(pitchDeg) > 0.1 || abs(rollDeg) > 0.1 ||
        !currentCrop.isFull ||
        !masks.isEmpty ||
        (session.isSplatSource && (abs(minOpacity - 0.18) > 0.005 || detailPreset != .balanced))
    }

    var body: some View {
        let keptCount = keptSampleCount
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.45)

            HStack(spacing: 16) {
                previewColumn(keptCount: keptCount)
                controlsColumn
                    .frame(width: 296)
            }
            .padding(16)

            Divider().opacity(0.45)
            footerBar(keptCount: keptCount)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .frame(width: 820, height: 572)
        .onChange(of: activeTool) { _, tool in
            if tool != .brush { pointerLocation = nil }
        }
        .task(id: session.id) {
            let source = session.source
            let result = await Task.detached(priority: .userInitiated) {
                Self.computePreviewSamples(from: source)
            }.value
            guard !Task.isCancelled else { return }
            samples = result.samples
            totalPointCount = result.total
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text(session.isEditingExistingLayer ? "Trim & Straighten" : "Prepare 3D Import")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)

            Text(session.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if let errorText {
                Text(errorText)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    // MARK: - Left Interactive 3D Preview

    private func previewColumn(keptCount: Int) -> some View {
        VStack(spacing: 10) {
            // Top interactive viewport tool bar: Orbit View, Rotate Model, Marquee, Brush + Undo
            HStack(spacing: 8) {
                Picker("Tool", selection: $activeTool) {
                    ForEach(PrepCanvasTool.allCases) { tool in
                        Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 278)

                Spacer(minLength: 4)

                if !masks.isEmpty {
                    Button {
                        HapticManager.shared.detent()
                        _ = masks.popLast()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Undo Last Crop Stroke")

                    Button("Clear") {
                        HapticManager.shared.detent()
                        masks.removeAll()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // Contextual sub-bar for the active viewport tool
            HStack(spacing: 8) {
                switch activeTool {
                case .orbitView:
                    Text("View Angle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    cameraPresetButton("3/4", yaw: 24, pitch: 16)
                    cameraPresetButton("Front", yaw: 0, pitch: 0)
                    cameraPresetButton("Side", yaw: 90, pitch: 6)
                    cameraPresetButton("Top", yaw: 0, pitch: 82)
                    Spacer()
                case .rotateModel:
                    Text("Drag to straighten model inside the crop box")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                case .marquee:
                    Picker("Marquee Mode", selection: $marqueeAction) {
                        ForEach(MarqueeAction.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 190)
                    Spacer()
                case .brush:
                    Text("Brush Size")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Slider(value: $brushRadiusNorm, in: 0.04...0.38)
                        .controlSize(.small)
                        .frame(width: 132)
                    Text(String(format: "%.0f%%", brushRadiusNorm * 100))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                    Spacer()
                }
            }
            .frame(height: 22)

            GeometryReader { geo in
                let size = geo.size
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(hex: 0x090B10))

                    Canvas { ctx, canvasSize in
                        drawPreview(in: &ctx, size: canvasSize)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onContinuousHover { phase in
                        guard activeTool == .brush else {
                            if pointerLocation != nil { pointerLocation = nil }
                            return
                        }
                        switch phase {
                        case .active(let loc): pointerLocation = loc
                        case .ended: pointerLocation = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if activeTool == .brush { pointerLocation = value.location }
                                handleCanvasDragChanged(value, in: size)
                            }
                            .onEnded { value in
                                handleCanvasDragEnded(value, in: size)
                            }
                    )

                    // Subtle bottom-left status readout
                    HStack(spacing: 8) {
                        let frac = samples.isEmpty ? 0 : Double(keptCount) / Double(samples.count)
                        let estKept = Int((Double(totalPointCount) * frac).rounded())
                        let hint: String = switch activeTool {
                        case .orbitView: "Drag to orbit view"
                        case .rotateModel: "Drag to rotate model"
                        case .marquee: marqueeAction == .keep ? "Drag box to keep" : "Drag box to erase"
                        case .brush: "Drag to erase floaters"
                        }
                        Text(session.isSplatSource
                             ? "\(estKept.formatted()) pts kept · \(hint)"
                             : "\(estKept.formatted()) tris kept · \(hint)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
                    .allowsHitTesting(false)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.75)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Quick 90° / 180° orientation buttons (huge for upside-down .ply scans)
            HStack(spacing: 6) {
                quickOrientButton("Flip 180°", symbol: "arrow.up.arrow.down") {
                    HapticManager.shared.detent()
                    rollDeg = wrapAngle(rollDeg + 180)
                }
                quickOrientButton("Yaw −90°", symbol: "rotate.left") {
                    HapticManager.shared.detent()
                    yawDeg = wrapAngle(yawDeg - 90)
                }
                quickOrientButton("Yaw +90°", symbol: "rotate.right") {
                    HapticManager.shared.detent()
                    yawDeg = wrapAngle(yawDeg + 90)
                }
                quickOrientButton("Pitch +90°", symbol: "arrow.trianglehead.2.clockwise") {
                    HapticManager.shared.detent()
                    pitchDeg = wrapAngle(pitchDeg + 90)
                }
            }
        }
    }

    private func cameraPresetButton(_ title: String, yaw: Double, pitch: Double) -> some View {
        let isActive = abs(camYawDeg - yaw) < 3 && abs(camPitchDeg - pitch) < 3
        return Button(title) {
            HapticManager.shared.detent()
            camYawDeg = yaw
            camPitchDeg = pitch
        }
        .buttonStyle(.bordered)
        .tint(isActive ? Theme.accent : nil)
        .controlSize(.mini)
    }

    private func screenToNormalized(_ point: CGPoint, in size: CGSize) -> SIMD2<Float> {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let scale = max(1.0, min(size.width, size.height) * 0.36)
        return SIMD2<Float>(Float((point.x - cx) / scale), Float((cy - point.y) / scale))
    }

    private func handleCanvasDragChanged(_ value: DragGesture.Value, in size: CGSize) {
        switch activeTool {
        case .orbitView:
            if dragStartAngles == nil {
                dragStartAngles = (camYawDeg, camPitchDeg)
            }
            guard let start = dragStartAngles else { return }
            camYawDeg = wrapAngle(start.yaw + Double(value.translation.width) * 0.55)
            camPitchDeg = min(88, max(-88, start.pitch + Double(value.translation.height) * 0.55))

        case .rotateModel:
            if dragStartAngles == nil {
                dragStartAngles = (yawDeg, pitchDeg)
            }
            guard let start = dragStartAngles else { return }
            yawDeg = wrapAngle(start.yaw + Double(value.translation.width) * 0.55)
            pitchDeg = wrapAngle(start.pitch + Double(value.translation.height) * 0.55)

        case .marquee:
            let origin = CGPoint(
                x: min(value.startLocation.x, value.location.x),
                y: min(value.startLocation.y, value.location.y)
            )
            let rect = CGRect(
                x: origin.x,
                y: origin.y,
                width: abs(value.location.x - value.startLocation.x),
                height: abs(value.location.y - value.startLocation.y)
            )
            activeMarqueeRect = rect

        case .brush:
            let pt = screenToNormalized(value.location, in: size)
            if let last = activeBrushPoints.last {
                let d = simd_distance(last, pt)
                if d >= Float(brushRadiusNorm) * 0.25 {
                    activeBrushPoints.append(pt)
                }
            } else {
                activeBrushPoints = [pt]
            }
        }
    }

    private func handleCanvasDragEnded(_ value: DragGesture.Value, in size: CGSize) {
        switch activeTool {
        case .orbitView, .rotateModel:
            dragStartAngles = nil

        case .marquee:
            if let rect = activeMarqueeRect, rect.width >= 8, rect.height >= 8 {
                let a = screenToNormalized(CGPoint(x: rect.minX, y: rect.maxY), in: size)
                let b = screenToNormalized(CGPoint(x: rect.maxX, y: rect.minY), in: size)
                let op: SplatPrepMaskOp = marqueeAction == .keep
                    ? .marqueeKeep(minX: min(a.x, b.x), maxX: max(a.x, b.x),
                                   minY: min(a.y, b.y), maxY: max(a.y, b.y),
                                   camYawDeg: camYawDeg, camPitchDeg: camPitchDeg)
                    : .marqueeErase(minX: min(a.x, b.x), maxX: max(a.x, b.x),
                                    minY: min(a.y, b.y), maxY: max(a.y, b.y),
                                    camYawDeg: camYawDeg, camPitchDeg: camPitchDeg)
                masks.append(op)
                HapticManager.shared.detent()
            }
            activeMarqueeRect = nil

        case .brush:
            if !activeBrushPoints.isEmpty {
                masks.append(.brushErase(
                    points: activeBrushPoints,
                    radius: Float(brushRadiusNorm),
                    camYawDeg: camYawDeg,
                    camPitchDeg: camPitchDeg
                ))
                HapticManager.shared.detent()
            }
            activeBrushPoints = []
        }
    }

    private func quickOrientButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: - Right Controls Column

    private var controlsColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                InspectorSection(
                    "Orientation",
                    isModified: abs(yawDeg) > 0.1 || abs(pitchDeg) > 0.1 || abs(rollDeg) > 0.1,
                    onReset: {
                        yawDeg = 0; pitchDeg = 0; rollDeg = 0
                    }
                ) {
                    compactSlider("Yaw", value: $yawDeg, range: -180...180, unit: "°")
                    compactSlider("Pitch", value: $pitchDeg, range: -180...180, unit: "°")
                    compactSlider("Roll", value: $rollDeg, range: -180...180, unit: "°")
                }

                Divider().opacity(0.4)

                InspectorSection(
                    "Trim & Crop",
                    help: "Slices away room walls, floors, and background clutter. The surviving subject is automatically centered and scaled to fill the hologram.",
                    isModified: !currentCrop.isFull,
                    onReset: {
                        minX = -1; maxX = 1
                        minY = -1; maxY = 1
                        minZ = -1; maxZ = 1
                        radialRadius = 1.8
                    }
                ) {
                    compactSlider(
                        "Radius",
                        value: $radialRadius,
                        range: 0.25...1.80,
                        formatted: { $0 >= 1.74 ? "Off" : String(format: "%.0f%%", $0 * 100) }
                    )
                    compactSlider(
                        "Floor",
                        value: Binding(
                            get: { minY },
                            set: { minY = min($0, maxY - 0.08) }
                        ),
                        range: -1.0...0.85,
                        formatted: { String(format: "%+.2f", $0) }
                    )
                    compactSlider(
                        "Top",
                        value: Binding(
                            get: { maxY },
                            set: { maxY = max($0, minY + 0.08) }
                        ),
                        range: -0.85...1.0,
                        formatted: { String(format: "%+.2f", $0) }
                    )
                    compactSlider(
                        "Left",
                        value: Binding(
                            get: { minX },
                            set: { minX = min($0, maxX - 0.08) }
                        ),
                        range: -1.0...0.85,
                        formatted: { String(format: "%+.2f", $0) }
                    )
                    compactSlider(
                        "Right",
                        value: Binding(
                            get: { maxX },
                            set: { maxX = max($0, minX + 0.08) }
                        ),
                        range: -0.85...1.0,
                        formatted: { String(format: "%+.2f", $0) }
                    )
                    compactSlider(
                        "Back",
                        value: Binding(
                            get: { minZ },
                            set: { minZ = min($0, maxZ - 0.08) }
                        ),
                        range: -1.0...0.85,
                        formatted: { String(format: "%+.2f", $0) }
                    )
                    compactSlider(
                        "Front",
                        value: Binding(
                            get: { maxZ },
                            set: { maxZ = max($0, minZ + 0.08) }
                        ),
                        range: -0.85...1.0,
                        formatted: { String(format: "%+.2f", $0) }
                    )
                }

                if session.isSplatSource {
                    Divider().opacity(0.4)
                    InspectorSection(
                        "Splat Cleanup",
                        help: "Opacity Cut strips foggy background floaters; Detail sets how many top splats become hologram facets."
                    ) {
                        compactSlider(
                            "Opacity Cut",
                            value: $minOpacity,
                            range: 0.05...0.85,
                            formatted: { String(format: "%.0f%%", $0 * 100) }
                        )
                        SegmentedRow(
                            title: "Splat Detail",
                            selection: $detailPreset,
                            options: SplatDetailPreset.allCases.map { ($0, $0.label) },
                            equalWidth: true
                        )
                    }
                }
            }
            .padding(.trailing, 4)
        }
        .scrollIndicators(.automatic)
    }

    private func compactSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        unit: String = "",
        formatted: ((Double) -> String)? = nil
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Slider(value: value, in: range)
                .controlSize(.small)
                .tint(Theme.accent)
            Text(formatted?(value.wrappedValue) ?? String(format: "%.0f%@", value.wrappedValue, unit))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 40, alignment: .trailing)
        }
    }

    // MARK: - Footer

    private func footerBar(keptCount: Int) -> some View {
        HStack(spacing: 10) {
            Button("Reset All") {
                HapticManager.shared.detent()
                yawDeg = 0; pitchDeg = 0; rollDeg = 0
                minX = -1; maxX = 1
                minY = -1; maxY = 1
                minZ = -1; maxZ = 1
                radialRadius = 1.8
                masks.removeAll()
                activeBrushPoints = []
                activeMarqueeRect = nil
                minOpacity = 0.18
                detailPreset = .balanced
                errorText = nil
            }
            .buttonStyle(.bordered)
            .disabled(!hasAnyEdit || isApplying)

            Spacer()

            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isApplying)

            Button {
                applyAndAdd()
            } label: {
                if isApplying {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Applying…")
                    }
                } else {
                    Label(
                        session.isEditingExistingLayer ? "Apply Trim" : "Add to Disc",
                        systemImage: session.isEditingExistingLayer ? "checkmark.circle.fill" : "plus.circle.fill"
                    )
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(isApplying || keptCount == 0)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Preview Sampling & 3D Wireframe Renderer

    private nonisolated static func computePreviewSamples(from source: SplatPrepSession.Source) -> (samples: [PrepPreviewSample], total: Int) {
        switch source {
        case .splats(_, _, let raw, _, _):
            let total = raw.count
            guard let frame = GaussianSplatImporter.normalizationFrame(for: raw, outlierTrimFraction: 0.025) else {
                return ([], 0)
            }
            let maxPreview = 9_000
            let step = max(1, raw.count / maxPreview)
            var out: [PrepPreviewSample] = []
            out.reserveCapacity(min(raw.count, maxPreview))
            var i = 0
            while i < raw.count {
                let s = raw[i]
                let p = s.position
                if p.x >= frame.clipMin.x && p.x <= frame.clipMax.x
                    && p.y >= frame.clipMin.y && p.y <= frame.clipMax.y
                    && p.z >= frame.clipMin.z && p.z <= frame.clipMax.z {
                    let np = (p - frame.center) * frame.invHalf
                    out.append(PrepPreviewSample(position: np, luminance: s.luminance, opacity: s.opacity))
                }
                i += step
            }
            return (out, total)

        case .mesh(_, let mesh, _, _, _, _):
            let norm = mesh.normalized()
            let triCount = norm.triangleCount
            guard triCount > 0 else { return ([], 0) }
            let maxPreview = 9_000
            let step = max(1, triCount / maxPreview)
            let light = simd_normalize(SIMD3<Float>(-0.3, 0.65, 0.7))
            var out: [PrepPreviewSample] = []
            out.reserveCapacity(min(triCount, maxPreview))
            var t = 0
            while t < triCount {
                let base = t * 3
                let pa = norm.positions[Int(norm.indices[base])]
                let pb = norm.positions[Int(norm.indices[base + 1])]
                let pc = norm.positions[Int(norm.indices[base + 2])]
                let c = (pa + pb + pc) * (1.0 / 3.0)
                let fn = simd_cross(pb - pa, pc - pa)
                let fl = simd_length(fn)
                var n = fl > 1e-8 ? fn / fl : SIMD3<Float>(0, 0, 1)
                if n.z < 0 { n = -n }
                let lum = min(1.0, max(0.18, 0.28 + 0.72 * max(0, simd_dot(n, light))))
                out.append(PrepPreviewSample(position: c, luminance: lum, opacity: 1.0))
                t += step
            }
            return (out, triCount)
        }
    }

    private func drawPreview(in ctx: inout GraphicsContext, size: CGSize) {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let scale = min(size.width, size.height) * 0.36
        let rot = GaussianSplatImporter.eulerRotationMatrix(yawDeg: yawDeg, pitchDeg: pitchDeg, rollDeg: rollDeg)
        let crop = currentCrop
        let compiledMasks = SplatPrepMaskOp.compile(effectiveMasks)
        let minOp = Float(minOpacity)
        let isSplat = session.isSplatSource

        let viewYaw = camYawDeg
        let viewPitch = camPitchDeg
        func project(_ p: SIMD3<Float>) -> (CGPoint, Float) {
            let (xy, vz) = SplatCropBox.projectNormalized(p, camYawDeg: viewYaw, camPitchDeg: viewPitch)
            return (CGPoint(x: cx + CGFloat(xy.x) * scale, y: cy - CGFloat(xy.y) * scale), vz)
        }

        // 1. Subtle translucent floor plane inside the crop box so orbiting shows spatial grounding
        let floorQuad = [
            project(SIMD3(crop.minX, crop.minY, crop.minZ)).0,
            project(SIMD3(crop.maxX, crop.minY, crop.minZ)).0,
            project(SIMD3(crop.maxX, crop.minY, crop.maxZ)).0,
            project(SIMD3(crop.minX, crop.minY, crop.maxZ)).0,
        ]
        var floorPath = Path()
        floorPath.move(to: floorQuad[0])
        floorPath.addLine(to: floorQuad[1])
        floorPath.addLine(to: floorQuad[2])
        floorPath.addLine(to: floorQuad[3])
        floorPath.closeSubpath()
        ctx.fill(floorPath, with: .color(Theme.accent.opacity(crop.isFull ? 0.04 : 0.08)))

        // 2. Subtle horizon axes (X red-muted, Y green-muted, Z cyan-muted)
        let origin = project(.zero).0
        let axes: [(SIMD3<Float>, Color)] = [
            (SIMD3(0.45, 0, 0), Color.red.opacity(0.36)),
            (SIMD3(0, 0.45, 0), Color.green.opacity(0.36)),
            (SIMD3(0, 0, 0.45), Color.cyan.opacity(0.36)),
        ]
        for (axisEnd, color) in axes {
            var p = Path()
            p.move(to: origin)
            p.addLine(to: project(axisEnd).0)
            ctx.stroke(p, with: .color(color), lineWidth: 1)
        }

        // 3. Depth-sorted point preview (trimmed/masked points dim, kept points bright & crisp)
        struct DrawPt {
            var x: CGFloat
            var y: CGFloat
            var z: Float
            var lum: Float
            var kept: Bool
        }
        var pts: [DrawPt] = []
        pts.reserveCapacity(samples.count)
        for s in samples {
            let pRot = rot * s.position
            let opacityOK = !isSplat || s.opacity >= minOp
            let kept = opacityOK && crop.contains(pRot) && SplatPrepMaskOp.keeps(pRot, compiled: compiledMasks)
            let (pt, vz) = project(pRot)
            pts.append(DrawPt(x: pt.x, y: pt.y, z: vz, lum: s.luminance, kept: kept))
        }
        pts.sort { $0.z < $1.z }

        for p in pts {
            if p.kept {
                let depthBoost = min(1.0, max(0.35, 0.62 + Double(p.z) * 0.25))
                let b = min(1.0, max(0.22, Double(p.lum) * depthBoost))
                let dotSize: CGFloat = p.z > 0.2 ? 2.4 : 1.9
                let rect = CGRect(x: p.x - dotSize * 0.5, y: p.y - dotSize * 0.5, width: dotSize, height: dotSize)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .color(Color(red: b * 0.78, green: b * 0.94, blue: min(1.0, b * 1.08), opacity: 0.92))
                )
            } else {
                let rect = CGRect(x: p.x - 0.8, y: p.y - 0.8, width: 1.6, height: 1.6)
                ctx.fill(Path(rect), with: .color(Color.white.opacity(0.08)))
            }
        }

        // 4. Live 3D crop wireframe box (orbits with camera so every boundary plane is inspectable)
        let rawCorners: [SIMD3<Float>] = [
            SIMD3(crop.minX, crop.minY, crop.minZ),
            SIMD3(crop.maxX, crop.minY, crop.minZ),
            SIMD3(crop.maxX, crop.maxY, crop.minZ),
            SIMD3(crop.minX, crop.maxY, crop.minZ),
            SIMD3(crop.minX, crop.minY, crop.maxZ),
            SIMD3(crop.maxX, crop.minY, crop.maxZ),
            SIMD3(crop.maxX, crop.maxY, crop.maxZ),
            SIMD3(crop.minX, crop.maxY, crop.maxZ),
        ]
        let corners: [CGPoint] = rawCorners.map { project($0).0 }

        let edges = [
            (0, 1), (1, 2), (2, 3), (3, 0),
            (4, 5), (5, 6), (6, 7), (7, 4),
            (0, 4), (1, 5), (2, 6), (3, 7),
        ]
        var boxPath = Path()
        for (a, b) in edges {
            boxPath.move(to: corners[a])
            boxPath.addLine(to: corners[b])
        }
        let boxActive = !crop.isFull
        ctx.stroke(
            boxPath,
            with: .color(boxActive ? Theme.accent.opacity(0.75) : Color.white.opacity(0.22)),
            style: StrokeStyle(lineWidth: boxActive ? 1.25 : 0.85, dash: boxActive ? [] : [4, 4])
        )

        // 5. Orthogonal radial isolation rings when radial trim is active
        if crop.radialRadius < 1.74 {
            let r = crop.radialRadius
            let steps = 48
            for plane in 0..<3 {
                var ring = Path()
                for i in 0...steps {
                    let a = Float(i) / Float(steps) * 2 * .pi
                    let p3: SIMD3<Float> = switch plane {
                    case 0: SIMD3(cos(a) * r, sin(a) * r, 0)
                    case 1: SIMD3(cos(a) * r, 0, sin(a) * r)
                    default: SIMD3(0, cos(a) * r, sin(a) * r)
                    }
                    let pt = project(p3).0
                    if i == 0 { ring.move(to: pt) } else { ring.addLine(to: pt) }
                }
                ctx.stroke(ring, with: .color(Theme.accent.opacity(plane == 0 ? 0.55 : 0.30)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }

        // 6. Active marquee selection box overlay
        if let rect = activeMarqueeRect {
            let color = marqueeAction == .keep ? Theme.accent : Theme.danger
            ctx.fill(Path(rect), with: .color(color.opacity(0.14)))
            ctx.stroke(Path(rect), with: .color(color.opacity(0.92)),
                       style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }

        // 7. Live circular brush eraser reticle under the pointer
        if activeTool == .brush, let loc = pointerLocation {
            let radiusPx = CGFloat(brushRadiusNorm) * scale
            let circleRect = CGRect(x: loc.x - radiusPx, y: loc.y - radiusPx, width: radiusPx * 2, height: radiusPx * 2)
            ctx.fill(Path(ellipseIn: circleRect), with: .color(Theme.danger.opacity(0.12)))
            ctx.stroke(Path(ellipseIn: circleRect), with: .color(Theme.danger.opacity(0.85)), lineWidth: 1.25)
        }
    }

    // MARK: - Commit

    private func applyAndAdd() {
        isApplying = true
        errorText = nil
        let yaw = yawDeg, pitch = pitchDeg, roll = rollDeg
        let crop = currentCrop
        let appliedMasks = masks
        let minOp = Float(minOpacity)
        let maxSplats = detailPreset.rawValue
        let source = session.source
        let docToken = model.currentDocumentToken

        Task {
            do {
                let finalMesh: TriangleMesh = try await Task.detached(priority: .userInitiated) {
                    switch source {
                    case .splats(_, let name, let rawSplats, _, _):
                        let opts = GaussianSplatImportOptions(
                            maxSplats: maxSplats,
                            minOpacity: minOp,
                            yawDeg: yaw,
                            pitchDeg: pitch,
                            rollDeg: roll,
                            crop: crop,
                            masks: appliedMasks
                        )
                        return try GaussianSplatImporter.buildHologramMesh(
                            from: rawSplats,
                            options: opts,
                            sourceName: name
                        )
                    case .mesh(_, let mesh, _, _, _, _):
                        let trimmed = mesh.cropped(
                            yawDeg: yaw,
                            pitchDeg: pitch,
                            rollDeg: roll,
                            crop: crop,
                            masks: appliedMasks
                        )
                        guard !trimmed.isEmpty else {
                            throw ModelImportError.parse("Crop removed all geometry. Expand the crop box or clear masks and try again.")
                        }
                        return trimmed
                    }
                }.value

                await MainActor.run {
                    guard model.currentDocumentToken == docToken else {
                        isApplying = false
                        dismiss()
                        return
                    }
                    switch source {
                    case .splats(let url, let name, _, let includeOnDisc, let centerpiece):
                        model.finishPreparedModelImport(
                            mesh: finalMesh,
                            name: name,
                            sourceURL: url,
                            includeOnDisc: includeOnDisc,
                            centerpiece: centerpiece,
                            isSplat: true
                        )
                    case .mesh(let name, _, let existingLayerID, let sourceURL, let includeOnDisc, let centerpiece):
                        if let layerID = existingLayerID {
                            model.applyPreparedMeshTrim(finalMesh, to: layerID)
                        } else {
                            model.finishPreparedModelImport(
                                mesh: finalMesh,
                                name: name,
                                sourceURL: sourceURL,
                                includeOnDisc: includeOnDisc,
                                centerpiece: centerpiece,
                                isSplat: false
                            )
                        }
                    }
                    HapticManager.shared.detent()
                    isApplying = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    isApplying = false
                }
            }
        }
    }

    private func wrapAngle(_ deg: Double) -> Double {
        var v = deg.truncatingRemainder(dividingBy: 360)
        if v > 180 { v -= 360 }
        if v < -180 { v += 360 }
        return v
    }
}
