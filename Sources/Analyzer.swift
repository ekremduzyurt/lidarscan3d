import Foundation
import simd

/// ARKit mesh sınıflandırmasından (duvar/zemin/tavan/pencere/kapı/masa/koltuk) gerçek oda ölçüleri çıkarır.
enum Analyzer {
    struct Key: Hashable { var x: Int; var y: Int; var z: Int }

    static func components(_ idx: [Int], _ cent: [SIMD3<Float>], cell: Float) -> [[Int]] {
        func key(_ p: SIMD3<Float>) -> Key {
            Key(x: Int(floor(p.x / cell)), y: Int(floor(p.y / cell)), z: Int(floor(p.z / cell)))
        }
        var map: [Key: [Int]] = [:]
        for i in idx { map[key(cent[i]), default: []].append(i) }
        var seen = Set<Key>()
        var out: [[Int]] = []
        for k in map.keys where !seen.contains(k) {
            var stack = [k]; seen.insert(k)
            var comp: [Int] = []
            while let c = stack.popLast() {
                comp += map[c] ?? []
                for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                    let n = Key(x: c.x + dx, y: c.y + dy, z: c.z + dz)
                    if map[n] != nil && !seen.contains(n) { seen.insert(n); stack.append(n) }
                } } }
            }
            out.append(comp)
        }
        return out
    }

    static func median(_ a: [Float]) -> Float? {
        if a.isEmpty { return nil }
        let s = a.sorted(); return s[s.count / 2]
    }

    struct Item { var p: Float; var t: Float; var y: Float; var a: Float }

    /// p'ye göre (aralık > gap) böl.
    static func split(_ items: [Item], by key: (Item) -> Float, gap: Float) -> [[Item]] {
        let s = items.sorted { key($0) < key($1) }
        var out: [[Item]] = []
        var cur: [Item] = []
        for it in s {
            if let last = cur.last, key(it) - key(last) > gap { out.append(cur); cur = [] }
            cur.append(it)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func analyze(_ m: MergedMesh) -> Analysis {
        var res = Analysis()
        let nf = m.triangles.count
        guard nf > 0 else { return res }
        var cent = [SIMD3<Float>](repeating: .zero, count: nf)
        var nrm = [SIMD3<Float>](repeating: SIMD3<Float>(0, 1, 0), count: nf)
        var ar = [Float](repeating: 0, count: nf)
        var byClass = [[Int]](repeating: [], count: 8)
        for i in 0..<nf {
            let t = m.triangles[i]
            let a = m.vertices[Int(t.x)], b = m.vertices[Int(t.y)], c = m.vertices[Int(t.z)]
            let cr = simd_cross(b - a, c - a)
            let l = simd_length(cr)
            ar[i] = 0.5 * l
            if l > 1e-9 { nrm[i] = cr / l }
            cent[i] = (a + b + c) / 3
            let cl = Int(i < m.faceClass.count ? m.faceClass[i] : 0)
            if cl < 8 { byClass[cl].append(i) }
        }

        // Baskın duvar yönü (90° katları)
        var sx: Float = 0, sy: Float = 0
        for i in byClass[1] {
            let th = atan2(nrm[i].z, nrm[i].x)
            sx += ar[i] * cos(4 * th); sy += ar[i] * sin(4 * th)
        }
        let phi: Float = (sx == 0 && sy == 0) ? 0 : atan2(sy, sx) / 4
        let cp = cos(phi), sp = sin(phi)
        func uv(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2<Float>(p.x * cp + p.z * sp, -p.x * sp + p.z * cp) }
        func axisOf(_ n: SIMD3<Float>) -> Int {
            let q = SIMD2<Float>(n.x * cp + n.z * sp, -n.x * sp + n.z * cp)
            return abs(q.x) >= abs(q.y) ? 0 : 1
        }

        let floorY = median(byClass[2].map { cent[$0].y })
        let ceilY = median(byClass[3].map { cent[$0].y })

        // Duvarlar ve açıklıklar (aynı yöntem)
        func planar(_ faces: [Int], minArea: Float, minLen: Float, pGap: Float, tGap: Float) -> [(Seg, Float)] {
            var out: [(Seg, Float)] = []
            for axis in 0..<2 {
                var items: [Item] = []
                for i in faces where axisOf(nrm[i]) == axis {
                    let q = uv(cent[i])
                    items.append(axis == 0 ? Item(p: q.x, t: q.y, y: cent[i].y, a: ar[i])
                                           : Item(p: q.y, t: q.x, y: cent[i].y, a: ar[i]))
                }
                for g in split(items, by: { $0.p }, gap: pGap) {
                    for w in split(g, by: { $0.t }, gap: tGap) {
                        let A = w.reduce(0) { $0 + $1.a }
                        if A < minArea { continue }
                        let p = w.reduce(0) { $0 + $1.p * $1.a } / A
                        guard let t0 = w.map({ $0.t }).min(), let t1 = w.map({ $0.t }).max(),
                              let y0 = w.map({ $0.y }).min(), let y1 = w.map({ $0.y }).max() else { continue }
                        if t1 - t0 < minLen { continue }
                        let s = axis == 0
                            ? Seg(x1: p, y1: t0, x2: p, y2: t1, h0: y0, h1: y1)
                            : Seg(x1: t0, y1: p, x2: t1, y2: p, h0: y0, h1: y1)
                        out.append((s, A))
                    }
                }
            }
            return out.sorted { $0.1 > $1.1 }
        }

        var walls = planar(byClass[1], minArea: 1.2, minLen: 0.5, pGap: 0.2, tGap: 1.2).prefix(20).map { $0.0 }
        for i in 0..<walls.count {
            if let f = floorY { walls[i].h0 = f }
            if let c = ceilY { walls[i].h1 = c }
        }

        func openings(_ cls: Int) -> [Seg] {
            var out: [(Seg, Float)] = []
            for comp in components(byClass[cls], cent, cell: 0.25) {
                let A = comp.reduce(0) { $0 + ar[$1] }
                if comp.count < 8 || A < 0.25 { continue }
                var n = SIMD3<Float>(0, 0, 0)
                for i in comp { n += nrm[i] * ar[i] }
                let ax = axisOf(n)
                var ps: [Float] = [], ts: [Float] = [], ys: [Float] = []
                for i in comp {
                    let q = uv(cent[i])
                    ps.append(ax == 0 ? q.x : q.y); ts.append(ax == 0 ? q.y : q.x); ys.append(cent[i].y)
                }
                guard let t0 = ts.min(), let t1 = ts.max(), let y0 = ys.min(), let y1 = ys.max() else { continue }
                let p = ps.reduce(0, +) / Float(ps.count)
                let s = ax == 0 ? Seg(x1: p, y1: t0, x2: p, y2: t1, h0: y0, h1: y1)
                                : Seg(x1: t0, y1: p, x2: t1, y2: p, h0: y0, h1: y1)
                if s.length < 0.3 { continue }
                out.append((s, A))
            }
            return out.sorted { $0.1 > $1.1 }.prefix(12).map { $0.0 }
        }
        let wins = openings(6)
        let doors = openings(7)

        // Nesneler
        var objs: [Obj] = []
        for (cls, name) in [(4, "Masa"), (5, "Koltuk")] {
            for comp in components(byClass[cls], cent, cell: 0.3) {
                let A = comp.reduce(0) { $0 + ar[$1] }
                if comp.count < 30 || A < 0.2 { continue }
                var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
                var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
                for i in comp {
                    let t = m.triangles[i]
                    for vi in [Int(t.x), Int(t.y), Int(t.z)] {
                        let v = m.vertices[vi]; let q = uv(v)
                        mn = simd_min(mn, SIMD3<Float>(q.x, v.y, q.y)); mx = simd_max(mx, SIMD3<Float>(q.x, v.y, q.y))
                    }
                }
                objs.append(Obj(kind: name, cx: (mn.x + mx.x) / 2, cy: (mn.z + mx.z) / 2,
                                w: mx.x - mn.x, d: mx.z - mn.z, h: mx.y - mn.y))
            }
        }
        objs = Array(objs.sorted { $0.w * $0.d > $1.w * $1.d }.prefix(20))

        // Sınırlar
        var minU = Float.greatestFiniteMagnitude, maxU = -Float.greatestFiniteMagnitude
        var minV = Float.greatestFiniteMagnitude, maxV = -Float.greatestFiniteMagnitude
        if walls.count >= 2 {
            for s in walls {
                minU = min(minU, s.x1, s.x2); maxU = max(maxU, s.x1, s.x2)
                minV = min(minV, s.y1, s.y2); maxV = max(maxV, s.y1, s.y2)
            }
        } else {
            for v in m.vertices { let q = uv(v); minU = min(minU, q.x); maxU = max(maxU, q.x); minV = min(minV, q.y); maxV = max(maxV, q.y) }
        }
        let du = max(0, maxU - minU), dv = max(0, maxV - minV)
        res.length = max(du, dv); res.width = min(du, dv)

        // Yükseklik
        if let f = floorY, let c = ceilY, c > f { res.height = c - f }
        else if let a = walls.map({ $0.h0 }).min(), let b = walls.map({ $0.h1 }).max() { res.height = b - a }

        // Alan: zemin+tavan kapsama ızgarası
        let cell: Float = 0.2
        let nx = Int(ceil(du / cell)) + 1, ny = Int(ceil(dv / cell)) + 1
        var area = du * dv
        let cover = byClass[2] + byClass[3]
        if !cover.isEmpty && nx * ny > 0 && nx * ny < 4_000_000 {
            var grid = [Bool](repeating: false, count: nx * ny)
            for i in cover {
                let q = uv(cent[i])
                let ix = Int((q.x - minU) / cell), iy = Int((q.y - minV) / cell)
                if ix >= 0 && iy >= 0 && ix < nx && iy < ny { grid[iy * nx + ix] = true }
            }
            var g2 = grid
            for y in 0..<ny { for x in 0..<nx where !grid[y * nx + x] {
                var c = 0
                for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                    let xx = x + dx, yy = y + dy
                    if xx >= 0 && yy >= 0 && xx < nx && yy < ny && grid[yy * nx + xx] { c += 1 }
                } }
                if c >= 5 { g2[y * nx + x] = true }
            } }
            let filled = Float(g2.filter { $0 }.count) * cell * cell
            if filled > 0.3 * du * dv { area = min(filled, du * dv) }
        }
        res.area = area
        res.walls = walls
        res.windows = wins
        res.doors = doors
        res.objects = objs
        res.perimeter = walls.reduce(0) { $0 + $1.length }
        return res
    }
}
