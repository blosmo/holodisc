import Foundation

// MARK: - Subscription Providers (Antigravity, Codex, Claude)

/// Local subscription-backed AI CLI providers users can connect to HoloDisc
/// using their own existing Antigravity, Codex (ChatGPT), or Claude subscriptions.
public enum AgentSubscriptionProvider: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case antigravity
    case codex
    case claude

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    public var subscriptionLabel: String {
        switch self {
        case .antigravity: "Google AI / Antigravity"
        case .codex: "ChatGPT Plus / Pro"
        case .claude: "Claude Pro / Max"
        }
    }

    public var executableName: String {
        switch self {
        case .antigravity: "agy"
        case .codex: "codex"
        case .claude: "claude"
        }
    }

    public var symbol: String {
        switch self {
        case .antigravity: "sparkles.rectangle.stack"
        case .codex: "terminal"
        case .claude: "brain.head.profile"
        }
    }

    /// Official shell command to sign into the user's subscription in Terminal.
    public var loginCommand: String {
        switch self {
        case .antigravity: "agy"
        case .codex: "codex login"
        case .claude: "claude auth login"
        }
    }

    /// Documentation / install link shown when the CLI is not installed yet.
    public var installURL: URL {
        switch self {
        case .antigravity: URL(string: "https://antigravity.google")!
        case .codex: URL(string: "https://github.com/openai/codex")!
        case .claude: URL(string: "https://docs.anthropic.com/en/docs/claude-code")!
        }
    }

    /// Curated model options (empty string = CLI default / account best model).
    public var modelChoices: [(id: String, label: String)] {
        switch self {
        case .antigravity:
            [
                ("", "Auto"),
                ("gemini-4-carbon", "Gemini 4 Carbon"),
                ("gemini-4-neon", "Gemini 4 Neon"),
                ("gemini-4-hydrogen", "Gemini 4 Hydrogen"),
            ]
        case .codex:
            [
                ("", "Auto"),
                ("gpt-6.2-sol", "Sol 6.2"),
                ("gpt-6.3-astra", "Astra 6.3"),
            ]
        case .claude:
            [
                ("", "Auto"),
                ("claude-sonnet-5-6", "Sonnet 5.6"),
                ("claude-opus-5-6", "Opus 5.6"),
                ("claude-fable-5-2", "Fable 5.2"),
            ]
        }
    }

    /// Maps saved or legacy model identifiers cleanly onto a valid `modelChoices` tag.
    public func normalizedModelOverride(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if modelChoices.contains(where: { $0.id == trimmed }) { return trimmed }
        switch (self, trimmed.lowercased()) {
        case (.antigravity, let s) where s.contains("carbon"): return "gemini-4-carbon"
        case (.antigravity, let s) where s.contains("neon"): return "gemini-4-neon"
        case (.antigravity, let s) where s.contains("hydrogen"): return "gemini-4-hydrogen"
        case (.codex, let s) where s.contains("sol"): return "gpt-6.2-sol"
        case (.codex, let s) where s.contains("astra"): return "gpt-6.3-astra"
        case (.claude, let s) where s.contains("sonnet"): return "claude-sonnet-5-6"
        case (.claude, let s) where s.contains("opus"): return "claude-opus-5-6"
        case (.claude, let s) where s.contains("fable"): return "claude-fable-5-2"
        default: return ""
        }
    }
}

// MARK: - Status & Preferences

public struct AgentSubscriptionStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case checking
        case connected(detail: String)
        case signedOut(detail: String)
        case notInstalled
        case error(String)
    }

    public var provider: AgentSubscriptionProvider
    public var state: State
    public var executablePath: String?
    public var version: String?

    public init(provider: AgentSubscriptionProvider, state: State,
                executablePath: String? = nil, version: String? = nil) {
        self.provider = provider
        self.state = state
        self.executablePath = executablePath
        self.version = version
    }

    public var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    public var badgeText: String {
        switch state {
        case .checking: "Checking…"
        case .connected(let detail): detail.isEmpty ? "Connected" : detail
        case .signedOut(let detail): detail.isEmpty ? "Not signed in" : detail
        case .notInstalled: "CLI not found"
        case .error: "Check failed"
        }
    }
}

public struct AgentSubscriptionConfig: Codable, Sendable, Equatable {
    public var enabledForReview: Bool
    public var modelOverride: String
    public var customExecutablePath: String

    public init(enabledForReview: Bool = true, modelOverride: String = "", customExecutablePath: String = "") {
        self.enabledForReview = enabledForReview
        self.modelOverride = modelOverride
        self.customExecutablePath = customExecutablePath
    }
}

/// Persists non-secret subscription CLI preferences (`enabledForReview`, model override, optional custom path)
/// in `HoloDiscPaths.applicationSupport()/agent_subscriptions.json`. OAuth tokens stay strictly inside each
/// official CLI's own subscription store and are never read or stored by HoloDisc.
public final class AgentSubscriptionStore: Sendable {
    public static let shared = AgentSubscriptionStore()

    private let fileURLProvider: @Sendable () -> URL

    public init(fileURL: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let fileURL {
            self.fileURLProvider = { fileURL }
        } else {
            self.fileURLProvider = {
                HoloDiscPaths.applicationSupport(environment: environment).appending(path: "agent_subscriptions.json")
            }
        }
    }

    public var fileURL: URL { fileURLProvider() }

    public func config(for provider: AgentSubscriptionProvider) -> AgentSubscriptionConfig {
        let url = fileURLProvider()
        return CanonicalFileLockRegistry.withLock(for: url) {
            loadAllUnlocked(from: url)[provider.rawValue] ?? AgentSubscriptionConfig()
        }
    }

    public func save(_ config: AgentSubscriptionConfig, for provider: AgentSubscriptionProvider) {
        let url = fileURLProvider()
        CanonicalFileLockRegistry.withLock(for: url) {
            var all: [String: AgentSubscriptionConfig]
            switch AtomicSecureFile.readJSON([String: AgentSubscriptionConfig].self, from: url) {
            case .missing:
                all = [:]
            case .loaded(let decoded):
                all = decoded
            case .unreadable:
                // Never overwrite a corrupt or temporarily unreadable config file with a partial map.
                return
            }
            all[provider.rawValue] = config
            try? AtomicSecureFile.writeJSON(all, to: url, excludeFromBackup: false)
        }
    }

    public func allConfigs() -> [AgentSubscriptionProvider: AgentSubscriptionConfig] {
        let url = fileURLProvider()
        return CanonicalFileLockRegistry.withLock(for: url) {
            let raw = loadAllUnlocked(from: url)
            var out: [AgentSubscriptionProvider: AgentSubscriptionConfig] = [:]
            for provider in AgentSubscriptionProvider.allCases {
                out[provider] = raw[provider.rawValue] ?? AgentSubscriptionConfig()
            }
            return out
        }
    }

    private func loadAllUnlocked(from url: URL) -> [String: AgentSubscriptionConfig] {
        guard case .loaded(let decoded) = AtomicSecureFile.readJSON([String: AgentSubscriptionConfig].self, from: url) else {
            return [:]
        }
        // A saved version that is no longer offered moves to the current one. An alias such as "opus" has no version.
        return Dictionary(uniqueKeysWithValues: decoded.map { key, saved in
            var config = saved
            if saved.modelOverride.contains(where: \.isNumber),
               let current = AgentSubscriptionProvider(rawValue: key)?.normalizedModelOverride(saved.modelOverride), !current.isEmpty {
                config.modelOverride = current
            }
            return (key, config)
        })
    }
}

// MARK: - Process Runner Abstraction (Testable & Cancellation-Safe)

public struct AgentProcessOutput: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public protocol AgentProcessRunner: Sendable {
    func run(
        executablePath: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        stdinText: String?,
        timeoutSeconds: Double
    ) async throws -> AgentProcessOutput
}

private final class ProcessOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outData = Data()
    private var errData = Data()
    private var timedOut = false

    func setStdout(_ d: Data) { lock.withLock { outData = d } }
    func setStderr(_ d: Data) { lock.withLock { errData = d } }
    func markTimedOut() { lock.withLock { timedOut = true } }
    func snapshot(exitCode: Int32) -> AgentProcessOutput {
        lock.withLock {
            AgentProcessOutput(
                exitCode: exitCode,
                stdout: String(decoding: outData, as: UTF8.self),
                stderr: String(decoding: errData, as: UTF8.self),
                timedOut: timedOut
            )
        }
    }
}

/// Real Foundation `Process` runner that drains stdout/stderr concurrently (preventing pipe deadlocks),
/// enforces a strict timeout, and terminates the child cleanly if the Swift `Task` is canceled.
public struct FoundationAgentProcessRunner: AgentProcessRunner {
    public init() {}

    private final class RunningProcessHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func attach(_ proc: Process) -> Bool {
            lock.withLock {
                if cancelled { return false }
                process = proc
                return true
            }
        }

        func cancel() {
            let proc: Process? = lock.withLock {
                cancelled = true
                return process
            }
            if let proc, proc.isRunning {
                proc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                }
            }
        }
    }

    public func run(
        executablePath: String,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        stdinText: String?,
        timeoutSeconds: Double
    ) async throws -> AgentProcessOutput {
        let handle = RunningProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(label: "org.holodisc.agent-cli.\(UUID().uuidString)", qos: .userInitiated)
                queue.async {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: executablePath)
                    proc.arguments = arguments
                    proc.environment = environment
                    if let workingDirectory { proc.currentDirectoryURL = workingDirectory }

                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    let inPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe
                    proc.standardInput = inPipe

                    guard handle.attach(proc) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let box = ProcessOutputBox()
                    let readGroup = DispatchGroup()

                    do {
                        try proc.run()
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }

                    if let stdinText, let data = stdinText.data(using: .utf8) {
                        try? inPipe.fileHandleForWriting.write(contentsOf: data)
                    }
                    try? inPipe.fileHandleForWriting.close()

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        box.setStdout(outPipe.fileHandleForReading.readDataToEndOfFile())
                        readGroup.leave()
                    }

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        box.setStderr(errPipe.fileHandleForReading.readDataToEndOfFile())
                        readGroup.leave()
                    }

                    let deadline = DispatchTime.now() + max(1.0, timeoutSeconds)
                    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                    timer.schedule(deadline: deadline)
                    timer.setEventHandler {
                        if proc.isRunning {
                            box.markTimedOut()
                            proc.terminate()
                            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                                if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                            }
                        }
                    }
                    timer.resume()

                    proc.waitUntilExit()
                    timer.cancel()
                    readGroup.wait()

                    continuation.resume(returning: box.snapshot(exitCode: proc.terminationStatus))
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }
}

// MARK: - Subscription Manager

public enum AgentSubscriptionError: Error, LocalizedError, Equatable {
    case notInstalled(AgentSubscriptionProvider)
    case signedOut(AgentSubscriptionProvider, String)
    case timedOut(AgentSubscriptionProvider, Double)
    case failed(AgentSubscriptionProvider, String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let p):
            "\(p.displayName) CLI (\(p.executableName)) was not found. Install it or set its path in Settings (⌘,)."
        case .signedOut(let p, let detail):
            "\(p.displayName) is not signed in\(detail.isEmpty ? "" : " (\(detail))"). Connect it in Settings (⌘,)."
        case .timedOut(let p, let sec):
            "\(p.displayName) timed out after \(Int(sec))s."
        case .failed(let p, let msg):
            "\(p.displayName) failed: \(msg)"
        }
    }
}

/// Discovers, verifies, and executes local subscription CLIs (Antigravity, Codex, Claude).
public struct AgentSubscriptionManager: Sendable {
    public let store: AgentSubscriptionStore
    public let runner: any AgentProcessRunner
    public let environment: [String: String]
    public let homeDirectory: String

    public init(
        store: AgentSubscriptionStore = .shared,
        runner: any AgentProcessRunner = FoundationAgentProcessRunner(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.store = store
        self.runner = runner
        self.environment = environment
        self.homeDirectory = homeDirectory
    }

    /// Standard macOS search directories so Finder-launched `.app` bundles locate CLIs
    /// even when the user's login shell `PATH` is not inherited by LaunchServices.
    /// Relative `PATH` segments (such as `.`) are ignored to prevent cwd binary hijacking.
    public var searchDirectories: [String] {
        var dirs: [String] = []
        if let envPath = environment["PATH"] {
            dirs.append(contentsOf: envPath.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") })
        }
        dirs.append(contentsOf: [
            "\(homeDirectory)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(homeDirectory)/.npm-global/bin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.cargo/bin",
            "\(homeDirectory)/.volta/bin",
            "/Applications/Antigravity.app/Contents/Resources/app/bin",
            "/usr/bin",
            "/bin",
        ])
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// API-key environment variables stripped before spawning local subscription CLIs so
    /// unrelated credentials never leak into third-party agent processes.
    private static let strippedSecretEnvKeys: Set<String> = [
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "AI_GATEWAY_API_KEY",
        "VERCEL_AI_GATEWAY_API_KEY",
        "MESHY_API_KEY",
        "OPENAI_API_KEY",
        "ANTHROPIC_API_KEY",
        "ANTIGRAVITY_API_KEY",
    ]

    /// Enriched environment passed to child CLIs so Node/Homebrew/Antigravity helpers resolve cleanly
    /// while stripping sensitive API keys from the inherited environment.
    public var childEnvironment: [String: String] {
        var env = environment
        for key in Self.strippedSecretEnvKeys {
            env.removeValue(forKey: key)
        }
        env["PATH"] = searchDirectories.joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        return env
    }

    /// Validates a user-configured CLI model override so flag-like or shell-hostile strings are rejected.
    public static func isValidModelIdentifier(_ model: String) -> Bool {
        guard !model.isEmpty, model.count <= 128, !model.hasPrefix("-") else { return false }
        return model.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x2E || v == 0x2F || v == 0x3A || v == 0x5F
        }
    }

    /// Resolves the executable path for `provider` (custom override first, then standard search paths).
    public func resolveExecutable(for provider: AgentSubscriptionProvider) -> String? {
        let cfg = store.config(for: provider)
        let custom = cfg.customExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) { return expanded }
        }
        for dir in searchDirectories {
            let candidate = (dir as NSString).appendingPathComponent(provider.executableName)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// Probes all three subscription providers in parallel.
    public func checkAllStatuses() async -> [AgentSubscriptionProvider: AgentSubscriptionStatus] {
        await withTaskGroup(of: AgentSubscriptionStatus.self) { group in
            for provider in AgentSubscriptionProvider.allCases {
                group.addTask { await self.checkStatus(for: provider) }
            }
            var result: [AgentSubscriptionProvider: AgentSubscriptionStatus] = [:]
            for await status in group {
                result[status.provider] = status
            }
            return result
        }
    }

    /// Probes installation and active subscription login status for one provider.
    public func checkStatus(for provider: AgentSubscriptionProvider) async -> AgentSubscriptionStatus {
        guard let path = resolveExecutable(for: provider) else {
            return AgentSubscriptionStatus(provider: provider, state: .notInstalled)
        }
        do {
            switch provider {
            case .claude:
                let out = try await runner.run(
                    executablePath: path,
                    arguments: ["auth", "status"],
                    workingDirectory: nil,
                    environment: childEnvironment,
                    stdinText: nil,
                    timeoutSeconds: 8
                )
                return Self.parseClaudeAuthStatus(output: out, executablePath: path)

            case .codex:
                let out = try await runner.run(
                    executablePath: path,
                    arguments: ["login", "status"],
                    workingDirectory: nil,
                    environment: childEnvironment,
                    stdinText: nil,
                    timeoutSeconds: 8
                )
                return Self.parseCodexLoginStatus(output: out, executablePath: path)

            case .antigravity:
                let out = try await runner.run(
                    executablePath: path,
                    arguments: ["usage"],
                    workingDirectory: nil,
                    environment: childEnvironment,
                    stdinText: nil,
                    timeoutSeconds: 10
                )
                return Self.parseAntigravityStatus(output: out, executablePath: path)
            }
        } catch {
            return AgentSubscriptionStatus(
                provider: provider,
                state: .error(error.localizedDescription),
                executablePath: path
            )
        }
    }

    /// Executes a headless prompt against a connected subscription CLI, optionally attaching images
    /// (for visual review) and/or a JSON Schema file.
    public func runPrompt(
        provider: AgentSubscriptionProvider,
        prompt: String,
        imageURLs: [URL] = [],
        additionalReadableDir: URL? = nil,
        jsonSchema: String? = nil,
        modelOverride: String? = nil,
        effort: String? = nil,
        timeoutSeconds: Double = 150
    ) async throws -> String {
        guard let execPath = resolveExecutable(for: provider) else {
            throw AgentSubscriptionError.notInstalled(provider)
        }
        let cfg = store.config(for: provider)
        let model = (modelOverride ?? cfg.modelOverride).trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty && !Self.isValidModelIdentifier(model) {
            throw AgentSubscriptionError.failed(provider, "Invalid model identifier “\(model)”.")
        }

        let scratchDir = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-agent-\(provider.rawValue)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        var args: [String] = []
        var outputFile: URL?

        switch provider {
        case .codex:
            args = ["exec", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral", "--color", "never"]
            if !model.isEmpty { args += ["-m", model] }
            for img in imageURLs {
                args += ["-i", img.path]
            }
            if let jsonSchema {
                let schemaURL = scratchDir.appending(path: "schema.json")
                try jsonSchema.write(to: schemaURL, atomically: true, encoding: .utf8)
                args += ["--output-schema", schemaURL.path]
            }
            let outURL = scratchDir.appending(path: "last_message.txt")
            outputFile = outURL
            args += ["-o", outURL.path, "--", prompt]

        case .claude:
            args = ["--print", "--output-format", "text", "--no-session-persistence", "--permission-mode", "dontAsk"]
            if !model.isEmpty { args += ["--model", model] }
            var readableDirs: [String] = []
            if let dir = additionalReadableDir { readableDirs.append(dir.path) }
            for img in imageURLs {
                let dir = img.deletingLastPathComponent().path
                if !readableDirs.contains(dir) { readableDirs.append(dir) }
            }
            for dir in readableDirs {
                args += ["--add-dir", dir]
            }
            if !imageURLs.isEmpty || additionalReadableDir != nil {
                args += ["--allowedTools", "Read"]
            } else {
                args += ["--tools", ""]
            }
            // Terminate variadic options (--add-dir / --allowedTools) before the positional prompt.
            args += ["--", prompt]

        case .antigravity:
            let outputFormat = jsonSchema != nil ? "json" : "text"
            args = ["--sandbox", "--mode", "plan", "--output-format", outputFormat, "--disable-slash-commands"]
            if !model.isEmpty { args += ["--model", model] }
            if let effort, !effort.isEmpty, Self.isValidModelIdentifier(effort) { args += ["--effort", effort] }
            if let jsonSchema {
                let schemaURL = scratchDir.appending(path: "schema.json")
                try jsonSchema.write(to: schemaURL, atomically: true, encoding: .utf8)
                args += ["--json-schema", schemaURL.path]
            }
            var readableDirs: [String] = []
            if let dir = additionalReadableDir { readableDirs.append(dir.path) }
            for img in imageURLs {
                let dir = img.deletingLastPathComponent().path
                if !readableDirs.contains(dir) { readableDirs.append(dir) }
            }
            for dir in readableDirs {
                args += ["--add-dir", dir]
            }
            // In `agy`, `--print` takes the prompt as its argument value; placing flags after `--print`
            // causes `--print` to consume the next flag (e.g. `--output-format`) as the prompt.
            args += ["--print", prompt]
        }

        let output = try await runner.run(
            executablePath: execPath,
            arguments: args,
            workingDirectory: additionalReadableDir ?? scratchDir,
            environment: childEnvironment,
            stdinText: nil,
            timeoutSeconds: timeoutSeconds
        )

        if output.timedOut {
            throw AgentSubscriptionError.timedOut(provider, timeoutSeconds)
        }

        if let outputFile,
           let fileText = try? String(contentsOf: outputFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !fileText.isEmpty {
            return fileText
        }

        let cleanStdout = Self.stripANSI(output.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanStderr = Self.stripANSI(output.stderr).trimmingCharacters(in: .whitespacesAndNewlines)

        if output.exitCode == 0 && !cleanStdout.isEmpty {
            if provider == .antigravity && jsonSchema != nil {
                return Self.unwrapAntigravityJSONEnvelope(cleanStdout)
            }
            return cleanStdout
        }

        let combined = [cleanStderr, cleanStdout].filter { !$0.isEmpty }.joined(separator: "\n")
        let lower = combined.lowercased()
        if lower.contains("not logged in") || lower.contains("login") || lower.contains("authenticate") || lower.contains("unauthorized") {
            throw AgentSubscriptionError.signedOut(provider, Self.firstMeaningfulLine(combined))
        }
        throw AgentSubscriptionError.failed(
            provider,
            combined.isEmpty ? "exit code \(output.exitCode)" : Self.firstMeaningfulLine(combined)
        )
    }

    // MARK: - Auth Status Parsers (Pure & Unit-Tested)

    public static func parseClaudeAuthStatus(output: AgentProcessOutput, executablePath: String) -> AgentSubscriptionStatus {
        let clean = stripANSI(output.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = clean.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let loggedIn = (json["loggedIn"] as? Bool) ?? false
            if loggedIn {
                let sub = (json["subscriptionType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let method = (json["authMethod"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label: String
                if !sub.isEmpty {
                    label = "Connected · \(sub.capitalized)"
                } else if !method.isEmpty {
                    label = "Connected · \(method)"
                } else {
                    label = "Connected"
                }
                return AgentSubscriptionStatus(provider: .claude, state: .connected(detail: label), executablePath: executablePath)
            }
            return AgentSubscriptionStatus(provider: .claude, state: .signedOut(detail: "Not signed in"), executablePath: executablePath)
        }
        if output.exitCode == 0 && clean.lowercased().contains("logged in") {
            return AgentSubscriptionStatus(provider: .claude, state: .connected(detail: "Connected"), executablePath: executablePath)
        }
        return AgentSubscriptionStatus(
            provider: .claude,
            state: .signedOut(detail: "Not signed in"),
            executablePath: executablePath
        )
    }

    public static func parseCodexLoginStatus(output: AgentProcessOutput, executablePath: String) -> AgentSubscriptionStatus {
        let combined = stripANSI(output.stdout + "\n" + output.stderr)
        let lower = combined.lowercased()
        if output.exitCode == 0 && lower.contains("logged in") {
            if lower.contains("chatgpt") {
                return AgentSubscriptionStatus(provider: .codex, state: .connected(detail: "Connected · ChatGPT"), executablePath: executablePath)
            }
            if lower.contains("api") {
                return AgentSubscriptionStatus(provider: .codex, state: .connected(detail: "Connected · API"), executablePath: executablePath)
            }
            return AgentSubscriptionStatus(provider: .codex, state: .connected(detail: "Connected"), executablePath: executablePath)
        }
        return AgentSubscriptionStatus(provider: .codex, state: .signedOut(detail: "Not signed in"), executablePath: executablePath)
    }

    public static func parseAntigravityStatus(output: AgentProcessOutput, executablePath: String) -> AgentSubscriptionStatus {
        let combined = stripANSI(output.stdout + "\n" + output.stderr)
        let lower = combined.lowercased()
        if output.exitCode == 0 && (lower.contains("quota:") || lower.contains("remaining") || lower.contains("gemini-")) {
            if let pct = firstPercentage(in: combined) {
                return AgentSubscriptionStatus(
                    provider: .antigravity,
                    state: .connected(detail: "Connected · \(pct) quota"),
                    executablePath: executablePath
                )
            }
            return AgentSubscriptionStatus(provider: .antigravity, state: .connected(detail: "Connected"), executablePath: executablePath)
        }
        if lower.contains("login") || lower.contains("sign in") || lower.contains("not authenticated") || lower.contains("unauthorized") {
            return AgentSubscriptionStatus(provider: .antigravity, state: .signedOut(detail: "Not signed in"), executablePath: executablePath)
        }
        if output.timedOut {
            return AgentSubscriptionStatus(provider: .antigravity, state: .error("Status check timed out"), executablePath: executablePath)
        }
        return AgentSubscriptionStatus(
            provider: .antigravity,
            state: .signedOut(detail: firstMeaningfulLine(combined).isEmpty ? "Not signed in" : firstMeaningfulLine(combined)),
            executablePath: executablePath
        )
    }

    /// Strips ANSI CSI escape sequences and carriage-return spinner noise from CLI output.
    public static func stripANSI(_ raw: String) -> String {
        let noANSI = raw.replacingOccurrences(
            of: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )
        // Collapse spinner frames separated by \r by keeping the final segment on each line.
        return noANSI
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                let parts = line.split(separator: "\r", omittingEmptySubsequences: true)
                return parts.last.map(String.init) ?? ""
            }
            .joined(separator: "\n")
    }

    private static func firstPercentage(in text: String) -> String? {
        guard let range = text.range(of: #"\b\d{1,3}%"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    private static func firstMeaningfulLine(_ text: String) -> String {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    /// Unwraps `agy --output-format json --json-schema ...` envelopes (`structured_output` or `response`)
    /// into the raw structured JSON payload expected by downstream parsers.
    static func unwrapAntigravityJSONEnvelope(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return raw
        }
        if let structured = obj["structured_output"],
           !(structured is NSNull),
           JSONSerialization.isValidJSONObject(structured),
           let encoded = try? JSONSerialization.data(withJSONObject: structured, options: []),
           let str = String(data: encoded, encoding: .utf8) {
            return str
        }
        if let response = obj["response"] as? String {
            let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return raw
    }
}
