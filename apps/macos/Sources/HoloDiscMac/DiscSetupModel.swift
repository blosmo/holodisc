import AppKit
import HoloDiscCore
import Observation

/// The steps of disc setup: put in a disc, burn, measure and save, look, ready. See `docs/DISC_SETUP.md`.
/// It writes to a disc only from `burnTestDisc()`, once.
@MainActor
@Observable
final class DiscSetupModel: Identifiable {
    /// The window that shows the sheet.
    enum Host { case studio, settings, burnSheet }
    enum Work: Equatable { case burning, measuring }
    enum Step: Equatable {
        case choose, products
        case working(Work)
        /// The test disc is burned, but the drive has not read it yet.
        case reload
        case look, faint, ready
        case problem(String, useList: Bool)
    }

    let host: Host
    /// The profile to replace, when the person measures a pack again.
    let again: DiscProfile?
    private(set) var step: Step = .choose
    private(set) var isStopping = false
    /// Why the product or the timing log could not be saved.
    private(set) var issue: String?
    /// The pack, saved as soon as the drive has measured it. Closing the app never loses a test disc.
    private(set) var saved: DiscProfile?
    var search = ""
    /// The filter of the product list. Nil shows every type.
    var type: DiscProfile.Format?
    /// The failed measurement, for a bug report.
    private(set) var timingLog: DiscTimingLog?

    /// The disc in the drive as the laser view draws it.
    struct Picture {
        let format: DiscFormat
        let map: DiscRadialMap
        /// Nil when the disc was burned before. Nobody knows what is on it.
        var rings: HologramField?
    }
    private(set) var picture: Picture?
    /// The last report of the test burn.
    private(set) var burnProgress: BurnProgress?
    private(set) var burnProgressReceivedAt = Date()
    /// 0…1 of the measurement alone.
    private(set) var measured = 0.0
    private(set) var measuringSince = Date()

    @ObservationIgnored private unowned let studio: StudioModel
    /// Data reached the disc, so it is no longer blank.
    @ObservationIgnored private var wrote = false
    /// The disc in the drive holds the finished test rings.
    private(set) var burned = false
    /// The maker's code from before the test burn, when the drive gave one.
    @ObservationIgnored private var blankCode: String?
    private var job: Task<Void, Never>?

    init(studio: StudioModel, host: Host, again: DiscProfile?) {
        self.studio = studio
        self.host = host
        self.again = again
    }

    // MARK: The drive

    var isWorking: Bool { job != nil }

    /// Real drives only. The simulated one stands in when the app runs without hardware.
    var drives: [OpticalDrive] {
        StudioModel.usesVirtualDrivesOnly ? [studio.selectedDrive] : studio.drives.filter { !$0.isVirtual }
    }

    var drive: OpticalDrive? {
        guard Self.hasDrive else { return nil }
        let selected = studio.selectedDrive
        return !selected.isVirtual || StudioModel.usesVirtualDrivesOnly ? selected : nil
    }

    private var isDriveFree: Bool { drive != nil && !studio.isBurnActive && !studio.isProbingDrive && !studio.isEjecting }
    var probe: DiscProbe? { drive == nil ? nil : studio.driveProbe }
    var format: DiscProfile.Format? { probe.flatMap(DiscProfile.Format.init(setup:)) }
    /// The disc types the app measures. Only the screenshot run changes it.
    static var measured = DiscProfile.Format.measurementReady
    /// Only the screenshot run turns this off, for the list without a disc.
    static var hasDrive = true

    /// What the person sees while setup looks for a new disc by itself.
    private var shown: DiscSetupState?
    @ObservationIgnored private var looking: Task<Void, Never>?

    var state: DiscSetupState {
        shown ?? DiscSetupState(hasDrive: drive != nil, isChecking: studio.isProbingDrive || studio.isEjecting,
                                probe: probe, issue: DriveIssue(studio.driveProbeError), ready: Self.measured)
    }
    /// Why the drive cannot use this disc.
    var reason: String? {
        if case .problem(let text) = DriveIssue(studio.driveProbeError) { return text }
        return probe?.notReadyReason.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }
    }

    func select(_ drive: OpticalDrive) { studio.selectDrive(drive) }

    func checkDisc() { look(showing: nil) }

    /// Lists the drives again too, for one that was unplugged or connected late.
    private func look(showing held: DiscSetupState?) {
        looking?.cancel()
        shown = held
        studio.refreshDrives(probe: true)
        looking = Task { [weak self] in
            defer { if !Task.isCancelled { self?.shown = nil } }
            while let self, studio.isProbingDrive {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            }
            guard let self, drive == nil, studio.discSetup === self, let found = studio.connectedDrive else { return }
            studio.selectDrive(found)
        }
    }

    /// Notices a new burner or disc without a button press.
    func watchDrive() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            guard step == .choose, shown == nil, !studio.isProbingDrive, !studio.isEjecting else { continue }
            // The drive answered "becoming ready", so nothing is running and only a new look helps.
            let isStarting = state == .checking
            guard state.waitsForDisc || isStarting else { continue }
            look(showing: state)
        }
    }

    // MARK: Burn and measure

    func burnTestDisc() {
        guard state == .blank, isDriveFree, let format, let probe, let drive else { return }
        let plainRing = again?.plainRing ?? DiscProfile.needsPlainRing(format, drive: drive.displayName)
        let burner = studio.burner, pace = StudioModel.simulatedPaceMBs, ready = Self.measured
        burned = false
        blankCode = probe.mediaID
        do {
            var writer = try HybridISOWriter.setupDisc(format, plainRing: plainRing)
            // Refuse a disc that went in after the person pressed the button.
            if !drive.isVirtual { writer.selectedDisc = probe.selection }
            picture = Picture(format: format.discFormat, map: writer.plan.radialMap, rings: writer.field)
            burnProgress = .waiting(for: writer)
            burnProgressReceivedAt = Date()
            start(.burning, drive) { [writer] report in
                try await burner.burnAndMeasure(writer, drive: drive, simulatedMBs: pace, ready: ready, onProgress: report)
            }
        } catch { step = .problem(error.localizedDescription, useList: false) }
    }

    /// A disc from the same pack that was burned before. It may have no test rings.
    func measureFinishedDisc() {
        guard state == .finished, isDriveFree else { return }
        burned = false
        let project = DiscProject(title: "", mediaPreset: (format ?? .cd).blankPreset)
        picture = Picture(format: project.discFormat, map: project.radialMap())
        measure()
    }

    /// The test disc is good, but the drive has not read it yet. Never burn a second disc for that.
    func measureReloadedDisc() {
        guard canMeasureReloadedDisc else { return }
        measure()
    }
    var canMeasureReloadedDisc: Bool { burned && isDriveFree }
    func openTray() { drive.map { studio.ejectDisc(drive: $0) } }

    private func measure() {
        guard let drive else { return }
        let burner = studio.burner, ready = Self.measured
        beginMeasuring()
        start(.measuring, drive) { try await burner.measure(drive, ready: ready, onProgress: $0) }
    }

    private func beginMeasuring() {
        measured = 0
        measuringSince = Date()
    }

    /// A burn that has written everything runs to its end, as in the burn sheet.
    var canStop: Bool {
        if isStopping { return false }
        return step == .working(.burning) ? burnProgress?.canCancel != false : true
    }

    func stop() {
        guard let job, canStop else { return }
        isStopping = true
        job.cancel()
    }

    private typealias Report = @Sendable (OpticalBurner.DiscSetupProgress) -> Void

    private func start(_ work: Work, _ drive: OpticalDrive,
                       _ run: @escaping @Sendable (@escaping Report) async throws -> OpticalBurner.DiscMeasurement) {
        guard job == nil else { return }
        wrote = false
        timingLog = nil
        isStopping = false
        step = .working(work)
        let (updates, feed) = AsyncStream.makeStream(of: OpticalBurner.DiscSetupProgress.self)
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Disc setup")
        job = Task { [weak self] in
            let display = Task { [weak self] in
                for await update in updates { self?.show(update) }
            }
            let result: Result<OpticalBurner.DiscMeasurement, Error>
            do {
                result = .success(try await run { feed.yield($0) })
            } catch { result = .failure(error) }
            feed.finish()
            await display.value
            ProcessInfo.processInfo.endActivity(activity)
            guard let self else { return }
            self.job = nil
            self.isStopping = false
            self.finish(result, drive: drive)
        }
    }

    private func show(_ update: OpticalBurner.DiscSetupProgress) {
        switch update {
        case .burning(let progress):
            if progress.clustersWritten > 0 { wrote = true }
            if progress.stage == .completed { burned = true }
            burnProgress = progress
            burnProgressReceivedAt = Date()
        case .measuring(let fraction):
            if step != .working(.measuring) {
                beginMeasuring()
                step = .working(.measuring)
            }
            measured = min(1, max(0, fraction))
        case .failed(let log): timingLog = log
        }
    }

    private func finish(_ result: Result<OpticalBurner.DiscMeasurement, Error>, drive: OpticalDrive) {
        do {
            let pack = try save(try result.get())
            if !drive.isVirtual { studio.ejectDisc(drive: drive) }
            if burned { step = .look } else { ready(pack) }
        } catch {
            let wasMeasuring = step == .working(.measuring)
            step = next(after: error, wasMeasuring: wasMeasuring)
            // The disc may have been blank the last time. Look again before a button appears.
            checkDisc()
        }
    }

    private func next(after error: Error, wasMeasuring: Bool) -> Step {
        if error is CancellationError {
            if burned { return wasMeasuring ? .choose : .reload }
            return wrote ? .problem(DiscSetupCopy.burnStopped, useList: false) : .choose
        }
        switch error as? DiscTimingError {
        case .failed(let code, _):
            return switch code {
            case "unreadable": .problem(DiscSetupCopy.tooShort, useList: false)
            case "slow": .problem(DiscSetupCopy.tooSlow, useList: true)
            default: .problem(DiscSetupCopy.cannotMeasure, useList: true)
            }
        default:
            // The drive could not read the disc it has just burned.
            if burned, !(error is DiscProfile.Invalid) { return .reload }
            return .problem((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, useList: false)
        }
    }

    // MARK: Save, look and ready

    private func save(_ measurement: OpticalBurner.DiscMeasurement) throws -> DiscProfile {
        try keep(.pack(for: measurement, blankCode: burned ? blankCode : nil, again: again))
    }

    /// Replaces the pack that is measured again. Otherwise adds a new one.
    private func keep(_ new: DiscProfile) throws -> DiscProfile {
        var pack = new
        if let again, again.format == pack.format, again.kind == pack.kind {
            // The new measurement starts without a twist. The old one belonged to the old track.
            pack.id = again.id
            pack.name = again.name
            pack.plainRing = again.plainRing
        } else {
            pack.name = DiscProfile.packName(pack.name, taken: studio.discProfiles.profiles.map(\.name))
        }
        try studio.saveDiscProfile(pack)
        saved = pack
        return pack
    }

    /// Only the person can say this. The drive sees the angle, never the contrast.
    func answerRings(seen: Bool) {
        guard step == .look, var pack = saved else { return }
        guard seen else { step = .faint; return }
        pack.ringsSeen = true
        do {
            try studio.saveDiscProfile(pack)
            ready(pack)
        } catch { step = .problem(error.localizedDescription, useList: false) }
    }

    func choose(_ product: DiscProfile) {
        do { ready(try keep(product.adopted(drive: drive?.displayName))) }
        catch { issue = error.localizedDescription }
    }

    private func ready(_ pack: DiscProfile) {
        saved = pack
        step = .ready
        // Someone who sets up CDs first wants to burn a CD. Never change a design they worked on.
        studio.useDiscType(of: pack)
    }

    struct Product: Identifiable {
        let profile: DiscProfile
        let sameCode: Bool
        var id: String { profile.id }
    }

    /// The only kind on the list: the disc in the drive, or the pack that is measured again.
    private var listedKind: String? { probe?.recordableKind ?? again?.kind }
    /// The list holds more than one disc type.
    var canFilterProducts: Bool { Set(DiscProfile.library(kind: listedKind, type: nil).map(\.format)).count > 1 }

    /// Products for the disc in the drive. Those with its code come first.
    var products: [Product] {
        let same = Set(DiscProfile.library(sharingCodeOf: probe).map(\.id))
        let listed = DiscProfile.library(kind: listedKind, type: type, search: search)
        let first = listed.filter { same.contains($0.id) }
        let rest = listed.filter { !same.contains($0.id) }
        return (first + rest).map { Product(profile: $0, sameCode: same.contains($0.id)) }
    }

    // MARK: Moving around

    func showProducts() {
        issue = nil
        step = .products
    }
    func saveTimingLog() {
        guard let timingLog else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "holodisc-timing-log.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try timingLog.exported().write(to: url, options: .atomic); issue = nil }
        catch { issue = error.localizedDescription }
    }
    func goBack() {
        guard !isWorking else { return }
        issue = nil
        let failed = if case .problem = step { true } else { false }
        step = .choose
        if failed { checkDisc() }
    }
    func close() { studio.closeDiscSetup() }

    /// Screenshots of steps that a simulated drive never reaches.
    func showForSnapshot(_ step: Step, state: DiscSetupState? = nil, measured: Double = 0, knownDisc: Bool = true,
                         log: DiscTimingLog? = nil) {
        guard StudioModel.usesVirtualDrivesOnly, !isWorking else { return }
        looking?.cancel()
        shown = state
        if !knownDisc { picture?.rings = nil }
        self.measured = measured
        timingLog = log
        self.step = step
    }
}
