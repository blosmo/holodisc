import Foundation

/// `HoloDiscMac --measure-disc <output.json>`
///
/// Measures a finished disc in the connected drive without opening a window. It calls
/// `OpticalBurner.measure`, the same code as "Measure a disc you already burned" in disc setup.
/// That code reaches the drive only through `ReadOnlyTransport`, so no write, blank, close or
/// eject command can be sent.
public enum MeasureDiscCommand {
    public static let flag = "--measure-disc"

    struct Report: Codable, Equatable {
        var drive: String
        /// CD-R, CD-RW and so on.
        var kind: String
        /// Empty when the drive reports none.
        var mediaId: String
        /// Recorded sectors that can be read back.
        var readable: Int
        var capacity: Int
        var fit: DiscTimingResult.Fit
        var rmsDeg: Double
        var positions: Int
        var kBps: Int
        /// The measurement alone, without the wait for the disc to settle.
        var seconds: Double
    }

    struct Failure: Error, LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Exit code 0 after the file is written, 1 after a failure, 2 for a wrong command line.
    public static func run(_ arguments: [String]) async -> Int32 {
        await run(arguments, burner: OpticalBurner(), drives: OpticalBurner.availableDrives(includeVirtual: false),
                  say: { print($0); fflush(stdout) }, complain: { fputs("\($0)\n", stderr) })
    }

    static func run(_ arguments: [String], burner: OpticalBurner, drives: @autoclosure () -> [OpticalDrive],
                    say: @escaping @Sendable (String) -> Void, complain: (String) -> Void) async -> Int32 {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count,
              !arguments[index + 1].hasPrefix("--") else {
            complain("Usage: HoloDiscMac \(flag) <output.json>")
            return 2
        }
        let output = URL(fileURLWithPath: arguments[index + 1])
        do {
            let drive = try pick(drives())
            say("Drive: \(drive.displayName)")
            // Find a bad path now, not after two minutes.
            guard FileManager.default.isWritableFile(atPath: output.deletingLastPathComponent().path) else {
                throw Failure(reason: "Cannot write to \(output.deletingLastPathComponent().path).")
            }
            let report = try await measure(drive, burner: burner, say: say)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(report).write(to: output, options: .atomic)
            say("Saved \(output.path)")
            return 0
        } catch is CancellationError {
            complain("Measurement stopped.")
        } catch {
            complain("Measurement failed: \(error.localizedDescription)")
        }
        return 1
    }

    /// The real drive with a disc in it. Never a simulated one, and never a guess between two.
    static func pick(_ drives: [OpticalDrive]) throws -> OpticalDrive {
        let real = drives.filter { !$0.isVirtual }
        guard !real.isEmpty else { throw Failure(reason: "No disc burner found.") }
        let loaded = real.filter { $0.bsdName != nil }
        if let drive = loaded.first ?? real.first, loaded.count == 1 || real.count == 1 { return drive }
        throw Failure(reason: loaded.isEmpty ? "No drive has a disc."
            : "More than one drive has a disc. Leave a disc in one drive only.")
    }

    static func measure(_ drive: OpticalDrive, burner: OpticalBurner,
                        say: @escaping @Sendable (String) -> Void) async throws -> Report {
        let (updates, feed) = AsyncStream.makeStream(of: Double.self)
        let display = Task {
            var started: TimeInterval?, shown = -1
            for await fraction in updates {
                started = started ?? ProcessInfo.processInfo.systemUptime
                let percent = Int(fraction * 100) / 10 * 10
                if percent > shown { say("Measuring: \(percent)%") }
                shown = max(shown, percent)
            }
            return started
        }
        let measured: Result<OpticalBurner.DiscMeasurement, Error>
        do {
            measured = .success(try await burner.measure(drive) {
                if case .measuring(let fraction) = $0 { feed.yield(fraction) }
            })
        } catch { measured = .failure(error) }
        let ended = ProcessInfo.processInfo.systemUptime
        feed.finish()
        let started = await display.value ?? ended
        let (disc, result) = try (measured.get().disc, measured.get().result)
        return Report(drive: disc.drive, kind: disc.kind, mediaId: disc.mediaId ?? "", readable: disc.readable,
                      capacity: disc.capacity, fit: result.fit, rmsDeg: result.rmsDeg, positions: result.positions,
                      kBps: result.kBps, seconds: ((ended - started) * 10).rounded() / 10)
    }
}
