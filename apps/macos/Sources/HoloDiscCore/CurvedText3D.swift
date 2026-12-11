import CoreGraphics
import CoreText
import Foundation
import simd

/// Specification of a 3-D text layer.
public struct CurvedTextSpec: Sendable, Hashable, Codable {
    public var text: String
    /// macOS font family name ("Helvetica Neue", "Avenir Next", "SF Pro"…).
    public var fontFamily: String
    /// Optional style within the family ("Bold", "Heavy"…).
    public var fontStyle: String?
    /// Em size in millimetres on the disc.
    public var fontSizeMm: Double
    /// Extra letter spacing in em (added on top of the font's kerning).
    public var trackingEm: Double
    public var extrusionDepthMm: Double
    /// Front bevel width (mm); 0 disables the bevel ring.
    public var bevelMm: Double
    /// nil = auto span from the text advance; otherwise 20–340°.
    public var arcSpanDeg: Double?
    public var flipForBottomArc: Bool

    public init(text: String, fontFamily: String = "Helvetica Neue", fontStyle: String? = "Bold",
                fontSizeMm: Double = 5.2, trackingEm: Double = 0.08, extrusionDepthMm: Double = 1.6,
                bevelMm: Double = 0.12, arcSpanDeg: Double? = nil, flipForBottomArc: Bool = false) {
        self.text = text
        self.fontFamily = fontFamily
        self.fontStyle = fontStyle
        self.fontSizeMm = fontSizeMm
        self.trackingEm = trackingEm
        self.extrusionDepthMm = extrusionDepthMm
        self.bevelMm = bevelMm
        self.arcSpanDeg = arcSpanDeg
        self.flipForBottomArc = flipForBottomArc
    }
}

/// One filled region of a glyph: an outer contour (CCW) and its holes (CW).
public struct GlyphPolygon: Sendable, Hashable {
    public var outer: [SIMD2<Double>]
    public var holes: [[SIMD2<Double>]]
}

public struct TextOutline: Sendable {
    public var polygons: [GlyphPolygon]
    /// Typographic advance width (same units as the polygons).
    public var width: Double
    public var capHeight: Double
    public var ascent: Double
    public var descent: Double
}

/// CoreText → watertight extruded 3-D text that can be wrapped around the
/// circular BD-R disc.
public enum CurvedText3D {
    /// Outlines are extracted at this point size for precision, then scaled.
    public static let referenceSize: CGFloat = 100

    // MARK: Fonts

    /// Resolved fonts by family / style / size. Resolving a descriptor is a
    /// synchronous round trip to the system font server, so it is done once
    /// per font and by one thread at a time: text meshes are built from many
    /// concurrent tasks, and letting each of them block in its own font
    /// query can park every thread of the cooperative pool at once.
    private final class FontCache: @unchecked Sendable {
        private struct Key: Hashable {
            var family: String
            var style: String?
            var size: CGFloat
        }

        private let lock = NSLock()
        private var fonts: [Key: CTFont] = [:]

        func font(family: String, style: String?, size: CGFloat, resolve: () -> CTFont) -> CTFont {
            let key = Key(family: family, style: style, size: size)
            lock.lock()
            defer { lock.unlock() }
            if let font = fonts[key] { return font }
            let font = resolve()
            // Families come from the font picker; keep the table small anyway.
            if fonts.count >= 128 { fonts.removeAll(keepingCapacity: true) }
            fonts[key] = font
            return font
        }
        func clear() {
            lock.lock()
            defer { lock.unlock() }
            fonts.removeAll(keepingCapacity: true)
        }
    }

    private static let fontCache = FontCache()

    /// Clears cached CoreText font handles and dependent extruded/placed text geometry caches
    /// (call after registering a newly downloaded font).
    public static func clearFontCache() {
        fontCache.clear()
        TextGeometryCache.shared.clear()
        MultiviewProjector.clearPlacedMeshCache()
    }

    public static func font(family: String, style: String?, size: CGFloat) -> CTFont {
        fontCache.font(family: family, style: style, size: size) {
            var attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: family]
            if let style, !style.isEmpty { attributes[kCTFontStyleNameAttribute] = style }
            let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
            var font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            // An unknown style silently falls back; try common weight aliases before family-only.
            if let style, !style.isEmpty, (CTFontCopyFamilyName(font) as String) != family {
                let fallbacks: [String] = switch style {
                case "Heavy", "Black": ["Black", "ExtraBold", "Bold"]
                case "Medium": ["Medium", "SemiBold", "Regular"]
                case "Light": ["Light", "ExtraLight", "Regular"]
                default: ["Bold", "Regular"]
                }
                for candidate in fallbacks {
                    let altDesc = CTFontDescriptorCreateWithAttributes([
                        kCTFontFamilyNameAttribute: family,
                        kCTFontStyleNameAttribute: candidate,
                    ] as CFDictionary)
                    let alt = CTFontCreateWithFontDescriptor(altDesc, size, nil)
                    if (CTFontCopyFamilyName(alt) as String) == family {
                        return alt
                    }
                }
                let plain = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
                font = CTFontCreateWithFontDescriptor(plain, size, nil)
            }
            return font
        }
    }

    // MARK: Outline extraction

    /// Lay out `text` with kerning + tracking and return per-glyph polygons
    /// with holes (font units at `referenceSize`, baseline at y = 0).
    public static func outline(text: String, fontFamily: String, fontStyle: String? = nil,
                               trackingEm: Double = 0) -> TextOutline {
        let ctFont = font(family: fontFamily, style: fontStyle, size: referenceSize)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTKernAttributeName as String): trackingEm * Double(referenceSize),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        var width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        // Tracking after the final glyph is not part of the visual width.
        if !text.isEmpty { width -= trackingEm * Double(referenceSize) }
        var polygons: [GlyphPolygon] = []
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let runAttributes = CTRunGetAttributes(run) as NSDictionary
            let runFontValue = runAttributes[kCTFontAttributeName as String]
            let runFont = runFontValue.map { $0 as! CTFont } ?? ctFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for g in 0..<count {
                var transform = CGAffineTransform(translationX: positions[g].x, y: positions[g].y)
                guard let path = CTFontCreatePathForGlyph(runFont, glyphs[g], &transform) else { continue }
                polygons += glyphPolygons(from: flatten(path))
            }
        }
        return TextOutline(polygons: polygons, width: max(width, 0), capHeight: Double(CTFontGetCapHeight(ctFont)),
                           ascent: Double(ascent), descent: Double(descent))
    }

    /// Flatten quadratic/cubic Bézier elements into closed polylines.
    public static func flatten(_ path: CGPath, tolerance: Double = 0.35) -> [[SIMD2<Double>]] {
        var loops: [[SIMD2<Double>]] = []
        var current: [SIMD2<Double>] = []
        var last = SIMD2<Double>.zero
        func finish() {
            var loop = current
            if loop.count > 1, simd_distance(loop[0], loop[loop.count - 1]) < 1e-9 { loop.removeLast() }
            if loop.count >= 3 { loops.append(loop) }
            current = []
        }
        func steps(_ length: Double) -> Int { min(24, max(2, Int((length / (tolerance * 6)).rounded(.up)))) }
        path.applyWithBlock { element in
            let e = element.pointee
            func pt(_ i: Int) -> SIMD2<Double> { SIMD2(Double(e.points[i].x), Double(e.points[i].y)) }
            switch e.type {
            case .moveToPoint:
                finish()
                last = pt(0)
                current = [last]
            case .addLineToPoint:
                last = pt(0)
                if current.last.map({ simd_distance($0, last) > 1e-9 }) ?? true { current.append(last) }
            case .addQuadCurveToPoint:
                let c = pt(0), p = pt(1), p0 = last
                let n = steps(simd_distance(p0, c) + simd_distance(c, p))
                for k in 1...n {
                    let t = Double(k) / Double(n), u = 1 - t
                    current.append(u * u * p0 + 2 * u * t * c + t * t * p)
                }
                last = p
            case .addCurveToPoint:
                let c1 = pt(0), c2 = pt(1), p = pt(2), p0 = last
                let n = steps(simd_distance(p0, c1) + simd_distance(c1, c2) + simd_distance(c2, p))
                for k in 1...n {
                    let t = Double(k) / Double(n), u = 1 - t
                    current.append(u * u * u * p0 + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * p)
                }
                last = p
            case .closeSubpath:
                finish()
            @unknown default:
                break
            }
        }
        finish()
        return loops.map(cleaned).filter { $0.count >= 3 && abs(signedArea($0)) > 1e-6 }
    }

    /// Remove duplicate and collinear-continuation points.
    static func cleaned(_ loop: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var pts = loop
        var changed = true
        while changed && pts.count > 3 {
            changed = false
            var i = 0
            while i < pts.count && pts.count > 3 {
                let a = pts[(i + pts.count - 1) % pts.count], b = pts[i], c = pts[(i + 1) % pts.count]
                let ab = b - a, bc = c - b
                let cross = ab.x * bc.y - ab.y * bc.x
                let scale = max(simd_length(ab) * simd_length(bc), 1e-18)
                if simd_length(ab) < 1e-7 || (abs(cross) / scale < 1e-9 && simd_dot(ab, bc) > 0) {
                    pts.remove(at: i)
                    changed = true
                } else {
                    i += 1
                }
            }
        }
        return pts
    }

    public static func signedArea(_ loop: [SIMD2<Double>]) -> Double {
        var a = 0.0
        for i in loop.indices {
            let p = loop[i], q = loop[(i + 1) % loop.count]
            a += p.x * q.y - q.x * p.y
        }
        return a / 2
    }

    public static func pointInPolygon(_ p: SIMD2<Double>, _ loop: [SIMD2<Double>]) -> Bool {
        var inside = false
        var j = loop.count - 1
        for i in loop.indices {
            let a = loop[i], b = loop[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Representative interior-ish sample of a loop (centroid of its first
    /// convex corner nudged inward) for containment tests.
    private static func samplePoint(_ loop: [SIMD2<Double>]) -> SIMD2<Double> {
        // Midpoint of the first edge works for non-intersecting font contours.
        (loop[0] + loop[1]) * 0.5
    }

    /// Classify one glyph's loops into outer contours and holes using the
    /// nonzero orientation rule, with an even-odd nesting fallback.
    public static func glyphPolygons(from loops: [[SIMD2<Double>]]) -> [GlyphPolygon] {
        guard !loops.isEmpty else { return [] }
        let areas = loops.map(signedArea)
        let dominant = areas.max { abs($0) < abs($1) }!.sign
        var isOuter = areas.map { $0.sign == dominant }
        func containing(_ i: Int, among candidates: [Int]) -> Int? {
            let p = samplePoint(loops[i])
            return candidates.filter { $0 != i && abs(areas[$0]) > abs(areas[i]) && pointInPolygon(p, loops[$0]) }
                .min { abs(areas[$0]) < abs(areas[$1]) }
        }
        if isOuter.allSatisfy({ $0 }) {
            // Uniformly oriented font: even-odd nesting depth decides.
            for i in loops.indices {
                let p = samplePoint(loops[i])
                let depth = loops.indices.filter { $0 != i && abs(areas[$0]) > abs(areas[i]) && pointInPolygon(p, loops[$0]) }.count
                isOuter[i] = depth % 2 == 0
            }
        }
        let outers = loops.indices.filter { isOuter[$0] }
        var holesOf: [Int: [Int]] = [:]
        var promoted: [Int] = []
        for i in loops.indices where !isOuter[i] {
            if let parent = containing(i, among: outers) {
                holesOf[parent, default: []].append(i)
            } else {
                promoted.append(i)
            }
        }
        func ccw(_ loop: [SIMD2<Double>]) -> [SIMD2<Double>] { signedArea(loop) < 0 ? loop.reversed() : loop }
        func cw(_ loop: [SIMD2<Double>]) -> [SIMD2<Double>] { signedArea(loop) > 0 ? loop.reversed() : loop }
        return (outers + promoted).map { o in
            GlyphPolygon(outer: ccw(loops[o]), holes: (holesOf[o] ?? []).map { cw(loops[$0]) })
        }
    }

    // MARK: Hole bridging + ear clipping

    @inline(__always)
    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }

    private static func segmentsProperlyIntersect(_ p1: SIMD2<Double>, _ p2: SIMD2<Double>, _ q1: SIMD2<Double>,
                                                  _ q2: SIMD2<Double>) -> Bool {
        let eps = 1e-12
        func same(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Bool { simd_distance_squared(a, b) < 1e-18 }
        if same(p1, q1) || same(p1, q2) || same(p2, q1) || same(p2, q2) { return false }
        let d1 = cross(q2 - q1, p1 - q1), d2 = cross(q2 - q1, p2 - q1)
        let d3 = cross(p2 - p1, q1 - p1), d4 = cross(p2 - p1, q2 - p1)
        if ((d1 > eps && d2 < -eps) || (d1 < -eps && d2 > eps)) && ((d3 > eps && d4 < -eps) || (d3 < -eps && d4 > eps)) {
            return true
        }
        // Collinear overlap counts as blocking.
        func onSegment(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Bool {
            abs(cross(b - a, p - a)) <= eps * max(1, simd_length_squared(b - a))
                && simd_dot(p - a, p - b) < 0
        }
        return onSegment(q1, q2, p1) || onSegment(q1, q2, p2) || onSegment(p1, p2, q1) || onSegment(p1, p2, q2)
    }

    /// Merge holes into the outer ring with zero-width bridges, returning a
    /// single CCW index ring over `points` (bridge vertices repeat by id).
    public static func bridgeHoles(_ polygon: GlyphPolygon) -> (points: [SIMD2<Double>], ring: [Int], loops: [[Int]]) {
        var points = polygon.outer
        var ring = Array(points.indices)
        var loops: [[Int]] = [ring]
        var holeRings: [[Int]] = []
        for hole in polygon.holes {
            let ids = Array(points.count..<(points.count + hole.count))
            points += hole
            holeRings.append(ids)
            loops.append(ids)
        }
        // Rightmost holes first (Eberly's ordering) keeps bridges short and visible.
        holeRings.sort { a, b in
            (a.map { points[$0].x }.max() ?? 0) > (b.map { points[$0].x }.max() ?? 0)
        }
        for (h, hole) in holeRings.enumerated() {
            let mLocal = hole.indices.max { points[hole[$0]].x < points[hole[$1]].x }!
            let m = hole[mLocal]
            let pm = points[m]
            let pending = holeRings[(h + 1)...]
            var best: Int?
            var bestDistance = Double.infinity
            for k in ring.indices {
                let v = ring[k]
                let pv = points[v]
                let d = simd_distance_squared(pv, pm)
                guard d < bestDistance else { continue }
                // Locally inside at v.
                let a = points[ring[(k + ring.count - 1) % ring.count]], b = points[ring[(k + 1) % ring.count]]
                let dir = pm - pv
                let convex = cross(pv - a, b - pv) > 0
                let inside = convex
                    ? cross(b - pv, dir) > 0 && cross(dir, a - pv) > 0
                    : !(cross(a - pv, dir) >= 0 && cross(dir, b - pv) >= 0)
                guard inside else { continue }
                var blocked = false
                for e in ring.indices {
                    if segmentsProperlyIntersect(pv, pm, points[ring[e]], points[ring[(e + 1) % ring.count]]) {
                        blocked = true
                        break
                    }
                }
                if !blocked {
                    for other in [hole] + Array(pending) where !blocked {
                        for e in other.indices where segmentsProperlyIntersect(pv, pm, points[other[e]],
                                                                                points[other[(e + 1) % other.count]]) {
                            blocked = true
                            break
                        }
                    }
                }
                if !blocked {
                    best = k
                    bestDistance = d
                }
            }
            guard let k = best else { continue }
            let rotated = Array(hole[mLocal...]) + Array(hole[..<mLocal])
            ring.insert(contentsOf: rotated + [m, ring[k]], at: k + 1)
        }
        return (points, ring, loops)
    }

    @inline(__always)
    private static func pointInTriangle(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>,
                                        _ c: SIMD2<Double>) -> Bool {
        let eps = -1e-12
        return cross(b - a, p - a) >= eps && cross(c - b, p - b) >= eps && cross(a - c, p - c) >= eps
    }

    /// Ear-clip a CCW ring of point ids. Returns CCW triangles.
    public static func earClip(points: [SIMD2<Double>], ring: [Int]) -> [Int] {
        var poly = ring
        var triangles: [Int] = []
        var guardCount = 0
        while poly.count > 3 && guardCount < 100_000 {
            guardCount += 1
            var clipped = false
            var bestFallback: (index: Int, value: Double)?
            for i in poly.indices {
                let ia = poly[(i + poly.count - 1) % poly.count], ib = poly[i], ic = poly[(i + 1) % poly.count]
                let a = points[ia], b = points[ib], c = points[ic]
                let turn = cross(b - a, c - b)
                if turn > (bestFallback?.value ?? -.infinity) { bestFallback = (i, turn) }
                guard turn > 1e-12 else { continue }
                var ear = true
                for j in poly.indices where j != i && j != (i + poly.count - 1) % poly.count && j != (i + 1) % poly.count {
                    let id = poly[j]
                    if id == ia || id == ib || id == ic { continue }
                    let p = points[id]
                    if simd_distance_squared(p, a) < 1e-18 || simd_distance_squared(p, b) < 1e-18
                        || simd_distance_squared(p, c) < 1e-18 { continue }
                    if pointInTriangle(p, a, b, c) {
                        ear = false
                        break
                    }
                }
                guard ear else { continue }
                if ia != ib && ib != ic && ia != ic { triangles += [ia, ib, ic] }
                poly.remove(at: i)
                clipped = true
                break
            }
            if !clipped {
                // Degenerate or numerically stuck ring: clip the most convex corner.
                guard let f = bestFallback else { break }
                let i = f.index
                let ia = poly[(i + poly.count - 1) % poly.count], ib = poly[i], ic = poly[(i + 1) % poly.count]
                if ia != ib && ib != ic && ia != ic { triangles += [ia, ib, ic] }
                poly.remove(at: i)
            }
        }
        if poly.count == 3, Set(poly).count == 3 { triangles += poly }
        return triangles
    }

    // MARK: Extrusion

    /// Extrude polygons-with-holes into a watertight solid: back face at
    /// z = 0, side walls, optional bevel ring and the front face at z = depth.
    public static func extrude(_ polygons: [GlyphPolygon], depth: Double, bevel: Double = 0) -> TriangleMesh {
        var positions: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        let bevelWidth = max(0, min(bevel, depth * 0.45))
        for polygon in polygons {
            let (points, ring, loops) = bridgeHoles(polygon)
            let tris = earClip(points: points, ring: ring)
            // Inset (bevel) positions: move each loop vertex along its inward miter.
            var inset = points
            if bevelWidth > 0 {
                for loop in loops {
                    for k in loop.indices {
                        let p = points[loop[k]]
                        let a = points[loop[(k + loop.count - 1) % loop.count]], b = points[loop[(k + 1) % loop.count]]
                        let e1 = simd_normalize(p - a), e2 = simd_normalize(b - p)
                        let n1 = SIMD2(-e1.y, e1.x), n2 = SIMD2(-e2.y, e2.x)
                        var miter = n1 + n2
                        let ml = simd_length(miter)
                        miter = ml > 1e-9 ? miter / ml : n1
                        let scale = min(bevelWidth / max(simd_dot(miter, n1), 0.35), bevelWidth * 2.5)
                        inset[loop[k]] = p + miter * scale
                    }
                }
            }
            let base = UInt32(positions.count)
            let n = UInt32(points.count)
            let wallTop = depth - bevelWidth
            // Rings: back (z = 0), wall top (z = depth − bevel), front (z = depth, inset).
            for p in points { positions.append(SIMD3(Float(p.x), Float(p.y), 0)) }
            for p in points { positions.append(SIMD3(Float(p.x), Float(p.y), Float(wallTop))) }
            if bevelWidth > 0 {
                for p in inset { positions.append(SIMD3(Float(p.x), Float(p.y), Float(depth))) }
            }
            let back = base, mid = base + n, front = bevelWidth > 0 ? base + 2 * n : base + n
            var t = 0
            while t + 2 < tris.count {
                let a = UInt32(tris[t]), b = UInt32(tris[t + 1]), c = UInt32(tris[t + 2])
                indices += [front + a, front + b, front + c]
                indices += [back + a, back + c, back + b]
                t += 3
            }
            for loop in loops {
                for k in loop.indices {
                    let p = UInt32(loop[k]), q = UInt32(loop[(k + 1) % loop.count])
                    indices += [back + p, back + q, mid + q, back + p, mid + q, mid + p]
                    if bevelWidth > 0 {
                        indices += [mid + p, mid + q, front + q, mid + p, front + q, front + p]
                    }
                }
            }
        }
        return TriangleMesh(positions: positions, indices: indices)
    }

    // MARK: Public builders

    /// Flat extruded text in millimetres: centred horizontally on x = 0,
    /// vertically on the cap-height midline (y = 0), z ∈ [0, depth].
    public static func makeMesh(_ spec: CurvedTextSpec) -> TriangleMesh {
        if let cached = TextGeometryCache.shared.mesh(spec) { return cached }
        let mesh = buildMesh(spec)
        TextGeometryCache.shared.store(mesh: mesh, for: spec)
        return mesh
    }

    static func buildMesh(_ spec: CurvedTextSpec) -> TriangleMesh {
        let outline = outline(text: spec.text, fontFamily: spec.fontFamily, fontStyle: spec.fontStyle,
                              trackingEm: spec.trackingEm)
        guard !outline.polygons.isEmpty else { return .empty }
        let s = spec.fontSizeMm / Double(referenceSize)
        let dx = -outline.width / 2, dy = -outline.capHeight / 2
        let scaled = outline.polygons.map { poly in
            GlyphPolygon(outer: poly.outer.map { ($0 + SIMD2(dx, dy)) * s },
                         holes: poly.holes.map { $0.map { ($0 + SIMD2(dx, dy)) * s } })
        }
        return extrude(scaled, depth: spec.extrusionDepthMm, bevel: spec.bevelMm)
    }

    /// Text advance width in mm.
    public static func advanceWidthMm(_ spec: CurvedTextSpec) -> Double {
        if let cached = TextGeometryCache.shared.width(spec) { return cached }
        let width = outline(text: spec.text, fontFamily: spec.fontFamily, fontStyle: spec.fontStyle,
                            trackingEm: spec.trackingEm).width * spec.fontSizeMm / Double(referenceSize)
        TextGeometryCache.shared.store(width: width, for: spec)
        return width
    }

    /// Auto arc span (deg) that keeps the glyph advance at the arc radius.
    public static func autoArcSpanDeg(_ spec: CurvedTextSpec, radiusMm: Double) -> Double {
        advanceWidthMm(spec) / max(radiusMm, 1e-3) * 180 / .pi
    }

    /// Wrap extruded text around the disc. `curveStrength` 0 places it flat
    /// on the tangent at `centerAngleDeg`; 1 bends every glyph onto the
    /// circle of `radiusMm` (cap-height midline on the circle).
    public static func bendOntoDiscArc(_ spec: CurvedTextSpec, radiusMm: Double, centerAngleDeg: Double,
                                       curveStrength: Double = 1) -> TriangleMesh {
        bendOntoDiscArc(makeMesh(spec), spec: spec, radiusMm: radiusMm, centerAngleDeg: centerAngleDeg,
                        curveStrength: curveStrength)
    }

    public static func bendOntoDiscArc(_ flat: TriangleMesh, spec: CurvedTextSpec, radiusMm: Double,
                                       centerAngleDeg: Double, curveStrength: Double = 1) -> TriangleMesh {
        bendMeshOntoDiscArc(flat, placement: DiscArcPlacement(
            radiusMm: radiusMm, centerAngleDeg: centerAngleDeg, curveStrength: curveStrength,
            flipForBottomArc: spec.flipForBottomArc,
            arcSpanDeg: spec.arcSpanDeg.map { min(340, max(20, $0)) }
        ))
    }
}

/// Thread-safe bounded cache of extruded text meshes and advance widths, so
/// hit-testing, guides and per-frame previews never re-tessellate glyphs.
final class TextGeometryCache: @unchecked Sendable {
    static let shared = TextGeometryCache()
    static let capacity = 48

    private let lock = NSLock()
    private var meshes: [CurvedTextSpec: TriangleMesh] = [:]
    private var meshOrder: [CurvedTextSpec] = []
    private var widths: [CurvedTextSpec: Double] = [:]
    private var widthOrder: [CurvedTextSpec] = []

    func mesh(_ spec: CurvedTextSpec) -> TriangleMesh? {
        lock.lock(); defer { lock.unlock() }
        return meshes[spec]
    }

    func width(_ spec: CurvedTextSpec) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return widths[spec]
    }

    func store(mesh: TriangleMesh, for spec: CurvedTextSpec) {
        lock.lock(); defer { lock.unlock() }
        if meshes.updateValue(mesh, forKey: spec) == nil { meshOrder.append(spec) }
        while meshOrder.count > Self.capacity { meshes.removeValue(forKey: meshOrder.removeFirst()) }
    }

    func store(width: Double, for spec: CurvedTextSpec) {
        lock.lock(); defer { lock.unlock() }
        if widths.updateValue(width, forKey: spec) == nil { widthOrder.append(spec) }
        while widthOrder.count > Self.capacity { widths.removeValue(forKey: widthOrder.removeFirst()) }
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        meshes.removeAll(keepingCapacity: true)
        meshOrder.removeAll(keepingCapacity: true)
        widths.removeAll(keepingCapacity: true)
        widthOrder.removeAll(keepingCapacity: true)
    }

    var counts: (meshes: Int, widths: Int) {
        lock.lock(); defer { lock.unlock() }
        return (meshes.count, widths.count)
    }
}
