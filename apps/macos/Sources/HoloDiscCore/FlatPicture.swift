import Foundation
import simd

extension DiscFormat {
    /// A CD has one brightness per spot and no hologram, so an imported picture stays a flat picture.
    public var keepsPicturesFlat: Bool { self == .cdr700 }
}

extension DiscLayer {
    /// Longest side of a picture that stays flat (px).
    public static let flatPictureMaxDimension = 2048

    /// The whole picture over the whole disc: white is bright, black and transparent are dark.
    public static func flatPicture(name: String, bitmap: DesignBitmap) -> DiscLayer {
        DiscLayer(name: name, content: .design2D(bitmap, ReliefSettings(threshold: 0.08, invert: true)),
                  radiusMm: 41, angleDeg: 90, scale: 12, fillMode: .cover, coverZoom: 1)
    }
}

extension DiscProject {
    /// True when the disc shows this layer straight from its pixels, without the relief mesh and the lamp.
    public func drawsFlat(_ layer: DiscLayer) -> Bool {
        discFormat.keepsPicturesFlat && layer.kind == .design2D
    }
}

/// A 2-D picture placed on the disc and read straight from its pixels.
/// Placement follows `DiscLayer.placedMesh`: the same zoom, offset, rotation, bend and symmetry copies.
public struct FlatPicture: Sendable {
    /// Index into `DiscProject.layers`. A higher layer covers a lower one.
    public let layerIndex: Int

    private struct Copy: Sendable {
        /// The centre of a cover picture, or the anchor on the ring (mm).
        var origin: SIMD2<Double>
        /// Unit vectors of the picture's reading direction and its up direction, before `rotation`.
        var right: SIMD2<Double>
        var up: SIMD2<Double>
        var cosRotation: Double
        var sinRotation: Double
        var mirrored: Bool
        /// Ring radius and curve strength of a picture that bends around the disc.
        var ringMm: Double
        var bend: Double
    }

    private let bitmap: DesignBitmap
    private let invert: Bool
    private let threshold: Float
    private let copies: [Copy]
    /// Half of the picture's width and height (mm).
    private let half: SIMD2<Double>
    /// The size of one picture pixel on the disc (mm).
    public let pixelMm: Double

    public init?(_ layer: DiscLayer, layerIndex: Int) {
        guard case .design2D(let bitmap, let relief) = layer.content, layer.isVisible,
              bitmap.width > 0, bitmap.height > 0,
              bitmap.luminance.count >= bitmap.width * bitmap.height,
              bitmap.alpha.count >= bitmap.width * bitmap.height else { return nil }
        self.layerIndex = layerIndex
        self.bitmap = bitmap
        invert = relief.invert
        threshold = Float(relief.threshold)
        let size = SIMD2(Double(bitmap.width), Double(bitmap.height))
        if layer.fillMode == .cover {
            pixelMm = 2 * BD.outerRadiusMm * layer.coverZoom / size.min()
            let turn = layer.rotationDeg * .pi / 180
            copies = [Copy(origin: SIMD2(layer.coverOffsetXMm, layer.coverOffsetYMm), right: SIMD2(1, 0), up: SIMD2(0, 1),
                           cosRotation: cos(turn), sinRotation: sin(turn), mirrored: false, ringMm: 0, bend: 0)]
        } else {
            pixelMm = 2 * max(layer.scale, 1e-3) / size.max()
            let bend = layer.curveAroundDisc ? min(1, max(0, layer.curveStrength)) : 0
            let ring = max(layer.radiusMm, 1e-3)
            copies = layer.symmetryInstances.map { copy in
                let angle = copy.angleDeg * .pi / 180, turn = copy.rotationDeg * .pi / 180
                let up = SIMD2(cos(angle), sin(angle))
                return Copy(origin: up * ring, right: SIMD2(up.y, -up.x), up: up, cosRotation: cos(turn),
                            sinRotation: sin(turn), mirrored: copy.mirrorLocalX, ringMm: ring, bend: bend)
            }
        }
        half = size * pixelMm / 2
    }

    /// The pictures that this project draws flat, from the lowest layer to the highest.
    public static func all(in project: DiscProject) -> [FlatPicture] {
        project.layers.enumerated().compactMap { index, layer in
            project.drawsFlat(layer) ? FlatPicture(layer, layerIndex: index) : nil
        }
    }

    /// Brightness 0…1 at a point of the design (mm, +y up). 0 where the picture leaves the disc dark.
    public func brightness(at point: SIMD2<Double>) -> Float {
        var best: Float = 0
        for copy in copies {
            guard var p = Self.unbend(point - copy.origin, copy) else { continue }
            p = SIMD2(p.x * copy.cosRotation + p.y * copy.sinRotation, p.y * copy.cosRotation - p.x * copy.sinRotation)
            if copy.mirrored { p.x = -p.x }
            guard abs(p.x) < half.x, abs(p.y) < half.y else { continue }
            let x = min(bitmap.width - 1, Int((p.x + half.x) / pixelMm))
            let y = min(bitmap.height - 1, Int((half.y - p.y) / pixelMm))
            let ink = bitmap.ink(x, y, invert: invert)
            if ink > threshold, ink > best { best = ink }
        }
        return best
    }

    /// Picture coordinates of an offset from the anchor: the inverse of `bendMeshOntoDiscArc`.
    private static func unbend(_ offset: SIMD2<Double>, _ copy: Copy) -> SIMD2<Double>? {
        let across = simd_dot(offset, copy.right), out = simd_dot(offset, copy.up)
        guard copy.bend > 1e-9 else { return SIMD2(across, out) }
        let ring = copy.ringMm, bend = copy.bend, fromCentre = ring + out
        let wrapped = ring * atan2(across, fromCentre)
        if bend >= 1 - 1e-9 { return SIMD2(wrapped, hypot(across, fromCentre) - ring) }
        guard fromCentre > 0 else { return nil }
        // Newton's method along the reading direction. The height follows from it.
        var x = across + (wrapped - across) * bend
        for _ in 0..<8 {
            let s = sin(x / ring), c = cos(x / ring)
            let shrink = 1 - bend + bend * c
            guard shrink > 1e-3 else { return nil }
            let slope = 1 - bend + bend * fromCentre / ring * ((1 - bend) * c + bend) / (shrink * shrink)
            guard abs(slope) > 1e-9 else { return nil }
            x -= ((1 - bend) * x + bend * fromCentre * s / shrink - across) / slope
        }
        let shrink = 1 - bend + bend * cos(x / ring)
        guard shrink > 1e-3, abs(x) < .pi * ring else { return nil }
        return SIMD2(x, fromCentre / shrink - ring)
    }

    /// Draw the pictures over a finished polar field. A picture covers what lies on a lower layer,
    /// where it is bright. A cell that is larger than a picture pixel takes the mean of its pixels.
    static func draw(_ pictures: [FlatPicture], tile: TileGridConfig?, into field: inout HologramField) {
        guard !pictures.isEmpty, field.radialBins > 0, field.angularBins > 0 else { return }
        let rows = field.radialBins, columns = field.angularBins
        let rowMm = (field.rMaxMm - field.rMinMm) / Double(rows), step = 2 * Double.pi / Double(columns)
        let inner = field.rMinMm
        // On a wall of discs, the design is larger than this disc.
        let wall = tile.map { grid in
            let centre = TileWall.tileCenterWallMm(grid: grid, col: grid.activeCol, row: grid.activeRow)
            return (scale: TileWall.metrics(for: grid).wallScale, centre: SIMD2(centre.cx, centre.cy))
        }
        let mask = field.mediaMask
        field.brightness.withUnsafeMutableBufferPointer { brightness in
            field.layerIndex.withUnsafeMutableBufferPointer { owner in
                nonisolated(unsafe) let brightness = brightness, owner = owner
                DispatchQueue.concurrentPerform(iterations: rows) { row in
                    let radius = inner + (Double(row) + 0.5) * rowMm
                    for picture in pictures {
                        let pixel = picture.pixelMm * (wall?.scale ?? 1)
                        let down = min(8, max(1, Int(rowMm / pixel)))
                        let across = min(16, max(1, Int(radius * step / pixel)))
                        let share = 1 / Float(down * across)
                        for column in 0..<columns {
                            let cell = row * columns + column
                            guard mask[cell] == 0 else { continue }
                            var sum: Float = 0, lit = 0
                            for a in 0..<across {
                                let theta = (Double(column) + (Double(a) + 0.5) / Double(across)) * step
                                let direction = SIMD2(cos(theta), sin(theta))
                                for d in 0..<down {
                                    let r = inner + (Double(row) + (Double(d) + 0.5) / Double(down)) * rowMm
                                    var point = direction * r
                                    if let wall { point = (point + wall.centre) / wall.scale }
                                    let value = picture.brightness(at: point)
                                    if value > 0 { sum += value; lit += 1 }
                                }
                            }
                            guard lit > 0 else { continue }
                            let below = owner[cell]
                            if below != 255, Int(below) > picture.layerIndex { continue }
                            brightness[cell] = brightness[cell] * (1 - Float(lit) * share) + sum * share
                            owner[cell] = UInt8(min(254, picture.layerIndex))
                        }
                    }
                }
            }
        }
    }
}
