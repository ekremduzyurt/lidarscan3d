import ARKit
import SceneKit
import Combine

final class ScannerModel: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    enum Phase { case ready, scanning, paused, analyzing }
    @Published var phase: Phase = .ready
    @Published var triangleCount = 0
    @Published var elapsed = 0
    @Published var errorMessage: String?
    @Published var holdMessage: String?
    @Published var result: ScanData?

    let scnView = ARSCNView(frame: .zero)
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var colors: [UUID: [SIMD3<UInt8>]] = [:]
    private var seen: [UUID: [Bool]] = [:]
    private let lock = NSLock()
    private let work = DispatchQueue(label: "colorize", qos: .userInitiated)
    private var busy = false
    private var lastColorTime: TimeInterval = 0
    private var prevTransform: simd_float4x4?
    private var prevTime: TimeInterval = 0
    private var timer: Timer?
    private var lastConfig: ARWorldTrackingConfiguration?

    override init() {
        super.init()
        scnView.scene = SCNScene()
        scnView.delegate = self
        scnView.session.delegate = self
        scnView.automaticallyUpdatesLighting = false
    }

    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    private var interval: TimeInterval {
        switch UserDefaults.standard.object(forKey: "colorQuality") as? Int ?? 1 {
        case 0: return 0.5
        case 2: return 0.15
        default: return 0.3
        }
    }

    // MARK: Kontroller
    func start() {
        guard Self.isSupported else { errorMessage = "Bu cihazda LiDAR yok."; return }
        let c = ARWorldTrackingConfiguration()
        c.sceneReconstruction = ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
            ? .meshWithClassification : .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { c.frameSemantics = .sceneDepth }
        c.isAutoFocusEnabled = true
        lastConfig = c
        anchors.removeAll(); lock.lock(); colors.removeAll(); seen.removeAll(); lock.unlock()
        triangleCount = 0; elapsed = 0; result = nil
        scnView.session.run(c, options: [.resetTracking, .removeExistingAnchors])
        phase = .scanning; startTimer()
    }

    func pause() { scnView.session.pause(); phase = .paused; holdMessage = nil; stopTimer() }

    func resume() {
        if let c = lastConfig { scnView.session.run(c) }
        phase = .scanning; startTimer()
    }

    func finish() {
        scnView.session.pause(); stopTimer(); phase = .analyzing; holdMessage = nil
        let snap = Array(anchors.values)
        lock.lock(); let cols = colors; let sn = seen; lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            let mesh = Self.merge(snap, cols, sn)
            let an = Analyzer.analyze(mesh)
            DispatchQueue.main.async {
                if mesh.triangles.count < 200 {
                    self.errorMessage = "Yeterli veri yok. Biraz daha gezip tekrar deneyin."
                    self.phase = .paused; return
                }
                self.result = ScanData(id: nil, name: "Oda", date: Date(), mesh: mesh, analysis: an)
                self.anchors.removeAll()
                self.lock.lock(); self.colors.removeAll(); self.seen.removeAll(); self.lock.unlock()
            }
        }
    }

    func teardown() {
        stopTimer()
        scnView.session.pause()
        scnView.session.delegate = nil
        scnView.delegate = nil
        anchors.removeAll()
        lock.lock(); colors.removeAll(); seen.removeAll(); lock.unlock()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.elapsed += 1 }
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }

    // MARK: Birleştirme + boş köşeleri komşu renklerle doldurma
    static func merge(_ list: [ARMeshAnchor], _ cols: [UUID: [SIMD3<UInt8>]], _ seen: [UUID: [Bool]]) -> MergedMesh {
        var out = MergedMesh()
        var sum = SIMD3<Int>(0, 0, 0); var cnt = 0
        var allSeen: [Bool] = []
        for a in list {
            let g = a.geometry
            let n = g.vertices.count
            let base = UInt32(out.vertices.count)
            var c = cols[a.identifier] ?? []
            var s = seen[a.identifier] ?? []
            if c.count != n { c = [SIMD3<UInt8>](repeating: SIMD3<UInt8>(150, 150, 150), count: n) }
            if s.count != n { s = [Bool](repeating: false, count: n) }
            let fc = g.faces.count
            var tris: [SIMD3<UInt32>] = []; tris.reserveCapacity(fc)
            for i in 0..<fc { tris.append(g.faces.tri(i)) }
            // Komşu köşelerden renk yay
            for _ in 0..<10 {
                var acc = [SIMD3<Int>](repeating: SIMD3<Int>(0, 0, 0), count: n)
                var num = [Int](repeating: 0, count: n)
                var changed = false
                for t in tris {
                    let v = [Int(t.x), Int(t.y), Int(t.z)]
                    for k in 0..<3 where s[v[k]] {
                        for j in 0..<3 where !s[v[j]] {
                            let col = c[v[k]]
                            acc[v[j]] &+= SIMD3<Int>(Int(col.x), Int(col.y), Int(col.z)); num[v[j]] += 1
                        }
                    }
                }
                for i in 0..<n where !s[i] && num[i] > 0 {
                    let q = acc[i] / num[i]
                    c[i] = SIMD3<UInt8>(UInt8(q.x), UInt8(q.y), UInt8(q.z)); s[i] = true; changed = true
                }
                if !changed { break }
            }
            for i in 0..<n {
                let v = g.vertices.vec3(i)
                let w = a.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                out.vertices.append(SIMD3<Float>(w.x, w.y, w.z))
                out.colors.append(c[i])
                if s[i] { sum &+= SIMD3<Int>(Int(c[i].x), Int(c[i].y), Int(c[i].z)); cnt += 1 }
            }
            allSeen += s
            for i in 0..<fc {
                let t = tris[i]
                out.triangles.append(SIMD3<UInt32>(base + t.x, base + t.y, base + t.z))
                out.faceClass.append(g.classification?.u8(i) ?? 0)
            }
        }
        // Hâlâ boyanmamışlar: genel ortalama renk
        if cnt > 0 {
            let q = sum / cnt
            let avg = SIMD3<UInt8>(UInt8(q.x), UInt8(q.y), UInt8(q.z))
            for i in 0..<out.colors.count where i < allSeen.count && !allSeen[i] { out.colors[i] = avg }
        }
        return out
    }

    // MARK: ARSessionDelegate
    func session(_ session: ARSession, didAdd list: [ARAnchor]) { track(list) }
    func session(_ session: ARSession, didUpdate list: [ARAnchor]) { track(list) }
    func session(_ session: ARSession, didRemove list: [ARAnchor]) {
        for a in list { anchors[a.identifier] = nil }
        recount()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard phase == .scanning else { return }
        // Hareket / takip kontrolü: sarsıntılı veya odak dışı karelerde renklendirme bekler
        var steady = frame.camera.trackingState == .normal
        if let p = prevTransform, frame.timestamp > prevTime {
            let dt = Float(frame.timestamp - prevTime)
            let t0 = p.columns.3, t1 = frame.camera.transform.columns.3
            let lin = simd_length(SIMD3<Float>(t1.x - t0.x, t1.y - t0.y, t1.z - t0.z)) / dt
            let q0 = simd_quatf(p), q1 = simd_quatf(frame.camera.transform)
            let ang = 2 * acos(min(1, abs(simd_dot(q0.vector, q1.vector)))) / dt
            if lin > 0.35 || ang > 0.7 { steady = false }
        }
        prevTransform = frame.camera.transform; prevTime = frame.timestamp
        let msg: String? = steady ? nil : "Telefonu yavaşlat, netleşmesi bekleniyor…"
        if msg != holdMessage { holdMessage = msg }
        guard steady, !busy, frame.timestamp - lastColorTime > interval else { return }
        busy = true
        lastColorTime = frame.timestamp
        let snapshot = Array(anchors.values)
        work.async { [weak self] in
            guard let self else { return }
            self.colorize(snapshot, frame: frame)
            DispatchQueue.main.async { self.busy = false }
        }
    }

    private func track(_ list: [ARAnchor]) {
        for case let m as ARMeshAnchor in list { anchors[m.identifier] = m }
        recount()
    }

    private func recount() {
        triangleCount = anchors.values.reduce(0) { $0 + $1.geometry.faces.count }
    }

    // MARK: Canlı mavi ağ (taranan yerler)
    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let m = anchor as? ARMeshAnchor else { return nil }
        return SCNNode(geometry: MeshBuilder.overlay(m))
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let m = anchor as? ARMeshAnchor else { return }
        node.geometry = MeshBuilder.overlay(m)
    }

    // MARK: Kameradan köşe rengi (derinlik doğrulamalı)
    private func colorize(_ list: [ARMeshAnchor], frame: ARFrame) {
        let pb = frame.capturedImage
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0)
        let h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)

        // Derinlik haritası (görünürlük testi)
        var dBase: UnsafeMutableRawPointer?
        var dw = 0, dh = 0, dStride = 0
        let dmap = frame.sceneDepth?.depthMap
        if let dm = dmap {
            CVPixelBufferLockBaseAddress(dm, .readOnly)
            dBase = CVPixelBufferGetBaseAddress(dm)
            dw = CVPixelBufferGetWidth(dm); dh = CVPixelBufferGetHeight(dm)
            dStride = CVPixelBufferGetBytesPerRow(dm)
        }
        defer { if let dm = dmap { CVPixelBufferUnlockBaseAddress(dm, .readOnly) } }

        let cam = frame.camera
        let size = cam.imageResolution
        let view = simd_inverse(cam.transform)
        let t = cam.transform.columns.3
        let camPos = SIMD3<Float>(t.x, t.y, t.z)

        for a in list {
            let g = a.geometry
            let n = g.vertices.count
            lock.lock(); var arr = colors[a.identifier]; var sn = seen[a.identifier]; lock.unlock()
            if arr == nil || arr!.count != n { arr = [SIMD3<UInt8>](repeating: SIMD3<UInt8>(150, 150, 150), count: n) }
            if sn == nil || sn!.count != n { sn = [Bool](repeating: false, count: n) }
            let c0 = a.transform.columns.0, c1 = a.transform.columns.1, c2 = a.transform.columns.2
            let rot = simd_float3x3(SIMD3<Float>(c0.x, c0.y, c0.z), SIMD3<Float>(c1.x, c1.y, c1.z), SIMD3<Float>(c2.x, c2.y, c2.z))

            for i in 0..<n {
                let v = g.vertices.vec3(i)
                let wp4 = a.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                let wp = SIMD3<Float>(wp4.x, wp4.y, wp4.z)
                let toCam = camPos - wp
                let dist = simd_length(toCam)
                if dist < 0.15 || dist > 5 { continue }
                let nw = simd_normalize(rot * g.normals.vec3(i))
                if abs(simd_dot(nw, toCam / dist)) < 0.2 { continue }
                let cz = -(view * wp4).z
                if cz < 0.1 { continue }
                let pt = cam.projectPoint(wp, orientation: .landscapeRight, viewportSize: size)
                let px = Int(pt.x), py = Int(pt.y)
                if px < 4 || py < 4 || px >= w - 4 || py >= h - 4 { continue }

                if let db = dBase, dw > 0, dh > 0 {
                    let dx = min(dw - 1, px * dw / w), dy = min(dh - 1, py * dh / h)
                    let d = db.load(fromByteOffset: dy * dStride + dx * 4, as: Float32.self)
                    if d > 0 && abs(d - cz) > 0.12 + 0.05 * cz { continue }   // başka yüzeyin arkasında
                }

                let yv = Float(yBase.load(fromByteOffset: py * yStride + px, as: UInt8.self)) - 16
                let off = (py / 2) * cStride + (px / 2) * 2
                let cb = Float(cBase.load(fromByteOffset: off, as: UInt8.self)) - 128
                let cr = Float(cBase.load(fromByteOffset: off + 1, as: UInt8.self)) - 128
                let r = 1.164 * yv + 1.596 * cr
                let gg = 1.164 * yv - 0.392 * cb - 0.813 * cr
                let b = 1.164 * yv + 2.017 * cb
                let nc = SIMD3<UInt8>(UInt8(max(0, min(255, r))), UInt8(max(0, min(255, gg))), UInt8(max(0, min(255, b))))
                if sn![i] {
                    let o = arr![i]
                    arr![i] = SIMD3<UInt8>(UInt8((Int(o.x) + Int(nc.x)) / 2), UInt8((Int(o.y) + Int(nc.y)) / 2), UInt8((Int(o.z) + Int(nc.z)) / 2))
                } else { arr![i] = nc; sn![i] = true }
            }
            lock.lock(); colors[a.identifier] = arr; seen[a.identifier] = sn; lock.unlock()
        }
    }
}
