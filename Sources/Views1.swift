import SwiftUI
import SceneKit
import ARKit

let accent = Color(red: 0.30, green: 0.52, blue: 0.42)

struct SplashView: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.09, blue: 0.2), Color(red: 0.1, green: 0.3, blue: 0.55)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 28).fill(Color.white.opacity(0.12)).frame(width: 120, height: 120)
                    Image(systemName: "display").font(.system(size: 60)).foregroundStyle(.white)
                }
                Text("LiDAR Scan").font(.system(size: 32, weight: .bold)).foregroundStyle(.white)
                Text("Product by Ekrem DÜZYURT").font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            }
        }
    }
}

struct HomeView: View {
    @State private var showScan = false
    @State private var noLidar = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        if ScannerModel.isSupported { showScan = true } else { noLidar = true }
                    } label: { Label("Yeni Tarama", systemImage: "viewfinder") }
                    NavigationLink(destination: ScanListView()) { Label("Kayıtlı Taramalar", systemImage: "cube") }
                    NavigationLink(destination: ImagesView()) { Label("Kayıtlı Görseller", systemImage: "photo.on.rectangle") }
                    NavigationLink(destination: MeasureHome()) { Label("Ölçüm Aracı", systemImage: "ruler") }
                }
                Section {
                    NavigationLink(destination: StorageView()) { Label("Depolama Yönetimi", systemImage: "internaldrive") }
                    NavigationLink(destination: SettingsView()) { Label("Ayarlar", systemImage: "gearshape") }
                    NavigationLink(destination: HelpView()) { Label("Nasıl Kullanılır", systemImage: "questionmark.circle") }
                }
                Section {
                    Text("Product by Ekrem DÜZYURT").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .navigationTitle("LiDAR Scan")
            .alert("Bu cihazda LiDAR yok.", isPresented: $noLidar) { Button("Tamam", role: .cancel) {} }
            .fullScreenCover(isPresented: $showScan) { ScanFlowView() }
        }
    }
}

struct ARContainer: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct ScanFlowView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ScannerModel()
    @State private var askCancel = false

    var body: some View {
        ZStack {
            if let r = model.result {
                NavigationStack {
                    ResultView(data: r, onClose: { model.teardown(); ScanStore.clearTemp(); dismiss() })
                }
            } else {
                scanBody
            }
        }
        .onAppear { if model.phase == .ready { model.start() } }
        .onDisappear { model.teardown() }
    }

    private var scanBody: some View {
        ZStack {
            ARContainer(view: model.scnView).ignoresSafeArea()
            VStack {
                HStack {
                    Button { askCancel = true } label: {
                        Image(systemName: "xmark").font(.headline).padding(12)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    Spacer()
                    Text("\(model.triangleCount) üçgen · \(model.keyframeCount) kare · \(model.elapsed / 60):\(String(format: "%02d", model.elapsed % 60))")
                        .font(.footnote.monospacedDigit()).padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if model.phase == .scanning {
                    Text(model.holdMessage ?? "Çizgi rengi uzaklığı gösterir: kırmızı yakın, yeşil uzak. Duvar, zemin ve tavanı yavaşça gez.")
                        .font(.footnote).multilineTextAlignment(.center).padding(8)
                        .background(model.holdMessage == nil ? AnyShapeStyle(Material.ultraThinMaterial) : AnyShapeStyle(Color.orange.opacity(0.85)), in: Capsule())
                }
                if let e = model.errorMessage { Text(e).font(.footnote).foregroundStyle(.red).padding(6).background(.ultraThinMaterial, in: Capsule()) }
                Spacer()
                HStack(spacing: 30) {
                    Button {
                        model.phase == .scanning ? model.pause() : model.resume()
                    } label: {
                        Image(systemName: model.phase == .scanning ? "pause.fill" : "play.fill")
                            .font(.title2).frame(width: 64, height: 64).background(.ultraThinMaterial, in: Circle())
                    }
                    Button { model.finish() } label: {
                        Label("Bitir", systemImage: "checkmark").font(.headline)
                            .padding(.horizontal, 26).padding(.vertical, 18)
                            .background(accent, in: Capsule()).foregroundStyle(.white)
                    }
                    .disabled(model.triangleCount < 500)
                    .opacity(model.triangleCount < 500 ? 0.5 : 1)
                }
                .padding(.bottom, 10)
            }
            .padding()
            if model.phase == .analyzing {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(.white).scaleEffect(1.4)
                        Text("Renkler ve ölçüler hesaplanıyor…").foregroundStyle(.white)
                    }
                }
            }
        }
        .alert("Tarama iptal edilsin mi?", isPresented: $askCancel) {
            Button("İptal Et ve Sil", role: .destructive) { model.teardown(); ScanStore.clearTemp(); dismiss() }
            Button("Devam Et", role: .cancel) {}
        } message: { Text("Kaydedilmemiş tarama hiçbir yere yazılmaz ve silinir.") }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

struct PreviewView: UIViewRepresentable {
    let scene: SCNScene
    @Binding var viewRef: SCNView?
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = scene
        v.allowsCameraControl = true
        v.pointOfView = scene.rootNode.childNode(withName: "cam", recursively: false)
        v.backgroundColor = .black
        DispatchQueue.main.async { viewRef = v }
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct PreviewScreen: View {
    let mesh: MergedMesh
    let tex: TexSource?
    @Environment(\.dismiss) private var dismiss
    @State private var scene: SCNScene?
    @State private var ref: SCNView?
    @State private var cull = 0
    @State private var message: String?

    private var cullTitle: String { ["Tek yüz", "Çift yüz", "Ters yüz"][cull] }

    var body: some View {
        ZStack(alignment: .top) {
            if let s = scene { PreviewView(scene: s, viewRef: $ref).ignoresSafeArea() }
            else { ProgressView().tint(.white) }
            VStack(alignment: .leading) {
                HStack {
                    Button("Galeriye Kaydet") { saveToGallery() }.buttonStyle(.bordered).tint(.white)
                    Button(cullTitle) {
                        cull = (cull + 1) % 3
                        if let s = scene { MeshBuilder.setCull(s, mode: cull) }
                    }.buttonStyle(.bordered).tint(.white)
                    Spacer()
                    Button("Kapat") { dismiss() }.buttonStyle(.borderedProminent)
                }
                if let m = message { Text(m).font(.footnote).foregroundStyle(.white).padding(8).background(Color.black.opacity(0.6), in: Capsule()) }
            }.padding()
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear { if scene == nil { scene = MeshBuilder.previewScene(mesh, tex) } }
    }

    private func saveToGallery() {
        guard let img = ref?.snapshot() else { message = "Görüntü alınamadı."; return }
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
        message = "Galeriye kaydedildi."
    }
}
