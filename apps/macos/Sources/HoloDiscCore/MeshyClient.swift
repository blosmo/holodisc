import Foundation

// MARK: - Credentials

public enum MeshyCredentialSource: String, Sendable, Hashable {
    case environment, saved, missing

    public var label: String {
        switch self {
        case .environment: "Environment (MESHY_API_KEY)"
        case .saved: "Saved in Settings"
        case .missing: "Not configured"
        }
    }
}

public enum MeshyError: Error, LocalizedError, Equatable {
    case missingKey
    case http(Int, String)
    case failed(String)
    case noModel
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey: "No Meshy API key. Add one in Settings (⌘,)."
        case .http(let code, let message): "Meshy returned \(code)\(message.isEmpty ? "" : ": \(message)")."
        case .failed(let message): "Meshy generation failed: \(message)"
        case .noModel: "Meshy finished without an OBJ or USDZ model."
        case .badResponse: "Unexpected response from Meshy."
        }
    }
}

/// Resolves the Meshy API key without ever logging it: `MESHY_API_KEY` environment variable →
/// local `0600` Settings credential store (`HoloDiscPaths.credentialsFile`).
public final class MeshyCredentialStore: Sendable {
    public static let shared = MeshyCredentialStore()
    public static let storageKey = "meshy_api_key"

    private let box: CachedCredentialBox<MeshyCredentialSource>

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                useLocalStore: Bool = true,
                secretStore: LocalSecretStore? = nil) {
        self.box = CachedCredentialBox(
            environment: environment,
            envKeys: ["MESHY_API_KEY"],
            storageKey: Self.storageKey,
            useLocalStore: useLocalStore,
            secretStore: secretStore,
            envSource: .environment,
            savedSource: .saved,
            missingSource: .missing
        )
    }

    /// Source of the cached key (does not trigger a lookup).
    public var cachedSource: MeshyCredentialSource { box.cachedSource }

    public func resolve() throws -> (key: String, source: MeshyCredentialSource) {
        try box.resolve { MeshyError.missingKey }
    }

    public func key() throws -> String { try resolve().key }

    public func save(_ key: String) throws {
        try box.save(
            key,
            emptyError: { MeshyError.missingKey },
            storageError: { LocalSecretStoreError($0.localizedDescription) }
        )
    }

    public func forget() {
        box.forget()
    }
}

// MARK: - API

public enum MeshyTaskKind: String, Sendable, Hashable {
    case textTo3D, imageTo3D

    public var path: String {
        switch self {
        case .textTo3D: "openapi/v2/text-to-3d"
        case .imageTo3D: "openapi/v1/image-to-3d"
        }
    }
}

public enum MeshyModelType: String, Sendable, Codable, CaseIterable, Identifiable {
    case standard, smartTopology = "smart-topology"
    public var id: String { rawValue }
    public var label: String { self == .standard ? "Standard" : "Smart Topology" }
    public var tooltip: String {
        switch self {
        case .standard: "Dense sculpted mesh with fine surface detail"
        case .smartTopology: "Cleaner, lighter mesh with crisp edges and fewer polygons"
        }
    }
}

public struct MeshyTextTo3DRequest: Encodable, Sendable, Equatable {
    public var mode: String
    public var prompt: String?
    public var previewTaskID: String?
    public var modelType: String?
    public var enablePBR: Bool?
    public var targetFormats: [String]

    enum CodingKeys: String, CodingKey {
        case mode, prompt, previewTaskID = "preview_task_id", modelType = "model_type", enablePBR = "enable_pbr"
        case targetFormats = "target_formats"
    }

    public static func preview(prompt: String, modelType: MeshyModelType? = nil) -> Self {
        Self(mode: "preview", prompt: prompt, previewTaskID: nil, modelType: modelType?.rawValue, enablePBR: nil,
             targetFormats: MeshyClient.targetFormats)
    }

    public static func refine(previewTaskID: String) -> Self {
        Self(mode: "refine", prompt: nil, previewTaskID: previewTaskID, modelType: nil, enablePBR: true,
             targetFormats: MeshyClient.targetFormats)
    }
}

public struct MeshyImageTo3DRequest: Encodable, Sendable, Equatable {
    public var imageURL: String
    public var targetFormats: [String]
    public var modelType: String?

    enum CodingKeys: String, CodingKey {
        case imageURL = "image_url", targetFormats = "target_formats", modelType = "model_type"
    }

    public init(imageURL: String, targetFormats: [String] = MeshyClient.targetFormats, modelType: String? = nil) {
        self.imageURL = imageURL
        self.targetFormats = targetFormats
        self.modelType = modelType
    }

    /// `data:image/png;base64,…` from dropped PNG / JPEG artwork.
    public static func dataURI(_ data: Data, pathExtension: String) -> String {
        let mime = ["jpg": "image/jpeg", "jpeg": "image/jpeg"][pathExtension.lowercased()] ?? "image/png"
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }
}

public struct MeshyTask: Decodable, Sendable, Hashable {
    public struct TaskError: Decodable, Sendable, Hashable { public var message: String? }

    public var id: String
    public var status: String
    public var progress: Int
    public var thumbnailURL: URL?
    public var modelURLs: [String: String]
    public var taskError: TaskError?

    enum CodingKeys: String, CodingKey {
        case id, status, progress, thumbnailURL = "thumbnail_url", modelURLs = "model_urls", taskError = "task_error"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        status = try c.decode(String.self, forKey: .status)
        progress = (try? c.decodeIfPresent(Int.self, forKey: .progress)) ?? 0
        thumbnailURL = (try? c.decodeIfPresent(String.self, forKey: .thumbnailURL)).flatMap { $0.flatMap(URL.init(string:)) }
        let urls = (try? c.decodeIfPresent([String: String?].self, forKey: .modelURLs)) ?? nil
        modelURLs = (urls ?? [:]).compactMapValues { $0?.isEmpty == false ? $0 : nil }
        taskError = try? c.decodeIfPresent(TaskError.self, forKey: .taskError)
    }

    public var isFinished: Bool { ["SUCCEEDED", "FAILED", "CANCELED", "EXPIRED"].contains(status) }
    public var succeeded: Bool { status == "SUCCEEDED" }

    /// Best model for `ModelImporter`: OBJ, then USDZ (GLB isn't importable).
    public var preferredModel: (format: String, url: URL)? {
        for format in ["obj", "usdz"] {
            if let raw = modelURLs[format], let url = URL(string: raw) { return (format, url) }
        }
        return nil
    }
}

struct MeshyCreated: Decodable { let result: String }

public struct MeshyClient: Sendable {
    public static let baseURL = URL(string: "https://api.meshy.ai")!
    public static let targetFormats = ["obj", "usdz", "glb"]

    public var session: URLSession
    public var apiKey: @Sendable () async throws -> String
    public var pollInterval: Duration

    public init(session: URLSession = ImageGenClient.secureSession, pollInterval: Duration = .seconds(2),
                apiKey: @escaping @Sendable () async throws -> String = { try MeshyCredentialStore.shared.key() }) {
        self.session = session
        self.pollInterval = pollInterval
        self.apiKey = apiKey
    }

    public static func isValidTaskID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128 else { return false }
        return id.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A) || v == 0x2D || v == 0x5F
        }
    }

    static func redactSecret(_ text: String, secret: String?) -> String {
        guard let secret, secret.count >= 8 else { return text }
        return text.replacingOccurrences(of: secret, with: "[redacted]")
    }

    public static var cacheDirectory: URL { HoloDiscPaths.meshyCache }

    func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> URLRequest {
        let key = try await apiKey()
        var request = URLRequest(url: Self.baseURL.appending(path: path), timeoutInterval: 60)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let rawMsg = (json?["message"] as? String) ?? ""
            let bearer = request.value(forHTTPHeaderField: "Authorization")?
                .replacingOccurrences(of: "Bearer ", with: "")
            throw MeshyError.http(status, Self.redactSecret(rawMsg, secret: bearer))
        }
        return data
    }

    private func create(_ kind: MeshyTaskKind, body: some Encodable) async throws -> String {
        let data = try await send(request(kind.path, method: "POST", body: JSONEncoder().encode(body)))
        guard let id = try? JSONDecoder().decode(MeshyCreated.self, from: data).result,
              Self.isValidTaskID(id) else {
            throw MeshyError.badResponse
        }
        return id
    }

    public func createTextTo3D(_ body: MeshyTextTo3DRequest) async throws -> String {
        try await create(.textTo3D, body: body)
    }

    public func createImageTo3D(_ body: MeshyImageTo3DRequest) async throws -> String {
        try await create(.imageTo3D, body: body)
    }

    public func task(_ kind: MeshyTaskKind, id: String) async throws -> MeshyTask {
        guard Self.isValidTaskID(id) else { throw MeshyError.badResponse }
        let data = try await send(request("\(kind.path)/\(id)"))
        do { return try JSONDecoder().decode(MeshyTask.self, from: data) } catch { throw MeshyError.badResponse }
    }

    /// Poll every `pollInterval` until the task finishes; honours cancellation.
    public func waitForTask(_ kind: MeshyTaskKind, id: String,
                            onUpdate: @Sendable (MeshyTask) async -> Void = { _ in }) async throws -> MeshyTask {
        while true {
            try Task.checkCancellation()
            let current: MeshyTask
            do {
                current = try await task(kind, id: id)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            }
            await onUpdate(current)
            if current.isFinished {
                guard current.succeeded else {
                    throw MeshyError.failed(current.taskError?.message ?? current.status.lowercased())
                }
                return current
            }
            try await Task.sleep(for: pollInterval)
        }
    }

    /// Download the preferred model (OBJ → USDZ) into the cache directory.
    public func downloadModel(_ task: MeshyTask, into directory: URL = MeshyClient.cacheDirectory) async throws -> URL {
        guard let (format, url) = task.preferredModel,
              url.scheme?.lowercased() == "https" else { throw MeshyError.noModel }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), !data.isEmpty, data.count <= 256 * 1024 * 1024 else {
            throw MeshyError.http(status, "model download")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = task.id.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let file = directory.appending(path: "meshy-\(safe.isEmpty ? "model" : safe).\(format)")
        try data.write(to: file, options: .atomic)
        return file
    }
}
