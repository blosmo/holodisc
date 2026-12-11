import CoreGraphics
import Foundation
import ImageIO

public enum FlipbookImportError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case notEnoughFrames(Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Couldn’t read frames from “\(name)”."
        case .notEnoughFrames(let n): "A tilt animation needs at least 2 frames (found \(n))."
        }
    }
}

/// Loads animation frames for the tilt flipbook: every frame of an animated
/// GIF / APNG, or a dropped set of still PNG / JPEG frames sorted naturally
/// by filename ("frame2" before "frame10").
public enum FlipbookImporter {
    public static let maxFrames = DiscAnimation.frameRange.upperBound
    public static let stillExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "webp"]

    /// True when the URL is an animated image with more than one frame.
    public static func isAnimated(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    public static func frameCount(data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return 0 }
        return CGImageSourceGetCount(source)
    }

    /// Decode up to `maxFrames` evenly sampled frames of an animated image.
    public static func frames(data: Data, name: String = "animation", maxDimension: Int = 384) throws -> [DesignBitmap] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw FlipbookImportError.unreadable(name) }
        return try frames(source: source, name: name, maxDimension: maxDimension)
    }

    public static func frames(url: URL, maxDimension: Int = 384) throws -> [DesignBitmap] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw FlipbookImportError.unreadable(url.lastPathComponent)
        }
        return try frames(source: source, name: url.lastPathComponent, maxDimension: maxDimension)
    }

    static func frames(source: CGImageSource, name: String, maxDimension: Int) throws -> [DesignBitmap] {
        let count = CGImageSourceGetCount(source)
        guard count >= 2 else { throw FlipbookImportError.notEnoughFrames(count) }
        let picks = sampleIndices(count: count, limit: maxFrames)
        let images = picks.compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
        guard images.count == picks.count else { throw FlipbookImportError.unreadable(name) }
        return images.map { DesignReliefImporter.rasterize($0, maxDimension: maxDimension) }
    }

    /// Multi-file still sequence, naturally sorted by filename.
    public static func frames(sequence urls: [URL], maxDimension: Int = 384) throws -> [DesignBitmap] {
        let sorted = naturalSort(urls)
        guard sorted.count >= 2 else { throw FlipbookImportError.notEnoughFrames(sorted.count) }
        return try sampleIndices(count: sorted.count, limit: maxFrames).map { i in
            try DesignReliefImporter.loadBitmap(sorted[i], maxDimension: maxDimension)
        }
    }

    public static func naturalSort(_ urls: [URL]) -> [URL] {
        urls.sorted {
            $0.lastPathComponent.compare($1.lastPathComponent, options: [.numeric, .caseInsensitive]) == .orderedAscending
        }
    }

    /// Evenly spaced frame indices (all of them when count ≤ limit).
    public static func sampleIndices(count: Int, limit: Int) -> [Int] {
        guard count > limit else { return Array(0..<count) }
        return (0..<limit).map { Int((Double($0) * Double(count) / Double(limit)).rounded(.down)) }
    }
}
