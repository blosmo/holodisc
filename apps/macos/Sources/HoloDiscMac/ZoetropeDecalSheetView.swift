import AppKit
import HoloDiscCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Live Preview Mode

private enum ZoetropePreviewMode: String, CaseIterable, Identifiable {
    case strobeLocked
    case rawSpin
    case staticGuides

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strobeLocked: "Strobe"
        case .rawSpin: "Spin"
        case .staticGuides: "Cut Guides"
        }
    }

    var helpText: String {
        switch self {
        case .strobeLocked: "Samples disc rotation every 1 / target FPS so you see the exact camera/strobe zoetrope animation"
        case .rawSpin: "Continuous real-time spin at display refresh rate (shows un-strobed motion & aliasing)"
        case .staticGuides: "Flat stationary disc with 1:1 cut guides, spindle cutout, and frame numbers"
        }
    }
}

private enum StockPickerKind: String, CaseIterable, Identifiable {
    case verbatim, standard, sticker, custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .verbatim: "Verbatim 22–118"
        case .standard: "Standard 40–118"
        case .sticker: "Sticker 15–118"
        case .custom: "Custom"
        }
    }
}

// MARK: - Zoetrope Decal Studio Sheet

/// Interactive spinning-disc zoetrope decal designer, live strobe/camera-locked turntable preview,
/// 1:1 macOS NSPrintOperation print dialog, 1:1 PDF exporter, and 600 DPI direct-to-disc PNG exporter.
struct ZoetropeDecalSheetView: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss

    @State private var config = ZoetropeDecalConfig()
    @State private var previewMode: ZoetropePreviewMode = .strobeLocked
    @State private var isPlaying = true
    @State private var showOverlays = true

    @State private var customInnerMm: Double = 22.0
    @State private var customOuterMm: Double = 118.0
    @State private var stockKind: StockPickerKind = .verbatim

    @State private var importedFrames: [ZoetropeImportedFrame] = []
    @State private var importedSourceLabel: String?
    @State private var importDropTargeted = false
    @State private var importRevision = 0

    @State private var cachedPreview: CGImage?
    @State private var isRendering = false
    @State private var isExporting = false
    @State private var renderTask: Task<Void, Never>?
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    @State private var runStartDate = Date()
    @State private var pausedElapsed: TimeInterval = 0

    private var warnings: [ZoetropeWarning] {
        ZoetropeValidation.warnings(for: config, importedFrameCount: importedFrames.count)
    }

    private var renderFingerprint: Int {
        var hasher = Hasher()
        hasher.combine(config)
        hasher.combine(showOverlays)
        hasher.combine(previewMode == .staticGuides)
        hasher.combine(importRevision)
        if config.sourceKind == .activeProject {
            hasher.combine(model.meshVersion)
            hasher.combine(model.fieldVersion)
            hasher.combine(model.project.title)
            hasher.combine(model.project.layers.count)
        }
        return hasher.finalize()
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            HStack(spacing: 0) {
                previewStage
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                controlsPanel
                    .frame(width: 344)
                    .frame(maxHeight: .infinity)
            }
            Divider()
            footerBar
        }
        .frame(minWidth: 780, idealWidth: 840, minHeight: 540, idealHeight: 590, maxHeight: 700)
        .tint(Theme.accent)
        .onAppear {
            let trimmed = model.project.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                config.title = trimmed
            }
            runStartDate = Date()
            schedulePreviewRender(immediate: true)
        }
        .onDisappear {
            renderTask?.cancel()
        }
        .onChange(of: renderFingerprint) { _, _ in
            schedulePreviewRender(immediate: false)
        }
    }

    // MARK: Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.accent.opacity(0.15))
                Image(systemName: "record.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 1) {
                Text("Zoetrope Decal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(String(format: "%.0f RPM · %d frames · %d fps",
                            config.rpm, config.clampedFrameCount, Int(config.targetFPS.rounded())))
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            syncStatusPill
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var syncStatusPill: some View {
        let drift = config.angularDriftDegPerStep
        if !config.motionMode.isInPlace {
            return StatusPill(
                text: String(format: "%@ · %+.1f°", config.motionMode.label, drift),
                symbol: "arrow.trianglehead.2.clockwise",
                tone: .accent
            )
        } else if config.isHarmonicallyLocked {
            return StatusPill(
                text: String(format: "Locked · %.0f Hz", config.syncStrobeHz),
                symbol: "checkmark.circle.fill",
                tone: .ok
            )
        } else {
            return StatusPill(
                text: String(format: "Drift %+.1f°", drift),
                symbol: "exclamationmark.triangle.fill",
                tone: .warn
            )
        }
    }

    // MARK: Left Preview Stage

    private var previewStage: some View {
        ZStack {
            Theme.studioBackdrop
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Picker("Preview Mode", selection: $previewMode) {
                        ForEach(ZoetropePreviewMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)

                    Spacer()

                    if isRendering {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                GeometryReader { geo in
                    let stageSize = max(240, min(410, min(geo.size.width - 16, geo.size.height - 8)))
                    spinningDiscTurntable(stageSize: stageSize)
                        .frame(width: stageSize, height: stageSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                transportAndTelemetryBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private func spinningDiscTurntable(stageSize: CGFloat) -> some View {
        let activeSpin = isPlaying && previewMode != .staticGuides
        let discSize = stageSize * 0.90
        return TimelineView(.animation(paused: !activeSpin)) { context in
            let elapsed = activeSpin
                ? pausedElapsed + max(0, context.date.timeIntervalSince(runStartDate))
                : pausedElapsed
            let sampleTime: Double = {
                switch previewMode {
                case .staticGuides:
                    return 0.0
                case .rawSpin:
                    return elapsed
                case .strobeLocked:
                    return ZoetropeTiming.strobeSampleTime(elapsedSeconds: elapsed, targetFPS: config.targetFPS)
                }
            }()
            let discAngleRad = previewMode == .staticGuides
                ? 0.0
                : ZoetropeTiming.discRotationRadians(atTime: sampleTime, rpm: config.rpm, spinDirection: config.spinDirection)
            let activeFrame = ZoetropeTiming.activeFrameIndexAtViewingGate(
                atTime: sampleTime,
                rpm: config.rpm,
                frameCount: config.clampedFrameCount,
                spinDirection: config.spinDirection
            )

            ZStack {
                // Soft platter shadow beneath the 120 mm disc.
                Circle()
                    .fill(Color.black.opacity(0.52))
                    .frame(width: discSize + 2, height: discSize + 2)
                    .blur(radius: 16)
                    .offset(y: 5)

                if let cgImage = cachedPreview {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: discSize, height: discSize)
                        .rotationEffect(.radians(discAngleRad))
                } else {
                    Circle()
                        .fill(Theme.panelRaised)
                        .frame(width: discSize, height: discSize)
                        .overlay(ProgressView())
                }

                // Stationary 12 o'clock viewing gate reticle & live frame badge.
                if showOverlays || previewMode == .staticGuides {
                    viewingGateOverlay(
                        activeFrame: activeFrame,
                        isStatic: previewMode == .staticGuides,
                        stageSize: stageSize,
                        discSize: discSize
                    )
                }
            }
        }
    }

    private func viewingGateOverlay(activeFrame: Int, isStatic: Bool, stageSize: CGFloat, discSize: CGFloat) -> some View {
        let n = config.clampedFrameCount
        let sectorDeg = min(36.0, max(10.0, 360.0 / Double(n)))
        return ZStack {
            // 12 o'clock viewing gate framing arc at the outer edge.
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isStatic ? Theme.warn : Theme.accent)
                        .frame(width: 6, height: 6)
                    Text(isStatic
                         ? "12h Index · \(config.stock.shortLabel)"
                         : String(format: "Gate 12h · Frame %02d / %02d", activeFrame, n))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(.black.opacity(0.64), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.45), lineWidth: 0.75))

                // Subtle triangular pointer aiming down onto the 12 o'clock frame window.
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 7.5))
                    .foregroundStyle(Theme.accent)

                Spacer()
            }
            .frame(height: stageSize)

            // Wedge gate bracket highlighting the 12 o'clock viewing window.
            ViewingGateWedgeShape(
                innerFraction: CGFloat(config.trackBands.outerTrackMm.lowerBound / ZoetropeUnits.discOuterRadiusMm),
                outerFraction: CGFloat(config.trackBands.outerTrackMm.upperBound / ZoetropeUnits.discOuterRadiusMm),
                spanDegrees: sectorDeg
            )
            .stroke(Theme.accent.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .frame(width: discSize, height: discSize)
            .allowsHitTesting(false)
        }
        .allowsHitTesting(false)
    }

    private var transportAndTelemetryBar: some View {
        HStack(spacing: 8) {
            Button {
                togglePlayback()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderedProminent)
            .tint(isPlaying ? Theme.panelRaised : Theme.accent)
            .controlSize(.small)
            .disabled(previewMode == .staticGuides)
            .accessibilityLabel(isPlaying ? "Pause spin" : "Play spin")

            Button {
                config.spinDirection = config.spinDirection.toggled
            } label: {
                Label(config.spinDirection.shortLabel, systemImage: config.spinDirection.symbol)
                    .font(Theme.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Flip spin direction")

            Toggle(isOn: $showOverlays) {
                Label("Guides", systemImage: "viewfinder")
                    .font(Theme.caption)
            }
            .toggleStyle(.button)
            .tint(Theme.accent)
            .controlSize(.small)

            Spacer(minLength: 6)

            Text("Shutter ≤ \(config.formattedShutterSpeed)")
                .font(Theme.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glass(14)
    }

    // MARK: Right Controls Panel

    private var controlsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sourceSection
                Divider()
                lookSection
                Divider()
                speedSection
                advancedSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 1 — Source

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Source", selection: $config.sourceKind) {
                ForEach(ZoetropeSourceKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch config.sourceKind {
            case .preset:
                presetSourceControls
            case .activeProject:
                activeProjectSummary
            case .importedSequence:
                importedSequenceControls
            }
        }
    }

    // MARK: 2 — Look

    private var lookSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Palette")
                    .font(Theme.labelMedium)
                    .foregroundStyle(.secondary)
                    .frame(width: 68, alignment: .leading)
                Picker("Palette", selection: $config.palette) {
                    ForEach(ZoetropePrintPalette.allCases) { pal in
                        Text(pal.label).tag(pal)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            HStack(spacing: 10) {
                Text("Hub Label")
                    .font(Theme.labelMedium)
                    .foregroundStyle(.secondary)
                    .frame(width: 68, alignment: .leading)
                TextField("HOLODISC", text: $config.title)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.label)
            }
        }
    }

    // MARK: 3 — Speed & Sync

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Camera FPS")
                    .font(Theme.labelMedium)
                    .foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .leading)
                Picker("Target FPS", selection: $config.targetFPS) {
                    ForEach(ZoetropeTiming.fpsPresets, id: \.self) { fps in
                        Text("\(Int(fps))").tag(fps)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            InstrumentSlider(
                label: "Turntable RPM",
                value: $config.rpm,
                range: 20...660,
                format: { String(format: "%.0f RPM", $0) }
            )

            HStack(spacing: 5) {
                ForEach(ZoetropeRPMPreset.all) { preset in
                    let isSelected = abs(config.rpm - preset.rpm) < 0.25
                    Button {
                        config.rpm = preset.rpm
                        config.targetFPS = preset.suggestedFPS
                        config.frameCount = preset.suggestedFrames
                    } label: {
                        Text(preset.label)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
                            .background(
                                isSelected ? Theme.accent : Theme.panelRaised,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isSelected ? Color.clear : Theme.line, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            InstrumentSlider(
                label: "Frames",
                value: Binding(
                    get: { Double(config.frameCount) },
                    set: { config.frameCount = ZoetropeTiming.clampFrameCount(Int($0.rounded())) }
                ),
                range: Double(ZoetropeTiming.frameCountRange.lowerBound)...Double(ZoetropeTiming.frameCountRange.upperBound),
                step: 1,
                format: { "\(Int($0))" }
            )

            if !config.isHarmonicallyLocked {
                HStack(spacing: 8) {
                    Text(String(format: "Drift %+.1f°/step", config.angularDriftDegPerStep))
                        .font(Theme.caption.monospacedDigit())
                        .foregroundStyle(Theme.warn)
                    Spacer()
                    Button("Auto-Sync RPM") { config.syncRPMToFrames() }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: 4 — Advanced Disclosure

    private var advancedSection: some View {
        QuietDisclosure("Advanced Print & Sync") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Motion")
                        .font(Theme.labelMedium)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Button("In Place (Exact Lock)") { config.motionMode = .inPlace }
                        Divider()
                        Button("Drift Forward (+1)") { config.motionMode = .drifting(stepOffset: 1) }
                        Button("Drift Reverse (-1)") { config.motionMode = .drifting(stepOffset: -1) }
                        Button("Drift Fast (+2)") { config.motionMode = .drifting(stepOffset: 2) }
                        Button("Drift Fast Reverse (-2)") { config.motionMode = .drifting(stepOffset: -2) }
                    } label: {
                        Text(config.motionMode.label).font(Theme.caption)
                    }
                    .controlSize(.small)
                    Button("Sync Frames") { config.syncFramesToRPM() }
                        .controlSize(.small)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Disc Stock").font(Theme.subsectionHeader).foregroundStyle(.secondary)
                    Picker("Disc Stock", selection: $stockKind) {
                        ForEach(StockPickerKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .onChange(of: stockKind) { _, newKind in applyStockKind(newKind) }

                    if stockKind == .custom {
                        InstrumentSlider(label: "Inner Ø", value: $customInnerMm, range: 15...100, step: 0.5,
                                         format: { String(format: "%.1f mm", $0) })
                        InstrumentSlider(label: "Outer Ø", value: $customOuterMm, range: 40...119, step: 0.5,
                                         format: { String(format: "%.1f mm", $0) })
                            .onChange(of: customInnerMm) { _, _ in applyStockKind(.custom) }
                            .onChange(of: customOuterMm) { _, _ in applyStockKind(.custom) }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Print Sheet").font(Theme.subsectionHeader).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Picker("Paper", selection: $config.paperSize) {
                            ForEach(ZoetropePaperSize.allCases) { size in Text(size.label).tag(size) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Picker("Layout", selection: $config.sheetLayout) {
                            ForEach(ZoetropeSheetLayout.allCases) { layout in Text(layout.label).tag(layout) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    Toggle("Outer Strobe Rim", isOn: $config.includeOuterStrobeRim).font(Theme.caption)
                    Toggle("Middle Counter-Track", isOn: $config.includeMiddleRing).font(Theme.caption)
                    Toggle("Hub Specs Badge", isOn: $config.includeHubBadge).font(Theme.caption)
                    Toggle("Cut Guides", isOn: $config.includeCutGuides).font(Theme.caption)
                    Toggle("1.0 mm Ink Bleed", isOn: $config.includeBleed).font(Theme.caption)
                    Toggle("50 mm Calibration Ruler", isOn: $config.includeCalibrationRuler).font(Theme.caption)
                    Toggle("Technical Sync Caption", isOn: $config.includeTechnicalCaption).font(Theme.caption)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                if !warnings.isEmpty {
                    Divider()
                    ForEach(warnings) { warning in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: warning.severity == .caution ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(warning.severity == .caution ? Theme.warn : Theme.accent)
                            Text(warning.message)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(12)
            .studioGroupSurface(cornerRadius: 10)
        }
    }

    private var presetSourceControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(ZoetropeArtPreset.allCases) { preset in
                    let selected = config.artPreset == preset
                    Button {
                        config.artPreset = preset
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: preset.symbol)
                                .font(.system(size: 11, weight: .medium))
                                .frame(width: 14)
                            Text(preset.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(
                            selected ? Theme.accent : Theme.panelRaised,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(selected ? Color.clear : Theme.line, lineWidth: 0.75)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if config.artPreset == .sculpted3DSpin {
                HStack(spacing: 10) {
                    Text("3D Shape")
                        .font(Theme.labelMedium)
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .leading)
                    Picker("3D Shape", selection: $config.sculptedShape) {
                        ForEach(ParametricShape.allCases) { shape in
                            Label(shape.label, systemImage: shape.symbol).tag(shape)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private var activeProjectSummary: some View {
        let visibleLayers = model.project.layers.filter(\.isVisible)
        let flipbookCount = model.project.animation.flipbook?.frames.count ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            Readout(label: "Project", value: model.project.title)
            Readout(
                label: "Active Layers",
                value: flipbookCount > 0
                    ? "Flipbook · \(flipbookCount) frames"
                    : "\(visibleLayers.count) visible · \((model.project.animation.preset ?? .spin).label)"
            )
            Text(flipbookCount > 0
                 ? "Resamples your project's tilt flipbook evenly across \(config.clampedFrameCount) zoetrope sectors."
                 : "Renders \(config.clampedFrameCount) animated 3D snapshots of your active HoloDisc layers around the ring.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Theme.panelRaised.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.line))
    }

    private var importedSequenceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                chooseImportedSequence()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: importedFrames.isEmpty ? "photo.badge.plus" : "photo.stack.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(importedFrames.isEmpty ? Theme.textDim : Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        if let label = importedSourceLabel, !importedFrames.isEmpty {
                            Text(label).font(Theme.label).foregroundStyle(Theme.text)
                            Text("\(importedFrames.count) RGBA frames → resampled to \(config.clampedFrameCount) sectors")
                                .font(Theme.monoSmall).foregroundStyle(Theme.ok)
                        } else {
                            Text("Import GIF, APNG, or Image Sequence…")
                                .font(Theme.label).foregroundStyle(Theme.text)
                            Text("Drop files here or click to select color frames")
                                .font(Theme.monoSmall).foregroundStyle(Theme.textDim)
                        }
                    }
                    Spacer()
                }
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(importDropTargeted ? Theme.accent.opacity(0.14) : Theme.panelRaised.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                    importDropTargeted ? Theme.accent : Theme.line,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                ))
            }
            .buttonStyle(.plain)
            .onDrop(of: [.fileURL], isTargeted: $importDropTargeted) { providers in
                Task {
                    let urls = await StudioModel.urls(from: providers)
                    if !urls.isEmpty { loadImportedURLs(urls) }
                }
                return true
            }

            HStack {
                Text("Frame Orientation").font(Theme.label).foregroundStyle(Theme.textDim)
                Spacer()
                Picker("Orientation", selection: $config.frameOrientation) {
                    ForEach(ZoetropeFrameOrientation.allCases) { orient in
                        Text(orient.label).tag(orient)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 230)
            }

            if !importedFrames.isEmpty {
                HStack {
                    Spacer()
                    Button("Clear Frames") {
                        importedFrames = []
                        importedSourceLabel = nil
                        importRevision &+= 1
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: Footer Actions

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let message = feedbackMessage {
                HStack(spacing: 6) {
                    Image(systemName: feedbackIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(feedbackIsError ? Theme.danger : Theme.ok)
                    Text(message)
                        .font(Theme.monoSmall)
                        .foregroundStyle(feedbackIsError ? Theme.danger : Theme.textDim)
                        .lineLimit(1)
                }
            } else {
                Text("1:1 Scale PDF · 600 DPI PNG")
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)

            Button {
                exportDirectDiscPNG()
            } label: {
                Label("Export PNG…", systemImage: "photo")
            }
            .disabled(isExporting)

            Button {
                exportPDF()
            } label: {
                Label("Export PDF…", systemImage: "doc.richtext")
            }
            .disabled(isExporting)

            Button {
                printDecalSheet()
            } label: {
                Label("Print…", systemImage: "printer.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(isExporting)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: Actions & Async Rendering

    private func togglePlayback() {
        if isPlaying {
            pausedElapsed += max(0, Date().timeIntervalSince(runStartDate))
            isPlaying = false
        } else {
            runStartDate = Date()
            isPlaying = true
        }
    }

    private func applyStockKind(_ kind: StockPickerKind) {
        switch kind {
        case .verbatim:
            config.stock = .verbatimWidePrintable
        case .standard:
            config.stock = .standardPrintable
        case .sticker:
            config.stock = .fullFaceSticker
            config.includeBleed = true
        case .custom:
            config.stock = .custom(innerDiameterMm: customInnerMm, outerDiameterMm: customOuterMm)
        }
    }

    private func schedulePreviewRender(immediate: Bool) {
        renderTask?.cancel()
        let snapshot = config
        let projectSnapshot: DiscProject? = snapshot.sourceKind == .activeProject ? model.project : nil
        let framesSnapshot = importedFrames
        let options = ZoetropeDecalRenderer.RenderOptions(
            showFrameNumbers: showOverlays || previewMode == .staticGuides,
            showCutGuides: showOverlays || previewMode == .staticGuides,
            showDiscSilhouette: true
        )

        isRendering = true
        renderTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(35))
            }
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated) {
                ZoetropeDecalRenderer.renderPreviewImage(
                    sizePx: 1024,
                    config: snapshot,
                    project: projectSnapshot,
                    importedFrames: framesSnapshot,
                    options: options
                )
            }.value
            guard !Task.isCancelled else { return }
            cachedPreview = rendered
            isRendering = false
        }
    }

    private func chooseImportedSequence() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.gif, .png, .jpeg, .webP, .heic, .tiff]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        loadImportedURLs(panel.urls)
    }

    private func loadImportedURLs(_ urls: [URL]) {
        let cleanLabel = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) images"
        feedbackIsError = false
        feedbackMessage = "Decoding \(cleanLabel)…"
        Task {
            do {
                let decoded = try await Task.detached(priority: .userInitiated) {
                    urls.count == 1
                        ? try ZoetropeSequenceImporter.loadFrames(from: urls[0])
                        : try ZoetropeSequenceImporter.loadSequence(from: urls)
                }.value
                importedFrames = decoded
                importedSourceLabel = cleanLabel
                config.sourceKind = .importedSequence
                importRevision &+= 1
                feedbackIsError = false
                feedbackMessage = "Loaded \(decoded.count) RGBA frames from \(cleanLabel)"
            } catch {
                feedbackIsError = true
                feedbackMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func suggestedFilename(extension ext: String) -> String {
        let slug = config.title
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { acc, ch in
                if ch == "-" && acc.last == "-" { return }
                acc.append(ch)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "holodisc" : slug
        return "\(base)-zoetrope-\(Int(config.rpm.rounded()))rpm-\(config.clampedFrameCount)f.\(ext)"
    }

    private func exportPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = suggestedFilename(extension: "pdf")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let snapshot = config
        let projectSnapshot: DiscProject? = snapshot.sourceKind == .activeProject ? model.project : nil
        let framesSnapshot = importedFrames
        isExporting = true
        feedbackIsError = false
        feedbackMessage = "Generating 1:1 vector PDF…"
        Task {
            defer { isExporting = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try ZoetropeDecalRenderer.renderPDFData(
                        config: snapshot,
                        project: projectSnapshot,
                        importedFrames: framesSnapshot
                    )
                }.value
                try data.write(to: url, options: .atomic)
                feedbackIsError = false
                feedbackMessage = "Saved 1:1 PDF · \(url.lastPathComponent) (\(snapshot.paperSize.label) \(snapshot.sheetLayout.label))"
                model.status = "Exported Zoetrope 1:1 PDF: \(url.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                feedbackIsError = true
                feedbackMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func exportDirectDiscPNG() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = suggestedFilename(extension: "png")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let snapshot = config
        let projectSnapshot: DiscProject? = snapshot.sourceKind == .activeProject ? model.project : nil
        let framesSnapshot = importedFrames
        isExporting = true
        feedbackIsError = false
        feedbackMessage = "Rendering 600 DPI (2835×2835 px) PNG…"
        Task {
            defer { isExporting = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try ZoetropeDecalRenderer.renderDirectDiscPNGData(
                        config: snapshot,
                        project: projectSnapshot,
                        importedFrames: framesSnapshot
                    )
                }.value
                try data.write(to: url, options: .atomic)
                feedbackIsError = false
                feedbackMessage = "Saved 600 DPI PNG · \(url.lastPathComponent) (\(ZoetropeUnits.directDiscPixelSize)×\(ZoetropeUnits.directDiscPixelSize) px)"
                model.status = "Exported 600 DPI Zoetrope PNG: \(url.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                feedbackIsError = true
                feedbackMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func printDecalSheet() {
        let layout = ZoetropePrintSheetLayout.compute(for: config)
        let printView = ZoetropePrintSheetNSView(
            frame: layout.pageRectPoints,
            config: config,
            project: config.sourceKind == .activeProject ? model.project : nil,
            importedFrames: importedFrames
        )

        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        printInfo.paperSize = config.paperSize.sizePoints
        printInfo.orientation = .portrait
        printInfo.scalingFactor = 1.0
        printInfo.horizontalPagination = .clip
        printInfo.verticalPagination = .clip
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = true
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0

        let op = NSPrintOperation(view: printView, printInfo: printInfo)
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.jobTitle = "HoloDisc Zoetrope Decal (\(config.title))"

        if let window = NSApp.keyWindow {
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            _ = op.run()
        }
        feedbackIsError = false
        feedbackMessage = "Opened 100%-scale print sheet (\(config.paperSize.label) · \(config.sheetLayout.label))"
    }
}

// MARK: - 12 o'clock Viewing Gate Shape

private struct ViewingGateWedgeShape: Shape {
    let innerFraction: CGFloat
    let outerFraction: CGFloat
    let spanDegrees: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let maxR = min(rect.width, rect.height) * 0.5
        let rIn = maxR * innerFraction
        let rOut = maxR * outerFraction
        let half = Angle(degrees: spanDegrees * 0.5)
        // SwiftUI Path angles: 0° = 3 o'clock, -90° = 12 o'clock.
        let start = Angle(degrees: -90) - half
        let end = Angle(degrees: -90) + half

        var path = Path()
        path.addArc(center: center, radius: rOut, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: rIn, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

// MARK: - 1:1 NSView for macOS NSPrintOperation

/// Exact 1:1 Quartz-coordinate NSView (`isFlipped == false`) handed to `NSPrintOperation`
/// at `scalingFactor = 1.0` so macOS prints at exact `72 pt / 25.4 mm`.
private final class ZoetropePrintSheetNSView: NSView {
    private let config: ZoetropeDecalConfig
    private let project: DiscProject?
    private let importedFrames: [ZoetropeImportedFrame]

    init(frame: NSRect, config: ZoetropeDecalConfig, project: DiscProject?, importedFrames: [ZoetropeImportedFrame]) {
        self.config = config
        self.project = project
        self.importedFrames = importedFrames
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { false }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: 1)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ZoetropeDecalRenderer.drawPrintSheet(
            in: ctx,
            pageRect: bounds,
            config: config,
            project: project,
            importedFrames: importedFrames
        )
    }
}
