import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// Where the disc is in the photo, in pixels from the top left. The radius is the outer rim, 60 mm.
public struct DiscOutline: Codable, Sendable, Equatable {
    public var x, y, radius: Double

    public init(x: Double, y: Double, radius: Double) {
        self.x = x
        self.y = y
        self.radius = radius
    }
}

public struct PrintCheckError: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }

    static let tooSmall = Self("Use a larger photo of the whole disc.")
    static let unreadable = Self("HoloDisc can't open this photo. Try a JPEG or PNG.")
    static let stopped = Self("The check stopped. Try again.")
    static let badAnswer = Self("The agent's answer made no sense. Fit the circles yourself.")
}

/// A photo of the disc, turned upright.
public struct DiscPhoto: @unchecked Sendable { // CGImage never changes.
    /// Longest side in pixels: for the match and for the agent.
    static let longest = 1400, sent = 800
    public let image: CGImage

    public init(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  // Applies the rotation that a phone only writes down.
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Self.longest,
              ] as CFDictionary) else { throw PrintCheckError.unreadable }
        guard min(image.width, image.height) >= 500 else { throw PrintCheckError.tooSmall }
        self.image = image
    }

    public var width: Int { image.width }
    public var height: Int { image.height }

    public var firstOutline: DiscOutline {
        DiscOutline(x: Double(width) / 2, y: Double(height) / 2, radius: Double(min(width, height)) * 0.47)
    }

    private static func context(_ image: CGImage, _ width: Int, _ height: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PrintCheckError.unreadable }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    /// RGBA, top row first.
    func pixels() throws -> Data {
        let context = try Self.context(image, width, height)
        guard let data = context.data else { throw PrintCheckError.unreadable }
        return withExtendedLifetime(context) { Data(bytes: data, count: 4 * width * height) }
    }

    /// A small copy for the agent. It holds pixels only, so the place and time of the photo stay out.
    func smallPNG() throws -> (png: Data, width: Int, height: Int) {
        let scale = min(1, Double(Self.sent) / Double(max(width, height)))
        let w = Int((Double(width) * scale).rounded()), h = Int((Double(height) * scale).rounded())
        let out = NSMutableData()
        guard let small = try Self.context(image, w, h).makeImage(),
              let file = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { throw PrintCheckError.unreadable }
        CGImageDestinationAddImage(file, small, nil)
        guard CGImageDestinationFinalize(file) else { throw PrintCheckError.unreadable }
        return (out as Data, w, h)
    }
}

/// Finds out why a printed picture came out twisted. It only reports. The person decides about the pack.
public struct PrintCheck: Sendable {
    public enum Finding: Sendable, Equatable {
        case straight
        case delay(Int)
        case twist(Double)
        case product(String)
    }

    public struct Cause: Sendable {
        public let finding: Finding
        public let profile: DiscProfile
        /// Square pictures, RGBA, `size` pixels wide. A straight print has nothing to straighten.
        public let before: CGImage
        public let after: CGImage?
        public let design: CGImage
    }

    public static let size = 440
    /// Nil when the photo does not settle it.
    public let cause: Cause?

    /// `src/bd/printCheck.ts` does the whole comparison. WebKit runs it in a process of its own, so
    /// the app stays responsive, and stopping really ends the work. The page is empty and loads nothing.
    @MainActor
    public static func run(_ photo: DiscPhoto, outline: DiscOutline, print: BurnedPrint) async throws -> PrintCheck {
        let input = try await Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            return try [
                "photo": photo.pixels().base64EncodedString(), "reference": print.picture.base64EncodedString(),
                "pack": String(decoding: encoder.encode(print.pack), as: UTF8.self),
                "outline": String(decoding: encoder.encode(outline), as: UTF8.self),
            ]
        }.value
        guard let url = Bundle.main.url(forResource: "PrintCheck", withExtension: "js")
            ?? Bundle.module.url(forResource: "PrintCheck", withExtension: "js") else { throw PrintCheckError.stopped }
        let script = try String(contentsOf: url, encoding: .utf8)
        var arguments: [String: Any] = input
        arguments["w"] = photo.width
        arguments["h"] = photo.height
        arguments["size"] = size

        let answer = try await ScriptPage().call(
            script + "\nreturn HoloDiscPrint.check(photo, w, h, reference, pack, outline, size);", arguments)
        return try await Task.detached(priority: .userInitiated) { try PrintCheck(json: Data(answer.utf8)) }.value
    }

    init(json: Data) throws {
        struct Answer: Decodable {
            struct Found: Decodable { let kind: String, readAhead: Int?, twistDeg: Double?, name: String? }
            struct Cause: Decodable { let finding: Found, profile: DiscProfile }
            let cause: Cause?
            let before, after, design: Data?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json) else { throw PrintCheckError.stopped }
        guard let found = answer.cause else { cause = nil; return }
        let finding: Finding? = switch found.finding.kind {
        case "straight": .straight
        case "delay": found.finding.readAhead.map(Finding.delay)
        case "twist": found.finding.twistDeg.map(Finding.twist)
        case "product": found.finding.name.map(Finding.product)
        default: nil
        }
        guard let finding, let profile = try? found.profile.checked(),
              let before = Self.picture(answer.before), let design = Self.picture(answer.design) else { throw PrintCheckError.stopped }
        cause = Cause(finding: finding, profile: profile, before: before, after: Self.picture(answer.after), design: design)
    }

    private static func picture(_ rgba: Data?) -> CGImage? {
        guard let rgba, rgba.count == 4 * size * size, let provider = CGDataProvider(data: rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * size, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: The fix

    /// The pack to save. It replaces the burned pack only when nobody changed its track since the burn.
    public func fix(for print: BurnedPrint, stored: DiscProfile?) throws -> (pack: DiscProfile, isNew: Bool)? {
        guard let cause, cause.finding != .straight else { return nil }
        let same = stored.map { $0.hasSameTrack(as: print.pack) } ?? false
        var pack = cause.profile
        let name = (stored ?? print.pack).name
        pack.id = same ? print.pack.id : UUID().uuidString
        pack.name = same ? name : "\(name.prefix(72)) (fixed)"
        return (try pack.checked(), !same)
    }
}

extension DiscProfile {
    func hasSameTrack(as other: DiscProfile) -> Bool {
        sectors == other.sectors && innerMm == other.innerMm && outerMm == other.outerMm && pitch == other.pitch
            && twistDeg == other.twistDeg && (readAhead ?? 0) == (other.readAhead ?? 0)
    }
}

/// One script call in an empty page that nobody sees.
@MainActor
private final class ScriptPage {
    private var view: WKWebView?
    private var waiting: CheckedContinuation<String, Error>?

    func call(_ body: String, _ arguments: [String: Any]) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                let view = WKWebView(frame: .zero, configuration: configuration)
                self.view = view
                waiting = continuation
                view.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                    self.finish(result.flatMap { value in
                        (value as? String).map(Result.success) ?? .failure(PrintCheckError.stopped)
                    }.mapError { _ in PrintCheckError.stopped })
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    /// Without its page WebKit ends the process, in the middle of the work too.
    private func finish(_ result: Result<String, Error>) {
        waiting?.resume(with: result)
        waiting = nil
        view = nil
    }
}
