import AppKit
import CoreImage
import Observation
import SwiftUI

/// Real-BD-R photorealistic app icons bundled with HoloDisc.
/// `catScan` (04) is the default bundle icon; users can switch live in Settings (⌘,).
enum HoloDiscAppIcon: String, CaseIterable, Identifiable, Codable, Sendable {
    #if HOLODISC_NIGHTLY
    case nightly
    #endif
    case catScan = "cat-scan"
    case sculptedCharms = "sculpted-charms"
    case cosmicSaturn = "cosmic-saturn"
    case luminousSparkles = "luminous-sparkles"

    var id: String { rawValue }

    var label: String {
        switch self {
        #if HOLODISC_NIGHTLY
        case .nightly: "HoloDisc Nightly"
        #endif
        case .catScan: "Obsidian Cat"
        case .sculptedCharms: "Rose Charms"
        case .cosmicSaturn: "Cobalt Saturn"
        case .luminousSparkles: "Silver Sparkles"
        }
    }

    var fileName: String { "\(rawValue).png" }

    /// Resolves the PNG from either the packaged `.app` bundle (`Contents/Resources/AppIcons`)
    /// or SwiftPM's `Bundle.module` (`AppIcons`) during development builds.
    func imageURL() -> URL? {
        if let appRes = Bundle.main.resourceURL?.appending(path: "AppIcons/\(fileName)"),
           FileManager.default.fileExists(atPath: appRes.path) {
            return appRes
        }
        if let modURL = Bundle.module.url(forResource: rawValue, withExtension: "png", subdirectory: "AppIcons") {
            return modURL
        }
        if let directURL = Bundle.main.url(forResource: rawValue, withExtension: "png", subdirectory: "AppIcons") {
            return directURL
        }
        return nil
    }

    func nsImage() -> NSImage? {
        guard let url = imageURL() else { return nil }
        return NSImage(contentsOf: url)
    }
}

@MainActor
@Observable
final class AppIconManager {
    static let shared = AppIconManager()
    private static let defaultsKey = "HoloDisc.selectedAppIcon.v1"

    private(set) var selected: HoloDiscAppIcon
    @ObservationIgnored private var thumbnailCache: [HoloDiscAppIcon: NSImage] = [:]
    @ObservationIgnored private var previewCache: [String: NSImage] = [:]
    @ObservationIgnored private var dockIconCache: [HoloDiscAppIcon: NSImage] = [:]
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.defaultsKey),
           let saved = HoloDiscAppIcon(rawValue: raw) {
            selected = saved
        } else {
            #if HOLODISC_NIGHTLY
            selected = .nightly
            #else
            selected = .catScan
            #endif
        }
    }

    func select(_ icon: HoloDiscAppIcon) {
        selected = icon
        UserDefaults.standard.set(icon.rawValue, forKey: Self.defaultsKey)
        HapticManager.shared.detent()
        applyCurrentIcon()
        BurnLiveActivityController.shared.invalidateDockIconCache()
    }

    func applyCurrentIcon() {
        #if HOLODISC_NIGHTLY
        if selected == .nightly, Bundle.main.bundleURL.pathExtension == "app" {
            NSApp.applicationIconImage = nil
            return
        }
        #endif
        // When the default Icon Composer icon is active and bundled in a real .app with Assets.car,
        // nil lets macOS render the native Liquid Glass Icon Composer asset at exact system scale.
        if selected == .catScan,
           Bundle.main.bundleURL.pathExtension == "app",
           let res = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: res.appending(path: "Assets.car").path) {
            NSApp.applicationIconImage = nil
            return
        }
        guard let image = dockIconImage(for: selected) else { return }
        NSApp.applicationIconImage = image
    }

    /// Full-bleed square artwork for crisp in-app previews (Settings, About, Onboarding).
    func image(for icon: HoloDiscAppIcon) -> NSImage? {
        if let cached = thumbnailCache[icon] { return cached }
        guard let loaded = icon.nsImage() else { return nil }
        thumbnailCache[icon] = loaded
        return loaded
    }

    /// Lanczos pre-filtered preview bitmap sized cleanly for 2x Retina display at `pointSize`,
    /// eliminating thin-ring moiré aliasing when scaling 1024px disc artwork down to 56–76 pt UI tiles.
    func previewImage(for icon: HoloDiscAppIcon, pointSize: CGFloat) -> NSImage? {
        let px = max(32, Int((pointSize * 2.0).rounded()))
        let key = "\(icon.rawValue)-\(px)"
        if let cached = previewCache[key] { return cached }
        guard let source = image(for: icon),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let down = Self.lanczosResize(cg, toPixels: px) else {
            return image(for: icon)
        }
        let img = NSImage(cgImage: down, size: NSSize(width: pointSize, height: pointSize))
        previewCache[key] = img
        return img
    }

    private static func lanczosResize(_ cg: CGImage, toPixels px: Int) -> CGImage? {
        guard cg.width > 0 else { return nil }
        let ci = CIImage(cgImage: cg)
        let scale = Double(px) / Double(cg.width)
        let scaled = ci.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale,
            kCIInputAspectRatioKey: 1.0,
        ])
        return ciContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: px, height: px))
    }

    /// Apple macOS HIG-compliant Dock icon: multi-resolution (1024/512/256/128/64 px) Lanczos
    /// pre-filtered reps of the 824×824 continuous squircle centered with 100 px padding on a
    /// 1024×1024 transparent canvas so Dock rendering stays razor-smooth at every size.
    func dockIconImage(for icon: HoloDiscAppIcon) -> NSImage? {
        if let cached = dockIconCache[icon] { return cached }
        guard let source = image(for: icon) else { return nil }

        let canvasSize = NSSize(width: 1024, height: 1024)
        let squircleRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        let continuousSquircle = RoundedRectangle(cornerRadius: 185.4, style: .continuous)
            .path(in: squircleRect)
            .cgPath

        let master = NSImage(size: canvasSize, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            // Cast drop shadow directly from the clipped full-bleed squircle via a transparency
            // layer so no opaque backing shape can ever peek out at the corners.
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -14),
                blur: 24,
                color: NSColor.black.withAlphaComponent(0.28).cgColor
            )
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            ctx.saveGState()
            ctx.addPath(continuousSquircle)
            ctx.clip()
            source.draw(
                in: squircleRect,
                from: NSRect(origin: .zero, size: source.size),
                operation: .sourceOver,
                fraction: 1.0
            )
            // Subtle inner glass rim specular matching macOS Tahoe app icons
            ctx.addPath(continuousSquircle)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(3.0)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
            return true
        }

        let multiRep = NSImage(size: NSSize(width: 512, height: 512))
        if let masterCG = master.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            for px in [1024, 512, 256, 128, 64] {
                if let resized = (px == 1024 ? masterCG : Self.lanczosResize(masterCG, toPixels: px)) {
                    let rep = NSBitmapImageRep(cgImage: resized)
                    rep.size = NSSize(width: CGFloat(px) / 2.0, height: CGFloat(px) / 2.0)
                    multiRep.addRepresentation(rep)
                }
            }
        }
        let result = multiRep.representations.isEmpty ? master : multiRep
        result.size = NSSize(width: 512, height: 512)
        dockIconCache[icon] = result
        return result
    }
}

// MARK: - App Appearance (System / Light / Dark)

enum HoloDiscAppearance: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
@Observable
final class AppearanceManager {
    static let shared = AppearanceManager()
    private static let defaultsKey = "HoloDisc.appearance.v1"

    var selected: HoloDiscAppearance {
        didSet {
            UserDefaults.standard.set(selected.rawValue, forKey: Self.defaultsKey)
            applyCurrentAppearance()
        }
    }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.defaultsKey),
           let saved = HoloDiscAppearance(rawValue: raw) {
            selected = saved
        } else {
            selected = .dark
        }
    }

    func applyCurrentAppearance() {
        let appearance = selected.nsAppearance
        NSApp.appearance = appearance
        for window in NSApp.windows {
            window.appearance = appearance
        }
    }
}

// MARK: - Settings Appearance & App Icon Switcher

struct AppIconPickerSection: View {
    @Bindable var manager: AppIconManager = .shared
    @Bindable var appearance: AppearanceManager = .shared
    @Bindable var haptics: HapticManager = .shared
    @Bindable var burnMonitor: BurnLiveActivityController = .shared

    var body: some View {
        Section("Theme") {
            LabeledContent("Appearance") {
                Picker("Appearance", selection: $appearance.selected) {
                    ForEach(HoloDiscAppearance.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
        }

        Section("App Icon") {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 90), spacing: 10), count: 4),
                spacing: 10
            ) {
                ForEach(HoloDiscAppIcon.allCases) { icon in
                    AppIconOptionTile(
                        icon: icon,
                        image: manager.previewImage(for: icon, pointSize: 68),
                        isSelected: manager.selected == icon
                    ) {
                        manager.select(icon)
                    }
                }
            }
            .padding(.vertical, 4)
        }

        Section("Interaction") {
            Toggle("Trackpad Haptic Feedback", isOn: $haptics.isEnabled)
                .onChange(of: haptics.isEnabled) { _, enabled in
                    if enabled { haptics.detent() }
                }
        }

        Section("Burn Status & Notifications") {
            Toggle("Live Burn Activity", isOn: $burnMonitor.liveActivityEnabled)
            Toggle("Burn Completion Notifications", isOn: $burnMonitor.notificationsEnabled)
        }
    }
}

private struct AppIconOptionTile: View {
    let icon: HoloDiscAppIcon
    let image: NSImage?
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    if let image {
                        let squircle = RoundedRectangle(cornerRadius: 15.3, style: .continuous)
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 68, height: 68)
                            .clipShape(squircle)
                            .overlay(squircle.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.26), radius: 5, y: 2)
                    } else {
                        RoundedRectangle(cornerRadius: 15.3, style: .continuous)
                            .fill(Theme.surfaceElevated)
                            .frame(width: 68, height: 68)
                    }

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white, Theme.accent)
                            .offset(x: 3, y: 3)
                    }
                }

                Text(icon.label)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                isSelected
                    ? Theme.accent.opacity(0.14)
                    : (hovered ? Theme.surfaceSubtle : .clear),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Theme.accent.opacity(0.65) : .clear, lineWidth: 1.25)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Use \(icon.label) as the HoloDisc app icon")
    }
}
