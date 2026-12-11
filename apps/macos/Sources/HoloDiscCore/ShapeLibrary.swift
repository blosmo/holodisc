import Foundation
import simd

/// One-click parametric 3-D shapes of the Design dock (standard emblems + all five
/// Platonic solids). Every shape is a closed, normalised ([-1, 1]) `TriangleMesh` lying
/// in the local layer frame (+X reads left → right, +Y radially outward, +Z height).
public enum ParametricShape: String, Sendable, Codable, CaseIterable, Identifiable {
    case star, heart, crescent, saturn, crystal, torus, lightningBolt, sealRing
    case tetrahedron, cube, octahedron, dodecahedron, icosahedron

    public var id: String { rawValue }

    public var isPlatonicSolid: Bool {
        switch self {
        case .tetrahedron, .cube, .octahedron, .dodecahedron, .icosahedron: true
        default: false
        }
    }

    public static var standardShapes: [ParametricShape] {
        allCases.filter { !$0.isPlatonicSolid }
    }

    public static var platonicSolids: [ParametricShape] {
        allCases.filter(\.isPlatonicSolid)
    }

    public var label: String {
        switch self {
        case .star: "Star"
        case .heart: "Heart"
        case .crescent: "Crescent"
        case .saturn: "Saturn + Ring"
        case .crystal: "Crystal"
        case .torus: "Torus"
        case .lightningBolt: "Lightning Bolt"
        case .sealRing: "Seal Ring"
        case .tetrahedron: "Tetrahedron"
        case .cube: "Cube"
        case .octahedron: "Octahedron"
        case .dodecahedron: "Dodecahedron"
        case .icosahedron: "Icosahedron"
        }
    }

    /// SF Symbol shown in the shape picker.
    public var symbol: String {
        switch self {
        case .star: "star.fill"
        case .heart: "heart.fill"
        case .crescent: "moon.fill"
        case .saturn: "globe"
        case .crystal: "diamond.fill"
        case .torus: "circle.circle"
        case .lightningBolt: "bolt.fill"
        case .sealRing: "seal.fill"
        case .tetrahedron: "pyramid"
        case .cube: "cube"
        case .octahedron: "rhombus"
        case .dodecahedron: "pentagon"
        case .icosahedron: "hexagon"
        }
    }

    public var mesh: TriangleMesh {
        switch self {
        case .star: ProceduralMeshes.star()
        case .heart: ShapeLibrary.heart()
        case .crescent: ShapeLibrary.crescent()
        case .saturn: ShapeLibrary.saturn()
        case .crystal: ProceduralMeshes.crystal()
        case .torus: ProceduralMeshes.torus()
        case .lightningBolt: ShapeLibrary.lightningBolt()
        case .sealRing: ShapeLibrary.sealRing()
        case .tetrahedron: ShapeLibrary.tetrahedron()
        case .cube: ShapeLibrary.cube()
        case .octahedron: ShapeLibrary.octahedron()
        case .dodecahedron: ShapeLibrary.dodecahedron()
        case .icosahedron: ShapeLibrary.icosahedron()
        }
    }

    /// Lenient lookup for curator / template names ("Lightning Bolt", "bolt", "icosahedron"…).
    public static func named(_ raw: String) -> ParametricShape? {
        let key = raw.lowercased().filter(\.isLetter)
        if let exact = allCases.first(where: { $0.rawValue.lowercased() == key || $0.label.lowercased().filter(\.isLetter) == key }) {
            return exact
        }
        let aliases: [(String, ParametricShape)] = [
            ("bolt", .lightningBolt), ("lightning", .lightningBolt), ("moon", .crescent), ("planet", .saturn),
            ("saturn", .saturn), ("ring", .sealRing), ("seal", .sealRing), ("badge", .sealRing), ("gem", .crystal),
            ("diamond", .crystal), ("crystal", .crystal), ("donut", .torus), ("torus", .torus), ("heart", .heart),
            ("star", .star), ("tetra", .tetrahedron), ("pyramid", .tetrahedron), ("box", .cube), ("hexahedron", .cube),
            ("cube", .cube), ("octa", .octahedron), ("dodeca", .dodecahedron), ("icosa", .icosahedron),
        ]
        return aliases.first { key.contains($0.0) }?.1
    }
}

public enum ShapeLibrary {
    // MARK: Outlines

    /// Classic parametric heart (cusp at the top, point at the bottom).
    public static func heartOutline(samples: Int = 72) -> [SIMD2<Float>] {
        (0..<samples).map { i in
            let t = Float(i) / Float(samples) * 2 * .pi
            let x = 16 * pow(sin(t), 3)
            let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
            return SIMD2(x, y) / 16
        }
    }

    /// Crescent: unit circle minus an offset circle (opening to +X).
    public static func crescentOutline(samples: Int = 40, innerRadius: Float = 0.86, offset: Float = 0.46) -> [SIMD2<Float>] {
        // Intersection of |p| = 1 and |p − (offset, 0)| = innerRadius.
        let c = (1 + offset * offset - innerRadius * innerRadius) / (2 * offset)
        let theta1 = acos(min(1, max(-1, c)))
        let hit = SIMD2(cos(theta1), sin(theta1))
        let phi1 = atan2(hit.y, hit.x - offset)
        var out: [SIMD2<Float>] = []
        // Outer arc CCW through π.
        for i in 0...samples {
            let a = theta1 + (2 * .pi - 2 * theta1) * Float(i) / Float(samples)
            out.append(SIMD2(cos(a), sin(a)))
        }
        // Inner arc back (clockwise through π), skipping the shared endpoints.
        for i in 1..<samples {
            let a = (2 * .pi - phi1) - (2 * .pi - 2 * phi1) * Float(i) / Float(samples)
            out.append(SIMD2(offset + innerRadius * cos(a), innerRadius * sin(a)))
        }
        return out
    }

    public static func lightningBoltOutline() -> [SIMD2<Float>] {
        [SIMD2(0.18, 1.0), SIMD2(-0.52, -0.08), SIMD2(-0.06, -0.08), SIMD2(-0.30, -1.0),
         SIMD2(0.56, 0.20), SIMD2(0.08, 0.20), SIMD2(0.42, 1.0)]
    }

    // MARK: Shapes

    public static func heart(depth: Float = 0.32) -> TriangleMesh {
        extrude(heartOutline(), halfDepth: depth / 2).normalized()
    }

    public static func crescent(depth: Float = 0.3) -> TriangleMesh {
        // Rotate so the horns open upward-right like a classic moon glyph.
        let outline = crescentOutline().map { p -> SIMD2<Float> in
            let a: Float = .pi / 5
            return SIMD2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a))
        }
        return extrude(outline, halfDepth: depth / 2).normalized()
    }

    public static func lightningBolt(depth: Float = 0.3) -> TriangleMesh {
        extrude(lightningBoltOutline(), halfDepth: depth / 2).normalized()
    }

    // MARK: Platonic Solids

    /// Regular tetrahedron (apex toward +Z, flat-subdivided to 16 watertight triangles).
    public static func tetrahedron() -> TriangleMesh {
        let s89 = sqrt(Float(8.0 / 9.0))
        let s29 = sqrt(Float(2.0 / 9.0))
        let s23 = sqrt(Float(2.0 / 3.0))
        let verts: [SIMD3<Float>] = [
            SIMD3(0, 0, 1),
            SIMD3(s89, 0, -1.0 / 3.0),
            SIMD3(-s29, s23, -1.0 / 3.0),
            SIMD3(-s29, -s23, -1.0 / 3.0),
        ]
        let faces: [[Int]] = [
            [0, 1, 2],
            [0, 2, 3],
            [0, 3, 1],
            [1, 3, 2],
        ]
        return subdivideFlatWatertight(convexPolyhedron(vertices: verts, faces: faces)).normalized()
    }

    /// Regular hexahedron / cube (6 square faces → 12 watertight triangles).
    public static func cube() -> TriangleMesh {
        let verts: [SIMD3<Float>] = [
            SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(1, 1, -1), SIMD3(-1, 1, -1),
            SIMD3(-1, -1, 1), SIMD3(1, -1, 1), SIMD3(1, 1, 1), SIMD3(-1, 1, 1),
        ]
        let faces: [[Int]] = [
            [4, 5, 6, 7], // +Z
            [0, 3, 2, 1], // -Z
            [1, 2, 6, 5], // +X
            [0, 4, 7, 3], // -X
            [3, 7, 6, 2], // +Y
            [0, 1, 5, 4], // -Y
        ]
        return convexPolyhedron(vertices: verts, faces: faces).normalized()
    }

    /// Regular octahedron (apex toward +Z, flat-subdivided to 32 watertight triangles).
    public static func octahedron() -> TriangleMesh {
        let verts: [SIMD3<Float>] = [
            SIMD3(1, 0, 0), SIMD3(-1, 0, 0),
            SIMD3(0, 1, 0), SIMD3(0, -1, 0),
            SIMD3(0, 0, 1), SIMD3(0, 0, -1),
        ]
        let faces: [[Int]] = [
            [4, 0, 2], [4, 2, 1], [4, 1, 3], [4, 3, 0],
            [5, 2, 0], [5, 1, 2], [5, 3, 1], [5, 0, 3],
        ]
        return subdivideFlatWatertight(convexPolyhedron(vertices: verts, faces: faces)).normalized()
    }

    /// Regular dodecahedron (12 regular pentagonal faces → 36 watertight triangles),
    /// constructed as the exact dual of the icosahedron (20 face centroids, 12 vertex rings).
    public static func dodecahedron() -> TriangleMesh {
        let icoVerts = icosahedronVertices()
        let icoFaces = icosahedronFaces()
        // Each icosahedron face centroid is a vertex of the dual dodecahedron.
        let verts: [SIMD3<Float>] = icoFaces.map { face in
            (icoVerts[face[0]] + icoVerts[face[1]] + icoVerts[face[2]]) / 3.0
        }
        // Each icosahedron vertex defines one pentagonal face from its 5 incident triangles.
        var faces: [[Int]] = []
        faces.reserveCapacity(icoVerts.count)
        for (vIdx, nRaw) in icoVerts.enumerated() {
            let incident = icoFaces.indices.filter { icoFaces[$0].contains(vIdx) }
            let n = simd_normalize(nRaw)
            let ref = abs(n.z) < 0.9 ? SIMD3<Float>(0, 0, 1) : SIMD3<Float>(1, 0, 0)
            let u = simd_normalize(simd_cross(ref, n))
            let v = simd_cross(n, u)
            let ordered = incident.sorted { a, b in
                let pa = verts[a], pb = verts[b]
                return atan2(simd_dot(pa, v), simd_dot(pa, u)) < atan2(simd_dot(pb, v), simd_dot(pb, u))
            }
            faces.append(ordered)
        }
        return convexPolyhedron(vertices: verts, faces: faces).normalized()
    }

    /// Regular icosahedron (20 equilateral triangular faces → 20 watertight triangles).
    public static func icosahedron() -> TriangleMesh {
        convexPolyhedron(vertices: icosahedronVertices(), faces: icosahedronFaces()).normalized()
    }

    private static func icosahedronFaces() -> [[Int]] {
        [
            [0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
            [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
            [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
            [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
        ]
    }

    private static func icosahedronVertices() -> [SIMD3<Float>] {
        let phi: Float = (1 + sqrt(5)) * 0.5
        return [
            SIMD3(-1, phi, 0), SIMD3(1, phi, 0), SIMD3(-1, -phi, 0), SIMD3(1, -phi, 0),
            SIMD3(0, -1, phi), SIMD3(0, 1, phi), SIMD3(0, -1, -phi), SIMD3(0, 1, -phi),
            SIMD3(phi, 0, -1), SIMD3(phi, 0, 1), SIMD3(-phi, 0, -1), SIMD3(-phi, 0, 1),
        ]
    }

    /// Triangulates a convex polyhedron with shared vertices and guaranteed outward CCW winding.
    private static func convexPolyhedron(vertices: [SIMD3<Float>], faces: [[Int]]) -> TriangleMesh {
        var indices: [UInt32] = []
        for face in faces where face.count >= 3 {
            var ordered = face
            let centroid = ordered.reduce(SIMD3<Float>.zero) { $0 + vertices[$1] } / Float(ordered.count)
            let p0 = vertices[ordered[0]], p1 = vertices[ordered[1]], p2 = vertices[ordered[2]]
            if simd_dot(simd_cross(p1 - p0, p2 - p0), centroid) < 0 {
                ordered.reverse()
            }
            for k in 1..<(ordered.count - 1) {
                indices.append(UInt32(ordered[0]))
                indices.append(UInt32(ordered[k]))
                indices.append(UInt32(ordered[k + 1]))
            }
        }
        return TriangleMesh(positions: vertices, indices: indices)
    }

    /// Splits every triangle into 4 coplanar sub-triangles while keeping shared-edge watertight topology.
    private static func subdivideFlatWatertight(_ mesh: TriangleMesh) -> TriangleMesh {
        var positions = mesh.positions
        var midpointCache: [UInt64: UInt32] = [:]
        func midpoint(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = a < b ? (UInt64(a) << 32 | UInt64(b)) : (UInt64(b) << 32 | UInt64(a))
            if let existing = midpointCache[key] { return existing }
            let idx = UInt32(positions.count)
            positions.append((positions[Int(a)] + positions[Int(b)]) * 0.5)
            midpointCache[key] = idx
            return idx
        }
        var nextIndices: [UInt32] = []
        nextIndices.reserveCapacity(mesh.indices.count * 4)
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = mesh.indices[t], b = mesh.indices[t + 1], c = mesh.indices[t + 2]
            let ab = midpoint(a, b), bc = midpoint(b, c), ca = midpoint(c, a)
            nextIndices.append(contentsOf: [
                a, ab, ca,
                ab, b, bc,
                ca, bc, c,
                ab, bc, ca,
            ])
            t += 3
        }
        return TriangleMesh(positions: positions, indices: nextIndices)
    }

    /// Watertight rectangular prism in local layer coordinates (for diagnostic
    /// calibration spokes and reference hash ticks).
    public static func calibrationBar(halfWidth: Float, halfHeight: Float, halfDepth: Float = 0.05) -> TriangleMesh {
        let outline: [SIMD2<Float>] = [
            SIMD2(-halfWidth, -halfHeight),
            SIMD2(halfWidth, -halfHeight),
            SIMD2(halfWidth, halfHeight),
            SIMD2(-halfWidth, halfHeight),
        ]
        return extrude(outline, halfDepth: halfDepth)
    }

    /// Subdivided watertight quad-strip along X so `bendMeshOntoDiscArc` wraps it into
    /// a smooth circular ring without chordal sag.
    public static func calibrationArcSegment(halfWidth: Float, halfHeight: Float,
                                             halfDepth: Float = 0.05, segments: Int = 12) -> TriangleMesh {
        let n = max(2, segments)
        let strideCount = n + 1
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(strideCount * 4)
        let xs: [Float] = (0...n).map { -halfWidth + 2 * halfWidth * Float($0) / Float(n) }
        // Layout: front bottom (0), front top (1), back bottom (2), back top (3).
        for x in xs { positions.append(SIMD3(x, -halfHeight, halfDepth)) }
        for x in xs { positions.append(SIMD3(x, halfHeight, halfDepth)) }
        for x in xs { positions.append(SIMD3(x, -halfHeight, -halfDepth)) }
        for x in xs { positions.append(SIMD3(x, halfHeight, -halfDepth)) }

        let fb = 0, ft = strideCount, bb = 2 * strideCount, bt = 3 * strideCount
        var indices: [UInt32] = []
        indices.reserveCapacity((n * 8 + 4) * 3)
        @inline(__always) func v(_ base: Int, _ i: Int) -> UInt32 { UInt32(base + i) }

        for i in 0..<n {
            let j = i + 1
            // Front cap (+Z)
            indices += [v(fb, i), v(fb, j), v(ft, j), v(fb, i), v(ft, j), v(ft, i)]
            // Back cap (-Z)
            indices += [v(bb, i), v(bt, j), v(bb, j), v(bb, i), v(bt, i), v(bt, j)]
            // Top wall (+Y)
            indices += [v(ft, i), v(ft, j), v(bt, j), v(ft, i), v(bt, j), v(bt, i)]
            // Bottom wall (-Y)
            indices += [v(bb, i), v(bb, j), v(fb, j), v(bb, i), v(fb, j), v(fb, i)]
        }
        // Left cap (-X) and right cap (+X)
        indices += [v(bb, 0), v(fb, 0), v(ft, 0), v(bb, 0), v(ft, 0), v(bt, 0)]
        indices += [v(fb, n), v(bb, n), v(bt, n), v(fb, n), v(bt, n), v(ft, n)]
        return TriangleMesh(positions: positions, indices: indices)
    }

    /// Subdivided watertight pre-sheared radial bar in local disc-arc millimetres
    /// (designed for `scale: 1.0, curveAroundDisc: true, curveStrength: 1.0`).
    ///
    /// `bendMeshOntoDiscArc` maps `(x, y)` to `(r = R + y, θ = a₀ − x / R)`.
    /// On a physical disc needing positive CW shear trim `+S`, encoded marks drift
    /// clockwise by `Δθ_phys = −(Δr / rRef) · tan(S)`. Pre-shearing the local centerline
    /// to `x(y) = −R·Δα − y·tan(S)·(R / rRef)` leans the design tick counter-clockwise
    /// by `+(Δr / rRef) · tan(S)` so it stands dead-straight radial when burned onto a
    /// spindle whose true CW warp equals `+S`.
    public static func calibrationVernierTick(
        shearDeg: Double,
        radiusMm: Double = BluRaySpiralGeometry.calibrationRefRadiusMm,
        radialHalfSpanMm: Double = 5.5,
        halfWidthMm: Double = 0.55,
        angularOffsetDeg: Double = 0,
        halfDepthMm: Double = 0.25,
        segments: Int = 12
    ) -> TriangleMesh {
        let n = max(2, segments)
        let rRef = BluRaySpiralGeometry.calibrationRefRadiusMm
        let slope = tan(shearDeg * .pi / 180.0) * (radiusMm / rRef)
        let xBase = -radiusMm * (angularOffsetDeg * .pi / 180.0)
        let halfW = max(0.05, halfWidthMm)
        let halfH = max(0.25, radialHalfSpanMm)
        let dz = Float(max(0.02, halfDepthMm))

        let strideCount = n + 1
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(strideCount * 4)

        var rightXY: [SIMD2<Float>] = []
        var leftXY: [SIMD2<Float>] = []
        rightXY.reserveCapacity(strideCount)
        leftXY.reserveCapacity(strideCount)
        for i in 0...n {
            let t = Double(i) / Double(n)
            let y = -halfH + 2.0 * halfH * t
            let xc = xBase - y * slope
            rightXY.append(SIMD2(Float(xc + halfW), Float(y)))
            leftXY.append(SIMD2(Float(xc - halfW), Float(y)))
        }

        // Layout: front right (0), front left (1), back right (2), back left (3).
        for p in rightXY { positions.append(SIMD3(p.x, p.y, dz)) }
        for p in leftXY { positions.append(SIMD3(p.x, p.y, dz)) }
        for p in rightXY { positions.append(SIMD3(p.x, p.y, -dz)) }
        for p in leftXY { positions.append(SIMD3(p.x, p.y, -dz)) }

        let fr = 0, fl = strideCount, br = 2 * strideCount, bl = 3 * strideCount
        var indices: [UInt32] = []
        indices.reserveCapacity((n * 8 + 4) * 3)
        @inline(__always) func v(_ base: Int, _ i: Int) -> UInt32 { UInt32(base + i) }

        for i in 0..<n {
            let j = i + 1
            // Front cap (+Z)
            indices += [v(fl, i), v(fr, i), v(fr, j), v(fl, i), v(fr, j), v(fl, j)]
            // Back cap (-Z)
            indices += [v(bl, i), v(br, j), v(br, i), v(bl, i), v(bl, j), v(br, j)]
            // Right side wall
            indices += [v(br, i), v(br, j), v(fr, j), v(br, i), v(fr, j), v(fr, i)]
            // Left side wall
            indices += [v(bl, i), v(fl, j), v(bl, j), v(bl, i), v(fl, i), v(fl, j)]
        }
        // Bottom cap (-Y) and top cap (+Y)
        indices += [v(bl, 0), v(br, 0), v(fr, 0), v(bl, 0), v(fr, 0), v(fl, 0)]
        indices += [v(fl, n), v(fr, n), v(br, n), v(fl, n), v(br, n), v(bl, n)]

        return TriangleMesh(positions: positions, indices: indices)
    }

    /// Merges multiple pre-sheared Vernier ticks at `angularOffsetsDeg` into one watertight sector mesh.
    public static func calibrationVernierSectorMesh(
        shearDeg: Double,
        radiusMm: Double = BluRaySpiralGeometry.calibrationRefRadiusMm,
        radialHalfSpanMm: Double = 5.5,
        halfWidthMm: Double = 0.55,
        angularOffsetsDeg: [Double] = [-15.0, 15.0],
        halfDepthMm: Double = 0.25,
        segments: Int = 12
    ) -> TriangleMesh {
        var combined = TriangleMesh()
        for offset in angularOffsetsDeg {
            combined.append(calibrationVernierTick(
                shearDeg: shearDeg,
                radiusMm: radiusMm,
                radialHalfSpanMm: radialHalfSpanMm,
                halfWidthMm: halfWidthMm,
                angularOffsetDeg: offset,
                halfDepthMm: halfDepthMm,
                segments: segments
            ))
        }
        return combined
    }

    /// Scalloped badge ring (annulus with a 16-lobe outer edge).
    public static func sealRing(lobes: Int = 16, samples: Int = 128, inner: Float = 0.6, depth: Float = 0.24) -> TriangleMesh {
        let outer = (0..<samples).map { i -> SIMD2<Float> in
            let a = Float(i) / Float(samples) * 2 * .pi
            let r: Float = 0.92 + 0.08 * cos(Float(lobes) * a)
            return SIMD2(r * cos(a), r * sin(a))
        }
        let hole = (0..<samples).map { i -> SIMD2<Float> in
            let a = Float(i) / Float(samples) * 2 * .pi
            return SIMD2(inner * cos(a), inner * sin(a))
        }
        return extrudeAnnulus(outer: outer, inner: hole, halfDepth: depth / 2).normalized()
    }

    /// Bold 3D open-frame cube (12 square-section struts, thickness ~0.22 in [-1, 1])
    /// enclosing a floating faceted 3D octahedron-star crystal core (~0.54 radius).
    /// Front struts occlude the inner crystal while rear struts sit deeper in Z so
    /// 3D yaw+pitch rotation creates immediate, unmistakable parallax and depth.
    public static func hologramCubeAndCrystal(strutHalfThickness: Float = 0.11,
                                              coreOuterRadius: Float = 0.56,
                                              coreInnerRadius: Float = 0.36,
                                              coreApexY: Float = 0.60) -> TriangleMesh {
        func closedBox(min lo: SIMD3<Float>, max hi: SIMD3<Float>) -> TriangleMesh {
            let pos: [SIMD3<Float>] = [
                SIMD3(lo.x, lo.y, lo.z), // 0
                SIMD3(hi.x, lo.y, lo.z), // 1
                SIMD3(hi.x, hi.y, lo.z), // 2
                SIMD3(lo.x, hi.y, lo.z), // 3
                SIMD3(lo.x, lo.y, hi.z), // 4
                SIMD3(hi.x, lo.y, hi.z), // 5
                SIMD3(hi.x, hi.y, hi.z), // 6
                SIMD3(lo.x, hi.y, hi.z), // 7
            ]
            let idx: [UInt32] = [
                // +Z front
                4, 5, 6, 4, 6, 7,
                // -Z back
                0, 3, 2, 0, 2, 1,
                // +X right
                1, 2, 6, 1, 6, 5,
                // -X left
                0, 4, 7, 0, 7, 3,
                // +Y top
                3, 7, 6, 3, 6, 2,
                // -Y bottom
                0, 1, 5, 0, 5, 4,
            ]
            return TriangleMesh(positions: pos, indices: idx)
        }

        let outer: Float = 1.0
        let t = min(0.25, max(0.04, strutHalfThickness))
        let inner = outer - 2 * t
        var mesh = TriangleMesh()

        // 4 full-span X-axis struts (top/bottom × front/back).
        for sy: Float in [-1, 1] {
            let y0 = sy > 0 ? inner : -outer
            let y1 = sy > 0 ? outer : -inner
            for sz: Float in [-1, 1] {
                let z0 = sz > 0 ? inner : -outer
                let z1 = sz > 0 ? outer : -inner
                mesh.append(closedBox(min: SIMD3(-outer, y0, z0), max: SIMD3(outer, y1, z1)))
            }
        }
        // 4 interior Y-axis struts meeting the X-struts cleanly without face overlap.
        for sx: Float in [-1, 1] {
            let x0 = sx > 0 ? inner : -outer
            let x1 = sx > 0 ? outer : -inner
            for sz: Float in [-1, 1] {
                let z0 = sz > 0 ? inner : -outer
                let z1 = sz > 0 ? outer : -inner
                mesh.append(closedBox(min: SIMD3(x0, -inner, z0), max: SIMD3(x1, inner, z1)))
            }
        }
        // 4 interior Z-axis struts meeting the X-struts cleanly without face overlap.
        for sx: Float in [-1, 1] {
            let x0 = sx > 0 ? inner : -outer
            let x1 = sx > 0 ? outer : -inner
            for sy: Float in [-1, 1] {
                let y0 = sy > 0 ? inner : -outer
                let y1 = sy > 0 ? outer : -inner
                mesh.append(closedBox(min: SIMD3(x0, y0, -inner), max: SIMD3(x1, y1, inner)))
            }
        }

        // Floating faceted 3D octahedron-star crystal core centered inside the cube.
        let facets = 8
        var corePos: [SIMD3<Float>] = [SIMD3(0, coreApexY, 0), SIMD3(0, -coreApexY, 0)]
        for k in 0..<facets {
            let a = Float(k) * (2 * .pi / Float(facets))
            let r = (k % 2 == 0) ? coreOuterRadius : coreInnerRadius
            // CCW around +Y when viewed from above so (0, curr, next) faces outward.
            corePos.append(SIMD3(r * cos(a), 0, -r * sin(a)))
        }
        var coreIdx: [UInt32] = []
        coreIdx.reserveCapacity(facets * 6)
        for k in 0..<facets {
            let curr = UInt32(2 + k)
            let next = UInt32(2 + (k + 1) % facets)
            coreIdx += [0, curr, next]
            coreIdx += [1, next, curr]
        }
        mesh.append(TriangleMesh(positions: corePos, indices: coreIdx))
        mesh.recalculateNormals()
        return mesh.normalized()
    }

    /// Razor-sharp `z = 0` ground reticle ring anchor (thin circular ring with
    /// 4 subtle cardinal ticks) used as a `0.00 mm` optical blur reference on the
    /// disc surface beneath floating stereo 3D geometry.
    public static func stereoDepthReticle(samples: Int = 96,
                                          innerRadius: Float = 0.935,
                                          outerRadius: Float = 1.0,
                                          halfDepth: Float = 0.002) -> TriangleMesh {
        let outer = (0..<samples).map { i -> SIMD2<Float> in
            let a = Float(i) / Float(samples) * 2 * .pi
            return SIMD2(outerRadius * cos(a), outerRadius * sin(a))
        }
        let inner = (0..<samples).map { i -> SIMD2<Float> in
            let a = Float(i) / Float(samples) * 2 * .pi
            return SIMD2(innerRadius * cos(a), innerRadius * sin(a))
        }
        var mesh = extrudeAnnulus(outer: outer, inner: inner, halfDepth: halfDepth)
        // Four crisp inward cardinal reference ticks at 12, 3, 6, 9 o'clock.
        let tickLen: Float = 0.12
        let tickHalfW: Float = 0.022
        let tickInner = innerRadius - tickLen
        let tickOuter = innerRadius + 0.015
        for k in 0..<4 {
            let angle = Float(k) * (.pi / 2)
            let c = cos(angle), s = sin(angle)
            let nx = -s * tickHalfW, ny = c * tickHalfW
            let poly: [SIMD2<Float>] = [
                SIMD2(c * tickInner - nx, s * tickInner - ny),
                SIMD2(c * tickOuter - nx, s * tickOuter - ny),
                SIMD2(c * tickOuter + nx, s * tickOuter + ny),
                SIMD2(c * tickInner + nx, s * tickInner + ny),
            ]
            mesh.append(extrude(poly, halfDepth: halfDepth))
        }
        mesh.recalculateNormals()
        return mesh
    }

    /// Planet sphere with a tilted flat ring.
    public static func saturn(rings: Int = 14, segments: Int = 28) -> TriangleMesh {
        var planet = uvSphere(radius: 0.55, rings: rings, segments: segments)
        let ringOuter = (0..<64).map { i -> SIMD2<Float> in
            let a = Float(i) / 64 * 2 * .pi
            return SIMD2(cos(a), sin(a))
        }
        let ringInner = ringOuter.map { $0 * 0.7 }
        let ring = extrudeAnnulus(outer: ringOuter, inner: ringInner, halfDepth: 0.025)
            .transformed(simd_float4x4.rotationX(-0.45) * simd_float4x4.rotationZ(0.35))
        planet.append(ring)
        planet.recalculateNormals()
        return planet.normalized()
    }

    public static func uvSphere(radius: Float, rings: Int, segments: Int) -> TriangleMesh {
        var pos: [SIMD3<Float>] = [SIMD3(0, 0, radius)]
        for r in 1..<rings {
            let phi = Float(r) / Float(rings) * .pi
            for s in 0..<segments {
                let theta = Float(s) / Float(segments) * 2 * .pi
                pos.append(SIMD3(radius * sin(phi) * cos(theta), radius * sin(phi) * sin(theta), radius * cos(phi)))
            }
        }
        pos.append(SIMD3(0, 0, -radius))
        let south = UInt32(pos.count - 1)
        var idx: [UInt32] = []
        func v(_ r: Int, _ s: Int) -> UInt32 { UInt32(1 + (r - 1) * segments + (s % segments)) }
        for s in 0..<segments { idx += [0, v(1, s), v(1, s + 1)] }
        for r in 1..<(rings - 1) {
            for s in 0..<segments {
                let a = v(r, s), b = v(r + 1, s), c = v(r + 1, s + 1), d = v(r, s + 1)
                idx += [a, b, c, a, c, d]
            }
        }
        for s in 0..<segments { idx += [south, v(rings - 1, s + 1), v(rings - 1, s)] }
        return TriangleMesh(positions: pos, indices: idx)
    }

    // MARK: Extrusion

    /// Closed prism from a simple polygon (either winding), front cap at +Z.
    public static func extrude(_ outline: [SIMD2<Float>], halfDepth: Float) -> TriangleMesh {
        var poly = outline
        if signedArea(poly) < 0 { poly.reverse() }
        let n = poly.count
        var pos: [SIMD3<Float>] = poly.map { SIMD3($0.x, $0.y, halfDepth) }
        pos += poly.map { SIMD3($0.x, $0.y, -halfDepth) }
        var idx: [UInt32] = []
        for tri in earClip(poly) {
            idx += [UInt32(tri.0), UInt32(tri.1), UInt32(tri.2)]
            idx += [UInt32(n + tri.0), UInt32(n + tri.2), UInt32(n + tri.1)]
        }
        for i in 0..<n {
            let j = (i + 1) % n
            let fi = UInt32(i), fj = UInt32(j), bi = UInt32(n + i), bj = UInt32(n + j)
            idx += [bi, bj, fj, bi, fj, fi]
        }
        return TriangleMesh(positions: pos, indices: idx)
    }

    /// Closed ring solid between an outer and an inner loop (same sample count).
    public static func extrudeAnnulus(outer: [SIMD2<Float>], inner: [SIMD2<Float>], halfDepth: Float) -> TriangleMesh {
        let n = outer.count
        precondition(inner.count == n)
        var o = outer, h = inner
        if signedArea(o) < 0 { o.reverse(); h.reverse() }
        // Layout: front outer, front inner, back outer, back inner.
        var pos: [SIMD3<Float>] = o.map { SIMD3($0.x, $0.y, halfDepth) } + h.map { SIMD3($0.x, $0.y, halfDepth) }
        pos += o.map { SIMD3($0.x, $0.y, -halfDepth) } + h.map { SIMD3($0.x, $0.y, -halfDepth) }
        let fo = 0, fi = n, bo = 2 * n, bi = 3 * n
        var idx: [UInt32] = []
        for i in 0..<n {
            let j = (i + 1) % n
            func q(_ base: Int, _ k: Int) -> UInt32 { UInt32(base + k) }
            // Front face (+Z).
            idx += [q(fo, i), q(fo, j), q(fi, j), q(fo, i), q(fi, j), q(fi, i)]
            // Back face (−Z).
            idx += [q(bo, i), q(bi, j), q(bo, j), q(bo, i), q(bi, i), q(bi, j)]
            // Outer wall (outward).
            idx += [q(bo, i), q(bo, j), q(fo, j), q(bo, i), q(fo, j), q(fo, i)]
            // Inner wall (toward the centre).
            idx += [q(bi, i), q(fi, j), q(bi, j), q(bi, i), q(fi, i), q(fi, j)]
        }
        return TriangleMesh(positions: pos, indices: idx)
    }

    static func signedArea(_ p: [SIMD2<Float>]) -> Float {
        var a: Float = 0
        for i in p.indices {
            let j = (i + 1) % p.count
            a += p[i].x * p[j].y - p[j].x * p[i].y
        }
        return a / 2
    }

    /// Ear-clipping triangulation of a CCW simple polygon.
    static func earClip(_ poly: [SIMD2<Float>]) -> [(Int, Int, Int)] {
        var remaining = Array(poly.indices)
        var out: [(Int, Int, Int)] = []
        func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        func inside(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
            cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0
        }
        var guardCount = 0
        while remaining.count > 3 && guardCount < poly.count * poly.count {
            guardCount += 1
            var clipped = false
            for k in remaining.indices {
                let ia = remaining[(k + remaining.count - 1) % remaining.count]
                let ib = remaining[k]
                let ic = remaining[(k + 1) % remaining.count]
                let a = poly[ia], b = poly[ib], c = poly[ic]
                guard cross(a, b, c) > 1e-9 else { continue }
                let blocked = remaining.contains { i in
                    i != ia && i != ib && i != ic && inside(poly[i], a, b, c)
                }
                if blocked { continue }
                out.append((ia, ib, ic))
                remaining.remove(at: k)
                clipped = true
                break
            }
            if !clipped {
                // Degenerate remainder: fan it so the cap stays closed.
                break
            }
        }
        if remaining.count >= 3 {
            for k in 1..<(remaining.count - 1) { out.append((remaining[0], remaining[k], remaining[k + 1])) }
        }
        return out
    }
}
