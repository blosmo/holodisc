import Foundation
import JavaScriptCore

public struct DiscTimingOptions: Codable, Sendable, Equatable {
    public var format: DiscProfile.Format
    /// Recorded sectors that can be read back.
    public var readable: Int
    /// Sectors of the whole blank.
    public var capacity: Int
    /// Read speeds in kB/s, best first.
    public var speeds: [Int]

    /// The first speeds are the ones a real drive held at a constant spindle speed.
    static func speeds(for format: DiscProfile.Format) -> [Int] {
        switch format {
        case .cd: [2822, 4233, 1764, 1411]
        case .dvd: [5540, 8310, 2770, 11080]
        case .bd: [17984, 26976, 8992]
        }
    }

    public init(format: DiscProfile.Format, readable: Int, capacity: Int, speeds: [Int]? = nil) {
        self.format = format
        self.readable = readable
        self.capacity = capacity
        self.speeds = speeds ?? Self.speeds(for: format)
    }
}

public struct DiscTimingResult: Codable, Sendable, Equatable {
    public struct Fit: Codable, Sendable, Equatable {
        public var sectors: Int
        public var sectorLengthMm: Double
        public var inner: Double
        public var outer: Double
        public var pitch: [Double]
    }
    public var fit: Fit
    /// How far the reads disagree with the fitted spiral.
    public var rmsDeg: Double
    public var positions: Int
    public var kBps: Int
}

public enum DiscTimingError: Error, LocalizedError, Equatable {
    /// The shared measuring code gave up. `code` is one of its six reasons.
    case failed(code: String, message: String)
    case blankDisc
    case unsupportedDisc(String)
    case script(String)

    public var errorDescription: String? {
        switch self {
        case .failed(_, let message): message
        case .blankDisc: "This disc is blank. Put in a finished disc from the same pack."
        case .unsupportedDisc: "Put in a finished CD-R, DVD-R, DVD+R or BD-R from the pack you want to set up."
        case .script(let detail): "The measuring code did not run: \(detail)"
        }
    }
}

/// `src/bd/discTimingHost.ts` in JavaScriptCore. It decides every read; the host only sends and times them.
final class DiscTimingScript {
    enum Step: Equatable {
        case speed(kBps: UInt32, progress: Double)
        case read(lbas: [UInt32], progress: Double)
        case done(DiscTimingResult)
    }

    private struct Reply: Decodable {
        let type: String
        let kBps: UInt32?
        let lbas: [UInt32]?
        let progress: Double?
        let result: DiscTimingResult?
        let code: String?
        let message: String?
    }

    private let context: JSContext

    init() throws {
        guard let context = JSContext(),
              let url = Bundle.main.url(forResource: "DiscTiming", withExtension: "js")
                ?? Bundle.module.url(forResource: "DiscTiming", withExtension: "js") else {
            throw DiscTimingError.script("DiscTiming.js is missing")
        }
        self.context = context
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        if let exception = context.exception { throw DiscTimingError.script(exception.toString() ?? "unknown error") }
    }

    func begin(_ options: DiscTimingOptions) throws -> Step {
        try call("beginDiscTiming", String(decoding: JSONEncoder().encode(options), as: UTF8.self))
    }

    /// Milliseconds for each read, in order. Nil marks a failed read.
    func next(_ times: [Double?]) throws -> Step {
        try call("nextDiscTiming", String(decoding: JSONEncoder().encode(times), as: UTF8.self))
    }

    private func call(_ name: String, _ json: String) throws -> Step {
        let value = context.objectForKeyedSubscript(name)?.call(withArguments: [json])
        if let exception = context.exception {
            context.exception = nil
            throw DiscTimingError.script(exception.toString() ?? "unknown error")
        }
        guard let text = value?.toString(),
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(text.utf8)) else {
            throw DiscTimingError.script("unreadable reply")
        }
        switch reply.type {
        case "speed":
            guard let kBps = reply.kBps else { break }
            return .speed(kBps: kBps, progress: reply.progress ?? 0)
        case "read":
            guard let lbas = reply.lbas else { break }
            return .read(lbas: lbas, progress: reply.progress ?? 0)
        case "done":
            guard let result = reply.result else { break }
            return .done(result)
        case "failed":
            throw DiscTimingError.failed(code: reply.code ?? "mismatch",
                                         message: reply.message ?? "The disc could not be measured.")
        default: break
        }
        throw DiscTimingError.script("unexpected step \(reply.type)")
    }
}

/// Lets only the commands a measurement needs reach the drive. None of them can change a disc.
final class ReadOnlyTransport: MMCTransport {
    static let allowed: Set<MMCCDB.Opcode> = [
        .testUnitReady, .getConfiguration, .readTOC, .readDiscInformation, .readTrackInformation,
        .inquiry, .setCDSpeed, .read12, .readDiscStructure,
    ]
    private let inner: MMCTransport

    init(_ inner: MMCTransport) { self.inner = inner }

    func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                 timeoutMs: UInt32) -> SCSIResult {
        guard direction != .write, let opcode = cdb.first.flatMap(MMCCDB.Opcode.init(rawValue:)),
              Self.allowed.contains(opcode) else { return .check(0x5, 0x20, 0) }
        return inner.execute(cdb, direction: direction, buffer: buffer, timeoutMs: timeoutMs)
    }

    func close() { inner.close() }
}

/// What the drive says about a finished disc, before the first timed read.
public struct FinishedDisc: Sendable, Equatable, Encodable {
    public var format: DiscProfile.Format
    public var kind: String
    public var mediaId: String?
    public var drive: String
    public var readable: Int
    public var capacity: Int

    public init(format: DiscProfile.Format, kind: String, mediaId: String?, drive: String, readable: Int, capacity: Int) {
        (self.format, self.kind, self.mediaId) = (format, kind, mediaId)
        (self.drive, self.readable, self.capacity) = (drive, readable, capacity)
    }

    private enum Key: CodingKey { case format, kind, mediaId, drive, readable, capacity }
    /// A disc without a code says `null`, as on Windows and Linux.
    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(format, forKey: .format)
        try fields.encode(kind, forKey: .kind)
        try fields.encode(mediaId, forKey: .mediaId)
        try fields.encode(drive, forKey: .drive)
        try fields.encode(readable, forKey: .readable)
        try fields.encode(capacity, forKey: .capacity)
    }
}

/// One failed measurement for a bug report. It holds no serial number, no name and no path, and it stays
/// in memory until the person saves it. The same shape as `TimingLog` in `desktop/src/lib/discSetup.ts`.
public struct DiscTimingLog: Sendable, Encodable {
    public enum Step: Sendable, Equatable, Encodable {
        case speed(kBps: UInt32)
        /// Milliseconds for each read. Nil marks a read that failed or was left out.
        case read(lbas: [UInt32], ms: [Double?])

        private enum Key: CodingKey { case kBps, lbas, ms }
        public func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: Key.self)
            switch self {
            case .speed(let kBps): try fields.encode(kBps, forKey: .kBps)
            case .read(let lbas, let ms):
                try fields.encode(lbas, forKey: .lbas)
                try fields.encode(ms, forKey: .ms)
            }
        }
    }
    public struct Problem: Sendable, Equatable, Encodable {
        public var code: String
        public var message: String
    }

    public var holodisc = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    public var system = "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
    public var disc: FinishedDisc
    public var steps: [Step]
    public var error: Problem

    public init(disc: FinishedDisc, steps: [Step], error: Error) {
        self.disc = disc
        self.steps = steps
        self.error = if case .failed(let code, let message) = error as? DiscTimingError {
            Problem(code: code, message: message)
        } else {
            Problem(code: "drive", message: error.localizedDescription)
        }
    }

    public func exported() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Times about a thousand single-sector reads and turns them into a spiral. See `docs/DISC_SETUP.md`.
struct DiscTimer {
    let transport: MMCTransport
    /// Monotonic milliseconds.
    var clock: () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }
    var isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    var pollInterval: TimeInterval = 0.25
    /// Milliseconds before one step ends. A healthy step takes a few seconds.
    var stepLimit = 30_000.0
    /// The disc types a measurement may start for.
    var ready = DiscProfile.Format.measurementReady

    init(_ transport: MMCTransport) { self.transport = ReadOnlyTransport(transport) }

    /// Status queries only.
    func inspect() throws -> FinishedDisc {
        if isCancelled() { throw BurnError.cancelled }
        let session = BurnSession(transport: transport, isCancelled: isCancelled, pollInterval: pollInterval)
        try session.run("TEST UNIT READY", MMCCDB.testUnitReady(), retries: 80, cancellable: true)
        let inquiry = MMCCDB.parseInquiry(try session.read("INQUIRY", MMCCDB.inquiry(), length: 96, minimumLength: 36))
        var profile = MMCCDB.currentProfile(
            try session.read("GET CONFIGURATION", MMCCDB.getConfiguration(), length: 8))
        // Some drives call a finished CD-R a CD-ROM. The ATIP still tells them apart.
        var atip: BurnSession.ATIP?
        if MMCCDB.isCDProfile(profile) || profile == 0 || profile == 0x0008 {
            atip = try session.readATIP(cancellable: true)
        }
        if let atip { profile = atip.profile }
        // A finished DVD-R answers as DVD-ROM, and a finished BD-R can answer as BD-ROM. Only a
        // recordable disc has the maker's code, so a pressed film is still refused.
        var mediaId = atip?.code
        switch profile {
        case 0x0010:
            mediaId = dvdMinusCode(session)
            if mediaId != nil { profile = 0x0011 } else {
                mediaId = dvdPlusCode(session)
                if mediaId != nil { profile = 0x001B }
            }
        case 0x0011, 0x0013, 0x0014: mediaId = dvdMinusCode(session)
        case 0x001A, 0x001B: mediaId = dvdPlusCode(session)
        case 0x0040, 0x0041, 0x0042:
            if let info = bdDiscInformation(session) {
                if profile == 0x0040, MMCCDB.parseBDPolarity(info) != nil { profile = 0x0041 }
                mediaId = MMCCDB.parseBDDiscMediaID(info)
            }
        default: break
        }
        guard let name = MMCCDB.recordableKind(profile) else {
            throw DiscTimingError.unsupportedDisc(MMCCDB.profileName(profile))
        }
        let format: DiscProfile.Format
        let capacity: Int
        switch profile {
        case MMCCDB.cdRProfile, MMCCDB.cdRWProfile:
            guard let atip else { throw DiscTimingError.unsupportedDisc("\(name) without a readable length") }
            (format, capacity) = (.cd, Int(atip.sectors))
        case 0x0011, 0x0013, 0x0014: (format, capacity) = (.dvd, 2_297_888)
        case 0x001A, 0x001B: (format, capacity) = (.dvd, 2_295_104)
        default: (format, capacity) = (.bd, BD.sectorsPerLayer)
        }
        guard ready.contains(format) else { throw DiscTimingError.unsupportedDisc(name) }
        let info = MMCCDB.parseDiscInformation(
            try session.read("READ DISC INFORMATION", MMCCDB.readDiscInformation(), length: 34, minimumLength: 34))
        guard !info.isBlank else { throw DiscTimingError.blankDisc }
        let track = try session.readTrackInformation(isCD: format == .cd)
        guard track.trackStartLBA == 0 else { throw DiscTimingError.unsupportedDisc("a disc whose first track starts late") }
        // A CD track written in one go ends with two run-out sectors that hold no data.
        let recorded = Int(track.trackSize) - (format == .cd ? 2 : 0)
        return FinishedDisc(format: format, kind: name, mediaId: mediaId,
                            drive: "\(inquiry.vendor) \(inquiry.product)".trimmingCharacters(in: .whitespaces),
                            readable: max(0, min(recorded, capacity)), capacity: capacity)
    }

    private func dvdMinusCode(_ session: BurnSession) -> String? {
        structure(session, "DVD-R", MMCCDB.readDVDStructure(format: 0x0E, allocation: 44), 44)
            .flatMap(MMCCDB.parseDVDMinusCode)
    }

    private func dvdPlusCode(_ session: BurnSession) -> String? {
        structure(session, "DVD+R", MMCCDB.readDVDStructure(format: 0x11, allocation: 260), 260)
            .flatMap(MMCCDB.parseDVDPlusCode)
    }

    private func bdDiscInformation(_ session: BurnSession) -> [UInt8]? {
        structure(session, "BD", MMCCDB.readBDDiscInformation(), 256)
    }

    /// Nil when the drive refuses, which it does on a disc of another type.
    private func structure(_ session: BurnSession, _ name: String, _ cdb: [UInt8], _ length: Int) -> [UInt8]? {
        try? session.read("READ DISC STRUCTURE \(name)", cdb, length: length, minimumLength: 4)
    }

    func measure(_ options: DiscTimingOptions, progress: (Double) -> Void = { _ in },
                 record: (DiscTimingLog.Step) -> Void = { _ in }) throws -> DiscTimingResult {
        let script = try DiscTimingScript()
        var sector = [UInt8](repeating: 0, count: BD.bytesPerSector)
        defer {
            // Give the drive its full read speed back.
            _ = transport.execute(MMCCDB.setCDSpeed(readKBs: 0xFFFF), direction: .none, buffer: nil,
                                  timeoutMs: BurnSession.shortTimeout)
        }
        var step = try script.begin(options)
        while true {
            if isCancelled() { throw BurnError.cancelled }
            switch step {
            case .done(let result):
                progress(1)
                return result
            case .speed(let kBps, let fraction):
                progress(fraction)
                // A drive may refuse a speed. The shared code notices from the timing.
                _ = transport.execute(MMCCDB.setCDSpeed(readKBs: kBps), direction: .none, buffer: nil,
                                      timeoutMs: BurnSession.shortTimeout)
                record(.speed(kBps: kBps))
                step = try script.next([])
            case .read(let lbas, let fraction):
                progress(fraction)
                // Prepare everything first. Nothing else may happen between two reads.
                let commands = lbas.map(MMCCDB.timedRead(lba:))
                var times = [Double?](repeating: nil, count: commands.count)
                var last = SCSIResult.good
                let started = clock()
                sector.withUnsafeMutableBytes { buffer in
                    for i in commands.indices where clock() - started < stepLimit {
                        last = transport.execute(commands[i], direction: .read, buffer: buffer,
                                                 timeoutMs: BurnSession.shortTimeout)
                        let now = clock()
                        if last.ok { times[i] = now }
                    }
                }
                record(.read(lbas: lbas, ms: times))
                if last.sense?.asc == 0x3A { throw BurnError.noMedium }
                if last.ioReturn != 0, times.allSatisfy({ $0 == nil }) {
                    throw BurnError.command("READ(12)", BurnSession.describe(last))
                }
                step = try script.next(times)
            }
        }
    }
}

/// A finished disc in a drive that turns at a steady rate. It answers like `run()` in
/// `src/bd/discTiming.test.ts` and keeps its own clock, so a measurement takes seconds and no hardware.
public final class SimulatedDisc: MMCTransport {
    public private(set) var log: [[UInt8]] = []
    /// Milliseconds on the simulated clock.
    public private(set) var clock = 0.0
    private let track: FittedSpiral
    private let recorded: Int
    private let mediaId: String
    private let vendor: String
    private let product: String
    private var turned = 0.0
    private var seed = 7
    private var hint = 0
    /// Answers every read at once, as a drive does from its memory.
    var cached = false
    var onExecute: (([UInt8]) -> SCSIResult?)?

    /// The profile number the drive answers. A finished DVD-R or BD-R often answers as a pressed disc.
    var answersAs: UInt16

    public init(_ profile: DiscProfile, recorded: Int, vendor: String = "HOLODISC", product: String? = nil) throws {
        track = try FittedSpiral(profile.fit)
        self.recorded = recorded
        mediaId = profile.mediaId
        self.vendor = vendor
        switch profile.format {
        case .cd: (answersAs, self.product) = (MMCCDB.cdRProfile, product ?? "Simulated CD")
        case .dvd: (answersAs, self.product) = (profile.kind.hasPrefix("DVD+") ? 0x001B : 0x0010, product ?? "Simulated DVD")
        case .bd: (answersAs, self.product) = (0x0040, product ?? "Simulated BD")
        }
    }

    /// The disc that a virtual drive holds after a test burn.
    static func finished(in drive: OpticalDrive) throws -> SimulatedDisc {
        let (format, id): (DiscProfile.Format, String) = switch drive.kind {
        case .cd: (.cd, "library:maxell-cd-r-700")
        case .dvd: (.dvd, "library:tyg03")
        case .bd: (.bd, "library:bd-r-verbatim-64099")
        }
        guard let stock = DiscProfile.library.first(where: { $0.id == id }) else {
            throw DiscTimingError.unsupportedDisc("no simulated disc")
        }
        return try SimulatedDisc(stock, recorded: format.setupClusters * BD.sectorsPerCluster)
    }

    private func random() -> Double {
        seed = seed * 48271 % 2_147_483_647
        return Double(seed) / 2_147_483_647
    }

    private func noise() -> Double {
        // `log` alone would name the command log above.
        let radius = (-2 * Foundation.log(random())).squareRoot()
        return radius * cos(2 * Double.pi * random())
    }

    /// Milliseconds at which the drive answers a read of `lba`.
    private func answer(_ lba: Double) -> Double {
        if cached {
            clock += 0.4
            return clock
        }
        let sign: Double = track.fit.format == .dvdr47 ? 1 : -1
        // The drive reads this far before it can answer: a DVD block, a whole Blu-ray cluster.
        let end = switch track.fit.format {
        case .cdr700: lba + 211.0 / 98
        case .dvdr47: lba + 16
        case .bdr25: ((lba / Double(BD.sectorsPerCluster)).rounded(.down) + 1) * Double(BD.sectorsPerCluster)
        }
        let angle = sign * track.locate(sector: end, hint: &hint).theta / (2 * .pi)
        let period = 18.4 * (1 + 0.002 * sin(clock / 60000))
        // A seek takes 1.2 to 6 turns, then the drive waits for the sector to pass.
        let earliest = turned + 1.2 + 4.5 * random()
        let next = (earliest - angle).rounded(.up) + angle
        clock += (next - turned) * period
        turned = next
        _ = random() // `run()` draws here to decide on a failed read.
        let jitter = noise() * 0.06
        return clock + jitter + (random() < 0.03 ? 3 + 9 * random() : 0)
    }

    /// The time stamp of the newest answer, including its jitter.
    public private(set) var answeredAt = 0.0

    public func execute(_ cdb: [UInt8], direction: TransferDirection, buffer: UnsafeMutableRawBufferPointer?,
                        timeoutMs: UInt32) -> SCSIResult {
        log.append(cdb)
        if let forced = onExecute?(cdb) { return forced }
        func fill(_ bytes: [UInt8]) -> SCSIResult {
            guard let buffer else { return .good }
            let n = min(bytes.count, buffer.count)
            for i in 0..<n { buffer[i] = bytes[i] }
            return SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: UInt64(n))
        }
        switch cdb.first.flatMap(MMCCDB.Opcode.init(rawValue:)) {
        case .testUnitReady, .setCDSpeed: return .good
        case .inquiry:
            var b = [UInt8](repeating: 0x20, count: 36)
            b[0] = 0x05
            for (i, c) in vendor.utf8.prefix(8).enumerated() { b[8 + i] = c }
            for (i, c) in product.utf8.prefix(16).enumerated() { b[16 + i] = c }
            return fill(b)
        case .getConfiguration:
            var b = [UInt8](repeating: 0, count: 8)
            b[3] = 4
            MMCCDB.put16(&b, 6, answersAs)
            return fill(b)
        case .readTOC:
            guard track.fit.format == .cdr700 else { return .check(0x5, 0x24, 0) }
            var b = [UInt8](repeating: 0, count: 32)
            b[1] = 30
            b[6] = 0x80
            let code = mediaId.split(whereSeparator: { ":.".contains($0) }).compactMap { UInt8($0) }
            if code.count == 3 { b.replaceSubrange(8..<11, with: code) }
            let frames = track.fit.sectors + 150
            b[12] = UInt8(frames / 4500); b[13] = UInt8(frames / 75 % 60); b[14] = UInt8(frames % 75)
            return fill(b)
        case .readDiscStructure:
            guard let b = structure(cdb) else { return .check(0x5, 0x24, 0) }
            return fill(b)
        case .readDiscInformation:
            var b = [UInt8](repeating: 0, count: 34)
            b[1] = 32; b[2] = 0x0E; b[3] = 1; b[4] = 1
            return fill(b)
        case .readTrackInformation:
            var b = [UInt8](repeating: 0, count: 48)
            b[1] = 46; b[2] = 1; b[3] = 1
            MMCCDB.put32(&b, 24, UInt32(recorded + (track.fit.format == .cdr700 ? 2 : 0)))
            return fill(b)
        case .read12:
            let lba = Int(MMCCDB.be32(cdb, 2))
            guard lba < recorded else { return .check(0x5, 0x21, 0) }
            answeredAt = answer(Double(lba))
            return SCSIResult(ioReturn: 0, status: 0, sense: nil, transferred: UInt64(BD.bytesPerSector))
        default: return .check(0x5, 0x20, 0)
        }
    }

    /// The maker's code, where each recordable type keeps it.
    private func structure(_ cdb: [UInt8]) -> [UInt8]? {
        let code = Array(mediaId.utf8)
        switch (track.fit.format, cdb[1] & 0x0F, cdb[7]) {
        case (.dvdr47, 0, 0x0E) where answersAs != 0x001B && !mediaId.isEmpty:
            var b = [UInt8](repeating: 0, count: 44)
            (b[1], b[20], b[28]) = (42, 3, 4)
            b.replaceSubrange(21..<27, with: (code + [UInt8](repeating: 0, count: 12))[0..<6])
            b.replaceSubrange(29..<35, with: (code + [UInt8](repeating: 0, count: 12))[6..<12])
            return b
        case (.dvdr47, 0, 0x11) where answersAs == 0x001B && mediaId.count > 3:
            // Maker, type and a two-digit revision, each after a dash.
            let parts = mediaId.split(separator: "-", omittingEmptySubsequences: false).map { Array($0.utf8) }
            guard parts.count == 3, let revision = UInt8(String(decoding: parts[2], as: UTF8.self)) else { return nil }
            var b = [UInt8](repeating: 0, count: 260)
            b.replaceSubrange(23..<(23 + min(8, parts[0].count)), with: parts[0].prefix(8))
            b.replaceSubrange(31..<(31 + min(3, parts[1].count)), with: parts[1].prefix(3))
            b[34] = revision
            return b
        case (.bdr25, 1, 0):
            var b = [UInt8](repeating: 0, count: 256)
            // One DI unit of a single-layer BD-R, written dark-on-bright (HTL).
            (b[1], b[16]) = (114, 0x12)
            b.replaceSubrange(4..<6, with: Array("DI".utf8))
            b.replaceSubrange(12..<15, with: Array("BDR".utf8))
            let parts = mediaId.split(maxSplits: 1, whereSeparator: { $0 == "-" || $0 == " " })
            for (offset, part) in zip([104, 110], parts) {
                for (i, c) in part.utf8.prefix(offset == 104 ? 6 : 3).enumerated() { b[offset + i] = c }
            }
            return b
        default: return nil
        }
    }

    public func close() {}
}
