import Foundation
import UIKit

final class ScanStore: ObservableObject {
    static let shared = ScanStore()
    @Published var scans: [ScanMeta] = []
    @Published var images: [URL] = []

    let root: URL
    var scansDir: URL { root.appendingPathComponent("Scans") }
    var imagesDir: URL { root.appendingPathComponent("Images") }

    static var tmpDir: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("LiDARScan")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func clearTemp() { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("LiDARScan")) }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("LiDARScan")
        try? FileManager.default.createDirectory(at: scansDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let fm = FileManager.default
        var out: [ScanMeta] = []
        for d in (try? fm.contentsOfDirectory(at: scansDir, includingPropertiesForKeys: nil)) ?? [] {
            if let data = try? Data(contentsOf: d.appendingPathComponent("meta.json")),
               let m = try? JSONDecoder().decode(ScanMeta.self, from: data) { out.append(m) }
        }
        scans = out.sorted { $0.date > $1.date }
        images = ((try? fm.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["png", "jpg"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func dir(_ id: String) -> URL { scansDir.appendingPathComponent(id) }
    func thumbURL(_ id: String) -> URL { dir(id).appendingPathComponent("thumb.jpg") }

    /// Diske yazar (arka planda çağrılabilir). Yeni kayıt ise id üretir.
    func save(_ d: ScanData, thumb: UIImage?, plan: UIImage?) -> String {
        let id = d.id ?? UUID().uuidString
        let folder = dir(id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta = ScanMeta(id: id, name: d.name, date: d.date, analysis: d.analysis)
        if let data = try? JSONEncoder().encode(meta) { try? data.write(to: folder.appendingPathComponent("meta.json")) }
        if d.id == nil {
            try? d.mesh.encoded().write(to: folder.appendingPathComponent("mesh.bin"))
            if let t = d.tex {
                try? t.encoded().write(to: folder.appendingPathComponent("tex.bin"))
                for (i, img) in t.images.enumerated() { try? img.write(to: folder.appendingPathComponent("tex_\(i).jpg")) }
            }
            if let j = thumb?.jpegData(compressionQuality: 0.7) { try? j.write(to: thumbURL(id)) }
            if let p = plan?.pngData() { try? p.write(to: imagesDir.appendingPathComponent("plan_\(id).png")) }
        }
        DispatchQueue.main.async { self.reload() }
        return id
    }

    func loadMesh(_ id: String) -> MergedMesh? {
        guard let d = try? Data(contentsOf: dir(id).appendingPathComponent("mesh.bin")) else { return nil }
        return MergedMesh.decode(d)
    }

    func loadTex(_ id: String) -> TexSource? {
        guard let g = try? Data(contentsOf: dir(id).appendingPathComponent("tex.bin")) else { return nil }
        var imgs: [Data] = []
        var i = 0
        while let d = try? Data(contentsOf: dir(id).appendingPathComponent("tex_\(i).jpg")) { imgs.append(d); i += 1 }
        return TexSource.decode(g, images: imgs)
    }

    func saveImage(_ img: UIImage) {
        let name = "img_\(Int(Date().timeIntervalSince1970)).jpg"
        if let j = img.jpegData(compressionQuality: 0.85) { try? j.write(to: imagesDir.appendingPathComponent(name)) }
        reload()
    }

    func delete(_ id: String) {
        try? FileManager.default.removeItem(at: dir(id))
        try? FileManager.default.removeItem(at: imagesDir.appendingPathComponent("plan_\(id).png"))
        reload()
    }
    func deleteImage(_ u: URL) { try? FileManager.default.removeItem(at: u); reload() }
    func deleteAllScans() {
        try? FileManager.default.removeItem(at: scansDir)
        try? FileManager.default.createDirectory(at: scansDir, withIntermediateDirectories: true)
        reload()
    }
    func deleteAllImages() {
        try? FileManager.default.removeItem(at: imagesDir)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        reload()
    }

    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return Int64((try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0) }
        var total: Int64 = 0
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in en { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        return total
    }
    static func fmt(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}
