import Foundation

/// One measured disc: the numbers `fittedSpiral` in `src/bd/mediaStock.ts` reads.
public struct SpiralFit: Sendable, Hashable {
    public var format: DiscFormat
    public var sectors: Int
    public var sectorLengthMm: Double
    public var inner: Double
    public var outer: Double
    public var pitch: [Double]
    /// Extra rotation for each millimetre past the inner edge.
    public var correctionDegPerMm: Double

    public init(format: DiscFormat, sectors: Int, sectorLengthMm: Double, inner: Double, outer: Double,
                pitch: [Double], correctionDegPerMm: Double = 0) {
        self.format = format
        self.sectors = sectors
        self.sectorLengthMm = sectorLengthMm
        self.inner = inner
        self.outer = outer
        self.pitch = pitch
        self.correctionDegPerMm = correctionDegPerMm
    }
}

public enum SpiralFitError: Error, Equatable { case invalidCorrection, invalidFit }

/// The track of a measured CD, DVD or Blu-ray. Port of `fittedSpiral` in `src/bd/mediaStock.ts`:
/// the same steps in the same order, so every platform puts a sector at the same place.
public final class FittedSpiral: Sendable {
    public let fit: SpiralFit
    private let steps: Int
    /// Arc length and turns at each step. Turns are not yet scaled to the sector count.
    private let distance: [Double]
    private let turns: [Double]
    private let scale: Double

    public init(_ fit: SpiralFit, steps: Int = 262_144) throws {
        guard fit.correctionDegPerMm.isFinite, abs(fit.correctionDegPerMm) <= 10 else {
            throw SpiralFitError.invalidCorrection
        }
        let inner = fit.inner, outer = fit.outer, span = outer - inner
        guard steps > 0, fit.pitch.count == 3,
              ([inner, outer, fit.sectorLengthMm] + fit.pitch).allSatisfy(\.isFinite),
              inner >= 20, outer <= 60, span > 0, fit.sectors > 0,
              fit.sectorLengthMm > 0, fit.sectorLengthMm <= 25,
              abs(fit.pitch[0]) + abs(fit.pitch[1]) + abs(fit.pitch[2]) < 1 else {
            throw SpiralFitError.invalidFit
        }
        let (a, b, c) = (fit.pitch[0], fit.pitch[1], fit.pitch[2])
        var distance = [Double](repeating: 0, count: steps + 1)
        var turns = distance
        for i in 0..<steps {
            let x = (Double(i) + 0.5) / Double(steps)
            let dt = span / Double(steps) / (1 + x * (a + x * (b + x * c)))
            turns[i + 1] = turns[i] + dt
            distance[i + 1] = distance[i] + 2 * Double.pi * (inner + span * x) * dt
        }
        self.fit = fit
        self.steps = steps
        self.distance = distance
        self.turns = turns
        scale = distance[steps] / (fit.sectorLengthMm * Double(fit.sectors))
    }

    /// Radius in millimetres and unwrapped angle in radians. Positions past either end stay on that end.
    /// `hint` remembers the last step, which makes a run of nearby sectors fast.
    public func locate(sector: Double, hint: inout Int) -> (radius: Double, theta: Double) {
        let d = min(max(sector, 0), Double(fit.sectors)) * fit.sectorLengthMm * scale
        var i = min(max(hint, 0), steps - 1)
        if i < steps - 1, distance[i + 1] < d { i += 1 }
        if d < distance[i] || d > distance[i + 1] {
            var lo = 0, hi = steps
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if distance[mid] < d { lo = mid } else { hi = mid }
            }
            i = lo
        }
        hint = i
        let u = (d - distance[i]) / (distance[i + 1] - distance[i])
        let radius = fit.inner + (fit.outer - fit.inner) * ((Double(i) + u) / Double(steps))
        // Every recorder writes clockwise, seen from the shiny side. DVD packs were set on mirrored
        // prints, so their twist turns with the picture.
        let twist = fit.format == .dvdr47 ? -fit.correctionDegPerMm : fit.correctionDegPerMm
        let turned = (turns[i] + u * (turns[i + 1] - turns[i])) / scale
        return (radius, -2 * Double.pi * turned
            + (twist * (radius - fit.inner) * Double.pi) / 180)
    }

    public func locate(sector: Double) -> (radius: Double, theta: Double) {
        var hint = 0
        return locate(sector: sector, hint: &hint)
    }

    /// Radius change for each radian of rotation at `radius`.
    func radiusPerRadian(at radius: Double) -> Double {
        let x = (radius - fit.inner) / (fit.outer - fit.inner)
        let pitch = scale * (1 + x * (fit.pitch[0] + x * (fit.pitch[1] + x * fit.pitch[2])))
        // The twist turns the picture too. Its share is far below one part in a thousand.
        return pitch / (2 * .pi)
    }

    public func radius(afterClusters clusters: Int) -> Double {
        locate(sector: Double(clusters * BD.sectorsPerCluster)).radius
    }

    /// Whole 64 KiB clusters needed to reach `radius`.
    public func clusters(toRadius radius: Double) -> Int {
        var lo = 0, hi = maximumClusters
        while lo < hi {
            let mid = (lo + hi) / 2
            if self.radius(afterClusters: mid) < radius { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The largest image this disc can hold. A CD needs two more sectors, because
    /// its error correction spreads the last sector's data past the end.
    public var maximumClusters: Int {
        min(fit.format.clustersPerLayer, (fit.sectors - (fit.format == .cdr700 ? 2 : 0)) / BD.sectorsPerCluster)
    }
}
