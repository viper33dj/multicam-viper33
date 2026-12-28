import SwiftUI
import AVFoundation
import Network
import CoreImage
import UIKit

@main
struct MultiCamApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var rol: String? = nil
    var body: some View {
        if rol == "camara" { CamaraView { rol = nil } }
        else if rol == "realizador" { RealizadorView { rol = nil } }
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

// MARK: - Realizador (iPad): busca cámaras por Bonjour y muestra su vídeo

final class RealizadorModelo: ObservableObject {
    @Published var imagenes: [String: UIImage] = [:]
    @Published var nombres: [String: String] = [:]
    private var navegador: NWBrowser?
    private var conexiones: [String: NWConnection] = [:]
    private var extremos: [String: NWEndpoint] = [:]
    private let cola = DispatchQueue(label: "realizador.red")

    func arrancar() {
        UIApplication.shared.isIdleTimerDisabled = true
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let nav = NWBrowser(for: .bonjour(type: "_multicam._tcp", domain: nil), using: params)
        navegador = nav
        nav.browseResultsChangedHandler = { [weak self] resultados, _ in
            guard let self else { return }
            var vistos = Set<String>()
            for r in resultados {
                if case let .service(nombre, _, _, _) = r.endpoint {
                    vistos.insert(nombre)
                    self.extremos[nombre] = r.endpoint
                    DispatchQueue.main.async { self.nombres[nombre] = nombre }
                    if self.conexiones[nombre] == nil { self.conectar(nombre: nombre) }
                }
            }
            // Cámaras que ya no se anuncian: cerrar y olvidar
            for nombre in Array(self.extremos.keys) where !vistos.contains(nombre) {
                self.extremos[nombre] = nil
                self.conexiones[nombre]?.cancel()
                self.conexiones[nombre] = nil
                DispatchQueue.main.async {
                    self.imagenes[nombre] = nil
                    self.nombres[nombre] = nil
                }
            }
        }
        nav.stateUpdateHandler = { [weak self] estado in
            if case .failed = estado {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.arrancar() }
            }
        }
        nav.start(queue: cola)
    }

    func parar() {
        navegador?.cancel(); navegador = nil
        conexiones.values.forEach { $0.cancel() }
        conexiones.removeAll(); extremos.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func conectar(nombre: String) {
        guard let extremo = extremos[nombre], conexiones[nombre] == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        if let tcp = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            tcp.version = .any
        }
        let con = NWConnection(to: extremo, using: params)
        conexiones[nombre] = con
        con.stateUpdateHandler = { [weak self] estado in
            guard let self else { return }
            switch estado {
            case .ready:
                self.leerCabecera(nombre: nombre, con: con)
            case .failed, .cancelled:
                if self.conexiones[nombre] === con { self.conexiones[nombre] = nil }
                DispatchQueue.main.async { self.imagenes[nombre] = nil }
                // Reintento si la cámara sigue anunciándose
                self.cola.asyncAfter(deadline: .now() + 2) {
                    if self.extremos[nombre] != nil { self.conectar(nombre: nombre) }
                }
            default: break
            }
        }
        con.start(queue: cola)
    }

    private func leerExacto(con: NWConnection, faltan: Int, acumulado: Data,
                            fin: @escaping (Data?) -> Void) {
        if faltan == 0 { fin(acumulado); return }
        con.receive(minimumIncompleteLength: 1, maximumLength: faltan) { datos, _, esFin, error in
            if error != nil || (esFin && (datos?.isEmpty ?? true)) { fin(nil); return }
            var acum = acumulado
            if let datos { acum.append(datos) }
            self.leerExacto(con: con, faltan: faltan - (datos?.count ?? 0),
                            acumulado: acum, fin: fin)
        }
    }

    private func leerCabecera(nombre: String, con: NWConnection) {
        leerExacto(con: con, faltan: 4, acumulado: Data()) { [weak self] cabecera in
            guard let self, let cabecera, cabecera.count == 4 else {
                con.cancel(); return
            }
            let longitud = cabecera.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            guard longitud > 0, longitud < 5_000_000 else { con.cancel(); return }
            self.leerExacto(con: con, faltan: Int(longitud), acumulado: Data()) { jpeg in
                guard let jpeg, let img = UIImage(data: jpeg) else { con.cancel(); return }
                DispatchQueue.main.async { self.imagenes[nombre] = img }
                self.leerCabecera(nombre: nombre, con: con)
            }
        }
    }
}

struct RealizadorView: View {
    var volver: () -> Void
    @StateObject private var m = RealizadorModelo()
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                if m.imagenes.isEmpty {
                    VStack(spacing: 16) {
                        Text("🎛️ Realizador").font(.largeTitle).bold().foregroundStyle(.white)
                        Text(m.nombres.isEmpty
                             ? "Buscando cámaras en tu wifi…"
                             : "Cámara encontrada, conectando…")
                            .foregroundStyle(.gray)
                        Text("Abre la app en los iPhones, elige «Soy una cámara»\ny ten todos en el mismo wifi.")
                            .multilineTextAlignment(.center).foregroundStyle(.gray)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let claves = m.imagenes.keys.sorted()
                    Group {
                        if geo.size.width > geo.size.height {
                            HStack(spacing: 4) { ForEach(claves, id: \.self) { celda($0) } }
                        } else {
                            VStack(spacing: 4) { ForEach(claves, id: \.self) { celda($0) } }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Button("← Volver") { m.parar(); volver() }
                    .padding(10).background(.black.opacity(0.6))
                    .foregroundStyle(.white).cornerRadius(10).padding(12)
            }
        }
        .onAppear { m.arrancar() }
        .onDisappear { m.parar() }
    }
    @ViewBuilder private func celda(_ clave: String) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let img = m.imagenes[clave] {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("📷 \(m.nombres[clave] ?? clave)")
                .font(.headline).padding(8)
                .background(.black.opacity(0.6)).foregroundStyle(.white).cornerRadius(8)
                .padding(10)
        }
    }
}

// MARK: - Cámara (iPhone): se anuncia por Bonjour y envía JPEG por wifi, sin audio

final class CamaraModelo: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let sesion = AVCaptureSession()
    @Published var frontal = false
    @Published var listo = false
    @Published var clientes = 0
    private var entrada: AVCaptureDeviceInput?
    private let colaCamara = DispatchQueue(label: "camara.captura")
    private let colaRed = DispatchQueue(label: "camara.red")
    private var escucha: NWListener?
    private var conexiones: [ObjectIdentifier: NWConnection] = [:]
    private var ocupadas = Set<ObjectIdentifier>()
    private let contextoCI = CIContext(options: [.useSoftwareRenderer: false])
    private var ultimoEnvio = Date.distantPast
    private var codificando = false

    func arrancar() {
        UIApplication.shared.isIdleTimerDisabled = true
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return }
            self.colaCamara.async {
                self.configurar()
                self.sesion.startRunning()
                DispatchQueue.main.async { self.listo = true }
            }
        }
        arrancarEscucha()
    }

    func parar() {
        escucha?.cancel(); escucha = nil
        conexiones.values.forEach { $0.cancel() }
        conexiones.removeAll()
        colaCamara.async { self.sesion.stopRunning() }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func arrancarEscucha() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        params.allowLocalEndpointReuse = true
        guard let esc = try? NWListener(using: params) else { return }
        esc.service = NWListener.Service(name: UIDevice.current.name, type: "_multicam._tcp")
        escucha = esc
        esc.newConnectionHandler = { [weak self] con in
            guard let self else { return }
            let id = ObjectIdentifier(con)
            self.conexiones[id] = con
            con.stateUpdateHandler = { [weak self] estado in
                guard let self else { return }
                if case .failed = estado { self.quitar(id) }
                if case .cancelled = estado { self.quitar(id) }
            }
            con.start(queue: self.colaRed)
            self.publicarClientes()
        }
        esc.stateUpdateHandler = { [weak self] estado in
            if case .failed = estado {
                self?.colaRed.asyncAfter(deadline: .now() + 2) { self?.arrancarEscucha() }
            }
        }
        esc.start(queue: colaRed)
    }

    private func quitar(_ id: ObjectIdentifier) {
        conexiones[id]?.cancel()
        conexiones[id] = nil
        ocupadas.remove(id)
        publicarClientes()
    }

    private func publicarClientes() {
        let n = conexiones.count
        DispatchQueue.main.async { self.clientes = n }
    }

    private func configurar() {
        sesion.beginConfiguration()
        sesion.sessionPreset = .hd1280x720
        ponerCamara(frontal: frontal)
        let salida = AVCaptureVideoDataOutput()
        salida.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                kCVPixelFormatType_32BGRA]
        salida.alwaysDiscardsLateVideoFrames = true
        salida.setSampleBufferDelegate(self, queue: colaCamara)
        if sesion.canAddOutput(salida) {
            sesion.addOutput(salida)
            ajustarConexion(salida)
        }
        sesion.commitConfiguration()
    }

    private func ajustarConexion(_ salida: AVCaptureVideoDataOutput) {
        guard let con = salida.connection(with: .video) else { return }
        if con.isVideoRotationAngleSupported(90) { con.videoRotationAngle = 90 }
        if con.isVideoMirroringSupported { con.isVideoMirrored = frontal }
    }

    private func ponerCamara(frontal: Bool) {
        if let e = entrada { sesion.removeInput(e) }
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video,
                        position: frontal ? .front : .back),
              let inp = try? AVCaptureDeviceInput(device: dev),
              sesion.canAddInput(inp) else { return }
        sesion.addInput(inp); entrada = inp
        if let salida = sesion.outputs.first as? AVCaptureVideoDataOutput {
            ajustarConexion(salida)
        }
    }

    func girar() {
        frontal.toggle()
        colaCamara.async {
            self.sesion.beginConfiguration()
            self.ponerCamara(frontal: self.frontal)
            self.sesion.commitConfiguration()
        }
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // ~18 fps, y solo si hay un iPad mirando
        let ahora = Date()
        guard ahora.timeIntervalSince(ultimoEnvio) >= 1.0 / 18.0,
              !codificando,
              let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var hayClientes = false
        colaRed.sync { hayClientes = !conexiones.isEmpty }
        guard hayClientes else { return }
        ultimoEnvio = ahora
        codificando = true
        let imagen = CIImage(cvPixelBuffer: pixel)
        let jpeg = contextoCI.jpegRepresentation(
            of: imagen,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.55])
        codificando = false
        guard let jpeg else { return }
        var paquete = Data()
        var longitud = UInt32(jpeg.count).bigEndian
        withUnsafeBytes(of: &longitud) { paquete.append(contentsOf: $0) }
        paquete.append(jpeg)
        colaRed.async {
            for (id, con) in self.conexiones where !self.ocupadas.contains(id) {
                self.ocupadas.insert(id)   // si va lento, se salta el frame: sin retardo acumulado
                con.send(content: paquete, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    self.ocupadas.remove(id)
                    if error != nil { self.quitar(id) }
                })
            }
        }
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
    var volver: () -> Void
    @StateObject private var m = CamaraModelo()
    var body: some View {
        ZStack(alignment: .bottom) {
            VistaPrevia(sesion: m.sesion).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(estado)
                    .padding(8).background(.black.opacity(0.6)).foregroundStyle(.white).cornerRadius(10)
                HStack(spacing: 12) {
                    Button("← Volver") { m.parar(); volver() }
                        .font(.title3).padding().background(Color.gray)
                        .foregroundStyle(.white).cornerRadius(14)
                    Button("🔄 Delante / detrás") { m.girar() }
                        .font(.title3).padding().background(Color.orange)
                        .foregroundStyle(.white).cornerRadius(14)
                }
            }.padding(.bottom, 30)
        }
        .onAppear { m.arrancar() }
        .onDisappear { m.parar() }
    }
    private var estado: String {
        if !m.listo { return "Pidiendo permiso de cámara…" }
        let cual = m.frontal ? "delantera" : "trasera"
        return m.clientes > 0
            ? "🔴 Enviando al iPad · cámara \(cual)"
            : "📷 Cámara \(cual) · esperando al iPad en el wifi…"
    }
}
