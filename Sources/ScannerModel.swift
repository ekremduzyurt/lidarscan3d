import ARKit
import SceneKit
import Combine

final class ScannerModel: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    @Published var isScanning = false
    @Published var triangleCount = 0
    @Published var exportURL: URL?
    @Published var errorMessage: String?
    @Published var previewScene: SCNScene?
    @Published var showPreview = false

    let scnView = ARSCNView(frame: .zero)
    private var anchors: [UUID: ARMeshAnchor] = [:]
    private var colors: [UUID: [SIMD3<UInt8>]] = [:]
    private let lock = NSLock()
    private let work = DispatchQueue(label: "colorize", qos: .userInitiated)
    private var busy = false
    private var lastColorTime: TimeInterval = 0

    override init() {
        super.init()
        scnView.scene = SCNScene()
        scnView.delegate = self
        scnView.session.delegate = self
        scnView.automaticallyUpdatesLighting = false
    }

    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    // MARK: Kontroller
    func start(reset: Bool = true) {
        guard Self.isSupported else { errorMessage = "Bu cihazda LiDAR yok."; return }
        errorMessage = nil
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        if reset {
            lock.lock(); colors.removeAll(); lock.unlock()
            anchors.removeAll(); triangleCount = 0; exportURL = nil
            scnView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        } else {
            scnView.session.run(config)
        }
        isScanning = true
    }

    func stop() { scnView.session.pause(); isScanning = false }

    func openPreview() {
        let m = merged()
        guard !m.triangles.isEmpty else { errorMessage = "Önce tarama yapın."; return }
        previewScene = MeshBuilder.previewScene(m)
        showPreview = true
    }

    func export(format: ExportFormat) {
        let m = merged()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try MeshExporter.export(mesh: m, format: format)
                DispatchQueue.main.async { self.exportURL = url }
            } catch {
                DispatchQueue.main.async { self.errorMessage = error.localizedDescription }
            }
        }
    }

    // MARK: Birleştirme
    func merged() -> MergedMesh {
        var out = MergedMesh()
        lock.lock(); let cols = colors; lock.unlock()
        for a in anchors.values {
            let g = a.geometry
            let base = UInt32(out.vertices.count)
            let n = g.vertices.count
            let c = cols[a.identifier]
            for i in 0..<n {
                let v = g.vertices.vec3(i)
                let w = a.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                out.vertices.append(SIMD3(w.x, w.y, w.z))
                out.colors.append((c != nil && c!.count == n) ? c![i] : SIMD3<UInt8>(150, 150, 150))
            }
            for i in 0..<g.faces.count {
                let t = g.faces.tri(i)
                out.triangles.append(SIMD3(base + t.x, base + t.y, base + t.z))
            }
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
        guard isScanning, !busy, frame.timestamp - lastColorTime > 0.4 else { return }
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

    // MARK: Canlı yeşil ağ (taranan yerler)
    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let m = anchor as? ARMeshAnchor else { return nil }
        return SCNNode(geometry: MeshBuilder.overlay(m))
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let m = anchor as? ARMeshAnchor else { return }
        node.geometry = MeshBuilder.overlay(m)
    }

    // MARK: Kameradan köşe rengi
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

        let cam = frame.camera
        let size = cam.imageResolution
        let view = simd_inverse(cam.transform)
        let t = cam.transform.columns.3
        let camPos = SIMD3<Float>(t.x, t.y, t.z)

        for a in list {
            let g = a.geometry
            let n = g.vertices.count
            lock.lock(); var arr = colors[a.identifier]; lock.unlock()
            if arr == nil || arr!.count != n {
                arr = [SIMD3<UInt8>](repeating: SIMD3(150, 150, 150), count: n)
            }
            let c0 = a.transform.columns.0, c1 = a.transform.columns.1, c2 = a.transform.columns.2
            let rot = simd_float3x3(SIMD3(c0.x, c0.y, c0.z), SIMD3(c1.x, c1.y, c1.z), SIMD3(c2.x, c2.y, c2.z))

            for i in 0..<n {
                let v = g.vertices.vec3(i)
                let wp4 = a.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                let wp = SIMD3(wp4.x, wp4.y, wp4.z)
                let toCam = camPos - wp
                let dist = simd_length(toCam)
                if dist < 0.1 || dist > 4 { continue }
                let nw = simd_normalize(rot * g.normals.vec3(i))
                if simd_dot(nw, toCam / dist) < 0.25 { continue }
                if (view * wp4).z > -0.1 { continue }          // kameranın arkasında
                let pt = cam.projectPoint(wp, orientation: .landscapeRight, viewportSize: size)
                let px = Int(pt.x), py = Int(pt.y)
                if px < 0 || py < 0 || px >= w || py >= h { continue }

                let yv = Float(yBase.load(fromByteOffset: py * yStride + px, as: UInt8.self)) - 16
                let off = (py / 2) * cStride + (px / 2) * 2
                let cb = Float(cBase.load(fromByteOffset: off, as: UInt8.self)) - 128
                let cr = Float(cBase.load(fromByteOffset: off + 1, as: UInt8.self)) - 128
                let r = 1.164 * yv + 1.596 * cr
                let gg = 1.164 * yv - 0.392 * cb - 0.813 * cr
                let b = 1.164 * yv + 2.017 * cb
                arr![i] = SIMD3(UInt8(max(0, min(255, r))),
                                UInt8(max(0, min(255, gg))),
                                UInt8(max(0, min(255, b))))
            }
            lock.lock(); colors[a.identifier] = arr; lock.unlock()
        }
    }
}
