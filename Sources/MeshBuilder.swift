import ARKit
import SceneKit
import Metal

extension ARGeometrySource {
    func vec3(_ i: Int) -> SIMD3<Float> {
        let p = buffer.contents().advanced(by: offset + stride * i)
        return SIMD3(p.loadUnaligned(fromByteOffset: 0, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 4, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }
    func u8(_ i: Int) -> UInt8 {
        buffer.contents().advanced(by: offset + stride * i).loadUnaligned(fromByteOffset: 0, as: UInt8.self)
    }
}

extension ARGeometryElement {
    func tri(_ i: Int) -> SIMD3<UInt32> {
        let p = buffer.contents().advanced(by: indexCountPerPrimitive * bytesPerIndex * i)
        let b = bytesPerIndex
        func rd(_ o: Int) -> UInt32 {
            b == 2 ? UInt32(p.loadUnaligned(fromByteOffset: o, as: UInt16.self))
                   : p.loadUnaligned(fromByteOffset: o, as: UInt32.self)
        }
        return SIMD3(rd(0), rd(b), rd(2 * b))
    }
}

enum MeshBuilder {
    /// Canlı kamera üstünde "taranan yer" göstergesi (yarı saydam mavi ağ).
    static func overlay(_ a: ARMeshAnchor) -> SCNGeometry {
        let g = a.geometry
        let v = g.vertices
        let vsrc = SCNGeometrySource(buffer: v.buffer, vertexFormat: v.format, semantic: .vertex,
                                     vertexCount: v.count, dataOffset: v.offset, dataStride: v.stride)
        let f = g.faces
        let data = Data(bytes: f.buffer.contents(), count: f.count * f.indexCountPerPrimitive * f.bytesPerIndex)
        let el = SCNGeometryElement(data: data, primitiveType: .triangles,
                                    primitiveCount: f.count, bytesPerIndex: f.bytesPerIndex)
        let geo = SCNGeometry(sources: [vsrc], elements: [el])
        let m = SCNMaterial()
        m.diffuse.contents = UIColor(red: 0.2, green: 0.55, blue: 1.0, alpha: 0.35)
        m.lightingModel = .constant
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        geo.materials = [m]
        return geo
    }

    /// Renkli geometri. modifier=true: köşe renklerini shader ile garanti uygular (beyaz görünme sorununu çözer).
    static func colored(_ m: MergedMesh, modifier: Bool = true) -> SCNGeometry {
        let vsrc = SCNGeometrySource(vertices: m.vertices.map { SCNVector3($0.x, $0.y, $0.z) })
        var cd = [Float](); cd.reserveCapacity(m.colors.count * 4)
        for c in m.colors { cd += [Float(c.x) / 255, Float(c.y) / 255, Float(c.z) / 255, 1] }
        let cdata = cd.withUnsafeBufferPointer { Data(buffer: $0) }
        let csrc = SCNGeometrySource(data: cdata, semantic: .color, vectorCount: m.colors.count,
                                     usesFloatComponents: true, componentsPerVector: 4,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        var idx = [UInt32](); idx.reserveCapacity(m.triangles.count * 3)
        for t in m.triangles { idx += [t.x, t.y, t.z] }
        let el = SCNGeometryElement(indices: idx, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [vsrc, csrc], elements: [el])
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor.white
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        if modifier { mat.shaderModifiers = [.surface: "_surface.diffuse = _geometry.color;"] }
        geo.materials = [mat]
        return geo
    }

    static func previewScene(_ m: MergedMesh) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = UIColor(white: 0.12, alpha: 1)
        let node = SCNNode(geometry: colored(m))
        let (mn, mx) = node.boundingBox
        let c = SCNVector3((mn.x + mx.x) / 2, (mn.y + mx.y) / 2, (mn.z + mx.z) / 2)
        node.position = SCNVector3(-c.x, -c.y, -c.z)
        scene.rootNode.addChildNode(node)
        let r = max(max(mx.x - mn.x, mx.y - mn.y), mx.z - mn.z)
        let cam = SCNNode(); cam.name = "cam"
        cam.camera = SCNCamera(); cam.camera?.zNear = 0.01; cam.camera?.zFar = 1000
        cam.position = SCNVector3(0, r * 0.5, r * 1.2)
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)
        return scene
    }

    static func thumbnail(_ m: MergedMesh, size: CGSize = CGSize(width: 600, height: 450)) -> UIImage? {
        guard let dev = MTLCreateSystemDefaultDevice() else { return nil }
        let scene = previewScene(m)
        let r = SCNRenderer(device: dev, options: nil)
        r.scene = scene
        r.pointOfView = scene.rootNode.childNode(withName: "cam", recursively: false)
        return r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}
