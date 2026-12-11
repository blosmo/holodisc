import Foundation

// MARK: - Reviewer Kinds & Structured Verdicts

public enum ReviewDecision: String, Codable, Sendable, Hashable {
    case go = "GO"
    case conditional = "CONDITIONAL"
    case noGo = "NO-GO"

    public var label: String { rawValue }
}

public enum ReviewAgentKind: Codable, Sendable, Hashable, Identifiable {
    case subscription(AgentSubscriptionProvider)
    case chatGPT
    case gemini

    public var id: String {
        switch self {
        case .subscription(let p): "sub:\(p.rawValue)"
        case .chatGPT: "api:chatgpt"
        case .gemini: "api:gemini"
        }
    }

    public var displayName: String {
        switch self {
        case .subscription(let p): p.displayName
        case .chatGPT: "ChatGPT"
        case .gemini: "Gemini"
        }
    }

    public var symbol: String {
        switch self {
        case .subscription(let p): p.symbol
        case .chatGPT: "bubble.left.and.bubble.right"
        case .gemini: "sparkles"
        }
    }

    /// Full ordered list (retained for backward compatibility with tests and persisted verdicts).
    public static var allOrdered: [ReviewAgentKind] {
        [
            .subscription(.antigravity),
            .subscription(.codex),
            .subscription(.claude),
            .chatGPT,
            .gemini,
        ]
    }

    /// Unified user-facing reviewer list (Codex covers both Codex CLI and ChatGPT sign-in).
    public static var uiOrdered: [ReviewAgentKind] {
        [
            .subscription(.antigravity),
            .subscription(.codex),
            .subscription(.claude),
            .gemini,
        ]
    }
}

public struct AgentReviewVerdict: Codable, Sendable, Equatable, Identifiable {
    public var id: String { reviewer.id }
    public var reviewer: ReviewAgentKind
    public var modelUsed: String?
    public var decision: ReviewDecision
    public var score: Double
    public var summary: String
    public var strengths: [String]
    public var blockers: [String]
    public var improvements: [String]
    public var suggestedDesignPrompt: String?
    public var elapsedSeconds: Double
    public var rawResponse: String

    public init(
        reviewer: ReviewAgentKind,
        modelUsed: String? = nil,
        decision: ReviewDecision,
        score: Double,
        summary: String,
        strengths: [String] = [],
        blockers: [String] = [],
        improvements: [String] = [],
        suggestedDesignPrompt: String? = nil,
        elapsedSeconds: Double = 0,
        rawResponse: String = ""
    ) {
        self.reviewer = reviewer
        self.modelUsed = modelUsed
        self.decision = decision
        self.score = min(10.0, max(0.0, score))
        self.summary = summary
        self.strengths = strengths
        self.blockers = blockers
        self.improvements = improvements
        self.suggestedDesignPrompt = suggestedDesignPrompt
        self.elapsedSeconds = elapsedSeconds
        self.rawResponse = rawResponse
    }
}

public struct CouncilConsensus: Sendable, Equatable {
    public var decision: ReviewDecision
    public var averageScore: Double
    public var goCount: Int
    public var conditionalCount: Int
    public var noGoCount: Int
    public var totalCount: Int
    public var mergedBlockers: [String]
    public var mergedImprovements: [String]
    public var suggestedFixPrompt: String?

    public var agreementText: String {
        guard totalCount > 0 else { return "No reviews" }
        if goCount == totalCount { return "\(goCount)/\(totalCount) GO" }
        if noGoCount > 0 { return "\(noGoCount)/\(totalCount) NO-GO" }
        return "\(goCount)/\(totalCount) GO · \(conditionalCount) Conditional"
    }

    public static func synthesize(from verdicts: [AgentReviewVerdict]) -> CouncilConsensus {
        guard !verdicts.isEmpty else {
            return CouncilConsensus(
                decision: .conditional,
                averageScore: 0,
                goCount: 0,
                conditionalCount: 0,
                noGoCount: 0,
                totalCount: 0,
                mergedBlockers: [],
                mergedImprovements: [],
                suggestedFixPrompt: nil
            )
        }
        let goCount = verdicts.filter { $0.decision == .go }.count
        let condCount = verdicts.filter { $0.decision == .conditional }.count
        let noGoCount = verdicts.filter { $0.decision == .noGo }.count
        let avg = verdicts.map(\.score).reduce(0, +) / Double(verdicts.count)

        let overall: ReviewDecision
        if noGoCount > 0 || avg < 6.8 {
            overall = .noGo
        } else if condCount > 0 || avg < 7.8 {
            overall = .conditional
        } else {
            overall = .go
        }

        let blockers = deduplicate(verdicts.flatMap(\.blockers))
        let improvements = deduplicate(verdicts.flatMap(\.improvements))

        let fixPrompt: String?
        if !blockers.isEmpty || !improvements.isEmpty {
            var lines: [String] = ["Apply the following HoloDisc multi-agent review fixes while preserving the core design:"]
            for b in blockers.prefix(4) { lines.append("- Fix blocker: \(b)") }
            for imp in improvements.prefix(3) { lines.append("- Improve: \(imp)") }
            fixPrompt = lines.joined(separator: "\n")
        } else if let direct = verdicts.compactMap(\.suggestedDesignPrompt).first(where: { !$0.isEmpty }) {
            fixPrompt = direct
        } else {
            fixPrompt = nil
        }

        return CouncilConsensus(
            decision: overall,
            averageScore: (avg * 10).rounded() / 10,
            goCount: goCount,
            conditionalCount: condCount,
            noGoCount: noGoCount,
            totalCount: verdicts.count,
            mergedBlockers: blockers,
            mergedImprovements: improvements,
            suggestedFixPrompt: fixPrompt
        )
    }

    private static func deduplicate(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted { out.append(trimmed) }
        }
        return out
    }
}

// MARK: - Review Prompt & Schema

public enum HologramReviewPrompt {
    public static let jsonSchema: String = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["decision", "score", "summary", "strengths", "blockers", "improvements", "suggestedDesignPrompt"],
      "properties": {
        "decision": { "type": "string", "enum": ["GO", "CONDITIONAL", "NO-GO"] },
        "score": { "type": "number", "minimum": 0, "maximum": 10 },
        "summary": { "type": "string" },
        "strengths": { "type": "array", "items": { "type": "string" } },
        "blockers": { "type": "array", "items": { "type": "string" } },
        "improvements": { "type": "array", "items": { "type": "string" } },
        "suggestedDesignPrompt": { "type": "string" }
      }
    }
    """

    public static func buildPrompt(
        pack: HologramReviewPack,
        focusNote: String = "",
        includeFilePaths: Bool
    ) -> String {
        let trimmedFocus = focusNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let filesBlock: String
        if includeFilePaths {
            filesBlock = """
            Inspect BOTH rendered optical preview PNG files before scoring:
            1. Multi-angle optical diffraction sweep: \(pack.opticalMultiAngleURL.path)
            2. Stereo red-cyan anaglyph + Z-depth elevation map: \(pack.anaglyphDepthURL.path)
            """
        } else {
            filesBlock = "Inspect both attached optical preview images (multi-angle diffraction sweep and stereo anaglyph + Z-depth map) before scoring."
        }
        let focusBlock = trimmedFocus.isEmpty ? "" : "\nUser review focus: \(trimmedFocus)\n"

        return """
        You are an optical hologram and 3D Blu-ray (BD-R) pre-burn reviewer for HoloDisc.
        BD-R discs are write-once, so be strict, visual, and honest.

        \(filesBlock)
        \(focusBlock)
        Disc telemetry (JSON):
        \(pack.metrics.jsonString())

        Evaluate:
        1. Visual legibility and silhouette clarity across the multi-angle diffraction views.
        2. Hub (24 mm inner hole) and outer rim (58 mm) clearance — flag any clipped or bleeding geometry.
        3. Stereo depth layering, dark-field breathing room, and binocular fusion (flag detached single-eye rivalry or state crosstalk).
        4. Composition balance and text readability.

        Respond with ONLY ONE raw JSON object matching this exact schema (no Markdown fences, no prose outside JSON):
        {
          "decision": "GO" | "CONDITIONAL" | "NO-GO",
          "score": 0.0..10.0,
          "summary": "1-2 concise sentences.",
          "strengths": ["short bullet"],
          "blockers": ["short burn-blocking defect, empty if GO"],
          "improvements": ["short non-blocking polish idea"],
          "suggestedDesignPrompt": "One concrete AI Designer edit instruction to fix the top issues, or empty string if GO."
        }
        """
    }
}

// MARK: - Parallel Multi-Agent Reviewer

public struct MultiAgentReviewer: Sendable {
    public let subscriptions: AgentSubscriptionManager
    public let chatGPT: ChatGPTPlanClient?
    public let geminiAPIKey: (@Sendable () async throws -> String)?
    public let geminiModel: String
    public let session: URLSession

    public init(
        subscriptions: AgentSubscriptionManager = AgentSubscriptionManager(),
        chatGPT: ChatGPTPlanClient? = nil,
        geminiAPIKey: (@Sendable () async throws -> String)? = { try GeminiCredentialStore.shared.key() },
        geminiModel: String = DiscDesignAgentClient.defaultGeminiModel,
        session: URLSession = ChatGPTNoRedirect.session
    ) {
        self.subscriptions = subscriptions
        self.chatGPT = chatGPT
        self.geminiAPIKey = geminiAPIKey
        self.geminiModel = geminiModel
        self.session = session
    }

    public func review(
        pack: HologramReviewPack,
        reviewers: [ReviewAgentKind],
        focusNote: String = "",
        onResult: @escaping @Sendable (ReviewAgentKind, Result<AgentReviewVerdict, Error>) async -> Void = { _, _ in }
    ) async -> [ReviewAgentKind: Result<AgentReviewVerdict, Error>] {
        await withTaskGroup(of: (ReviewAgentKind, Result<AgentReviewVerdict, Error>).self) { group in
            for reviewer in reviewers {
                group.addTask {
                    let result: Result<AgentReviewVerdict, Error>
                    do {
                        let verdict = try await self.runSingleReview(reviewer: reviewer, pack: pack, focusNote: focusNote)
                        result = .success(verdict)
                    } catch {
                        result = .failure(error)
                    }
                    await onResult(reviewer, result)
                    return (reviewer, result)
                }
            }
            var results: [ReviewAgentKind: Result<AgentReviewVerdict, Error>] = [:]
            for await (kind, res) in group {
                results[kind] = res
            }
            return results
        }
    }

    public func runSingleReview(
        reviewer: ReviewAgentKind,
        pack: HologramReviewPack,
        focusNote: String = ""
    ) async throws -> AgentReviewVerdict {
        let started = Date()
        let rawReply: String
        var modelUsed: String?

        switch reviewer {
        case .subscription(let provider):
            let cfg = subscriptions.store.config(for: provider)
            modelUsed = cfg.modelOverride.isEmpty ? nil : cfg.modelOverride
            if provider == .codex, subscriptions.resolveExecutable(for: .codex) == nil, let chatGPT {
                let model: String
                if let overrideModel = modelUsed {
                    model = overrideModel
                } else {
                    model = try await chatGPT.model()
                }
                modelUsed = model
                let prompt = HologramReviewPrompt.buildPrompt(pack: pack, focusNote: focusNote, includeFilePaths: false)
                rawReply = try await chatGPT.reply(
                    to: [ChatGPTPlanClient.Message(
                        role: "user",
                        content: prompt,
                        imagePNGs: [pack.opticalMultiAnglePNG, pack.anaglyphDepthPNG]
                    )],
                    model: model,
                    instructions: "Return strictly one valid JSON object matching the requested review schema."
                )
            } else {
                let includePaths = (provider != .codex)
                let prompt = HologramReviewPrompt.buildPrompt(pack: pack, focusNote: focusNote, includeFilePaths: includePaths)
                do {
                    rawReply = try await subscriptions.runPrompt(
                        provider: provider,
                        prompt: prompt,
                        imageURLs: [pack.opticalMultiAngleURL, pack.anaglyphDepthURL],
                        additionalReadableDir: pack.directoryURL,
                        jsonSchema: HologramReviewPrompt.jsonSchema,
                        modelOverride: modelUsed,
                        timeoutSeconds: 180
                    )
                } catch AgentSubscriptionError.signedOut where provider == .codex && chatGPT != nil {
                    let chatClient = chatGPT!
                    let model: String
                    if let overrideModel = modelUsed {
                        model = overrideModel
                    } else {
                        model = try await chatClient.model()
                    }
                    modelUsed = model
                    let fallbackPrompt = HologramReviewPrompt.buildPrompt(pack: pack, focusNote: focusNote, includeFilePaths: false)
                    rawReply = try await chatClient.reply(
                        to: [ChatGPTPlanClient.Message(
                            role: "user",
                            content: fallbackPrompt,
                            imagePNGs: [pack.opticalMultiAnglePNG, pack.anaglyphDepthPNG]
                        )],
                        model: model,
                        instructions: "Return strictly one valid JSON object matching the requested review schema."
                    )
                }
            }

        case .gemini:
            guard let keyProvider = geminiAPIKey else { throw DiscDesignAgentError.geminiKeyMissing }
            let key = try await keyProvider()
            modelUsed = geminiModel
            let prompt = HologramReviewPrompt.buildPrompt(pack: pack, focusNote: focusNote, includeFilePaths: false)
            rawReply = try await runGeminiMultimodalReview(
                prompt: prompt,
                images: [pack.opticalMultiAnglePNG, pack.anaglyphDepthPNG],
                apiKey: key
            )

        case .chatGPT:
            guard let chatGPT else { throw DiscDesignAgentError.chatGPTNotConnected }
            let model = try await chatGPT.model()
            modelUsed = model
            let prompt = HologramReviewPrompt.buildPrompt(pack: pack, focusNote: focusNote, includeFilePaths: false)
            rawReply = try await chatGPT.reply(
                to: [ChatGPTPlanClient.Message(
                    role: "user",
                    content: prompt,
                    imagePNGs: [pack.opticalMultiAnglePNG, pack.anaglyphDepthPNG]
                )],
                model: model,
                instructions: "Return strictly one valid JSON object matching the requested review schema."
            )
        }

        let elapsed = Date().timeIntervalSince(started)
        return Self.parseVerdict(
            from: rawReply,
            reviewer: reviewer,
            modelUsed: modelUsed,
            elapsedSeconds: elapsed
        )
    }

    // MARK: Gemini Multimodal Vision Review

    private func runGeminiMultimodalReview(prompt: String, images: [Data], apiKey: String) async throws -> String {
        struct InlineData: Encodable { let mimeType: String; let data: String }
        struct Part: Encodable {
            let text: String?
            let inlineData: InlineData?
        }
        struct Content: Encodable { let role: String; let parts: [Part] }
        struct GenerationConfig: Encodable { let temperature: Double; let responseMimeType: String }
        struct Body: Encodable { let contents: [Content]; let generationConfig: GenerationConfig }

        var parts: [Part] = [Part(text: prompt, inlineData: nil)]
        for png in images {
            parts.append(Part(text: nil, inlineData: InlineData(mimeType: "image/png", data: png.base64EncodedString())))
        }
        let body = Body(
            contents: [Content(role: "user", parts: parts)],
            generationConfig: GenerationConfig(temperature: 0.2, responseMimeType: "application/json")
        )
        let url = DiscDesignAgentClient.geminiBaseURL.appending(path: "\(geminiModel):generateContent")
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DiscDesignAgentError.geminiHTTP(status, DiscDesignAgentClient.geminiErrorMessage(from: data))
        }
        return try DiscDesignAgentClient.decodeGeminiText(from: data)
    }

    // MARK: Resilient JSON Verdict Parser

    private struct RawVerdictPayload: Decodable {
        let decision: String?
        let verdict: String?
        let score: Double?
        let summary: String?
        let strengths: [String]?
        let blockers: [String]?
        let improvements: [String]?
        let suggestedDesignPrompt: String?
    }

    public static func parseVerdict(
        from rawText: String,
        reviewer: ReviewAgentKind,
        modelUsed: String?,
        elapsedSeconds: Double
    ) -> AgentReviewVerdict {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let jsonString = extractJSONObject(from: trimmed),
           let data = jsonString.data(using: .utf8),
           let payload = try? JSONDecoder().decode(RawVerdictPayload.self, from: data) {
            let decisionStr = (payload.decision ?? payload.verdict ?? "").uppercased()
            let score = payload.score ?? (decisionStr.contains("GO") && !decisionStr.contains("NO") ? 8.0 : 5.5)
            let decision: ReviewDecision
            if decisionStr.contains("NO") {
                decision = .noGo
            } else if decisionStr.contains("COND") || decisionStr.contains("PARTIAL") {
                decision = .conditional
            } else if decisionStr.contains("GO") {
                decision = .go
            } else {
                decision = score >= 7.8 ? .go : (score >= 6.5 ? .conditional : .noGo)
            }
            let prompt = payload.suggestedDesignPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentReviewVerdict(
                reviewer: reviewer,
                modelUsed: modelUsed,
                decision: decision,
                score: score,
                summary: (payload.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                strengths: payload.strengths ?? [],
                blockers: payload.blockers ?? [],
                improvements: payload.improvements ?? [],
                suggestedDesignPrompt: (prompt?.isEmpty == false) ? prompt : nil,
                elapsedSeconds: elapsedSeconds,
                rawResponse: trimmed
            )
        }

        // Graceful fallback if a CLI emitted prose instead of JSON.
        let upper = trimmed.uppercased()
        let scoreMatch = firstScore(in: trimmed) ?? (upper.contains("NO-GO") ? 5.5 : 7.5)
        let decision: ReviewDecision
        if upper.contains("NO-GO") || upper.contains("NO GO") {
            decision = .noGo
        } else if upper.contains("CONDITIONAL") {
            decision = .conditional
        } else if upper.contains("GO") && scoreMatch >= 7.0 {
            decision = .go
        } else {
            decision = scoreMatch >= 7.8 ? .go : .conditional
        }
        let firstPara = trimmed
            .components(separatedBy: "\n\n")
            .first?
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Review completed."
        return AgentReviewVerdict(
            reviewer: reviewer,
            modelUsed: modelUsed,
            decision: decision,
            score: scoreMatch,
            summary: String(firstPara.prefix(260)),
            strengths: [],
            blockers: decision == .noGo ? [String(firstPara.prefix(180))] : [],
            improvements: [],
            suggestedDesignPrompt: nil,
            elapsedSeconds: elapsedSeconds,
            rawResponse: trimmed
        )
    }

    /// Extracts the outermost balanced `{ ... }` JSON object from a reply (even if wrapped in markdown fences).
    public static func extractJSONObject(from text: String) -> String? {
        var depth = 0
        var inString = false
        var escaped = false
        var startIdx: String.Index?

        for idx in text.indices {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                continue
            }
            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 { startIdx = idx }
                depth += 1
            } else if ch == "}" {
                if depth > 0 {
                    depth -= 1
                    if depth == 0, let start = startIdx {
                        return String(text[start...idx])
                    }
                }
            }
        }
        return nil
    }

    private static func firstScore(in text: String) -> Double? {
        guard let range = text.range(of: #"\b([0-9](?:\.[0-9])?|10(?:\.0)?)\s*/\s*10\b"#, options: .regularExpression) else {
            return nil
        }
        let token = text[range].split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return Double(token)
    }
}
