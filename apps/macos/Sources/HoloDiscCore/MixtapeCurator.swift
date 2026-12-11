import Foundation

/// Disc-root crate folders for a mixtape.
public enum MixtapeCrate: String, Sendable, Codable, CaseIterable, Identifiable {
    case audio = "Audio", video = "Video", images = "Images", threeD = "3D", extras = "Extras"

    public var id: String { rawValue }
    public var folder: String { rawValue }
    public var symbol: String {
        switch self {
        case .audio: "waveform"
        case .video: "film"
        case .images: "photo.on.rectangle"
        case .threeD: "cube"
        case .extras: "shippingbox"
        }
    }

    public static func named(_ raw: String) -> MixtapeCrate? {
        let key = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        return allCases.first { key.contains($0.rawValue.lowercased()) }
            ?? (key.contains("music") || key.contains("track") ? .audio : nil)
            ?? (key.contains("image") || key.contains("art") || key.contains("cover") ? .images : nil)
            ?? (key.contains("model") || key.contains("sculpt") ? .threeD : nil)
    }
}

/// Structured ChatGPT reply that the Mixtape mode applies to the disc.
public struct MixtapeBlueprint: Codable, Sendable, Hashable {
    public struct Animation: Codable, Sendable, Hashable {
        public var preset: String
        public var frameCount: Int

        public init(preset: String = "Spin", frameCount: Int = 4) {
            self.preset = preset
            self.frameCount = frameCount
        }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer().decode(String.self) {
                preset = single
                frameCount = 4
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            preset = (try? c.decode(String.self, forKey: .preset)) ?? "Spin"
            frameCount = (try? c.decode(Int.self, forKey: .frameCount)) ?? 4
        }

        public var motion: MotionPreset { MotionPreset.named(preset) ?? .spin }
        public var frames: Int { min(DiscAnimation.frameRange.upperBound, max(DiscAnimation.frameRange.lowerBound, frameCount)) }
    }

    public struct CrateItem: Codable, Sendable, Hashable, Identifiable {
        public var title: String
        public var detail: String
        public var id: String { title + "|" + detail }

        public init(title: String, detail: String = "") {
            self.title = title
            self.detail = detail
        }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer().decode(String.self) {
                title = single
                detail = ""
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
        }
    }

    public struct Crate: Codable, Sendable, Hashable, Identifiable {
        public var folder: String
        public var items: [CrateItem]
        public var id: String { folder }
        public var crate: MixtapeCrate? { MixtapeCrate.named(folder) }

        public init(folder: String, items: [CrateItem]) {
            self.folder = folder
            self.items = items
        }
    }

    public var volumeName: String
    public var subtitle: String
    public var hero3DPrompt: String
    public var centerShapeFallback: String
    public var topArcText: String
    public var bottomArcText: String
    public var recommendedAnimation: Animation
    public var linerNotesMarkdown: String
    public var tracklistText: String
    public var mediaCrates: [Crate]

    enum CodingKeys: String, CodingKey {
        case volumeName, subtitle, hero3DPrompt, centerShapeFallback, topArcText, bottomArcText, recommendedAnimation
        case linerNotesMarkdown, tracklistText, mediaCrates
    }

    public init(volumeName: String, subtitle: String = "", hero3DPrompt: String = "", centerShapeFallback: String = "Star",
                topArcText: String = "", bottomArcText: String = "", recommendedAnimation: Animation = Animation(),
                linerNotesMarkdown: String = "", tracklistText: String = "", mediaCrates: [Crate] = []) {
        self.volumeName = MixtapeCurator.isoSafeVolumeName(volumeName)
        self.subtitle = subtitle
        self.hero3DPrompt = hero3DPrompt
        self.centerShapeFallback = centerShapeFallback
        self.topArcText = topArcText
        self.bottomArcText = bottomArcText
        self.recommendedAnimation = recommendedAnimation
        self.linerNotesMarkdown = linerNotesMarkdown
        self.tracklistText = tracklistText
        self.mediaCrates = mediaCrates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String { (try? c.decode(String.self, forKey: key)) ?? "" }
        volumeName = MixtapeCurator.isoSafeVolumeName(try c.decode(String.self, forKey: .volumeName))
        subtitle = string(.subtitle)
        hero3DPrompt = string(.hero3DPrompt)
        centerShapeFallback = string(.centerShapeFallback).isEmpty ? "Star" : string(.centerShapeFallback)
        topArcText = string(.topArcText)
        bottomArcText = string(.bottomArcText)
        recommendedAnimation = (try? c.decode(Animation.self, forKey: .recommendedAnimation)) ?? Animation()
        linerNotesMarkdown = string(.linerNotesMarkdown)
        tracklistText = (try? c.decode(String.self, forKey: .tracklistText))
            ?? ((try? c.decode([String].self, forKey: .tracklistText))?.joined(separator: "\n") ?? "")
        if let crates = try? c.decode([Crate].self, forKey: .mediaCrates) {
            mediaCrates = crates
        } else if let map = try? c.decode([String: [CrateItem]].self, forKey: .mediaCrates) {
            mediaCrates = map.sorted { $0.key < $1.key }.map { Crate(folder: $0.key, items: $0.value) }
        } else {
            mediaCrates = []
        }
    }

    public var centerShape: ParametricShape { ParametricShape.named(centerShapeFallback) ?? .star }
}

public enum MixtapeCurator {
    public static let starterThemes = [
        "90s Tokyo late-night drive mixtape — chrome koi sculpture, nostalgic synth tracks, glitch video loops",
        "Summer rooftop disco — mirror-ball heart, Italo house, VHS sunset clips",
        "Rainy-day lo-fi study tape — ceramic crescent moon, jazzy beats, window rain loops",
        "Y2K cyber rave — liquid chrome lightning bolt, breakbeats, CRT visualizers",
        "Desert road-trip folk — carved crystal, slide guitar, super-8 highways",
    ]

    public static let instructions = """
    You are HoloDisc's mixtape curator. HoloDisc burns a Blu-ray (BD-R) whose label-side data band is a \
    diffractive 3-D hologram (curved rim text and a centerpiece model), and whose file system holds the \
    mixtape's real media in /Audio, /Video, /Images, /3D and /Extras.
    Reply with ONE JSON object only — no prose, no code fences — with exactly these keys:
    {
      "volumeName": "ISO-9660 label, A–Z 0–9 and _ only, ≤ 24 chars, e.g. TOKYO_DRIVE_98",
      "subtitle": "one evocative line",
      "hero3DPrompt": "Meshy text-to-3D prompt for a single sculptural centerpiece object, no background",
      "centerShapeFallback": "one of Star, Heart, Crescent, Saturn, Crystal, Torus, Lightning Bolt, Seal Ring",
      "topArcText": "≤ 24 chars for the curved top rim",
      "bottomArcText": "≤ 24 chars for the curved bottom rim",
      "recommendedAnimation": { "preset": "Spin | Pulse | Wave | Flip", "frameCount": 2–8 },
      "linerNotesMarkdown": "LINER_NOTES.md body in Markdown (title, mood, how to tilt the disc under a flashlight)",
      "tracklistText": "TRACKLIST.txt body, one numbered track per line: 01. Artist — Title (mood)",
      "mediaCrates": [ { "folder": "Audio|Video|Images|3D|Extras", "items": [ { "title": "…", "detail": "…" } ] } ]
    }
    Suggest real-feeling track vibes (not copyrighted lyrics), visualizer / music-video prompts, cover-art \
    concepts and 3-D collectible ideas. Keep text short and printable.
    """

    /// A–Z, 0–9 and _ only, ≤ 32 characters (ISO-9660 d-characters).
    public static func isoSafeVolumeName(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .init(identifier: "en_US"))
            .uppercased()
        var out = ""
        var lastUnderscore = false
        for scalar in folded.unicodeScalars {
            if ("A"..."Z").contains(Character(scalar)) || ("0"..."9").contains(Character(scalar)) {
                out.unicodeScalars.append(scalar)
                lastUnderscore = false
            } else if !lastUnderscore && !out.isEmpty {
                out.append("_")
                lastUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        let trimmed = String(out.prefix(32))
        return trimmed.isEmpty ? "HOLODISC_MIXTAPE" : trimmed
    }

    /// Extract and decode the JSON object from a model reply (tolerates code fences / prose).
    public static func parse(_ reply: String) throws -> MixtapeBlueprint {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end else {
            throw ChatGPTPlanError.interrupted
        }
        let json = Data(reply[start...end].utf8)
        do {
            return try JSONDecoder().decode(MixtapeBlueprint.self, from: json)
        } catch {
            throw ChatGPTPlanError.interrupted
        }
    }

    /// Ask ChatGPT for a blueprint (streamed; `onDelta` receives text as it arrives).
    public static func curate(prompt: String, client: ChatGPTPlanClient,
                              onDelta: @Sendable (String) async -> Void = { _ in }) async throws -> MixtapeBlueprint {
        let model = try await client.model()
        let reply = try await client.reply(to: [.init(role: "user", content: prompt)], model: model,
                                           instructions: instructions, onDelta: onDelta)
        return try parse(reply)
    }

    /// Ask a connected subscription agent (Codex, Antigravity, or Claude) for a mixtape blueprint.
    public static func curate(prompt: String, provider: AgentSubscriptionProvider,
                              subscriptions: AgentSubscriptionManager) async throws -> MixtapeBlueprint {
        let fullPrompt = "\(instructions)\n\nMixtape theme:\n\(prompt)"
        let reply = try await subscriptions.runPrompt(
            provider: provider,
            prompt: fullPrompt,
            timeoutSeconds: 90
        )
        return try parse(reply)
    }

    /// Write LINER_NOTES.md and TRACKLIST.txt for the disc root.
    public static func writeDocuments(_ blueprint: MixtapeBlueprint, into directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let notes = directory.appending(path: "LINER_NOTES.md")
        let tracks = directory.appending(path: "TRACKLIST.txt")
        let header = "# \(blueprint.volumeName)\n\n" + (blueprint.subtitle.isEmpty ? "" : "_\(blueprint.subtitle)_\n\n")
        let body = blueprint.linerNotesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        try (body.hasPrefix("#") ? body + "\n" : header + body + "\n").write(to: notes, atomically: true, encoding: .utf8)
        try (blueprint.tracklistText.trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
            .write(to: tracks, atomically: true, encoding: .utf8)
        return [notes, tracks]
    }
}
