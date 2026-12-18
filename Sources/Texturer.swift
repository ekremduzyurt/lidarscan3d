import UIKit
import simd

struct KeyFrame {
    var jpeg: Data
    var view: simd_float4x4
    var pos: SIMD3<Float>
    var fwd: SIMD3<Float>
    var fx: Float, fy: Float, cx: Float, cy: Float
    var w: Float, h: Float
    var depth: [Float]
    var dw: Int, dh: Int
}

/// Her üçgen için seçilen kare ve doku koordinatı (diske yazılan sade biçim).
struct TexSource {
    var triKF: [Int16]
    var triUV: [SIMD2<Float>]
    var images: [Data]
}

extension TexSource {
    func encoded() -> Data {
        var d = Data()
        var nt = UInt32(triKF.count)
        d.append(Data(bytes: &nt, count: 4))
        triKF.withUnsafeBytes { d.append(contentsOf: $0) }
        var q = [UInt16](); q.reserveCapacity(triUV.count * 2)
        for u in triUV {
            q.append(UInt16(max(0, min(1, u.x)) * 65535))
            q.append(UInt16(max(0, min(1, u.y)) * 65535))
        }
        q.withUnsafeBytes { d.append(contentsOf: $0) }
        if let z = try? (d as NSData).compressed(using: .lzfse) { return z as Data }
        return d
    }

    static func decode(_ data: Data, images: [Data]) -> TexSource? {
        var raw = data
        if let u = try? (data as NSData).decompressed(using: .lzfse) { raw = u as Data }
        guard raw.count >= 4 else { return nil }
        let total = raw.count
        return raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> TexSource? in
            let nt = Int(p.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            guard total >= 4 + nt * 2 + nt * 12 else { return nil }
            var kf = [Int16](); kf.reserveCapacity(nt)
            for i in 0..<nt { kf.append(p.loadUnaligned(fromByteOffset: 4 + i * 2, as: Int16.self)) }
            let base = 4 + nt * 2
            var uv = [SIMD2<Float>](); uv.reserveCapacity(nt * 3)
            for i in 0..<(nt * 3) {
                let a = p.loadUnaligned(fromByteOffset: base + i * 4, as: UInt16.self)
                let b = p.loadUnaligned(fromByteOffset: base + i * 4 + 2, as: UInt16.self)
                uv.append(SIMD2<Float>(Float(a) / 65535, Float(b) / 65535))
            }
            return TexSource(triKF: kf, triUV: uv, images: images)
        }
    }
}

enum Texturer {
    @inline(__always)
    static func proj(_ kf: KeyFrame, _ p: SIMD3<Float>) -> (Float, Float, Float)? {
        let q = kf.view * SIMD4<Float>(p.x, p.y, p.z, 1)
        let z = q.z
        if z > -0.05 { return nil }
        let px = kf.fx * q.x / (-z) + kf.cx
        let py = kf.fy * q.y / z + kf.cy
        if px < 6 || py < 6 || px > kf.w - 6 || py > kf.h - 6 { return nil }
        return (px, py, -z)
    }

    @inline(__always)
    static func visible(_ kf: KeyFrame, _ px: Float, _ py: Float, _ z: Float, tol: Float) -> Bool {
        if kf.depth.isEmpty { return true }
        let dx = min(kf.dw - 1, max(0, Int(px / kf.w * Float(kf.dw))))
        let dy = min(kf.dh - 1, max(0, Int(py / kf.h * Float(kf.dh))))
        let d = kf.depth[dy * kf.dw + dx]
        if d <= 0 { return true }
        return abs(d - z) < (0.15 + 0.06 * z) * tol
    }

    static func decodeRGBA(_ data: Data) -> (bytes: [UInt8], w: Int, h: Int)? {
        guard let img = UIImage(data: data)?.cgImage else { return nil }
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if ok { return (bytes: buf, w: w, h: h) }
        return nil
    }

    typealias Eval = (score: Float, a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>)

    /// Bir üçgenin bir kareden görülüp görülmediğini ve kalitesini değerlendirir.
    static func eval(_ kf: KeyFrame, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ d: SIMD3<Float>,
                     _ c: SIMD3<Float>, _ n: SIMD3<Float>, strict: Bool) -> Eval? {
        let tc = kf.pos - c
        let dist = simd_length(tc)
        if dist < 0.15 || dist > (strict ? 5 : 8) { return nil }
        let cosA = simd_dot(n, tc / dist)            // işaretli: yalnızca kameraya bakan yüzler
        if cosA < (strict ? 0.4 : 0.15) { return nil }
        let tol: Float = strict ? 1 : 2
        guard let pc = proj(kf, c), visible(kf, pc.0, pc.1, pc.2, tol: tol),
              let pa = proj(kf, a), let pb = proj(kf, b), let pd = proj(kf, d) else { return nil }
        if strict {
            var ok = 0
            if visible(kf, pa.0, pa.1, pa.2, tol: 1.5) { ok += 1 }
            if visible(kf, pb.0, pb.1, pb.2, tol: 1.5) { ok += 1 }
            if visible(kf, pd.0, pd.1, pd.2, tol: 1.5) { ok += 1 }
            if ok < 2 { return nil }
        }
        var score = cosA / (1 + 0.35 * dist)
        let m = min(min(pc.0, pc.1), min(kf.w - pc.0, kf.h - pc.1)) / kf.w
        if m < 0.08 { score *= 0.6 }
        return (score,
                SIMD2<Float>(pa.0 / kf.w, 1 - pa.1 / kf.h),
                SIMD2<Float>(pb.0 / kf.w, 1 - pb.1 / kf.h),
                SIMD2<Float>(pd.0 / kf.w, 1 - pd.1 / kf.h))
    }

    /// Her üçgene en uygun kareyi seçer, komşularla tutarlı hale getirir, köşe renklerini üretir.
    static func build(_ mesh: inout MergedMesh, _ kfs: [KeyFrame]) -> TexSource? {
        guard !kfs.isEmpty else { return nil }
        let nf = mesh.triangles.count
        let verts = mesh.vertices
        let tris = mesh.triangles
        var triKF = [Int16](repeating: -1, count: nf)
        var triScore = [Float](repeating: 0, count: nf)
        var triUV = [SIMD2<Float>](repeating: .zero, count: nf * 3)

        func geom(_ i: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? {
            let t = tris[i]
            let a = verts[Int(t.x)], b = verts[Int(t.y)], d = verts[Int(t.z)]
            let cr = simd_cross(b - a, d - a)
            let l = simd_length(cr)
            if l < 1e-10 { return nil }
            return (a, b, d, (a + b + d) / 3, cr / l)
        }
        func assign(_ i: Int, _ k: Int, _ e: Eval) {
            triKF[i] = Int16(k); triScore[i] = e.score
            triUV[i * 3] = e.a; triUV[i * 3 + 1] = e.b; triUV[i * 3 + 2] = e.c
        }

        // 1) katı seçim, 2) boş kalanlar için gevşek seçim
        for pass in 0..<2 {
            for i in 0..<nf where triKF[i] < 0 {
                guard let g = geom(i) else { continue }
                var best: Float = 0
                for k in 0..<kfs.count {
                    if let e = eval(kfs[k], g.0, g.1, g.2, g.3, g.4, strict: pass == 0), e.score > best {
                        best = e.score; assign(i, k, e)
                    }
                }
            }
        }

        // 3) komşu tutarlılığı: büyük, bütün parçalar halinde doku (dikiş ve benekleri azaltır)
        var start = [Int](repeating: 0, count: verts.count + 1)
        for t in tris { start[Int(t.x) + 1] += 1; start[Int(t.y) + 1] += 1; start[Int(t.z) + 1] += 1 }
        for i in 0..<verts.count { start[i + 1] += start[i] }
        var fillPos = start
        var adj = [Int32](repeating: 0, count: nf * 3)
        for i in 0..<nf {
            let t = tris[i]
            for v in [Int(t.x), Int(t.y), Int(t.z)] { adj[fillPos[v]] = Int32(i); fillPos[v] += 1 }
        }
        for _ in 0..<2 {
            var nKF = triKF, nScore = triScore, nUV = triUV
            for i in 0..<nf {
                guard let g = geom(i) else { continue }
                let t = tris[i]
                var cands: [Int16] = []
                for v in [Int(t.x), Int(t.y), Int(t.z)] {
                    for q in start[v]..<start[v + 1] {
                        let j = Int(adj[q])
                        if j != i && triKF[j] >= 0 { cands.append(triKF[j]) }
                    }
                }
                if cands.isEmpty { continue }
                cands.sort()
                var mode: Int16 = cands[0]; var modeCount = 0
                var run = 0; var prev: Int16 = -2
                for c in cands {
                    if c == prev { run += 1 } else { run = 1; prev = c }
                    if run > modeCount { modeCount = run; mode = c }
                }
                if mode == triKF[i] { continue }
                if let e = eval(kfs[Int(mode)], g.0, g.1, g.2, g.3, g.4, strict: false),
                   triKF[i] < 0 || e.score >= 0.7 * triScore[i] {
                    nKF[i] = mode; nScore[i] = e.score
                    nUV[i * 3] = e.a; nUV[i * 3 + 1] = e.b; nUV[i * 3 + 2] = e.c
                }
            }
            triKF = nKF; triScore = nScore; triUV = nUV
        }

        // Köşe renklerini seçilen karelerden örnekle (PLY/OBJ için)
        var buckets = [[Int]](repeating: [], count: kfs.count)
        for i in 0..<nf where triKF[i] >= 0 { buckets[Int(triKF[i])].append(i) }
        var sum = [SIMD3<Int>](repeating: SIMD3<Int>(0, 0, 0), count: verts.count)
        var cnt = [Int](repeating: 0, count: verts.count)
        for k in 0..<kfs.count where !buckets[k].isEmpty {
            guard let dec = decodeRGBA(kfs[k].jpeg) else { continue }
            for i in buckets[k] {
                let t = tris[i]
                let vi = [Int(t.x), Int(t.y), Int(t.z)]
                for j in 0..<3 {
                    let uv = triUV[i * 3 + j]
                    let x = min(dec.w - 1, max(0, Int(uv.x * Float(dec.w))))
                    let y = min(dec.h - 1, max(0, Int((1 - uv.y) * Float(dec.h))))
                    let o = (y * dec.w + x) * 4
                    sum[vi[j]] &+= SIMD3<Int>(Int(dec.bytes[o]), Int(dec.bytes[o + 1]), Int(dec.bytes[o + 2]))
                    cnt[vi[j]] += 1
                }
            }
        }
        var tot = SIMD3<Int>(0, 0, 0); var tc = 0
        for i in 0..<verts.count where cnt[i] > 0 { tot &+= sum[i] / cnt[i]; tc += 1 }
        let avg = tc > 0 ? tot / tc : SIMD3<Int>(150, 150, 150)
        for i in 0..<verts.count {
            let q = cnt[i] > 0 ? sum[i] / cnt[i] : avg
            mesh.colors[i] = SIMD3<UInt8>(UInt8(q.x), UInt8(q.y), UInt8(q.z))
        }

        // Kullanılmayan kareleri at, indeksleri sıkıştır
        var map = [Int: Int]()
        var images: [Data] = []
        for k in 0..<kfs.count where !buckets[k].isEmpty { map[k] = images.count; images.append(kfs[k].jpeg) }
        for i in 0..<nf where triKF[i] >= 0 { triKF[i] = Int16(map[Int(triKF[i])] ?? -1) }
        return TexSource(triKF: triKF, triUV: triUV, images: images)
    }
}
