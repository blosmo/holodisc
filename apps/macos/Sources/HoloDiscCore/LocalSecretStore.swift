import Darwin
import Foundation

/// Errors thrown when local `0600` credential storage cannot be written.
public struct LocalSecretStoreError: Error, LocalizedError, Equatable {
    public var message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { "Couldn’t save local credentials (\(message))." }
}

/// File-backed owner-only (`0600`) credential store in `HoloDiscPaths.credentialsFile`.
///
/// Open-source ad-hoc-signed macOS builds cannot keep stable Keychain ACLs across rebuilds
/// without triggering repeated login-keychain password prompts. Storing user-provided API keys
/// and OAuth tokens in an atomic `0600` JSON file inside Application Support avoids Keychain
/// popups, requires zero third-party secret managers, and automatically isolates under
/// `HOLODISC_SUPPORT_DIR` during tests and headless verification.
public final class LocalSecretStore: Sendable {
    public static let shared = LocalSecretStore()

    private let fileURLProvider: @Sendable () -> URL

    public init(fileURL: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let fileURL {
            self.fileURLProvider = { fileURL }
        } else {
            self.fileURLProvider = { HoloDiscPaths.credentialsFile(environment: environment) }
        }
    }

    public var fileURL: URL { fileURLProvider() }

    public func read(key: String) -> String? {
        let url = fileURLProvider()
        return CanonicalFileLockRegistry.withLock(for: url) {
            guard case .loaded(let map) = AtomicSecureFile.readJSON([String: String].self, from: url),
                  let raw = map[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return raw
        }
    }

    public func write(_ value: String, forKey key: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LocalSecretStoreError("value is empty") }
        let url = fileURLProvider()
        try CanonicalFileLockRegistry.withLock(for: url) {
            var map = try loadMapForMutationUnlocked(from: url)
            map[key] = trimmed
            try AtomicSecureFile.writeJSON(map, to: url, excludeFromBackup: true)
        }
    }

    public func delete(key: String) {
        let url = fileURLProvider()
        CanonicalFileLockRegistry.withLock(for: url) {
            guard case .loaded(var map) = AtomicSecureFile.readJSON([String: String].self, from: url) else { return }
            guard map.removeValue(forKey: key) != nil else { return }
            if map.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                try? AtomicSecureFile.writeJSON(map, to: url, excludeFromBackup: true)
            }
        }
    }

    public func readJSON<Value: Decodable>(_ type: Value.Type, forKey key: String) throws -> Value? {
        let url = fileURLProvider()
        let encoded: String? = CanonicalFileLockRegistry.withLock(for: url) {
            guard case .loaded(let map) = AtomicSecureFile.readJSON([String: String].self, from: url) else {
                return nil
            }
            return map[key]
        }
        guard let encoded, let data = Data(base64Encoded: encoded) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    public func writeJSON<Value: Encodable>(_ value: Value, forKey key: String) throws {
        let data = try JSONEncoder().encode(value)
        try write(data.base64EncodedString(), forKey: key)
    }

    private func loadMapForMutationUnlocked(from url: URL) throws -> [String: String] {
        switch AtomicSecureFile.readJSON([String: String].self, from: url) {
        case .missing:
            return [:]
        case .loaded(let map):
            return map
        case .unreadable(let reason):
            throw LocalSecretStoreError("existing credentials file is unreadable: \(reason)")
        }
    }
}
