import Foundation
import Testing
@testable import HoloDiscCore

@Suite("ChatGPT sign-in + Mixtape curator")
struct ChatGPTMixtapeTests {
    @Test func pkceChallengeMatchesRFC7636() {
        let auth = ChatGPTAuthorization(redirectURI: "http://127.0.0.1:5555/auth/callback", hostID: "urn:uuid:host",
                                        clientID: nil, idTokenHint: nil,
                                        verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(auth.codeChallenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let items = URLComponents(url: auth.url, resolvingAgainstBaseURL: false)!.queryItems!
        let q = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(auth.url.host == "auth.openai.com" && auth.url.path == "/api/accounts/authorize")
        #expect(q["client_id"] == "dynamic_agent_client")
        #expect(q["agent_name_hint"] == "HoloDisc")
        #expect(q["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(q["resource"] == "https://api.openai.com/v1")
        #expect(q["code_challenge_method"] == "S256")
        #expect(q["code_challenge"] == auth.codeChallenge)
        #expect(q["ext_agent_host_id"] == "urn:uuid:host")
        #expect(q["state"] == auth.state && q["nonce"] == auth.nonce && q["id_token_hint"] == nil)
        #expect(q["redirect_uri"] == "http://127.0.0.1:5555/auth/callback")
        // Fresh random state / nonce / verifier per attempt.
        let other = ChatGPTAuthorization(redirectURI: "x", hostID: "h", clientID: nil, idTokenHint: nil)
        #expect(other.state != auth.state && other.verifier.count >= 43)
        // Re-auth carries the registered client + id_token_hint instead of the name hint.
        let again = ChatGPTAuthorization(redirectURI: "x", hostID: "h", clientID: "client-9", idTokenHint: "idt")
        let q2 = Dictionary(uniqueKeysWithValues: URLComponents(url: again.url, resolvingAgainstBaseURL: false)!
            .queryItems!.map { ($0.name, $0.value ?? "") })
        #expect(q2["client_id"] == "client-9" && q2["id_token_hint"] == "idt" && q2["agent_name_hint"] == nil)
        #expect(ChatGPTAuthorization.callbackScheme == "holodisc-siwc")
        #expect(ChatGPTPlanStore().accountPrefix == "chatgpt")
    }

    @Test func loopbackCallbackParsing() throws {
        let auth = ChatGPTAuthorization(redirectURI: "http://127.0.0.1:1/auth/callback", hostID: "h", clientID: nil,
                                        idTokenHint: nil, state: "s1")
        #expect(try auth.callback("/auth/callback?code=abc&state=s1&client_id=dyn-1") == .init(code: "abc", clientID: "dyn-1"))
        #expect(try auth.callback("/favicon.ico") == nil)
        #expect(try auth.callback("/auth/callback?code=abc&state=WRONG&client_id=dyn-1") == nil)
        #expect(throws: ChatGPTPlanError.canceled) { try auth.callback("/auth/callback?error=access_denied&state=s1") }
        #expect(throws: ChatGPTPlanError.signIn) { try auth.callback("/auth/callback?code=abc&state=s1") }
        #expect(throws: ChatGPTPlanError.signIn) {
            try auth.callback("/auth/callback?code=abc&state=s1&client_id=dynamic_agent_client")
        }
        #expect(throws: ChatGPTPlanError.signIn) { try auth.callback("/auth/callback?code=a&code=b&state=s1&client_id=c") }
        let known = ChatGPTAuthorization(redirectURI: "x", hostID: "h", clientID: "c1", idTokenHint: nil, state: "s2")
        #expect(try known.callback("/auth/callback?code=z&state=s2") == .init(code: "z", clientID: "c1"))
        #expect(throws: ChatGPTPlanError.signIn) { try known.callback("/auth/callback?code=z&state=s2&client_id=other") }
    }

    @Test func idTokenRejectsUnsignedTokens() {
        let header = ChatGPTAuthorization.base64URL(Data(#"{"alg":"none","kid":"k"}"#.utf8))
        let body = ChatGPTAuthorization.base64URL(Data(#"{"iss":"https://auth.openai.com","aud":"c","exp":9999999999,"nonce":"n","sub":"u"}"#.utf8))
        let keys = try! JSONDecoder().decode(ChatGPTIDToken.KeySet.self, from: Data(#"{"keys":[]}"#.utf8))
        #expect(throws: ChatGPTPlanError.signIn) { try ChatGPTIDToken.verify("\(header).\(body).", keys: keys, clientID: "c", nonce: "n") }
    }

    @Test func sseDeltaParser() throws {
        var sse = ChatGPTSSE()
        #expect(try sse.consume("event: response.output_text.delta") == nil)
        #expect(try sse.consume(#"data: {"type":"response.output_text.delta","delta":"{\"volume"}"#) == nil)
        #expect(sse.lastDelta == #"{"volume"#)
        #expect(try sse.consume(#"data: {"type":"response.output_text.delta","delta":"Name\":1}"}"#) == nil)
        #expect(try sse.consume("") == nil && sse.lastDelta == nil)
        #expect(try sse.consume(#"data: {"type":"response.completed"}"#) == #"{"volumeName":1}"#)

        var failing = ChatGPTSSE()
        #expect(throws: ChatGPTPlanError.usageLimit) {
            try failing.consume(#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#)
        }
        var cut = ChatGPTSSE()
        #expect(throws: ChatGPTPlanError.interrupted) { try cut.consume(#"data: {"type":"response.incomplete"}"#) }
        var done = ChatGPTSSE()
        _ = try done.consume(#"data: {"type":"response.output_text.done","text":"whole"}"#)
        #expect(try done.consume(#"data: {"type":"response.completed"}"#) == "whole")
    }

    static let blueprintJSON = """
    {
      "volumeName": "Tokyo Drive '98",
      "subtitle": "Neon rain on the Shuto expressway",
      "hero3DPrompt": "chrome koi fish sculpture, liquid metal, coiled",
      "centerShapeFallback": "Crescent",
      "topArcText": "TOKYO DRIVE 98",
      "bottomArcText": "SIDE A · NIGHT",
      "recommendedAnimation": { "preset": "Wave", "frameCount": 6 },
      "linerNotesMarkdown": "# Tokyo Drive\\nTilt under a flashlight.",
      "tracklistText": "01. Night Cruiser — Midnight Loop (dreamy)\\n02. Koi Static — Rain Shift (glitch)",
      "mediaCrates": [
        { "folder": "Audio", "items": [ { "title": "Midnight Loop", "detail": "city-pop synth" } ] },
        { "folder": "/Video/", "items": [ "Glitch tunnel visualizer" ] },
        { "folder": "3D", "items": [] }
      ]
    }
    """

    @Test func mixtapeBlueprintDecoding() throws {
        let fenced = "Here you go:\n```json\n\(Self.blueprintJSON)\n```"
        let bp = try MixtapeCurator.parse(fenced)
        #expect(bp.volumeName == "TOKYO_DRIVE_98")
        #expect(bp.centerShape == .crescent)
        #expect(bp.recommendedAnimation.motion == .wave && bp.recommendedAnimation.frames == 6)
        #expect(bp.mediaCrates.count == 3)
        #expect(bp.mediaCrates[0].crate == .audio && bp.mediaCrates[0].items[0].title == "Midnight Loop")
        #expect(bp.mediaCrates[1].crate == .video && bp.mediaCrates[1].items[0].title == "Glitch tunnel visualizer")
        #expect(bp.mediaCrates[2].crate == .threeD)
        #expect(bp.tracklistText.contains("02. Koi Static"))
        #expect(throws: ChatGPTPlanError.interrupted) { try MixtapeCurator.parse("no json here") }

        #expect(MixtapeCurator.isoSafeVolumeName("Été à Tokyo — 1998!!") == "ETE_A_TOKYO_1998")
        #expect(MixtapeCurator.isoSafeVolumeName("***") == "HOLODISC_MIXTAPE")
        #expect(MixtapeCurator.isoSafeVolumeName(String(repeating: "A", count: 50)).count == 32)

        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "holodisc-v2-mixtape-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try MixtapeCurator.writeDocuments(bp, into: dir)
        #expect(files.map(\.lastPathComponent) == ["LINER_NOTES.md", "TRACKLIST.txt"])
        #expect(try String(contentsOf: files[1], encoding: .utf8).hasPrefix("01. Night Cruiser"))
    }

    @Test func curateWithMockedResponsesAPI() async throws {
        let tokens = StubTokens()
        let sse = Self.sseBody(for: Self.blueprintJSON)
        let (session, id) = MockURLProtocol.session { request in
            let path = request.url!.path
            if path == "/v1/models" {
                let n = tokens.modelCalls.increment()
                if n == 1 { return (401, Data(#"{"error":{"code":"token_expired"}}"#.utf8), [:]) }
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
                return (200, Data(#"{"models":[{"slug":"hidden","visibility":"hide"},{"slug":"gpt-plan","visibility":"list"}]}"#.utf8), [:])
            }
            if path == "/v1/responses" {
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: Any]
                #expect(body["model"] as? String == "gpt-plan")
                #expect(body["stream"] as? Bool == true && body["store"] as? Bool == false)
                #expect((body["instructions"] as? String)?.contains("volumeName") == true)
                #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
                return (200, Data(sse.utf8), ["Content-Type": "text/event-stream"])
            }
            return (404, Data(), [:])
        }
        let client = ChatGPTPlanClient(connection: tokens, session: session)
        let deltas = Counter()
        let bp = try await MixtapeCurator.curate(prompt: "90s Tokyo drive", client: client) { _ in _ = deltas.increment() }
        #expect(bp.volumeName == "TOKYO_DRIVE_98")
        #expect(deltas.value > 3, "streamed deltas")
        #expect(tokens.rotations.value == 1, "401 rotated the access token once")
        #expect(MockURLProtocol.requests(id).map { $0.url!.path } == ["/v1/models", "/v1/models", "/v1/responses"])
    }

    @Test func providerErrorMapping() {
        #expect(ChatGPTPlanClient.providerError(code: nil, status: 429) == .usageLimit)
        #expect(ChatGPTPlanClient.providerError(code: "subscription_sharing_user_not_eligible") == .planPermission)
        #expect(ChatGPTPlanClient.providerError(code: nil, status: 401) == .sessionEnded)
        #expect(ChatGPTPlanClient.providerError(code: nil, status: 500) == .unavailable)
    }

    static func sseBody(for text: String) -> String {
        var out = "event: response.created\ndata: {\"type\":\"response.created\"}\n\n"
        var chunk = ""
        for (i, ch) in text.enumerated() {
            chunk.append(ch)
            if chunk.count == 40 || i == text.count - 1 {
                let payload = try! JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": chunk])
                out += "event: response.output_text.delta\ndata: \(String(decoding: payload, as: UTF8.self))\n\n"
                chunk = ""
            }
        }
        return out + "event: response.completed\ndata: {\"type\":\"response.completed\"}\n\n"
    }
}

final class StubTokens: ChatGPTAccessTokenProviding, @unchecked Sendable {
    let rotations = Counter()
    let modelCalls = Counter()
    func accessToken(replacing rejected: String?) async throws -> String {
        if rejected != nil {
            _ = rotations.increment()
            return "fresh"
        }
        return rotations.value > 0 ? "fresh" : "stale"
    }
    func invalidate(accessToken: String) async throws {}
}
