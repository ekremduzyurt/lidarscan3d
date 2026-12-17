import Foundation
import simd

enum ExportFormat: String, CaseIterable, Identifiable {
    case ply, obj, stl
    var id: String { rawValue }
}

enum MeshExporter {
    /// Çıktı: milimetre, Z-yukarı. PLY ve OBJ renkli, STL renksiz.
    static func export(mesh: MergedMesh, format: ExportFormat) throws -> URL {
        guard !mesh.triangles.isEmpty else {
            throw NSError(domain: "Export", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Önce bir tarama yapın."])
        }
        let v = mesh.vertices.map { SIMD3<Float>($0.x, -$0.z, $0.y) * 1000 }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scan_\(Int(Date().timeIntervalSince1970)).\(format.rawValue)")
        switch format {
        case .stl: try stl(v, mesh.triangles).write(to: url)
        case .obj: try obj(v, mesh.colors, mesh.triangles).write(to: url, atomically: true, encoding: .utf8)
        case .ply: try ply(v, mesh.colors, mesh.triangles).write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    private static func obj(_ v: [SIMD3<Float>], _ c: [SIMD3<UInt8>], _ t: [SIMD3<UInt32>]) -> String {
        var s = "# LiDARScan3D (mm, Z-up, vertex colors)\n"
        for i in 0..<v.count {
            s += "v \(v[i].x) \(v[i].y) \(v[i].z) \(Float(c[i].x) / 255) \(Float(c[i].y) / 255) \(Float(c[i].z) / 255)\n"
        }
        for f in t { s += "f \(f.x + 1) \(f.y + 1) \(f.z + 1)\n" }
        return s
    }

    private static func ply(_ v: [SIMD3<Float>], _ c: [SIMD3<UInt8>], _ t: [SIMD3<UInt32>]) -> String {
        var s = "ply\nformat ascii 1.0\nelement vertex \(v.count)\n"
        s += "property float x\nproperty float y\nproperty float z\n"
        s += "property uchar red\nproperty uchar green\nproperty uchar blue\n"
        s += "element face \(t.count)\nproperty list uchar int vertex_indices\nend_header\n"
        for i in 0..<v.count { s += "\(v[i].x) \(v[i].y) \(v[i].z) \(c[i].x) \(c[i].y) \(c[i].z)\n" }
        for f in t { s += "3 \(f.x) \(f.y) \(f.z)\n" }
        return s
    }

    private static func stl(_ v: [SIMD3<Float>], _ t: [SIMD3<UInt32>]) -> Data {
        var d = Data(count: 80)
        var n = UInt32(t.count)
        d.append(Data(bytes: &n, count: 4))
        func put(_ f: Float) { var x = f; d.append(Data(bytes: &x, count: 4)) }
        for f in t {
            let a = v[Int(f.x)], b = v[Int(f.y)], c = v[Int(f.z)]
            var nrm = simd_normalize(simd_cross(b - a, c - a))
            if nrm.x.isNaN { nrm = SIMD3<Float>(0, 0, 1) }
            for p in [nrm, a, b, c] { put(p.x); put(p.y); put(p.z) }
            d.append(contentsOf: [0, 0])
        }
        return d
    }
}
