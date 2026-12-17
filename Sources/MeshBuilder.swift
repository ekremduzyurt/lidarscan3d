import ARKit
import SceneKit

struct MergedMesh {
    var vertices: [SIMD3<Float>] = []
    var colors: [SIMD3<UInt8>] = []
    var triangles: [SIMD3<UInt32>] = []
}

extension ARGeometrySource {
    func vec3(_ i: Int) -> SIMD3<Float> {
        let p = buffer.contents().advanced(by: offset + stride * i)
        return SIMD3(p.loadUnaligned(fromByteOffset: 0, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 4, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }
}

extension ARGeometryElement {
    func tri(_ i: Int) -> SIMD3<UInt32> {
        let p = buffer.contents().advanced(by: indexCountPerPrimitive * bytesPerIndex * i)
        let b = bytesPerIndex
        return SIMD3(p.loadUnaligned(fromByteOffset: 0, as: UInt32.self),
                     p.loadUnaligned(fromByteOffset: b, as: UInt32.self),
                     p.loadUnaligned(fromByteOffset: 2 * b, as: UInt32.self))
    }
}

enum MeshBuilder {
    /// Canlı kamera üstünde "taranan yer" göstergesi (yarı saydam yeşil ağ).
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
        m.diffuse.contents = UIColor(red: 0.1, green: 1.0, blue: 0.45, alpha: 0.35)
        m.lightingModel = .constant
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        geo.materials = [m]
        return geo
    }

    /// Renkli önizleme (köşe renkleri).
    static func colored(_ m: MergedMesh) -> SCNGeometry {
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
        cam.position = SCNVector3(0, r * 0.5, r * 1.6)
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)
        return scene
    }
}
