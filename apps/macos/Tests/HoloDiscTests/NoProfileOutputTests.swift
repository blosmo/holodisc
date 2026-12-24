import CryptoKit
import Foundation
import Testing
@testable import HoloDiscCore

/// Without a disc profile an image must keep the bytes it had before profiles existed.
///
/// This file uses only names that commit 0c82779d1 also has. Copy it there and run it once with
/// `HOLODISC_IMAGE_HASHES=<file>` to record the old bytes. Run it here with the same file to compare.
@Suite("Images without a profile")
struct NoProfileOutputTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLODISC_IMAGE_HASHES"] != nil))
    func keepTheirBytes() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HOLODISC_IMAGE_HASHES"])
        var hashes: [String: String] = [:]
        for preset in BluRayMediaPreset.allCases {
            for (trim, shear) in [(false, 0.0), (true, 7.0)] {
                var project = DiscProject.starter()
                project.mediaPreset = preset
                project.discSpan = trim ? .full : .lab
                project.trimUnusedOuterMargin = trim
                project.spiralShearTrimDeg = shear
                let field = AnimationComposer.compose(project, options: .init(radialBins: 128, angularBins: 512, rasterSize: 128))
                let writer = try HybridISOWriter(project: project, field: field,
                                                 createdAt: Date(timeIntervalSince1970: 1_796_000_000))
                var hash = SHA256()
                let stream = writer.makeClusterStream()
                // Metadata and the first artwork, then three clusters from the rest of the image.
                for _ in 0..<256 {
                    guard let cluster = try stream.next() else { break }
                    hash.update(data: cluster.bytes)
                }
                let last = writer.plan.totalClusters - 1
                for index in [last / 3, last / 2, last] {
                    hash.update(data: try ClusterStream.scalarReferenceCluster(writer: writer, clusterIndex: index))
                }
                hashes["\(preset.rawValue) \(trim) \(shear) \(writer.plan.totalClusters)"] =
                    hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            try JSONEncoder().encode(hashes).write(to: url)
            return
        }
        #expect(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url)) == hashes)
    }
}
