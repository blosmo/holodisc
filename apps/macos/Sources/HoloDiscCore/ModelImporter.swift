import Foundation
import ModelIO
import simd

public enum ModelImportError: Error, LocalizedError, Equatable {
    case unsupportedExtension(String)
    case noGeometry(String)
    case parse(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext): "Unsupported 3D model type “.\(ext)”."
        case .noGeometry(let name): "“\(name)” contains no triangle geometry."
        case .parse(let message): message
        }
    }
}

/// Drag-and-drop 3-D model loader. ModelIO (`MDLAsset`) handles USD/USDZ,
/// OBJ, STL, PLY, Alembic and COLLADA; pure-Swift OBJ and ASCII/binary STL
/// parsers back it up so the common mesh formats always import. Every mesh
/// is normalised to the [-1, 1] cube.
public enum ModelImporter {
    public static let supportedExtensions: Set<String> = ["usdz", "usd", "usda", "usdc", "obj", "stl", "ply", "splat", "dae", "abc"]

    public static func canImport(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public static func load(_ url: URL) throws -> TriangleMesh {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else { throw ModelImportError.unsupportedExtension(ext) }
        if ext == "splat" || (ext == "ply" && GaussianSplatImporter.isGaussianSplatFile(url)) {
            return try GaussianSplatImporter.load(url)
        }
        var modelIOError: Error?
        if MDLAsset.canImportFileExtension(ext) {
            do {
                let mesh = try loadWithModelIO(url)
                if !mesh.isEmpty { return mesh.normalized() }
            } catch {
                modelIOError = error
            }
        }
        switch ext {
        case "obj":
            return try parseOBJ(String(contentsOf: url, encoding: .utf8)).normalized()
        case "stl":
            return try parseSTL(Data(contentsOf: url)).normalized()
        default:
            throw modelIOError ?? ModelImportError.noGeometry(url.lastPathComponent)
        }
    }

    /// Flatten every `MDLMesh` in the asset (with its global transform) into
    /// one indexed triangle list.
    public static func loadWithModelIO(_ url: URL) throws -> TriangleMesh {
        let descriptor = MDLVertexDescriptor()
        descriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0,
                                                      bufferIndex: 0)
        descriptor.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.stride)
        let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil)
        var out = TriangleMesh()
        let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        for mesh in meshes {
            mesh.vertexDescriptor = descriptor
            guard let attribute = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3)
            else { continue }
            let count = mesh.vertexCount
            var positions = [SIMD3<Float>](repeating: .zero, count: count)
            let base = attribute.dataStart
            for i in 0..<count {
                let p = base.advanced(by: i * attribute.stride).assumingMemoryBound(to: Float.self)
                positions[i] = SIMD3(p[0], p[1], p[2])
            }
            let global = MDLTransform.globalTransform(with: mesh, atTime: 0)
            if global != matrix_identity_float4x4 {
                positions = positions.map { p in
                    let v = global * SIMD4(p, 1)
                    return SIMD3(v.x, v.y, v.z)
                }
            }
            var indices: [UInt32] = []
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                let triangulated: MDLSubmesh
                if submesh.geometryType == .triangles {
                    triangulated = submesh
                } else if let converted = MDLSubmesh(mdlSubmesh: submesh, indexType: .uInt32, geometryType: .triangles) {
                    triangulated = converted
                } else {
                    continue
                }
                let buffer = triangulated.indexBuffer.map()
                let n = triangulated.indexCount
                switch triangulated.indexType {
                case .uInt8:
                    let p = buffer.bytes.assumingMemoryBound(to: UInt8.self)
                    for i in 0..<n { indices.append(UInt32(p[i])) }
                case .uInt16:
                    let p = buffer.bytes.assumingMemoryBound(to: UInt16.self)
                    for i in 0..<n { indices.append(UInt32(p[i])) }
                default:
                    let p = buffer.bytes.assumingMemoryBound(to: UInt32.self)
                    for i in 0..<n { indices.append(p[i]) }
                }
            }
            indices = indices.count % 3 == 0 ? indices : Array(indices.prefix(indices.count / 3 * 3))
            guard indices.allSatisfy({ Int($0) < count }) else { continue }
            out.append(TriangleMesh(positions: positions, indices: indices))
        }
        guard !out.isEmpty else { throw ModelImportError.noGeometry(url.lastPathComponent) }
        out.recalculateNormals()
        return out
    }

    /// Wavefront OBJ `v` / `f` records (triangles, quads, n-gons, v/vt/vn,
    /// negative indices).
    public static func parseOBJ(_ text: String) throws -> TriangleMesh {
        var verts: [SIMD3<Float>] = []
        var idx: [UInt32] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            if head == "v" {
                guard parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]),
                      x.isFinite, y.isFinite, z.isFinite else {
                    throw ModelImportError.parse("Invalid OBJ vertex: \(raw)")
                }
                verts.append(SIMD3(x, y, z))
            } else if head == "f" {
                let count = verts.count
                let face = try parts.dropFirst().map { token -> UInt32 in
                    guard let v = Int(token.split(separator: "/", omittingEmptySubsequences: false).first ?? ""), v != 0
                    else { throw ModelImportError.parse("Invalid OBJ face: \(raw)") }
                    let i = v < 0 ? count + v : v - 1
                    guard i >= 0 && i < count else { throw ModelImportError.parse("OBJ face index out of range: \(raw)") }
                    return UInt32(i)
                }
                if face.count >= 3 {
                    for k in 1..<(face.count - 1) { idx += [face[0], face[k], face[k + 1]] }
                }
            }
        }
        guard !verts.isEmpty, !idx.isEmpty else { throw ModelImportError.parse("OBJ has no faces") }
        return TriangleMesh(positions: verts, indices: idx)
    }

    /// ASCII or binary STL (binary detected by the 84 + 50·n size rule).
    public static func parseSTL(_ data: Data) throws -> TriangleMesh {
        let bytes = [UInt8](data)
        if bytes.count >= 84 {
            let n = Int(UInt32(bytes[80]) | UInt32(bytes[81]) << 8 | UInt32(bytes[82]) << 16 | UInt32(bytes[83]) << 24)
            let (facetBytes, mulOF) = n.multipliedReportingOverflow(by: 50)
            let (totalBytes, addOF) = facetBytes.addingReportingOverflow(84)
            if !mulOF, !addOF, n <= 10_000_000, totalBytes == bytes.count {
                var positions: [SIMD3<Float>] = []
                positions.reserveCapacity(n * 3)
                func float(_ o: Int) -> Float {
                    Float(bitPattern: UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16
                        | UInt32(bytes[o + 3]) << 24)
                }
                for t in 0..<n {
                    let o = 84 + t * 50 + 12
                    for v in 0..<3 {
                        let b = o + v * 12
                        let x = float(b), y = float(b + 4), z = float(b + 8)
                        guard x.isFinite, y.isFinite, z.isFinite else {
                            throw ModelImportError.parse("STL contains non-finite vertex coordinates")
                        }
                        positions.append(SIMD3(x, y, z))
                    }
                }
                guard !positions.isEmpty else { throw ModelImportError.parse("STL has no facets") }
                return TriangleMesh(positions: positions, indices: (0..<UInt32(positions.count)).map { $0 }).welded()
            }
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw ModelImportError.parse("STL is neither binary nor ASCII")
        }
        var positions: [SIMD3<Float>] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 4, parts[0] == "vertex", let x = Float(parts[1]), let y = Float(parts[2]),
               let z = Float(parts[3]), x.isFinite, y.isFinite, z.isFinite {
                positions.append(SIMD3(x, y, z))
            }
        }
        positions = Array(positions.prefix(positions.count / 3 * 3))
        guard !positions.isEmpty else { throw ModelImportError.parse("STL has no facets") }
        return TriangleMesh(positions: positions, indices: (0..<UInt32(positions.count)).map { $0 }).welded()
    }
}
