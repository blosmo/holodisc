import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import os

// MARK: - Variants

/// Apache-2.0 Depth Anything V2 Small Core ML packages published at
/// `huggingface.co/apple/coreml-depth-anything-v2-small`. Downloaded on demand
/// at run time and never bundled inside the app repository.
public enum DepthPro2Variant: String, CaseIterable, Identifiable, Sendable, Codable {
    case small = "DepthAnythingV2SmallF16P6"
    case base = "DepthAnythingV2SmallF16"
    case large = "DepthAnythingV2SmallF32"

    /// Immutable commit SHA of `apple/coreml-depth-anything-v2-small` on Hugging Face.
    public static let pinnedCommit = "cfef6f6f2a70783dedc0bfae40cecbc2052285d3"
    /// Root of the published Apache-2.0 Core ML files, pinned to an immutable commit.
    public static let repositoryURL = URL(string: "https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/\(pinnedCommit)")!
    /// The three files of every package, relative to the package folder.
    static let filePaths = ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
                            "Data/com.apple.CoreML/weights/weight.bin"]

    public var id: String { rawValue }
    /// Folder name of the package, e.g. `DepthAnythingV2SmallF16P6.mlpackage`.
    public var packageName: String { "\(rawValue).mlpackage" }

    public var shortLabel: String {
        switch self {
        case .small: "P6"
        case .base: "FP16"
        case .large: "FP32"
        }
    }

    public var label: String {
        switch self {
        case .small: "Compact (6-bit)"
        case .base: "Balanced (FP16)"
        case .large: "Full (FP32)"
        }
    }

    /// Download size in megabytes.
    public var approximateDownloadMB: Int {
        switch self {
        case .small: 19
        case .base: 50
        case .large: 99
        }
    }

    /// `P6 · 19 MB`
    public var sizeLabel: String { "\(shortLabel) · \(approximateDownloadMB) MB" }

    /// Exact size in bytes of each file, in `remoteFiles` order.
    var fileBytes: [Int64] {
        switch self {
        case .small: [617, 416_488, 18_621_888]
        case .base: [617, 399_433, 49_419_072]
        case .large: [617, 366_829, 98_821_504]
        }
    }

    /// Exact size in bytes of the whole download.
    public var expectedBytes: Int64 { fileBytes.reduce(0, +) }

    /// The files to download: path inside the package, and where it is served.
    public var remoteFiles: [(path: String, url: URL)] {
        Self.filePaths.map { (path: $0, url: Self.repositoryURL.appending(path: "\(packageName)/\($0)")) }
    }

    /// Maps current and legacy raw model IDs safely.
    public static func resolve(_ raw: String) -> DepthPro2Variant? {
        if let direct = DepthPro2Variant(rawValue: raw) { return direct }
        switch raw {
        case "depthpro2-s_w4": return .small
        case "depthpro2-b_w4": return .base
        case "depthpro2-l_w4": return .large
        default: return nil
        }
    }
}

// MARK: - Errors

public enum DepthPro2Error: Error, LocalizedError, Equatable {
    /// Local Core ML depth needs macOS 15 or later on Apple silicon.
    case unsupportedOS
    case modelNotReady(DepthPro2Variant)
    /// Transport failure or a damaged file, with a user-facing detail.
    case download(String)
    /// HTTP status and the name of the file it was returned for.
    case http(Int, String)
    case compile(String)
    /// The model's inputs / outputs are not what HoloDisc expects; names what was found.
    case badModel(String)
    case badImage
    case inference(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS: "On-device Depth Anything V2 needs a Mac with Apple silicon and macOS 15 or later."
        case .modelNotReady(let variant):
            "Depth Anything V2 \(variant.shortLabel) is not downloaded yet. Download the model first."
        case .download(let detail): "Could not download Depth Anything V2. \(detail)"
        case .http(let status, let file): "Could not download Depth Anything V2. Hugging Face returned \(status) for \(file)."
        case .compile(let detail):
            "The downloaded Depth Anything V2 model could not be prepared and was removed. Download it again. (\(detail))"
        case .badModel(let detail):
            "This Depth Anything V2 model is not one HoloDisc can run (\(detail)). Delete it and download it again."
        case .badImage: "This image cannot be used for a depth map. Try another image."
        case .inference(let detail): "Depth Anything V2 could not estimate depth. \(detail)"
        }
    }
}

// MARK: - Letterbox

/// Where the image sits inside the model's input frame (pixels, origin top-left).
public struct LetterboxLayout: Sendable, Hashable {
    public var sourceWidth: Int, sourceHeight: Int
    public var targetWidth: Int, targetHeight: Int
    public var cropX: Int, cropY: Int, cropWidth: Int, cropHeight: Int
    /// Source pixels → target pixels.
    public var scale: Double

    public init(sourceWidth: Int, sourceHeight: Int, targetWidth: Int, targetHeight: Int, cropX: Int, cropY: Int,
                cropWidth: Int, cropHeight: Int, scale: Double) {
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
        self.cropX = cropX
        self.cropY = cropY
        self.cropWidth = cropWidth
        self.cropHeight = cropHeight
        self.scale = scale
    }

    /// The scaled image's rectangle inside the target frame.
    public var cropRect: CGRect { CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight) }

    /// The frame has a sane size and the crop rectangle lies inside it.
    var isUsable: Bool {
        (1...DepthMap.maxDimension).contains(targetWidth) && (1...DepthMap.maxDimension).contains(targetHeight)
            && cropX >= 0 && cropY >= 0 && cropWidth >= 1 && cropHeight >= 1
            && cropWidth <= targetWidth - cropX && cropHeight <= targetHeight - cropY
    }
}

// MARK: - Reports

/// Timings of the most recent inference (for the status line and the smoke test).
public struct DepthPro2InferenceReport: Sendable, Hashable {
    public var variant: DepthPro2Variant
    /// The model function that ran; nil = the model's default function.
    public var functionName: String?
    /// Seconds spent loading the model; 0 when it was already loaded.
    public var modelLoadSeconds: Double
    /// Seconds from the image to its depth map (letterboxing, prediction, crop-back), without the load.
    public var inferenceSeconds: Double
    /// Size of the model's input frame in pixels.
    public var inputWidth: Int, inputHeight: Int
    /// Size of the returned depth map (the frame after crop-back).
    public var outputWidth: Int, outputHeight: Int

    public init(variant: DepthPro2Variant, functionName: String?, modelLoadSeconds: Double, inferenceSeconds: Double,
                inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int) {
        self.variant = variant
        self.functionName = functionName
        self.modelLoadSeconds = modelLoadSeconds
        self.inferenceSeconds = inferenceSeconds
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
    }
}

// MARK: - Engine

/// Runs Apple Depth Pro 2 on device with Core ML: downloads a package from
/// Hugging Face, compiles it for this Mac and turns an image into a `DepthMap`.
///
/// Models live in `modelsDirectory` as `<variant.id>.mlmodelc`; the downloaded
/// `.mlpackage` is deleted once it is compiled. Calls may overlap: a download
/// or compile already in flight for a variant is shared, not repeated.
public actor DepthPro2Engine {
    public static let shared = DepthPro2Engine()
    /// The model function HoloDisc prefers: a 16:9 frame of 896 × 512 pixels.
    public static let preferredFunctionName = "res_896x512"
    public static let inputWidth = 896, inputHeight = 512

    /// Apple silicon and macOS 15 or later.
    public static var isSupported: Bool {
        #if arch(arm64)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    static let stagingPrefix = ".staging-"
    /// A staging folder is deleted when its download ends; one that outlived a
    /// crash is swept by a later download once it is this old (seconds).
    static let staleStagingAge: TimeInterval = 24 * 60 * 60
    /// Backdrop behind transparent pixels: a dark neutral grey (sRGB byte value).
    static let backdropLevel: UInt8 = 32
    private static let progressInterval = Duration.milliseconds(100)

    public nonisolated let modelsDirectory: URL
    private let session: URLSession
    private let verifyExpectedFileSizes: Bool
    private var flights: [DepthPro2Variant: Flight] = [:]
    private var loaded: LoadedModel?
    public private(set) var lastInference: DepthPro2InferenceReport?

    private static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    public init(modelsDirectory: URL = HoloDiscPaths.depthModels,
                session: URLSession? = nil,
                verifyExpectedFileSizes: Bool? = nil) {
        self.modelsDirectory = modelsDirectory
        let resolvedSession = session ?? Self.defaultSession
        self.session = resolvedSession
        // Production default session always enforces exact published Hugging Face byte counts;
        // custom mock sessions in unit tests may opt in explicitly.
        self.verifyExpectedFileSizes = verifyExpectedFileSizes ?? (session == nil)
    }

    /// `<modelsDirectory>/<packageName>`: the downloaded package, until it is compiled.
    public nonisolated func packageURL(for variant: DepthPro2Variant) -> URL {
        modelsDirectory.appending(path: variant.packageName, directoryHint: .isDirectory)
    }

    /// `<modelsDirectory>/<variant.id>.mlmodelc`
    public nonisolated func compiledModelURL(for variant: DepthPro2Variant) -> URL {
        modelsDirectory.appending(path: "\(variant.id).mlmodelc", directoryHint: .isDirectory)
    }

    /// The compiled model is on disk.
    public nonisolated func isReady(_ variant: DepthPro2Variant) -> Bool {
        Self.directoryExists(compiledModelURL(for: variant))
    }

    // MARK: Download and compile

    /// Download the three package files (cumulative fraction 0…1 + a status line) into a staging
    /// folder and swap the complete package into place. Returns the package URL.
    ///
    /// `progress` runs on a background thread, a few times per second, and ends at exactly 1.
    /// Throws `DepthPro2Error.http` / `.download`, or `CancellationError` when the task is cancelled;
    /// either way nothing partial is left behind.
    @discardableResult
    public func download(_ variant: DepthPro2Variant,
                         progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async throws -> URL {
        try await perform(.download, for: variant, progress: progress)
    }

    /// Compile the downloaded package into `compiledModelURL(for:)`, then delete the package (the
    /// compiled model is self-contained). Throws `.modelNotReady` when there is no package and
    /// `.compile` when Core ML rejects it — the package is deleted then too.
    @discardableResult
    public func compile(_ variant: DepthPro2Variant) async throws -> URL {
        try await perform(.compile, for: variant)
    }

    /// `download` when needed, then `compile` when needed. Returns the compiled model URL.
    ///
    /// `progress` reports the download, then stays at 1 with a status line while the model is compiled.
    /// Throws `.unsupportedOS`, before anything is downloaded, on a Mac that cannot run the model.
    @discardableResult
    public func prepare(_ variant: DepthPro2Variant,
                        progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async throws -> URL {
        guard Self.isSupported else { throw DepthPro2Error.unsupportedOS }
        if !isReady(variant), !Self.directoryExists(packageURL(for: variant)) {
            try await download(variant, progress: progress)
        }
        // Checked again: an overlapping call may have compiled the package while this one waited.
        if !isReady(variant) {
            progress(1, "Preparing Depth Anything V2 \(variant.shortLabel) for this Mac…")
            try await compile(variant)
        }
        return compiledModelURL(for: variant)
    }

    /// Delete the downloaded and compiled model of `variant`, cancelling a download or compile of
    /// it that is still running. A model that is not there is not an error.
    public func remove(_ variant: DepthPro2Variant) throws {
        flights[variant]?.cancel()
        if loaded?.variant == variant { loaded = nil }
        for url in [packageURL(for: variant), compiledModelURL(for: variant)] {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            }
        }
    }

    /// Drop the loaded model (frees its memory); the files stay.
    public func unload() {
        loaded = nil
    }

    // MARK: Shared work

    /// A download or compile in flight, at most one per variant. Every caller asking for it shares
    /// it, and it is cancelled when its last caller has gone. Only touched on the actor.
    private final class Flight {
        enum Kind { case download, compile }

        let kind: Kind
        let progress: DownloadProgress
        var task: Task<Void, Never>?
        var waiters: [UUID: AsyncStream<Result<URL, any Error>>.Continuation] = [:]
        /// A cancelled flight only winds down: nobody shares it any more.
        private(set) var isCancelled = false

        init(kind: Kind, variant: DepthPro2Variant) {
            self.kind = kind
            progress = DownloadProgress(variant: variant)
        }

        func cancel() {
            isCancelled = true
            task?.cancel()
        }
    }

    /// Run a download or compile once per variant, however many callers ask. Callers of the same
    /// kind share the flight. A flight of the other kind, or a cancelled one that is still winding
    /// down, is waited for instead: one thing at a time touches the files of a variant.
    ///
    /// A cancelled caller leaves without waiting for the others. The last one to leave stops the
    /// flight and returns once it has cleaned up: a transfer stops at once, Core ML finishes a
    /// compile first (its result is discarded).
    private func perform(_ kind: Flight.Kind, for variant: DepthPro2Variant,
                         progress: (@Sendable (Double, String) -> Void)? = nil) async throws -> URL {
        while true {
            try Task.checkCancellation()
            let flight = flights[variant] ?? launch(kind, for: variant)
            let shares = flight.kind == kind && !flight.isCancelled
            let id = UUID()
            let (outcomes, waiter) = AsyncStream.makeStream(of: Result<URL, any Error>.self)
            flight.waiters[id] = waiter
            if shares, let progress { flight.progress.add(id, progress) }
            var outcome: Result<URL, any Error>?
            for await result in outcomes { outcome = result }
            flight.progress.remove(id)
            guard let outcome else {
                // The stream ended without a result: this caller was cancelled.
                flight.waiters[id] = nil
                if flight.waiters.isEmpty {
                    flight.cancel()
                    await flight.task?.value
                }
                throw CancellationError()
            }
            if shares { return try outcome.get() }
        }
    }

    private func launch(_ kind: Flight.Kind, for variant: DepthPro2Variant) -> Flight {
        let flight = Flight(kind: kind, variant: variant)
        flights[variant] = flight
        flight.task = Task {
            let outcome: Result<URL, any Error>
            do {
                switch kind {
                case .download: outcome = .success(try await self.fetchPackage(variant, progress: flight.progress))
                case .compile: outcome = .success(try await self.compilePackage(variant))
                }
            } catch {
                outcome = .failure(error)
            }
            if self.flights[variant] === flight { self.flights[variant] = nil }
            for waiter in flight.waiters.values {
                waiter.yield(outcome)
                waiter.finish()
            }
            flight.waiters = [:]
        }
        return flight
    }

    // MARK: Download

    private func fetchPackage(_ variant: DepthPro2Variant, progress: DownloadProgress) async throws -> URL {
        let fm = FileManager.default
        let staging = stagingURL()
        let staged = staging.appending(path: variant.packageName, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: staged, withIntermediateDirectories: true)
            sweepStaleStaging()
            var tally = DownloadTally(listedSizes: variant.fileBytes)
            progress.report(0)
            for (index, file) in variant.remoteFiles.enumerated() {
                try Task.checkCancellation()
                guard file.url.scheme?.lowercased() == "https",
                      file.url.host?.lowercased() == "huggingface.co" else {
                    throw DepthPro2Error.download("Refused non-Hugging Face model URL.")
                }
                let destination = staged.appending(path: file.path)
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let soFar = tally
                let bytes = try await Self.transfer(file.url, to: destination, session: session) { received, expected in
                    progress.report(soFar.fraction(index: index, received: received, expected: expected))
                }
                if verifyExpectedFileSizes, index < variant.fileBytes.count {
                    let expected = variant.fileBytes[index]
                    guard bytes == expected else {
                        throw DepthPro2Error.download("\(file.path) failed integrity size check (\(bytes) vs \(expected) bytes). Try again.")
                    }
                }
                tally.complete(index, bytes: bytes)
                progress.report(tally.fraction)
            }
            let manifest = try Data(contentsOf: staged.appending(path: Self.manifestName))
            guard (try? JSONSerialization.jsonObject(with: manifest)) is [String: Any] else {
                throw DepthPro2Error.download("\(Self.manifestName) arrived damaged. Try again.")
            }
            // A cancelled download must not touch the package: checked in the same turn as the swap.
            try Task.checkCancellation()
            try Self.install(staged, at: packageURL(for: variant))
            progress.report(1)
            return packageURL(for: variant)
        } catch let error as DepthPro2Error {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DepthPro2Error.download(error.localizedDescription)
        }
    }

    private static let manifestName = "Manifest.json"

    /// The bytes received so far and the size the server announced (≤ 0 when unknown).
    private typealias ByteReport = @Sendable (_ received: Int64, _ expected: Int64) -> Void

    /// Stream one file to `destination` and return its size in bytes; `onBytes` reports while it loads.
    private static func transfer(_ url: URL, to destination: URL, session: URLSession,
                                 onBytes: @escaping ByteReport) async throws -> Int64 {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let slot = OSAllocatedUnfairLock(initialState: TransferSlot())
        async let _ = pollBytes(of: slot, onBytes)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The temporary file only exists inside the completion handler, so it is moved there.
                let task = session.downloadTask(with: request) { location, response, error in
                    continuation.resume(with: Result {
                        try accept(location, response, error, name: url.lastPathComponent, destination: destination)
                    })
                }
                let alreadyCancelled = slot.withLock { slot in
                    slot.task = task
                    return slot.isCancelled
                }
                task.resume()
                if alreadyCancelled { task.cancel() }
            }
        } onCancel: {
            slot.withLock { slot in
                slot.isCancelled = true
                return slot.task
            }?.cancel()
        }
    }

    private static func pollBytes(of slot: OSAllocatedUnfairLock<TransferSlot>, _ onBytes: ByteReport) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: progressInterval)
            // Only a successful response is the file: a redirect or an error page has a size of its own.
            guard !Task.isCancelled, let task = slot.withLock({ $0.task }),
                  let response = task.response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                continue
            }
            onBytes(task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
        }
    }

    /// Check what a finished download task delivered and move it to `destination`.
    private static func accept(_ location: URL?, _ response: URLResponse?, _ error: (any Error)?, name: String,
                               destination: URL) throws -> Int64 {
        if let error {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw DepthPro2Error.download(error.localizedDescription)
        }
        guard let location, let response else { throw DepthPro2Error.download("\(name) did not arrive. Try again.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw DepthPro2Error.http(status, name) }
        let bytes = Int64((try? location.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        guard bytes > 0 else { throw DepthPro2Error.download("\(name) arrived empty. Try again.") }
        // A compressed transfer announces its compressed size, which says nothing about the file.
        let encoding = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding") ?? "identity"
        let expected = response.expectedContentLength
        if expected > 0, bytes != expected, encoding.lowercased() == "identity" {
            throw DepthPro2Error.download("\(name) arrived incomplete (\(bytes) of \(expected) bytes). Try again.")
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            throw DepthPro2Error.download(error.localizedDescription)
        }
        return bytes
    }

    /// A fresh `<modelsDirectory>/.staging-<uuid>`, not created yet.
    private func stagingURL() -> URL {
        modelsDirectory.appending(path: Self.stagingPrefix + UUID().uuidString, directoryHint: .isDirectory)
    }

    private func sweepStaleStaging() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let entries = (try? fm.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: keys)) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(Self.stagingPrefix) {
            guard let modified = (try? entry.resourceValues(forKeys: Set(keys)))?.contentModificationDate,
                  modified.timeIntervalSinceNow < -Self.staleStagingAge else { continue }
            try? fm.removeItem(at: entry)
        }
    }

    /// `Downloading Depth Anything V2 P6 · 12 / 19 MB`
    static func downloadStatus(_ variant: DepthPro2Variant, fraction: Double) -> String {
        let total = variant.approximateDownloadMB
        let done = Int((Double(total) * (fraction.isFinite ? min(1, max(0, fraction)) : 0)).rounded())
        return "Downloading Depth Anything V2 \(variant.shortLabel) · \(done) / \(total) MB"
    }

    // MARK: Compile

    private func compilePackage(_ variant: DepthPro2Variant) async throws -> URL {
        let fm = FileManager.default
        let package = packageURL(for: variant), compiled = compiledModelURL(for: variant)
        try Task.checkCancellation()
        guard Self.directoryExists(package) else { throw DepthPro2Error.modelNotReady(variant) }
        let temporary: URL
        do {
            temporary = try await MLModel.compileModel(at: package)
        } catch {
            // A cancelled compile says nothing about the package (`remove` may have deleted it mid-way).
            try Task.checkCancellation()
            try? fm.removeItem(at: package)
            throw DepthPro2Error.compile(error.localizedDescription)
        }
        // Core ML compiled into the temporary directory, possibly on another volume: stage the result
        // next to its destination so that a half-copied model can never look ready.
        let staging = stagingURL()
        // Once the result is moved, its temporary path is not this compile's any more: Core ML
        // gives the same path to the next compile of a package with this name.
        var isStaged = false
        defer {
            if !isStaged { try? fm.removeItem(at: temporary) }
            try? fm.removeItem(at: staging)
        }
        try Task.checkCancellation()
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let staged = staging.appending(path: compiled.lastPathComponent, directoryHint: .isDirectory)
            try fm.moveItem(at: temporary, to: staged)
            isStaged = true
            try Self.install(staged, at: compiled)
        } catch {
            throw DepthPro2Error.compile(error.localizedDescription)
        }
        try? fm.removeItem(at: package)
        if loaded?.variant == variant { loaded = nil }
        return compiled
    }

    // MARK: Files

    private static func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Put `item` at `destination`, replacing (never merging with) whatever is there.
    private static func install(_ item: URL, at destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: item, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: item, to: destination)
        }
    }

    // MARK: Inference

    /// The model kept in memory between images.
    private struct LoadedModel {
        enum Interface {
            case image(inputName: String, outputName: String)
            case multiArray(inputName: String, outputName: String, inputType: MLMultiArrayDataType)
        }

        let variant: DepthPro2Variant
        let model: MLModel
        let functionName: String?
        let inputWidth: Int, inputHeight: Int
        let interface: Interface
        /// The model carries a temporal window and needs a state for every prediction.
        let isStateful: Bool
    }

    /// One inference on `image` with a fresh state. Throws `.modelNotReady` until `prepare` succeeded.
    ///
    /// The image is letterboxed into the model's input frame, so any aspect ratio keeps its
    /// geometry; the returned map covers the image only, at the size it had inside that frame.
    /// The model stays loaded for the next image.
    /// Throws `.unsupportedOS` before macOS 15 and on Intel Macs.
    public func estimateDepth(of image: CGImage, variant: DepthPro2Variant = .small) async throws -> DepthMap {
        #if arch(arm64)
        if #available(macOS 15.0, *) { return try await infer(image, variant: variant) }
        #endif
        throw DepthPro2Error.unsupportedOS
    }

    #if arch(arm64)
    @available(macOS 15.0, *)
    private func infer(_ image: CGImage, variant: DepthPro2Variant) async throws -> DepthMap {
        let (model, loadSeconds) = try await model(for: variant)
        let started = ContinuousClock.now
        let layout = Self.prepareLetterboxLayout(sourceWidth: image.width, sourceHeight: image.height,
                                                 targetWidth: model.inputWidth, targetHeight: model.inputHeight)
        let depth: DepthMap
        switch model.interface {
        case .image(let inputName, let outputName):
            guard let pixelBuffer = Self.renderInputPixelBuffer(image, layout: layout) else {
                throw DepthPro2Error.badImage
            }
            depth = try Self.predictImage(model, pixelBuffer: pixelBuffer, inputName: inputName,
                                          outputName: outputName, layout: layout)
        case .multiArray(let inputName, let outputName, let inputType):
            guard let planes = Self.renderInputPlanes(image, layout: layout) else { throw DepthPro2Error.badImage }
            depth = try Self.predictMultiArray(model, planes: planes, inputName: inputName,
                                               outputName: outputName, inputType: inputType, layout: layout)
        }
        lastInference = DepthPro2InferenceReport(
            variant: variant, functionName: model.functionName, modelLoadSeconds: loadSeconds,
            inferenceSeconds: (ContinuousClock.now - started) / .seconds(1), inputWidth: model.inputWidth,
            inputHeight: model.inputHeight, outputWidth: depth.width, outputHeight: depth.height)
        return depth
    }

    /// The loaded model of `variant` and the seconds it took to load (0 when it already was).
    @available(macOS 15.0, *)
    private func model(for variant: DepthPro2Variant) async throws -> (LoadedModel, Double) {
        if let loaded, loaded.variant == variant { return (loaded, 0) }
        guard isReady(variant) else { throw DepthPro2Error.modelNotReady(variant) }
        let started = ContinuousClock.now
        let url = compiledModelURL(for: variant)
        let functions = try await Self.functionNames(at: url)
        // The actor was free during that await: an overlapping call may have loaded the model.
        try Task.checkCancellation()
        if let loaded, loaded.variant == variant { return (loaded, 0) }
        // Dropped first, so two variants never hold their memory at the same time.
        loaded = nil
        let fresh = try Self.load(variant, at: url, functions: functions)
        loaded = fresh
        return (fresh, (ContinuousClock.now - started) / .seconds(1))
    }

    @available(macOS 15.0, *)
    private static func functionNames(at url: URL) async throws -> [String] {
        do {
            return try await MLModelAsset(url: url).functionNames
        } catch {
            throw DepthPro2Error.inference(error.localizedDescription)
        }
    }

    @available(macOS 15.0, *)
    private static func load(_ variant: DepthPro2Variant, at url: URL, functions: [String]) throws -> LoadedModel {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndGPU
        let functionName = functions.contains(preferredFunctionName) ? preferredFunctionName : nil
        if let functionName { configuration.functionName = functionName }
        let model: MLModel
        do {
            model = try MLModel(contentsOf: url, configuration: configuration)
        } catch {
            throw DepthPro2Error.inference(error.localizedDescription)
        }
        let description = model.modelDescription

        // 1. Apache-2.0 Depth Anything V2 Core ML interface: image (CVPixelBuffer) -> depth (CVPixelBuffer / MLMultiArray)
        if let imgInput = description.inputDescriptionsByName["image"]?.imageConstraint,
           description.outputDescriptionsByName["depth"] != nil,
           (1...DepthMap.maxDimension).contains(imgInput.pixelsWide),
           (1...DepthMap.maxDimension).contains(imgInput.pixelsHigh) {
            return LoadedModel(
                variant: variant, model: model, functionName: functionName,
                inputWidth: imgInput.pixelsWide, inputHeight: imgInput.pixelsHigh,
                interface: .image(inputName: "image", outputName: "depth"),
                isStateful: !description.stateDescriptionsByName.isEmpty
            )
        }

        // 2. Multi-array interface (used by synthetic Core ML unit tests and custom tensor depth models)
        guard let frame = description.inputDescriptionsByName[frameName]?.multiArrayConstraint,
              description.outputDescriptionsByName[depthName] != nil else {
            throw DepthPro2Error.badModel(summary(of: description))
        }
        let shape = frame.shape.map(\.intValue)
        guard shape.count == 4, shape[0] == 1, shape[1] == 3, (1...DepthMap.maxDimension).contains(shape[2]),
              (1...DepthMap.maxDimension).contains(shape[3]), [.float16, .float32].contains(frame.dataType) else {
            throw DepthPro2Error.badModel(summary(of: description))
        }
        return LoadedModel(
            variant: variant, model: model, functionName: functionName,
            inputWidth: shape[3], inputHeight: shape[2],
            interface: .multiArray(inputName: frameName, outputName: depthName, inputType: frame.dataType),
            isStateful: !description.stateDescriptionsByName.isEmpty
        )
    }

    private static let frameName = "frame", depthName = "inverse_depth"

    /// `inputs: image Image [518, 392]; outputs: depth Image [518, 392]`
    private static func summary(of description: MLModelDescription) -> String {
        func list(_ features: [String: MLFeatureDescription]) -> String {
            features.isEmpty ? "none" : features.keys.sorted().map { name in
                if let array = features[name]?.multiArrayConstraint {
                    return "\(name) \(typeName(array.dataType)) \(array.shape.map(\.intValue))"
                }
                if let img = features[name]?.imageConstraint {
                    return "\(name) Image \(img.pixelsWide)×\(img.pixelsHigh)"
                }
                return "\(name) (unsupported)"
            }.joined(separator: ", ")
        }
        let inputs = list(description.inputDescriptionsByName), outputs = list(description.outputDescriptionsByName)
        return "inputs: \(inputs); outputs: \(outputs)"
    }

    private static func typeName(_ type: MLMultiArrayDataType) -> String {
        switch type {
        case .float16: "Float16"
        case .float32: "Float32"
        case .double: "Double"
        case .int32: "Int32"
        default: "type \(type.rawValue)"
        }
    }

    @available(macOS 15.0, *)
    private static func predictImage(
        _ loaded: LoadedModel,
        pixelBuffer: CVPixelBuffer,
        inputName: String,
        outputName: String,
        layout: LetterboxLayout
    ) throws -> DepthMap {
        let width = loaded.inputWidth, height = loaded.inputHeight
        let output: any MLFeatureProvider
        do {
            let input = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: pixelBuffer)])
            output = loaded.isStateful
                ? try loaded.model.prediction(from: input, using: loaded.model.makeState())
                : try loaded.model.prediction(from: input)
        } catch let error as DepthPro2Error {
            throw error
        } catch {
            throw DepthPro2Error.inference(error.localizedDescription)
        }

        let feature = output.featureValue(for: outputName)
        if let depthBuffer = feature?.imageBufferValue {
            let frame = try readPixelBufferFrame(depthBuffer, outputName: outputName)
            guard frame.width == width, frame.height == height else {
                throw DepthPro2Error.badModel("\(outputName) is \(frame.width) × \(frame.height) for a \(width) × \(height) frame")
            }
            return cropDepth(frame.values, layout: layout)
        }
        if let array = feature?.multiArrayValue {
            let frame = try readFrame(array)
            guard frame.width == width, frame.height == height else {
                throw DepthPro2Error.badModel("\(outputName) is \(frame.width) × \(frame.height) for a \(width) × \(height) frame")
            }
            return cropDepth(frame.values, layout: layout)
        }
        throw DepthPro2Error.badModel("\(outputName) is neither an image buffer nor a multi-array")
    }

    @available(macOS 15.0, *)
    private static func predictMultiArray(
        _ loaded: LoadedModel,
        planes: [Float],
        inputName: String,
        outputName: String,
        inputType: MLMultiArrayDataType,
        layout: LetterboxLayout
    ) throws -> DepthMap {
        let width = loaded.inputWidth, height = loaded.inputHeight
        let output: any MLFeatureProvider
        do {
            let frame = try MLMultiArray(shape: [1, 3, height, width].map { NSNumber(value: $0) },
                                         dataType: inputType)
            guard store(planes, in: frame, width: width, height: height) else {
                throw DepthPro2Error.inference("The image does not fit the model's \(width) × \(height) input.")
            }
            let input = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: frame)])
            output = loaded.isStateful
                ? try loaded.model.prediction(from: input, using: loaded.model.makeState())
                : try loaded.model.prediction(from: input)
        } catch let error as DepthPro2Error {
            throw error
        } catch {
            throw DepthPro2Error.inference(error.localizedDescription)
        }
        guard let array = output.featureValue(for: outputName)?.multiArrayValue else {
            throw DepthPro2Error.badModel("\(outputName) is not a multi-array")
        }
        let frame = try readFrame(array)
        guard frame.width == width, frame.height == height else {
            let found = "\(outputName) is \(frame.width) × \(frame.height) for a \(width) × \(height) frame"
            throw DepthPro2Error.badModel(found)
        }
        return cropDepth(frame.values, layout: layout)
    }

    /// Renders a letterboxed `CGImage` (with edge-extended neutral backdrop) into a `32BGRA` `CVPixelBuffer`.
    static func renderInputPixelBuffer(_ image: CGImage, layout: LetterboxLayout) -> CVPixelBuffer? {
        guard layout.isUsable, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = layout.targetWidth, height = layout.targetHeight
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer = buffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let ctx = CGContext(
            data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: space, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }

        let left = layout.cropX, right = left + layout.cropWidth - 1
        let top = layout.cropY, bottom = top + layout.cropHeight - 1
        let rect = CGRect(x: left, y: height - 1 - bottom, width: layout.cropWidth, height: layout.cropHeight)
        let backdrop = CGFloat(backdropLevel) / 255
        ctx.setFillColor(red: backdrop, green: backdrop, blue: backdrop, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)

        // Edge-extend margins so Core ML depth never sees a hard letterbox step.
        let strideU32 = bytesPerRow / 4
        let pixels = base.assumingMemoryBound(to: UInt32.self)
        for y in top...bottom {
            let row = pixels + y * strideU32
            if left > 0 { row.update(repeating: row[left], count: left) }
            if right + 1 < width { (row + right + 1).update(repeating: row[right], count: width - 1 - right) }
        }
        for y in 0..<top { (pixels + y * strideU32).update(from: pixels + top * strideU32, count: width) }
        for y in (bottom + 1)..<height { (pixels + y * strideU32).update(from: pixels + bottom * strideU32, count: width) }
        return pixelBuffer
    }

    /// Extracts row-major float disparity/inverse-depth values from a Core ML `CVPixelBuffer`.
    static func readPixelBufferFrame(_ pixelBuffer: CVPixelBuffer, outputName: String) throws -> (width: Int, height: Int, values: [Float]) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw DepthPro2Error.badModel("\(outputName) returned an empty image buffer")
        }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        var values = [Float](repeating: 0, count: width * height)

        switch format {
        case kCVPixelFormatType_OneComponent16Half:
            let rowStride = bytesPerRow / MemoryLayout<Float16>.stride
            let ptr = base.assumingMemoryBound(to: Float16.self)
            for y in 0..<height {
                let src = ptr + y * rowStride
                let dstBase = y * width
                for x in 0..<width { values[dstBase + x] = Float(src[x]) }
            }
        case kCVPixelFormatType_OneComponent32Float:
            let rowStride = bytesPerRow / MemoryLayout<Float>.stride
            let ptr = base.assumingMemoryBound(to: Float.self)
            for y in 0..<height {
                let src = ptr + y * rowStride
                let dstBase = y * width
                for x in 0..<width { values[dstBase + x] = src[x] }
            }
        case kCVPixelFormatType_OneComponent8:
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let src = ptr + y * bytesPerRow
                let dstBase = y * width
                for x in 0..<width { values[dstBase + x] = Float(src[x]) / 255.0 }
            }
        case kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB:
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let offset = format == kCVPixelFormatType_32BGRA ? 1 : 2
            for y in 0..<height {
                let src = ptr + y * bytesPerRow
                let dstBase = y * width
                for x in 0..<width { values[dstBase + x] = Float(src[x * 4 + offset]) / 255.0 }
            }
        default:
            throw DepthPro2Error.badModel("\(outputName) has unsupported pixel format \(format)")
        }
        return (width, height, values)
    }

    /// Write planar RGB (`3 × height × width`) into a `[1, 3, height, width]` multi-array in its own
    /// element type, honouring its strides. False when the array cannot hold the frame.
    static func store(_ planes: [Float], in frame: MLMultiArray, width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, frame.shape.map(\.intValue) == [1, 3, height, width],
              planes.count == 3 * width * height else { return false }
        return planes.withUnsafeBufferPointer { source in
            frame.withUnsafeMutableBytes { raw, strides in
                guard let input = source.baseAddress, strides.count == 4, strides.allSatisfy({ $0 > 0 }) else {
                    return false
                }
                let cells = 2 * strides[1] + (height - 1) * strides[2] + (width - 1) * strides[3] + 1
                func write<Scalar: FrameScalar>(as type: Scalar.Type) -> Bool {
                    guard let base = raw.baseAddress, cells <= raw.count / MemoryLayout<Scalar>.stride else {
                        return false
                    }
                    let output = base.assumingMemoryBound(to: Scalar.self)
                    for row in 0..<(3 * height) {
                        var from = input + row * width
                        var to = output + (row / height) * strides[1] + (row % height) * strides[2]
                        let end = from + width
                        while from < end {
                            to.pointee = Scalar(from.pointee)
                            from += 1
                            to += strides[3]
                        }
                    }
                    return true
                }
                switch frame.dataType {
                case .float16: return write(as: Float16.self)
                case .float32: return write(as: Float.self)
                case .double: return write(as: Double.self)
                default: return false
                }
            }
        }
    }

    /// The row-major values of a `[1, H, W]`, `[H, W]` or `[1, 1, H, W]` multi-array of `Float16`,
    /// `Float32` or `Double`, honouring its strides. Anything else is `.badModel`.
    static func readFrame(_ array: MLMultiArray) throws -> (width: Int, height: Int, values: [Float]) {
        let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        let found = "\(depthName) is \(typeName(array.dataType)) \(shape)"
        guard shape.count >= 2, strides.count == shape.count, shape.dropLast(2).allSatisfy({ $0 == 1 }) else {
            throw DepthPro2Error.badModel(found)
        }
        let height = shape[shape.count - 2], width = shape[shape.count - 1]
        let rowStride = strides[strides.count - 2], step = strides[strides.count - 1]
        guard (1...DepthMap.maxDimension).contains(width), (1...DepthMap.maxDimension).contains(height),
              rowStride > 0, step > 0 else { throw DepthPro2Error.badModel(found) }
        let cells = (height - 1) * rowStride + (width - 1) * step + 1
        var values = [Float](repeating: 0, count: width * height)
        let read = values.withUnsafeMutableBufferPointer { target in
            array.withUnsafeBytes { raw in
                func copy<Scalar: FrameScalar>(from type: Scalar.Type) -> Bool {
                    guard let base = raw.baseAddress, var to = target.baseAddress,
                          cells <= raw.count / MemoryLayout<Scalar>.stride else { return false }
                    let input = base.assumingMemoryBound(to: Scalar.self)
                    for y in 0..<height {
                        var from = input + y * rowStride
                        let end = to + width
                        while to < end {
                            to.pointee = from.pointee.asFloat
                            from += step
                            to += 1
                        }
                    }
                    return true
                }
                switch array.dataType {
                case .float16: return copy(from: Float16.self)
                case .float32: return copy(from: Float.self)
                case .double: return copy(from: Double.self)
                default: return false
                }
            }
        }
        guard read else { throw DepthPro2Error.badModel(found) }
        return (width, height, values)
    }
    #endif

    // MARK: Preprocessing

    /// Scale `sourceWidth × sourceHeight` to fit inside the target frame without changing its aspect
    /// ratio, centred: a square image becomes 512 × 512 at x = 192 inside 896 × 512. The scaled size
    /// is rounded to whole pixels; an odd margin leaves its spare pixel on the right / bottom.
    /// A source or target without area gives a 1 × 1 crop instead of trapping.
    public static func prepareLetterboxLayout(sourceWidth: Int, sourceHeight: Int,
                                              targetWidth: Int = 896, targetHeight: Int = 512) -> LetterboxLayout {
        let targetWidth = max(1, targetWidth), targetHeight = max(1, targetHeight)
        var layout = LetterboxLayout(sourceWidth: sourceWidth, sourceHeight: sourceHeight,
                                     targetWidth: targetWidth, targetHeight: targetHeight,
                                     cropX: 0, cropY: 0, cropWidth: 1, cropHeight: 1, scale: 0)
        if sourceWidth > 0, sourceHeight > 0 {
            let scale = min(Double(targetWidth) / Double(sourceWidth), Double(targetHeight) / Double(sourceHeight))
            func fitted(_ source: Int, in target: Int) -> Int {
                min(target, max(1, Int(exactly: (Double(source) * scale).rounded()) ?? target))
            }
            layout.scale = scale
            layout.cropWidth = fitted(sourceWidth, in: targetWidth)
            layout.cropHeight = fitted(sourceHeight, in: targetHeight)
        }
        layout.cropX = (targetWidth - layout.cropWidth) / 2
        layout.cropY = (targetHeight - layout.cropHeight) / 2
        return layout
    }

    /// Planar RGB (`3 × targetHeight × targetWidth`, R plane then G then B, row 0 at the top), 0…1.
    ///
    /// The image is drawn into `layout.cropRect` over a dark neutral backdrop (so transparent
    /// cut-outs behave), and the rest of the frame repeats the nearest edge pixel so the model sees
    /// no hard letterbox border. Values are sRGB-encoded. Nil when the layout or image is unusable.
    static func renderInputPlanes(_ image: CGImage, layout: LetterboxLayout) -> [Float]? {
        guard layout.isUsable, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = layout.targetWidth, height = layout.targetHeight, count = width * height
        let left = layout.cropX, right = left + layout.cropWidth - 1
        let top = layout.cropY, bottom = top + layout.cropHeight - 1
        // One `UInt32` per pixel; its bytes are R, G, B, unused in memory order, top row first.
        var pixels = [UInt32](repeating: 0, count: count)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            // CoreGraphics counts rows from the bottom; the buffer keeps the top row first.
            let rect = CGRect(x: left, y: height - 1 - bottom, width: layout.cropWidth, height: layout.cropHeight)
            let backdrop = CGFloat(backdropLevel) / 255
            context.setFillColor(red: backdrop, green: backdrop, blue: backdrop, alpha: 1)
            context.fill(rect)
            context.interpolationQuality = .high
            context.draw(image, in: rect)
            return true
        }
        guard drawn else { return nil }
        var planes = [Float](repeating: 0, count: 3 * count)
        pixels.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for y in top...bottom {
                let row = base + y * width
                row.update(repeating: row[left], count: left)
                (row + right + 1).update(repeating: row[right], count: width - 1 - right)
            }
            for y in 0..<top { (base + y * width).update(from: base + top * width, count: width) }
            for y in (bottom + 1)..<height { (base + y * width).update(from: base + bottom * width, count: width) }
            planes.withUnsafeMutableBufferPointer { output in
                guard var red = output.baseAddress else { return }
                var pixel = base
                let end = base + count
                while pixel < end {
                    let rgb = UInt32(littleEndian: pixel.pointee)
                    red.pointee = Float(rgb & 0xFF) / 255
                    red[count] = Float((rgb >> 8) & 0xFF) / 255
                    red[2 * count] = Float((rgb >> 16) & 0xFF) / 255
                    pixel += 1
                    red += 1
                }
            }
        }
        return planes
    }

    /// Cut `layout.cropRect` out of a full-frame row-major depth array. An array that is not
    /// `targetWidth × targetHeight` long gives an empty (invalid) map.
    static func cropDepth(_ values: [Float], layout: LetterboxLayout) -> DepthMap {
        let width = layout.targetWidth
        guard layout.isUsable, values.count == width * layout.targetHeight else {
            return DepthMap(width: 0, height: 0, inverseDepth: [])
        }
        var cropped: [Float] = []
        cropped.reserveCapacity(layout.cropWidth * layout.cropHeight)
        for y in layout.cropY..<(layout.cropY + layout.cropHeight) {
            let start = y * width + layout.cropX
            cropped.append(contentsOf: values[start..<(start + layout.cropWidth)])
        }
        return DepthMap(width: layout.cropWidth, height: layout.cropHeight, inverseDepth: cropped)
    }
}

// MARK: - Download bookkeeping

extension DepthPro2Engine {
    /// Byte accounting of one package download: every file counts with its listed size until the
    /// server reports the real one.
    struct DownloadTally: Sendable {
        private var sizes: [Double]
        private var arrived = 0.0

        init(listedSizes: [Int64]) {
            sizes = listedSizes.map { Double(max(0, $0)) }
        }

        /// Fraction of the whole package that the files completed so far make up.
        var fraction: Double {
            let total = sizes.reduce(0, +)
            return total > 0 ? min(1, arrived / total) : 0
        }

        /// Fraction of the whole package while `received` bytes of file `index` have arrived;
        /// `expected` is the server's size for it (≤ 0 when it did not say).
        func fraction(index: Int, received: Int64, expected: Int64) -> Double {
            guard sizes.indices.contains(index) else { return fraction }
            let got = Double(max(0, received))
            let size = expected > 0 ? Double(expected) : max(sizes[index], got)
            let total = sizes.reduce(0, +) - sizes[index] + size
            return total > 0 ? min(1, (arrived + min(got, size)) / total) : 0
        }

        /// File `index` is on disk with `bytes` bytes. Files complete in order.
        mutating func complete(_ index: Int, bytes: Int64) {
            guard sizes.indices.contains(index) else { return }
            sizes[index] = Double(max(0, bytes))
            arrived += sizes[index]
        }
    }

    /// The progress of one package download, fanned out to every caller waiting for it: in order,
    /// never backwards, each value once, with its status line.
    final class DownloadProgress: Sendable {
        typealias Handler = @Sendable (Double, String) -> Void

        private struct State: Sendable {
            var fraction: Double?
            var handlers: [UUID: Handler] = [:]
        }

        private let variant: DepthPro2Variant
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(variant: DepthPro2Variant) {
            self.variant = variant
        }

        /// Start delivering to `handler`, beginning with the latest value if there is one.
        func add(_ id: UUID, _ handler: @escaping Handler) {
            let variant = variant
            let initial: (Double, String)? = state.withLock { state in
                state.handlers[id] = handler
                guard let fraction = state.fraction else { return nil }
                return (fraction, DepthPro2Engine.downloadStatus(variant, fraction: fraction))
            }
            if let initial {
                handler(initial.0, initial.1)
            }
        }

        /// `handler` is not called again once this returns.
        func remove(_ id: UUID) {
            state.withLock { $0.handlers[id] = nil }
        }

        /// A fraction below the latest one (or not a number) is raised to it; a repeat is dropped.
        func report(_ fraction: Double) {
            let variant = variant
            let delivery: (Double, String, [Handler])? = state.withLock { state in
                let next = min(1, max(state.fraction ?? 0, fraction.isFinite ? fraction : 0))
                guard next != state.fraction else { return nil }
                state.fraction = next
                let status = DepthPro2Engine.downloadStatus(variant, fraction: next)
                return (next, status, Array(state.handlers.values))
            }
            if let delivery {
                for handler in delivery.2 {
                    handler(delivery.0, delivery.1)
                }
            }
        }
    }
}

/// The URL-session task of a transfer in flight, shared with its cancellation
/// handler and its progress poller.
private struct TransferSlot: Sendable {
    var task: URLSessionDownloadTask?
    var isCancelled = false
}

#if arch(arm64)
/// The element types a Depth Pro 2 multi-array uses.
private protocol FrameScalar {
    init(_ value: Float)
    var asFloat: Float { get }
}

extension Float16: FrameScalar {
    fileprivate var asFloat: Float { Float(self) }
}

extension Float: FrameScalar {
    fileprivate var asFloat: Float { self }
}

extension Double: FrameScalar {
    fileprivate var asFloat: Float { Float(self) }
}
#endif
