import Foundation
import os
import Testing
@testable import HoloDiscCore

/// The save rules of the open document: nothing the user made is ever lost.
@MainActor
@Suite("Project session")
struct ProjectSessionTests {
    private let fm = FileManager.default

    /// A project store in a throw-away folder, removed when `body` returns.
    private func withStore(_ body: (ProjectStore, URL) async throws -> Void) async throws {
        let dir = try scratchDir("session")
        defer { try? fm.removeItem(at: dir) }
        try await body(ProjectStore(baseDirectory: dir), dir)
    }

    /// A project that is clearly not the starter disc.
    private func project(_ title: String, radius: Double = 33) -> DiscProject {
        var project = DiscProject.starter()
        project.title = title
        project.layers[0].radiusMm = radius
        return project
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func archives(_ store: ProjectStore) -> [URL] {
        ((try? fm.contentsOfDirectory(at: store.archiveDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter(ProjectStore.isProjectPackage)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func saved(at url: URL) throws -> DiscProject { try ProjectStore.load(from: url).project }

    /// A `.holodisc` folder whose `project.json` is not JSON.
    private func writeDamagedPackage(at url: URL) throws -> Data {
        let garbage = Data("{ this is not a project".utf8)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try garbage.write(to: url.appending(path: "project.json"))
        return garbage
    }

    // MARK: Auto-save

    @Test func unnamedWorkAutosavesIntoTheSlot() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let mix = project("Mix")
            #expect(!session.hasUnsavedChanges)
            #expect(await session.autosave(mix) == .nothingToSave)
            #expect(!exists(store.autosaveURL))

            session.noteChange()
            #expect(session.hasUnsavedChanges)
            guard case .saved(let date) = await session.autosave(mix) else {
                Issue.record("the auto-save did not report success")
                return
            }
            #expect(session.lastSavedAt == date)
            #expect(!session.hasUnsavedChanges)
            #expect(session.documentURL == nil)
            let onDisk = try saved(at: store.autosaveURL)
            #expect(onDisk == mix)
            #expect(session.isOpen(store.autosaveURL))
            #expect(await session.autosave(mix) == .nothingToSave)
        }
    }

    @Test func aFreshLaunchRestoresTheAutosave() async throws {
        try await withStore { store, _ in
            let first = ProjectSession(store: store)
            let mix = project("Mix")
            first.noteChange()
            try first.saveNow(mix)

            let relaunched = ProjectSession(store: store)
            let restored = relaunched.restore(lastDocumentPath: nil)
            #expect(restored.document?.project == mix)
            #expect(restored.problems.isEmpty)
            #expect(restored.archived.isEmpty)
            #expect(relaunched.documentURL == nil)
            #expect(!relaunched.hasUnsavedChanges)
            #expect(relaunched.lastSavedAt == restored.document?.savedAt)

            // The restored project keeps saving into the same slot.
            let next = project("Mix", radius: 44)
            relaunched.noteChange()
            try relaunched.saveNow(next)
            #expect(try saved(at: store.autosaveURL) == next)
            #expect(archives(store).isEmpty)
        }
    }

    /// Disc setup may change the disc type of a design only while this is true.
    @Test func onlyANewDesignIsUntouched() async throws {
        try await withStore { store, folder in
            let session = ProjectSession(store: store)
            _ = session.restore(lastDocumentPath: nil)
            #expect(session.isUntouched)
            session.noteChange()
            #expect(!session.isUntouched, "edited")
            try session.saveNow(project("Mix"))
            #expect(!session.isUntouched, "auto-saved")

            let relaunched = ProjectSession(store: store)
            _ = relaunched.restore(lastDocumentPath: nil)
            #expect(!relaunched.isUntouched, "work of an earlier session")
            relaunched.adoptNew()
            #expect(relaunched.isUntouched)
            try relaunched.saveAs(project("Mix"), to: folder.appending(path: "Mix.holodisc"))
            #expect(!relaunched.isUntouched, "saved to a file")
        }
    }

    @Test func nothingOnDiskStartsFromTheStarter() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: nil)
            #expect(restored.document == nil)
            #expect(restored.problems.isEmpty)
            #expect(restored.archived.isEmpty)
            #expect(session.documentURL == nil)
            #expect(session.lastSavedAt == nil)
            #expect(!session.hasUnsavedChanges)
        }
    }

    /// Starts an auto-save and pauses it on the save queue right before its
    /// write runs, so the caller can deterministically act on `@MainActor`
    /// while that auto-save is guaranteed to be in flight. Call `release()`
    /// immediately before invoking a synchronous save/leave in the same turn.
    private func autosaveInFlight(_ session: ProjectSession,
                                  _ project: DiscProject) async -> (
        task: Task<ProjectSession.AutosaveOutcome, Never>,
        release: @Sendable () -> Void
    ) {
        let entered = Counter()
        let gate = DispatchSemaphore(value: 0)
        let released = OSAllocatedUnfairLock(initialState: false)
        let release: @Sendable () -> Void = {
            let shouldSignal = released.withLock { done -> Bool in
                guard !done else { return false }
                done = true
                return true
            }
            if shouldSignal { gate.signal() }
        }
        session.beforeQueuedAutosave = {
            _ = entered.increment()
            gate.wait()
        }
        let pending = Task { @MainActor in
            await session.autosave(project)
        }
        while entered.value == 0 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        session.beforeQueuedAutosave = nil
        return (pending, release)
    }

    @Test func aSaveQueuedBehindAnAutosaveLandsLastAndReportsForBoth() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let older = project("Older"), newer = project("Newer", radius: 51)
            session.noteChange()
            let inFlight = await autosaveInFlight(session, older)
            defer { inFlight.release() }
            session.noteChange()
            inFlight.release()
            try session.saveNow(newer)
            #expect(try saved(at: store.autosaveURL) == newer)
            #expect(!session.hasUnsavedChanges)
            // The overtaken auto-save does not report over the save that came after it:
            // whether that one worked or failed is the news.
            #expect(await inFlight.task.value == .superseded)
            #expect(try saved(at: store.autosaveURL) == newer)
            #expect(!session.hasUnsavedChanges)
        }
    }

    @Test func anAutosaveOvertakenByAFailedSaveDoesNotReportSuccess() async throws {
        try await withStore { store, dir in
            let folder = dir.appending(path: "Shelf")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            let url = folder.appending(path: "Disc.holodisc")
            let session = ProjectSession(store: store)
            try session.saveAs(project("Disc"), to: url)

            let second = project("Disc", radius: 41), third = project("Disc", radius: 52)
            session.noteChange()
            let inFlight = await autosaveInFlight(session, second)
            defer { inFlight.release() }
            // The folder stops taking writes while that snapshot is on its way (a full or
            // read-only disk), so the save that follows cannot land.
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            session.noteChange()
            inFlight.release()
            #expect(throws: (any Error).self) { try session.saveNow(third) }
            #expect(session.hasUnsavedChanges)
            // Whatever became of the overtaken snapshot, it must not announce "saved" over the
            // failure that came after it.
            #expect(await inFlight.task.value == .superseded)
            #expect(session.hasUnsavedChanges)

            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try session.saveNow(third)
            #expect(try saved(at: url) == third)
            #expect(!session.hasUnsavedChanges)
        }
    }

    // MARK: Restore

    @Test func restorePrefersTheLastNamedDocument() async throws {
        try await withStore { store, dir in
            let url = dir.appending(path: "My Disc.holodisc")
            let disc = project("My Disc")
            try ProjectStore.save(disc, to: url)

            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: url.path)
            #expect(restored.document?.project == disc)
            #expect(session.isOpen(url))
            #expect(session.documentURL?.lastPathComponent == "My Disc.holodisc")
            #expect(!session.isOpen(store.autosaveURL))

            // Edits now go into the document, not into the autosave slot.
            let next = project("My Disc", radius: 47)
            session.noteChange()
            #expect(await session.autosave(next) != .nothingToSave)
            #expect(try saved(at: url) == next)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func anAutosaveNextToTheRestoredDocumentIsArchivedNotOverwritten() async throws {
        try await withStore { store, dir in
            let url = dir.appending(path: "Named.holodisc")
            try ProjectStore.save(project("Named"), to: url)
            let orphan = project("Orphan", radius: 29)
            try ProjectStore.save(orphan, to: store.autosaveURL)

            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: url.path)
            #expect(restored.document?.project.title == "Named")
            #expect(!exists(store.autosaveURL))
            let kept = try #require(restored.archived.first)
            #expect(archives(store).map(\.lastPathComponent) == [kept.lastPathComponent])
            #expect(try saved(at: kept) == orphan)
            #expect(store.recentProjects().map(\.lastPathComponent).contains(kept.lastPathComponent))
        }
    }

    @Test func aDamagedLastDocumentFallsBackToTheAutosave() async throws {
        try await withStore { store, dir in
            let broken = dir.appending(path: "Broken.holodisc")
            let garbage = try writeDamagedPackage(at: broken)
            let safe = project("Safe")
            try ProjectStore.save(safe, to: store.autosaveURL)

            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: broken.path)
            #expect(restored.document?.project == safe)
            #expect(session.documentURL == nil)
            #expect(restored.problems.count == 1)
            #expect(restored.problems.first?.contains("Broken.holodisc") == true)
            // The damaged document is left exactly as it was.
            #expect(try Data(contentsOf: broken.appending(path: "project.json")) == garbage)
        }
    }

    @Test func aDamagedAutosaveIsSetAsideNotOverwritten() async throws {
        try await withStore { store, _ in
            let garbage = try writeDamagedPackage(at: store.autosaveURL)

            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: nil)
            #expect(restored.document == nil)
            #expect(restored.problems.count == 1)
            let kept = try #require(restored.archived.first)
            #expect(restored.problems.first?.contains(kept.lastPathComponent) == true)
            #expect(!exists(store.autosaveURL))
            #expect(try Data(contentsOf: kept.appending(path: "project.json")) == garbage)

            // The next auto-save takes the free slot; the damaged package stays in the archive.
            let fresh = project("Fresh")
            session.noteChange()
            try session.saveNow(fresh)
            #expect(try saved(at: store.autosaveURL) == fresh)
            #expect(try Data(contentsOf: kept.appending(path: "project.json")) == garbage)
        }
    }

    @Test func aLastDocumentThatIsGoneIsReportedNotSkipped() async throws {
        try await withStore { store, dir in
            let gone = dir.appending(path: "Shelf/Mixtape.holodisc")

            // Nothing else on disk: the starter, with a word about what happened.
            let empty = ProjectSession(store: store).restore(lastDocumentPath: gone.path)
            #expect(empty.document == nil)
            #expect(empty.problems.count == 1)
            #expect(empty.problems.first?.contains("Mixtape.holodisc") == true)
            #expect(empty.problems.first?.contains("Shelf") == true)

            // With an autosave next to it: that is reopened, and the missing document is still named.
            let unnamed = project("Unnamed")
            try ProjectStore.save(unnamed, to: store.autosaveURL)
            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: gone.path)
            #expect(restored.document?.project == unnamed)
            #expect(restored.problems.count == 1)
            #expect(restored.problems.first?.contains("Mixtape.holodisc") == true)
            #expect(session.documentURL == nil)
            #expect(exists(store.autosaveURL))

            // Not worth a message: no last document, the autosave slot itself, or something
            // that never was a project.
            for path in [nil, "", store.autosaveURL.path, dir.appending(path: "notes.txt").path] {
                try? fm.removeItem(at: store.autosaveURL)
                #expect(ProjectSession(store: store).restore(lastDocumentPath: path).problems.isEmpty,
                        "\(path ?? "nil")")
            }
        }
    }

    @Test func anAutosaveThatCannotBeArchivedIsKeptNextToTheSlot() async throws {
        try await withStore { store, dir in
            // A plain file where the archive folder should be: nothing can be archived.
            try fm.createDirectory(at: store.projectsDirectory, withIntermediateDirectories: true)
            try Data("in the way".utf8).write(to: store.projectsDirectory.appending(path: "Archive"))

            // A damaged autosave is moved aside under a name of its own.
            let garbage = try writeDamagedPackage(at: store.autosaveURL)
            let first = ProjectSession(store: store)
            let damaged = first.restore(lastDocumentPath: nil)
            let kept = try #require(damaged.archived.first)
            #expect(kept.deletingLastPathComponent().lastPathComponent == "Projects")
            #expect(kept.lastPathComponent.hasPrefix("Recovered "))
            #expect(ProjectStore.isProjectPackage(kept))
            #expect(try Data(contentsOf: kept.appending(path: "project.json")) == garbage)
            #expect(damaged.problems.count == 1)
            #expect(damaged.problems.first?.contains(kept.lastPathComponent) == true)
            #expect(!exists(store.autosaveURL))
            #expect(!first.slotHoldsEarlierWork)
            #expect(store.recentProjects().map(\.lastPathComponent).contains(kept.lastPathComponent))

            // So is unnamed work found next to a reopened document — twice within one second, too.
            let named = dir.appending(path: "Named.holodisc")
            try ProjectStore.save(project("Named"), to: named)
            let orphan = project("Orphan", radius: 29)
            try ProjectStore.save(orphan, to: store.autosaveURL)
            let second = ProjectSession(store: store)
            let restored = second.restore(lastDocumentPath: named.path)
            #expect(restored.document?.project.title == "Named")
            #expect(restored.problems.isEmpty)
            let moved = try #require(restored.archived.first)
            #expect(moved != kept)
            #expect(try saved(at: moved) == orphan)
            #expect(try Data(contentsOf: kept.appending(path: "project.json")) == garbage)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func anAutosaveThatCannotBeMovedIsNeverWrittenOver() async throws {
        try await withStore { store, dir in
            let garbage = try writeDamagedPackage(at: store.autosaveURL)
            let slotFile = store.autosaveURL.appending(path: "project.json")
            // Nothing can be moved out of, or created in, a read-only Projects folder.
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.projectsDirectory.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.projectsDirectory.path) }

            let session = ProjectSession(store: store)
            let restored = session.restore(lastDocumentPath: nil)
            #expect(restored.document == nil)
            #expect(restored.archived.isEmpty)
            #expect(restored.problems.count == 2, "the damaged package, and that it is still in the slot")
            #expect(restored.problems.last?.contains("Save As") == true)
            #expect(session.slotHoldsEarlierWork)

            // Unnamed work is refused instead of replacing what the slot holds…
            let work = project("Work")
            session.noteChange()
            #expect(throws: ProjectStoreError.self) { try session.saveNow(work) }
            guard case .failed(let reason) = await session.autosave(work) else {
                Issue.record("the auto-save should have been refused")
                return
            }
            #expect(reason.contains("Save As"))
            #expect(throws: ProjectStoreError.self) { try session.leave(work) }
            #expect(session.hasUnsavedChanges)
            #expect(try Data(contentsOf: slotFile) == garbage)

            // …and Save As, the way out, leaves the slot alone as well.
            let document = dir.appending(path: "Work.holodisc")
            try session.saveAs(work, to: document)
            #expect(try saved(at: document) == work)
            #expect(!session.hasUnsavedChanges)
            #expect(try Data(contentsOf: slotFile) == garbage)

            // A later unnamed project is still refused while the old package sits there,
            // and saves again once someone has moved it away.
            try session.leave(work)
            session.adoptNew()
            let next = project("Next", radius: 47)
            session.noteChange()
            #expect(throws: ProjectStoreError.self) { try session.saveNow(next) }
            #expect(try Data(contentsOf: slotFile) == garbage)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.projectsDirectory.path)
            try fm.moveItem(at: store.autosaveURL, to: dir.appending(path: "Rescued.holodisc"))
            try session.saveNow(next)
            #expect(try saved(at: store.autosaveURL) == next)
            #expect(!session.slotHoldsEarlierWork)
            #expect(!session.hasUnsavedChanges)
        }
    }

    // MARK: Leaving a project (New, Open)

    @Test func leavingUnnamedWorkArchivesIt() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let first = project("First Project")
            session.noteChange()
            try session.saveNow(first)

            let archived = try #require(try session.leave(first))
            #expect(archived.deletingLastPathComponent().lastPathComponent == "Archive")
            #expect(archived.lastPathComponent.hasSuffix("-first-project.holodisc"))
            #expect(!exists(store.autosaveURL))
            #expect(try saved(at: archived) == first)
            #expect(store.recentProjects().first?.lastPathComponent == archived.lastPathComponent)

            // The next unnamed project gets the slot; the archive is untouched.
            session.adoptNew()
            let second = project("Second", radius: 52)
            session.noteChange()
            try session.saveNow(second)
            #expect(try saved(at: store.autosaveURL) == second)
            #expect(try saved(at: archived) == first)
            #expect(archives(store).count == 1)
        }
    }

    @Test func leavingWorkThatWasNeverSavedStillArchivesIt() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let quick = project("Quick Idea")
            session.noteChange()
            let archived = try #require(try session.leave(quick))
            #expect(try saved(at: archived) == quick)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func leavingAfterTheSlotWasRemovedStillArchivesTheWork() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            try session.saveNow(work)
            try fm.removeItem(at: store.autosaveURL)   // behind the app's back

            let archived = try #require(try session.leave(work))
            #expect(try saved(at: archived) == work)
        }
    }

    @Test func leavingTheUntouchedStarterLeavesNoArchive() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            var starter = DiscProject.starter()
            starter.discSpan = .full   // how the app starts
            #expect(try session.leave(starter) == nil)
            #expect(archives(store).isEmpty)

            // Edited and undone again: the slot was written, but holds nothing worth keeping.
            session.noteChange()
            try session.saveNow(starter)
            #expect(exists(store.autosaveURL))
            #expect(try session.leave(starter) == nil)
            #expect(!exists(store.autosaveURL))
            #expect(archives(store).isEmpty)
            #expect(store.recentProjects().isEmpty)
        }
    }

    @Test func aStarterOnScreenNeverDeletesOtherWorkInTheSlot() async throws {
        try await withStore { store, _ in
            let foreign = project("Not On Screen")
            try ProjectStore.save(foreign, to: store.autosaveURL)

            let session = ProjectSession(store: store)   // shows the starter, never restored
            let kept = try #require(try session.leave(DiscProject.starter()))
            #expect(try saved(at: kept) == foreign)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func leavingANamedDocumentSavesItInPlace() async throws {
        try await withStore { store, dir in
            let url = dir.appending(path: "Named.holodisc")
            try ProjectStore.save(project("Named"), to: url)
            let session = ProjectSession(store: store)
            session.adopt(try ProjectStore.load(from: url), from: url)
            #expect(store.recentProjects().map(\.lastPathComponent) == ["Named.holodisc"])

            let edited = project("Named", radius: 55)
            session.noteChange()
            #expect(try session.leave(edited) == nil)
            #expect(try saved(at: url) == edited)
            #expect(archives(store).isEmpty)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func anAutosaveFinishingAfterNewProjectDoesNotBringTheSlotBack() async throws {
        try await withStore { store, _ in
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            let inFlight = await autosaveInFlight(session, work)
            defer { inFlight.release() }

            // File › New Project while that auto-save is still on its way.
            inFlight.release()
            let archived = try #require(try session.leave(work))
            session.adoptNew()
            #expect(await inFlight.task.value == .superseded)
            #expect(!exists(store.autosaveURL))
            #expect(try saved(at: archived) == work)
            #expect(!session.hasUnsavedChanges)
            #expect(session.lastSavedAt == nil)
        }
    }

    // MARK: Save and Save As

    @Test func saveAsMovesUnnamedWorkIntoTheDocument() async throws {
        try await withStore { store, dir in
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            try session.saveNow(work)
            #expect(exists(store.autosaveURL))

            let url = dir.appending(path: "Saved Disc.holodisc")
            try session.saveAs(work, to: url)
            #expect(try saved(at: url) == work)
            #expect(!exists(store.autosaveURL))
            #expect(session.isOpen(url))
            #expect(!session.hasUnsavedChanges)
            #expect(store.recentProjects().map(\.lastPathComponent) == ["Saved Disc.holodisc"])

            let next = project("Work", radius: 58)
            session.noteChange()
            #expect(await session.autosave(next) != .nothingToSave)
            #expect(try saved(at: url) == next)
            #expect(!exists(store.autosaveURL))
            #expect(archives(store).isEmpty)
        }
    }

    @Test func saveAsRefusesTheAutosaveSlotAndOtherFileTypes() async throws {
        try await withStore { store, dir in
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            #expect(throws: ProjectStoreError.self) { try session.saveAs(work, to: store.autosaveURL) }
            #expect(throws: ProjectStoreError.notAProject("Disc.txt")) {
                try session.saveAs(work, to: dir.appending(path: "Disc.txt"))
            }
            #expect(session.documentURL == nil)
            #expect(session.hasUnsavedChanges)
            #expect(!exists(dir.appending(path: "Disc.txt")))
        }
    }

    /// Whether names that differ only in case are different files where the tests run.
    private func tellsCasesApart(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames == true
    }

    @Test func saveAsRefusesTheAutosaveSlotHoweverItIsSpelled() async throws {
        try await withStore { store, dir in
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            try session.saveNow(work)

            // Through a symlink to the Projects folder, and with needless path steps.
            let shortcut = dir.appending(path: "Shortcut")
            try fm.createSymbolicLink(at: shortcut, withDestinationURL: store.projectsDirectory)
            let slotName = store.autosaveURL.lastPathComponent
            var spellings = [shortcut.appending(path: slotName),
                             URL(fileURLWithPath: store.projectsDirectory.path + "/Archive/../" + slotName)]
            // In another case, where the disk does not tell cases apart: the same package.
            if !tellsCasesApart(dir) {
                spellings.append(store.projectsDirectory.appending(path: slotName.lowercased()))
                spellings.append(shortcut.appending(path: slotName.uppercased()))
            }
            for spelling in spellings {
                #expect(session.isAutosave(spelling), "\(spelling.path)")
                #expect(session.isOpen(spelling), "\(spelling.path)")
                #expect(throws: ProjectStoreError.self, "\(spelling.path)") { try session.saveAs(work, to: spelling) }
                // Refused before anything was written or removed: the work is still in the slot.
                #expect(session.documentURL == nil)
                #expect(try saved(at: store.autosaveURL) == work)
            }
            // A different package in the same folder is just a document.
            let other = store.projectsDirectory.appending(path: "Autosave 2.holodisc")
            #expect(!session.isAutosave(other))
            try session.saveAs(work, to: other)
            #expect(try saved(at: other) == work)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func theOpenDocumentIsRecognisedHoweverItIsSpelled() async throws {
        try await withStore { store, dir in
            let shelf = dir.appending(path: "Shelf")
            try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
            let url = shelf.appending(path: "Disc.holodisc")
            let session = ProjectSession(store: store)
            try session.saveAs(project("Disc"), to: url)

            let shortcut = dir.appending(path: "Shortcut")
            try fm.createSymbolicLink(at: shortcut, withDestinationURL: shelf)
            #expect(session.isOpen(url))
            #expect(session.isOpen(shortcut.appending(path: "Disc.holodisc")))
            #expect(session.isOpen(URL(fileURLWithPath: shelf.path + "/./Disc.holodisc/")))
            #expect(session.isOpen(shelf.appending(path: "disc.holodisc")) == !tellsCasesApart(dir))
            #expect(!session.isOpen(shelf.appending(path: "Disc 2.holodisc")))
            #expect(!session.isOpen(dir.appending(path: "Disc.holodisc")))
            #expect(!session.isOpen(store.autosaveURL))
            // A link to the package itself is the package.
            let alias = dir.appending(path: "Alias.holodisc")
            try fm.createSymbolicLink(at: alias, withDestinationURL: url)
            #expect(session.isOpen(alias))

            // Two packages that do not exist yet compare by where they would be,
            // including through symlinked folders and not-yet-created subfolders.
            let planned = shelf.appending(path: "Planned.holodisc")
            #expect(ProjectSession.samePackage(planned, shortcut.appending(path: "Planned.holodisc")))
            #expect(ProjectSession.samePackage(planned, shelf.appending(path: "PLANNED.holodisc")) == !tellsCasesApart(dir))
            #expect(!ProjectSession.samePackage(planned, shelf.appending(path: "Planned 2.holodisc")))
            let nested = shelf.appending(path: "Future/Planned.holodisc")
            #expect(ProjectSession.samePackage(nested, shortcut.appending(path: "Future/Planned.holodisc")))
            #expect(ProjectSession.samePackage(nested, shortcut.appending(path: "future/PLANNED.holodisc")) == !tellsCasesApart(dir))
            let dangling = dir.appending(path: "Dangling.holodisc")
            try fm.createSymbolicLink(at: dangling, withDestinationURL: planned)
            #expect(ProjectSession.samePackage(planned, dangling))
            #expect(ProjectSession.samePackage(shortcut.appending(path: "Planned.holodisc"), dangling))
            // Before the Projects folder exists on disk, a symlinked parent or dangling link still matches the slot.
            let freshDir = try scratchDir("session-fresh-slot")
            defer { try? fm.removeItem(at: freshDir) }
            let freshStore = ProjectStore(baseDirectory: freshDir)
            let parentLink = dir.appending(path: "SupportLink")
            try fm.createSymbolicLink(at: parentLink, withDestinationURL: freshDir)
            let projectsLink = dir.appending(path: "ProjectsLink")
            try fm.createSymbolicLink(at: projectsLink, withDestinationURL: freshStore.projectsDirectory)
            let freshSession = ProjectSession(store: freshStore)
            let viaLink = parentLink.appending(path: "Projects/\(freshStore.autosaveURL.lastPathComponent)")
            #expect(freshSession.isAutosave(viaLink))
            #expect(freshSession.isAutosave(projectsLink.appending(path: freshStore.autosaveURL.lastPathComponent)))
            if !tellsCasesApart(freshDir) {
                #expect(freshSession.isAutosave(parentLink.appending(path: "projects/\(freshStore.autosaveURL.lastPathComponent.lowercased())")))
                #expect(freshSession.isAutosave(projectsLink.appending(path: freshStore.autosaveURL.lastPathComponent.lowercased())))
            }
        }
    }

    @Test func saveAsFromANamedDocumentLeavesTheOldFileUntouched() async throws {
        try await withStore { store, dir in
            let firstURL = dir.appending(path: "First.holodisc")
            let secondURL = dir.appending(path: "Second.holodisc")
            let first = project("First", radius: 33)
            let second = project("Second", radius: 48)
            let session = ProjectSession(store: store)
            try session.saveAs(first, to: firstURL)
            session.noteChange()
            try session.saveAs(second, to: secondURL)
            #expect(session.isOpen(secondURL))
            #expect(!session.isOpen(firstURL))
            #expect(try saved(at: firstURL) == first)
            #expect(try saved(at: secondURL) == second)

            // Subsequent auto-saves land in the new file, never the old one or the autosave slot.
            let edited = project("Second", radius: 55)
            session.noteChange()
            #expect(await session.autosave(edited) != .nothingToSave)
            #expect(try saved(at: firstURL) == first)
            #expect(try saved(at: secondURL) == edited)
            #expect(!exists(store.autosaveURL))
        }
    }

    @Test func writeCoordinatorRefusesAnOlderRevisionAfterANewerOne() async throws {
        try await withStore { _, dir in
            let url = dir.appending(path: "Ordered.holodisc")
            let newer = project("Newer", radius: 52), older = project("Older", radius: 29)
            let coordinator = ProjectWriteCoordinator()
            let first = try coordinator.write(newer, to: url, revision: 5)
            let second = try coordinator.write(older, to: url, revision: 3)
            let onDisk = try saved(at: url)
            #expect(first == true)
            #expect(second == false)
            #expect(onDisk == newer)
        }
    }

    @Test func saveWritesNamedDocumentsAndAsksForUnnamedOnes() async throws {
        try await withStore { store, dir in
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            #expect(try session.saveDocument(work) == false)   // unnamed: the app shows Save As…
            #expect(!exists(store.autosaveURL))
            #expect(session.hasUnsavedChanges)

            let url = dir.appending(path: "Work.holodisc")
            try session.saveAs(work, to: url)
            let edited = project("Work", radius: 41)
            session.noteChange()
            #expect(try session.saveDocument(edited))
            #expect(try saved(at: url) == edited)
            #expect(!session.hasUnsavedChanges)
        }
    }

    @Test func writesAreNeverSkippedAfterSwitchingBetweenDocuments() async throws {
        try await withStore { store, dir in
            let a = dir.appending(path: "A.holodisc"), b = dir.appending(path: "B.holodisc")
            try ProjectStore.save(project("A"), to: a)
            try ProjectStore.save(project("B"), to: b)
            let session = ProjectSession(store: store)

            session.adopt(try ProjectStore.load(from: a), from: a)
            session.noteChange()
            try session.saveNow(project("A", radius: 30))
            #expect(try session.leave(project("A", radius: 30)) == nil)

            session.adopt(try ProjectStore.load(from: b), from: b)
            session.noteChange()
            session.noteChange()
            try session.saveNow(project("B", radius: 31))
            #expect(try session.leave(project("B", radius: 31)) == nil)

            session.adopt(try ProjectStore.load(from: a), from: a)
            session.noteChange()
            try session.saveNow(project("A", radius: 32))
            #expect(try saved(at: a).layers[0].radiusMm == 32)
            #expect(try saved(at: b).layers[0].radiusMm == 31)
            #expect(store.recentProjects().map(\.lastPathComponent) == ["A.holodisc", "B.holodisc"])
        }
    }

    @Test func aFailedSaveKeepsTheChangesUnsaved() async throws {
        try await withStore { store, dir in
            // A plain file where the Projects folder should be makes every save fail.
            try Data("in the way".utf8).write(to: dir.appending(path: "Projects"))
            let session = ProjectSession(store: store)
            let work = project("Work")
            session.noteChange()
            #expect(throws: (any Error).self) { try session.saveNow(work) }
            #expect(session.hasUnsavedChanges)
            guard case .failed(let reason) = await session.autosave(work) else {
                Issue.record("the auto-save should have failed")
                return
            }
            #expect(!reason.isEmpty)
            #expect(session.hasUnsavedChanges)
            // Leaving is refused, so the work stays open.
            #expect(throws: (any Error).self) { try session.leave(work) }

            // Once the disk is usable again, the same snapshot saves.
            try fm.removeItem(at: dir.appending(path: "Projects"))
            try session.saveNow(work)
            #expect(try saved(at: store.autosaveURL) == work)
            #expect(!session.hasUnsavedChanges)
        }
    }
}
