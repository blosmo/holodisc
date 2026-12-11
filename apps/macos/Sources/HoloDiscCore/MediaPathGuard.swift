import Foundation

/// Single source of truth for blocking sensitive system/credential paths when
/// loading projects or packing user media onto an optical disc image.
///
/// Always checks both the lexical standardized path and the symlink-resolved
/// canonical path (including parent directory resolution when the leaf does not
/// exist yet) so symlinked directories such as `/tmp/x -> ~/.ssh` cannot bypass
/// validation.
enum MediaPathGuard {
    private static let forbiddenSegments: [String] = [
        "/.ssh/",
        "/.aws/",
        "/.gnupg/",
        "/.kube/",
        "/.config/gh/",
        "/.config/gcloud/",
        "/.azure/",
        "/.docker/config.json",
        "/.netrc",
        "/.npmrc",
        "/.git-credentials",
        "/library/keychains/",
        "/library/application support/holodisc/credentials.json",
        "/library/application support/cosmofeedback/",
        "/etc/passwd",
        "/etc/shadow",
        "/etc/sudoers",
        "/private/etc/",
    ]

    static func isSensitivePath(_ path: String) -> Bool {
        let lower = path.lowercased()
        if forbiddenSegments.contains(where: { lower.contains($0) }) {
            return true
        }
        let credsPath = HoloDiscPaths.credentialsFile().standardizedFileURL.path.lowercased()
        if !credsPath.isEmpty && (lower == credsPath || lower.hasPrefix(credsPath + "/")) {
            return true
        }
        return false
    }

    static func isSensitiveURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let lexical = url.standardizedFileURL.path
        if isSensitivePath(lexical) { return true }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if isSensitivePath(resolved) { return true }
        let resolvedParent = url.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appending(path: url.lastPathComponent)
            .standardizedFileURL.path
        return isSensitivePath(resolvedParent)
    }

    /// Returns true if the final target path itself is a symbolic link (even a dangling one).
    static func isSymbolicLink(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }
}
