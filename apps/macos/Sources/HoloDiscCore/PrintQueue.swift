import Foundation

/// Mac writers stream the master directly to the burner. Only the private
/// copies of queued attachments require space on the temporary volume.
public enum BurnPreflight {
    public static func issue(_ project: DiscProject, drive: OpticalDrive, probe: DiscProbe? = nil,
                             discProfile: DiscProfile? = nil) -> String? {
        guard !drive.isVirtual else { return nil }
        guard drive.id != 0, project.discFormat != .bdr25 || drive.kind == .bd,
              project.discFormat != .dvdr47 || drive.kind != .cd else {
            return "Choose a writer that supports \(project.discFormat.shortLabel)."
        }
        guard project.layers.contains(where: \.isVisible) else { return "Show at least one layer before burning." }
        guard project.minimumClusters <= project.discClusters(discProfile: discProfile) else { return "The files exceed the selected coverage." }
        if let probe {
            if let reason = probe.notReadyReason { return reason }
            if probe.detectedDiscFormat != project.discFormat { return "Insert a matching blank disc." }
            let needed = PrintPlan.minimumBlocks(for: project, discProfile: discProfile)
            if needed > Int(probe.freeBlocks) { return "The image exceeds the disc’s free space." }
        }
        return nil
    }

    static func checkStorage(sizes: [Int64], available: Int64) throws {
        var remaining = available
        for size in sizes {
            guard size >= 0, size <= remaining else {
                throw BurnError.notReady("Free space on this Mac to copy the queued files.")
            }
            remaining -= size
        }
    }
}

/// Temporary burn-sheet changes. Never copy artwork, tile selection or attachments
/// back from a preview. A drive-specific correction is not a document setting.
public struct PrintSettings: Sendable, Equatable {
    public var span: DiscSpan?
    public var smartTrim: Bool?
    public var stock: BluRayMediaPreset?
    public var renderStyle: HologramRenderStyle?
    public var projection: StereoProjectionMode?
    public private(set) var shear: Double?

    public init() {}

    public mutating func setShear(_ degrees: Double) {
        shear = degrees.isFinite ? min(45, max(-45, degrees.rounded())) : 0
    }

    public func applying(to design: DiscProject) -> DiscProject {
        var copy = design
        if let span { copy.discSpan = span }
        if let smartTrim { copy.trimUnusedOuterMargin = smartTrim }
        if let stock { copy.mediaPreset = stock }
        if let shear { copy.spiralShearTrimDeg = shear }
        if let renderStyle {
            copy.renderStyle = renderStyle
            if renderStyle == .stereoParallax3D {
                if copy.stereoViewPreset == nil { copy.stereoViewPreset = .continuousFullBand8 }
                copy.animation.mode = .static3D
            }
        }
        if let projection { copy.stereoProjectionMode = projection }
        return copy
    }
}

/// One effective document for review, export and mastering. Resolve only
/// against the captured settings. Later reads can veto Auto, never retune it.
public struct PrintPlan: Sendable {
    public enum Correction: Sendable {
        case manual
        case saved(Data)
        case trial(DriveCalibration)
    }

    public let project: DiscProject
    public let profile: DriveCalibration?
    public let selection: DiscProbe.Selection?
    public var minimumBlocks: Int { Self.minimumBlocks(for: project) }
    private let captured: DriveCalibration?
    private let checkedKey: DriveCalibrationKey?

    public init(project: DiscProject, drive: OpticalDrive, probe: DiscProbe?, speed: BurnSpeed,
                correction: Correction) {
        selection = probe?.selection
        let key = DriveCalibrationKey(probe: probe, isVirtual: drive.isVirtual, speed: speed)
        var saved: DriveCalibration?
        var checked: DriveCalibrationKey?
        var applied: DriveCalibration?
        switch correction {
        case .manual: break
        case .trial(let trial):
            if trial.key == key, trial.preset == project.mediaPreset { applied = trial }
        case .saved(let data):
            if let key, project.discFormat == .bdr25 {
                checked = key
                saved = DriveCalibration.lookup(key, in: data)
                applied = saved.flatMap { $0.matchesStock(project.mediaPreset) ? $0 : nil }
                    ?? DriveCalibration.edgeCorrection(key, project: project)
            }
        }
        checkedKey = checked
        captured = saved
        profile = applied
        self.project = applied?.applying(to: project) ?? project
    }

    // The precise smart-trim size is validated after full-resolution rendering.
    static func minimumBlocks(for project: DiscProject, discProfile: DiscProfile? = nil) -> Int {
        let trims = project.trimUnusedOuterMargin && project.discSpan == .full
        return (trims ? project.minimumClusters : project.discClusters(discProfile: discProfile)) * BD.sectorsPerCluster
    }

    fileprivate func profileIssue(stock: BluRayMediaPreset, currentCalibration: Data?) -> String? {
        if let checkedKey, let currentCalibration,
           DriveCalibration.lookup(checkedKey, in: currentCalibration) != captured {
            return "Calibration changed. Re-add the design to use the new settings."
        }
        if let captured, captured.preset != stock { return "The saved calibration uses different stock." }
        return nil
    }
}

/// A queue item is a value snapshot. Its private media directory must outlive
/// the writer, including the last asynchronously produced batch.
public struct PrintQueueItem: Identifiable, Sendable {
    public let id = UUID()
    public let original: DiscProject
    public let document: Int
    public let drive: OpticalDrive
    public let speed: BurnSpeed
    public let eject: Bool
    /// The person's pack of discs, as it was when they added the design.
    public private(set) var discProfile: DiscProfile?
    /// The person chose "Add anyway" for a disc without a built-in track.
    public let acceptsUnknownDisc: Bool
    private let correction: PrintPlan.Correction
    private var requiredBlocks: Int
    private let sources: [Source]
    private var files: Files?
    public var title: String { original.title.isEmpty ? "Untitled Disc" : original.title }
    public var format: DiscFormat { original.discFormat }
    public var prepared: Bool { sources.isEmpty || files != nil }

    public init(project: DiscProject, document: Int, drive: OpticalDrive, speed: BurnSpeed,
                eject: Bool, calibrationData: Data?, discProfile: DiscProfile? = nil,
                acceptsUnknownDisc: Bool = false) throws {
        let discProfile = discProfile?.format.discFormat == project.discFormat ? discProfile : nil
        if let issue = BurnPreflight.issue(project, drive: drive, discProfile: discProfile) { throw BurnError.notReady(issue) }
        original = project
        self.document = document
        self.drive = drive.isVirtual ? .virtualDrive(for: project.discFormat) : drive
        self.speed = speed
        self.eject = eject
        self.discProfile = discProfile
        self.acceptsUnknownDisc = acceptsUnknownDisc
        correction = calibrationData.map(PrintPlan.Correction.saved) ?? .manual
        // Capture every source at Add, before a background worker can
        // begin copying the first of several attachments.
        sources = try project.mediaFiles.map(Source.init)
        let clusters = project.discClusters(discProfile: discProfile)
        guard project.minimumClusters <= clusters else {
            throw HybridISOError.discTooSmall(needed: project.minimumClusters, available: clusters)
        }
        // A trimmed master may occupy less than the full span. Its exact
        // size is checked by BurnSession after composing the field.
        requiredBlocks = PrintPlan.minimumBlocks(for: project, discProfile: discProfile)
    }

    private struct Source: Equatable, Sendable {
        let url: URL
        let size: Int64
        let modified: Date
        let volume: UInt64
        let inode: UInt64

        init(_ file: MediaFile) throws {
            guard file.url.isFileURL, !MediaPathGuard.isSensitiveURL(file.url) else {
                throw HybridISOError.invalidMediaFile(file.discPath)
            }
            url = file.url.resolvingSymlinksInPath()
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber, bytes.int64Value == file.sizeBytes,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let date = attributes[.modificationDate] as? Date,
                  let number = attributes[.systemFileNumber] as? NSNumber else {
                throw HybridISOError.invalidMediaFile(file.discPath)
            }
            size = bytes.int64Value
            volume = device.uint64Value
            modified = date
            inode = number.uint64Value
        }
    }

    private final class Files: Sendable {
        let directory: URL
        init(directory: URL) throws {
            self.directory = directory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        func url(_ index: Int) -> URL { directory.appendingPathComponent(String(index)) }
        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("HoloDisc-Print-" + id.uuidString)
    }

    /// SwiftUI can retain rows past applicationWillTerminate.
    public func discardFilesAtTermination() {
        if !sources.isEmpty { try? FileManager.default.removeItem(at: directory) }
    }

    /// Run off the main actor. Reject changes between Add and completion of
    /// the copy, even when the file size stayed the same.
    public func preparingFiles() throws -> Self {
        try preparingFiles(copy: FileManager.default.copyItem(at:to:))
    }

    func preparingFiles(copy: (URL, URL) throws -> Void) throws -> Self {
        guard !prepared else { return self }
        try Task.checkCancellation()
        let volume = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let bytes = volume.volumeAvailableCapacity {
            try BurnPreflight.checkStorage(sizes: sources.map(\.size), available: Int64(bytes))
        }
        let storage = try Files(directory: directory)
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            let file = original.mediaFiles[index]
            guard try Source(file) == source else { throw HybridISOError.invalidMediaFile(file.discPath) }
            let target = storage.url(index)
            try copy(source.url, target)
            let copied = try FileManager.default.attributesOfItem(atPath: target.path)
            guard try Source(file) == source, copied[.type] as? FileAttributeType == .typeRegular,
                  (copied[.size] as? NSNumber)?.int64Value == source.size else {
                throw HybridISOError.invalidMediaFile(file.discPath)
            }
        }
        var copy = self
        copy.files = storage
        return copy
    }

    public func project(for probe: DiscProbe) -> DiscProject {
        precondition(prepared)
        return plan(for: probe).project
    }

    fileprivate func plan(for probe: DiscProbe) -> PrintPlan {
        var snapshot = original
        if let files {
            for index in snapshot.mediaFiles.indices {
                snapshot.mediaFiles[index].url = files.url(index)
            }
        }
        return PrintPlan(project: snapshot, drive: drive, probe: probe, speed: speed, correction: correction)
    }

    /// BSD media nodes come and go on insertion. Bind to the hardware
    /// registry entry and fingerprint, never to the first available writer.
    public func matches(_ selected: OpticalDrive) -> Bool {
        if drive.isVirtual { return selected == drive }
        return !selected.isVirtual && drive.id == selected.id && drive.kind == selected.kind
            && drive.vendor == selected.vendor && drive.product == selected.product && drive.revision == selected.revision
    }

    public func compatible(_ probe: DiscProbe) -> Bool {
        guard probe.ready, probe.detectedDiscFormat == format, Int(probe.freeBlocks) >= requiredBlocks else {
            return false
        }
        if drive.isVirtual { return true }
        if let discProfile, !discProfile.fits(probe) { return false }
        func clean(_ field: String) -> String {
            field.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").uppercased()
        }
        let fingerprint = [drive.vendor, drive.product, drive.revision].map(clean)
        return drive.id != 0 && fingerprint == [probe.vendor, probe.product, probe.revision].map(clean)
            && fingerprint.allSatisfy { !["", "UNKNOWN", "-", "N/A", "NONE"].contains($0) && !$0.contains("VIRTUAL") }
    }

    /// Manual printing stays available after an explicit review of unfamiliar stock.
    public func automaticPauseReason(_ probe: DiscProbe, currentCalibration: Data? = nil) -> String? {
        automaticPauseReason(probe, plan: plan(for: probe), currentCalibration: currentCalibration)
    }

    fileprivate func automaticPauseReason(_ probe: DiscProbe, plan: PrintPlan, currentCalibration: Data?) -> String? {
        guard !drive.isVirtual, format == .bdr25 else { return nil }
        guard probe.bdPolarity == .htl else { return "Check the package for HTL." }
        guard let stock = probe.detectedMediaPreset else { return "Disc stock is unknown." }
        guard stock == original.mediaPreset else { return "Disc stock differs from the design." }
        return plan.profileIssue(stock: stock, currentCalibration: currentCalibration)
    }

    /// A Blu-ray without a built-in track, and nobody chose a track, a pack or "Add anyway" for it.
    public func needsPack(_ probe: DiscProbe) -> Bool {
        !drive.isVirtual && format == .bdr25 && !acceptsUnknownDisc
            && probe.needsPack(preset: original.mediaPreset, pack: discProfile) && plan(for: probe).profile == nil
    }

    /// This design with a pack that the person set up after they added it.
    fileprivate func using(_ pack: DiscProfile) -> Self? {
        guard pack.format.discFormat == format, original.minimumClusters <= original.discClusters(discProfile: pack),
              BurnPreflight.issue(original, drive: drive, discProfile: pack) == nil else { return nil }
        var copy = self
        copy.discProfile = pack
        copy.requiredBlocks = PrintPlan.minimumBlocks(for: original, discProfile: pack)
        return copy
    }

    public func accepts(_ probe: DiscProbe) -> Bool {
        prepared && compatible(probe) && (drive.isVirtual || speed == .max || probe.offersFixedSpeed(speed))
    }
}

/// Pure, session-local FIFO. A countdown authorizes just one head and one
/// observed disc. A probe error is never evidence that a disc was removed.
public struct PrintQueue: Sendable {
    public static let limit = 20
    public private(set) var items: [PrintQueueItem] = []
    public private(set) var active: PrintQueueItem?
    public var canAppend: Bool { items.count + (active == nil ? 0 : 1) < Self.limit }
    public private(set) var automatic = false
    public private(set) var seconds: Int?
    public private(set) var countdownID: UUID?
    private var elapsedGrace = false
    public struct Reservation: Sendable {
        public let item: PrintQueueItem
        public let plan: PrintPlan
        public var id: UUID { item.id }

        public func automaticPauseReason(_ probe: DiscProbe, currentCalibration: Data) -> String? {
            guard plan.selection == probe.selection, item.accepts(probe) else {
                return "The drive or disc changed. Refresh the drive before burning."
            }
            return item.automaticPauseReason(probe, plan: plan, currentCalibration: currentCalibration)
        }
    }

    /// The job and the disc that a first Print Next asked about.
    private var asked: (id: UUID, disc: DiscProbe.Selection)?
    private var approved: Reservation?
    private var blocked: [UInt64: DiscProbe.Selection] = [:]

    public init() {}

    public mutating func append(_ item: PrintQueueItem) {
        guard canAppend, active?.id != item.id, !items.contains(where: { $0.id == item.id }) else { return }
        items.append(item)
    }

    public mutating func prepared(_ item: PrintQueueItem) {
        guard item.prepared, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    public mutating func remove(_ id: UUID) {
        if items.first?.id == id { resetCountdown() }
        items.removeAll { $0.id == id }
        if items.first?.drive.isVirtual != false { setAutomatic(false) }
    }

    public mutating func setAutomatic(_ enabled: Bool) {
        automatic = enabled && items.first?.drive.isVirtual == false
        resetCountdown()
    }

    public mutating func resetCountdown() {
        seconds = nil
        countdownID = nil
        elapsedGrace = false
        approved = nil
    }

    public mutating func cancel() {
        if let approved { blocked[approved.item.drive.id] = approved.plan.selection }
        setAutomatic(false)
    }

    public mutating func used(_ drive: OpticalDrive, probe: DiscProbe?) {
        resetCountdown()
        if !drive.isVirtual, let probe { blocked[drive.id] = probe.selection }
    }

    public mutating func ejected(_ drive: OpticalDrive) {
        if items.first?.matches(drive) == true { resetCountdown() }
        blocked[drive.id] = nil
    }

    public func waitingForReplacement(_ drive: OpticalDrive, probe: DiscProbe) -> Bool {
        guard let used = blocked[drive.id], used.profile == probe.profile else { return false }
        // READ DISC STRUCTURE is optional. Losing or regaining that field
        // does not prove a new disc was inserted.
        guard let previous = used.mediaID, let current = probe.mediaID else { return true }
        return previous == current
    }

    public mutating func observe(_ drive: OpticalDrive, probe: DiscProbe, allowCountdown: Bool = true,
                                 currentCalibration: Data? = nil) {
        // A successful READ DISC INFORMATION can show the written disc even
        // when the next poll misses the empty tray. Media IDs identify stock.
        if active == nil, !drive.isVirtual, !probe.isBlank, let used = blocked[drive.id],
           used.vendor == probe.vendor, used.product == probe.product, used.revision == probe.revision {
            blocked[drive.id] = nil
        }
        guard allowCountdown else { return }
        guard active == nil, automatic, let head = items.first, head.matches(drive), head.accepts(probe),
              !waitingForReplacement(drive, probe: probe) else {
            resetCountdown()
            return
        }
        // The head owns immutable media, speed and writer. Only a new
        // physical selection or a different head can need a new plan.
        let existing = approved.flatMap { $0.id == head.id && $0.plan.selection == probe.selection ? $0.plan : nil }
        let plan = existing ?? head.plan(for: probe)
        guard plan.minimumBlocks <= Int(probe.freeBlocks),
              head.automaticPauseReason(probe, plan: plan, currentCalibration: currentCalibration) == nil else {
            resetCountdown()
            return
        }
        if existing == nil {
            approved = Reservation(item: head, plan: plan)
            countdownID = UUID()
            seconds = 10
            elapsedGrace = false
        }
    }

    /// The caller sleeps one full second per tick. Time spent asleep or
    /// blocked on the main actor cannot skip any part of the grace period.
    public mutating func tick(_ id: UUID, elapsed: Duration) -> Bool {
        guard countdownID == id, let seconds else { return false }
        guard elapsed >= .seconds(1), elapsed < .seconds(2) else {
            resetCountdown()
            return false
        }
        if seconds == 1 {
            elapsedGrace = true
            return true
        }
        self.seconds = seconds - 1
        return false
    }

    /// True after a first Print Next for a disc without a built-in track. The next one burns.
    public func asksAboutUnknownDisc(_ probe: DiscProbe) -> Bool {
        guard let asked, let head = items.first else { return false }
        return asked.id == head.id && asked.disc == probe.selection && head.needsPack(probe)
    }

    /// The person set up a pack for the unknown disc of the first job, so that job uses it.
    public mutating func adopt(_ pack: DiscProfile, probe: DiscProbe) {
        guard let head = items.first, head.needsPack(probe), pack.fits(probe), let changed = head.using(pack) else { return }
        items[0] = changed
    }

    /// Reserve a slot and retain the staged files through mastering, writes
    /// and finalization. Pending jobs remain editable during the burn.
    public mutating func reserve(_ id: UUID, drive: OpticalDrive, probe: DiscProbe, auto: Bool,
                                 currentCalibration: Data? = nil) -> Reservation? {
        guard active == nil, let head = items.first, head.id == id, head.matches(drive), head.accepts(probe) else {
            if auto { resetCountdown() }
            return nil
        }
        let reservation: Reservation
        if auto {
            guard automatic, let approved else { return nil }
            guard approved.id == id, approved.plan.selection == probe.selection,
                  head.automaticPauseReason(probe, plan: approved.plan, currentCalibration: currentCalibration) == nil else {
                resetCountdown()
                return nil
            }
            guard elapsedGrace else { return nil }
            reservation = approved
        } else {
            guard seconds == nil else { return nil }
            let plan = head.plan(for: probe)
            guard plan.minimumBlocks <= Int(probe.freeBlocks) else { return nil }
            if head.needsPack(probe), !asksAboutUnknownDisc(probe) {
                asked = (id, probe.selection)
                return nil
            }
            reservation = Reservation(item: head, plan: plan)
        }
        asked = nil
        used(drive, probe: probe)
        active = head
        remove(id)
        return reservation
    }

    public mutating func finish(completed: Bool) {
        guard let active else { return }
        self.active = nil
        if !completed {
            items.insert(active, at: 0)
            setAutomatic(false)
        }
    }
}
