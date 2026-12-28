import SwiftUI
import AVFoundation
import Network
import CoreImage
import UIKit
import Photos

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
    @Published var programa: String? = nil
    @Published var grabando = false
    @Published var segundosGrabacion = 0
    @Published var mensaje: String? = nil
    private let grabador = Grabador()
    private var temporizador: Timer?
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

    func girar(nombre: String) {
        conexiones[nombre]?.send(content: Data([0x47]), completion: .contentProcessed { _ in })
    }

    func alternarGrabacion() {
        if grabando {
            grabando = false
            temporizador?.invalidate(); temporizador = nil
            grabador.parar { [weak self] ok in
                DispatchQueue.main.async {
                    self?.mensaje = ok ? "✅ Sesión guardada en Fotos"
                                       : "⚠️ No se pudo guardar en Fotos"
                }
            }
        } else {
            mensaje = nil
            grabador.arrancar { [weak self] ok in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ok {
                        self.grabando = true
                        self.segundosGrabacion = 0
                        self.temporizador = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                            self.segundosGrabacion += 1
                        }
                    } else {
                        self.mensaje = "⚠️ Sin permiso de micrófono o Fotos"
                    }
                }
            }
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
                DispatchQueue.main.async {
                    self.imagenes[nombre] = img
                    if self.programa == nil { self.programa = nombre }
                }
                if self.grabando, self.programa == nombre {
                    self.grabador.anadirFrame(jpeg: jpeg)
                }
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
                        Text("Abre la app en los iPhones, elige «Soy una cámara» y ten todos en el mismo wifi.")
                            .multilineTextAlignment(.center).foregroundStyle(.gray)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 6) {
                        if geo.size.width > geo.size.height {
                            HStack(spacing: 6) {
                                programaView
                                VStack(spacing: 6) { previas }
                                    .frame(width: geo.size.width * 0.28)
                            }
                        } else {
                            programaView
                            HStack(spacing: 6) { previas }
                                .frame(height: geo.size.height * 0.24)
                        }
                        barraGrabacion
                    }.padding(6)
                }
                Button("← Volver") { m.parar(); volver() }
                    .padding(10).background(.black.opacity(0.6))
                    .foregroundStyle(.white).cornerRadius(10).padding(12)
            }
        }
        .onAppear { m.arrancar() }
        .onDisappear { m.parar() }
    }

    @ViewBuilder private var programaView: some View {
        ZStack(alignment: .bottomLeading) {
            if let clave = m.programa, let img = m.imagenes[clave] {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.red, lineWidth: 3))
                HStack {
                    Text("🔴 PROGRAMA · \(m.nombres[clave] ?? clave)")
                        .font(.headline).padding(8)
                        .background(.black.opacity(0.6)).foregroundStyle(.white).cornerRadius(8)
                    Button("🔄 Girar cámara") { m.girar(nombre: clave) }
                        .font(.headline).padding(8).background(Color.orange)
                        .foregroundStyle(.white).cornerRadius(8)
                }.padding(10)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var previas: some View {
        ForEach(m.imagenes.keys.sorted(), id: \.self) { clave in
            ZStack(alignment: .bottomLeading) {
                if let img = m.imagenes[clave] {
                    Image(uiImage: img).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(clave == m.programa ? Color.red : Color.gray,
                                    lineWidth: clave == m.programa ? 3 : 1))
                }
                Text("📷 \(m.nombres[clave] ?? clave)")
                    .font(.subheadline).padding(6)
                    .background(.black.opacity(0.6)).foregroundStyle(.white).cornerRadius(8)
                    .padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onTapGesture { m.programa = clave }
        }
    }

    @ViewBuilder private var barraGrabacion: some View {
        HStack(spacing: 16) {
            Button(m.grabando ? "⏹ Parar" : "● Grabar sesión") { m.alternarGrabacion() }
                .font(.title2).bold().padding(.horizontal, 28).padding(.vertical, 14)
                .background(m.grabando ? Color.gray : Color.red)
                .foregroundStyle(.white).cornerRadius(14)
            if m.grabando {
                Text(String(format: "🔴 %02d:%02d",
                            m.segundosGrabacion / 60, m.segundosGrabacion % 60))
                    .font(.title2).bold().foregroundStyle(.red)
            }
            if let mensaje = m.mensaje {
                Text(mensaje).foregroundStyle(.white)
            }
            Spacer()
            Text("Toca una cámara para ponerla en programa")
                .foregroundStyle(.gray).font(.subheadline)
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
            self.escucharControl(con)
            self.publicarClientes()
        }
        esc.stateUpdateHandler = { [weak self] estado in
            if case .failed = estado {
                self?.colaRed.asyncAfter(deadline: .now() + 2) { self?.arrancarEscucha() }
            }
        }
        esc.start(queue: colaRed)
    }

    // Órdenes del iPad: 'G' = girar delante/detrás
    private func escucharControl(_ con: NWConnection) {
        con.receive(minimumIncompleteLength: 1, maximumLength: 64) { [weak self] datos, _, esFin, error in
            guard let self, error == nil, !esFin else { return }
            if let datos, datos.contains(0x47) {
                DispatchQueue.main.async { self.girar() }
            }
            self.escucharControl(con)
        }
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

// MARK: - Grabador: programa 9:16 (720x1280) + audio de la entrada del iPad -> Fotos

final class Grabador: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private var escritor: AVAssetWriter?
    private var entradaVideo: AVAssetWriterInput?
    private var adaptador: AVAssetWriterInputPixelBufferAdaptor?
    private var entradaAudio: AVAssetWriterInput?
    private var sesionAudio = AVCaptureSession()
    private var urlSalida: URL?
    private var inicioPared = Date()
    private var inicioHost = CMTime.zero
    private var ultimoPTS = CMTime.negativeInfinity
    private let cola = DispatchQueue(label: "grabador")
    private let contextoCI = CIContext(options: [.useSoftwareRenderer: false])
    private(set) var grabando = false

    func arrancar(fin: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { okAudio in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { estado in
                guard okAudio, estado == .authorized || estado == .limited else {
                    fin(false); return
                }
                self.cola.async { fin(self.configurar()) }
            }
        }
    }

    private func configurar() -> Bool {
        // Entrada de audio: USB (Opus) si está, si no micrófono del iPad
        let sesionAV = AVAudioSession.sharedInstance()
        try? sesionAV.setCategory(.playAndRecord, mode: .default,
                                  options: [.defaultToSpeaker, .allowBluetooth])
        try? sesionAV.setActive(true)
        if let usb = sesionAV.availableInputs?.first(where: { $0.portType == .usbAudio }) {
            try? sesionAV.setPreferredInput(usb)
        }
        sesionAudio = AVCaptureSession()
        guard let micro = AVCaptureDevice.default(for: .audio),
              let entradaMicro = try? AVCaptureDeviceInput(device: micro),
              sesionAudio.canAddInput(entradaMicro) else { return false }
        sesionAudio.addInput(entradaMicro)
        let salidaAudio = AVCaptureAudioDataOutput()
        salidaAudio.setSampleBufferDelegate(self, queue: cola)
        guard sesionAudio.canAddOutput(salidaAudio) else { return false }
        sesionAudio.addOutput(salidaAudio)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sesion-\(Int(Date().timeIntervalSince1970)).mp4")
        guard let esc = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let ajustesVideo: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 720, AVVideoHeightKey: 1280,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000]
        ]
        let ev = AVAssetWriterInput(mediaType: .video, outputSettings: ajustesVideo)
        ev.expectsMediaDataInRealTime = true
        let ad = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: ev,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 720,
                kCVPixelBufferHeightKey as String: 1280])
        let ajustesAudio: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000]
        let ea = AVAssetWriterInput(mediaType: .audio, outputSettings: ajustesAudio)
        ea.expectsMediaDataInRealTime = true
        guard esc.canAdd(ev), esc.canAdd(ea) else { return false }
        esc.add(ev); esc.add(ea)
        escritor = esc; entradaVideo = ev; adaptador = ad; entradaAudio = ea
        urlSalida = url
        inicioPared = Date()
        inicioHost = CMClockGetTime(CMClockGetHostTimeClock())
        ultimoPTS = .negativeInfinity
        guard esc.startWriting() else { return false }
        esc.startSession(atSourceTime: .zero)
        sesionAudio.startRunning()
        grabando = true
        return true
    }

    func anadirFrame(jpeg: Data) {
        let pts = CMTime(seconds: Date().timeIntervalSince(inicioPared), preferredTimescale: 600)
        cola.async {
            guard self.grabando, let ev = self.entradaVideo, ev.isReadyForMoreMediaData,
                  let ad = self.adaptador, pts > self.ultimoPTS,
                  let imagen = CIImage(data: jpeg) else { return }
            // Recorte centrado a 720x1280 (9:16)
            let escala = max(720 / imagen.extent.width, 1280 / imagen.extent.height)
            let escalada = imagen.transformed(by: CGAffineTransform(scaleX: escala, y: escala))
            let x = (escalada.extent.width - 720) / 2 - escalada.extent.origin.x
            let y = (escalada.extent.height - 1280) / 2 - escalada.extent.origin.y
            let recortada = escalada.cropped(to: CGRect(x: x, y: y, width: 720, height: 1280))
                .transformed(by: CGAffineTransform(translationX: -x, y: -y))
            var buffer: CVPixelBuffer?
            if let pool = ad.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            }
            guard let buffer else { return }
            self.contextoCI.render(recortada, to: buffer)
            if ad.append(buffer, withPresentationTime: pts) { self.ultimoPTS = pts }
        }
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard grabando, let ea = entradaAudio, ea.isReadyForMoreMediaData else { return }
        let ptsOriginal = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let pts = CMTimeSubtract(ptsOriginal, inicioHost)
        guard pts >= .zero else { return }
        var copia: CMSampleBuffer?
        var tiempo = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateCopyWithNewTiming(
                allocator: nil, sampleBuffer: sampleBuffer,
                sampleTimingEntryCount: 1, sampleTimingArray: &tiempo,
                sampleBufferOut: &copia) == noErr, let copia else { return }
        ea.append(copia)
    }

    func parar(fin: @escaping (Bool) -> Void) {
        cola.async {
            guard self.grabando, let esc = self.escritor, let url = self.urlSalida else {
                fin(false); return
            }
            self.grabando = false
            self.sesionAudio.stopRunning()
            self.entradaVideo?.markAsFinished()
            self.entradaAudio?.markAsFinished()
            esc.finishWriting {
                guard esc.status == .completed else { fin(false); return }
                PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } completionHandler: { ok, _ in fin(ok) }
            }
        }
    }
}
