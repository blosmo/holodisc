import AppKit
import CoreText
import HoloDiscCore
import Observation
import SwiftUI

// MARK: - Google Fonts Catalog & CoreText Installer

enum FontBrowseCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case display = "Display"
    case sans = "Sans"
    case serif = "Serif"
    case mono = "Mono"
    case system = "System"

    var id: String { rawValue }
}

struct GoogleFontEntry: Identifiable, Hashable, Codable, Sendable {
    let family: String
    let category: String
    let popularity: Int
    let weights: [Int]

    var id: String { family }

    var browseCategory: FontBrowseCategory {
        switch category.lowercased() {
        case "display", "handwriting": .display
        case "serif": .serif
        case "monospace": .mono
        default: .sans
        }
    }
}

struct RecommendedFontEntry: Identifiable, Hashable, Sendable {
    let family: String
    let category: FontBrowseCategory
    let note: String
    let isGoogleFont: Bool

    var id: String { family }
}

/// Manages the live Google Fonts catalog (1,900+ open-source families), on-demand `.ttf`
/// downloads cached in `Application Support/HoloDisc/Fonts/`, and CoreText registration so
/// `CurvedText3D` extrudes any Google Font natively with zero API keys.
@MainActor
@Observable
final class GoogleFontLibrary {
    static let shared = GoogleFontLibrary()

    /// Curated sculptural, high-legibility fonts that carve crisply in 3D BD-R holograms.
    static let recommended: [RecommendedFontEntry] = [
        .init(family: "Syne", category: .display, note: "Sculptural wide", isGoogleFont: true),
        .init(family: "Space Grotesk", category: .sans, note: "Modern geometric", isGoogleFont: true),
        .init(family: "Orbitron", category: .display, note: "Optical sci-fi", isGoogleFont: true),
        .init(family: "Unbounded", category: .display, note: "Bold circular arc", isGoogleFont: true),
        .init(family: "Outfit", category: .sans, note: "Clean geometric", isGoogleFont: true),
        .init(family: "Bricolage Grotesque", category: .sans, note: "Expressive grotesk", isGoogleFont: true),
        .init(family: "Archivo Black", category: .display, note: "Ultra-crisp relief", isGoogleFont: true),
        .init(family: "Bebas Neue", category: .display, note: "Tall rim display", isGoogleFont: true),
        .init(family: "Cinzel", category: .serif, note: "Engraved Roman", isGoogleFont: true),
        .init(family: "Playfair Display", category: .serif, note: "Editorial serif", isGoogleFont: true),
        .init(family: "JetBrains Mono", category: .mono, note: "Technical mono", isGoogleFont: true),
        .init(family: "Helvetica Neue", category: .system, note: "Classic studio", isGoogleFont: false),
        .init(family: "Futura", category: .system, note: "Geometric classic", isGoogleFont: false),
    ]

    private(set) var googleFonts: [GoogleFontEntry] = GoogleFontLibrary.fallbackCatalog
    private(set) var systemFonts: [String] = []
    @ObservationIgnored private var systemFontSet: Set<String> = []
    private(set) var installedGoogleFamilies: Set<String> = []
    private(set) var downloadingFamilies: Set<String> = []
    private(set) var isLoadingCatalog = false
    private(set) var lastError: String?

    @ObservationIgnored private var catalogLoaded = false
    @ObservationIgnored private var registeredCached = false

    private init() {
        systemFonts = NSFontManager.shared.availableFontFamilies.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        systemFontSet = Set(systemFonts)
        registerCachedFonts()
    }

    /// Registers all previously downloaded Google Font `.ttf` files from disk into CoreText.
    func registerCachedFonts() {
        guard !registeredCached else { return }
        registeredCached = true
        let root = Self.fontsDirectory()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var newlyRegistered = false
        for folder in entries {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let metaFile = folder.appending(path: ".family")
            let familyName = (try? String(contentsOf: metaFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else { continue }
            var registeredAny = false
            for file in files where ["ttf", "otf"].contains(file.pathExtension.lowercased()) {
                var cfError: Unmanaged<CFError>?
                if CTFontManagerRegisterFontsForURL(file as CFURL, .process, &cfError) {
                    registeredAny = true
                } else if let err = cfError?.takeRetainedValue(),
                          CFErrorGetCode(err) == CTFontManagerError.alreadyRegistered.rawValue {
                    registeredAny = true
                }
            }
            if registeredAny, let familyName, !familyName.isEmpty {
                installedGoogleFamilies.insert(familyName)
                newlyRegistered = true
            }
        }
        if newlyRegistered {
            CurvedText3D.clearFontCache()
        }
    }

    func isInstalled(_ family: String) -> Bool {
        installedGoogleFamilies.contains(family)
            || systemFontSet.contains(family)
    }

    /// Loads the full Google Fonts directory (cached locally for 7 days, offline fallback always ready).
    func ensureCatalogLoaded() {
        guard !catalogLoaded, !isLoadingCatalog else { return }
        isLoadingCatalog = true
        let cacheURL = Self.catalogCacheURL()

        Task.detached(priority: .utility) { [weak self] in
            // 1. Try fresh disk cache (< 7 days old)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
               let modDate = attrs[.modificationDate] as? Date,
               Date().timeIntervalSince(modDate) < 7 * 86_400,
               let data = try? Data(contentsOf: cacheURL),
               let decoded = try? JSONDecoder().decode([GoogleFontEntry].self, from: data),
               decoded.count > 100 {
                await MainActor.run {
                    self?.googleFonts = decoded
                    self?.catalogLoaded = true
                    self?.isLoadingCatalog = false
                }
                return
            }

            // 2. Fetch live Google Fonts metadata catalog
            guard let url = URL(string: "https://fonts.google.com/metadata/fonts") else {
                await MainActor.run { self?.isLoadingCatalog = false }
                return
            }
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 12
                req.setValue("HoloDisc/2.0", forHTTPHeaderField: "User-Agent")
                let (rawData, response) = try await Self.fontSession.data(for: req)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      rawData.count <= 16 * 1024 * 1024 else {
                    throw URLError(.badServerResponse)
                }
                let parsed = try Self.parseMetadataCatalog(rawData)
                if !parsed.isEmpty {
                    if let encoded = try? JSONEncoder().encode(parsed) {
                        try? FileManager.default.createDirectory(
                            at: cacheURL.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        try? encoded.write(to: cacheURL, options: .atomic)
                    }
                    await MainActor.run {
                        self?.googleFonts = parsed
                        self?.catalogLoaded = true
                        self?.isLoadingCatalog = false
                    }
                    return
                }
            } catch {
                // Keep disk cache or curated fallback silently
            }
            await MainActor.run { self?.isLoadingCatalog = false }
        }
    }

    /// Downloads (if needed) and registers the requested Google Font family with CoreText.
    func ensureFontInstalled(_ family: String) async -> Bool {
        lastError = nil
        if isInstalled(family) { return true }
        guard !downloadingFamilies.contains(family) else { return false }
        downloadingFamilies.insert(family)
        defer { downloadingFamilies.remove(family) }

        let weights = googleFonts.first(where: { $0.family == family })?.weights ?? [400, 700]
        let folder = Self.folderURL(for: family)

        let result: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let ttfURLs = try await Self.resolveTTFURLs(family: family, availableWeights: weights)
                guard !ttfURLs.isEmpty else {
                    throw NSError(
                        domain: "GoogleFontLibrary",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "No downloadable font files found for \(family)."]
                    )
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try family.write(to: folder.appending(path: ".family"), atomically: true, encoding: .utf8)

                var registeredCount = 0
                for (index, remoteURL) in ttfURLs.enumerated() {
                    guard Self.isAllowedFontDownloadURL(remoteURL) else { continue }
                    var req = URLRequest(url: remoteURL)
                    req.timeoutInterval = 15
                    let (fontData, resp) = try await Self.fontSession.data(for: req)
                    guard let http = resp as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode),
                          !fontData.isEmpty,
                          fontData.count <= 16 * 1024 * 1024
                    else { continue }
                    let rawExt = remoteURL.pathExtension.lowercased()
                    let ext = (rawExt == "otf") ? "otf" : "ttf"
                    let localFile = folder.appending(path: "weight-\(index).\(ext)")
                    try fontData.write(to: localFile, options: .atomic)
                    CTFontManagerRegisterFontsForURL(localFile as CFURL, .process, nil)
                    registeredCount += 1
                }
                return .success(registeredCount)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let count) where count > 0:
            installedGoogleFamilies.insert(family)
            CurvedText3D.clearFontCache()
            return true
        case .success:
            lastError = "Could not load \(family)."
            return false
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }

    // MARK: Networking & Parsing

    private nonisolated static func parseMetadataCatalog(_ rawData: Data) throws -> [GoogleFontEntry] {
        // Strip optional XSSI prefix `)]}'\n` if Google returns one.
        var jsonData = rawData
        if let firstBrace = rawData.firstIndex(of: UInt8(ascii: "{")), firstBrace > rawData.startIndex {
            jsonData = rawData[firstBrace...]
        }
        guard let root = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let list = root["familyMetadataList"] as? [[String: Any]] else {
            return []
        }

        var out: [GoogleFontEntry] = []
        out.reserveCapacity(list.count)
        for item in list {
            guard let family = item["family"] as? String, !family.isEmpty else { continue }
            if (item["isNoto"] as? Bool) == true, !family.hasPrefix("Noto Sans"), !family.hasPrefix("Noto Serif") {
                continue
            }
            let category = (item["category"] as? String) ?? "Sans Serif"
            let popularity = (item["popularity"] as? Int) ?? 9999
            var weights: [Int] = []
            if let fontsDict = item["fonts"] as? [String: Any] {
                for key in fontsDict.keys {
                    if let w = Int(key) { weights.append(w) }
                }
            }
            weights.sort()
            if weights.isEmpty { weights = [400] }
            out.append(GoogleFontEntry(family: family, category: category, popularity: popularity, weights: weights))
        }
        out.sort { a, b in
            if a.popularity != b.popularity { return a.popularity < b.popularity }
            return a.family.localizedCaseInsensitiveCompare(b.family) == .orderedAscending
        }
        return out
    }

    private nonisolated static func resolveTTFURLs(family: String, availableWeights: [Int]) async throws -> [URL] {
        // Pick up to 3 representative weights (Light/Regular/Bold/Black) that exist on this family.
        let desired = [400, 700, 800, 900, 600, 500, 300]
        var chosen = desired.filter { availableWeights.contains($0) }.prefix(3).sorted()
        if chosen.isEmpty { chosen = [availableWeights.first ?? 400] }

        let weightSpec = chosen.map(String.init).joined(separator: ";")
        let familyQueries = [
            "\(family):wght@\(weightSpec)",
            family,
        ]

        for familyQuery in familyQueries {
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = "fonts.googleapis.com"
            comps.path = "/css2"
            comps.queryItems = [URLQueryItem(name: "family", value: familyQuery)]
            guard let cssURL = comps.url else { continue }
            var req = URLRequest(url: cssURL)
            req.timeoutInterval = 12
            // Non-WOFF2 user agent instructs Google Fonts CSS2 to serve direct `.ttf` URLs.
            req.setValue("HoloDisc/2.0", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await Self.fontSession.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= 2 * 1024 * 1024,
                  let css = String(data: data, encoding: .utf8) else { continue }

            let urls = extractFontURLs(fromCSS: css)
            if !urls.isEmpty { return urls }
        }
        return []
    }

    private nonisolated static let fontSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        return URLSession(configuration: cfg, delegate: GoogleFontsRedirectGuard.shared, delegateQueue: nil)
    }()

    private nonisolated static func isAllowedFontDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "fonts.gstatic.com" else {
            return false
        }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty || ext == "ttf" || ext == "otf"
    }

    private nonisolated static func extractFontURLs(fromCSS css: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: #"url\((https://[^)\s]+)\)"#) else { return [] }
        let ns = css as NSString
        let matches = regex.matches(in: css, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var result: [URL] = []
        for match in matches where match.numberOfRanges >= 2 {
            let raw = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if seen.insert(raw).inserted,
               let url = URL(string: raw),
               isAllowedFontDownloadURL(url) {
                result.append(url)
            }
        }
        return result
    }

    private nonisolated static func fontsDirectory() -> URL {
        HoloDiscPaths.applicationSupport().appending(path: "Fonts", directoryHint: .isDirectory)
    }

    private nonisolated static func catalogCacheURL() -> URL {
        fontsDirectory().appending(path: "google-fonts-catalog.json")
    }

    private nonisolated static func folderURL(for family: String) -> URL {
        let safe = family.map { ch -> Character in
            (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") ? ch : "_"
        }
        return fontsDirectory().appending(path: String(safe), directoryHint: .isDirectory)
    }

    /// Curated offline fallback catalog so Google Fonts search works immediately even before network finishes.
    private static let fallbackCatalog: [GoogleFontEntry] = [
        .init(family: "Syne", category: "Display", popularity: 1, weights: [400, 600, 700, 800]),
        .init(family: "Space Grotesk", category: "Sans Serif", popularity: 2, weights: [300, 400, 500, 600, 700]),
        .init(family: "Orbitron", category: "Display", popularity: 3, weights: [400, 600, 700, 800, 900]),
        .init(family: "Unbounded", category: "Display", popularity: 4, weights: [400, 600, 700, 800, 900]),
        .init(family: "Outfit", category: "Sans Serif", popularity: 5, weights: [300, 400, 600, 700, 800]),
        .init(family: "Bricolage Grotesque", category: "Sans Serif", popularity: 6, weights: [400, 600, 700, 800]),
        .init(family: "Archivo Black", category: "Display", popularity: 7, weights: [400]),
        .init(family: "Bebas Neue", category: "Display", popularity: 8, weights: [400]),
        .init(family: "Cinzel", category: "Serif", popularity: 9, weights: [400, 600, 700, 800]),
        .init(family: "Playfair Display", category: "Serif", popularity: 10, weights: [400, 600, 700, 800]),
        .init(family: "JetBrains Mono", category: "Monospace", popularity: 11, weights: [400, 600, 700, 800]),
        .init(family: "Inter", category: "Sans Serif", popularity: 12, weights: [300, 400, 600, 700, 800]),
        .init(family: "Montserrat", category: "Sans Serif", popularity: 13, weights: [300, 400, 600, 700, 800]),
        .init(family: "Plus Jakarta Sans", category: "Sans Serif", popularity: 14, weights: [400, 600, 700, 800]),
        .init(family: "DM Sans", category: "Sans Serif", popularity: 15, weights: [400, 500, 700]),
        .init(family: "Sora", category: "Sans Serif", popularity: 16, weights: [400, 600, 700, 800]),
        .init(family: "Audiowide", category: "Display", popularity: 17, weights: [400]),
        .init(family: "Righteous", category: "Display", popularity: 18, weights: [400]),
        .init(family: "Monoton", category: "Display", popularity: 19, weights: [400]),
        .init(family: "Chakra Petch", category: "Sans Serif", popularity: 20, weights: [400, 600, 700]),
        .init(family: "Syncopate", category: "Sans Serif", popularity: 21, weights: [400, 700]),
        .init(family: "Michroma", category: "Sans Serif", popularity: 22, weights: [400]),
        .init(family: "Space Mono", category: "Monospace", popularity: 23, weights: [400, 700]),
        .init(family: "IBM Plex Mono", category: "Monospace", popularity: 24, weights: [400, 600, 700]),
        .init(family: "Cormorant Garamond", category: "Serif", popularity: 25, weights: [400, 600, 700]),
        .init(family: "Fraunces", category: "Serif", popularity: 26, weights: [400, 600, 700, 800]),
        .init(family: "Instrument Serif", category: "Serif", popularity: 27, weights: [400]),
        .init(family: "Silkscreen", category: "Display", popularity: 28, weights: [400, 700]),
        .init(family: "Press Start 2P", category: "Display", popularity: 29, weights: [400]),
        .init(family: "Rubik Mono One", category: "Display", popularity: 30, weights: [400]),
    ]
}

// MARK: - Searchable Font Picker Control (Recommended + Google Fonts + System Fonts)

struct FontPickerPopoverButton: View {
    @Binding var selection: String
    @State private var library = GoogleFontLibrary.shared
    @State private var showingPopover = false

    private var isDownloadingCurrent: Bool {
        library.downloadingFamilies.contains(selection)
    }

    var body: some View {
        Button {
            library.ensureCatalogLoaded()
            showingPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(selection)
                    .font(library.isInstalled(selection) ? .custom(selection, size: 12) : Theme.label)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if isDownloadingCurrent {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
            .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingPopover, arrowEdge: .leading) {
            FontPickerPopoverContent(
                selection: $selection,
                library: library,
                dismiss: { showingPopover = false }
            )
        }
    }
}

private struct FontPickerPopoverContent: View {
    @Binding var selection: String
    @Bindable var library: GoogleFontLibrary
    let dismiss: () -> Void

    @State private var query = ""
    @State private var category: FontBrowseCategory = .all
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredRecommended: [RecommendedFontEntry] {
        GoogleFontLibrary.recommended.filter { item in
            let matchesCat = category == .all || item.category == category
            let matchesQuery = trimmedQuery.isEmpty
                || item.family.localizedCaseInsensitiveContains(trimmedQuery)
                || item.note.localizedCaseInsensitiveContains(trimmedQuery)
            return matchesCat && matchesQuery
        }
    }

    private var recommendedSet: Set<String> {
        Set(GoogleFontLibrary.recommended.map(\.family))
    }

    private var filteredGoogleFonts: [GoogleFontEntry] {
        guard category != .system else { return [] }
        let base = library.googleFonts.filter { entry in
            if trimmedQuery.isEmpty && category == .all && recommendedSet.contains(entry.family) {
                return false
            }
            let matchesCat = category == .all || entry.browseCategory == category
            let matchesQuery = trimmedQuery.isEmpty
                || entry.family.localizedCaseInsensitiveContains(trimmedQuery)
            return matchesCat && matchesQuery
        }
        // Cap unfiltered list to top 250 popular fonts for instant feel; full 1,900+ catalog is searchable!
        return trimmedQuery.isEmpty ? Array(base.prefix(250)) : Array(base.prefix(200))
    }

    private var filteredSystemFonts: [String] {
        guard category == .all || category == .system else { return [] }
        let base = library.systemFonts.filter { family in
            if trimmedQuery.isEmpty && category == .all && recommendedSet.contains(family) {
                return false
            }
            return trimmedQuery.isEmpty || family.localizedCaseInsensitiveContains(trimmedQuery)
        }
        return trimmedQuery.isEmpty ? base : Array(base.prefix(120))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search header
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search \(library.googleFonts.count.formatted())+ Google & system fonts…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.75)
            )
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Category filter pills
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(FontBrowseCategory.allCases) { cat in
                        Button {
                            category = cat
                        } label: {
                            Text(cat.rawValue)
                                .font(.system(size: 11, weight: category == cat ? .semibold : .medium))
                                .foregroundStyle(category == cat ? Color.white : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    category == cat ? Theme.accent : Theme.surfaceElevated,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            .padding(.bottom, 8)

            Divider()

            // Font list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !filteredRecommended.isEmpty {
                        sectionHeader("Recommended")
                        ForEach(filteredRecommended) { rec in
                            FontRowButton(
                                family: rec.family,
                                subtitle: rec.note,
                                selected: selection == rec.family,
                                installed: library.isInstalled(rec.family),
                                downloading: library.downloadingFamilies.contains(rec.family),
                                isGoogleFont: rec.isGoogleFont
                            ) {
                                pickFont(rec.family, isGoogleFont: rec.isGoogleFont)
                            }
                        }
                    }

                    if !filteredGoogleFonts.isEmpty {
                        sectionHeader(trimmedQuery.isEmpty ? "Google Fonts" : "Google Fonts (\(filteredGoogleFonts.count))")
                        ForEach(filteredGoogleFonts) { font in
                            FontRowButton(
                                family: font.family,
                                subtitle: font.category,
                                selected: selection == font.family,
                                installed: library.isInstalled(font.family),
                                downloading: library.downloadingFamilies.contains(font.family),
                                isGoogleFont: true
                            ) {
                                pickFont(font.family, isGoogleFont: true)
                            }
                        }
                    }

                    if !filteredSystemFonts.isEmpty {
                        sectionHeader("System Fonts")
                        ForEach(filteredSystemFonts, id: \.self) { family in
                            FontRowButton(
                                family: family,
                                subtitle: nil,
                                selected: selection == family,
                                installed: true,
                                downloading: false,
                                isGoogleFont: false
                            ) {
                                pickFont(family, isGoogleFont: false)
                            }
                        }
                    }

                    if filteredRecommended.isEmpty && filteredGoogleFonts.isEmpty && filteredSystemFonts.isEmpty {
                        Text("No fonts matching “\(trimmedQuery)”")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    }
                }
                .padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let error = library.lastError {
                Divider()
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warn)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
        .frame(width: 300, height: 390)
        .onAppear {
            library.ensureCatalogLoaded()
            searchFocused = true
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 3)
    }

    private func pickFont(_ family: String, isGoogleFont: Bool) {
        if !isGoogleFont || library.isInstalled(family) {
            selection = family
            dismiss()
            return
        }
        Task {
            if await library.ensureFontInstalled(family) {
                selection = family
                dismiss()
            }
        }
    }
}

private struct FontRowButton: View {
    let family: String
    let subtitle: String?
    let selected: Bool
    let installed: Bool
    let downloading: Bool
    let isGoogleFont: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(family)
                        .font(installed ? .custom(family, size: 13) : .system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if downloading {
                    ProgressView()
                        .controlSize(.mini)
                } else if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                } else if isGoogleFont && !installed {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(hovered ? .secondary : Theme.textFaint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Theme.accent.opacity(0.16) : (hovered ? Theme.surfaceHover : .clear),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private final class GoogleFontsRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = GoogleFontsRedirectGuard()
    private static let allowedHosts: Set<String> = [
        "fonts.google.com",
        "fonts.googleapis.com",
        "fonts.gstatic.com",
    ]

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url,
           url.scheme?.lowercased() == "https",
           let host = url.host?.lowercased(),
           Self.allowedHosts.contains(host) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}
