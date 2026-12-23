import Foundation
import JavaScriptCore

/// DVD timing waits for one confirmed measurement on a real DVD. DVDs use the product list until then.
public let dvdTimingReady = false

public struct DiscTimingOptions: Codable, Sendable, Equatable {
    public var format: DiscProfile.Format
    /// Recorded sectors that can be read back.
    public var readable: Int
    /// Sectors of the whole blank.
    public var capacity: Int
    /// Read speeds in kB/s, best first.
    public var speeds: [Int]

    public init(format: DiscProfile.Format, readable: Int, capacity: Int, speeds: [Int]? = nil) {
        self.format = format
        self.readable = readable
        self.capacity = capacity
        self.speeds = speeds ?? (format == .cd ? [2822, 4233, 1764, 1411] : [8310, 11080, 5540, 2770])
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
    /// The shared measuring code gave up. `code` is one of its five reasons.
    case failed(code: String, message: String)
    case blankDisc
    case unsupportedDisc(String)
    case script(String)

    public var errorDescription: String? {
        switch self {
        case .failed(_, let message): message
        case .blankDisc: "This disc is blank. Only a finished disc can be measured."
        case .unsupportedDisc(let name): "This disc cannot be measured. Found: \(name)."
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
        .inquiry, .setCDSpeed, .read12,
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
public struct FinishedDisc: Sendable, Equatable {
    public var format: DiscProfile.Format
    public var kind: String
    public var mediaId: String?
    public var drive: String
    public var readable: Int
    public var capacity: Int
}

/// Times about a thousand single-sector reads and turns them into a spiral. See `docs/DISC_SETUP.md`.
struct DiscTimer {
    let transport: MMCTransport
    /// Monotonic milliseconds.
    var clock: () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }
    var isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    var pollInterval: TimeInterval = 0.25
    var allowsDVD = dvdTimingReady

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
        let name = MMCCDB.profileName(profile)
        let format: DiscProfile.Format
        let capacity: Int
        switch profile {
        case MMCCDB.cdRProfile, MMCCDB.cdRWProfile:
            guard let atip else { throw DiscTimingError.unsupportedDisc("\(name) without a readable length") }
            (format, capacity) = (.cd, Int(atip.sectors))
        case 0x0011, 0x0013, 0x0014: (format, capacity) = (.dvd, 2_297_888)
        case 0x001A, 0x001B: (format, capacity) = (.dvd, 2_295_104)
        default: throw DiscTimingError.unsupportedDisc(name)
        }
        guard format == .cd || allowsDVD else { throw DiscTimingError.unsupportedDisc(name) }
        let info = MMCCDB.parseDiscInformation(
            try session.read("READ DISC INFORMATION", MMCCDB.readDiscInformation(), length: 34, minimumLength: 34))
        guard !info.isBlank else { throw DiscTimingError.blankDisc }
        let track = try session.readTrackInformation(isCD: format == .cd)
        guard track.trackStartLBA == 0 else { throw DiscTimingError.unsupportedDisc("a disc whose first track starts late") }
        // A CD track written in one go ends with two run-out sectors that hold no data.
        let recorded = Int(track.trackSize) - (format == .cd ? 2 : 0)
        return FinishedDisc(format: format, kind: name, mediaId: atip?.code,
                            drive: "\(inquiry.vendor) \(inquiry.product)".trimmingCharacters(in: .whitespaces),
                            readable: max(0, min(recorded, capacity)), capacity: capacity)
    }

    func measure(_ options: DiscTimingOptions, progress: (Double) -> Void = { _ in }) throws -> DiscTimingResult {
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
                step = try script.next([])
            case .read(let lbas, let fraction):
                progress(fraction)
                // Prepare everything first. Nothing else may happen between two reads.
                let commands = lbas.map(MMCCDB.timedRead(lba:))
                var times = [Double?](repeating: nil, count: commands.count)
                var last = SCSIResult.good
                sector.withUnsafeMutableBytes { buffer in
                    for i in commands.indices {
                        last = transport.execute(commands[i], direction: .read, buffer: buffer,
                                                 timeoutMs: BurnSession.shortTimeout)
                        let now = clock()
                        if last.ok { times[i] = now }
                    }
                }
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

    public init(_ profile: DiscProfile, recorded: Int, vendor: String = "HOLODISC", product: String = "Simulated CD") throws {
        track = try FittedSpiral(profile.fit)
        self.recorded = recorded
        mediaId = profile.mediaId
        self.vendor = vendor
        self.product = product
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
        // The drive reads this far past the sector's start before it can answer.
        let lag = track.fit.format == .dvdr47 ? 16 : 211.0 / 98
        let angle = sign * track.locate(sector: lba + lag, hint: &hint).theta / (2 * .pi)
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
            MMCCDB.put16(&b, 6, track.fit.format == .dvdr47 ? 0x0011 : MMCCDB.cdRProfile)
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

    public func close() {}
}
