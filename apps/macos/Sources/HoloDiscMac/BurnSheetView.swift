import AppKit
import HoloDiscCore
import SwiftUI

/// Native macOS Burn Disc sheet: pre-burn setup + immersive real-time Metal 405 nm
/// laser-scan burn visualizer that can be closed into the floating background queue drawer.
struct BurnSheetView: View {
    @Bindable var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var confettiTrigger = 0

    var burning: Bool { model.isBurnActive }
    private var drive: OpticalDrive { model.burnedDrive ?? model.selectedDrive }
    private var progress: BurnProgress? { model.burnProgress }
    private var completed: Bool { model.isBurnCompleted }
    private var sessionActive: Bool { model.hasBurnSession }
    private var speed: BurnSpeed { model.burnSpeed }
    private static let progressAnchor = "burn-progress"

    private var activeMap: DiscRadialMap {
        if let burned = model.burnedMap, sessionActive {
            return burned
        }
        let activeOuter = model.cachedActiveOuterRadiusMm
        return model.project.radialMap(
            activeOuterRadiusMm: model.project.trimUnusedOuterMargin ? activeOuter : nil
        )
    }

    var body: some View {
        let map = activeMap
        let probe = model.driveProbe
        let estTime = Self.durationText(map.estimatedBurnSeconds(speed: speed, probe: probe))
        let estSize = formatBytes(Int64(map.totalClusters) * Int64(BD.payloadBytesPerCluster))

        VStack(spacing: 0) {
            // Header with concise disc summary
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.accent.opacity(0.15))
                    Image(systemName: sessionActive && !completed ? "laser.burst" : "opticaldisc")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text(sessionActive ? (completed ? (drive.isVirtual ? "Virtual Dry-Run Complete" : "Burn Complete") : (drive.isVirtual ? "Virtual Laser Dry-Run" : "Burning Hologram Disc")) : "Burn Disc")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 5) {
                        let title = sessionActive && !model.burnProjectTitle.isEmpty ? model.burnProjectTitle : model.project.title
                        Text("\(title) · \(model.project.renderStyle.creativeLabel) · \(estSize) (\(estTime) at \(speedDisplayLabel(speed)))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HelpInfoIcon(viewingGuideText)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .helpHoverContainer()

            Divider()

            if sessionActive {
                activeBurnStage(map: map)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 16) {
                        readinessBanner
                        drivePickerRow
                        reviewCouncilRow
                        coverageAndMapSection(map: map, probe: probe)
                        advancedOptionsDisclosure(probe: probe)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider()

            footerBar
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 500, idealHeight: 580, maxHeight: 740)
        .overlay {
            if confettiTrigger > 0 {
                ConfettiCannonView(trigger: confettiTrigger)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .onChange(of: completed) { _, isCompleted in
            if isCompleted { confettiTrigger += 1 }
        }
        .task {
            if !burning {
                model.refreshDrives(probe: true)
            }
        }
    }

    // MARK: Immersive Metal Laser-Scan Stage (Active / Completed Burn)

    private func activeBurnStage(map: DiscRadialMap) -> some View {
        let fieldToRender = model.burnField ?? model.field
        let versionToRender = model.burnField != nil ? model.burnFieldVersion : model.fieldVersion
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                LaserBurnMetalView(
                    field: fieldToRender,
                    fieldVersion: versionToRender,
                    progress: progress,
                    radialMap: map,
                    isPreparing: model.burnPreparing,
                    isVirtual: drive.isVirtual
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Minimal corner optical readouts directly inside the dark chamber
                VStack {
                    HStack(alignment: .top) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(completed ? Theme.ok : (burning ? Color(red: 0.48, green: 0.56, blue: 1.0) : Theme.warn))
                                .frame(width: 7, height: 7)
                            Text(drive.isVirtual ? "405 nm Dry-Run · \(speedDisplayLabel(speed))" : "405 nm Laser · \(speedDisplayLabel(speed))")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.48), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))

                        Spacer()

                        let currentR = progress?.radiusMm ?? map.coveredRadiusMm.lowerBound
                        Text(String(format: "r %.1f / %.1f mm", currentR, map.coveredRadiusMm.upperBound))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.48), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        let pct = Int(((completed ? 1.0 : (progress?.fraction ?? 0)) * 100).rounded())
                        Text(model.burnPreparing ? "Building optical master…" : "\(pct)%")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .contentTransition(.numericText())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.48), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                        Spacer()
                    }
                }
                .padding(12)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.lineStrong.opacity(0.75), lineWidth: 0.9)
            )

            if completed, let progress {
                completionCard(progress)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let progress {
                progressView(progress)
                    .id(Self.progressAnchor)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Synthesizing full-resolution 1-7PP diffraction master…")
                        .font(Theme.labelMedium)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(12)
                .studioGroupSurface(cornerRadius: 12)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Readiness Banner & Drive Selector

    private var viewingGuideText: String {
        let viewingPreset: ViewingConfigurationPreset = model.viewingPreset == .benchDefault
            ? (model.project.renderStyle == .stereoParallax3D ? .bdWideStereo : .benchDefault)
            : model.viewingPreset
        return "Viewing tip (\(viewingPreset.shortLabel)): \(viewingPreset.viewingGuide)"
    }

    private var reviewCouncilRow: some View {
        let consensus = model.review.consensus
        let isSameProject = model.review.lastRunProjectTitle == model.project.title
        return HStack(spacing: 10) {
            Image(systemName: "checklist")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(
                    consensus != nil && isSameProject
                        ? (consensus?.decision == .go ? Theme.ok : Theme.warn)
                        : .secondary
                )
            if let consensus, isSameProject {
                Text("Pre-Burn Review · \(consensus.decision.label) \(String(format: "%.1f/10", consensus.averageScore))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
            } else {
                Text("Pre-Burn Review")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                HelpInfoIcon("Inspects optical diffraction and stereo depth sheets with your connected AI agents before burning.")
            }
            Spacer(minLength: 6)
            Button(consensus != nil && isSameProject ? "View Report" : "Run Review…") {
                model.showBurnSheet = false
                model.openReviewPanel()
            }
            .controlSize(.small)
            .disabled(burning)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .studioGroupSurface(cornerRadius: 10)
        .helpHoverContainer()
    }

    @ViewBuilder
    private var readinessBanner: some View {
        if model.isProbingDrive {
            NativeBanner(
                text: "Checking \(drive.displayName) for a blank BD-R…",
                symbol: "hourglass",
                tone: .accent
            )
        } else if drive.isVirtual {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.warn)
                Text("No USB BD-R drive — Dry-Run simulates the burn in memory.")
                    .font(Theme.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button {
                    NSWorkspace.shared.open(HoloDiscLinks.hardwareGuide)
                } label: {
                    Label("Hardware Guide", systemImage: "arrow.up.right")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.warn.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.32), lineWidth: 0.75))
        } else if let probe = model.driveProbe, probe.ready {
            let mediaTag = probe.mediaID.map { " (\($0))" } ?? ""
            NativeBanner(
                text: "Ready · Blank \(probe.profileName)\(mediaTag) in \(drive.displayName).",
                symbol: "checkmark.circle.fill",
                tone: .ok
            )
            if let detected = probe.detectedMediaPreset, detected != model.project.mediaPreset {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warn)
                    Text("Media stock mismatch: disc is \(probe.mediaID ?? detected.label), but project uses \(model.project.mediaPreset.label). Mismatched stock swirls the hologram by ~50°.")
                        .font(Theme.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("Match \(Self.mediaLabel(detected))") {
                        model.setMediaPreset(detected)
                    }
                    .controlSize(.small)
                    .disabled(burning)
                }
                .padding(10)
                .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
            }
        } else {
            let rawIssue = model.driveProbeError
                ?? model.driveProbe?.notReadyReason.map { "\(drive.displayName): \($0)" }
            let issue = Self.humanReadableProbeIssue(rawIssue, driveName: drive.displayName)
            NativeBanner(
                text: issue,
                symbol: "exclamationmark.triangle.fill",
                tone: .warn
            )
        }

        if !burning,
           model.project.renderStyle != .stereoParallax3D,
           model.project.animation.mode == .static3D,
           model.project.layers.contains(where: { $0.isVisible && $0.kind == .model3D }) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "cube.transparent")
                    .foregroundStyle(Theme.warn)
                Text("Render style is \(model.project.renderStyle.label) — burns flat rainbow shading with no binocular 3D stereo parallax.")
                    .font(Theme.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Use 3D Stereo") {
                    model.setRenderStyle(.stereoParallax3D)
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
        }

        if !burning, !drive.isVirtual, model.burnSpeed == .max {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.100percent")
                    .foregroundStyle(Theme.warn)
                Text("Max (12×) write speed increases laser mark bloom and softens fine 3D diffraction gratings. 2× or 4× gives the sharpest holograms.")
                    .font(Theme.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Use 4×") {
                    model.burnSpeed = .x4
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.warn.opacity(0.35), lineWidth: 0.75))
        }
    }

    private static func humanReadableProbeIssue(_ raw: String?, driveName: String) -> String {
        guard let raw, !raw.isEmpty else {
            return "Insert a blank 25 GB single-layer BD-R disc into \(driveName)."
        }
        let lower = raw.lowercased()
        if lower.contains("medium not present") || lower.contains("no medium") {
            return "No blank disc in \(driveName) — insert a blank 25 GB BD-R to burn."
        }
        if lower.contains("becoming ready") || lower.contains("in process of becoming ready") {
            return "\(driveName) is spinning up the disc — wait a moment and click Refresh."
        }
        return raw
    }

    private var drivePickerRow: some View {
        HStack(spacing: 10) {
            Text("Optical Drive")
                .font(Theme.labelMedium)
                .foregroundStyle(.secondary)
            Picker("Optical Drive", selection: Binding(
                get: { model.selectedDrive },
                set: { model.selectDrive($0) }
            )) {
                ForEach(model.drives) { d in
                    Text(d.displayName).tag(d)
                }
            }
            .labelsHidden()
            .disabled(burning)

            Button {
                model.refreshDrives(probe: true)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(burning || model.isProbingDrive)
            .accessibilityLabel("Refresh drives")

            if !drive.isVirtual {
                Button { model.ejectDisc(drive: drive) } label: {
                    if model.isEjecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Eject", systemImage: "eject.fill")
                    }
                }
                .controlSize(.small)
                .disabled(burning || model.isEjecting)
            }
        }
    }

    // MARK: Coverage & Radial Map

    private var coverageOptions: [DiscSpan] {
        let presets: [DiscSpan] = [.quickRing, .halfDisc, .full]
        return presets.contains(model.project.discSpan) ? presets : presets + [model.project.discSpan]
    }

    static func coverageLabel(_ span: DiscSpan) -> String {
        switch span {
        case .quickRing: "Quick 7 mm"
        case .halfDisc: "Half 20 mm"
        case .full: "Full 34 mm"
        case .band: "Lab 0.15 mm"
        default: span.label
        }
    }

    static func mediaLabel(_ preset: BluRayMediaPreset) -> String {
        switch preset {
        case .cmcmagBA5: "CMC BA5"
        case .ritekHTL: "Ritek"
        case .dvdR47: "DVD-R 4.7 GB"
        default: preset.label
        }
    }

    static func durationText(_ seconds: Double) -> String {
        if seconds < 90 { return "~\(max(1, Int(seconds.rounded()))) sec" }
        guard seconds < 600 else { return "~\(Int((seconds / 60).rounded())) min" }
        let halves = (seconds / 30).rounded() / 2
        return halves == halves.rounded() ? "~\(Int(halves)) min" : String(format: "~%.1f min", halves)
    }

    static func quickRingCaption(_ map: DiscRadialMap, speed: BurnSpeed, probe: DiscProbe? = nil) -> String {
        String(format: "Fits the full disc design radially into a %.1f mm test ring (%@). Choose Full 34 mm for true 1:1 proportions.",
               map.coveredWidthMm, durationText(map.estimatedBurnSeconds(speed: speed, probe: probe)))
    }

    private func speedDisplayLabel(_ speed: BurnSpeed) -> String {
        if speed == .max, let maxX = model.driveProbe?.maxWriteSpeedX {
            return "Max (\(maxX)×)"
        }
        return speed.label
    }

    @ViewBuilder
    private func coverageAndMapSection(map: DiscRadialMap, probe: DiscProbe?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FieldGroup("Burn Coverage", help: "How wide a ring of the disc gets written. Full 34 mm gives true 1:1 proportions.") {
                SegmentedRow(
                    title: "Burn Coverage",
                    selection: Binding(
                        get: { model.project.discSpan },
                        set: { model.setDiscSpan($0) }
                    ),
                    options: coverageOptions.map { ($0, Self.coverageLabel($0)) }
                )
                .disabled(burning)

                if model.project.discSpan == .quickRing {
                    Text(Self.quickRingCaption(map, speed: speed, probe: probe))
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            FieldGroup(
                "Write Speed",
                help: "2× gives the sharpest diffraction; higher speeds burn faster up to your drive's limit.",
                accessory: {
                    if let maxX = probe?.maxWriteSpeedX {
                        Text("Drive max \(maxX)×")
                            .font(Theme.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            ) {
                SegmentedRow(title: "Write Speed", selection: $model.burnSpeed, options: [
                    (.x2, "2×"),
                    (.x4, "4×"),
                    (.x6, "6×"),
                    (.max, speedDisplayLabel(.max)),
                ], equalWidth: true)
                .disabled(burning)
            }

            if map.coveredWidthMm < 3.0 && !drive.isVirtual {
                NativeBanner(
                    text: "Written band is only \(String(format: "%.2f", map.coveredWidthMm)) mm wide — too narrow to spot cleanly on a real BD-R. Pick Quick 7 mm, Half 20 mm, or Full 34 mm.",
                    symbol: "exclamationmark.triangle.fill",
                    tone: .warn
                )
            }

            RadialDiscMapView(map: map)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioGroupSurface(cornerRadius: 12)
        }
    }

    // MARK: Progressive Disclosure — Advanced Burn, Speed, Trim, Calibration & SCSI

    private func advancedOptionsDisclosure(probe: DiscProbe?) -> some View {
        let activeOuter = model.cachedActiveOuterRadiusMm
        let shear = model.project.spiralShearTrimDeg
        let shearInt = Int(shear.rounded())
        let warpText = shearInt > 0 ? "+\(shearInt)°" : "\(shearInt)°"
        let cal = BluRaySpiralGeometry.solvedCalibration(preset: model.project.mediaPreset, shearTrimDeg: shear)
        let shearBinding = Binding<Double>(
            get: { model.project.spiralShearTrimDeg },
            set: { model.setSpiralShearTrimDeg($0) }
        )

        return QuietDisclosure("Advanced") {
            VStack(alignment: .leading, spacing: 14) {
                // Smart Outer Trim (when Full)
                if model.project.discSpan == .full {
                    smartTrimRow(activeOuter: activeOuter, probe: probe)
                    Divider()
                }

                // Media stock & spiral shear calibration
                FieldGroup("BD-R Media Stock") {
                    SegmentedRow(
                        title: "Media Stock",
                        selection: Binding(
                            get: { model.project.mediaPreset },
                            set: { model.setMediaPreset($0) }
                        ),
                        options: BluRayMediaPreset.allCases.map { ($0, Self.mediaLabel($0)) }
                    )
                    .disabled(burning)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Spiral Straightness Trim: \(warpText)")
                            .font(Theme.labelMedium.monospacedDigit())
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(String(format: "Δr₁ %+.3f µm", cal.deltaR1Um))
                            .font(Theme.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: shearBinding, in: -45...45, step: 1)
                        .controlSize(.small)
                        .tint(Theme.accent)
                        .disabled(burning)
                        .accessibilityLabel("Observed spiral warp in degrees")
                    HStack(spacing: 6) {
                        calibrationStepButton("-5°") { model.setSpiralShearTrimDeg(shear - 5) }
                        calibrationStepButton("-1°") { model.setSpiralShearTrimDeg(shear - 1) }
                        calibrationStepButton("0°") { model.setSpiralShearTrimDeg(0) }
                        calibrationStepButton("+1°") { model.setSpiralShearTrimDeg(shear + 1) }
                        calibrationStepButton("+5°") { model.setSpiralShearTrimDeg(shear + 5) }
                        Spacer()
                        Button {
                            model.previewCalibrationSpokes()
                            dismiss()
                        } label: {
                            Label("Preview Spokes", systemImage: "rays")
                        }
                        .controlSize(.small)
                        .disabled(burning)
                        Button {
                            let calProject = DiscProject.calibrationSpokes(
                                preset: model.project.mediaPreset,
                                shearTrimDeg: model.project.spiralShearTrimDeg
                            )
                            model.startBurn(overrideProject: calProject)
                        } label: {
                            Label("Burn 30s Ring", systemImage: "opticaldisc")
                        }
                        .controlSize(.small)
                        .disabled(burning || model.driveProbe?.ready != true)
                    }
                    .disabled(burning)
                    Text("Dial positive trim if radial spokes curve clockwise toward the rim. Saved per media stock.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                // SCSI & Probe details + Linux fallback
                technicalSection
            }
            .padding(14)
            .studioGroupSurface(cornerRadius: 10)
        }
    }

    private func calibrationStepButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(Theme.monoSmall)
            .controlSize(.small)
            .buttonStyle(.bordered)
    }

    private func smartTrimRow(activeOuter: Double?, probe: DiscProbe?) -> some View {
        var fullCopy = model.project
        fullCopy.trimUnusedOuterMargin = false
        let untrimmed = fullCopy.radialMap()
        var trimmedCopy = model.project
        trimmedCopy.trimUnusedOuterMargin = true
        let trimmed = trimmedCopy.radialMap(activeOuterRadiusMm: activeOuter)
        let savedClusters = max(0, untrimmed.totalClusters - trimmed.totalClusters)
        let savedGB = Double(Int64(savedClusters) * Int64(BD.payloadBytesPerCluster)) / 1_000_000_000.0
        let savedSec = max(0, untrimmed.estimatedBurnSeconds(speed: speed, probe: probe)
                           - trimmed.estimatedBurnSeconds(speed: speed, probe: probe))

        return VStack(alignment: .leading, spacing: 4) {
            Toggle("Smart Trim Outer Blank Ring", isOn: Binding(
                get: { model.project.trimUnusedOuterMargin },
                set: { model.setTrimUnusedOuterMargin($0) }
            ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(Theme.labelMedium)
                .disabled(burning)
            if savedClusters > 0 {
                Text(String(format: "Stops at r %.1f mm · saves %.1f GB (%@) with exact 1:1 proportions",
                            trimmed.coveredRadiusMm.upperBound, savedGB, Self.durationText(savedSec)))
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(Theme.ok)
            } else {
                Text("Artwork fills to r 58.0 mm · full disc written with exact 1:1 proportions")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var technicalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SCSI Drive Diagnostics & CLI Fallback")
                .font(Theme.subsectionHeader)
                .foregroundStyle(.secondary)

            Text(drive.detail)
                .font(Theme.monoSmall)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if model.project.mediaPreset.isDVD {
                NativeBanner(
                    text: "DVD-R uses 0.74 µm tracks (radial rainbow background and softer depth vs BD-R’s jet-black 0.32 µm field). Rotate the disc ~90° under a point LED for best contrast.",
                    symbol: "opticaldisc",
                    tone: .accent
                )
            }

            if let probe = model.driveProbe {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    chip(probe.profileName, ok: probe.isSupportedWritableProfile)
                    chip(probe.isBlank ? "Blank" : "Not blank", ok: probe.isBlank)
                    if !probe.isDVDR {
                        chip(probe.zeroSpareAreas ? "Zero Spare" : "Spare areas", ok: probe.zeroSpareAreas)
                    }
                    chip("LBA \(probe.trackStartLBA)", ok: probe.trackStartLBA == 0)
                    chip(probe.nwaValid ? "NWA \(probe.nextWritableAddress)" : "No NWA",
                         ok: probe.nwaValid && probe.nextWritableAddress == 0)
                    chip(probe.isSingleLayerCapacity ? (probe.isDVDR ? "4.7 GB SL" : "25 GB SL") : "\(probe.freeBlocks) free sectors",
                         ok: probe.isSingleLayerCapacity)
                    chip(probe.supportsStreamingWrite ? "WRITE(12)" : "WRITE(10)", ok: true)
                    if let maxX = probe.maxWriteSpeedX {
                        chip("Max \(maxX)×", ok: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let p = progress {
                Readout(label: "Laser Radius", value: String(format: "%.3f mm", p.radiusMm))
            }

            let commands = OpticalBurner.linuxFallbackCommands(isoPath: "holodisc.iso")
            ForEach([commands.findDrive, commands.xorriso, commands.cdrskin], id: \.self) { line in
                HStack(alignment: .top, spacing: 8) {
                    Text(line)
                        .font(Theme.monoSmall)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(line, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Copy command")
                }
                .padding(8)
                .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    private func chip(_ text: String, ok: Bool) -> some View {
        StatusPill(text: text, tone: ok ? .ok : .warn)
    }

    // MARK: Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if !sessionActive {
                Button { model.exportISO() } label: {
                    Label("Export .iso…", systemImage: "square.and.arrow.down")
                }
                .disabled(burning)
                .fixedSize()
            } else if burning {
                Button(model.burnCancelling ? "Cancelling…" : "Cancel Burn", role: .destructive) {
                    model.cancelBurn()
                }
                .disabled(model.burnCancelling)
            }

            Spacer(minLength: 8)

            if completed {
                let d = model.burnedDrive ?? drive
                if !d.isVirtual {
                    Button { model.ejectDisc(drive: d) } label: {
                        HStack(spacing: 6) {
                            if model.isEjecting { ProgressView().controlSize(.small) }
                            Label("Eject Disc", systemImage: "eject.fill")
                        }
                    }
                    .disabled(model.isEjecting)
                }
                Button("Done") {
                    model.clearBurnSession()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            } else if burning {
                Button("Continue in Background") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.cancelAction)
            } else if sessionActive {
                // Cancelled or failed terminal state
                Button("Back to Setup") { model.clearBurnSession() }
                Button("Close") {
                    model.clearBurnSession()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.cancelAction)
            } else {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button { model.startBurn() } label: {
                    Label(drive.isVirtual ? "Run Virtual Dry-Run" : "Burn Disc",
                          systemImage: drive.isVirtual ? "play.circle.fill" : "opticaldisc")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(model.driveProbe?.ready != true)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Completion & Progress

    private func completionCard(_ p: BurnProgress) -> some View {
        let d = model.burnedDrive ?? drive
        let map = model.burnedMap ?? model.project.radialMap()
        return VStack(alignment: .leading, spacing: 8) {
            Readout(label: "Drive", value: d.displayName)
            Readout(label: "Physical Band", value: String(format: "r %.1f–%.1f mm (%@)",
                                                          map.coveredRadiusMm.lowerBound,
                                                          map.coveredRadiusMm.upperBound,
                                                          RadialDiscMapView.widthText(map.coveredWidthMm)))
            Readout(label: "Burn Time", value: BurnETATracker.formatElapsed(p.elapsedSeconds)
                    + String(format: " · %.1f MB/s avg", p.throughputMBs))
            Text(d.isVirtual
                 ? "Nothing was written to a disc. Connect a BD-R burner to burn a physical hologram disc."
                 : (model.burnedViewingInstruction ?? model.project.viewingInstruction))
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(14)
        .background(Theme.ok.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.ok.opacity(0.35), lineWidth: 0.75))
    }

    static func etaText(_ p: BurnProgress, receivedAt: Date = Date(), now: Date = Date()) -> String? {
        switch p.stage {
        case .probing, .settingSpeed, .calibrating:
            return "Preparing…"
        case .writing:
            let gap = max(0, now.timeIntervalSince(receivedAt))
            if gap >= BurnETATracker.windowSeconds { return "Waiting for drive…" }
            guard let eta = p.estimatedRemainingSeconds else { return "Estimating ETA…" }
            return BurnETATracker.formatRemaining(gap >= 2 ? eta + gap : eta)
        case .synchronizing, .closingTrack, .finalizing:
            return "Finalizing…"
        case .completed, .cancelled, .failed:
            return nil
        }
    }

    static func statsText(_ p: BurnProgress, receivedAt: Date, now: Date) -> String {
        var elapsed = p.elapsedSeconds
        if [.writing, .synchronizing, .closingTrack, .finalizing].contains(p.stage) {
            elapsed += max(0, now.timeIntervalSince(receivedAt))
        }
        let speed = p.stage == .writing && p.recentThroughputMBs > 0 ? p.recentThroughputMBs : p.throughputMBs
        return String(format: "%d / %d clusters · %.1f MB/s · Elapsed %@", p.clustersWritten, p.totalClusters, speed,
                      BurnETATracker.formatElapsed(elapsed))
    }

    private func progressView(_ p: BurnProgress) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(p.stage.label)
                        .font(Theme.labelMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let eta = Self.etaText(p, receivedAt: model.burnProgressReceivedAt, now: context.date) {
                        Text(eta)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                            .lineLimit(1)
                            .fixedSize()
                            .contentTransition(.numericText())
                            .accessibilityLabel("Time remaining: \(eta)")
                    }
                }
                ProgressView(value: min(1, max(0, p.fraction))).tint(Theme.accent)
                Text(Self.statsText(p, receivedAt: model.burnProgressReceivedAt, now: context.date))
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if p.usedWrite10Fallback {
                    Text("Drive has no WRITE(12) streaming; using WRITE(10).")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warn)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioGroupSurface(cornerRadius: 12)
    }
}
