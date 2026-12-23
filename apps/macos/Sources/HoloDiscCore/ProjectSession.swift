import Foundation

/// The open document of one app session: which `.holodisc` package it saves
/// into, what is safely on disk, and where unnamed work goes when another
/// project takes its place.
///
/// The rules it keeps, so a project is never lost:
/// - An unnamed project auto-saves into `Projects/Autosave.holodisc`. That
///   slot only ever holds the unnamed project of the current session.
/// - Unnamed work is never dropped: leaving it (New, Open) moves the slot
///   into `Projects/Archive` and lists it under the recent projects. Only
///   the untouched starter disc is discarded.
/// - Every package write runs on one serial queue, in order, and an older
///   snapshot never replaces a newer one.
/// - A package that fails to load is never overwritten, and neither is
///   unnamed work of an earlier session that could not be moved aside.
@MainActor
public final class ProjectSession {
    public let store: ProjectStore
    /// The package this session saves into; nil for an unnamed project,
    /// which saves into the autosave slot.
    public private(set) var documentURL: URL?
    public private(set) var lastSavedAt: Date?

    private let writer = ProjectWriteCoordinator()
    /// A synchronous save waits here behind an auto-save that is still
    /// writing, so nothing is in flight when the document changes or the
    /// app quits.
    private let queue = DispatchQueue(label: "org.holodisc.project-save", qos: .utility)
    /// Counts project changes for the whole session (never restarts, so
    /// `ProjectWriteCoordinator` can order writes); `savedRevision` is the
    /// one safely on disk.
    private var revision: UInt64 = 0
    private var savedRevision: UInt64 = 0
    /// Changes whenever another document becomes the open one.
    private var generation: UInt64 = 0
    /// Counts save requests: only the latest one reports how saving went.
    private var saveRequests: UInt64 = 0
    /// The autosave slot still holds work of an earlier session that could
    /// not be moved aside. This session's unnamed work is not written over it.
    public private(set) var slotHoldsEarlierWork = false
    /// Test hook: runs on `queue` right before a queued auto-save writes.
    var beforeQueuedAutosave: (@Sendable () -> Void)?

    public init(store: ProjectStore = .standard) {
        self.store = store
    }

    public var hasUnsavedChanges: Bool { revision != savedRevision }

    /// The design is as it opened and exists nowhere on disk. Unnamed work that came back
    /// from an earlier session is not untouched: the person made it.
    public var isUntouched: Bool { documentURL == nil && lastSavedAt == nil && !hasUnsavedChanges }

    /// Where the open project is written: its document, else the autosave slot.
    public var saveTarget: URL { documentURL ?? store.autosaveURL }

    public func isAutosave(_ url: URL) -> Bool {
        Self.samePackage(url, store.autosaveURL)
    }

    /// `url` is the project already on screen.
    public func isOpen(_ url: URL) -> Bool {
        if let documentURL { return Self.samePackage(url, documentURL) }
        return isAutosave(url)
    }

    /// Whether two URLs name the same package, however they are spelled: in
    /// another case on a case-insensitive volume, through a symlink, or as
    /// another path to the same folder. Works before the package exists.
    public static func samePackage(_ first: URL, _ second: URL) -> Bool {
        if locationKey(first) == locationKey(second) { return true }
        guard let a = fileIdentity(first), let b = fileIdentity(second) else { return false }
        return a.file.isEqual(b.file) && a.volume.isEqual(b.volume)
    }

    /// The package's deepest existing ancestor as it is spelled on disk
    /// (symlinks resolved) plus any remaining components, folded the way
    /// the volume compares names.
    private static func locationKey(_ url: URL) -> String {
        let fm = FileManager.default
        var existing = URL(fileURLWithPath: ProjectStore.standardizedPath(url), isDirectory: false)
        var tail: [String] = []
        var linkHops = 0
        while !fm.fileExists(atPath: existing.path) {
            if linkHops < 40, let destination = try? fm.destinationOfSymbolicLink(atPath: existing.path) {
                linkHops += 1
                let parent = URL(fileURLWithPath: existing.deletingLastPathComponent().path, isDirectory: true)
                let target = URL(fileURLWithPath: destination, relativeTo: parent).standardizedFileURL
                existing = URL(fileURLWithPath: ProjectStore.standardizedPath(target), isDirectory: false)
                continue
            }
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            tail.append(existing.lastPathComponent)
            existing = parent
        }
        let resolved = URL(fileURLWithPath: existing.path).resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.canonicalPathKey, .volumeSupportsCaseSensitiveNamesKey])
        let caseSensitive = values?.volumeSupportsCaseSensitiveNames == true
        var key = values?.canonicalPath ?? resolved.path
        if !caseSensitive, values?.canonicalPath == nil {
            key = key.decomposedStringWithCanonicalMapping.lowercased()
        }
        for component in tail.reversed() {
            var folded = component.decomposedStringWithCanonicalMapping
            if !caseSensitive { folded = folded.lowercased() }
            key += (key.hasSuffix("/") ? "" : "/") + folded
        }
        return key
    }

    private static func fileIdentity(_ url: URL) -> (file: any NSObjectProtocol, volume: any NSObjectProtocol)? {
        // A fresh URL: resource values are cached per URL.
        let values = try? URL(fileURLWithPath: url.path)
            .resourceValues(forKeys: [.fileResourceIdentifierKey, .volumeIdentifierKey])
        guard let file = values?.fileResourceIdentifier, let volume = values?.volumeIdentifier else { return nil }
        return (file, volume)
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Launch

    public struct Restoration: Sendable {
        /// The project to show; nil = start from the starter disc.
        public var document: ProjectDocument?
        /// Packages that could not be reopened, in user-facing words.
        public var problems: [String]
        /// Unnamed work of an earlier session that was moved out of the way.
        public var archived: [URL]
    }

    /// Reopen the last document, else the autosave, else nothing. A damaged
    /// autosave is set aside instead of being overwritten by the next
    /// auto-save; so is an autosave that is not the reopened project. A last
    /// document that is no longer where it was is reported, not skipped.
    public func restore(lastDocumentPath: String?) -> Restoration {
        var restoration = Restoration(document: nil, problems: [], archived: [])
        var candidates: [URL] = []
        if let launch = store.launchDocumentURL(lastDocumentPath: lastDocumentPath) { candidates.append(launch) }
        if FileManager.default.fileExists(atPath: store.autosaveURL.path), !candidates.contains(where: isAutosave) {
            candidates.append(store.autosaveURL)
        }
        if let path = lastDocumentPath, !path.isEmpty {
            let last = URL(fileURLWithPath: path, isDirectory: false)
            if ProjectStore.isProjectPackage(last), !isAutosave(last), !FileManager.default.fileExists(atPath: path) {
                let folder = (last.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                restoration.problems.append("Couldn’t find \(last.lastPathComponent) in \(folder). It may have been "
                    + "moved, renamed or deleted, or its disk is not connected.")
            }
        }
        for url in candidates {
            do {
                let document = try ProjectStore.load(from: url)
                if !isAutosave(url) { retireAutosave(into: &restoration) }
                adopt(document, from: url, listAsRecent: false)
                restoration.document = document
                return restoration
            } catch {
                var problem = "Couldn’t reopen \(url.lastPathComponent): \(Self.describe(error))"
                let kept = isAutosave(url) ? retireAutosave() : nil
                if let kept {
                    restoration.archived.append(kept)
                    problem += " It was kept as \(kept.lastPathComponent) and is listed in File › Open Recent."
                }
                restoration.problems.append(problem)
                if kept == nil, slotHoldsEarlierWork { restoration.problems.append(Self.stuckSlotNotice) }
            }
        }
        return restoration
    }

    /// Clear the slot next to a reopened document and record where its
    /// contents went, or that they are stuck there.
    private func retireAutosave(into restoration: inout Restoration) {
        if let kept = retireAutosave() {
            restoration.archived.append(kept)
        } else if slotHoldsEarlierWork {
            restoration.problems.append(Self.stuckSlotNotice)
        }
    }

    private static let stuckSlotNotice = "Earlier unsaved work is still in the autosave slot and could not be moved "
        + "aside, so it is left untouched. Until it is moved, a new project needs File › Save As… to be saved."

    /// Move whatever sits in the autosave slot out of the way and list it
    /// under the recent projects: into the archive or, when that folder
    /// cannot be used, next to the slot under a name of its own. Nil when
    /// the slot is empty — or when the package could not be moved at all;
    /// then `slotHoldsEarlierWork` keeps this session from writing over it.
    private func retireAutosave() -> URL? {
        let fm = FileManager.default
        let slot = store.autosaveURL
        guard fm.fileExists(atPath: slot.path) else { return nil }
        var kept = try? store.archiveAutosave()
        if kept == nil {
            let aside = Self.vacantPackage(named: "Recovered", in: store.projectsDirectory)
            if (try? fm.moveItem(at: slot, to: aside)) != nil { kept = aside }
        }
        guard let kept else {
            slotHoldsEarlierWork = true
            return nil
        }
        store.noteRecent(kept)
        return kept
    }

    /// `<folder>/<name> <yyyy-MM-dd HH.mm.ss>.holodisc`, numbered when taken.
    private static func vacantPackage(named name: String, in folder: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = "\(name) \(formatter.string(from: Date()))"
        var candidate = folder.appending(path: "\(stem).\(ProjectStore.fileExtension)")
        var copy = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(stem) \(copy).\(ProjectStore.fileExtension)")
            copy += 1
        }
        return candidate
    }

    /// Why unnamed work cannot go into the slot right now, if it cannot.
    private func slotBlockage(for target: URL) -> ProjectStoreError? {
        guard slotHoldsEarlierWork, isAutosave(target) else { return nil }
        // Moved or deleted by hand since: the slot is free again.
        guard FileManager.default.fileExists(atPath: store.autosaveURL.path) else {
            slotHoldsEarlierWork = false
            return nil
        }
        return .writeFailed("Earlier unsaved work is still in the autosave slot and could not be moved aside. "
            + "Use File › Save As… to keep this project.")
    }

    // MARK: The open document

    /// A new, unnamed project became the open document. Call `leave` first.
    public func adoptNew() {
        adopt(documentURL: nil, savedAt: nil)
    }

    /// A loaded document became the open one (Open, Finder, drag and drop).
    /// Call `leave` first.
    public func adopt(_ document: ProjectDocument, from url: URL, listAsRecent: Bool = true) {
        if isAutosave(url) {
            adopt(documentURL: nil, savedAt: document.savedAt)
        } else {
            adopt(documentURL: url, savedAt: document.savedAt)
            if listAsRecent { store.noteRecent(url) }
        }
    }

    private func adopt(documentURL url: URL?, savedAt: Date?) {
        generation &+= 1
        // What is on screen is what is on disk.
        savedRevision = revision
        documentURL = url.map { URL(fileURLWithPath: ProjectStore.standardizedPath($0), isDirectory: false) }
        lastSavedAt = savedAt
    }

    /// The open project changed.
    public func noteChange() {
        revision &+= 1
    }

    // MARK: Saving

    public enum AutosaveOutcome: Equatable, Sendable {
        case nothingToSave
        case saved(Date)
        case failed(String)
        /// A later save, or another document, has taken over while this
        /// snapshot was written: how saving stands is theirs to report.
        case superseded
    }

    /// Write `project` off the calling thread. Later snapshots queue behind it.
    public func autosave(_ project: DiscProject) async -> AutosaveOutcome {
        guard hasUnsavedChanges else { return .nothingToSave }
        let target = saveTarget
        if let blockage = slotBlockage(for: target) { return .failed(Self.describe(blockage)) }
        saveRequests &+= 1
        let request = saveRequests, writing = revision, started = generation, writer = writer
        let hook = beforeQueuedAutosave
        let result: Result<Bool, Error> = await withCheckedContinuation { continuation in
            queue.async {
                hook?()
                continuation.resume(returning: Result { try writer.write(project, to: target, revision: writing) })
            }
        }
        // What reached the disk counts, whatever else was asked for meanwhile.
        if case .success = result, started == generation, writing > savedRevision {
            savedRevision = writing
            lastSavedAt = Date()
        }
        guard started == generation, request == saveRequests else { return .superseded }
        switch result {
        case .success: return .saved(lastSavedAt ?? Date())
        case .failure(let error): return .failed(Self.describe(error))
        }
    }

    /// Flush unsaved changes and wait until they are on disk (quit, app
    /// switch, before leaving the document). Does nothing when all is saved.
    public func saveNow(_ project: DiscProject) throws {
        guard hasUnsavedChanges else { return }
        try write(project, to: saveTarget)
    }

    /// File › Save for a named document: write it now, changed or not.
    /// Returns false for an unnamed project (the caller asks where to save).
    @discardableResult
    public func saveDocument(_ project: DiscProject) throws -> Bool {
        guard let documentURL else { return false }
        try write(project, to: documentURL)
        store.noteRecent(documentURL)
        return true
    }

    /// File › Save As…: write the project to `url` and continue in it.
    public func saveAs(_ project: DiscProject, to url: URL) throws {
        guard ProjectStore.isProjectPackage(url) else { throw ProjectStoreError.notAProject(url.lastPathComponent) }
        guard !isAutosave(url) else {
            throw ProjectStoreError.writeFailed("That is HoloDisc’s own autosave slot. Choose another name or folder.")
        }
        let wasUnnamed = documentURL == nil
        try write(project, to: url)
        // The unnamed copy now lives in the document: free the slot (unless
        // what it holds was never this project, or resolves to what was just saved).
        if wasUnnamed, !slotHoldsEarlierWork, !Self.samePackage(url, store.autosaveURL) {
            try? FileManager.default.removeItem(at: store.autosaveURL)
        }
        generation &+= 1
        documentURL = URL(fileURLWithPath: ProjectStore.standardizedPath(url), isDirectory: false)
        store.noteRecent(url)
    }

    /// Write behind whatever is queued, and wait.
    private func write(_ project: DiscProject, to target: URL) throws {
        saveRequests &+= 1
        if let blockage = slotBlockage(for: target) { throw blockage }
        let writing = revision, writer = writer
        try queue.sync { _ = try writer.write(project, to: target, revision: writing) }
        savedRevision = writing
        lastSavedAt = Date()
    }

    // MARK: Leaving

    /// Put the open project safely away before another one takes its place.
    /// A named document is saved in place. Unnamed work moves from the
    /// autosave slot into `Projects/Archive` and the recent projects; that
    /// archive is returned. The untouched starter disc is simply discarded.
    /// Throws — the project stays open and unchanged — when it could not be
    /// made safe.
    @discardableResult
    public func leave(_ project: DiscProject) throws -> URL? {
        try saveNow(project)
        guard documentURL == nil else { return nil }
        let fm = FileManager.default
        let slot = store.autosaveURL
        if ProjectStore.isUntouchedStarter(project) {
            guard fm.fileExists(atPath: slot.path) else { return nil }
            // Nothing of the user's on screen, so leaving cannot lose
            // anything. The slot is only cleared when it holds nothing of the
            // user's either; anything else is kept, wherever it can go.
            if !slotHoldsEarlierWork, let held = try? ProjectStore.load(from: slot),
               ProjectStore.isUntouchedStarter(held.project) {
                try? fm.removeItem(at: slot)
                return nil
            }
            return retireAutosave()
        }
        if let blockage = slotBlockage(for: slot) { throw blockage }
        if !fm.fileExists(atPath: slot.path) {
            // The slot must hold this project before it is archived, even if
            // it was removed behind the app's back.
            try write(project, to: slot)
        }
        let archived = try store.archiveAutosave()
        if let archived { store.noteRecent(archived) }
        return archived
    }
}
