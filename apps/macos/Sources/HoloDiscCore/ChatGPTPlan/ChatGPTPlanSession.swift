import Foundation

// Keep credentials and mixtape prompts out of caches, cookies and redirected requests.
public final class ChatGPTNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config, delegate: ChatGPTNoRedirect(), delegateQueue: nil)
    }()

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

public struct ChatGPTPlanTokens: Decodable, Sendable {
    public let accessToken: String
    public let idToken: String?
    public let refreshToken: String?
    public let expiresIn: Double?
    public let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", idToken = "id_token", refreshToken = "refresh_token"
        case expiresIn = "expires_in", scope
    }

    public func allowsPlanUse(assumingPreviouslyGranted: Bool = false) -> Bool {
        scope?.split(separator: " ").contains(Substring(ChatGPTAuthorization.planScope)) ?? assumingPreviouslyGranted
    }
}

public struct ChatGPTOAuthClient: Sendable {
    public var session: URLSession = ChatGPTNoRedirect.session

    public init(session: URLSession = ChatGPTNoRedirect.session) { self.session = session }

    private struct Discovery: Decodable {
        let issuer: String
        let jwksURI: URL
        let revocationEndpoint: URL?
        enum CodingKeys: String, CodingKey {
            case issuer, jwksURI = "jwks_uri", revocationEndpoint = "revocation_endpoint"
        }
    }

    public func tokens(clientID: String, fields: [String: String]) async throws -> ChatGPTPlanTokens {
        var fields = fields
        fields["client_id"] = clientID
        fields["resource"] = ChatGPTAuthorization.resource.absoluteString
        let url = ChatGPTAuthorization.issuer.appending(path: "api/accounts/oauth/token")
        let (data, response) = try await session.data(for: Self.formRequest(url, fields: fields))
        guard let http = response as? HTTPURLResponse else { throw ChatGPTPlanError.unavailable }
        if http.statusCode == 200 {
            let tokens = try JSONDecoder().decode(ChatGPTPlanTokens.self, from: data)
            guard !tokens.accessToken.isEmpty else { throw ChatGPTPlanError.signIn }
            return tokens
        }
        struct Reply: Decodable { let error: String }
        let code = (try? JSONDecoder().decode(Reply.self, from: data))?.error
        switch code {
        case "invalid_grant", "invalid_refresh_token", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused":
            throw ChatGPTPlanError.sessionEnded
        default:
            throw http.statusCode >= 500 ? ChatGPTPlanError.unavailable : ChatGPTPlanError.signIn
        }
    }

    public func subject(idToken: String, clientID: String, nonce: String) async throws -> String {
        let discovery = try await discovery()
        guard Self.isAuthOrigin(discovery.jwksURI) else { throw ChatGPTPlanError.signIn }
        let (data, response) = try await session.data(from: discovery.jwksURI)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ChatGPTPlanError.unavailable }
        let keys = try JSONDecoder().decode(ChatGPTIDToken.KeySet.self, from: data)
        return try ChatGPTIDToken.verify(idToken, keys: keys, clientID: clientID, nonce: nonce)
    }

    public func revoke(refreshToken: String, clientID: String) async -> Bool {
        guard let endpoint = try? await discovery().revocationEndpoint, Self.isAuthOrigin(endpoint),
              let (_, response) = try? await session.data(for: Self.formRequest(endpoint, fields: [
                  "client_id": clientID, "token": refreshToken, "token_type_hint": "refresh_token",
              ])) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    private func discovery() async throws -> Discovery {
        let endpoint = ChatGPTAuthorization.issuer.appending(path: ".well-known/openid-configuration")
        let (data, response) = try await session.data(from: endpoint)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ChatGPTPlanError.unavailable }
        let discovery = try JSONDecoder().decode(Discovery.self, from: data)
        guard discovery.issuer == ChatGPTAuthorization.issuer.absoluteString else { throw ChatGPTPlanError.signIn }
        return discovery
    }

    private static func isAuthOrigin(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == ChatGPTAuthorization.issuer.host && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil
    }

    public static func formRequest(_ url: URL, fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(fields.sorted(by: { $0.key < $1.key }).map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
        return request
    }
}

/// Local owner-only (`0600`) storage for the ChatGPT session grant and host ID.
/// Uses `LocalSecretStore` (`credentials.json` inside `HoloDiscPaths.applicationSupport()`)
/// so ad-hoc open-source builds never trigger macOS Keychain ACL password prompts.
public struct ChatGPTPlanStore: Sendable {
    public static let defaultAccountPrefix = "chatgpt"
    private let secrets: LocalSecretStore
    public let accountPrefix: String

    public init(fileURL: URL? = nil, accountPrefix: String = ChatGPTPlanStore.defaultAccountPrefix) {
        self.secrets = LocalSecretStore(fileURL: fileURL)
        self.accountPrefix = accountPrefix
    }

    public func read<Value: Decodable>(_ type: Value.Type, account: String) throws -> Value? {
        try secrets.readJSON(type, forKey: slot(account))
    }

    public func save(_ value: some Encodable, account: String) throws {
        do {
            try secrets.writeJSON(value, forKey: slot(account))
        } catch {
            throw ChatGPTPlanError.storage
        }
    }

    public func delete(account: String) {
        secrets.delete(key: slot(account))
    }

    private func slot(_ account: String) -> String {
        "\(accountPrefix)_\(account)"
    }
}

public actor ChatGPTPlanSession: ChatGPTAccessTokenProviding {
    private struct Grant: Codable {
        var accessToken: String
        var refreshToken: String
        var idToken: String
        var expires: Date
    }

    private struct Connection: Codable {
        let clientID: String
        let subject: String
        var grant: Grant?
    }

    private let store: ChatGPTPlanStore
    private let oauth: ChatGPTOAuthClient
    private var refreshing: Task<String, Error>?
    private var signingOut = false

    public init(store: ChatGPTPlanStore = .init(), oauth: ChatGPTOAuthClient = .init()) {
        self.store = store
        self.oauth = oauth
    }

    public var connected: Bool { (try? connection()?.grant) != nil }

    public func authorization(port: UInt16) throws -> ChatGPTAuthorization {
        let hostID: String
        if let saved = try store.read(String.self, account: "host-id") {
            hostID = saved
        } else {
            hostID = "urn:uuid:\(UUID().uuidString.lowercased())"
            try store.save(hostID, account: "host-id")
        }
        let existing = try connection()
        return ChatGPTAuthorization(redirectURI: "http://127.0.0.1:\(port)\(ChatGPTAuthorization.callbackPath)",
                                    hostID: hostID, clientID: existing?.clientID, idTokenHint: existing?.grant?.idToken)
    }

    public func exchange(_ callback: ChatGPTAuthorization.Callback, authorization: ChatGPTAuthorization) async throws {
        let tokens = try await oauth.tokens(clientID: callback.clientID, fields: [
            "grant_type": "authorization_code", "code": callback.code,
            "redirect_uri": authorization.redirectURI, "code_verifier": authorization.verifier,
        ])
        guard tokens.allowsPlanUse() else { throw ChatGPTPlanError.planPermission }
        guard let idToken = tokens.idToken, let refresh = tokens.refreshToken, !refresh.isEmpty else { throw ChatGPTPlanError.signIn }
        let subject = try await oauth.subject(idToken: idToken, clientID: callback.clientID, nonce: authorization.nonce)
        if let existing = try connection(), existing.subject != subject { throw ChatGPTPlanError.signIn }
        try Task.checkCancellation()
        let grant = Grant(accessToken: tokens.accessToken, refreshToken: refresh, idToken: idToken,
                          expires: Date.now.addingTimeInterval(tokens.expiresIn ?? 3600))
        try save(Connection(clientID: callback.clientID, subject: subject, grant: grant))
    }

    public func accessToken(replacing rejected: String? = nil) async throws -> String {
        guard !signingOut, let connection = try connection(), let grant = connection.grant else {
            throw ChatGPTPlanError.sessionEnded
        }
        if let refreshing { return try await refreshing.value }
        if grant.accessToken != rejected, grant.expires.timeIntervalSinceNow > 120 { return grant.accessToken }
        let task = Task { try await self.rotate(connection, grant: grant) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    public func invalidate(accessToken: String) throws {
        guard var connection = try connection(), connection.grant?.accessToken == accessToken else { return }
        connection.grant = nil
        try save(connection)
    }

    public func disconnect() async throws -> Bool {
        signingOut = true
        defer { signingOut = false }
        // Wait for an already-started refresh so revocation uses the latest token.
        if let refreshing { _ = try? await refreshing.value }
        guard var connection = try connection(), let grant = connection.grant else { return true }
        connection.grant = nil
        try save(connection)
        return await oauth.revoke(refreshToken: grant.refreshToken, clientID: connection.clientID)
    }

    private func rotate(_ connection: Connection, grant: Grant) async throws -> String {
        do {
            let tokens = try await oauth.tokens(clientID: connection.clientID, fields: [
                "grant_type": "refresh_token", "refresh_token": grant.refreshToken,
            ])
            guard tokens.allowsPlanUse(assumingPreviouslyGranted: true) else { throw ChatGPTPlanError.sessionEnded }
            var connection = connection
            connection.grant = Grant(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken ?? grant.refreshToken,
                                     idToken: grant.idToken, expires: Date.now.addingTimeInterval(tokens.expiresIn ?? 3600))
            try save(connection)
            return tokens.accessToken
        } catch ChatGPTPlanError.sessionEnded {
            try invalidate(accessToken: grant.accessToken)
            throw ChatGPTPlanError.sessionEnded
        }
    }

    private func connection() throws -> Connection? {
        try store.read(Connection.self, account: "connection")
    }

    private func save(_ connection: Connection) throws {
        try store.save(connection, account: "connection")
    }
}
