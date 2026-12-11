import Foundation

/// Supported AI host clients for 1-click MCP connection.
public enum MCPClientTarget: String, CaseIterable, Identifiable, Sendable, Hashable {
    case claudeCode
    case claudeDesktop
    case cursor
    case codex
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .cursor: "Cursor"
        case .codex: "Codex CLI"
        case .antigravity: "Antigravity"
        }
    }

    public var configFormat: String {
        self == .codex ? "TOML" : "JSON"
    }

    public func configURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        switch self {
        case .claudeCode:
            homeDirectory.appending(path: ".claude.json")
        case .claudeDesktop:
            homeDirectory.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
        case .cursor:
            homeDirectory.appending(path: ".cursor/mcp.json")
        case .codex:
            homeDirectory.appending(path: ".codex/config.toml")
        case .antigravity:
            homeDirectory.appending(path: ".gemini/antigravity/mcp_config.json")
        }
    }

    public func detectionPaths(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications")
    ) -> [URL] {
        switch self {
        case .claudeCode:
            [
                homeDirectory.appending(path: ".claude.json"),
                homeDirectory.appending(path: ".claude"),
            ]
        case .claudeDesktop:
            [
                applicationsDirectory.appending(path: "Claude.app"),
                homeDirectory.appending(path: "Library/Application Support/Claude"),
            ]
        case .cursor:
            [
                applicationsDirectory.appending(path: "Cursor.app"),
                homeDirectory.appending(path: ".cursor"),
            ]
        case .codex:
            [
                homeDirectory.appending(path: ".codex"),
                homeDirectory.appending(path: ".codex/config.toml"),
            ]
        case .antigravity:
            [
                homeDirectory.appending(path: ".gemini/antigravity"),
                homeDirectory.appending(path: ".gemini/antigravity/mcp_config.json"),
            ]
        }
    }
}

public struct MCPClientStatus: Sendable, Equatable, Identifiable {
    public let target: MCPClientTarget
    public let isDetected: Bool
    public let isConnected: Bool
    public let configPath: String

    public var id: MCPClientTarget { target }

    public init(target: MCPClientTarget, isDetected: Bool, isConnected: Bool, configPath: String) {
        self.target = target
        self.isDetected = isDetected
        self.isConnected = isConnected
        self.configPath = configPath
    }
}

public enum MCPInstallerError: Error, LocalizedError, Equatable {
    case binaryNotFound
    case invalidExistingConfig(String)
    case writeFailed(String)
    case bundleExportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            "Couldn’t locate the embedded holodisc-mcp executable inside HoloDisc.app."
        case .invalidExistingConfig(let detail):
            "Existing MCP config couldn’t be parsed (\(detail))."
        case .writeFailed(let detail):
            "Couldn’t update MCP client configuration (\(detail))."
        case .bundleExportFailed(let detail):
            "Couldn’t export HoloDisc.mcpb bundle (\(detail))."
        }
    }
}

/// Manages 1-click connection, disconnection, status detection, `~/.local/bin`
/// CLI symlinking, Cursor deep-links, and `.mcpb` MCP Bundle export for
/// `holodisc-mcp`.
public struct HoloDiscMCPInstaller: Sendable {
    public static let serverKey = "holodisc"

    public let homeDirectory: URL
    public let applicationsDirectory: URL
    public let executablePathOverride: String?

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications"),
        executablePathOverride: String? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.applicationsDirectory = applicationsDirectory
        self.executablePathOverride = executablePathOverride
    }

    /// Resolves the `holodisc-mcp` binary path, preferring the executable bundled
    /// right next to the running `HoloDisc` app binary.
    public func resolvedBinaryPath() -> String {
        if let override = executablePathOverride, !override.isEmpty {
            return override
        }
        let fm = FileManager.default
        if let sibling = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appending(path: "holodisc-mcp"),
           fm.isExecutableFile(atPath: sibling.path) {
            return sibling.path
        }
        let candidates = [
            "/Applications/HoloDisc.app/Contents/MacOS/holodisc-mcp",
            homeDirectory.appending(path: "Applications/HoloDisc.app/Contents/MacOS/holodisc-mcp").path,
            homeDirectory.appending(path: ".local/bin/holodisc-mcp").path,
        ]
        if let found = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            return found
        }
        return "/Applications/HoloDisc.app/Contents/MacOS/holodisc-mcp"
    }

    public func isBinaryAvailable() -> Bool {
        FileManager.default.isExecutableFile(atPath: resolvedBinaryPath())
    }

    public func status(for target: MCPClientTarget) -> MCPClientStatus {
        let fm = FileManager.default
        let configURL = target.configURL(homeDirectory: homeDirectory)
        let detected = target.detectionPaths(
            homeDirectory: homeDirectory,
            applicationsDirectory: applicationsDirectory
        ).contains { fm.fileExists(atPath: $0.path) }
        let connected = isConnected(target: target, configURL: configURL)
        return MCPClientStatus(
            target: target,
            isDetected: detected || connected,
            isConnected: connected,
            configPath: configURL.path
        )
    }

    public func allStatuses() -> [MCPClientStatus] {
        MCPClientTarget.allCases.map { status(for: $0) }
    }

    /// Connects a client in one click by atomically upserting `holodisc` into its
    /// native MCP configuration file without disturbing other servers or settings.
    public func connect(_ target: MCPClientTarget, readOnly: Bool = false) throws {
        guard isBinaryAvailable() else {
            throw MCPInstallerError.binaryNotFound
        }
        let command = resolvedBinaryPath()
        let args = readOnly ? ["--read-only"] : []
        let url = target.configURL(homeDirectory: homeDirectory)
        if target == .codex {
            try upsertCodexTOML(at: url, command: command, args: args)
        } else {
            try upsertJSONConfig(at: url, command: command, args: args)
        }
    }

    /// Removes the `holodisc` entry from a client's MCP config without disturbing
    /// any other entries.
    public func disconnect(_ target: MCPClientTarget) throws {
        let url = target.configURL(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if target == .codex {
            try removeCodexTOML(at: url)
        } else {
            try removeJSONConfig(at: url)
        }
    }

    /// Connects every detected client on this Mac in one click. Returns the
    /// targets that were connected.
    @discardableResult
    public func connectAllDetected(readOnly: Bool = false) throws -> [MCPClientTarget] {
        var connected: [MCPClientTarget] = []
        for st in allStatuses() where st.isDetected {
            try connect(st.target, readOnly: readOnly)
            connected.append(st.target)
        }
        return connected
    }

    /// Creates or updates `~/.local/bin/holodisc-mcp` pointing at the bundled binary.
    @discardableResult
    public func installCLISymlink() throws -> URL {
        let binary = resolvedBinaryPath()
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            throw MCPInstallerError.binaryNotFound
        }
        let binDir = homeDirectory.appending(path: ".local/bin", directoryHint: .isDirectory)
        let linkURL = binDir.appending(path: "holodisc-mcp")
        do {
            try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: linkURL.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
                try FileManager.default.removeItem(at: linkURL)
            }
            try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: binary)
            return linkURL
        } catch {
            throw MCPInstallerError.writeFailed(error.localizedDescription)
        }
    }

    /// Native Cursor 1-click deep link (`cursor://anysphere.cursor-deeplink/mcp/install?...`).
    public func cursorDeepLinkURL(readOnly: Bool = false) -> URL? {
        let entry: [String: Any] = [
            "command": resolvedBinaryPath(),
            "args": readOnly ? ["--read-only"] : [String](),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else {
            return nil
        }
        let base64 = data.base64EncodedString()
        var components = URLComponents()
        components.scheme = "cursor"
        components.host = "anysphere.cursor-deeplink"
        components.path = "/mcp/install"
        components.queryItems = [
            URLQueryItem(name: "name", value: Self.serverKey),
            URLQueryItem(name: "config", value: base64),
        ]
        return components.url
    }

    /// Copyable standard `mcpServers` JSON snippet for any MCP-compatible client.
    public func jsonConfigSnippet(readOnly: Bool = false) -> String {
        let obj: [String: Any] = [
            "mcpServers": [
                Self.serverKey: [
                    "command": resolvedBinaryPath(),
                    "args": readOnly ? ["--read-only"] : [String](),
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// Copyable Claude Code CLI command (`claude mcp add ...`).
    public func claudeCodeCommand(readOnly: Bool = false) -> String {
        let path = resolvedBinaryPath()
        let safePattern = #"^[A-Za-z0-9_./:-]+$"#
        let quoted: String
        if path.range(of: safePattern, options: .regularExpression) != nil {
            quoted = path
        } else {
            quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let tail = readOnly ? " --read-only" : ""
        return "claude mcp add --transport stdio --scope user \(Self.serverKey) -- \(quoted)\(tail)"
    }

    /// Exports a standard MCP Bundle (`.mcpb`) ZIP archive containing `manifest.json`
    /// and the compiled `server/holodisc-mcp` binary for double-click installation in
    /// Claude Desktop and other `.mcpb`-compatible hosts.
    public func exportMCPBundle(to destinationURL: URL, readOnly: Bool = false) throws {
        let binaryPath = resolvedBinaryPath()
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binaryPath) else {
            throw MCPInstallerError.binaryNotFound
        }

        let staging = fm.temporaryDirectory.appending(path: "holodisc-mcpb-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }

        do {
            let serverDir = staging.appending(path: "server", directoryHint: .isDirectory)
            try fm.createDirectory(at: serverDir, withIntermediateDirectories: true)
            let bundledBinary = serverDir.appending(path: "holodisc-mcp")
            try fm.copyItem(at: URL(fileURLWithPath: binaryPath), to: bundledBinary)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledBinary.path)

            let manifest: [String: Any] = [
                "manifest_version": "0.3",
                "name": "holodisc",
                "display_name": "HoloDisc Studio",
                "version": HoloDiscMCPServer.serverVersion,
                "description": "Headless 3D hologram Blu-ray studio: design discs, render optical diffraction previews, export hybrid ISOs, and burn BD-R discs.",
                "author": [
                    "name": "HoloDisc",
                    "url": "https://www.holodisc.app",
                ],
                "server": [
                    "type": "binary",
                    "entry_point": "server/holodisc-mcp",
                    "mcp_config": [
                        "command": "${__dirname}/server/holodisc-mcp",
                        "args": readOnly ? ["--read-only"] : [String](),
                    ],
                ],
                "compatibility": [
                    "platforms": ["darwin"],
                ],
            ]
            let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try manifestData.write(to: staging.appending(path: "manifest.json"), options: .atomic)

            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-c", "-k", "--sequesterRsrc", staging.path, destinationURL.path]
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                throw MCPInstallerError.bundleExportFailed("ditto exited with status \(proc.terminationStatus)")
            }
        } catch let error as MCPInstallerError {
            throw error
        } catch {
            throw MCPInstallerError.bundleExportFailed(error.localizedDescription)
        }
    }

    // MARK: - Config Persistence Helpers

    private func isConnected(target: MCPClientTarget, configURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: configURL) else { return false }
        if target == .codex {
            let text = String(decoding: data, as: UTF8.self)
            return text.range(of: #"(?m)^\s*\[mcp_servers\.holodisc\]\s*$"#, options: .regularExpression) != nil
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else {
            return false
        }
        return servers[Self.serverKey] != nil
    }

    private func upsertJSONConfig(at url: URL, command: String, args: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MCPInstallerError.invalidExistingConfig("\(url.lastPathComponent) root is not a JSON object")
                }
                root = parsed
            }
        }

        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers[Self.serverKey] = [
            "command": command,
            "args": args,
        ]
        root["mcpServers"] = servers

        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writeAtomically(encoded, to: url)
    }

    private func removeJSONConfig(at url: URL) throws {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty,
              var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = root["mcpServers"] as? [String: Any] else {
            return
        }
        guard servers.removeValue(forKey: Self.serverKey) != nil else { return }
        root["mcpServers"] = servers
        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writeAtomically(encoded, to: url)
    }

    private func upsertCodexTOML(at url: URL, command: String, args: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing: String
        if fm.fileExists(atPath: url.path) {
            do {
                existing = try String(contentsOf: url, encoding: .utf8)
            } catch {
                throw MCPInstallerError.invalidExistingConfig("Could not read \(url.lastPathComponent): \(error.localizedDescription)")
            }
        } else {
            existing = ""
        }
        let stripped = stripTOMLSection(named: "mcp_servers.\(Self.serverKey)", from: existing)
        let escapedCmd = tomlEscape(command)
        let argsList = args.map { "\"\(tomlEscape($0))\"" }.joined(separator: ", ")
        let section = """
        [mcp_servers.\(Self.serverKey)]
        command = "\(escapedCmd)"
        args = [\(argsList)]
        """
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = trimmed.isEmpty ? section + "\n" : trimmed + "\n\n" + section + "\n"
        try writeAtomically(Data(updated.utf8), to: url)
    }

    private func removeCodexTOML(at url: URL) throws {
        let existing: String
        do {
            existing = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw MCPInstallerError.invalidExistingConfig("Could not read \(url.lastPathComponent): \(error.localizedDescription)")
        }
        let stripped = stripTOMLSection(named: "mcp_servers.\(Self.serverKey)", from: existing)
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = trimmed.isEmpty ? "" : trimmed + "\n"
        try writeAtomically(Data(updated.utf8), to: url)
    }

    private func stripTOMLSection(named sectionName: String, from text: String) -> String {
        let targetHeader = "[\(sectionName)]"
        let targetPrefix = "[\(sectionName)."
        var out: [String] = []
        var skipping = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = stripTOMLComment(String(line)).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                if trimmed == targetHeader || trimmed.hasPrefix(targetPrefix) {
                    skipping = true
                    continue
                } else {
                    skipping = false
                }
            }
            if !skipping {
                out.append(String(line))
            }
        }
        return out.joined(separator: "\n")
    }

    private func stripTOMLComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        for (idx, ch) in line.enumerated() {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "#" && !inDouble && !inSingle {
                return String(line.prefix(idx))
            }
        }
        return line
    }

    private func tomlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func writeAtomically(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let existingMode: Int? = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        let targetMode = existingMode ?? 0o600
        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        do {
            try data.write(to: tmp, options: .atomic)
            try fm.setAttributes([.posixPermissions: targetMode], ofItemAtPath: tmp.path)
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                // Handle a dangling symlink at the destination path before moving the new file into place.
                if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
                    try fm.removeItem(at: url)
                }
                try fm.moveItem(at: tmp, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw MCPInstallerError.writeFailed(error.localizedDescription)
        }
    }
}
