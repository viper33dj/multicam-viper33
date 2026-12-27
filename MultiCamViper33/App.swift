import SwiftUI
import AVFoundation

@main
struct MultiCamApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var rol: String? = nil
    var body: some View {
        if rol == "camara" { CamaraView() }
        else if rol == "realizador" { RealizadorView() }
        else {
            VStack(spacing: 24) {
                Text("🎬 MultiCam Viper33").font(.largeTitle).bold()
                Text("Estudio de grabación de Jose").foregroundStyle(.secondary)
                Button("📷 Soy una cámara (iPhone)") { rol = "camara" }
                    .font(.title2).padding().frame(maxWidth: .infinity)
                    .background(Color.orange).foregroundStyle(.white).cornerRadius(14)
                Button("🎛️ Soy el realizador (iPad)") { rol = "realizador" }
                    .font(.title2).padding().frame(maxWidth: .infinity)
                    .background(Color.purple).foregroundStyle(.white).cornerRadius(14)
            }.padding()
        }
    }
}

struct RealizadorView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("🎛️ Realizador").font(.largeTitle).bold()
            Text("Buscando cámaras en tu wifi…").foregroundStyle(.secondary)
            Text("Abre la app en los iPhones y elige «Soy una cámara».")
                .multilineTextAlignment(.center).padding()
        }.padding()
    }
}

// Cámara: vista previa delantera/trasera, lista para enviar al realizador
final class CamaraModelo: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let sesion = AVCaptureSession()
    @Published var frontal = false
    @Published var listo = false
    private var entrada: AVCaptureDeviceInput?
    private let cola = DispatchQueue(label: "camara")

    func arrancar() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return }
            self.cola.async { self.configurar(); self.sesion.startRunning()
                DispatchQueue.main.async { self.listo = true } }
        }
    }
    private func configurar() {
        sesion.beginConfiguration()
        sesion.sessionPreset = .hd1920x1080
        ponerCamara(frontal: frontal)
        sesion.commitConfiguration()
    }
    private func ponerCamara(frontal: Bool) {
        if let e = entrada { sesion.removeInput(e) }
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video,
                        position: frontal ? .front : .back),
              let inp = try? AVCaptureDeviceInput(device: dev),
              sesion.canAddInput(inp) else { return }
        sesion.addInput(inp); entrada = inp
    }
    func girar() {
        frontal.toggle()
        cola.async { self.sesion.beginConfiguration()
            self.ponerCamara(frontal: self.frontal); self.sesion.commitConfiguration() }
    }
}

struct VistaPrevia: UIViewRepresentable {
    let sesion: AVCaptureSession
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.backgroundColor = .black
        let capa = AVCaptureVideoPreviewLayer(session: sesion)
        capa.videoGravity = .resizeAspectFill
        v.layer.addSublayer(capa)
        DispatchQueue.main.async { capa.frame = v.bounds }
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        v.layer.sublayers?.first?.frame = v.bounds
    }
}

struct CamaraView: View {
    @StateObject private var m = CamaraModelo()
    var body: some View {
        ZStack(alignment: .bottom) {
            VistaPrevia(sesion: m.sesion).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(m.listo ? "📷 Cámara lista · \(m.frontal ? "delantera" : "trasera")"
                             : "Pidiendo permiso de cámara…")
                    .padding(8).background(.black.opacity(0.6)).foregroundStyle(.white).cornerRadius(10)
                Button("🔄 Delante / detrás") { m.girar() }
                    .font(.title3).padding().background(Color.orange)
                    .foregroundStyle(.white).cornerRadius(14)
            }.padding(.bottom, 30)
        }.onAppear { m.arrancar() }
    }
}
