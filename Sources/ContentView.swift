import SwiftUI
import SceneKit
import ARKit

struct ARContainer: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct PreviewView: UIViewRepresentable {
    let scene: SCNScene
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = scene
        v.allowsCameraControl = true
        v.pointOfView = scene.rootNode.childNode(withName: "cam", recursively: false)
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var model = ScannerModel()
    @State private var format: ExportFormat = .ply

    var body: some View {
        ZStack(alignment: .bottom) {
            ARContainer(view: model.scnView).ignoresSafeArea()

            VStack {
                if model.isScanning {
                    Text("Yeşil = taranan yer. Yeşil olmayan yerlere yavaşça yaklaş.")
                        .font(.footnote).multilineTextAlignment(.center)
                        .padding(8).background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
                controls
            }
            .padding()
        }
        .fullScreenCover(isPresented: $model.showPreview) {
            ZStack(alignment: .topTrailing) {
                if let s = model.previewScene { PreviewView(scene: s).ignoresSafeArea() }
                Button("Kapat") { model.showPreview = false }
                    .buttonStyle(.borderedProminent).padding()
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Text("\(model.triangleCount) üçgen").font(.footnote.monospacedDigit())
            if let msg = model.errorMessage { Text(msg).font(.footnote).foregroundStyle(.red) }

            HStack {
                Button(model.isScanning ? "Durdur" : "Başlat") {
                    model.isScanning ? model.stop() : model.start()
                }
                .buttonStyle(.borderedProminent).tint(model.isScanning ? .red : .blue)

                if !model.isScanning && model.triangleCount > 0 {
                    Button("Devam") { model.start(reset: false) }.buttonStyle(.bordered)
                }
                Button("Renkli Önizle") { model.openPreview() }
                    .buttonStyle(.bordered).disabled(model.triangleCount == 0)
            }

            HStack {
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue.uppercased()).tag($0) }
                }
                .pickerStyle(.segmented).frame(width: 160)
                Button("Dosya Oluştur") { model.export(format: format) }
                    .buttonStyle(.bordered).disabled(model.triangleCount == 0)
                if let url = model.exportURL {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}
