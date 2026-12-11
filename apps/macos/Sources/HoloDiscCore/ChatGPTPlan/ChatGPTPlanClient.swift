import Foundation

/// Access-token source (the locally stored OAuth session, or a stub in tests).
public protocol ChatGPTAccessTokenProviding: Sendable {
    func accessToken(replacing rejected: String?) async throws -> String
    func invalidate(accessToken: String) async throws
}

public struct ChatGPTPlanClient: Sendable {
    public struct Message: Encodable, Sendable {
        public let role: String
        public let content: String
        public let imagePNGs: [Data]

        public init(role: String, content: String, imagePNGs: [Data] = []) {
            self.role = role
            self.content = content
            self.imagePNGs = imagePNGs
        }

        private enum CodingKeys: String, CodingKey {
            case role, content
        }

        private struct ContentPart: Encodable {
            let type: String
            let text: String?
            let image_url: String?
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(role, forKey: .role)
            if imagePNGs.isEmpty {
                try container.encode(content, forKey: .content)
            } else {
                var parts: [ContentPart] = [ContentPart(type: "input_text", text: content, image_url: nil)]
                for png in imagePNGs where !png.isEmpty {
                    parts.append(ContentPart(
                        type: "input_image",
                        text: nil,
                        image_url: "data:image/png;base64,\(png.base64EncodedString())"
                    ))
                }
                try container.encode(parts, forKey: .content)
            }
        }
    }

    public let connection: any ChatGPTAccessTokenProviding
    public var session: URLSession

    public init(connection: any ChatGPTAccessTokenProviding, session: URLSession = ChatGPTNoRedirect.session) {
        self.connection = connection
        self.session = session
    }

    /// First `visibility == "list"` model from GET /v1/models.
    public func model() async throws -> String {
        struct Catalog: Decodable {
            struct Model: Decodable { let slug: String; let visibility: String? }
            let models: [Model]
        }
        let token = try await connection.accessToken(replacing: nil)
        var request = URLRequest(url: ChatGPTAuthorization.resource.appending(path: "models"), timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            let refreshed = try await connection.accessToken(replacing: token)
            request.setValue("Bearer \(refreshed)", forHTTPHeaderField: "Authorization")
            (data, response) = try await session.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                try await connection.invalidate(accessToken: refreshed)
            }
        }
        try Self.check(response, body: data)
        let models = try JSONDecoder().decode(Catalog.self, from: data).models
        guard let model = models.first(where: { $0.visibility == "list" && !$0.slug.isEmpty }) else {
            throw ChatGPTPlanError.noModel
        }
        return model.slug
    }

    /// Streamed POST /v1/responses (stream: true, store: false).
    public func reply(to messages: [Message], model: String, instructions: String,
                      onDelta: @Sendable (String) async -> Void = { _ in }) async throws -> String {
        let token = try await connection.accessToken(replacing: nil)
        do {
            return try await stream(messages, model: model, instructions: instructions, token: token, onDelta: onDelta)
        } catch ChatGPTPlanError.sessionEnded {
            let refreshed = try await connection.accessToken(replacing: token)
            do {
                return try await stream(messages, model: model, instructions: instructions, token: refreshed, onDelta: onDelta)
            } catch ChatGPTPlanError.sessionEnded {
                try await connection.invalidate(accessToken: refreshed)
                throw ChatGPTPlanError.sessionEnded
            }
        }
    }

    public static func request(_ messages: [Message], model: String, instructions: String, token: String) throws -> URLRequest {
        struct Body: Encodable {
            let model: String
            let instructions: String
            let input: [Message]
            let stream = true
            let store = false
        }
        var request = URLRequest(url: ChatGPTAuthorization.resource.appending(path: "responses"), timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Body(model: model, instructions: instructions, input: messages))
        return request
    }

    private func stream(_ messages: [Message], model: String, instructions: String, token: String,
                        onDelta: @Sendable (String) async -> Void) async throws -> String {
        let request = try Self.request(messages, model: model, instructions: instructions, token: token)
        let (bytes, response) = try await session.bytes(for: request)
        if (response as? HTTPURLResponse)?.statusCode != 200 {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count == 8192 { break }
            }
            try Self.check(response, body: data)
        }
        var stream = ChatGPTSSE()
        for try await line in bytes.lines {
            if let answer = try stream.consume(line) { return answer }
            if let delta = stream.lastDelta { await onDelta(delta) }
        }
        throw ChatGPTPlanError.interrupted
    }

    private static func check(_ response: URLResponse, body: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status != 200 else { return }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        throw providerError(code: error?["code"] as? String, status: status)
    }

    public static func providerError(code: String?, status: Int? = nil) -> ChatGPTPlanError {
        if code == "subscription_sharing_usage_limit_exceeded" || status == 429 { return .usageLimit }
        if code == "subscription_sharing_user_not_eligible" || status == 403 { return .planPermission }
        return status == 401 ? .sessionEnded : .unavailable
    }
}

/// `text/event-stream` parser for the Responses API (`response.output_text.delta` …).
public struct ChatGPTSSE: Sendable {
    public private(set) var text = ""
    /// Delta appended by the most recent `consume` call (nil otherwise).
    public private(set) var lastDelta: String?

    public init() {}

    public mutating func consume(_ line: String) throws -> String? {
        lastDelta = nil
        guard line.hasPrefix("data:"),
              let event = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any],
              let type = event["type"] as? String else { return nil }
        switch type {
        case "response.output_text.delta":
            let delta = event["delta"] as? String ?? ""
            text += delta
            lastDelta = delta.isEmpty ? nil : delta
        case "response.output_text.done":
            if text.isEmpty { text = event["text"] as? String ?? "" }
        case "response.completed":
            let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { throw ChatGPTPlanError.interrupted }
            return answer
        case "response.failed", "error":
            let response = event["response"] as? [String: Any]
            let error = response?["error"] as? [String: Any] ?? event
            throw ChatGPTPlanClient.providerError(code: error["code"] as? String)
        case "response.incomplete":
            throw ChatGPTPlanError.interrupted
        default:
            break
        }
        return nil
    }
}
