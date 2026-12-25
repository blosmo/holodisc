import Foundation
import IOKit
import os
import Testing
@testable import HoloDiscCore

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Every test here uses a simulated drive. None can reach hardware.
@Suite("Disc timing")
struct DiscTimerTests {
    private static let changesNothing: Set<UInt8> = [0x00, 0x12, 0x43, 0x46, 0x51, 0x52, 0xA8, 0xAD, 0xBB]

    private func maxell() throws -> DiscProfile {
        try #require(DiscProfile.library.first { $0.id == "library:maxell-cd-r-700" })
    }

    private func makeTimer(_ disc: SimulatedDisc) -> DiscTimer {
        var timer = DiscTimer(disc)
        timer.clock = { disc.answeredAt }
        timer.pollInterval = 0
        return timer
    }

    /// Largest angle error after removing whole-disc rotation, which has no visible effect.
    private func twist(_ truth: DiscProfile, _ fit: DiscTimingResult.Fit, readable: Int) throws -> Double {
        let a = try FittedSpiral(truth.fit)
        let b = try FittedSpiral(SpiralFit(format: truth.format.discFormat, sectors: fit.sectors,
                                          sectorLengthMm: fit.sectorLengthMm, inner: fit.inner, outer: fit.outer, pitch: fit.pitch))
        let off = (0..<60).map { i -> Double in
            let n = Double(readable) * (0.02 + 0.95 * Double(i) / 59)
            return (b.locate(sector: n).theta - a.locate(sector: n).theta) * 180 / .pi
        }
        let middle = (off.max()! + off.min()!) / 2
        return off.map { abs($0 - middle) }.max()!
    }

    @Test func recoversTheMaxellProfileWithReadOnlyCommands() throws {
        let truth = try maxell()
        let readable = Int(Double(truth.sectors) * 0.97)
        let disc = try SimulatedDisc(truth, recorded: readable)
        let timer = makeTimer(disc)
        let found = try timer.inspect()
        #expect(found.format == .cd && found.kind == "CD-R" && found.mediaId == "97:26.66")
        #expect(found.readable == readable && found.capacity == truth.sectors)

        var fractions: [Double] = []
        let result = try timer.measure(.init(format: found.format, readable: found.readable, capacity: found.capacity)) {
            fractions.append($0)
        }
        #expect(try twist(truth, result.fit, readable: readable) < 1)
        #expect(result.rmsDeg < 1)
        #expect(fractions.last == 1 && fractions.allSatisfy { (0...1).contains($0) })

        #expect(disc.log.allSatisfy { Self.changesNothing.contains($0[0]) })
        let reads = disc.log.filter { $0[0] == 0xA8 }
        #expect(reads.count > 100)
        // One sector each, and never from the drive's memory.
        #expect(reads.allSatisfy { $0.count == 12 && $0[1] == 0x08 && $0[6..<10].elementsEqual([0, 0, 0, 1]) })
        #expect(disc.log.last?[0] == 0xBB, "the drive gets its read speed back")
    }

    @Test func blocksEveryCommandThatCouldChangeADisc() throws {
        let disc = try SimulatedDisc(maxell(), recorded: 300_000)
        let guarded = ReadOnlyTransport(disc)
        for opcode in UInt8.min...UInt8.max where !Self.changesNothing.contains(opcode) {
            let answer = guarded.execute([opcode] + [UInt8](repeating: 0, count: 11), direction: .none, buffer: nil, timeoutMs: 1)
            #expect(!answer.ok, "opcode \(opcode)")
        }
        #expect(!guarded.execute([0xA8] + [UInt8](repeating: 0, count: 11), direction: .write, buffer: nil, timeoutMs: 1).ok)
        #expect(disc.log.isEmpty)
        #expect(Set(ReadOnlyTransport.allowed.map(\.rawValue)) == Self.changesNothing)
    }

    @Test func stopsBetweenSteps() throws {
        let disc = try SimulatedDisc(maxell(), recorded: 350_000)
        final class Flag: @unchecked Sendable { var on = false }
        let flag = Flag()
        var timer = makeTimer(disc)
        timer.isCancelled = { flag.on }
        #expect(throws: BurnError.cancelled) {
            _ = try timer.measure(.init(format: .cd, readable: 350_000, capacity: 359_844)) { _ in
                if disc.log.contains(where: { $0[0] == 0xA8 }) { flag.on = true }
            }
        }
        #expect(disc.log.filter { $0[0] == 0xA8 }.count < 500)
        #expect(disc.log.last?[0] == 0xBB)
    }

    @Test func refusesADriveThatAnswersFromItsMemory() throws {
        let disc = try SimulatedDisc(maxell(), recorded: 350_000)
        disc.cached = true
        do {
            _ = try makeTimer(disc).measure(.init(format: .cd, readable: 350_000, capacity: 359_844))
            Issue.record("A cached drive must not give a profile")
        } catch DiscTimingError.failed(let code, let message) {
            #expect(code == "cached" && message.contains("memory"))
        }
    }

    /// A drive that needs seconds for each read must not hold one step for minutes.
    @Test func aSlowDriveCannotHoldAStep() throws {
        let disc = try SimulatedDisc(maxell(), recorded: 350_000)
        var timer = makeTimer(disc)
        timer.stepLimit = 200 // Two or three simulated reads.
        var steps: [DiscTimingLog.Step] = []
        do {
            _ = try timer.measure(.init(format: .cd, readable: 350_000, capacity: 359_844), record: { steps.append($0) })
            Issue.record("A slow drive must not give a profile")
        } catch DiscTimingError.failed(let code, _) { #expect(code == "slow") }
        let reads = steps.compactMap { if case .read(let lbas, let ms) = $0 { (lbas, ms) } else { nil } }
        #expect(steps.first == .speed(kBps: 2822) && reads.count == 4)
        for (lbas, ms) in reads {
            let answered = ms.prefix { $0 != nil }.count
            #expect(ms.count == lbas.count && (1..<10).contains(answered))
            #expect(ms.dropFirst(answered).allSatisfy { $0 == nil }, "no read after the limit")
        }
        #expect(disc.log.filter { $0[0] == 0xA8 }.count == reads.flatMap(\.1).compactMap { $0 }.count)
        #expect(disc.log.last?[0] == 0xBB, "the drive gets its read speed back")
    }

    /// The same fields as `TimingLog` in `desktop/src/lib/discSetup.ts`.
    @Test func theTimingLogHasTheSharedShape() throws {
        func object(_ log: DiscTimingLog) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: log.exported()) as? [String: Any])
        }
        let disc = FinishedDisc(format: .dvd, kind: "DVD-R", mediaId: nil, drive: "V P", readable: 9, capacity: 10)
        let log = DiscTimingLog(disc: disc, steps: [.speed(kBps: 5540), .read(lbas: [1, 2], ms: [3.5, nil])],
                                error: DiscTimingError.failed(code: "slow", message: "Too slow"))
        let saved = try object(log)
        #expect(Set(saved.keys) == ["holodisc", "system", "disc", "steps", "error"])
        #expect(saved["holodisc"] is String && (saved["system"] as? String)?.hasPrefix("macOS ") == true)
        #expect(saved["disc"] as? NSDictionary == ["format": "dvdr", "kind": "DVD-R", "mediaId": NSNull(), "drive": "V P",
                                                    "readable": 9, "capacity": 10])
        #expect(saved["steps"] as? NSArray == [["kBps": 5540], ["lbas": [1, 2], "ms": [3.5, NSNull()]] as [String: Any]])
        #expect(saved["error"] as? NSDictionary == ["code": "slow", "message": "Too slow"])
        let other = try object(.init(disc: disc, steps: [], error: BurnError.noMedium))
        #expect((other["error"] as? [String: String])?["code"] == "drive")
    }

    /// The setup window shows "unreadable" as `tooShort`. The second disc is 79% full.
    @Test(arguments: [5000, 284_276])
    func refusesAPartlyFilledDiscWithoutReadingIt(_ readable: Int) throws {
        let disc = try SimulatedDisc(maxell(), recorded: readable)
        do {
            _ = try makeTimer(disc).measure(.init(format: .cd, readable: readable, capacity: 359_844))
            Issue.record("A partly filled disc must not give a profile")
        } catch DiscTimingError.failed(let code, _) {
            #expect(code == "unreadable")
        }
        #expect(!disc.log.contains { $0[0] == 0xA8 })
    }

    @Test func refusesADiscTypeThatIsSwitchedOff() throws {
        let disc = try SimulatedDisc(stock("tyg03"), recorded: 2_200_000)
        var timer = makeTimer(disc)
        timer.ready = [.cd]
        #expect(throws: DiscTimingError.self) { _ = try timer.inspect() }
        #expect(!disc.log.contains { $0[0] == 0xA8 })
    }

    private func stock(_ slug: String) throws -> DiscProfile {
        try #require(DiscProfile.library.first { $0.id == "library:\(slug)" })
    }

    /// Finished discs that answer as DVD-ROM and BD-ROM, as real drives do, and one that does not.
    @Test(arguments: [("tyg03", "DVD-R", "TYG03", 2_297_888), ("arita-dvd-plus-r-f16", "DVD+R", "RITEK-F16-01", 2_295_104),
                      ("bd-r-verbatim-64099", "BD-R", "CMCMAG BA5", 12_219_392),
                      ("mkm-bd-r-verbatim-ime", "BD-R", "VERBAT IMe", 12_219_392)])
    func measuresAFinishedDVDAndBluRay(_ slug: String, _ kind: String, _ code: String, _ capacity: Int) throws {
        let truth = try stock(slug), readable = truth.format.setupClusters * 32
        let disc = try SimulatedDisc(truth, recorded: readable)
        let timer = makeTimer(disc)
        let found = try timer.inspect()
        #expect(found.format == truth.format && found.kind == kind && found.mediaId == code)
        #expect(found.readable == readable && found.capacity == capacity)
        let result = try timer.measure(.init(format: found.format, readable: found.readable, capacity: found.capacity))
        #expect(try twist(truth, result.fit, readable: readable) < 1)
        #expect(disc.log.allSatisfy { Self.changesNothing.contains($0[0]) })
        #expect(DiscProfile.library(kind: kind, mediaId: code).contains { $0.id == truth.id })
    }

    @Test func refusesPressedAndRewritableDiscs() throws {
        for (slug, profile) in [("tyg03", 0x0010), ("bd-r-verbatim-64099", 0x0040), ("bd-r-verbatim-64099", 0x0043)] as [(String, UInt16)] {
            let disc = try SimulatedDisc(stock(slug), recorded: 2_000_000)
            disc.answersAs = profile
            // A pressed disc has no maker's code for a recordable type.
            disc.onExecute = { $0[0] == 0xAD ? .check(0x5, 0x24, 0) : nil }
            #expect(throws: DiscTimingError.self, "\(slug) \(profile)") { _ = try makeTimer(disc).inspect() }
            #expect(!disc.log.contains { $0[0] == 0xA8 })
        }
    }

    /// The same bytes as `media_codes_come_from_the_right_fields` in the desktop app.
    @Test func readsTheMakersCodeOfADVD() {
        var minus = [UInt8](repeating: 0, count: 44)
        (minus[20], minus[28]) = (3, 4)
        minus.replaceSubrange(21..<26, with: Array("TYG03".utf8))
        #expect(MMCCDB.parseDVDMinusCode(minus) == "TYG03")
        #expect(MMCCDB.parseDVDMinusCode([UInt8](repeating: 0, count: 44)) == nil)
        var plus = [UInt8](repeating: 0, count: 260)
        plus.replaceSubrange(23..<30, with: Array("CMC MAG".utf8))
        plus.replaceSubrange(31..<34, with: Array("M01".utf8))
        #expect(MMCCDB.parseDVDPlusCode(plus) == "CMC MAG-M01-00")
        #expect(MMCCDB.parseDVDPlusCode([UInt8](repeating: 0, count: 10)) == nil)
    }

    // MARK: Real drives

    private struct Recording: Decodable {
        let format: DiscProfile.Format
        let kBps, readable, capacity: Int
        /// [sector, milliseconds or null] for each read, grouped as the measuring code asked for them.
        let steps: [[[Double?]]]
    }

    /// What a real drive answered for a real disc, through the measuring code that ships in the app.
    /// A finished BD-R (CMCMAG BA5) in a BP71N, burned with the preset `cmcmagBA5`.
    @Test func replaysARealBluRay() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/bdr-timing.json")
        let recording = try JSONDecoder().decode(Recording.self, from: Data(contentsOf: url))
        let script = try DiscTimingScript()
        var step = try script.begin(.init(format: recording.format, readable: recording.readable,
                                          capacity: recording.capacity, speeds: [recording.kBps]))
        var index = 0
        while true {
            switch step {
            case .speed: step = try script.next([])
            case .read(let lbas, _):
                let answer = try #require(recording.steps[safe: index], "the measuring code asked for more than the drive answered")
                try #require(answer.map { $0[0].map(UInt32.init) } == lbas.map(Optional.some), "step \(index)")
                index += 1
                step = try script.next(answer.map { $0[1] })
            case .done(let result):
                // One reading of this recording sits on the refusal limit: 0.5 without it, 1.0 with it.
                #expect(result.rmsDeg < 1.2 && result.kBps == recording.kBps && index == recording.steps.count)
                var burned = try stock("bd-r-verbatim-64099")
                (burned.innerMm, burned.outerMm) = (BluRayMediaPreset.cmcmagBA5.innerRadiusMm, BluRayMediaPreset.cmcmagBA5.outerRadiusMm)
                let off = try twist(burned, result.fit, readable: recording.readable)
                #expect(off < 5, "\(off)° from the burned track")
                return
            }
        }
    }

    @Test func theBurnerMeasuresTheSimulatedDrive() async throws {
        let measured = try await OpticalBurner().measure(.virtualCDDryRun) { _ in }
        #expect(measured.disc.format == .cd)
        #expect(try twist(maxell(), measured.result.fit, readable: CD.sectorsPerLayer) < 1)
    }

    // MARK: Drive robustness

    @Test func asksForTheATIPAtMostThreeTimes() throws {
        let transport = ScriptedTransport(VirtualBurnerTransport(mediaID: "97:26.66", profile: MMCCDB.cdRProfile))
        let session = BurnSession(transport: transport, pollInterval: 0)
        // MEDIUM ERROR, unrecovered read error.
        transport.intercept = { cdb, _ in cdb[0] == 0x43 ? .check(0x3, 0x11, 0) : nil }
        #expect(try session.readATIP() == nil)
        #expect(transport.count(0x43) == 3)

        transport.intercept = { [unowned transport] cdb, _ in
            cdb[0] == 0x43 && transport.count(0x43) < 5 ? .check(0x3, 0x11, 0) : nil
        }
        #expect(try session.readATIP()?.code == "97:26.66")
        #expect(transport.count(0x43) == 5)

        transport.intercept = { cdb, _ in cdb[0] == 0x43 ? .check(0x5, 0x20, 0) : nil }
        #expect(try session.readATIP() == nil)
        #expect(transport.count(0x43) == 6, "a drive without the command is asked once")
    }

    private func profileWriter() throws -> HybridISOWriter {
        var project = DiscProject.starter()
        project.mediaPreset = .cdR700
        project.discSpan = .lab
        return try HybridISOWriter(project: project, field: .blank(), discProfile: maxell())
    }

    @Test func neverRepeatsAFailedWrite() throws {
        for sense: (UInt8, UInt8) in [(0x3, 0x0C), (0x5, 0x21), (0x4, 0x44)] {
            let transport = ScriptedTransport(VirtualBurnerTransport(mediaID: "97:26.66", profile: MMCCDB.cdRProfile))
            transport.intercept = { cdb, _ in
                cdb[0] == 0x2A || cdb[0] == 0xAA ? .check(sense.0, sense.1, 0) : nil
            }
            #expect(throws: BurnError.self) {
                try BurnSession(transport: transport, pollInterval: 0).run(source: .writer(profileWriter()), speed: .max) { _ in }
            }
            #expect(transport.writes.count == 1, "sense \(sense)")
        }
    }

    @Test func refusesADiscWithAnotherCodeBeforeWriting() throws {
        let transport = ScriptedTransport(VirtualBurnerTransport(mediaID: "97:34.23", profile: MMCCDB.cdRProfile))
        #expect(throws: BurnError.self) {
            try BurnSession(transport: transport, pollInterval: 0).run(source: .writer(profileWriter()), speed: .max) { _ in }
        }
        #expect(transport.writes.isEmpty)
    }

    /// Media codes stay empty: a DVD probe has none, and a CD can fail to give one.
    @Test(arguments: [("CD-R", UInt16(0x0A)), ("CD-RW", 0x09), ("DVD-R", 0x1B), ("DVD+R", 0x11), ("DVD-RW", 0x11), ("DVD+RW", 0x1B)])
    func refusesAnotherTypeOfDiscBeforeAnyWriteCommand(_ kind: String, _ inserted: UInt16) throws {
        let profile = try #require(DiscProfile.library.first { $0.kind == kind })
        var project = DiscProject.starter()
        project.mediaPreset = profile.format == .cd ? .cdR700 : .dvdR47
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: .blank(), discProfile: profile)
        let transport = ScriptedTransport(VirtualBurnerTransport(profile: inserted))
        #expect(throws: HybridISOError.profileMismatch(profile.name)) {
            try BurnSession(transport: transport, pollInterval: 0).run(source: .writer(writer), speed: .max) { _ in }
        }
        // Not one command that sets up, starts or closes a write.
        let setsUpOrWrites: Set<UInt8> = [0x2A, 0xAA, 0x55, 0x54, 0xBB, 0xB6, 0x5B, 0x35, 0xA1, 0x04, 0x1B]
        #expect(!transport.log.isEmpty && transport.log.allSatisfy { !setsUpOrWrites.contains($0[0]) })
    }

    @Test(arguments: [("CD-R", DiscFormat.cdr700), ("CD-RW", .cdr700), ("DVD-R", .dvdr47), ("DVD+R", .dvdr47)])
    func aDryRunTakesEveryTypeThatHoloDiscBurns(_ kind: String, _ format: DiscFormat) async throws {
        let profile = try #require(DiscProfile.library.first { $0.kind == kind })
        var project = DiscProject.starter()
        project.mediaPreset = format == .cdr700 ? .cdR700 : .dvdR47
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: .blank(), discProfile: profile)
        var last: BurnProgress?
        for await progress in await OpticalBurner().burn(.writer(writer), drive: .virtualDrive(for: format), speed: .max) {
            last = progress
        }
        #expect(last?.stage == .completed)
    }

    @Test func waitsFiveSecondsForTheSameDisc() {
        func drive(_ bsd: String?, virtual: Bool = false) -> OpticalDrive {
            OpticalDrive(id: 9, vendor: "V", product: "P", revision: "1", bsdName: bsd, interconnect: "USB", kind: .cd,
                         isVirtual: virtual)
        }
        var settle = MediaSettle()
        #expect(settle.requiredSeconds == 5)
        let looks: [(OpticalDrive, TimeInterval, Bool)] = [
            (drive(nil), 100, true), // An empty tray does not wait.
            (drive("disk4"), 101, false), (drive("disk4"), 105.9, false), (drive("disk4"), 106, true),
            (drive("disk5"), 107, false), (drive("disk5"), 112, true), // A new node starts again.
            (drive("disk9", virtual: true), 113, true),
        ]
        for (drive, time, expected) in looks {
            let settled = settle.isSettled(drive, at: time)
            #expect(settled == expected, "at \(time) s")
        }
    }

    // MARK: The whole path to a real drive, with a simulated one behind it

    /// What the burner did. Its serial queue makes the calls; the lock makes reading them safe.
    private final class Bench: Sendable {
        static let drive = OpticalDrive(id: .max - 1, vendor: "HOLODISC", product: "Bench", revision: "1", bsdName: "bench",
                                        interconnect: "USB", kind: .cd, isVirtual: false)
        struct State {
            var looks = 0, opened = 0, unmounted: [String] = [], firstOpen: TimeInterval?
            var commands: [UInt8] = []
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        func burner(settle: TimeInterval, recorded: Int = 350_000) -> OpticalBurner {
            OpticalBurner(hardware: .init(
                drives: { self.state.withLock { $0.looks += 1 }; return [Self.drive] },
                open: { _ in
                    self.state.withLock {
                        $0.opened += 1
                        $0.firstOpen = $0.firstOpen ?? ProcessInfo.processInfo.systemUptime
                    }
                    let maxell = try #require(DiscProfile.library.first { $0.id == "library:maxell-cd-r-700" })
                    let disc = try SimulatedDisc(maxell, recorded: recorded)
                    disc.onExecute = { cdb in self.state.withLock { $0.commands.append(cdb[0]) }; return nil }
                    return disc
                },
                unmount: { name in self.state.withLock { $0.unmounted.append(name) } },
                settle: MediaSettle(requiredSeconds: settle)))
        }
    }

    @Test func onlyDiscSetupWaitsForANewDisc() async throws {
        // An hour: an ordinary check or burn that waited at all would never finish.
        let ordinary = Bench(), burner = ordinary.burner(settle: 3600)
        _ = try? await burner.probe(Bench.drive)
        var project = DiscProject.starter()
        project.mediaPreset = .cdR700
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: labField())
        for await _ in await burner.burn(.writer(writer), drive: Bench.drive, speed: .max) {}
        #expect(ordinary.state.withLock { $0.opened } == 2 && ordinary.state.withLock { $0.looks } == 0)

        for step in 0..<2 {
            let bench = Bench(), burner = bench.burner(settle: 0.3)
            let start = ProcessInfo.processInfo.systemUptime
            if step == 0 { _ = try? await burner.probe(Bench.drive, settling: true) }
            else { _ = try await burner.measure(Bench.drive) { _ in } }
            let opened = try #require(bench.state.withLock { $0.firstOpen })
            #expect(opened - start >= 0.3, "step \(step) spoke to the drive too early")
        }
    }

    @Test func aDiscThatWasAlreadyInTheDriveDoesNotWait() async throws {
        let bench = Bench(), burner = bench.burner(settle: 0.3)
        burner.noticed(Bench.drive)
        try await Task.sleep(for: .milliseconds(320))
        _ = try? await burner.probe(Bench.drive, settling: true)
        #expect(bench.state.withLock { $0.looks } == 1, "one look is enough")
    }

    /// macOS mounts a finished disc, and then nobody gets the drive for a probe.
    @Test func aMountedDiscIsAFinishedDiscAndNotAnError() async throws {
        let unmounted = OSAllocatedUnfairLock(initialState: 0)
        func line(_ code: IOReturn) async -> String {
            let burner = OpticalBurner(hardware: .init(
                drives: { [Bench.drive] }, open: { _ in throw BurnError.openFailed(code) },
                unmount: { _ in unmounted.withLock { $0 += 1 } }, settle: MediaSettle(requiredSeconds: 0)))
            do { _ = try await burner.probe(Bench.drive, settling: true); return "" } catch { return DriveIssue.text(for: error) }
        }
        let mounted = await line(kIOReturnBusy)
        #expect(mounted == "Finished disc")
        #expect(DriveIssue(mounted) == .finishedDisc)
        #expect(unmounted.withLock { $0 } == 0, "a probe never unmounts")
        // Another app has the drive, or it is gone: say so, with the code.
        for code in [kIOReturnExclusiveAccess, kIOReturnNoDevice, kIOReturnUnsupported] {
            let text = await line(code)
            #expect(text.contains("IOReturn 0x"))
            #expect(DriveIssue(text) == .problem(text))
        }
    }

    @Test func onlyAnEmptyDriveIsNoProblem() {
        for text in [nil, "", DriveIssue.trayOpenText, DriveIssue.text(for: BurnError.noMedium),
                     "TEST UNIT READY failed — MEDIUM NOT PRESENT - TRAY OPEN"] {
            #expect(DriveIssue(text) == .empty)
        }
        #expect(DriveIssue("LOGICAL UNIT IS IN PROCESS OF BECOMING READY") == .starting)
        for error in [BurnError.notBlank, .wrongProfile("CD-ROM"), .notReady("Media removal prevented")] {
            let text = DriveIssue.text(for: error)
            #expect(DriveIssue(text) == .problem(text))
        }
    }

    /// A failure sends the log once. A cancel sends none, and a refusal before the first step has nothing to send.
    @Test func onlyAFailedMeasurementSendsALog() async throws {
        func logs(recorded: Int = 350_000, cancelled: Bool = false, _ answer: @escaping @Sendable ([UInt8]) -> SCSIResult?) async -> [DiscTimingLog] {
            let sent = OSAllocatedUnfairLock(initialState: [DiscTimingLog]())
            let job = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
            let burner = OpticalBurner(hardware: .init(
                drives: { [Bench.drive] },
                open: { _ in
                    let maxell = try #require(DiscProfile.library.first { $0.id == "library:maxell-cd-r-700" })
                    let disc = try SimulatedDisc(maxell, recorded: recorded)
                    disc.onExecute = { cdb in
                        if cancelled, cdb[0] == 0xA8 { job.withLock { $0 }?.cancel() }
                        return answer(cdb)
                    }
                    return disc
                },
                unmount: { _ in }, settle: MediaSettle(requiredSeconds: 0)))
            let task = Task {
                while job.withLock({ $0 }) == nil { await Task.yield() }
                _ = try? await burner.measure(Bench.drive) { if case .failed(let log) = $0 { sent.withLock { $0.append(log) } } }
            }
            job.withLock { $0 = task }
            await task.value
            return sent.withLock { $0 }
        }
        let silent = await logs { $0[0] == 0xA8 ? .check(0x3, 0x11, 0) : nil }
        #expect(silent.count == 1 && silent.first?.error.code == "slow" && silent.first?.disc.mediaId == "97:26.66")
        let gone = await logs { $0[0] == 0xA8 ? SCSIResult(ioReturn: kIOReturnNoDevice, status: 0, sense: nil, transferred: 0) : nil }
        #expect(gone.count == 1 && gone.first?.error.code == "drive" && gone.first?.steps.count == 2)
        #expect(await logs(cancelled: true) { $0[0] == 0xA8 ? .check(0x3, 0x11, 0) : nil }.isEmpty)
        #expect(await logs(recorded: 284_276) { _ in nil }.isEmpty)
    }

    @Test func stoppingEndsTheWait() async throws {
        let bench = Bench(), burner = bench.burner(settle: 3600)
        let job = Task { try await burner.measure(Bench.drive) { _ in } }
        while bench.state.withLock({ $0.looks }) == 0 { try await Task.sleep(for: .milliseconds(1)) }
        job.cancel()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
        #expect(bench.state.withLock { $0.opened } == 0)
    }

    /// The person presses Cancel, and the drive has already written everything. The disc is good.
    @Test(arguments: [BurnStage.writing, .completed])
    func cancelAtTheEndOfABurnLeavesADiscToMeasure(_ pressedAt: BurnStage) async throws {
        var project = DiscProject.starter()
        project.mediaPreset = .cdR700
        project.discSpan = .lab
        let writer = try HybridISOWriter(project: project, field: labField())
        let burner = OpticalBurner(), drive = OpticalDrive.virtualDrive(for: .cdr700)
        let job = OSAllocatedUnfairLock<Task<OpticalBurner.DiscMeasurement, Error>?>(initialState: nil)
        let stages = OSAllocatedUnfairLock(initialState: [BurnStage]())
        let burn = Task {
            while job.withLock({ $0 }) == nil { try await Task.sleep(for: .milliseconds(1)) }
            return try await burner.burnAndMeasure(writer, drive: drive) { update in
                guard case .burning(let progress) = update else { return }
                stages.withLock { $0.append(progress.stage) }
                guard progress.stage == pressedAt, progress.fraction == 1 else { return }
                #expect(!progress.canCancel)
                job.withLock { $0 }?.cancel()
            }
        }
        job.withLock { $0 = burn }
        await #expect(throws: CancellationError.self) { _ = try await burn.value }
        #expect(stages.withLock { $0.last } == .completed)
        let measured = try await burner.measure(drive) { _ in }
        #expect(measured.result.rmsDeg < 1)
    }

    private func labField() -> HologramField {
        var field = HologramField.blank(radialBins: 32, angularBins: 64)
        for i in field.brightness.indices { field.brightness[i] = 1; field.layerIndex[i] = 0 }
        return field
    }

    // MARK: --measure-disc

    private final class Lines: Sendable {
        let all = OSAllocatedUnfairLock(initialState: [String]())
        func add(_ line: String) { all.withLock { $0.append(line) } }
        var text: String { all.withLock { $0.joined(separator: "\n") } }
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "holodisc-measure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func theCommandMeasuresTheDriveAndSavesTheResult() async throws {
        let folder = try scratch(), bench = Bench(), said = Lines(), errors = Lines()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appending(path: "disc.json")
        let code = await MeasureDiscCommand.run(["HoloDiscMac", "--measure-disc", output.path], burner: bench.burner(settle: 0),
                                                drives: [.virtualCDDryRun, Bench.drive], say: said.add, complain: errors.add)
        #expect(code == 0, "\(errors.text)")
        #expect(said.text.contains("Drive: HOLODISC Bench") && said.text.contains("Measuring: 100%"))

        let data = try Data(contentsOf: output)
        let report = try JSONDecoder().decode(MeasureDiscCommand.Report.self, from: data)
        #expect(report.drive == "HOLODISC Simulated CD" && report.kind == "CD-R" && report.mediaId == "97:26.66")
        #expect(report.readable == 350_000 && report.capacity == 359_844 && report.positions > 5 && report.kBps > 0)
        #expect(report.seconds >= 0 && report.rmsDeg < 1)
        #expect(try twist(maxell(), report.fit, readable: 350_000) < 1)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["drive", "kind", "mediaId", "readable", "capacity", "fit", "rmsDeg", "positions", "kBps", "seconds"])

        let state = bench.state.withLock { $0 }
        #expect(state.unmounted == ["bench"] && state.opened == 1)
        #expect(state.commands.count > 100 && state.commands.allSatisfy(Self.changesNothing.contains))
    }

    @Test func theCommandFailsWithAReason() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appending(path: "disc.json")
        var second = Bench.drive
        second.id -= 1
        let cases: [([String], [OpticalDrive], Int, Int32, String)] = [
            (["--measure-disc"], [Bench.drive], 350_000, 2, "Usage"),
            (["--measure-disc", output.path], [.virtualCDDryRun], 350_000, 1, "No disc burner found."),
            (["--measure-disc", output.path], [Bench.drive, second], 350_000, 1, "More than one drive has a disc."),
            (["--measure-disc", folder.appending(path: "none/disc.json").path], [Bench.drive], 350_000, 1, "Cannot write to"),
            (["--measure-disc", output.path], [Bench.drive], 5000, 1, "Measurement failed: "),
        ]
        for (arguments, drives, recorded, expected, reason) in cases {
            let errors = Lines()
            let code = await MeasureDiscCommand.run(["HoloDiscMac"] + arguments,
                                                    burner: Bench().burner(settle: 0, recorded: recorded), drives: drives,
                                                    say: { _ in }, complain: errors.add)
            #expect(code == expected && errors.text.contains(reason), "\(errors.text)")
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))

        var empty = second
        empty.bsdName = nil
        #expect(try MeasureDiscCommand.pick([empty, Bench.drive]) == Bench.drive)
        #expect(try MeasureDiscCommand.pick([empty]) == empty)
    }
}
