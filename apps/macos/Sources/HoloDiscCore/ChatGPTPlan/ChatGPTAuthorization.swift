import CryptoKit
import Foundation
import Security

// Loopback PKCE + dynamic client registration flow for Sign in with ChatGPT.
public struct ChatGPTAuthorization: Sendable {
    public static let issuer = URL(string: "https://auth.openai.com")!
    public static let resource = URL(string: "https://api.openai.com/v1")!
    public static let callbackPath = "/auth/callback"
    public static let callbackScheme = "holodisc-siwc"
    public static let registrationClientID = "dynamic_agent_client"
    public static let agentNameHint = "HoloDisc"
    public static let planScope = "chatgpt.tokens.use.direct"
    public static let scopes = "openid profile email offline_access resource.invoke " + planScope

    public let state: String
    public let nonce: String
    public let verifier: String
    public let redirectURI: String
    public let hostID: String
    public let clientID: String?
    public let idTokenHint: String?

    public init(redirectURI: String, hostID: String, clientID: String?, idTokenHint: String?,
                state: String = ChatGPTAuthorization.randomToken(), nonce: String = ChatGPTAuthorization.randomToken(),
                verifier: String = ChatGPTAuthorization.randomToken()) {
        self.redirectURI = redirectURI
        self.hostID = hostID
        self.clientID = clientID
        self.idTokenHint = idTokenHint
        self.state = state
        self.nonce = nonce
        self.verifier = verifier
    }

    /// PKCE S256 challenge for the verifier.
    public var codeChallenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    public var url: URL {
        var parts = URLComponents(url: Self.issuer.appending(path: "api/accounts/authorize"), resolvingAgainstBaseURL: false)!
        var parameters = [
            "response_type": "code", "client_id": clientID ?? Self.registrationClientID, "scope": Self.scopes,
            "redirect_uri": redirectURI, "ext_agent_host_id": hostID, "state": state, "nonce": nonce,
            "resource": Self.resource.absoluteString, "code_challenge_method": "S256", "code_challenge": codeChallenge,
        ]
        if clientID == nil { parameters["agent_name_hint"] = Self.agentNameHint }
        else { parameters["id_token_hint"] = idTokenHint }
        parts.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return parts.url!
    }

    public struct Callback: Equatable, Sendable {
        public let code: String
        public let clientID: String
    }

    // Unrelated requests and mismatched state leave the sign-in listener waiting.
    public func callback(_ target: String) throws -> Callback? {
        guard target.hasPrefix("\(Self.callbackPath)?"),
              let parts = URLComponents(string: "http://127.0.0.1\(target)"), parts.fragment == nil,
              let items = parts.queryItems else { return nil }
        let fields = Dictionary(grouping: items, by: \.name)
        guard fields["state"]?.count == 1, fields["state"]?.first?.value == state else { return nil }
        guard ["code", "client_id", "error"].allSatisfy({ (fields[$0]?.count ?? 0) <= 1 }) else {
            throw ChatGPTPlanError.signIn
        }
        if let error = fields["error"]?.first?.value {
            throw error == "access_denied" ? ChatGPTPlanError.canceled : ChatGPTPlanError.signIn
        }
        let returned = fields["client_id"]?.first?.value
        guard let code = fields["code"]?.first?.value, !code.isEmpty,
              let issued = clientID ?? returned, !issued.isEmpty, issued != Self.registrationClientID,
              returned == nil || returned == issued else { throw ChatGPTPlanError.signIn }
        return Callback(code: code, clientID: issued)
    }

    public static func randomToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<48).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func decodeBase64URL(_ raw: Substring) -> Data? {
        let value = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: value + String(repeating: "=", count: (4 - value.count % 4) % 4))
    }
}

public enum ChatGPTPlanError: LocalizedError, Equatable, Sendable {
    case signIn, canceled, storage, planPermission, sessionEnded, unavailable, usageLimit, noModel, interrupted

    public var errorDescription: String? {
        switch self {
        case .signIn: "Couldn’t connect to ChatGPT. Try again."
        case .canceled: "ChatGPT sign-in was canceled."
        case .storage: "Couldn’t save your ChatGPT connection locally."
        case .planPermission: "ChatGPT plan access is unavailable for this account."
        case .sessionEnded: "Your ChatGPT session ended. Sign in again to continue."
        case .unavailable: "ChatGPT is unavailable right now. Try again."
        case .usageLimit: "ChatGPT usage limit reached."
        case .noModel: "Your ChatGPT account has no models available for HoloDisc."
        case .interrupted: "The reply was interrupted. Try again."
        }
    }
}

public struct ChatGPTIDToken: Decodable, Sendable {
    let iss: String
    let aud: Audience
    let exp: Double
    let nonce: String?
    let sub: String
    let azp: String?

    struct Audience: Decodable, Sendable {
        let values: [String]
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) { values = [value] }
            else { values = try container.decode([String].self) }
        }
    }

    public struct KeySet: Decodable, Sendable {
        public struct Key: Decodable, Sendable {
            let kid: String
            let kty: String
            let alg: String?
            let n: String?
            let e: String?
        }
        let keys: [Key]
    }

    /// Exact RS256 verification against OpenAI's JWKS; returns the subject.
    public static func verify(_ jwt: String, keys: KeySet, clientID: String, nonce: String) throws -> String {
        struct Header: Decodable { let alg: String; let kid: String }
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = ChatGPTAuthorization.decodeBase64URL(parts[0]),
              let header = try? JSONDecoder().decode(Header.self, from: headerData), header.alg == "RS256",
              let jwk = keys.keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" && ($0.alg == nil || $0.alg == "RS256") }),
              let key = rsaKey(jwk), let data = ChatGPTAuthorization.decodeBase64URL(parts[1]),
              let signature = ChatGPTAuthorization.decodeBase64URL(parts[2]),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let claims = try? JSONDecoder().decode(Self.self, from: data),
              claims.iss == ChatGPTAuthorization.issuer.absoluteString,
              claims.aud.values.contains(clientID),
              claims.aud.values.count == 1 || claims.azp == clientID,
              claims.azp == nil || claims.azp == clientID,
              claims.exp.isFinite, claims.exp > Date.now.timeIntervalSince1970 - 60,
              claims.nonce == nonce, !claims.sub.isEmpty else { throw ChatGPTPlanError.signIn }
        return claims.sub
    }

    private static func rsaKey(_ key: KeySet.Key) -> SecKey? {
        guard let n = key.n.flatMap({ ChatGPTAuthorization.decodeBase64URL($0[...]) }), n.count >= 256,
              let e = key.e.flatMap({ ChatGPTAuthorization.decodeBase64URL($0[...]) }), !e.isEmpty else { return nil }
        let body = integer(n) + integer(e)
        let der = Data([0x30]) + length(body.count) + body
        return SecKeyCreateWithData(der as CFData, [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ] as CFDictionary, nil)
    }

    private static func integer(_ value: Data) -> Data {
        var bytes = Data(value.drop(while: { $0 == 0 }))
        if bytes.isEmpty || (bytes[bytes.startIndex] & 0x80) != 0 { bytes.insert(0, at: 0) }
        return Data([0x02]) + length(bytes.count) + bytes
    }

    private static func length(_ size: Int) -> Data {
        if size < 128 { return Data([UInt8(size)]) }
        var size = size
        var bytes = [UInt8]()
        while size > 0 {
            bytes.insert(UInt8(truncatingIfNeeded: size), at: 0)
            size >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}
