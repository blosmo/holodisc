import Darwin
import Foundation
import os

/// Reusable CAS-revision-guarded credential cache backed by environment variables
/// and an optional `0600` local secret store. Eliminates stale read/forget races
/// across `ImageGenCredentialStore`, `AIGatewayCredentialStore`,
/// `GeminiCredentialStore`, and `MeshyCredentialStore`.
final class CachedCredentialBox<Source: Sendable>: Sendable {
    struct Storage: Sendable {
        var read: @Sendable () -> String?
        var write: @Sendable (String) throws -> Void
        var delete: @Sendable () -> Void
    }

    private struct State: Sendable {
        var cached: (key: String, source: Source)?
        var revision = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let environment: [String: String]
    private let envKeys: [String]
    private let storage: Storage?
    private let envSource: Source
    private let savedSource: Source
    private let missingSource: Source

    init(
        environment: [String: String],
        envKeys: [String],
        storage: Storage?,
        envSource: Source,
        savedSource: Source,
        missingSource: Source
    ) {
        self.environment = environment
        self.envKeys = envKeys
        self.storage = storage
        self.envSource = envSource
        self.savedSource = savedSource
        self.missingSource = missingSource
    }

    convenience init(
        environment: [String: String],
        envKeys: [String],
        storageKey: String,
        useLocalStore: Bool,
        secretStore: LocalSecretStore?,
        storedKeyReader: (@Sendable () -> String?)? = nil,
        envSource: Source,
        savedSource: Source,
        missingSource: Source
    ) {
        var storage: Storage?
        if useLocalStore {
            if let reader = storedKeyReader {
                storage = Storage(read: reader, write: { _ in }, delete: {})
            } else {
                let backing = secretStore ?? LocalSecretStore(environment: environment)
                storage = Storage(
                    read: { backing.read(key: storageKey) },
                    write: { try backing.write($0, forKey: storageKey) },
                    delete: { backing.delete(key: storageKey) }
                )
            }
        }
        self.init(
            environment: environment,
            envKeys: envKeys,
            storage: storage,
            envSource: envSource,
            savedSource: savedSource,
            missingSource: missingSource
        )
    }

    var cachedSource: Source {
        state.withLock { $0.cached?.source ?? missingSource }
    }

    func resolve(missingError: () -> Error) throws -> (key: String, source: Source) {
        while true {
            let (hit, revision) = state.withLock { ($0.cached, $0.revision) }
            if let hit { return hit }
            let found = lookUp()
            let isCurrent = state.withLock { current in
                guard current.revision == revision else { return false }
                if let found { current.cached = found }
                return true
            }
            guard isCurrent else { continue }
            guard let found else { throw missingError() }
            return found
        }
    }

    func save(_ key: String, emptyError: () -> Error, storageError: (Error) -> Error) throws {
        guard let trimmed = Self.nonEmpty(key) else { throw emptyError() }
        if let storage {
            do { try storage.write(trimmed) }
            catch { throw storageError(error) }
        }
        state.withLock {
            $0.cached = (trimmed, savedSource)
            $0.revision += 1
        }
    }

    func forget() {
        storage?.delete()
        state.withLock {
            $0.cached = nil
            $0.revision += 1
        }
    }

    func invalidateCache() {
        state.withLock {
            $0.cached = nil
            $0.revision += 1
        }
    }

    private func lookUp() -> (key: String, source: Source)? {
        for name in envKeys {
            if let key = Self.nonEmpty(environment[name]) { return (key, envSource) }
        }
        if let key = Self.nonEmpty(storage?.read()) { return (key, savedSource) }
        return nil
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Process-wide per-canonical-path lock registry so multiple credential/config
/// store instances pointing at the same file serialize their read-modify-write
/// transactions cleanly without lost updates.
enum CanonicalFileLockRegistry {
    private static let tableLock = NSLock()
    private static let storage = LockTable()

    private final class LockTable: @unchecked Sendable {
        var locks: [String: NSLock] = [:]
    }

    static func lock(for url: URL) -> NSLock {
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        return tableLock.withLock {
            if let existing = storage.locks[key] { return existing }
            let created = NSLock()
            storage.locks[key] = created
            return created
        }
    }

    static func withLock<T>(for url: URL, _ body: () throws -> T) rethrows -> T {
        try lock(for: url).withLock(body)
    }
}

/// Atomic `0600` file persistence helper shared by `LocalSecretStore` and
/// `AgentSubscriptionStore`.
///
/// Guarantees:
/// - Owner-only directory (`0700`) and sibling temp file (`O_CREAT | O_EXCL | O_NOFOLLOW`, `0600`).
/// - Handles `EINTR` on POSIX `write(2)` so signals never truncate secrets.
/// - Distinguishes missing files (`ENOENT`) from unreadable/corrupt files so a
///   read failure never silently wipes unrelated keys on the next write.
enum AtomicSecureFile {
    enum ReadResult<Value> {
        case missing
        case loaded(Value)
        case unreadable(String)
    }

    static func readJSON<Value: Decodable>(_ type: Value.Type, from url: URL) -> ReadResult<Value> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return .missing
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return .missing
        } catch {
            return .unreadable(error.localizedDescription)
        }
        do {
            return .loaded(try JSONDecoder().decode(type, from: data))
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    static func writeJSON<Value: Encodable>(_ value: Value, to url: URL, excludeFromBackup: Bool) throws {
        let data: Data
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try enc.encode(value)
        } catch {
            throw LocalSecretStoreError(error.localizedDescription)
        }
        try writeData(data, to: url, excludeFromBackup: excludeFromBackup)
    }

    static func writeData(_ data: Data, to url: URL, excludeFromBackup: Bool) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            _ = Darwin.chmod(dir.path, mode_t(0o700))
        } catch {
            throw LocalSecretStoreError(error.localizedDescription)
        }

        let tmp = dir.appending(path: ".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            throw LocalSecretStoreError(String(cString: strerror(errno)))
        }

        var writeError: String?
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let n = Darwin.write(fd, base.advanced(by: offset), remaining)
                if n < 0 {
                    if errno == EINTR { continue }
                    writeError = String(cString: strerror(errno))
                    break
                }
                if n == 0 {
                    writeError = "short write"
                    break
                }
                offset += n
                remaining -= n
            }
        }
        _ = fchmod(fd, mode_t(0o600))
        _ = close(fd)

        if let writeError {
            try? fm.removeItem(at: tmp)
            throw LocalSecretStoreError(writeError)
        }
        if Darwin.rename(tmp.path, url.path) != 0 {
            let err = String(cString: strerror(errno))
            try? fm.removeItem(at: tmp)
            throw LocalSecretStoreError(err)
        }
        if excludeFromBackup {
            var targetURL = url
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? targetURL.setResourceValues(resourceValues)
        }
    }
}
