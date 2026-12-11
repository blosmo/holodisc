import AppKit
import AuthenticationServices
import Foundation
import HoloDiscCore
import Network

/// Sign in with ChatGPT for macOS: loopback OAuth (`NWListener` on 127.0.0.1 +
/// `ASWebAuthenticationSession`) anchored to the key `NSWindow`.
@MainActor
final class ChatGPTSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private var listener: NWListener?
    private var browser: ASWebAuthenticationSession?
    private var listening: CheckedContinuation<UInt16, Error>?
    private var returning: CheckedContinuation<ChatGPTAuthorization.Callback, Error>?
    private var authorization: ChatGPTAuthorization?

    init?(window: NSWindow?) {
        guard let window else { return nil }
        anchor = window
    }

    func run(session: ChatGPTPlanSession) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        // Keep the system browser and callback listener scoped to this sign-in.
        defer { stop() }
        let callback = try await withTaskCancellationHandler {
            let port = try await start(listener)
            let authorization = try await session.authorization(port: port)
            self.authorization = authorization
            try Task.checkCancellation()
            return try await openBrowser(authorization.url)
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
        stop()
        guard let authorization else { throw ChatGPTPlanError.signIn }
        try await session.exchange(callback, authorization: authorization)
    }

    private func start(_ listener: NWListener) async throws -> UInt16 {
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = listener?.port?.rawValue, port > 0 { self.finishListening(.success(port)) }
                    else { self.finishListening(.failure(ChatGPTPlanError.signIn)) }
                case .failed:
                    self.finishListening(.failure(ChatGPTPlanError.signIn))
                    self.finishBrowser(.failure(ChatGPTPlanError.signIn))
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { connection.cancel(); return }
                connection.start(queue: .main)
                self.readRequest(connection)
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listening = continuation
            listener.start(queue: .main)
        }
    }

    private func openBrowser(_ url: URL) async throws -> ChatGPTAuthorization.Callback {
        try await withCheckedThrowingContinuation { continuation in
            returning = continuation
            // OpenAI returns to the loopback listener. The browser completion observes dismissal.
            let completion: ASWebAuthenticationSession.CompletionHandler = { [weak self] _, error in
                let canceled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                Task { @MainActor in
                    self?.finishBrowser(.failure(canceled ? ChatGPTPlanError.canceled : ChatGPTPlanError.signIn))
                }
            }
            let browser: ASWebAuthenticationSession
            if #available(macOS 14.4, *) {
                browser = ASWebAuthenticationSession(url: url, callback: .customScheme(ChatGPTAuthorization.callbackScheme),
                                                     completionHandler: completion)
            } else {
                browser = ASWebAuthenticationSession(url: url, callbackURLScheme: ChatGPTAuthorization.callbackScheme,
                                                     completionHandler: completion)
            }
            browser.presentationContextProvider = self
            self.browser = browser
            if !browser.start() { finishBrowser(.failure(ChatGPTPlanError.signIn)) }
        }
    }

    private func readRequest(_ connection: NWConnection, received: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, error == nil, self.listener != nil else { connection.cancel(); return }
                let request = received + (data ?? Data())
                if let end = request.range(of: Data([13, 10]))?.lowerBound {
                    self.handleRequest(String(decoding: request[..<end], as: UTF8.self), connection: connection)
                } else if !complete, request.count < 16_384 {
                    self.readRequest(connection, received: request)
                } else {
                    connection.cancel()
                }
            }
        }
    }

    private func handleRequest(_ line: String, connection: NWConnection) {
        let fields = line.split(separator: " ")
        let result: Result<ChatGPTAuthorization.Callback?, Error>
        if fields.count == 3, fields[0] == "GET", returning != nil, let authorization {
            result = Result { try authorization.callback(String(fields[1])) }
        } else {
            result = .success(nil)
        }
        let status: String
        let message: String
        switch result {
        case .success(.some(let callback)):
            status = "200 OK"
            message = "Connected — return to HoloDisc to finish."
            finishBrowser(.success(callback))
        case .success(nil):
            status = "404 Not Found"
            message = "Open HoloDisc to sign in."
        case .failure(let error):
            status = "400 Bad Request"
            message = "Return to HoloDisc to try again."
            finishBrowser(.failure(error))
        }
        let page = "<!doctype html><meta name=viewport content='width=device-width'><title>HoloDisc</title>"
            + "<body style='background:#07080B;color:#E6EBF2;font:15px -apple-system;padding:32px'><p>\(message)</p>"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(page.utf8.count)\r\n\r\n\(page)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finishListening(_ result: Result<UInt16, Error>) {
        let continuation = listening
        listening = nil
        continuation?.resume(with: result)
    }

    private func finishBrowser(_ result: Result<ChatGPTAuthorization.Callback, Error>) {
        let continuation = returning
        returning = nil
        continuation?.resume(with: result)
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        finishListening(.failure(CancellationError()))
        finishBrowser(.failure(CancellationError()))
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { anchor }
    }
}
