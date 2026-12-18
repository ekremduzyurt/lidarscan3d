import ARKit
import SceneKit
import Combine

final class ScannerModel: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    enum Phase { case ready, scanning, paused, analyzing }
    @Published var phase: Phase = .ready
    @Published var triangleCount = 0
    @Published var keyframeCount = 0
    @Published var elapsed = 0
    @Published var errorMessage: String?
    @Published var holdMessage: String?
    @Published var result: ScanData?

    let scnView = ARSCNView(frame: .zero)
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var keyframes: [KeyFrame] = []
    private var nodes: [UUID: SCNNode] = [:]
    private let nodeLock = NSLock()
    private let work = DispatchQueue(label: "capture", qos: .userInitiated)
    private let overlayQ = DispatchQueue(label: "overlay", qos: .userInteractive)
    private var busy = false
    private var overlayBusy = false
    private var lastCaptureTime: TimeInterval = 0
    private var lastOverlayTime: TimeInterval = 0
    private var camPos = SIMD3<Float>(0, 0, 0)
    private var maxSharp: Float = 0
    private var prevTransform: simd_float4x4?
    private var prevTime: TimeInterval = 0
    private var timer: Timer?
    private var lastConfig: ARWorldTrackingConfiguration?
    static let ciContext = CIContext()

    override init() {
        super.init()
        scnView.scene = SCNScene()
        scnView.delegate = self
        scnView.session.delegate = self
        scnView.automaticallyUpdatesLighting = false
    }

    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    private var spacing: Float {
        switch UserDefaults.standard.object(forKey: "colorQuality") as? Int ?? 1 {
        case 0: return 0.35
        case 2: return 0.15
        default: return 0.25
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
        anchors.removeAll(); keyframes.removeAll()
        nodeLock.lock(); nodes.removeAll(); nodeLock.unlock()
        triangleCount = 0; keyframeCount = 0; elapsed = 0; result = nil; maxSharp = 0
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
        let kfs = keyframes
        DispatchQueue.global(qos: .userInitiated).async {
            var mesh = Self.merge(snap)
            let tex = Texturer.build(&mesh, kfs)
            let an = Analyzer.analyze(mesh)
            DispatchQueue.main.async {
                if mesh.triangles.count < 200 {
                    self.errorMessage = "Yeterli veri yok. Biraz daha gezip tekrar deneyin."
                    self.phase = .paused; return
                }
                self.result = ScanData(id: nil, name: "Oda", date: Date(), mesh: mesh, analysis: an, tex: tex)
                self.anchors.removeAll(); self.keyframes.removeAll()
            }
        }
    }

    func teardown() {
        stopTimer()
        scnView.session.pause()
        scnView.session.delegate = nil
        scnView.delegate = nil
        anchors.removeAll(); keyframes.removeAll()
        nodeLock.lock(); nodes.removeAll(); nodeLock.unlock()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.elapsed += 1 }
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }

    // MARK: Birleştirme
    static func merge(_ list: [ARMeshAnchor]) -> MergedMesh {
        var out = MergedMesh()
        for a in list {
            let g = a.geometry
            let n = g.vertices.count
            let base = UInt32(out.vertices.count)
            let c0 = a.transform.columns.0, c1 = a.transform.columns.1, c2 = a.transform.columns.2
            let rot = simd_float3x3(SIMD3<Float>(c0.x, c0.y, c0.z), SIMD3<Float>(c1.x, c1.y, c1.z), SIMD3<Float>(c2.x, c2.y, c2.z))
            var wn = [SIMD3<Float>](); wn.reserveCapacity(n)
            for i in 0..<n {
                let v = g.vertices.vec3(i)
                let w = a.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                out.vertices.append(SIMD3<Float>(w.x, w.y, w.z))
                out.colors.append(SIMD3<UInt8>(150, 150, 150))
                wn.append(rot * g.normals.vec3(i))
            }
            let fc = g.faces.count
            for i in 0..<fc {
                var t = g.faces.tri(i)
                let pa = out.vertices[Int(base + t.x)], pb = out.vertices[Int(base + t.y)], pc = out.vertices[Int(base + t.z)]
                let cr = simd_cross(pb - pa, pc - pa)
                let avg = wn[Int(t.x)] + wn[Int(t.y)] + wn[Int(t.z)]
                if simd_dot(cr, avg) < 0 { let tmp = t.y; t.y = t.z; t.z = tmp }   // tutarlı sarım: yüzler tarayıcıya bakar
                out.triangles.append(SIMD3<UInt32>(base + t.x, base + t.y, base + t.z))
                out.faceClass.append(g.classification?.u8(i) ?? 0)
            }
        }
        return out
    }

    // MARK: ARSessionDelegate
    func session(_ session: ARSession, didAdd list: [ARAnchor]) { track(list) }
    func session(_ session: ARSession, didUpdate list: [ARAnchor]) { track(list) }
    func session(_ session: ARSession, didRemove list: [ARAnchor]) {
        nodeLock.lock()
        for a in list { anchors[a.identifier] = nil; nodes[a.identifier] = nil }
        nodeLock.unlock()
        recount()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard phase == .scanning else { return }
        let ct = frame.camera.transform.columns.3
        camPos = SIMD3<Float>(ct.x, ct.y, ct.z)
        refreshOverlay(frame.timestamp)

        // Hareket / takip kontrolü: sarsıntılıyken kare alınmaz, netleşmesi beklenir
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

        guard steady, !busy, keyframes.count < 60, frame.timestamp - lastCaptureTime > 0.25 else { return }
        let c2 = frame.camera.transform.columns.2
        let fwd = -SIMD3<Float>(c2.x, c2.y, c2.z)
        let sp = spacing
        for k in keyframes where simd_distance(k.pos, camPos) < sp && simd_dot(k.fwd, fwd) > 0.95 { return }
        busy = true
        lastCaptureTime = frame.timestamp
        work.async { [weak self] in
            guard let self else { return }
            let k = self.capture(frame)
            DispatchQueue.main.async {
                if let k = k { self.keyframes.append(k); self.keyframeCount = self.keyframes.count }
                self.busy = false
            }
        }
    }

    private func track(_ list: [ARAnchor]) {
        for case let m as ARMeshAnchor in list { anchors[m.identifier] = m }
        recount()
    }

    private func recount() {
        triangleCount = anchors.values.reduce(0) { $0 + $1.geometry.faces.count }
    }

    // MARK: Canlı tel ağ (uzaklığa göre renkli)
    private func refreshOverlay(_ t: TimeInterval) {
        guard !overlayBusy, t - lastOverlayTime > 0.25 else { return }
        overlayBusy = true; lastOverlayTime = t
        let cp = camPos
        let list = anchors.values.filter {
            let p = $0.transform.columns.3
            return simd_distance(SIMD3<Float>(p.x, p.y, p.z), cp) < 7
        }
        overlayQ.async { [weak self] in
            guard let self else { return }
            var pairs: [(SCNNode, SCNGeometry)] = []
            for a in list {
                self.nodeLock.lock(); let n = self.nodes[a.identifier]; self.nodeLock.unlock()
                if let n = n { pairs.append((n, MeshBuilder.overlay(a, cam: cp))) }
            }
            DispatchQueue.main.async {
                for (n, g) in pairs { n.geometry = g }
                self.overlayBusy = false
            }
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let m = anchor as? ARMeshAnchor else { return nil }
        let node = SCNNode(geometry: MeshBuilder.overlay(m, cam: camPos))
        nodeLock.lock(); nodes[m.identifier] = node; nodeLock.unlock()
        return node
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let m = anchor as? ARMeshAnchor else { return }
        node.geometry = MeshBuilder.overlay(m, cam: camPos)
    }

    // MARK: Net kare yakalama (doku için)
    private func capture(_ frame: ARFrame) -> KeyFrame? {
        let pb = frame.capturedImage
        // Netlik ölçümü (Y düzleminde kenar enerjisi)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        var sharp: Float = 0
        if let yb = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
            let st = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            var sum: Float = 0; var n: Float = 0
            var y = h / 4
            while y < h * 3 / 4 - 4 {
                var x = w / 4
                while x < w * 3 / 4 - 4 {
                    let a = Float(yb.load(fromByteOffset: y * st + x, as: UInt8.self))
                    let b = Float(yb.load(fromByteOffset: y * st + x + 3, as: UInt8.self))
                    let c = Float(yb.load(fromByteOffset: (y + 3) * st + x, as: UInt8.self))
                    sum += abs(a - b) + abs(a - c); n += 1
                    x += 6
                }
                y += 6
            }
            sharp = n > 0 ? sum / n : 0
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        maxSharp = max(maxSharp * 0.995, sharp)
        if sharp < maxSharp * 0.55 { return nil }   // bulanık kare: bekle

        let w = CVPixelBufferGetWidth(pb)
        let ci = CIImage(cvPixelBuffer: pb)
        let sc = 1024 / CGFloat(w)
        let small = ci.transformed(by: CGAffineTransform(scaleX: sc, y: sc))
        guard let cg = Self.ciContext.createCGImage(small, from: small.extent),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7) else { return nil }

        var depth: [Float] = []; var dw = 0, dh = 0
        if let dm = frame.sceneDepth?.depthMap {
            CVPixelBufferLockBaseAddress(dm, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(dm) {
                dw = CVPixelBufferGetWidth(dm); dh = CVPixelBufferGetHeight(dm)
                let bpr = CVPixelBufferGetBytesPerRow(dm)
                depth = [Float](repeating: 0, count: dw * dh)
                for yy in 0..<dh {
                    let row = base.advanced(by: yy * bpr).assumingMemoryBound(to: Float32.self)
                    for xx in 0..<dw { depth[yy * dw + xx] = row[xx] }
                }
            }
            CVPixelBufferUnlockBaseAddress(dm, .readOnly)
        }
        let K = frame.camera.intrinsics
        let t = frame.camera.transform
        let c3 = t.columns.3, c2 = t.columns.2
        return KeyFrame(jpeg: jpeg, view: simd_inverse(t),
                        pos: SIMD3<Float>(c3.x, c3.y, c3.z), fwd: -SIMD3<Float>(c2.x, c2.y, c2.z),
                        fx: K[0][0], fy: K[1][1], cx: K[2][0], cy: K[2][1],
                        w: Float(frame.camera.imageResolution.width), h: Float(frame.camera.imageResolution.height),
                        depth: depth, dw: dw, dh: dh)
    }
}
