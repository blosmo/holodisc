import Foundation
import os

// MARK: - Models

/// Gemini image models HoloDisc generates with. The raw value is the API model ID.
public enum ImageGenModel: String, CaseIterable, Identifiable, Sendable, Codable {
    case nanoBanana3 = "gemini-nano-banana-3"
    case fast = "gemini-3.1-flash-lite-image"
    case balanced = "gemini-3.1-flash-image"
    case pro = "gemini-3-pro-image"

    public static let `default`: ImageGenModel = .nanoBanana3

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .nanoBanana3: "Nano Banana 3"
        case .fast: "Fast · Flash Lite"
        case .balanced: "Balanced · Flash"
        case .pro: "High Detail · Pro"
        }
    }

    /// Model identifier used when routing through Vercel AI Gateway (`google/<model>`).
    public var gatewayModelID: String { "google/\(rawValue)" }
}

/// Which upstream endpoint fulfilled an image generation request.
public enum ImageGenProvider: String, Sendable, Hashable, Codable, CaseIterable {
    case vercelAIGateway
    case directGemini

    public var label: String {
        switch self {
        case .vercelAIGateway: "Vercel AI Gateway"
        case .directGemini: "Direct Gemini"
        }
    }
}

/// Optional reference image attached to a prompt for multi-turn / guided generation.
public struct ImageGenReferenceImage: Sendable, Hashable {
    public var data: Data
    public var mimeType: String

    public init(data: Data, mimeType: String = "image/png") {
        self.data = data
        self.mimeType = mimeType
    }

    public var resolvedMimeType: String {
        let trimmed = mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "image/png" : trimmed
    }

    public var dataURI: String {
        "data:\(resolvedMimeType);base64,\(data.base64EncodedString())"
    }
}

/// How an AI-generated image is framed for the Blu-ray disc.
public enum ImageFramingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// A single isolated sculptural subject centered on a plain dark studio backdrop.
    case subject
    /// Hole-aware 1:1 full-disc annular mandala composed around the 41% (24 mm / 58 mm) center hole.
    case discMandala

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .subject: "Isolated Subject"
        case .discMandala: "Full-Disc Mandala"
        }
    }
}

// MARK: - Credentials

/// Where the Gemini API key came from.
public enum ImageGenCredentialSource: String, Sendable, Hashable {
    case environment, saved, missing

    public var label: String {
        switch self {
        case .environment: "Environment (\(ImageGenCredentialStore.environmentKey))"
        case .saved: "Saved in Settings"
        case .missing: "Not configured"
        }
    }
}

/// Where the Vercel AI Gateway API key came from.
public enum AIGatewayCredentialSource: String, Sendable, Hashable {
    case environment, saved, missing

    public var label: String {
        switch self {
        case .environment: "Environment (\(AIGatewayCredentialStore.environmentKey))"
        case .saved: "Saved in Settings"
        case .missing: "Not configured"
        }
    }
}

/// Why a generation failed. `errorDescription` is written to be shown to the user.
public enum ImageGenError: Error, LocalizedError, Equatable {
    case missingKey
    case emptyPrompt
    /// HTTP status and the direct Gemini API's own error message (one line, at most 300 characters, may be empty).
    case http(Int, String)
    /// HTTP status and Vercel AI Gateway's error message (one line, at most 300 characters, may be empty).
    case gatewayHTTP(Int, String)
    /// The safety filter refused the prompt or the image. Carries the provider's reason, e.g. `IMAGE_SAFETY`.
    case blocked(String)
    /// The provider answered without an image. Carries its text, else its finish reason, else nothing.
    case noImage(String)
    /// The returned bytes are not an image ImageIO can decode.
    case undecodableImage
    /// The answer is not valid JSON from the image generation endpoint.
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No Gemini API key. Add one in Settings (⌘,)."
        case .emptyPrompt:
            return "Type a prompt to generate an image."
        case .http(let code, let message):
            // Gemini answers 400 "API key not valid" / "API key expired" for a bad key, 401 / 403 otherwise.
            let mentionsKey = message.range(of: "API key", options: .caseInsensitive) != nil
            if code == 401 || code == 403 || (code == 400 && mentionsKey) {
                return "Gemini rejected the API key (\(code))\(Self.detail(message)) "
                    + "Check the key in Settings (⌘,)."
            }
            if code == 429 {
                return "Direct Gemini quota or rate limit was reached. Add a Vercel AI Gateway key in Settings (⌘,), "
                    + "or wait a minute and try again."
            }
            return "Gemini returned \(code)\(Self.detail(message))"
        case .gatewayHTTP(let code, let message):
            let mentionsKey = message.range(of: "API key", options: .caseInsensitive) != nil
                || message.range(of: "unauthorized", options: .caseInsensitive) != nil
            if code == 401 || code == 403 || (code == 400 && mentionsKey) {
                return "Vercel AI Gateway rejected the API key (\(code))\(Self.detail(message)) "
                    + "Check the key in Settings (⌘,)."
            }
            if code == 429 {
                return "Vercel AI Gateway’s quota or rate limit was reached. Wait a minute and try again, "
                    + "or check your Vercel AI Gateway plan."
            }
            return "Vercel AI Gateway returned \(code)\(Self.detail(message))"
        case .blocked(let reason):
            let cause = reason.isEmpty ? "" : " (\(reason.replacingOccurrences(of: "_", with: " ").lowercased()))"
            return "Gemini’s safety filter blocked this request\(cause). Change the prompt and try again."
        case .noImage(let detail):
            return "Gemini answered without an image\(Self.detail(detail)) Try again or rephrase the prompt."
        case .undecodableImage:
            return "Gemini returned an image HoloDisc can’t read. Generate again."
        case .badResponse:
            return "Unexpected response from Gemini. Try again."
        }
    }

    /// Sentence ending for quoted server text: `""` → `"."`, `"Quota exceeded"` → `": Quota exceeded."`.
    private static func detail(_ text: String) -> String {
        guard let last = text.last else { return "." }
        return ": \(text)\(".!?…".contains(last) ? "" : ".")"
    }

    /// Server text as one line of at most `limit` characters: whitespace runs
    /// collapse to a space and a cut ends in “…”.
    static func clipped(_ text: String, limit: Int = 300) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        return line.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Local credential storage refused to store the Gemini key.
public struct ImageGenStorageError: Error, LocalizedError, Equatable {
    public var message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { "Couldn’t save the Gemini key locally (\(message))." }
}

/// Resolves the Gemini API key without ever logging it: `GEMINI_API_KEY` / `GOOGLE_API_KEY` →
/// local `0600` Settings credential store (`HoloDiscPaths.credentialsFile`).
public final class ImageGenCredentialStore: Sendable {
    public static let shared = ImageGenCredentialStore()
    public static let environmentKey = "GEMINI_API_KEY"
    public static let storageKey = "gemini_api_key"

    /// Access to the saved-key slot. Tests swap it so they never touch disk.
    struct Storage: Sendable {
        var read: @Sendable () -> String?
        var write: @Sendable (String) throws -> Void
        var delete: @Sendable () -> Void
    }

    private let box: CachedCredentialBox<ImageGenCredentialSource>

    public convenience init(environment: [String: String] = ProcessInfo.processInfo.environment,
                            useLocalStore: Bool = true,
                            secretStore: LocalSecretStore? = nil,
                            storedKeyReader: (@Sendable () -> String?)? = nil) {
        var storage: Storage?
        if useLocalStore {
            if let reader = storedKeyReader {
                storage = Storage(read: reader, write: { _ in }, delete: {})
            } else {
                let backing = secretStore ?? LocalSecretStore(environment: environment)
                storage = Storage(
                    read: { backing.read(key: Self.storageKey) },
                    write: { try backing.write($0, forKey: Self.storageKey) },
                    delete: { backing.delete(key: Self.storageKey) }
                )
            }
        }
        self.init(environment: environment, storage: storage)
    }

    init(environment: [String: String], storage: Storage?) {
        self.box = CachedCredentialBox(
            environment: environment,
            envKeys: [Self.environmentKey, "GOOGLE_API_KEY"],
            storage: storage.map { CachedCredentialBox.Storage(read: $0.read, write: $0.write, delete: $0.delete) },
            envSource: .environment,
            savedSource: .saved,
            missingSource: .missing
        )
    }

    /// Source of the cached key (does not trigger a lookup).
    public var cachedSource: ImageGenCredentialSource { box.cachedSource }

    /// The key and where it came from. Throws `ImageGenError.missingKey` when no source has a key.
    public func resolve() throws -> (key: String, source: ImageGenCredentialSource) {
        try box.resolve { ImageGenError.missingKey }
    }

    /// The key alone; see `resolve()`.
    public func key() throws -> String { try resolve().key }

    /// Saves the trimmed key to the local `0600` credential store and caches it as `.saved`.
    public func save(_ key: String) throws {
        try box.save(
            key,
            emptyError: { ImageGenError.missingKey },
            storageError: { ImageGenStorageError($0.localizedDescription) }
        )
        if self === Self.shared { GeminiCredentialStore.shared.invalidateCache() }
    }

    /// Deletes the saved key and clears the cache. An environment variable resolves again.
    public func forget() {
        box.forget()
        if self === Self.shared { GeminiCredentialStore.shared.invalidateCache() }
    }

    /// Clears only the in-memory cached key so a key saved or forgotten through
    /// `GeminiCredentialStore` is picked up on the next resolution.
    public func invalidateCache() {
        box.invalidateCache()
    }
}

/// Local credential storage refused to store the Vercel AI Gateway key.
public struct AIGatewayStorageError: Error, LocalizedError, Equatable {
    public var message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? {
        "Couldn’t save the Vercel AI Gateway key locally (\(message))."
    }
}

/// Resolves the Vercel AI Gateway API key without ever logging it:
/// `AI_GATEWAY_API_KEY` / `VERCEL_AI_GATEWAY_API_KEY` → local `0600` Settings credential store.
public final class AIGatewayCredentialStore: Sendable {
    public static let shared = AIGatewayCredentialStore()
    public static let environmentKey = "AI_GATEWAY_API_KEY"
    public static let secondaryEnvironmentKey = "VERCEL_AI_GATEWAY_API_KEY"
    public static let storageKey = "vercel_ai_gateway_api_key"

    struct Storage: Sendable {
        var read: @Sendable () -> String?
        var write: @Sendable (String) throws -> Void
        var delete: @Sendable () -> Void
    }

    private let box: CachedCredentialBox<AIGatewayCredentialSource>

    public convenience init(environment: [String: String] = ProcessInfo.processInfo.environment,
                            useLocalStore: Bool = true,
                            secretStore: LocalSecretStore? = nil,
                            storedKeyReader: (@Sendable () -> String?)? = nil) {
        var storage: Storage?
        if useLocalStore {
            if let reader = storedKeyReader {
                storage = Storage(read: reader, write: { _ in }, delete: {})
            } else {
                let backing = secretStore ?? LocalSecretStore(environment: environment)
                storage = Storage(
                    read: { backing.read(key: Self.storageKey) },
                    write: { try backing.write($0, forKey: Self.storageKey) },
                    delete: { backing.delete(key: Self.storageKey) }
                )
            }
        }
        self.init(environment: environment, storage: storage)
    }

    init(environment: [String: String], storage: Storage?) {
        self.box = CachedCredentialBox(
            environment: environment,
            envKeys: [Self.environmentKey, Self.secondaryEnvironmentKey],
            storage: storage.map { CachedCredentialBox.Storage(read: $0.read, write: $0.write, delete: $0.delete) },
            envSource: .environment,
            savedSource: .saved,
            missingSource: .missing
        )
    }

    /// Source of the cached key (does not trigger a lookup).
    public var cachedSource: AIGatewayCredentialSource { box.cachedSource }

    /// The key and where it came from. Throws `ImageGenError.missingKey` when no source has a key.
    public func resolve() throws -> (key: String, source: AIGatewayCredentialSource) {
        try box.resolve { ImageGenError.missingKey }
    }

    public func key() throws -> String { try resolve().key }

    public func optionalKey() -> String? { try? key() }

    public func save(_ key: String) throws {
        try box.save(
            key,
            emptyError: { ImageGenError.missingKey },
            storageError: { AIGatewayStorageError($0.localizedDescription) }
        )
    }

    public func forget() {
        box.forget()
    }

    public func invalidateCache() {
        box.invalidateCache()
    }
}

/// Persists whether Prompt → 3D prefers Vercel AI Gateway ahead of direct Gemini.
public enum ImageGenPreferenceStore {
    public static let preferGatewayKey = "org.holodisc.preferVercelAIGateway"

    /// Defaults to `true` so a configured Vercel AI Gateway key is used automatically
    /// instead of hitting exhausted direct Gemini image quotas.
    public static func preferGateway(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: preferGatewayKey) != nil else { return true }
        return defaults.bool(forKey: preferGatewayKey)
    }

    public static func setPreferGateway(_ prefer: Bool, defaults: UserDefaults = .standard) {
        defaults.set(prefer, forKey: preferGatewayKey)
    }
}

// MARK: - API

/// One generated image, exactly as the upstream provider returned it.
public struct GeneratedImage: Sendable, Hashable {
    /// The encoded image file (PNG or JPEG, see `mimeType`); ImageIO can decode it.
    public var data: Data
    public var mimeType: String
    /// The prompt actually sent.
    public var prompt: String
    public var model: ImageGenModel
    /// Which upstream provider fulfilled the request.
    public var provider: ImageGenProvider

    public init(data: Data, mimeType: String, prompt: String, model: ImageGenModel,
                provider: ImageGenProvider = .directGemini) {
        self.data = data
        self.mimeType = mimeType
        self.prompt = prompt
        self.model = model
        self.provider = provider
    }
}

/// Text-to-image through Vercel AI Gateway (`POST /v1/chat/completions`) and/or Gemini's
/// `generateContent`. Keys travel only in HTTP headers (`Authorization: Bearer` or `x-goog-api-key`):
/// they are never put in URLs or logs, and are struck from any server text an error carries.
public struct ImageGenClient: Sendable {
    public static let baseURL = URL(string: "https://generativelanguage.googleapis.com")!
    public static let gatewayURL = URL(string: "https://ai-gateway.vercel.sh/v1/chat/completions")!
    /// One compact instruction that makes an image easy to turn into a depth relief; see `buildPrompt`.
    public static let hologramFraming = "Show it as a single isolated subject, centered and fully inside the frame "
        + "with a clear margin, against a plain dark seamless studio background, in soft sculptural lighting with "
        + "clear form shading, with no text, watermark, border or frame."
    /// Hole-aware annular instruction for full-disc BD-R mandalas (24 mm inner hole / 58 mm outer edge ≈ 41% diameter).
    public static let discMandalaFraming = "Compose it as radially symmetric full-disc annular mandala artwork "
        + "filling a 1:1 square frame, centered around a clean empty solid pitch-black circular central hole "
        + "(41% of the frame diameter, matching the 24 mm to 58 mm Blu-ray inner-to-outer radius ratio), "
        + "with intricate sculptural relief aligned concentrically to both the inner hole rim and the outer circular "
        + "perimeter, high-contrast form shading in soft sculptural lighting on a plain pitch-black background, "
        + "zero foreground motifs inside the central hole, and no text, watermark, border or frame."
    /// Seconds to wait for an answer; a generation takes 5–40 s.
    static let timeout: TimeInterval = 120
    /// Finish reasons that mean a content filter refused the image.
    static let blockedFinishReasons: Set = ["SAFETY", "IMAGE_SAFETY", "PROHIBITED_CONTENT", "IMAGE_PROHIBITED_CONTENT",
                                            "BLOCKLIST", "SPII", "CONTENT_FILTER"]
    /// Keys shorter than this are placeholders, not secrets (a Gemini key has 39 characters); striking
    /// one from server text would only garble ordinary words.
    static let shortestSecret = 16

    public var session: URLSession
    /// Supplies the direct Gemini API key, once per generation. An error it throws is passed on unchanged
    /// when no Vercel AI Gateway key is available to handle the request.
    public var apiKey: @Sendable () async throws -> String
    /// Optional Vercel AI Gateway key provider (`AI_GATEWAY_API_KEY` / Settings local store).
    public var gatewayAPIKey: (@Sendable () async -> String?)?
    /// When `true` and a Vercel AI Gateway key is configured, routes directly through Vercel AI Gateway;
    /// when `false`, tries direct Gemini first and automatically falls back to Vercel AI Gateway on HTTP 429.
    public var preferGateway: Bool

    /// Shared ephemeral URLSession that blocks HTTP redirects so API keys (`Authorization` /
    /// `x-goog-api-key`) are never forwarded to an untrusted redirect target.
    public static let secureSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirectSessionDelegate.shared, delegateQueue: nil)
    }()

    /// Live client wired to the shared environment / local `0600` Settings stores.
    public init(session: URLSession = ImageGenClient.secureSession,
                preferGateway: Bool = ImageGenPreferenceStore.preferGateway()) {
        self.session = session
        self.apiKey = { try ImageGenCredentialStore.shared.key() }
        self.gatewayAPIKey = { AIGatewayCredentialStore.shared.optionalKey() }
        self.preferGateway = preferGateway
    }

    /// Injectable client for tests and background credential wrappers. Passing only `apiKey:` keeps
    /// `gatewayAPIKey` nil so tests never pick up host environment or saved credentials accidentally.
    public init(session: URLSession = ImageGenClient.secureSession,
                apiKey: @escaping @Sendable () async throws -> String,
                gatewayAPIKey: (@Sendable () async -> String?)? = nil,
                preferGateway: Bool = true) {
        self.session = session
        self.apiKey = apiKey
        self.gatewayAPIKey = gatewayAPIKey
        self.preferGateway = preferGateway
    }

    /// Generates one image from `prompt`. For `.subject` (default), `prompt` and `aspectRatio` are
    /// sent as given (frame with `buildPrompt` first). For `.discMandala`, the hole-aware annular
    /// prompt framing is ensured (idempotently) and the aspect ratio is locked to `"1:1"`.
    /// Optional `referenceImages` are attached cleanly as multimodal parts on both Vercel AI Gateway
    /// and direct Gemini.
    ///
    /// Throws `ImageGenError`, `CancellationError` when the task is cancelled, or the `URLError` of a
    /// connection that failed. A blank prompt throws `.emptyPrompt` before any key lookup or request.
    public func generate(prompt: String, model: ImageGenModel = .default,
                         aspectRatio: String = "1:1",
                         framing: ImageFramingMode = .subject,
                         referenceImages: [ImageGenReferenceImage] = []) async throws -> GeneratedImage {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ImageGenError.emptyPrompt }
        try Task.checkCancellation()
        let effectivePrompt = framing == .discMandala
            ? Self.buildPrompt(prompt, studioHologramFraming: true, framing: .discMandala)
            : prompt
        let effectiveAspect = framing == .discMandala ? "1:1" : aspectRatio

        if preferGateway, let gwKey = await resolvedGatewayKey() {
            try Task.checkCancellation()
            return try await generateViaGateway(
                prompt: effectivePrompt, model: model, referenceImages: referenceImages, key: gwKey)
        }

        let directKey: String
        do {
            directKey = try await apiKey().trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !preferGateway, let gwKey = await resolvedGatewayKey() {
                try Task.checkCancellation()
                return try await generateViaGateway(
                    prompt: effectivePrompt, model: model, referenceImages: referenceImages, key: gwKey)
            }
            throw error
        }
        guard !directKey.isEmpty else {
            if !preferGateway, let gwKey = await resolvedGatewayKey() {
                try Task.checkCancellation()
                return try await generateViaGateway(
                    prompt: effectivePrompt, model: model, referenceImages: referenceImages, key: gwKey)
            }
            throw ImageGenError.missingKey
        }
        try Task.checkCancellation()

        do {
            return try await generateViaDirectGemini(
                prompt: effectivePrompt, model: model, aspectRatio: effectiveAspect,
                referenceImages: referenceImages, key: directKey)
        } catch ImageGenError.http(429, let message) {
            if let gwKey = await resolvedGatewayKey() {
                try Task.checkCancellation()
                return try await generateViaGateway(
                    prompt: effectivePrompt, model: model, referenceImages: referenceImages, key: gwKey)
            }
            throw ImageGenError.http(429, message)
        }
    }

    private func resolvedGatewayKey() async -> String? {
        guard let provider = gatewayAPIKey else { return nil }
        guard let raw = await provider()?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private func generateViaDirectGemini(prompt: String, model: ImageGenModel, aspectRatio: String,
                                         referenceImages: [ImageGenReferenceImage],
                                         key: String) async throws -> GeneratedImage {
        let request = try Self.request(prompt: prompt, model: model, aspectRatio: aspectRatio,
                                       referenceImages: referenceImages, key: key)
        let (body, response) = try await perform(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ImageGenError.badResponse }
        let image = try Self.image(status: status, body: body, redacting: key)
        return GeneratedImage(data: image.data, mimeType: image.mimeType, prompt: prompt, model: model,
                              provider: .directGemini)
    }

    private func generateViaGateway(prompt: String, model: ImageGenModel,
                                    referenceImages: [ImageGenReferenceImage],
                                    key: String) async throws -> GeneratedImage {
        let request = try Self.gatewayRequest(prompt: prompt, model: model, referenceImages: referenceImages, key: key)
        let (body, response) = try await perform(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ImageGenError.badResponse }
        switch try Self.gatewayImage(status: status, body: body, redacting: key) {
        case .inline(let data, let mimeType):
            return GeneratedImage(data: data, mimeType: mimeType, prompt: prompt, model: model,
                                  provider: .vercelAIGateway)
        case .remoteURL(let imageURL):
            // Never forward the Gateway Bearer token to a remote image host.
            let fetch = URLRequest(url: imageURL, timeoutInterval: Self.timeout)
            let (imageData, imageResponse) = try await perform(fetch)
            guard let http = imageResponse as? HTTPURLResponse else { throw ImageGenError.badResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw ImageGenError.gatewayHTTP(http.statusCode, "")
            }
            guard DepthImageIO.isDecodable(imageData) else { throw ImageGenError.undecodableImage }
            let mimeType = Self.mimeType(from: http, data: imageData)
            return GeneratedImage(data: imageData, mimeType: mimeType, prompt: prompt, model: model,
                                  provider: .vercelAIGateway)
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()
        return result
    }

    /// The prompt to send: `rawPrompt` trimmed, followed by `hologramFraming` (when `framing == .subject`
    /// and `studioHologramFraming` is on) or `discMandalaFraming` (when `framing == .discMandala`).
    /// An empty prompt stays empty, and a prompt that already carries the framing is returned as it is,
    /// so the result can be shown and submitted again.
    public static func buildPrompt(_ rawPrompt: String, studioHologramFraming: Bool = true,
                                   framing: ImageFramingMode = .subject) -> String {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return prompt }
        let suffix: String
        switch framing {
        case .subject:
            guard studioHologramFraming else { return prompt }
            suffix = hologramFraming
        case .discMandala:
            suffix = discMandalaFraming
        }
        guard !prompt.contains(suffix) else { return prompt }
        let endsSentence = prompt.last.map { ".!?…".contains($0) } ?? false
        return prompt + (endsSentence ? " " : ". ") + suffix
    }

    /// `POST …/v1beta/models/<model>:generateContent`, with the key in a header and no query string.
    static func request(prompt: String, model: ImageGenModel, aspectRatio: String,
                        referenceImages: [ImageGenReferenceImage] = [], key: String) throws -> URLRequest {
        struct Body: Encodable {
            struct Content: Encodable {
                struct InlineData: Encodable {
                    let mimeType: String
                    let data: String
                }
                struct Part: Encodable {
                    let text: String?
                    let inlineData: InlineData?
                }
                let parts: [Part]
            }
            struct GenerationConfig: Encodable {
                struct ImageConfig: Encodable { let aspectRatio: String }
                let responseModalities = ["IMAGE"]
                let imageConfig: ImageConfig
            }
            let contents: [Content]
            let generationConfig: GenerationConfig
        }
        var parts: [Body.Content.Part] = [.init(text: prompt, inlineData: nil)]
        for ref in referenceImages {
            parts.append(.init(text: nil, inlineData: .init(mimeType: ref.resolvedMimeType,
                                                            data: ref.data.base64EncodedString())))
        }
        let url = baseURL.appending(path: "v1beta/models/\(model.rawValue):generateContent")
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Body(
            contents: [.init(parts: parts)],
            generationConfig: .init(imageConfig: .init(aspectRatio: aspectRatio))))
        return request
    }

    /// `POST https://ai-gateway.vercel.sh/v1/chat/completions` with Bearer auth and `modalities: ["image", "text"]`.
    static func gatewayRequest(prompt: String, model: ImageGenModel,
                               referenceImages: [ImageGenReferenceImage] = [], key: String) throws -> URLRequest {
        struct TextBody: Encodable {
            struct Message: Encodable {
                let role: String
                let content: String
            }
            let model: String
            let modalities: [String]
            let messages: [Message]
        }
        struct MultimodalBody: Encodable {
            struct ImageURL: Encodable { let url: String }
            struct ContentPart: Encodable {
                let type: String
                let text: String?
                let image_url: ImageURL?
            }
            struct Message: Encodable {
                let role: String
                let content: [ContentPart]
            }
            let model: String
            let modalities: [String]
            let messages: [Message]
        }

        var request = URLRequest(url: gatewayURL, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if referenceImages.isEmpty {
            request.httpBody = try JSONEncoder().encode(TextBody(
                model: model.gatewayModelID,
                modalities: ["image", "text"],
                messages: [.init(role: "user", content: prompt)]
            ))
        } else {
            var parts: [MultimodalBody.ContentPart] = [.init(type: "text", text: prompt, image_url: nil)]
            for ref in referenceImages {
                parts.append(.init(type: "image_url", text: nil, image_url: .init(url: ref.dataURI)))
            }
            request.httpBody = try JSONEncoder().encode(MultimodalBody(
                model: model.gatewayModelID,
                modalities: ["image", "text"],
                messages: [.init(role: "user", content: parts)]
            ))
        }
        return request
    }

    enum GatewayImagePayload: Equatable {
        case inline(data: Data, mimeType: String)
        case remoteURL(URL)
    }

    /// Parses one Vercel AI Gateway `/v1/chat/completions` HTTP response into either an inline decoded
    /// image (base64 data URI) or a remote HTTP(S) image URL to fetch.
    static func gatewayImage(status: Int, body: Data, redacting key: String) throws -> GatewayImagePayload {
        func line(_ text: String) -> String {
            let isSecret = key.count >= shortestSecret
            return ImageGenError.clipped(isSecret ? text.replacingOccurrences(of: key, with: "[redacted]") : text)
        }
        let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (root?["error"] as? [String: Any])?["message"] as? String
                ?? (root?["error"] as? String)
                ?? (root?["message"] as? String)
            throw ImageGenError.gatewayHTTP(status, line(message ?? ""))
        }
        guard let root else { throw ImageGenError.badResponse }
        let choices = objects(root["choices"])
        var text = ""
        var finishReasons: [String] = []

        for choice in choices {
            if let reason = choice["finish_reason"] as? String ?? choice["finishReason"] as? String, !reason.isEmpty {
                finishReasons.append(reason)
            }
            guard let message = choice["message"] as? [String: Any] else { continue }

            // Primary Vercel AI Gateway image slot: `choices[0].message.images[0].image_url.url`.
            for imageObj in objects(message["images"]) {
                if let extracted = try extractGatewayImage(from: imageObj) {
                    return extracted
                }
            }

            // Secondary OpenAI-style multimodal `message.content` array.
            if let contentParts = message["content"] as? [Any] {
                var answer = ""
                for part in objects(contentParts) {
                    if let extracted = try extractGatewayImage(from: part) {
                        return extracted
                    }
                    if let t = part["text"] as? String { answer += t }
                }
                if text.isEmpty { text = line(answer) }
            } else if let contentText = message["content"] as? String, text.isEmpty {
                text = line(contentText)
            }
        }

        if let blocked = finishReasons.first(where: { blockedFinishReasons.contains($0.uppercased()) }) {
            throw ImageGenError.blocked(line(blocked))
        }
        throw ImageGenError.noImage(text.isEmpty ? line(finishReasons.first ?? "") : text)
    }

    private static func extractGatewayImage(from object: [String: Any]) throws -> GatewayImagePayload? {
        let urlObj = object["image_url"] as? [String: Any] ?? object["imageUrl"] as? [String: Any]
        let rawURL = urlObj?["url"] as? String
            ?? (object["image_url"] as? String)
            ?? (object["url"] as? String)
        if let rawURL {
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.lowercased().hasPrefix("data:") {
                let decoded = try decodeDataURI(trimmed)
                return .inline(data: decoded.data, mimeType: decoded.mimeType)
            }
            if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
               scheme == "https" {
                return .remoteURL(url)
            }
            throw ImageGenError.undecodableImage
        }
        let inline = object["inlineData"] as? [String: Any] ?? object["inline_data"] as? [String: Any]
        if let inline, let encoded = inline["data"] as? String, !encoded.isEmpty {
            guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  DepthImageIO.isDecodable(data) else { throw ImageGenError.undecodableImage }
            let mime = inline["mimeType"] as? String ?? inline["mime_type"] as? String ?? ""
            return .inline(data: data, mimeType: mime.isEmpty ? "image/png" : mime)
        }
        if let encoded = object["b64_json"] as? String, !encoded.isEmpty {
            guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  DepthImageIO.isDecodable(data) else { throw ImageGenError.undecodableImage }
            return .inline(data: data, mimeType: "image/png")
        }
        return nil
    }

    /// Decodes a `data:<mimeType>;base64,<payload>` URI and verifies ImageIO can decode the resulting bytes.
    static func decodeDataURI(_ uri: String) throws -> (data: Data, mimeType: String) {
        guard uri.lowercased().hasPrefix("data:"), let comma = uri.firstIndex(of: ",") else {
            throw ImageGenError.undecodableImage
        }
        let meta = String(uri[uri.index(uri.startIndex, offsetBy: 5)..<comma])
        let payload = String(uri[uri.index(after: comma)...])
        let parts = meta.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let rawMime = parts.first ?? ""
        let isBase64 = parts.dropFirst().contains { $0.caseInsensitiveCompare("base64") == .orderedSame }
            || rawMime.caseInsensitiveCompare("base64") == .orderedSame
        guard isBase64, !payload.isEmpty,
              let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              DepthImageIO.isDecodable(data) else {
            throw ImageGenError.undecodableImage
        }
        let mime = (!rawMime.isEmpty && rawMime.caseInsensitiveCompare("base64") != .orderedSame) ? rawMime : "image/png"
        return (data, mime)
    }

    private static func mimeType(from response: HTTPURLResponse, data: Data) -> String {
        if let header = response.value(forHTTPHeaderField: "Content-Type") {
            let base = header.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if base.hasPrefix("image/") { return base }
        }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.count >= 12,
           String(decoding: data.prefix(4), as: UTF8.self) == "RIFF",
           String(decoding: data[8..<12], as: UTF8.self) == "WEBP" {
            return "image/webp"
        }
        return "image/png"
    }

    /// The image one direct Gemini HTTP answer carries, or the `ImageGenError` that says why it carries none.
    ///
    /// Gemini quotes the caller's key in some answers (“Consumer 'api_key:…' has been suspended”), so
    /// `key` is struck from every server string an error carries, before the string is cut.
    static func image(status: Int, body: Data, redacting key: String) throws -> (data: Data, mimeType: String) {
        func line(_ text: String) -> String {
            let isSecret = key.count >= shortestSecret
            return ImageGenError.clipped(isSecret ? text.replacingOccurrences(of: key, with: "[redacted]") : text)
        }
        let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (root?["error"] as? [String: Any])?["message"] as? String
            throw ImageGenError.http(status, line(message ?? ""))
        }
        guard let root else { throw ImageGenError.badResponse }
        let candidates = objects(root["candidates"])
        var text = ""
        for candidate in candidates {
            var answer = ""
            // Gemini 3 image models can list their thinking — text and draft images — as `thought`
            // parts ahead of the final image; those are never the answer.
            let parts = objects((candidate["content"] as? [String: Any])?["parts"])
            for part in parts where part["thought"] as? Bool != true {
                let inline = part["inlineData"] as? [String: Any] ?? part["inline_data"] as? [String: Any]
                if let inline, let encoded = inline["data"] as? String, !encoded.isEmpty {
                    guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                          DepthImageIO.isDecodable(data) else { throw ImageGenError.undecodableImage }
                    let mimeType = inline["mimeType"] as? String ?? inline["mime_type"] as? String ?? ""
                    return (data, mimeType.isEmpty ? "image/png" : mimeType)
                }
                answer += part["text"] as? String ?? ""
            }
            if text.isEmpty { text = line(answer) }
        }
        let finishReasons = candidates.compactMap { $0["finishReason"] as? String }
        let blockReason = (root["promptFeedback"] as? [String: Any])?["blockReason"] as? String
        if let reason = blockReason ?? finishReasons.first(where: blockedFinishReasons.contains) {
            throw ImageGenError.blocked(line(reason))
        }
        throw ImageGenError.noImage(text.isEmpty ? line(finishReasons.first ?? "") : text)
    }

    private static func objects(_ value: Any?) -> [[String: Any]] {
        (value as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }
}

/// Blocks automatic HTTP redirects so `Authorization` and `x-goog-api-key` headers are never
/// forwarded to an untrusted redirect target.
final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirectSessionDelegate()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
