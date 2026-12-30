import SwiftUI
import AVFoundation
import Network
import CoreImage
import UIKit
import Photos
import Accelerate
import AVKit

@main
struct MultiCamApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

func cargarLogoViper() -> UIImage? {
    if let ruta = Bundle.main.path(forResource: "logo-viper33", ofType: "png") {
        return UIImage(contentsOfFile: ruta)
    }
    return UIImage(named: "logo-viper33")
}

let doradoViper = Color(red: 0.85, green: 0.65, blue: 0.25)

// View.bold() es iOS 16; en Mac Catalyst iOS 15 (macOS 12) se omite.
extension View {
    @ViewBuilder func negrita() -> some View {
        if #available(iOS 16.0, *) { self.bold() } else { self }
    }
    @ViewBuilder func trackingViper(_ valor: CGFloat) -> some View {
        if #available(iOS 16.0, *) { self.tracking(valor) } else { self }
    }
}

// videoRotationAngle es iOS 17; la versión Mac (Catalyst) baja a iOS 15
// (= macOS 12, el Mac de Jose) y ahí se usa la orientación clásica.
extension AVCaptureConnection {
    func ponerAnguloVideo(_ angulo: CGFloat) {
        if #available(iOS 17.0, *) {
            if isVideoRotationAngleSupported(angulo) {
                videoRotationAngle = angulo
            }
        } else if isVideoOrientationSupported {
            switch angulo {
            case 0: videoOrientation = .landscapeRight
            case 180: videoOrientation = .landscapeLeft
            case 270: videoOrientation = .portraitUpsideDown
            default: videoOrientation = .portrait
            }
        }
    }
}

struct ContentView: View {
    @State private var rol: String? = nil
    var body: some View {
        if rol == "camara" { CamaraView { rol = nil } }
        else if rol == "realizador" { RealizadorView { rol = nil } }
        else {
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.07),
                                        Color(red: 0.10, green: 0.08, blue: 0.04)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                VStack(spacing: 22) {
                    if let logo = cargarLogoViper() {
                        Image(uiImage: logo).resizable().scaledToFit()
                            .frame(maxWidth: 340)
                    }
                    Text("VIPER33 LIVE")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .trackingViper(4).foregroundStyle(.white)
                    Text("Estudio multicámara para DJs")
                        .font(.subheadline).foregroundStyle(.gray)
                    Text("Dos o tres iPhones como cámaras, tu mesa como sonido,\nlogo, beat y directo a redes. Sin suscripción.")
                        .font(.subheadline).foregroundStyle(.gray)
                        .multilineTextAlignment(.center)
                    Spacer().frame(height: 8)
                    Button { rol = "camara" } label: {
                        Label("Soy una cámara", systemImage: "video.fill")
                            .font(.title3).negrita().frame(maxWidth: 420)
                            .padding(.vertical, 16)
                    }
                    .background(Color.white.opacity(0.10))
                    .foregroundStyle(.white).cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1))
                    Button { rol = "realizador" } label: {
                        Label("Soy el realizador", systemImage: "slider.horizontal.3")
                            .font(.title3).negrita().frame(maxWidth: 420)
                            .padding(.vertical, 16)
                    }
                    .background(doradoViper)
                    .foregroundStyle(.black).cornerRadius(16)
                }.padding(28)
            }
            .preferredColorScheme(.dark)
        }
    }
}

// MARK: - Realizador (iPad): cámaras por Bonjour + compositor de efectos
// El compositor genera el programa una sola vez y alimenta a la vez la
// pantalla y la grabación: todo efecto se ve y se graba.

struct Transicion {
    var desde: String
    var tipo: String
    var inicio: Date
    var duracion: Double
}

struct StickerPuesto: Identifiable, Codable {
    var id = UUID()
    var indice: Int
    var x: Double = 0.5
    var y: Double = 0.42
    var escala: Double = 1.0
    var fase: Double = Double.random(in: 0..<(2 * Double.pi))
}

// Posicion y tamano de un overlay (normalizados 0-1): sistema comun
// para logo, marca, espectro, VU, contador y rotulo. Se recuerda.
struct OverlayPos: Codable {
    var x: Double
    var y: Double
    var escala: Double = 1.0
}

final class RealizadorModelo: ObservableObject {
    @Published var imagenes: [String: UIImage] = [:]
    @Published var nombres: [String: String] = [:]
    @Published var programa: String? = nil
    @Published var programaImagen: UIImage? = nil
    @Published var grabando = false
    @Published var segundosGrabacion = 0
    @Published var mensaje: String? = nil
    @Published var bpm = 0
    // Directo a redes (RTMP) y control desde el reloj
    @Published var enDirecto = false
    @Published var estadoDirecto: String? = nil
    @Published var destinoDirecto: String =
        UserDefaults.standard.string(forKey: "destinoDirecto") ?? "TikTok" {
        didSet { UserDefaults.standard.set(destinoDirecto, forKey: "destinoDirecto") } }
    private let emisor = EmisorRTMP()
    private let controlRemoto = ControlRemotoRealizador()
    // Fase A: confianza en cabina (semáforo, audio protegido, perfiles)
    @Published var nivelAudioDB: Double = -60
    @Published var picoAudioDB: Double = -60
    @Published var clippingAudio = false
    @Published var fuenteAudio = "Buscando entrada de audio…"
    @Published var fuenteEsUSB = false
    @Published var proteccionAudio: Bool =
        UserDefaults.standard.object(forKey: "proteccionAudio") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(proteccionAudio, forKey: "proteccionAudio")
            monitor.proteccionActiva = proteccionAudio
        }
    }
    @Published var pruebaAudioEnCurso = false
    @Published var segundosPruebaAudio = 0
    @Published var resultadoPruebaAudio: String? = nil
    @Published var pruebaAudioOK: Bool? = nil
    @Published var momentos: [MomentoMarcado] = []
    @Published var nombresPlano: [String: String] = {
        if let datos = UserDefaults.standard.data(forKey: "nombresPlano"),
           let guardados = try? JSONDecoder().decode(
               [String: String].self, from: datos) { return guardados }
        return [:]
    }() {
        didSet {
            if let datos = try? JSONEncoder().encode(nombresPlano) {
                UserDefaults.standard.set(datos, forKey: "nombresPlano")
            }
        }
    }
    @Published var espacioLibreGB: Double = 0
    @Published var redWifiOK = false
    @Published var redDescripcion = ""
    @Published var ultimaImagenCamara: [String: Date] = [:]
    @Published var autoBeatFrases: Int =
        UserDefaults.standard.object(forKey: "autoBeatFrases") as? Int ?? 8 {
        didSet { UserDefaults.standard.set(autoBeatFrases, forKey: "autoBeatFrases") }
    }
    @Published var fotoEncuadre: UIImage? = RealizadorModelo.cargarFotoEncuadre()
    @Published var mostrarFotoEncuadre = false
    private var grabacionPorDirecto = false
    private var dropInicio: Date? = nil
    private var temporizadorSemaforo: Timer?
    private var monitorRed: NWPathMonitor?
    private var pruebaPicoMax: Double = -60
    private var pruebaSumaNivel: Double = 0
    private var pruebaMuestras = 0
    private var pruebaClips = 0
    private var temporizadorPrueba: Timer?

    static func urlFotoEncuadre() -> URL {
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("encuadre-viper33.jpg")
    }
    static func cargarFotoEncuadre() -> UIImage? {
        UIImage(contentsOfFile: urlFotoEncuadre().path)
    }
    func guardarFotoEncuadre() {
        guard let img = programaImagen,
              let datos = img.jpegData(compressionQuality: 0.85) else {
            mensaje = "⚠️ Aún no hay imagen de programa"
            return
        }
        try? datos.write(to: Self.urlFotoEncuadre())
        fotoEncuadre = img
        mensaje = "✅ Encuadre guardado para montar igual"
    }
    // Efectos (fase 1)
    @Published var transicionTipo = "Stinger"
    @Published var layout = "Solo"
    @Published var partidaVertical = true   // Partida: true = lienzo vertical, cámaras arriba/abajo; false = lienzo horizontal, lado a lado
    private var grabacionAncho: Int? = nil   // lienzo fijado al empezar a grabar
    private var grabacionAlto: Int? = nil
    // Opciones de Jose, recordadas entre sesiones
    @Published var cuentaAtrasActiva: Bool =
        UserDefaults.standard.object(forKey: "cuentaAtras") as? Bool ?? true {
        didSet { UserDefaults.standard.set(cuentaAtrasActiva, forKey: "cuentaAtras") } }
    @Published var contadorBeatsVisible: Bool =
        UserDefaults.standard.object(forKey: "contadorBeats") as? Bool ?? false {
        didSet { UserDefaults.standard.set(contadorBeatsVisible, forKey: "contadorBeats") } }
    @Published var vuVisible: Bool =
        UserDefaults.standard.object(forKey: "vuMeters") as? Bool ?? false {
        didSet { UserDefaults.standard.set(vuVisible, forKey: "vuMeters") } }
    @Published var corteAutomatico: Bool =
        UserDefaults.standard.object(forKey: "corteAutomatico") as? Bool ?? false {
        didSet { UserDefaults.standard.set(corteAutomatico, forKey: "corteAutomatico") } }
    @Published var marcaVisible: Bool =
        UserDefaults.standard.object(forKey: "marcaViper") as? Bool ?? false {
        didSet { UserDefaults.standard.set(marcaVisible, forKey: "marcaViper") } }
    @Published var formatoGrabacion: String =
        UserDefaults.standard.string(forKey: "formatoGrabacion") ?? "Auto" {
        didSet { UserDefaults.standard.set(formatoGrabacion, forKey: "formatoGrabacion") } }
    @Published var enCuentaAtras = false
    private var cuentaAtrasInicio: Date? = nil
    private var contadorGolpes = 0
    private var ultimoAnclaContada: Date? = nil
    private var ultimoCorteAutomatico = Date.distantPast
    // Overlays colocables: posicion/tamano por clave, recordados
    @Published var overlays: [String: OverlayPos] = RealizadorModelo.cargarOverlays() {
        didSet { RealizadorModelo.guardarOverlays(overlays) } }
    @Published var overlaySeleccionado: String? = nil
    static let overlaysPorDefecto: [String: OverlayPos] = [
        "logo": OverlayPos(x: 0.845, y: 0.075),
        "marca": OverlayPos(x: 0.155, y: 0.045),
        "espectro": OverlayPos(x: 0.5, y: 0.885),
        "vu": OverlayPos(x: 0.5, y: 0.80),
        "contador": OverlayPos(x: 0.5, y: 0.085),
        "rotulo": OverlayPos(x: 0.5, y: 0.915),
    ]
    static func cargarOverlays() -> [String: OverlayPos] {
        if let datos = UserDefaults.standard.data(forKey: "overlaysViper"),
           let guardados = try? JSONDecoder().decode(
               [String: OverlayPos].self, from: datos) {
            return overlaysPorDefecto.merging(guardados) { _, g in g }
        }
        return overlaysPorDefecto
    }
    static func guardarOverlays(_ o: [String: OverlayPos]) {
        if let datos = try? JSONEncoder().encode(o) {
            UserDefaults.standard.set(datos, forKey: "overlaysViper")
        }
    }
    func overlay(_ clave: String) -> OverlayPos {
        overlays[clave] ?? Self.overlaysPorDefecto[clave]
            ?? OverlayPos(x: 0.5, y: 0.5)
    }
    func moverOverlay(_ clave: String, x: Double, y: Double) {
        var o = overlay(clave)
        o.x = min(0.98, max(0.02, x)); o.y = min(0.98, max(0.02, y))
        overlays[clave] = o
        overlaySeleccionado = clave; stickerSeleccionado = nil
    }
    func escalarOverlay(_ clave: String, factor: Double) {
        var o = overlay(clave)
        o.escala = min(2.6, max(0.3, o.escala * factor))
        overlays[clave] = o
        overlaySeleccionado = clave; stickerSeleccionado = nil
    }
    func ocultarOverlay(_ clave: String) {
        switch clave {
        case "logo": logoVisible = false
        case "marca": marcaVisible = false
        case "espectro": espectroVisible = false
        case "vu": vuVisible = false
        case "contador": contadorBeatsVisible = false
        case "rotulo": rotuloVisible = false
        default: break
        }
        if overlaySeleccionado == clave { overlaySeleccionado = nil }
    }
    @Published var filtro = "Natural"
    @Published var logoVisible = true
    @Published var rotuloVisible = true
    @Published var beatActivo = false
    // Ajuste fino de sincronía del beat en ms (+ retrasa el efecto para
    // igualarlo a la imagen, que llega por wifi con retardo). Guardado.
    @Published var ajusteBeatMs: Double =
        UserDefaults.standard.object(forKey: "ajusteBeatMs") as? Double ?? 80 {
        didSet {
            UserDefaults.standard.set(ajusteBeatMs, forKey: "ajusteBeatMs")
            monitor.ajusteSegundos = ajusteBeatMs / 1000
        monitor.proteccionActiva = proteccionAudio
        monitor.alNivelAudio = { [weak self] nivel, pico, clip, fuente, esUSB in
            DispatchQueue.main.async {
                guard let self else { return }
                self.nivelAudioDB = nivel
                self.picoAudioDB = pico
                self.clippingAudio = clip
                self.fuenteAudio = fuente
                self.fuenteEsUSB = esUSB
                if self.pruebaAudioEnCurso {
                    self.pruebaPicoMax = max(self.pruebaPicoMax, pico)
                    if nivel > -55 {
                        self.pruebaSumaNivel += nivel
                        self.pruebaMuestras += 1
                    }
                    if clip { self.pruebaClips += 1 }
                }
            }
        }
        arrancarSemaforo()
        }
    }
    @Published var espectroVisible = true
    @Published var empujeActivo = false
    @Published var zoomNivel: Double = 1.0
    @Published var tituloTema = ""
    @Published var rotaciones: [String: Int] = [:]
    @Published var espejos: [String: Bool] = [:]
    @Published var ondaRekordbox = true
    // Stickers puestos sobre el programa (posicion normalizada 0-1).
    // Puede haber varios a la vez, cada uno movible entre mitades.
    @Published var stickersPuestos: [StickerPuesto] = {
        if let datos = UserDefaults.standard.data(forKey: "stickersPuestos"),
           let guardados = try? JSONDecoder().decode(
               [StickerPuesto].self, from: datos) { return guardados }
        return []
    }() {
        didSet {
            if let datos = try? JSONEncoder().encode(stickersPuestos) {
                UserDefaults.standard.set(datos, forKey: "stickersPuestos")
            }
        }
    }
    @Published var stickerSeleccionado: UUID? = nil
    // Animacion de stickers: opcion de Jose, recordada entre sesiones.
    // Apagada = todos quietos (los animados en su frame fijo);
    // encendida = los animados se animan y los fijos se balancean suave.
    @Published var animarStickers: Bool =
        UserDefaults.standard.object(forKey: "animarStickers") as? Bool ?? true {
        didSet { UserDefaults.standard.set(animarStickers, forKey: "animarStickers") }
    }
    private var cacheStickers: [Int: UIImage] = [:]
    private var cacheFrames: [Int: [UIImage]] = [:]
    static let stickersAnimados: [Int: Double] = [4: 10, 5: 24, 27: 24]  // indice: fps

    func imagenSticker(_ indice: Int) -> UIImage? {
        if let img = cacheStickers[indice] { return img }
        let nombre = String(format: "sticker-%02d", indice)
        var img = UIImage(named: nombre)
        if img == nil, let url = Bundle.main.url(forResource: nombre,
                withExtension: "png", subdirectory: "Stickers") {
            img = UIImage(contentsOfFile: url.path)
        }
        if img == nil, let url = Bundle.main.url(forResource: nombre,
                withExtension: "png") {
            img = UIImage(contentsOfFile: url.path)
        }
        if let img { cacheStickers[indice] = img }
        return img
    }

    // Frames del WebP animado original, extraidos a Stickers/anim-XX/fNN.png
    func framesSticker(_ indice: Int) -> [UIImage] {
        if let f = cacheFrames[indice] { return f }
        var frames: [UIImage] = []
        // Nombres unicos s04f00.png, s05f00.png, s27f00.png: Xcode aplana
        // las carpetas y los f00.png repetidos daban error de compilacion
        let prefijo = String(format: "s%02df", indice)
        if let urls = Bundle.main.urls(forResourcesWithExtension: "png",
                                       subdirectory: nil) {
            frames = urls.filter { $0.lastPathComponent.hasPrefix(prefijo) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .compactMap { UIImage(contentsOfFile: $0.path) }
        }
        cacheFrames[indice] = frames
        return frames
    }

    // Imagen a dibujar ahora: frame animado si toca, si no el fijo.
    func imagenStickerAhora(_ indice: Int, tiempo: Double) -> UIImage? {
        if animarStickers, let fps = Self.stickersAnimados[indice] {
            let frames = framesSticker(indice)
            if !frames.isEmpty {
                let i = Int(tiempo * fps) % frames.count
                return frames[max(0, i)]
            }
        }
        return imagenSticker(indice)
    }

    func ponerSticker(_ indice: Int) {
        // Cascada suave para que varios no caigan exactamente encima
        let n = Double(stickersPuestos.count % 5)
        var nuevo = StickerPuesto(indice: indice)
        nuevo.x = min(0.85, 0.5 + (n - 1) * 0.07)
        nuevo.y = min(0.8, 0.42 + (n - 1) * 0.05)
        stickersPuestos.append(nuevo)
        stickerSeleccionado = nuevo.id
    }
    func quitarSticker(id: UUID) {
        stickersPuestos.removeAll { $0.id == id }
        if stickerSeleccionado == id {
            stickerSeleccionado = stickersPuestos.last?.id
        }
    }
    func quitarStickerSeleccionado() {
        if let id = stickerSeleccionado { quitarSticker(id: id) }
    }
    func quitarTodosStickers() {
        stickersPuestos = []
        stickerSeleccionado = nil
    }
    func moverSticker(id: UUID, x: Double, y: Double) {
        guard let i = stickersPuestos.firstIndex(where: { $0.id == id }) else { return }
        // Libre por todo el programa: puede cruzar de una mitad a otra
        stickersPuestos[i].x = min(0.98, max(0.02, x))
        stickersPuestos[i].y = min(0.98, max(0.02, y))
        stickerSeleccionado = id
    }
    func escalarSticker(id: UUID, factor: Double) {
        guard let i = stickersPuestos.firstIndex(where: { $0.id == id }) else { return }
        stickersPuestos[i].escala = min(3.2, max(0.25, stickersPuestos[i].escala * factor))
        stickerSeleccionado = id
    }
    func escalarStickerSeleccionado(_ factor: Double) {
        if let id = stickerSeleccionado { escalarSticker(id: id, factor: factor) }
    }
    private var historialOnda: [MuestraOnda] = []
    private var ultimaMuestraOnda = Date.distantPast
    private let candadoRotaciones = NSLock()

    private let grabador = Grabador()
    private let monitor = MonitorAudio()
    private var temporizador: Timer?
    private var bucle: Timer?
    private var navegador: NWBrowser?
    private var conexiones: [String: NWConnection] = [:]
    private var extremos: [String: NWEndpoint] = [:]
    private let cola = DispatchQueue(label: "realizador.red")
    private let colaComponer = DispatchQueue(label: "realizador.compositor")
    private var componiendo = false
    private var contadores: [String: Int] = [:]
    private var cacheFiltro: [String: (n: Int, filtro: String, cg: CGImage)] = [:]
    private let contextoCI = CIContext(options: [.useSoftwareRenderer: false])
    private var transicion: Transicion? = nil
    private var introInicio: Date? = nil
    private var rotuloDesde = Date()
    private var espectro: [Float] = Array(repeating: 0, count: 24)
    // PLL de beat: ancla = instante de un golpe ya corregido por el ajuste,
    // periodo = segundos entre golpes. El compositor extrapola los golpes
    // siguientes y dispara el efecto justo en el golpe, no tras detectarlo.
    private var beatAncla = Date.distantPast
    private var beatPeriodo: Double = 0
    private var beatValidoHasta = Date.distantPast
    private lazy var logo: UIImage? = cargarLogoViper()

    func arrancar() {
        UIApplication.shared.isIdleTimerDisabled = true
        monitor.alRecibirAudio = { [weak self] buffer in
            self?.grabador.anadirAudio(buffer)
            self?.emisor.anadirAudio(buffer)
        }
        emisor.alCambiarEstado = { [weak self] texto, vivo in
            DispatchQueue.main.async {
                self?.estadoDirecto = texto
                self?.enDirecto = vivo
            }
        }
        controlRemoto.alRecibirOrden = { [weak self] orden in
            self?.ejecutarOrden(orden)
        }
        controlRemoto.arrancar()
        // Si el realizador es un iPhone emparejado con el reloj,
        // las ordenes llegan directas por WatchConnectivity.
        PuenteReloj.compartido.alRecibirOrden = { [weak self] orden in
            self?.ejecutarOrden(orden)
        }
        PuenteReloj.compartido.activar()
        monitor.ajusteSegundos = ajusteBeatMs / 1000
        monitor.alAnalizar = { [weak self] espectro, bpm, muestra in
            guard let self else { return }
            self.espectro = espectro
            if Date().timeIntervalSince(self.ultimaMuestraOnda) > 0.05 {
                self.ultimaMuestraOnda = Date()
                self.historialOnda.append(muestra)
                if self.historialOnda.count > 240 {
                    self.historialOnda.removeFirst(self.historialOnda.count - 240)
                }
            }
            if bpm != self.bpm { DispatchQueue.main.async { self.bpm = bpm } }
        }
        monitor.alBeat = { [weak self] ancla, periodo, validoHasta in
            guard let self else { return }
            self.beatAncla = ancla
            self.beatPeriodo = periodo
            self.beatValidoHasta = validoHasta
            // Contador de beats/compases y corte automatico al ritmo:
            // cada onset enganchado suma los golpes transcurridos
            guard periodo > 0, validoHasta > Date() else { return }
            DispatchQueue.main.async {
                if let ultima = self.ultimoAnclaContada {
                    let diff = ancla.timeIntervalSince(ultima)
                    guard diff > periodo * 0.5 else { return }
                    self.contadorGolpes += max(1, Int((diff / periodo).rounded()))
                } else {
                    self.contadorGolpes += 1
                }
                self.ultimoAnclaContada = ancla
                // Corte automatico: solo en inicio de frase de 8 golpes
                // (golpe fuerte) y con minimo de 4 s entre cortes
                if self.corteAutomatico,
                   self.contadorGolpes % max(1, self.autoBeatFrases) == 0,
                   Date().timeIntervalSince(self.ultimoCorteAutomatico) > 4,
                   self.imagenes.count > 1, let actual = self.programa {
                    let claves = self.imagenes.keys.sorted()
                    if let i = claves.firstIndex(of: actual) {
                        self.ultimoCorteAutomatico = Date()
                        self.cambiarPrograma(claves[(i + 1) % claves.count])
                    }
                }
            }
        }
        monitor.arrancar { [weak self] ok in
            if !ok {
                DispatchQueue.main.async {
                    self?.mensaje = "⚠️ Sin micrófono: no habrá sonido, beat ni espectro"
                }
            }
        }
        bucle = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.componer()
        }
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
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.arrancarRed() }
            }
        }
        nav.start(queue: cola)
    }

    private func arrancarRed() {
        navegador?.cancel()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let nav = NWBrowser(for: .bonjour(type: "_multicam._tcp", domain: nil), using: params)
        navegador = nav
        nav.browseResultsChangedHandler = { [weak self] resultados, _ in
            guard let self else { return }
            for r in resultados {
                if case let .service(nombre, _, _, _) = r.endpoint {
                    self.extremos[nombre] = r.endpoint
                    DispatchQueue.main.async { self.nombres[nombre] = nombre }
                    if self.conexiones[nombre] == nil { self.conectar(nombre: nombre) }
                }
            }
        }
        nav.start(queue: cola)
    }

    func parar() {
        bucle?.invalidate(); bucle = nil
        temporizadorSemaforo?.invalidate(); temporizadorSemaforo = nil
        temporizadorPrueba?.invalidate(); temporizadorPrueba = nil
        pruebaAudioEnCurso = false
        monitorRed?.cancel(); monitorRed = nil
        grabacionPorDirecto = false
        emisor.parar()
        enDirecto = false
        controlRemoto.parar()
        monitor.parar()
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

    // Giro manual de la imagen recibida, por si una cámara llega volteada
    func rotarImagenManual(nombre: String) {
        candadoRotaciones.lock()
        rotaciones[nombre] = ((rotaciones[nombre] ?? 0) + 90) % 360
        candadoRotaciones.unlock()
    }

    private func rotacionManual(nombre: String) -> Int {
        candadoRotaciones.lock()
        defer { candadoRotaciones.unlock() }
        return rotaciones[nombre] ?? 0
    }

    private func imagenRotada(_ img: UIImage, grados: Int) -> UIImage {
        guard grados != 0, let cg = img.cgImage else { return img }
        let ci = CIImage(cgImage: cg)
        let rad = CGFloat(grados) * .pi / 180
        let transformada = ci.transformed(by: CGAffineTransform(rotationAngle: -rad))
        let extent = transformada.extent
        let movida = transformada.transformed(
            by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        guard let salida = contextoCI.createCGImage(movida, from: movida.extent)
        else { return img }
        return UIImage(cgImage: salida)
    }

    func alternarEspejo(nombre: String) {
        espejos[nombre] = !(espejos[nombre] ?? false)
    }

    func girar(nombre: String) {
        conexiones[nombre]?.send(content: Data([0x47]), completion: .contentProcessed { _ in })
    }

    func cambiarPrograma(_ clave: String) {
        guard clave != programa else { return }
        if let actual = programa, imagenes[actual] != nil, transicionTipo != "Corte" {
            let dur: Double
            switch transicionTipo {
            case "Stinger", "Giro 3D", "Pixel": dur = 0.7
            case "Explosión": dur = 0.8
            case "Vinilo": dur = 0.95
            case "Glitch": dur = 0.35
            case "RGB", "Destello", "Círculo", "Estela": dur = 0.55
            default: dur = 0.45
            }
            transicion = Transicion(desde: actual, tipo: transicionTipo,
                                    inicio: Date(), duracion: dur)
        }
        programa = clave
    }

    func rotuloCambiado() { rotuloDesde = Date() }

    func dimensionesLienzo() -> (ancho: CGFloat, alto: CGFloat) {
        if grabando, let a = grabacionAncho, let h = grabacionAlto {
            return (CGFloat(a), CGFloat(h))
        }
        switch formatoGrabacion {
        case "Vertical": return (720, 1280)
        case "Horizontal": return (1280, 720)
        case "Cuadrado": return (1080, 1080)
        default:
            if layout == "Partida" {
                return partidaVertical ? (720, 1280) : (1280, 720)
            }
            let img = programa.flatMap { imagenes[$0] }
            let horizontal = (img?.size.width ?? 720) > (img?.size.height ?? 1280)
            return horizontal ? (1280, 720) : (720, 1280)
        }
    }

    func alternarGrabacion() {
        if grabando, enDirecto, grabacionPorDirecto {
            // Directo + grabación local siempre: la local no se para
            // sola mientras se emite; se para al parar el directo.
            mensaje = "🔒 Grabación local protegida durante el directo"
            return
        }
        if grabando {
            grabando = false
            grabacionAncho = nil; grabacionAlto = nil
            temporizador?.invalidate(); temporizador = nil
            grabador.parar { [weak self] ok in
                DispatchQueue.main.async {
                    self?.mensaje = ok ? "✅ Sesión guardada en Fotos"
                                       : "⚠️ No se pudo guardar en Fotos"
                }
            }
        } else if enCuentaAtras {
            enCuentaAtras = false
            cuentaAtrasInicio = nil
            mensaje = "Cuenta atrás cancelada"
        } else if cuentaAtrasActiva {
            mensaje = nil
            enCuentaAtras = true
            cuentaAtrasInicio = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self, self.enCuentaAtras else { return }
                self.enCuentaAtras = false
                self.cuentaAtrasInicio = nil
                self.iniciarGrabacion()
            }
        } else {
            iniciarGrabacion()
        }
    }

    func empezarDirecto(urlServidor: String, clave: String) {
        let dims = dimensionesLienzo()
        estadoDirecto = "Conectando con \(destinoDirecto)…"
        emisor.arrancar(urlServidor: urlServidor, clave: clave,
                        ancho: Int(dims.ancho), alto: Int(dims.alto))
        // Directo + grabación local siempre a la vez: si la red o la
        // plataforma cortan (copyright incluido), la sesión queda
        // grabada en Fotos igualmente.
        if !grabando, !enCuentaAtras {
            grabacionPorDirecto = true
            iniciarGrabacion()
            mensaje = "⏺ Grabación local activada con el directo"
        }
    }

    func pararDirecto() {
        emisor.parar()
        enDirecto = false
        estadoDirecto = "Directo terminado"
        if grabacionPorDirecto {
            grabacionPorDirecto = false
            if grabando { alternarGrabacion() }
        }
    }

    // MARK: Fase A — semáforo, prueba de audio, momentos y drop

    private func arrancarSemaforo() {
        actualizarSemaforo()
        temporizadorSemaforo?.invalidate()
        temporizadorSemaforo = Timer.scheduledTimer(
            withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.actualizarSemaforo()
        }
        monitorRed?.cancel()
        let monitor = NWPathMonitor()
        monitorRed = monitor
        monitor.pathUpdateHandler = { [weak self] camino in
            DispatchQueue.main.async {
                guard let self else { return }
                self.redWifiOK = camino.status == .satisfied
                    && camino.usesInterfaceType(.wifi)
                self.redDescripcion = camino.status == .satisfied
                    ? (self.redWifiOK ? "Wifi conectado" : "Red sin wifi")
                    : "Sin red"
            }
        }
        monitor.start(queue: cola)
    }

    private func actualizarSemaforo() {
        if let atributos = try? FileManager.default.attributesOfFileSystem(
            forPath: NSHomeDirectory()),
           let libre = atributos[.systemFreeSize] as? NSNumber {
            espacioLibreGB = libre.doubleValue / 1_000_000_000
        }
        let fuente = monitor.fuenteActual()
        if !pruebaAudioEnCurso {
            fuenteAudio = fuente.0
            fuenteEsUSB = fuente.1
        }
    }

    func empezarPruebaAudio() {
        guard !pruebaAudioEnCurso else { return }
        pruebaAudioEnCurso = true
        segundosPruebaAudio = 0
        resultadoPruebaAudio = nil
        pruebaAudioOK = nil
        pruebaPicoMax = -60
        pruebaSumaNivel = 0
        pruebaMuestras = 0
        pruebaClips = 0
        temporizadorPrueba?.invalidate()
        temporizadorPrueba = Timer.scheduledTimer(
            withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.segundosPruebaAudio += 1
            if self.segundosPruebaAudio >= 10 {
                self.terminarPruebaAudio()
            }
        }
    }

    private func terminarPruebaAudio() {
        temporizadorPrueba?.invalidate(); temporizadorPrueba = nil
        pruebaAudioEnCurso = false
        let fuente = monitor.fuenteActual()
        fuenteAudio = fuente.0
        fuenteEsUSB = fuente.1
        let nivelMedio = pruebaMuestras > 0
            ? pruebaSumaNivel / Double(pruebaMuestras) : -60
        if !fuente.1 {
            pruebaAudioOK = false
            resultadoPruebaAudio = "❌ No entra por USB: se está usando \(fuente.0). Conecta la mesa por USB a este dispositivo y repite la prueba. Sin eso se graba el micro de sala."
        } else if pruebaMuestras < 20 || pruebaPicoMax < -45 {
            pruebaAudioOK = false
            resultadoPruebaAudio = "❌ USB conectado (\(fuente.0)) pero casi sin señal: pico \(Int(pruebaPicoMax)) dB. Sube el volumen de salida de la mesa o revisa que el USB de la Opus Quad manda audio."
        } else if pruebaClips > 0 || pruebaPicoMax > -1 {
            pruebaAudioOK = false
            resultadoPruebaAudio = "⚠️ Señal demasiado alta: pico \(Int(pruebaPicoMax)) dB y saturación. Baja un poco la salida de la mesa; el limitador protege, pero la mesa no debe llegar saturada."
        } else if nivelMedio < -34 {
            pruebaAudioOK = false
            resultadoPruebaAudio = "⚠️ Señal baja: nivel medio \(Int(nivelMedio)) dB, pico \(Int(pruebaPicoMax)) dB. Sube la salida de la mesa hasta picos entre -12 y -6 dB."
        } else {
            pruebaAudioOK = true
            resultadoPruebaAudio = "✅ Audio de mesa correcto por USB (\(fuente.0)): pico \(Int(pruebaPicoMax)) dB, nivel medio \(Int(nivelMedio)) dB, sin saturar. A grabar."
        }
    }

    func marcarMomento() {
        let plano = programa.map { nombrePlano($0) } ?? "—"
        momentos.append(MomentoMarcado(
            fecha: Date(),
            segundosGrabacion: grabando ? segundosGrabacion : nil,
            plano: plano))
        mensaje = grabando
            ? "⭐ Momento \(momentos.count) marcado en \(String(format: "%02d:%02d", segundosGrabacion / 60, segundosGrabacion % 60))"
            : "⭐ Momento \(momentos.count) marcado (sin grabar)"
    }

    func lanzarDrop() {
        dropInicio = Date()
        mensaje = "💥 DROP"
    }

    // Ordenes del Apple Watch (via iPhone camara o directas)
    func ejecutarOrden(_ orden: String) {
        let claves = imagenes.keys.sorted()
        switch orden {
        case "CAM1", "CAM2", "CAM3":
            let i = Int(orden.suffix(1)).map { $0 - 1 } ?? 0
            if claves.indices.contains(i) { cambiarPrograma(claves[i]) }
        case "SIGUIENTE":
            if let actual = programa, claves.count > 1,
               let i = claves.firstIndex(of: actual) {
                cambiarPrograma(claves[(i + 1) % claves.count])
            }
        case "TRANSICION":
            let tipos = ["Stinger", "Vinilo", "Explosión", "Glitch",
                         "Fundido", "Zoom", "Corte"]
            if let i = tipos.firstIndex(of: transicionTipo) {
                transicionTipo = tipos[(i + 1) % tipos.count]
            } else {
                transicionTipo = "Stinger"
            }
            mensaje = "Transición: \(transicionTipo)"
        case "GRABAR":
            alternarGrabacion()
        case "MARCAR":
            marcarMomento()
        case "DROP":
            lanzarDrop()
        default:
            break
        }
    }

    private func iniciarGrabacion() {
        mensaje = nil
        let dims = dimensionesLienzo()
        grabacionAncho = Int(dims.ancho); grabacionAlto = Int(dims.alto)
        grabador.arrancar(ancho: Int(dims.ancho),
                          alto: Int(dims.alto)) { [weak self] ok in
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    self.grabando = true
                    self.introInicio = Date()
                    self.rotuloDesde = Date().addingTimeInterval(2.0)
                    self.segundosGrabacion = 0
                    self.temporizador = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                        self.segundosGrabacion += 1
                    }
                } else {
                    self.grabacionAncho = nil; self.grabacionAlto = nil
                    self.mensaje = "⚠️ Sin permiso de Fotos"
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
                guard let jpeg, let cruda = UIImage(data: jpeg) else { con.cancel(); return }
                let img = self.imagenRotada(cruda,
                                            grados: self.rotacionManual(nombre: nombre))
                DispatchQueue.main.async {
                    self.imagenes[nombre] = img
                    self.ultimaImagenCamara[nombre] = Date()
                    self.contadores[nombre, default: 0] += 1
                    if self.programa == nil { self.programa = nombre }
                }
                self.leerCabecera(nombre: nombre, con: con)
            }
        }
    }

    // MARK: Compositor

    private func imagenFiltrada(_ clave: String, _ img: UIImage, _ n: Int) -> CGImage? {
        if filtro == "Natural" { return img.cgImage }
        if let c = cacheFiltro[clave], c.n == n, c.filtro == filtro { return c.cg }
        guard let ci = CIImage(image: img) else { return img.cgImage }
        var salida = ci
        switch filtro {
        case "Neón":
            salida = ci.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.7, kCIInputContrastKey: 1.15,
                kCIInputBrightnessKey: 0.02])
                .applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: 0.15])
        case "Dorado":
            salida = ci.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.15, kCIInputContrastKey: 1.08])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1.12, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 1.0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0.82, w: 0)])
                .applyingFilter("CIVignette", parameters: [
                    kCIInputIntensityKey: 0.7, kCIInputRadiusKey: 1.6])
        case "B/N":
            salida = ci.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.0, kCIInputContrastKey: 1.25])
        default: break
        }
        let cg = contextoCI.createCGImage(salida, from: salida.extent) ?? img.cgImage
        if let cg { cacheFiltro[clave] = (n, filtro, cg) }
        return cg
    }

    // Efectos de transición con CoreImage. Se aplican solo durante el
    // cambio de cámara (0,35-0,7 s) sobre la imagen ya filtrada.
    private func imagenPixelada(_ cg: CGImage, escala: CGFloat) -> CGImage {
        guard escala > 1.5 else { return cg }
        let ci = CIImage(cgImage: cg)
        let salida = ci.applyingFilter("CIPixellate", parameters: [
            kCIInputScaleKey: escala,
            kCIInputCenterKey: CIVector(x: ci.extent.midX, y: ci.extent.midY)])
            .cropped(to: ci.extent)
        return contextoCI.createCGImage(salida, from: ci.extent) ?? cg
    }

    private func imagenCanal(_ cg: CGImage, rojo: Bool) -> CGImage {
        let ci = CIImage(cgImage: cg)
        let cero = CIVector(x: 0, y: 0, z: 0, w: 0)
        let salida = ci.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": rojo ? CIVector(x: 1, y: 0, z: 0, w: 0) : cero,
            "inputGVector": rojo ? cero : CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": rojo ? cero : CIVector(x: 0, y: 0, z: 1, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        return contextoCI.createCGImage(salida, from: ci.extent) ?? cg
    }

    private func imagenConEstela(_ cg: CGImage, radio: CGFloat) -> CGImage {
        guard radio > 1 else { return cg }
        let ci = CIImage(cgImage: cg)
        let salida = ci.applyingFilter("CIMotionBlur", parameters: [
            kCIInputRadiusKey: radio, kCIInputAngleKey: 0])
            .cropped(to: ci.extent)
        return contextoCI.createCGImage(salida, from: ci.extent) ?? cg
    }

    private func componer() {
        guard !componiendo, let clave = programa, let imgDestino = imagenes[clave] else { return }
        componiendo = true
        // Foto del estado para componer fuera del hilo principal
        let estado = (
            clave: clave, destino: imgDestino, nDestino: contadores[clave] ?? 0,
            imagenes: imagenes, contadores: contadores, transicion: transicion,
            layout: layout, partidaVertical: partidaVertical,
            lienzo: dimensionesLienzo(),
            filtro: filtro, logoVisible: logoVisible,
            rotuloVisible: rotuloVisible, titulo: tituloTema,
            beatActivo: beatActivo, espectroVisible: espectroVisible,
            empuje: empujeActivo, zoom: zoomNivel, espectro: espectro,
            beatAncla: beatAncla, beatPeriodo: beatPeriodo,
            beatValidoHasta: beatValidoHasta, introInicio: introInicio,
            rotuloDesde: rotuloDesde, grabando: grabando, espejos: espejos,
            historialOnda: historialOnda, ondaRekordbox: ondaRekordbox,
            stickers: stickersPuestos.compactMap { sp in
                imagenStickerAhora(sp.indice,
                                   tiempo: Date().timeIntervalSince1970)
                    .map { (img: $0, x: sp.x, y: sp.y, escala: sp.escala,
                            fase: sp.fase,
                            animado: Self.stickersAnimados[sp.indice] != nil) }
            },
            animarStickers: animarStickers, overlays: overlays,
            marcaVisible: marcaVisible, vuVisible: vuVisible,
            contadorBeatsVisible: contadorBeatsVisible,
            contadorGolpes: contadorGolpes,
            cuentaAtrasInicio: enCuentaAtras ? cuentaAtrasInicio : nil,
            dropInicio: dropInicio)
        colaComponer.async { [weak self] in
            guard let self else { return }
            let resultado = self.dibujarPrograma(estado)
            if estado.grabando, let cg = resultado.cgImage {
                self.grabador.anadirFrame(cgImage: cg)
            }
            if let cg = resultado.cgImage {
                self.emisor.anadirFrame(cgImage: cg)
            }
            DispatchQueue.main.async {
                self.programaImagen = resultado
                self.componiendo = false
                if let t = self.transicion,
                   Date().timeIntervalSince(t.inicio) >= t.duracion {
                    self.transicion = nil
                }
            }
        }
    }

    private typealias Estado = (
        clave: String, destino: UIImage, nDestino: Int,
        imagenes: [String: UIImage], contadores: [String: Int],
        transicion: Transicion?, layout: String, partidaVertical: Bool,
        lienzo: (ancho: CGFloat, alto: CGFloat), filtro: String,
        logoVisible: Bool, rotuloVisible: Bool, titulo: String,
        beatActivo: Bool, espectroVisible: Bool, empuje: Bool,
        zoom: Double, espectro: [Float], beatAncla: Date,
        beatPeriodo: Double, beatValidoHasta: Date,
        introInicio: Date?, rotuloDesde: Date, grabando: Bool,
        espejos: [String: Bool], historialOnda: [MuestraOnda],
        ondaRekordbox: Bool,
        stickers: [(img: UIImage, x: Double, y: Double, escala: Double,
                    fase: Double, animado: Bool)],
        animarStickers: Bool, overlays: [String: OverlayPos],
        marcaVisible: Bool, vuVisible: Bool,
        contadorBeatsVisible: Bool, contadorGolpes: Int,
        cuentaAtrasInicio: Date?, dropInicio: Date?)

    private func dibujarPrograma(_ e: Estado) -> UIImage {
        // Lienzo segun formato elegido (Auto/9:16/16:9/1:1); grabando,
        // el fijado al empezar. En Partida manda su selector de direccion.
        let W = e.lienzo.ancho
        let H = e.lienzo.alto
        let horizontal = W > H
        let partidaHorizontal = !e.partidaVertical
        let S = min(W, H) / 720   // escala para overlays en ambos formatos
        let ahora = Date()
        let dorado = UIColor(red: 0.85, green: 0.65, blue: 0.25, alpha: 1)
        guard let cgDestino = imagenFiltrada(e.clave, e.destino, e.nDestino) else {
            return e.destino
        }
        let otrasClaves = e.imagenes.keys.sorted().filter { $0 != e.clave }
        var cgOtras: [(clave: String, cg: CGImage)] = []
        for ok in otrasClaves.prefix(2) {
            if let oi = e.imagenes[ok],
               let cg = imagenFiltrada(ok, oi, e.contadores[ok] ?? 0) {
                cgOtras.append((ok, cg))
            }
        }
        let cgOtra = cgOtras.first?.cg
        let espejoPrograma = e.espejos[e.clave] ?? false
        let espejoDesde = e.transicion.flatMap { e.espejos[$0.desde] } ?? false
        var cgDesde: CGImage? = nil
        var progreso: CGFloat = 1
        if let t = e.transicion {
            progreso = CGFloat(min(1, ahora.timeIntervalSince(t.inicio) / t.duracion))
            if let di = e.imagenes[t.desde] {
                cgDesde = imagenFiltrada(t.desde, di, e.contadores[t.desde] ?? 0)
            }
        }
        // Zoom: nivel manual + empuje lento + pulso al beat
        var zoom = CGFloat(e.zoom)
        if e.empuje {
            let fase = ahora.timeIntervalSince1970.truncatingRemainder(dividingBy: 16) / 16
            zoom *= 1 + 0.12 * CGFloat(fase < 0.5 ? fase * 2 : 2 - fase * 2)
        }
        // Fase dentro del compás según el PLL: 0 = justo en el golpe.
        // Se mira 20 ms por delante para que el fotograma que se muestra
        // caiga sobre el golpe y no un fotograma después.
        var dtBeat = 99.0
        if e.beatPeriodo > 0, ahora < e.beatValidoHasta {
            let fase = ahora.addingTimeInterval(0.02)
                .timeIntervalSince(e.beatAncla)
            dtBeat = fase.truncatingRemainder(dividingBy: e.beatPeriodo)
            if dtBeat < 0 { dtBeat += e.beatPeriodo }
        }
        if e.beatActivo, dtBeat < 0.4 {
            zoom *= 1 + 0.05 * CGFloat(exp(-dtBeat * 8))
        }
        let introP: CGFloat? = e.introInicio.map {
            CGFloat(ahora.timeIntervalSince($0) / 2.0)
        }.flatMap { $0 < 1 ? $0 : nil }

        let formato = UIGraphicsImageRendererFormat()
        formato.scale = 1
        formato.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: W, height: H),
                                               format: formato)
        return renderer.image { ctx in
            let c = ctx.cgContext
            UIColor.black.setFill()
            c.fill(CGRect(x: 0, y: 0, width: W, height: H))

            func dibujar(_ cg: CGImage, en rect: CGRect, zoom: CGFloat = 1,
                          alfa: CGFloat = 1, ajusteCompleto: Bool = false,
                          espejo: Bool = false,
                          desplazamientoX: CGFloat = 0,
                          escalaX: CGFloat = 1, escalaY: CGFloat = 1,
                          inclinacion: CGFloat = 0,
                          mezcla: CGBlendMode = .normal) {
                c.saveGState()
                c.clip(to: rect)
                c.setAlpha(alfa)
                c.setBlendMode(mezcla)
                let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
                let escala = (ajusteCompleto
                    ? min(rect.width / iw, rect.height / ih)
                    : max(rect.width / iw, rect.height / ih)) * zoom
                let dw = iw * escala, dh = ih * escala
                // Transformación alrededor del centro (giro 3D, RGB, estela)
                c.translateBy(x: rect.midX + desplazamientoX, y: rect.midY)
                c.concatenate(CGAffineTransform(a: escalaX, b: inclinacion,
                                                c: 0, d: escalaY, tx: 0, ty: 0))
                // CGImage en contexto UIKit: voltear Y (y X si espejo)
                c.scaleBy(x: espejo ? -1 : 1, y: -1)
                c.draw(cg, in: CGRect(x: -dw / 2, y: -dh / 2, width: dw, height: dh))
                c.restoreGState()
            }
            // Imagen entera sin cortar: fondo ambiente oscurecido + primer plano ajustado
            func dibujarSinCorte(_ cg: CGImage, en rect: CGRect, zoom: CGFloat = 1,
                                 espejo: Bool = false) {
                dibujar(cg, en: rect, espejo: espejo)
                UIColor.black.withAlphaComponent(0.55).setFill()
                c.fill(rect)
                dibujar(cg, en: rect, zoom: zoom, ajusteCompleto: true, espejo: espejo)
            }
            let completo = CGRect(x: 0, y: 0, width: W, height: H)

            if let p = introP {
                // Intro con logo: negro, logo que crece, fundido al programa
                if p > 0.75 { dibujar(cgDestino, en: completo, zoom: zoom,
                                       alfa: (p - 0.75) / 0.25, espejo: espejoPrograma) }
                let alfaLogo = p < 0.15 ? p / 0.15 : (p > 0.75 ? 1 - (p - 0.75) / 0.25 : 1)
                if let logo {
                    let ancho = min(W * 0.82, 760 * S) * (0.92 + 0.08 * p)
                    let alto = ancho * logo.size.height / max(1, logo.size.width)
                    c.saveGState()
                    c.setAlpha(alfaLogo)
                    logo.draw(in: CGRect(x: (W - ancho) / 2, y: (H - alto) / 2 - 50 * S,
                                         width: ancho, height: alto))
                    c.restoreGState()
                }
                let texto = "VIPER33 LIVE" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 40 * S, weight: .bold),
                    .foregroundColor: dorado.withAlphaComponent(alfaLogo),
                    .kern: 8]
                let ts = texto.size(withAttributes: attrs)
                texto.draw(at: CGPoint(x: (W - ts.width) / 2, y: H / 2 + 240 * S),
                           withAttributes: attrs)
                return
            }

            // Base: transición o layout
            if let t = e.transicion, let desde = cgDesde, progreso < 1 {
                let p = progreso
                switch t.tipo {
                case "Fundido":
                    dibujar(desde, en: completo, zoom: zoom, espejo: espejoDesde)
                    dibujar(cgDestino, en: completo, zoom: zoom, alfa: p, espejo: espejoPrograma)
                case "Barrido":
                    dibujar(desde, en: completo, zoom: zoom, espejo: espejoDesde)
                    dibujar(cgDestino, en: CGRect(x: 0, y: 0, width: W * p, height: H),
                            zoom: zoom, espejo: espejoPrograma)
                    dorado.setFill()
                    c.fill(CGRect(x: W * p - 3, y: 0, width: 6, height: H))
                case "Zoom":
                    dibujar(desde, en: completo, zoom: zoom, espejo: espejoDesde)
                    dibujar(cgDestino, en: completo,
                            zoom: zoom * (1.3 - 0.3 * p), alfa: p, espejo: espejoPrograma)
                case "Flash":
                    dibujar(cgDestino, en: completo, zoom: zoom, espejo: espejoPrograma)
                    UIColor.white.withAlphaComponent(sin(p * .pi) * 0.95).setFill()
                    c.fill(completo)
                case "Glitch":
                    let fuerza = (1 - p) * 36
                    let tiras = 14
                    for i in 0..<tiras {
                        let y = H * CGFloat(i) / CGFloat(tiras)
                        let h = H / CGFloat(tiras)
                        let dx = CGFloat.random(in: -fuerza...fuerza)
                        dibujar(cgDestino,
                                en: CGRect(x: dx, y: y, width: W, height: h + 1),
                                zoom: zoom, espejo: espejoPrograma)
                    }
                    UIColor.red.withAlphaComponent(0.16 * (1 - p)).setFill()
                    c.fill(CGRect(x: 0, y: H * 0.3, width: W, height: 90))
                    UIColor.cyan.withAlphaComponent(0.16 * (1 - p)).setFill()
                    c.fill(CGRect(x: 0, y: H * 0.62, width: W, height: 70))
                case "Giro 3D":
                    // La imagen gira sobre su eje vertical: se estrecha
                    // hasta casi una línea dorada y se abre ya con la
                    // cámara nueva, con leve inclinación tipo perspectiva.
                    let giro = abs(cos(p * .pi))
                    let estrechez = max(0.03, giro)
                    let inclina = 0.10 * sin(p * .pi)
                    dibujar(p < 0.5 ? desde : cgDestino, en: completo, zoom: zoom,
                            espejo: p < 0.5 ? espejoDesde : espejoPrograma,
                            escalaX: estrechez,
                            escalaY: 1 - 0.06 * sin(p * .pi),
                            inclinacion: p < 0.5 ? inclina : -inclina)
                    if estrechez < 0.35 {
                        dorado.withAlphaComponent(0.9 * (1 - estrechez / 0.35)).setFill()
                        c.fill(CGRect(x: W / 2 - 3, y: 0, width: 6, height: H))
                    }
                case "Pixel":
                    // Mosaico que crece, cambia de cámara y se disuelve.
                    let bloque = 4 + 68 * sin(p * .pi)
                    dibujar(imagenPixelada(desde, escala: bloque), en: completo,
                            zoom: zoom, espejo: espejoDesde)
                    dibujar(imagenPixelada(cgDestino, escala: bloque), en: completo,
                            zoom: zoom, alfa: p, espejo: espejoPrograma)
                case "RGB":
                    // Aberración cromática: canales rojo y cian separados
                    // que convergen hasta encajar en la imagen nueva.
                    dibujar(desde, en: completo, zoom: zoom,
                            alfa: 1 - p, espejo: espejoDesde)
                    dibujar(cgDestino, en: completo, zoom: zoom,
                            alfa: p, espejo: espejoPrograma)
                    let separa = 46 * (1 - p) * (1 - p)
                    if separa > 1 {
                        dibujar(imagenCanal(cgDestino, rojo: true), en: completo,
                                zoom: zoom, alfa: 0.75 * (1 - p),
                                espejo: espejoPrograma,
                                desplazamientoX: -separa, mezcla: .screen)
                        dibujar(imagenCanal(cgDestino, rojo: false), en: completo,
                                zoom: zoom, alfa: 0.75 * (1 - p),
                                espejo: espejoPrograma,
                                desplazamientoX: separa, mezcla: .screen)
                    }
                case "Destello":
                    // Strobe dorado: tres destellos que se apagan sobre
                    // la cámara nueva, con banda de luz que cruza.
                    dibujar(cgDestino, en: completo, zoom: zoom, espejo: espejoPrograma)
                    let pulso = max(0, sin(p * .pi * 6))
                    dorado.withAlphaComponent(0.72 * pulso * (1 - p)).setFill()
                    c.fill(completo)
                    UIColor.white.withAlphaComponent(0.35 * sin(p * .pi) * (1 - p)).setFill()
                    c.fill(CGRect(x: -W * 0.3 + p * W * 1.6, y: 0,
                                  width: W * 0.28, height: H))
                case "Círculo":
                    // Iris circular con aro dorado que abre la cámara nueva.
                    dibujar(desde, en: completo, zoom: zoom, espejo: espejoDesde)
                    let radio = p * sqrt(W * W + H * H) / 2
                    c.saveGState()
                    c.addEllipse(in: CGRect(x: W / 2 - radio, y: H / 2 - radio,
                                            width: radio * 2, height: radio * 2))
                    c.clip()
                    dibujar(cgDestino, en: completo, zoom: zoom, espejo: espejoPrograma)
                    c.restoreGState()
                    dorado.setStroke()
                    c.setLineWidth(7)
                    c.strokeEllipse(in: CGRect(x: W / 2 - radio, y: H / 2 - radio,
                                               width: radio * 2, height: radio * 2))
                case "Estela":
                    // Desenfoque de movimiento horizontal: la cámara vieja
                    // sale arrastrada y la nueva entra frenando.
                    let radio = 42 * sin(p * .pi)
                    dibujar(imagenConEstela(desde, radio: radio), en: completo,
                            zoom: zoom, alfa: 1 - p, espejo: espejoDesde,
                            desplazamientoX: -90 * p)
                    dibujar(imagenConEstela(cgDestino, radio: radio), en: completo,
                            zoom: zoom, alfa: p, espejo: espejoPrograma,
                            desplazamientoX: 90 * (1 - p))
                case "Explosión":
                    // Explosion dorada: destello central y particulas que
                    // salen disparadas; el plano cambia bajo el destello.
                    dibujar(p < 0.35 ? desde : cgDestino, en: completo,
                            zoom: zoom * (1 + 0.10 * sin(p * .pi)),
                            espejo: p < 0.35 ? espejoDesde : espejoPrograma)
                    let cx = W / 2, cy = H / 2
                    let alcance = max(W, H) * 0.78
                    let avance = 1 - pow(1 - p, 2)
                    if p < 0.45 {
                        let rFlash = alcance * 0.42 * (p / 0.45)
                        UIColor.white.withAlphaComponent(0.75 * (1 - p / 0.45)).setFill()
                        c.fillEllipse(in: CGRect(x: cx - rFlash, y: cy - rFlash,
                                                 width: rFlash * 2, height: rFlash * 2))
                        dorado.withAlphaComponent(0.55 * (1 - p / 0.45)).setFill()
                        c.fillEllipse(in: CGRect(x: cx - rFlash * 1.5, y: cy - rFlash * 1.5,
                                                 width: rFlash * 3, height: rFlash * 3))
                    }
                    for i in 0..<110 {
                        // Pseudoaleatorio determinista por particula
                        let semilla = Double(i) * 12.9898
                        let r1 = abs(sin(semilla) * 43758.5453).truncatingRemainder(dividingBy: 1)
                        let r2 = abs(sin(semilla * 1.7) * 12543.21).truncatingRemainder(dividingBy: 1)
                        let r3 = abs(sin(semilla * 2.3) * 9876.54).truncatingRemainder(dividingBy: 1)
                        let angulo = CGFloat(r1) * 2 * .pi
                        let velocidad = 0.45 + CGFloat(r2) * 0.75
                        let dist = alcance * velocidad * avance
                        let px = cx + cos(angulo) * dist
                        let py = cy + sin(angulo) * dist + alcance * 0.16 * p * p
                        let tam = (3 + CGFloat(r3) * 11) * S * (1 - p * 0.55)
                        let alfa = max(0, 1 - p) * 0.95
                        let color = i % 5 == 0 ? UIColor.white
                            : (i % 3 == 0 ? UIColor.orange : dorado)
                        color.withAlphaComponent(alfa).setFill()
                        c.fillEllipse(in: CGRect(x: px - tam / 2, y: py - tam / 2,
                                                 width: tam, height: tam))
                        // Estela de la particula hacia el centro
                        color.withAlphaComponent(alfa * 0.45).setStroke()
                        c.setLineWidth(max(1.5, tam * 0.32))
                        c.move(to: CGPoint(x: px, y: py))
                        c.addLine(to: CGPoint(x: px - cos(angulo) * tam * 3.2,
                                              y: py - sin(angulo) * tam * 3.2))
                        c.strokePath()
                    }
                case "Vinilo":
                    // Un vinilo VIPER33 entra rodando, tapa la pantalla,
                    // cambia el plano debajo y sale rodando.
                    dibujar(p < 0.5 ? desde : cgDestino, en: completo, zoom: zoom,
                            espejo: p < 0.5 ? espejoDesde : espejoPrograma)
                    let diametro = sqrt(W * W + H * H) * 1.04
                    let radio = diametro / 2
                    let centroX = -radio + p * (W + diametro)
                    let centroY = H / 2
                    c.saveGState()
                    c.translateBy(x: centroX, y: centroY)
                    c.rotate(by: centroX / radio)
                    UIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1).setFill()
                    c.fillEllipse(in: CGRect(x: -radio, y: -radio,
                                             width: diametro, height: diametro))
                    // Surcos del vinilo
                    for k in 0..<9 {
                        let rr = radio * (0.42 + CGFloat(k) * 0.064)
                        UIColor.white.withAlphaComponent(k % 2 == 0 ? 0.10 : 0.05).setStroke()
                        c.setLineWidth(2.2 * S)
                        c.strokeEllipse(in: CGRect(x: -rr, y: -rr,
                                                   width: rr * 2, height: rr * 2))
                    }
                    dorado.withAlphaComponent(0.85).setStroke()
                    c.setLineWidth(5 * S)
                    c.strokeEllipse(in: CGRect(x: -radio + 4, y: -radio + 4,
                                               width: diametro - 8, height: diametro - 8))
                    // Brillo que marca el giro
                    UIColor.white.withAlphaComponent(0.20).setFill()
                    c.fillEllipse(in: CGRect(x: radio * 0.55, y: -radio * 0.72,
                                             width: radio * 0.16, height: radio * 0.16))
                    // Etiqueta central dorada VIPER33
                    let rEtiqueta = radio * 0.34
                    dorado.setFill()
                    c.fillEllipse(in: CGRect(x: -rEtiqueta, y: -rEtiqueta,
                                             width: rEtiqueta * 2, height: rEtiqueta * 2))
                    UIColor.black.setFill()
                    c.fillEllipse(in: CGRect(x: -9 * S, y: -9 * S,
                                             width: 18 * S, height: 18 * S))
                    let textoVinilo = "VIPER33" as NSString
                    let attrsVinilo: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: rEtiqueta * 0.30, weight: .black),
                        .foregroundColor: UIColor.black]
                    let tsVinilo = textoVinilo.size(withAttributes: attrsVinilo)
                    textoVinilo.draw(at: CGPoint(x: -tsVinilo.width / 2,
                                                 y: rEtiqueta * 0.22),
                                     withAttributes: attrsVinilo)
                    let textoLive = "LIVE" as NSString
                    let attrsLive: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: rEtiqueta * 0.20, weight: .bold),
                        .foregroundColor: UIColor.black.withAlphaComponent(0.75),
                        .kern: 4]
                    let tsLive = textoLive.size(withAttributes: attrsLive)
                    textoLive.draw(at: CGPoint(x: -tsLive.width / 2,
                                               y: -rEtiqueta * 0.52),
                                   withAttributes: attrsLive)
                    c.restoreGState()
                case "Stinger":
                    dibujar(p < 0.5 ? desde : cgDestino, en: completo, zoom: zoom,
                            espejo: p < 0.5 ? espejoDesde : espejoPrograma)
                    let bx = -W + p * 2 * W
                    let banda = CGRect(x: bx, y: 0, width: W, height: H)
                    UIColor(red: 0.08, green: 0.06, blue: 0.02, alpha: 1).setFill()
                    c.fill(banda)
                    dorado.setFill()
                    c.fill(CGRect(x: bx, y: 0, width: 10, height: H))
                    c.fill(CGRect(x: bx + W - 10, y: 0, width: 10, height: H))
                    if let logo {
                        c.saveGState()
                        c.clip(to: banda)
                        let ancho = min(W * 0.84, 820 * S)
                        let alto = ancho * logo.size.height / max(1, logo.size.width)
                        logo.draw(in: CGRect(x: bx + (W - ancho) / 2,
                                             y: (H - alto) / 2,
                                             width: ancho, height: alto))
                        c.restoreGState()
                    }
                default:
                    dibujar(cgDestino, en: completo, zoom: zoom, espejo: espejoPrograma)
                }
            } else if e.layout == "PiP", let otra = cgOtra {
                dibujar(cgDestino, en: completo, zoom: zoom, espejo: espejoPrograma)
                let otraHorizontal = otra.width > otra.height
                let pw: CGFloat = otraHorizontal ? 384 * S : 216 * S
                let ph: CGFloat = otraHorizontal ? 216 * S : 384 * S
                let pip = CGRect(x: max(24 * S, W - pw - 24 * S),
                                 y: max(24 * S, H - ph - 200 * S),
                                 width: pw, height: ph)
                dorado.setFill()
                c.fill(pip.insetBy(dx: -4, dy: -4))
                dibujarSinCorte(otra, en: pip, espejo: e.espejos[cgOtras[0].clave] ?? false)
            } else if e.layout == "Partida", !cgOtras.isEmpty {
                // Programa + hasta dos mas (tres camaras). Vertical: franjas
                // que llenan todo el ancho, sin fondo a los lados (recorte
                // centrado). Horizontal: columnas con imagen entera.
                let celdas: [(cg: CGImage, espejo: Bool)] =
                    [(cgDestino, espejoPrograma)] + cgOtras.map {
                        ($0.cg, e.espejos[$0.clave] ?? false) }
                let n = CGFloat(celdas.count)
                for (i, celda) in celdas.enumerated() {
                    let rect = partidaHorizontal
                        ? CGRect(x: W * CGFloat(i) / n, y: 0, width: W / n, height: H)
                        : CGRect(x: 0, y: H * CGFloat(i) / n, width: W, height: H / n)
                    if partidaHorizontal {
                        dibujarSinCorte(celda.cg, en: rect,
                                        zoom: i == 0 ? zoom : 1, espejo: celda.espejo)
                    } else {
                        dibujar(celda.cg, en: rect,
                                zoom: i == 0 ? zoom : 1, espejo: celda.espejo)
                    }
                    if i > 0 {
                        dorado.setFill()
                        if partidaHorizontal {
                            c.fill(CGRect(x: W * CGFloat(i) / n - 3, y: 0, width: 6, height: H))
                        } else {
                            c.fill(CGRect(x: 0, y: H * CGFloat(i) / n - 3, width: W, height: 6))
                        }
                    }
                }
            } else if e.layout == "Rejilla", !cgOtras.isEmpty {
                // Rejilla: todas las camaras en mosaico con marco dorado
                let celdas: [(cg: CGImage, espejo: Bool)] =
                    [(cgDestino, espejoPrograma)] + cgOtras.map {
                        ($0.cg, e.espejos[$0.clave] ?? false) }
                let rects: [CGRect]
                if celdas.count == 2 {
                    rects = horizontal
                        ? [CGRect(x: 0, y: 0, width: W / 2, height: H),
                           CGRect(x: W / 2, y: 0, width: W / 2, height: H)]
                        : [CGRect(x: 0, y: 0, width: W, height: H / 2),
                           CGRect(x: 0, y: H / 2, width: W, height: H / 2)]
                } else {
                    rects = [CGRect(x: 0, y: 0, width: W, height: H / 2),
                             CGRect(x: 0, y: H / 2, width: W / 2, height: H / 2),
                             CGRect(x: W / 2, y: H / 2, width: W / 2, height: H / 2)]
                }
                for (i, celda) in celdas.enumerated() {
                    dibujar(celda.cg, en: rects[i].insetBy(dx: 3, dy: 3),
                            zoom: i == 0 ? zoom : 1, espejo: celda.espejo)
                    dorado.withAlphaComponent(i == 0 ? 0.95 : 0.45).setStroke()
                    c.setLineWidth(i == 0 ? 5 : 3)
                    c.stroke(rects[i].insetBy(dx: 3, dy: 3))
                }
            } else if e.layout == "Foco", !cgOtras.isEmpty {
                // Foco: programa grande y las demas en columna lateral
                let anchoFoco = W * 0.72
                dibujar(cgDestino, en: CGRect(x: 0, y: 0, width: anchoFoco, height: H),
                        zoom: zoom, espejo: espejoPrograma)
                let altoCelda = H / CGFloat(cgOtras.count)
                for (i, otra) in cgOtras.enumerated() {
                    let rect = CGRect(x: anchoFoco, y: altoCelda * CGFloat(i),
                                      width: W - anchoFoco, height: altoCelda)
                    dibujarSinCorte(otra.cg, en: rect.insetBy(dx: 3, dy: 3),
                                    espejo: e.espejos[otra.clave] ?? false)
                    dorado.withAlphaComponent(0.45).setStroke()
                    c.setLineWidth(3)
                    c.stroke(rect.insetBy(dx: 3, dy: 3))
                }
                dorado.setFill()
                c.fill(CGRect(x: anchoFoco - 3, y: 0, width: 6, height: H))
            } else {
                dibujar(cgDestino, en: completo, zoom: zoom, espejo: espejoPrograma)
            }

            // Flash al beat
            if e.beatActivo, dtBeat < 0.18 {
                UIColor.white.withAlphaComponent(0.28 * (1 - dtBeat / 0.18)).setFill()
                c.fill(completo)
            }

            // --- Overlays colocables: posicion y tamano guardados,
            // integrados con sombra suave, sin cajas pegote ---
            func posOverlay(_ clave: String) -> OverlayPos {
                e.overlays[clave] ?? RealizadorModelo.overlaysPorDefecto[clave]
                    ?? OverlayPos(x: 0.5, y: 0.5)
            }

            // Logo transparente, integrado sin caja
            if e.logoVisible, let logo {
                let o = posOverlay("logo")
                let ancho = 190 * S * CGFloat(o.escala)
                let alto = ancho * logo.size.height / max(1, logo.size.width)
                c.saveGState()
                c.setAlpha(0.95)
                c.setShadow(offset: CGSize(width: 0, height: 2), blur: 6,
                            color: UIColor.black.withAlphaComponent(0.45).cgColor)
                logo.draw(in: CGRect(x: CGFloat(o.x) * W - ancho / 2,
                                     y: CGFloat(o.y) * H - alto / 2,
                                     width: ancho, height: alto))
                c.restoreGState()
            }

            // Marca @dj.viper33
            if e.marcaVisible {
                let o = posOverlay("marca")
                let texto = "@dj.viper33" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 34 * S * CGFloat(o.escala),
                                             weight: .bold),
                    .foregroundColor: dorado]
                let ts = texto.size(withAttributes: attrs)
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: 2), blur: 6,
                            color: UIColor.black.withAlphaComponent(0.6).cgColor)
                texto.draw(at: CGPoint(x: CGFloat(o.x) * W - ts.width / 2,
                                       y: CGFloat(o.y) * H - ts.height / 2),
                           withAttributes: attrs)
                c.restoreGState()
            }

            // Contador de beats/compases tipo Studio: 1-2-3-4 y frase de 8
            if e.contadorBeatsVisible {
                let o = posOverlay("contador")
                let esc = CGFloat(o.escala)
                let anchoPanel = 360 * S * esc, altoPanel = 82 * S * esc
                let panel = CGRect(x: CGFloat(o.x) * W - anchoPanel / 2,
                                   y: CGFloat(o.y) * H - altoPanel / 2,
                                   width: anchoPanel, height: altoPanel)
                UIColor.black.withAlphaComponent(0.45).setFill()
                c.addPath(CGPath(roundedRect: panel, cornerWidth: 16 * S * esc,
                                 cornerHeight: 16 * S * esc, transform: nil))
                c.fillPath()
                let enganchado = e.beatPeriodo > 0 && ahora < e.beatValidoHasta
                let golpe = enganchado ? ((e.contadorGolpes % 4) + 4) % 4 : -1
                let compas = enganchado
                    ? (((e.contadorGolpes / 4) % 8) + 8) % 8 : -1
                for i in 0..<4 {
                    let r = 13 * S * esc
                    let cx = panel.minX + anchoPanel * (0.16 + 0.17 * CGFloat(i))
                    let cy = panel.minY + altoPanel * 0.38
                    (i == golpe ? dorado
                        : UIColor.white.withAlphaComponent(0.25)).setFill()
                    c.fillEllipse(in: CGRect(x: cx - r, y: cy - r,
                                             width: r * 2, height: r * 2))
                    let num = "\(i + 1)" as NSString
                    let attrsNum: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 17 * S * esc, weight: .bold),
                        .foregroundColor: i == golpe ? UIColor.black : UIColor.white]
                    let tsn = num.size(withAttributes: attrsNum)
                    num.draw(at: CGPoint(x: cx - tsn.width / 2, y: cy - tsn.height / 2),
                             withAttributes: attrsNum)
                }
                for i in 0..<8 {
                    let bw = anchoPanel * 0.085, bh = 9 * S * esc
                    let bx = panel.minX + anchoPanel * 0.08
                        + CGFloat(i) * (bw + anchoPanel * 0.022)
                    let by = panel.minY + altoPanel * 0.72
                    (i <= compas ? dorado
                        : UIColor.white.withAlphaComponent(0.22)).setFill()
                    c.fill(CGRect(x: bx, y: by, width: bw, height: bh))
                }
                let etiqueta = (enganchado ? "FRASE \(compas + 1)/8"
                                : "ESPERANDO BEAT") as NSString
                let attrsE: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 16 * S * esc, weight: .bold),
                    .foregroundColor: dorado, .kern: 2]
                let tse = etiqueta.size(withAttributes: attrsE)
                etiqueta.draw(at: CGPoint(x: panel.maxX - tse.width - 16 * S * esc,
                                          y: panel.minY + altoPanel * 0.24),
                              withAttributes: attrsE)
            }

            // Rotulo inferior animado, colocable
            if e.rotuloVisible {
                let o = posOverlay("rotulo")
                let esc = CGFloat(o.escala)
                let p = min(1, max(0, ahora.timeIntervalSince(e.rotuloDesde) / 0.5))
                let suave = 1 - pow(1 - p, 3)
                let anchoRotulo = W * esc
                let altoRotulo = 118 * S * esc
                let x = CGFloat(o.x) * W - anchoRotulo / 2
                    - anchoRotulo * CGFloat(1 - suave)
                let y = CGFloat(o.y) * H - altoRotulo / 2
                UIColor.black.withAlphaComponent(0.45).setFill()
                c.fill(CGRect(x: x, y: y, width: anchoRotulo, height: altoRotulo))
                dorado.setFill()
                c.fill(CGRect(x: x, y: y, width: 10 * S * esc, height: altoRotulo))
                let titulo = (e.titulo.isEmpty ? "VIPER33" : e.titulo) as NSString
                titulo.draw(at: CGPoint(x: x + 34 * S * esc, y: y + 14 * S * esc),
                            withAttributes: [
                    .font: UIFont.systemFont(ofSize: 40 * S * esc, weight: .bold),
                    .foregroundColor: UIColor.white])
                ("Elegancia en la cabina. Emoción en la pista." as NSString)
                    .draw(at: CGPoint(x: x + 34 * S * esc, y: y + 68 * S * esc),
                          withAttributes: [
                        .font: UIFont.systemFont(ofSize: 25 * S * esc, weight: .medium),
                        .foregroundColor: dorado])
            }

            // VU-meters analogicos dorados L/R (alternativa al espectro)
            if e.vuVisible {
                let o = posOverlay("vu")
                let esc = CGFloat(o.escala)
                let anchoPanel = min(W * 0.78, 580 * S) * esc
                let altoPanel = 158 * S * esc
                let panel = CGRect(x: CGFloat(o.x) * W - anchoPanel / 2,
                                   y: CGFloat(o.y) * H - altoPanel / 2,
                                   width: anchoPanel, height: altoPanel)
                UIColor.black.withAlphaComponent(0.50).setFill()
                c.addPath(CGPath(roundedRect: panel, cornerWidth: 18 * S * esc,
                                 cornerHeight: 18 * S * esc, transform: nil))
                c.fillPath()
                dorado.withAlphaComponent(0.7).setStroke()
                c.setLineWidth(2 * S * esc)
                c.addPath(CGPath(roundedRect: panel, cornerWidth: 18 * S * esc,
                                 cornerHeight: 18 * S * esc, transform: nil))
                c.strokePath()
                let mitad = max(1, e.espectro.count / 2)
                let nivelL = min(1, e.espectro.prefix(mitad)
                    .reduce(0, +) / Float(mitad) * 1.35)
                let nivelR = min(1, e.espectro.suffix(mitad)
                    .reduce(0, +) / Float(mitad) * 1.35)
                for (i, nivel) in [nivelL, nivelR].enumerated() {
                    let cx = panel.minX + anchoPanel * (i == 0 ? 0.27 : 0.73)
                    let cy = panel.minY + altoPanel * 0.82
                    let radio = altoPanel * 0.66
                    // Cara crema del medidor
                    UIColor(red: 0.96, green: 0.90, blue: 0.76, alpha: 0.96).setFill()
                    c.move(to: CGPoint(x: cx, y: cy))
                    c.addArc(center: CGPoint(x: cx, y: cy), radius: radio,
                             startAngle: .pi * 1.18, endAngle: .pi * 1.82,
                             clockwise: false)
                    c.closePath(); c.fillPath()
                    // Marcas -20..+3, zona roja al final
                    for k in 0...10 {
                        let ang = CGFloat.pi * (1.18 + 0.64 * CGFloat(k) / 10)
                        let r1 = radio * 0.82, r2 = radio * 0.96
                        (k >= 8 ? UIColor.red : UIColor.black).setStroke()
                        c.setLineWidth((k % 5 == 0 ? 3 : 1.6) * S * esc)
                        c.move(to: CGPoint(x: cx + cos(ang) * r1,
                                           y: cy + sin(ang) * r1))
                        c.addLine(to: CGPoint(x: cx + cos(ang) * r2,
                                              y: cy + sin(ang) * r2))
                        c.strokePath()
                    }
                    // Aguja dorada con contrapeso
                    let angAguja = CGFloat.pi
                        * (1.18 + 0.64 * CGFloat(max(0, min(1, nivel))))
                    dorado.setStroke()
                    c.setLineWidth(4 * S * esc)
                    c.move(to: CGPoint(x: cx - cos(angAguja) * radio * 0.18,
                                       y: cy - sin(angAguja) * radio * 0.18))
                    c.addLine(to: CGPoint(x: cx + cos(angAguja) * radio * 0.92,
                                          y: cy + sin(angAguja) * radio * 0.92))
                    c.strokePath()
                    UIColor.black.setFill()
                    let rp = 9 * S * esc
                    c.fillEllipse(in: CGRect(x: cx - rp, y: cy - rp,
                                             width: rp * 2, height: rp * 2))
                    let etiqueta = (i == 0 ? "L" : "R") as NSString
                    let attrsL: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 20 * S * esc, weight: .black),
                        .foregroundColor: UIColor.black]
                    let tsl = etiqueta.size(withAttributes: attrsL)
                    etiqueta.draw(at: CGPoint(x: cx - tsl.width / 2,
                                              y: cy - radio * 0.52),
                                  withAttributes: attrsL)
                }
                let vu = "VU" as NSString
                let attrsVU: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 17 * S * esc, weight: .bold),
                    .foregroundColor: dorado, .kern: 3]
                let tsvu = vu.size(withAttributes: attrsVU)
                vu.draw(at: CGPoint(x: panel.midX - tsvu.width / 2,
                                    y: panel.minY + 8 * S * esc),
                        withAttributes: attrsVU)
            } else if e.espectroVisible {
                // Espectro colocable: onda Rekordbox o barras clasicas
                let o = posOverlay("espectro")
                let esc = CGFloat(o.escala)
                let anchoPanel = W * esc
                let x0 = CGFloat(o.x) * W - anchoPanel / 2
                if e.ondaRekordbox, !e.historialOnda.isEmpty {
                    let altoOnda = 96 * S * esc
                    let yOnda = CGFloat(o.y) * H - altoOnda / 2
                    UIColor.black.withAlphaComponent(0.45).setFill()
                    c.fill(CGRect(x: x0, y: yOnda, width: anchoPanel, height: altoOnda))
                    let centro = yOnda + altoOnda / 2
                    UIColor.white.withAlphaComponent(0.35).setFill()
                    c.fill(CGRect(x: x0, y: centro - 1, width: anchoPanel, height: 2))
                    let paso = anchoPanel / 240
                    let inicioX = x0 + anchoPanel - paso * CGFloat(e.historialOnda.count)
                    for (i, mu) in e.historialOnda.enumerated() {
                        let x = inicioX + CGFloat(i) * paso
                        let bandas: [(Float, UIColor)] = [
                            (mu.agudos, UIColor(red: 0.3, green: 0.6, blue: 1, alpha: 0.9)),
                            (mu.medios, UIColor(red: 0.3, green: 0.95, blue: 0.4, alpha: 0.9)),
                            (mu.graves, UIColor(red: 1, green: 0.25, blue: 0.2, alpha: 0.95))]
                        for (v, color) in bandas {
                            let h = max(2, CGFloat(min(1, v)) * altoOnda * 0.92)
                            color.setFill()
                            c.fill(CGRect(x: x, y: centro - h / 2,
                                          width: max(1.5, paso - 0.6), height: h))
                        }
                    }
                } else {
                    let n = e.espectro.count
                    let ancho = (anchoPanel - 48 * S * esc) / CGFloat(n)
                    let base = CGFloat(o.y) * H + 55 * S * esc
                    for i in 0..<n {
                        let v = CGFloat(min(1, e.espectro[i]))
                        let h = max(3, v * 110 * S * esc)
                        let rect = CGRect(x: x0 + 24 * S * esc + CGFloat(i) * ancho + 1,
                                          y: base - h,
                                          width: ancho - 2, height: h)
                        (i % 4 == 0 ? UIColor.white : dorado)
                            .withAlphaComponent(0.85).setFill()
                        c.fill(rect)
                    }
                }
            }

            // Stickers de Jose sobre el programa: se ven y quedan grabados.
            // Tamano proporcional a UNA pantalla: en Partida manda la celda
            // de cada camara, no todo el lienzo, igual que en Solo.
            if !e.stickers.isEmpty {
                let nCeldas = e.layout == "Partida"
                    ? max(1, 1 + cgOtras.count) : 1
                var celdaW = W, celdaH = H
                if e.layout == "Partida" {
                    if partidaHorizontal { celdaW = W / CGFloat(nCeldas) }
                    else { celdaH = H / CGFloat(nCeldas) }
                } else if e.layout == "Rejilla" {
                    celdaW = W / 2; celdaH = H / 2
                } else if e.layout == "Foco" {
                    celdaW = W * 0.72
                }
                let baseSticker = 0.38 * min(celdaW, celdaH)
                let t = ahora.timeIntervalSince1970
                for sp in e.stickers {
                    var anchoSticker = baseSticker * CGFloat(sp.escala)
                    var centroX = CGFloat(sp.x) * W
                    var centroY = CGFloat(sp.y) * H
                    var giro: CGFloat = 0
                    if e.animarStickers && !sp.animado {
                        // Balanceo suave de los fijos: giro leve, pulso y
                        // sube-y-baja, con fase propia para que no vayan
                        // todos a la vez. Sin marear.
                        let w = 2 * Double.pi / 2.6
                        giro = CGFloat(sin(t * w + sp.fase)) * 0.055
                        anchoSticker *= 1 + CGFloat(sin(t * w * 1.0 + sp.fase)) * 0.03
                        centroY += CGFloat(sin(t * w + sp.fase)) * 6 * S
                        centroX += CGFloat(cos(t * w * 0.5 + sp.fase)) * 3 * S
                    }
                    let altoSticker = anchoSticker * sp.img.size.height
                        / max(1, sp.img.size.width)
                    let rectSticker = CGRect(
                        x: -anchoSticker / 2, y: -altoSticker / 2,
                        width: anchoSticker, height: altoSticker)
                    c.saveGState()
                    c.translateBy(x: centroX, y: centroY)
                    if giro != 0 { c.rotate(by: giro) }
                    c.setShadow(offset: CGSize(width: 0, height: 4 * S), blur: 10 * S,
                                color: UIColor.black.withAlphaComponent(0.4).cgColor)
                    sp.img.draw(in: rectSticker)
                    c.restoreGState()
                }
            }

            // DROP: fogonazo dorado breve sobre el programa (se graba)
            if let inicioDrop = e.dropInicio {
                let tDrop = ahora.timeIntervalSince(inicioDrop)
                if tDrop >= 0, tDrop < 0.45 {
                    let fuerza = sin(CGFloat(tDrop / 0.45) * .pi)
                    UIColor.white.withAlphaComponent(0.55 * fuerza).setFill()
                    c.fill(completo)
                    dorado.withAlphaComponent(0.85 * fuerza).setStroke()
                    c.setLineWidth(14 * S)
                    c.stroke(completo.insetBy(dx: 7 * S, dy: 7 * S))
                }
            }

            // Cuenta atras 3-2-1 con logo, estilo DJ (antes de grabar)
            if let inicio = e.cuentaAtrasInicio {
                let t = ahora.timeIntervalSince(inicio)
                if t < 3.0 {
                    UIColor.black.withAlphaComponent(0.62).setFill()
                    c.fill(completo)
                    if let logo {
                        let ancho = min(W * 0.66, 620 * S)
                        let alto = ancho * logo.size.height / max(1, logo.size.width)
                        c.saveGState(); c.setAlpha(0.95)
                        logo.draw(in: CGRect(x: (W - ancho) / 2,
                                             y: H * 0.16,
                                             width: ancho, height: alto))
                        c.restoreGState()
                    }
                    let numero = max(1, 3 - Int(t))
                    let frac = CGFloat(t.truncatingRemainder(dividingBy: 1))
                    let escalaNum = 1.25 - 0.25 * frac
                    let texto = "\(numero)" as NSString
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 300 * S * escalaNum,
                                                 weight: .black),
                        .foregroundColor: dorado]
                    let ts = texto.size(withAttributes: attrs)
                    c.saveGState()
                    c.setShadow(offset: CGSize(width: 0, height: 6 * S), blur: 18 * S,
                                color: UIColor.black.withAlphaComponent(0.7).cgColor)
                    texto.draw(at: CGPoint(x: (W - ts.width) / 2,
                                           y: H / 2 - ts.height / 2 + 40 * S),
                               withAttributes: attrs)
                    c.restoreGState()
                    // Anillo de progreso del segundo
                    dorado.setStroke(); c.setLineWidth(10 * S)
                    c.addArc(center: CGPoint(x: W / 2, y: H / 2 + 40 * S),
                             radius: 215 * S,
                             startAngle: -.pi / 2,
                             endAngle: -.pi / 2 + 2 * .pi * frac,
                             clockwise: false)
                    c.strokePath()
                    let prep = "PREPÁRATE…" as NSString
                    let attrsP: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 34 * S, weight: .bold),
                        .foregroundColor: UIColor.white, .kern: 6]
                    let tsp = prep.size(withAttributes: attrsP)
                    prep.draw(at: CGPoint(x: (W - tsp.width) / 2, y: H * 0.82),
                              withAttributes: attrsP)
                }
            }
        }
    }
}

// MARK: - Vista del realizador (interfaz tipo app de realización profesional)

struct RealizadorView: View {
    var volver: () -> Void
    @StateObject private var m = RealizadorModelo()
    @State private var verGrabaciones = false
    @State private var verStickers = false
    @State private var verDirecto = false
    @State private var verTaller = false
    @State private var sinDistracciones = false
    @State private var verChecklist = false
    @State private var verPruebaAudio = false
    @State private var nombrePerfilNuevo = ""
    @State private var ultimaMagnificacion: CGFloat = 1
    private let fondo = Color(red: 0.07, green: 0.07, blue: 0.09)
    private let tarjeta = Color(red: 0.13, green: 0.13, blue: 0.16)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                (sinDistracciones ? Color.black : fondo).ignoresSafeArea()
                if m.imagenes.isEmpty {
                    esperando
                } else if sinDistracciones {
                    // Modo sin distracciones: negro puro, programa y
                    // solo la barra de cabina atenuada.
                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            programaView
                            VStack(spacing: 8) { previas }
                                .frame(width: geo.size.width * 0.18)
                        }
                        barraCabina.opacity(0.92)
                    }
                    .padding(10)
                } else {
                    VStack(spacing: 10) {
                        cabecera
                        SemaforoSesionView(m: m)
                        if geo.size.width > geo.size.height {
                            HStack(alignment: .top, spacing: 10) {
                                programaView
                                VStack(spacing: 10) {
                                    Text("CÁMARAS · mantén pulsado para cambiar el plano")
                                        .font(.caption).negrita().trackingViper(1.5)
                                        .foregroundStyle(.gray)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    previas
                                    Spacer(minLength: 0)
                                }
                                .frame(width: geo.size.width * 0.24)
                            }
                        } else {
                            programaView
                            HStack(spacing: 10) { previas }
                                .frame(height: geo.size.height * 0.17)
                        }
                        barraCabina
                        if verTaller {
                            consola
                                .frame(maxHeight: geo.size.height * 0.42)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $verGrabaciones) { GrabacionesView() }
        .sheet(isPresented: $verStickers) { rejillaStickers }
        .sheet(isPresented: $verDirecto) { VistaDirecto(m: m) }
        .sheet(isPresented: $verChecklist) { VistaChecklist(m: m) }
        .sheet(isPresented: $verPruebaAudio) { VistaPruebaAudio(m: m) }
        .onAppear { m.arrancar() }
        .onDisappear { m.parar() }
    }

    private var esperando: some View {
        VStack(spacing: 18) {
            if let logo = cargarLogoViper() {
                Image(uiImage: logo).resizable().scaledToFit().frame(maxWidth: 300)
            }
            ProgressView().tint(doradoViper)
            Text(m.nombres.isEmpty ? "Buscando cámaras en tu wifi…"
                                   : "Cámara encontrada, conectando…")
                .font(.headline).foregroundStyle(.white)
            Text("Abre la app en los iPhones, elige «Soy una cámara»\ny ten todos en el mismo wifi.")
                .multilineTextAlignment(.center).foregroundStyle(.gray)
            Button { verGrabaciones = true } label: {
                Label("Ver grabaciones", systemImage: "play.rectangle.fill")
                    .padding(.horizontal, 18).padding(.vertical, 10)
            }
            .background(tarjeta).foregroundStyle(.white).cornerRadius(12)
            Button("← Volver") { m.parar(); volver() }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(tarjeta).foregroundStyle(.white).cornerRadius(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // Nivel cabina: siempre visible, botones enormes para tocar sin
    // mirar menús. El resto vive en el nivel taller.
    private var barraCabina: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { m.alternarGrabacion() } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            Circle().stroke(Color.white, lineWidth: 3)
                                .frame(width: 36, height: 36)
                            if m.grabando {
                                RoundedRectangle(cornerRadius: 4).fill(.white)
                                    .frame(width: 16, height: 16)
                            } else {
                                Circle().fill(Color.red)
                                    .frame(width: 25, height: 25)
                            }
                        }
                        Text(m.grabando ? "PARAR" : (m.enCuentaAtras ? "CANCELAR" : "GRABAR"))
                            .font(.headline).negrita().trackingViper(1)
                        if m.grabando {
                            Text(String(format: "%02d:%02d",
                                        m.segundosGrabacion / 60,
                                        m.segundosGrabacion % 60))
                                .font(.caption).negrita().monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 84)
                    .background(m.grabando ? Color.red
                                : Color.white.opacity(0.10))
                    .foregroundStyle(.white).cornerRadius(18)
                    .overlay(RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.red, lineWidth: 2))
                }
                botonCabina(m.enDirecto ? "EN DIRECTO" : "DIRECTO",
                            icono: "antenna.radiowaves.left.and.right",
                            activo: m.enDirecto, colorActivo: .red) {
                    verDirecto = true
                }
                botonCabina("MARCAR\nMOMENTO \(m.momentos.count)",
                            icono: "star.fill", activo: false) {
                    m.marcarMomento()
                }
                botonCabina("DROP", icono: "burst.fill", activo: false) {
                    m.lanzarDrop()
                }
                botonCabina(m.corteAutomatico ? "AUTO BEAT\nON" : "AUTO BEAT",
                            icono: "bolt.horizontal.circle.fill",
                            activo: m.corteAutomatico) {
                    m.corteAutomatico.toggle()
                    m.mensaje = m.corteAutomatico
                        ? "🤖 Auto-cambio al compás activado"
                        : "Auto-cambio apagado"
                }
                botonCabina("TALLER", icono: "slider.horizontal.3",
                            activo: verTaller) {
                    verTaller.toggle()
                }
                botonCabina(sinDistracciones ? "SALIR" : "NEGRO",
                            icono: sinDistracciones
                                ? "sun.max.fill" : "moon.fill",
                            activo: sinDistracciones) {
                    sinDistracciones.toggle()
                    if sinDistracciones { verTaller = false }
                }
            }
            HStack(spacing: 12) {
                MedidorAudioCabina(m: m)
                if let mensaje = m.mensaje {
                    Text(mensaje).font(.subheadline).negrita()
                        .foregroundStyle(.white).lineLimit(2)
                        .frame(maxWidth: 340, alignment: .leading)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(tarjeta).cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
                .stroke(m.clippingAudio ? Color.red
                        : Color.white.opacity(0.10),
                        lineWidth: m.clippingAudio ? 2 : 1))
        }
    }

    private func botonCabina(_ texto: String, icono: String,
                             activo: Bool,
                             colorActivo: Color = doradoViper,
                             accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            VStack(spacing: 5) {
                Image(systemName: icono).font(.title2).negrita()
                Text(texto).font(.headline).negrita().trackingViper(0.8)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 84)
            .background(activo ? colorActivo : Color.white.opacity(0.10))
            .foregroundStyle(activo && colorActivo == doradoViper
                             ? Color.black : Color.white)
            .cornerRadius(18)
            .overlay(RoundedRectangle(cornerRadius: 18)
                .stroke(activo ? colorActivo : Color.white.opacity(0.16),
                        lineWidth: 1.5))
        }
    }

    private var cabecera: some View {
        HStack(spacing: 12) {
            Button { m.parar(); volver() } label: {
                Image(systemName: "chevron.left").font(.headline)
                    .padding(10).background(tarjeta).cornerRadius(10)
            }
            .foregroundStyle(.white)
            if let logo = cargarLogoViper() {
                Image(uiImage: logo).resizable().scaledToFit().frame(height: 34)
            }
            Text("VIPER33 LIVE")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .trackingViper(2).foregroundStyle(.white)
            Spacer()
            Label("\(m.imagenes.count) cámaras", systemImage: "video.fill")
                .font(.subheadline).negrita()
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(tarjeta).foregroundStyle(.white).cornerRadius(20)
            if m.enDirecto {
                HStack(spacing: 6) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                    Text("EN DIRECTO · \(m.destinoDirecto)")
                        .font(.subheadline).negrita()
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.red).foregroundStyle(.white)
                .cornerRadius(20)
            }
            if m.bpm > 0 {
                Label("\(m.bpm) BPM", systemImage: "metronome.fill")
                    .font(.subheadline).negrita()
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(tarjeta).foregroundStyle(doradoViper).cornerRadius(20)
            }
            if m.grabando {
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 10, height: 10)
                    Text(String(format: "%02d:%02d",
                                m.segundosGrabacion / 60, m.segundosGrabacion % 60))
                        .font(.subheadline).negrita().monospacedDigit()
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.red.opacity(0.18)).foregroundStyle(.red)
                .cornerRadius(20)
            }
        }
    }

    @ViewBuilder private var programaView: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            if let img = m.programaImagen {
                Image(uiImage: img).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if m.mostrarFotoEncuadre, let foto = m.fotoEncuadre {
                Image(uiImage: foto).resizable().scaledToFit()
                    .opacity(0.38)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                Text("ENCUADRE GUARDADO")
                    .font(.caption).negrita().trackingViper(1.5)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(doradoViper).foregroundStyle(.black)
                    .cornerRadius(7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .top)
                    .padding(.top, 10)
                    .allowsHitTesting(false)
            }
            if !m.stickersPuestos.isEmpty {
                GeometryReader { geo in
                    let aspecto = (m.programaImagen?.size.width ?? 720)
                        / max(1, m.programaImagen?.size.height ?? 1280)
                    let anchoVista = min(geo.size.width,
                                         geo.size.height * aspecto)
                    let altoVista = anchoVista / aspecto
                    let origenX = (geo.size.width - anchoVista) / 2
                    let origenY = (geo.size.height - altoVista) / 2
                    // Mismo tamano que en el compositor: proporcional a
                    // una pantalla (celda en Partida), no a todo el lienzo
                    let lienzoW = m.programaImagen?.size.width ?? 720
                    let lienzoH = m.programaImagen?.size.height ?? 1280
                    let nCeldas = m.layout == "Partida"
                        ? max(1, min(3, m.imagenes.count)) : 1
                    let celdaW: CGFloat = m.layout == "Partida" && !m.partidaVertical
                        ? lienzoW / CGFloat(nCeldas)
                        : (m.layout == "Rejilla" ? lienzoW / 2
                           : (m.layout == "Foco" ? lienzoW * 0.72 : lienzoW))
                    let celdaH: CGFloat = m.layout == "Partida" && m.partidaVertical
                        ? lienzoH / CGFloat(nCeldas)
                        : (m.layout == "Rejilla" ? lienzoH / 2 : lienzoH)
                    let baseSticker = 0.38 * min(celdaW, celdaH)
                    ZStack {
                        ForEach(m.stickersPuestos) { sp in
                            let img = m.imagenSticker(sp.indice)
                            let anchoPx = baseSticker * CGFloat(sp.escala)
                            let altoPx = anchoPx * (img?.size.height ?? 1)
                                / max(1, img?.size.width ?? 1)
                            let wVista = anchoPx / lienzoW * anchoVista
                            let hVista = altoPx / lienzoH * altoVista
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.white.opacity(0.001))
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .stroke(m.stickerSeleccionado == sp.id
                                            ? doradoViper : Color.clear,
                                            style: StrokeStyle(lineWidth: 1.5,
                                                               dash: [6, 5])))
                                .frame(width: max(44, wVista),
                                       height: max(44, hVista))
                                .position(x: origenX + CGFloat(sp.x) * anchoVista,
                                          y: origenY + CGFloat(sp.y) * altoVista)
                                .gesture(DragGesture(minimumDistance: 2,
                                        coordinateSpace: .named("programaViper"))
                                    .onChanged { valor in
                                        m.moverSticker(
                                            id: sp.id,
                                            x: Double((valor.location.x - origenX)
                                                      / max(1, anchoVista)),
                                            y: Double((valor.location.y - origenY)
                                                      / max(1, altoVista)))
                                    })
                                .simultaneousGesture(TapGesture(count: 2)
                                    .onEnded { m.quitarSticker(id: sp.id) })
                                .simultaneousGesture(MagnificationGesture()
                                    .onChanged { valor in
                                        let factor = valor
                                            / max(0.01, ultimaMagnificacion)
                                        ultimaMagnificacion = valor
                                        m.escalarSticker(id: sp.id,
                                                         factor: Double(factor))
                                    }
                                    .onEnded { _ in ultimaMagnificacion = 1 })
                                .onTapGesture { m.stickerSeleccionado = sp.id; m.overlaySeleccionado = nil }
                        }
                    }
                }
            }
            // Zonas tactiles de overlays: tocar selecciona (marco dorado
            // solo en pantalla, nunca grabado), arrastrar mueve, pellizco
            // redimensiona, doble clic oculta.
            GeometryReader { geo in
                let aspecto = (m.programaImagen?.size.width ?? 720)
                    / max(1, m.programaImagen?.size.height ?? 1280)
                let anchoVista = min(geo.size.width, geo.size.height * aspecto)
                let altoVista = anchoVista / aspecto
                let origenX = (geo.size.width - anchoVista) / 2
                let origenY = (geo.size.height - altoVista) / 2
                let lienzoW = m.programaImagen?.size.width ?? 720
                let lienzoH = m.programaImagen?.size.height ?? 1280
                let escS = min(lienzoW, lienzoH) / 720
                let activos: [(String, CGFloat, CGFloat)] = [
                    m.logoVisible ? ("logo", 190 * escS / lienzoW,
                                     110 * escS / lienzoH) : nil,
                    m.marcaVisible ? ("marca", 250 * escS / lienzoW,
                                      52 * escS / lienzoH) : nil,
                    m.contadorBeatsVisible ? ("contador", 360 * escS / lienzoW,
                                              82 * escS / lienzoH) : nil,
                    m.rotuloVisible ? ("rotulo", 1.0, 118 * escS / lienzoH) : nil,
                    m.vuVisible ? ("vu", min(lienzoW * 0.78, 580 * escS) / lienzoW,
                                   158 * escS / lienzoH)
                        : (m.espectroVisible
                           ? ("espectro", 1.0, 110 * escS / lienzoH) : nil),
                ].compactMap { $0 }
                ZStack {
                    ForEach(activos, id: \.0) { (clave, fracW, fracH) in
                        let o = m.overlay(clave)
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.001))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .stroke(m.overlaySeleccionado == clave
                                        ? doradoViper : Color.clear,
                                        style: StrokeStyle(lineWidth: 1.5,
                                                           dash: [6, 5])))
                            .frame(width: max(48, fracW * CGFloat(o.escala) * anchoVista),
                                   height: max(40, fracH * CGFloat(o.escala) * altoVista))
                            .position(x: origenX + CGFloat(o.x) * anchoVista,
                                      y: origenY + CGFloat(o.y) * altoVista)
                            .gesture(DragGesture(minimumDistance: 2,
                                    coordinateSpace: .named("programaViper"))
                                .onChanged { valor in
                                    m.moverOverlay(
                                        clave,
                                        x: Double((valor.location.x - origenX)
                                                  / max(1, anchoVista)),
                                        y: Double((valor.location.y - origenY)
                                                  / max(1, altoVista)))
                                })
                            .simultaneousGesture(TapGesture(count: 2)
                                .onEnded { m.ocultarOverlay(clave) })
                            .simultaneousGesture(MagnificationGesture()
                                .onChanged { valor in
                                    let factor = valor
                                        / max(0.01, ultimaMagnificacion)
                                    ultimaMagnificacion = valor
                                    m.escalarOverlay(clave,
                                                     factor: Double(factor))
                                }
                                .onEnded { _ in ultimaMagnificacion = 1 })
                            .onTapGesture {
                                m.overlaySeleccionado = clave
                                m.stickerSeleccionado = nil
                            }
                    }
                }
            }
            HStack(spacing: 8) {
                Text("PROGRAMA")
                    .font(.caption).negrita().trackingViper(1.5)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.red).foregroundStyle(.white).cornerRadius(7)
                if let clave = m.programa {
                    Text("\(m.nombrePlano(clave)) · \(m.nombres[clave] ?? clave)")
                        .font(.subheadline).negrita()
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.55)).foregroundStyle(.white)
                        .cornerRadius(7)
                    Button { m.alternarEspejo(nombre: clave) } label: {
                        Label("Espejo", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right.fill")
                            .font(.subheadline).negrita()
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background((m.espejos[clave] ?? false) ? doradoViper : Color.black.opacity(0.55))
                            .foregroundStyle((m.espejos[clave] ?? false) ? Color.black : Color.white).cornerRadius(7)
                    }
                    Button { m.girar(nombre: clave) } label: {
                        Label("Girar", systemImage: "arrow.triangle.2.circlepath.camera")
                            .font(.subheadline).negrita()
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.black.opacity(0.55))
                            .foregroundStyle(.white).cornerRadius(7)
                    }
                }
            }
            .padding(12)
            if m.stickerSeleccionado != nil || m.overlaySeleccionado != nil {
                HStack(spacing: 8) {
                    Button {
                        if let clave = m.overlaySeleccionado {
                            m.escalarOverlay(clave, factor: 0.85)
                        } else { m.escalarStickerSeleccionado(0.85) }
                    } label: {
                        Image(systemName: "minus").font(.headline).negrita()
                            .padding(10).background(.black.opacity(0.6))
                            .foregroundStyle(.white).clipShape(Circle())
                    }
                    Button {
                        if let clave = m.overlaySeleccionado {
                            m.escalarOverlay(clave, factor: 1.18)
                        } else { m.escalarStickerSeleccionado(1.18) }
                    } label: {
                        Image(systemName: "plus").font(.headline).negrita()
                            .padding(10).background(.black.opacity(0.6))
                            .foregroundStyle(.white).clipShape(Circle())
                    }
                    Button {
                        if let clave = m.overlaySeleccionado {
                            m.ocultarOverlay(clave)
                        } else { m.quitarStickerSeleccionado() }
                    } label: {
                        Image(systemName: "xmark").font(.headline).negrita()
                            .padding(10).background(Color.red.opacity(0.85))
                            .foregroundStyle(.white).clipShape(Circle())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .topTrailing)
                .padding(12)
            }
        }
        .coordinateSpace(name: "programaViper")
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(m.grabando || m.enDirecto ? Color.red : doradoViper,
                    lineWidth: 2.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var previas: some View {
        ForEach(m.imagenes.keys.sorted(), id: \.self) { clave in
            let enPrograma = clave == m.programa
            ZStack(alignment: .bottomLeading) {
                Color.black
                if let img = m.imagenes[clave] {
                    Image(uiImage: img).resizable().scaledToFit()
                        .scaleEffect(x: (m.espejos[clave] ?? false) ? -1 : 1, y: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: 7) {
                    Circle()
                        .fill(enPrograma ? Color.red : Color.green)
                        .frame(width: 11, height: 11)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(m.nombrePlano(clave))
                            .font(.headline).negrita().trackingViper(1)
                            .lineLimit(1)
                        Text("\(m.nombres[clave] ?? clave) · \(imgEsHorizontal(clave) ? "16:9" : "9:16")")
                            .font(.caption2).foregroundStyle(.gray)
                            .lineLimit(1)
                    }
                    if enPrograma {
                        Text("EN AIRE").font(.caption2).negrita()
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.red).foregroundStyle(.white)
                            .cornerRadius(6)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.black.opacity(0.65)).foregroundStyle(.white)
                .cornerRadius(9).padding(8)
            }
            .overlay(alignment: .topLeading) {
                Button { m.alternarEspejo(nombre: clave) } label: {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right.fill")
                        .font(.subheadline).negrita()
                        .padding(9)
                        .background((m.espejos[clave] ?? false) ? doradoViper : Color.black.opacity(0.6))
                        .foregroundStyle((m.espejos[clave] ?? false) ? Color.black : Color.white)
                        .clipShape(Circle())
                }
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                Button { m.rotarImagenManual(nombre: clave) } label: {
                    Image(systemName: "rotate.right.fill")
                        .font(.subheadline).negrita()
                        .padding(9)
                        .background(.black.opacity(0.6))
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }
                .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(enPrograma ? Color.red : Color.white.opacity(0.22),
                        lineWidth: enPrograma ? 2.5 : 1))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) {
                m.cambiarPrograma(clave) } }
            .onLongPressGesture(minimumDuration: 0.6) {
                m.ciclarNombrePlano(clave)
            }
        }
    }

    private var rejillaStickers: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    Text("Toca para añadir. Puedes poner varios; cada uno se mueve arrastrando, se cierra con doble clic y se agranda con pellizco o +/−.")
                        .font(.subheadline).foregroundStyle(.gray)
                        .multilineTextAlignment(.center)
                    Toggle(isOn: $m.animarStickers) {
                        Label("Animar stickers", systemImage: "wand.and.stars")
                            .font(.headline).foregroundStyle(.white)
                    }
                    .tint(doradoViper)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.white.opacity(0.08)).cornerRadius(12)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)],
                              spacing: 12) {
                        ForEach(1...27, id: \.self) { indice in
                            let puestos = m.stickersPuestos
                                .filter { $0.indice == indice }.count
                            Button {
                                m.ponerSticker(indice)
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(puestos > 0
                                              ? doradoViper.opacity(0.35)
                                              : Color.white.opacity(0.08))
                                    if let img = m.imagenSticker(indice) {
                                        Image(uiImage: img).resizable()
                                            .scaledToFit().padding(6)
                                    }
                                    if puestos > 0 {
                                        Text("\(puestos)")
                                            .font(.caption).negrita()
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(doradoViper)
                                            .foregroundStyle(.black)
                                            .clipShape(Capsule()).padding(6)
                                    }
                                    if RealizadorModelo.stickersAnimados[indice] != nil {
                                        Image(systemName: "play.circle.fill")
                                            .foregroundStyle(doradoViper)
                                            .frame(maxWidth: .infinity,
                                                   maxHeight: .infinity,
                                                   alignment: .bottomLeading)
                                            .padding(6)
                                    }
                                }
                                .frame(height: 104)
                            }
                        }
                    }
                    if !m.stickersPuestos.isEmpty {
                        Button(role: .destructive) {
                            m.quitarTodosStickers()
                        } label: {
                            Label("Quitar todos (\(m.stickersPuestos.count))",
                                  systemImage: "trash.fill")
                                .font(.headline)
                        }
                        .padding(.bottom, 20)
                    }
                }
                .padding(16)
            }
            .background(fondo.ignoresSafeArea())
            .navigationTitle("Stickers")
            .toolbar {
                Button("Hecho") { verStickers = false }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func imgEsHorizontal(_ clave: String) -> Bool {
        guard let img = m.imagenes[clave] else { return false }
        return img.size.width > img.size.height
    }

    private func chip(_ texto: String, icono: String, activo: Bool,
                      accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Label(texto, systemImage: icono)
                .font(.headline).negrita()
                .padding(.horizontal, 18)
                .frame(minHeight: 54)
                .background(activo
                    ? AnyShapeStyle(LinearGradient(
                        colors: [Color(red: 0.95, green: 0.78, blue: 0.38),
                                 doradoViper],
                        startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(Color.white.opacity(0.08)))
                .foregroundStyle(activo ? Color.black : Color.white)
                .cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .stroke(activo ? doradoViper : Color.white.opacity(0.14),
                            lineWidth: 1))
        }
    }

    private func grupo(_ titulo: String) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(doradoViper).frame(width: 3, height: 16)
            Text(titulo).font(.caption).negrita().trackingViper(1.5)
                .foregroundStyle(doradoViper)
        }
        .padding(.trailing, 2)
    }

    @ViewBuilder private var consola: some View {
        ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 12) {
            // Nivel taller · Fase A: confianza antes de la sesion
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    grupo("SESIÓN")
                    chip("Checklist 30 s", icono: "list.bullet",
                         activo: false) { verChecklist = true }
                    chip("Prueba de audio 10 s", icono: "waveform",
                         activo: m.pruebaAudioOK == true) {
                        verPruebaAudio = true
                    }
                    chip("Audio protegido", icono: "shield.fill",
                         activo: m.proteccionAudio) {
                        m.proteccionAudio.toggle()
                    }
                    chip("Guardar encuadre", icono: "camera.viewfinder",
                         activo: m.fotoEncuadre != nil) {
                        m.guardarFotoEncuadre()
                    }
                    chip("Ver encuadre", icono: "rectangle.on.rectangle",
                         activo: m.mostrarFotoEncuadre) {
                        m.mostrarFotoEncuadre.toggle()
                    }
                    grupo("AUTO BEAT")
                    chip("Cada 8", icono: "metronome.fill",
                         activo: m.autoBeatFrases == 8) { m.autoBeatFrases = 8 }
                    chip("Cada 16", icono: "metronome.fill",
                         activo: m.autoBeatFrases == 16) { m.autoBeatFrases = 16 }
                    chip("Cada 32", icono: "metronome.fill",
                         activo: m.autoBeatFrases == 32) { m.autoBeatFrases = 32 }
                    if !m.momentos.isEmpty {
                        chip("Momentos: \(m.momentos.count)",
                             icono: "star.fill", activo: true) {
                            m.mensaje = "⭐ \(m.momentos.count) momentos marcados en esta sesión"
                        }
                        chip("Limpiar momentos", icono: "trash.fill",
                             activo: false) { m.momentos = [] }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    grupo("PERFILES")
                    ForEach(m.perfiles) { perfil in
                        chip(perfil.nombre, icono: "person.crop.rectangle.fill",
                             activo: false) { m.aplicarPerfil(perfil) }
                            .onLongPressGesture(minimumDuration: 0.7) {
                                m.borrarPerfil(perfil)
                                m.mensaje = "Perfil «\(perfil.nombre)» borrado"
                            }
                    }
                    TextField("Nombre del perfil", text: $nombrePerfilNuevo)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.white.opacity(0.08))
                        .foregroundStyle(.white).cornerRadius(11)
                        .frame(width: 210)
                    chip("Guardar perfil", icono: "square.and.arrow.down.fill",
                         activo: false) {
                        m.guardarPerfil(nombre: nombrePerfilNuevo)
                        nombrePerfilNuevo = ""
                    }
                    Text("Mantén pulsado un perfil para borrarlo")
                        .font(.caption).foregroundStyle(.gray)
                }
            }
            // Linea 1: transiciones de camara
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    grupo("TRANSICIÓN")
                    chip("Corte", icono: "scissors", activo: m.transicionTipo == "Corte") { m.transicionTipo = "Corte" }
                    chip("Fundido", icono: "circle.lefthalf.filled", activo: m.transicionTipo == "Fundido") { m.transicionTipo = "Fundido" }
                    chip("Barrido", icono: "arrow.right.to.line", activo: m.transicionTipo == "Barrido") { m.transicionTipo = "Barrido" }
                    chip("Zoom", icono: "plus.magnifyingglass", activo: m.transicionTipo == "Zoom") { m.transicionTipo = "Zoom" }
                    chip("Flash", icono: "bolt.fill", activo: m.transicionTipo == "Flash") { m.transicionTipo = "Flash" }
                    chip("Glitch", icono: "waveform.path", activo: m.transicionTipo == "Glitch") { m.transicionTipo = "Glitch" }
                    chip("Stinger", icono: "sparkles", activo: m.transicionTipo == "Stinger") { m.transicionTipo = "Stinger" }
                    chip("Giro 3D", icono: "cube.transparent", activo: m.transicionTipo == "Giro 3D") { m.transicionTipo = "Giro 3D" }
                    chip("Pixel", icono: "square.grid.3x3.fill", activo: m.transicionTipo == "Pixel") { m.transicionTipo = "Pixel" }
                    chip("RGB", icono: "camera.filters", activo: m.transicionTipo == "RGB") { m.transicionTipo = "RGB" }
                    chip("Destello", icono: "sun.max.fill", activo: m.transicionTipo == "Destello") { m.transicionTipo = "Destello" }
                    chip("Círculo", icono: "record.circle", activo: m.transicionTipo == "Círculo") { m.transicionTipo = "Círculo" }
                    chip("Estela", icono: "wind", activo: m.transicionTipo == "Estela") { m.transicionTipo = "Estela" }
                    chip("Explosión", icono: "burst.fill", activo: m.transicionTipo == "Explosión") { m.transicionTipo = "Explosión" }
                    chip("Vinilo", icono: "opticaldisc.fill", activo: m.transicionTipo == "Vinilo") { m.transicionTipo = "Vinilo" }
                    chip("Corte auto", icono: "bolt.horizontal.circle.fill", activo: m.corteAutomatico) { m.corteAutomatico.toggle() }
                }
            }
            // Linea 2: efectos de imagen y overlays colocables
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    grupo("EFECTOS")
                    chip("Natural", icono: "camera.fill", activo: m.filtro == "Natural") { m.filtro = "Natural" }
                    chip("Neón", icono: "lightbulb.fill", activo: m.filtro == "Neón") { m.filtro = "Neón" }
                    chip("Dorado", icono: "sun.max.fill", activo: m.filtro == "Dorado") { m.filtro = "Dorado" }
                    chip("B/N", icono: "circle.righthalf.filled", activo: m.filtro == "B/N") { m.filtro = "B/N" }
                    grupo("OVERLAYS")
                    chip("Logo", icono: "seal.fill", activo: m.logoVisible) { m.logoVisible.toggle() }
                    chip("@dj.viper33", icono: "at", activo: m.marcaVisible) { m.marcaVisible.toggle() }
                    chip("Rótulo", icono: "textformat", activo: m.rotuloVisible) {
                        m.rotuloVisible.toggle(); m.rotuloCambiado()
                    }
                    chip("Beat", icono: "bolt.heart.fill", activo: m.beatActivo) { m.beatActivo.toggle() }
                    chip("Contador", icono: "metronome.fill", activo: m.contadorBeatsVisible) { m.contadorBeatsVisible.toggle() }
                    chip("Espectro", icono: "chart.bar.fill", activo: m.espectroVisible && !m.vuVisible) {
                        m.espectroVisible.toggle(); if m.espectroVisible { m.vuVisible = false }
                    }
                    chip("Onda RB", icono: "waveform", activo: m.ondaRekordbox) { m.ondaRekordbox.toggle() }
                    chip("VU", icono: "gauge.with.needle.fill", activo: m.vuVisible) { m.vuVisible.toggle() }
                    chip("Empuje", icono: "video.fill", activo: m.empujeActivo) { m.empujeActivo.toggle() }
                    chip("Stickers", icono: "face.smiling.fill", activo: !m.stickersPuestos.isEmpty) { verStickers = true }
                    chip("Animar", icono: "wand.and.stars", activo: m.animarStickers) { m.animarStickers.toggle() }
                }
            }
            // Linea 3: vista, formato de grabacion y ajustes
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    grupo("VISTA")
                    chip("Solo", icono: "rectangle.fill", activo: m.layout == "Solo") { m.layout = "Solo" }
                    chip("PiP", icono: "pip.fill", activo: m.layout == "PiP") { m.layout = "PiP" }
                    chip("Partida", icono: "rectangle.split.2x1.fill", activo: m.layout == "Partida") { m.layout = "Partida" }
                    chip("Rejilla", icono: "square.grid.2x2.fill", activo: m.layout == "Rejilla") { m.layout = "Rejilla" }
                    chip("Foco", icono: "rectangle.righthalf.inset.filled", activo: m.layout == "Foco") { m.layout = "Foco" }
                    if m.layout == "Partida" {
                        chip("Vertical", icono: "arrow.up.and.down", activo: m.partidaVertical) { m.partidaVertical = true }
                        chip("Horizontal", icono: "arrow.left.and.right", activo: !m.partidaVertical) { m.partidaVertical = false }
                    }
                    grupo("FORMATO")
                    chip("Auto", icono: "wand.and.rays", activo: m.formatoGrabacion == "Auto") { m.formatoGrabacion = "Auto" }
                    chip("9:16", icono: "rectangle.portrait.fill", activo: m.formatoGrabacion == "Vertical") { m.formatoGrabacion = "Vertical" }
                    chip("16:9", icono: "rectangle.fill", activo: m.formatoGrabacion == "Horizontal") { m.formatoGrabacion = "Horizontal" }
                    chip("1:1", icono: "square.fill", activo: m.formatoGrabacion == "Cuadrado") { m.formatoGrabacion = "Cuadrado" }
                    chip("Cuenta atrás", icono: "timer", activo: m.cuentaAtrasActiva) { m.cuentaAtrasActiva.toggle() }
                    chip("Zoom −", icono: "minus.magnifyingglass", activo: false) {
                        m.zoomNivel = max(1.0, m.zoomNivel - 0.15)
                    }
                    chip("Zoom +", icono: "plus.magnifyingglass", activo: false) {
                        m.zoomNivel = min(2.2, m.zoomNivel + 0.15)
                    }
                    TextField("Título del tema", text: $m.tituloTema)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.white.opacity(0.08))
                        .foregroundStyle(.white).cornerRadius(11)
                        .frame(width: 240)
                        .onSubmit { m.rotuloCambiado() }
                }
            }
            if m.beatActivo {
                HStack(spacing: 12) {
                    grupo("SINCRONÍA BEAT")
                    Text("antes").font(.caption).foregroundStyle(.gray)
                    Slider(value: $m.ajusteBeatMs, in: -200...200, step: 10)
                        .tint(doradoViper).frame(maxWidth: 420)
                    Text("después").font(.caption).foregroundStyle(.gray)
                    Text("\(Int(m.ajusteBeatMs)) ms")
                        .font(.subheadline).negrita().foregroundStyle(.white)
                        .frame(width: 76, alignment: .leading)
                    chip("0", icono: "arrow.counterclockwise", activo: false) {
                        m.ajusteBeatMs = 0
                    }
                }
            }
            Divider().overlay(Color.white.opacity(0.12))
            HStack(spacing: 16) {
                Button { verGrabaciones = true } label: {
                    Label("Ver grabaciones", systemImage: "play.rectangle.fill")
                        .font(.headline).negrita()
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(Color.white.opacity(0.10))
                        .foregroundStyle(.white).cornerRadius(16)
                }
                if let mensaje = m.mensaje {
                    Text(mensaje).font(.subheadline).foregroundStyle(.white)
                }
                Spacer()
                Text("Toca una cámara para ponerla en programa")
                    .font(.caption).foregroundStyle(.gray)
            }
        }
        .padding(14)
        }
        .background(tarjeta)
        .cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18)
            .stroke(Color.white.opacity(0.10), lineWidth: 1))
    }
}


// MARK: - Directo a redes: destinos RTMP con clave (TikTok, Facebook,
// YouTube, Instagram y personalizado). La clave se guarda en el llavero
// del dispositivo, nunca en la app ni en el repositorio.

struct DestinoDirecto {
    let nombre: String
    let icono: String
    let servidorPorDefecto: String
    let nota: String
}

let destinosDirecto: [DestinoDirecto] = [
    DestinoDirecto(
        nombre: "TikTok", icono: "music.note",
        servidorPorDefecto: "",
        nota: "En el ordenador, TikTok LIVE Producer te da la URL del servidor y la clave de cada directo (clave nueva cada vez). TikTok solo da clave a algunas cuentas: si no te aparece, tu cuenta aún no tiene ese acceso. Formato vertical 9:16."),
    DestinoDirecto(
        nombre: "Facebook", icono: "f.circle.fill",
        servidorPorDefecto: "rtmps://live-api-s.facebook.com:443/rtmp/",
        nota: "La clave sale de Facebook Live Producer (facebook.com/live/producer), en «Software de streaming». Activa la clave persistente allí si no quieres copiarla cada vez."),
    DestinoDirecto(
        nombre: "YouTube", icono: "play.rectangle.fill",
        servidorPorDefecto: "rtmp://a.rtmp.youtube.com/live2",
        nota: "La clave está en YouTube Studio, «Emitir en directo». Puedes crear una clave reutilizable para no copiarla cada vez."),
    DestinoDirecto(
        nombre: "Instagram", icono: "camera.fill",
        servidorPorDefecto: "",
        nota: "Instagram solo deja emitir con clave a cuentas profesionales públicas con 1.000 seguidores o más, desde instagram.com (Crear → Directo, Live Producer): te da URL y clave para ese directo y hay que pulsar «Emitir» también allí. Sin esos requisitos, graba en vertical 9:16 y sube el vídeo."),
    DestinoDirecto(
        nombre: "Personal", icono: "antenna.radiowaves.left.and.right",
        servidorPorDefecto: "",
        nota: "Cualquier servidor RTMP o RTMPS: pega la URL del servidor y tu clave."),
]

struct VistaDirecto: View {
    @ObservedObject var m: RealizadorModelo
    @Environment(\.dismiss) private var cerrar
    @State private var servidor = ""
    @State private var clave = ""
    @State private var aviso: String? = nil
    @State private var copyrightEntendido = false
    private let fondo = Color(red: 0.07, green: 0.07, blue: 0.09)
    private let tarjeta = Color(red: 0.13, green: 0.13, blue: 0.16)

    private var destino: DestinoDirecto {
        destinosDirecto.first { $0.nombre == m.destinoDirecto }
            ?? destinosDirecto[0]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    if let logo = cargarLogoViper() {
                        Image(uiImage: logo).resizable().scaledToFit()
                            .frame(height: 34)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DIRECTO A REDES").font(.headline).negrita()
                            .trackingViper(2).foregroundStyle(.white)
                        Text("Tu programa, con logo y beat, en directo")
                            .font(.caption).foregroundStyle(.gray)
                    }
                    Spacer()
                    Button("Cerrar") { cerrar() }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Color.white.opacity(0.10))
                        .foregroundStyle(.white).cornerRadius(11)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(destinosDirecto, id: \.nombre) { d in
                            Button {
                                m.destinoDirecto = d.nombre
                                copyrightEntendido = false
                                cargarDestino()
                            } label: {
                                Label(d.nombre, systemImage: d.icono)
                                    .font(.headline).negrita()
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 54)
                                    .background(m.destinoDirecto == d.nombre
                                        ? doradoViper
                                        : Color.white.opacity(0.08))
                                    .foregroundStyle(
                                        m.destinoDirecto == d.nombre
                                        ? Color.black : Color.white)
                                    .cornerRadius(14)
                            }
                        }
                    }
                }

                Text(destino.nota)
                    .font(.subheadline).foregroundStyle(.gray)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    Text("URL DEL SERVIDOR").font(.caption).negrita()
                        .trackingViper(1.5).foregroundStyle(doradoViper)
                    TextField("rtmps://…", text: $servidor)
                        .textFieldStyle(.plain)
                        .font(.body).foregroundStyle(.white)
                        .padding(14).background(tarjeta).cornerRadius(12)
                        .autocorrectionDisabled(true)
                    Text("CLAVE DE EMISIÓN").font(.caption).negrita()
                        .trackingViper(1.5).foregroundStyle(doradoViper)
                    SecureField("Pega tu clave", text: $clave)
                        .textFieldStyle(.plain)
                        .font(.body).foregroundStyle(.white)
                        .padding(14).background(tarjeta).cornerRadius(12)
                    Text("La clave se guarda solo en el llavero de este dispositivo. No la compartas: quien la tenga puede emitir en tu cuenta.")
                        .font(.caption).foregroundStyle(.gray)
                }

                // Aviso de copyright por destino + red de seguridad local
                VStack(alignment: .leading, spacing: 10) {
                    Label("Antes de emitir en \(destino.nombre)",
                          systemImage: "exclamationmark.shield.fill")
                        .font(.headline).negrita().foregroundStyle(.orange)
                    Text(avisoCopyright)
                        .font(.subheadline).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Viper33 Live grabará también en local, siempre a la vez que el directo. Si la plataforma corta o silencia, tu sesión queda guardada en Fotos.",
                          systemImage: "record.circle.fill")
                        .font(.subheadline).foregroundStyle(.gray)
                        .fixedSize(horizontal: false, vertical: true)
                    if !m.enDirecto {
                        Button { copyrightEntendido.toggle() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: copyrightEntendido
                                      ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(copyrightEntendido
                                                     ? .green : .gray)
                                Text("Entendido, emito bajo mi responsabilidad")
                                    .font(.body).negrita()
                                    .foregroundStyle(.white)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12)).cornerRadius(14)
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.orange.opacity(0.55), lineWidth: 1.2))

                if let estado = m.estadoDirecto {
                    Label(estado, systemImage: m.enDirecto
                          ? "dot.radiowaves.left.and.right"
                          : "info.circle.fill")
                        .font(.subheadline).negrita()
                        .foregroundStyle(m.enDirecto ? Color.red : .white)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tarjeta).cornerRadius(12)
                }
                if let aviso {
                    Text(aviso).font(.subheadline)
                        .foregroundStyle(.orange)
                }

                if m.enDirecto {
                    Button {
                        m.pararDirecto()
                    } label: {
                        Label("Parar el directo", systemImage: "stop.fill")
                            .font(.title3).negrita()
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(Color.red).foregroundStyle(.white)
                            .cornerRadius(16)
                    }
                } else {
                    Button {
                        empezar()
                    } label: {
                        Label("Empezar directo en \(destino.nombre)",
                              systemImage: "antenna.radiowaves.left.and.right")
                            .font(.title3).negrita()
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(doradoViper)
                            .foregroundStyle(.black).cornerRadius(16)
                    }
                }

                Text("Consejo de cabina: para TikTok e Instagram usa formato 9:16; para Facebook y YouTube, 16:9. El sonido sale de la entrada del realizador (tu mesa por USB si está conectada).")
                    .font(.caption).foregroundStyle(.gray)
            }
            .padding(20)
        }
        .background(fondo.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { cargarDestino() }
    }

    private var avisoCopyright: String {
        switch destino.nombre {
        case "TikTok":
            return "TikTok puede silenciar o cortar el directo si detecta música con copyright, aunque la pinches tú. No hay licencia DJ en TikTok."
        case "Instagram":
            return "Instagram puede silenciar o cortar el directo por copyright. Además, emitir con clave exige cuenta profesional pública con 1.000 seguidores o más."
        case "Facebook":
            return "Facebook puede silenciar, bloquear por países o cortar el directo si detecta música con copyright."
        case "YouTube":
            return "YouTube puede poner reclamaciones, silenciar tramos o cortar el directo por copyright. Revisa el estado en YouTube Studio durante la emisión."
        default:
            return "Comprueba que tu servidor o plataforma permite emitir la música que vas a pinchar; muchas cortan o silencian por copyright."
        }
    }

    private func cargarDestino() {
        servidor = UserDefaults.standard.string(
            forKey: "servidorDirecto-\(m.destinoDirecto)")
            ?? destino.servidorPorDefecto
        clave = LlavesDirecto.leer(servicio: m.destinoDirecto) ?? ""
        aviso = nil
    }

    private func empezar() {
        let url = servidor.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = clave.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.hasPrefix("rtmp://") || url.hasPrefix("rtmps://") else {
            aviso = "Falta la URL del servidor (empieza por rtmp:// o rtmps://)."
            return
        }
        guard !k.isEmpty else {
            aviso = "Falta la clave de emisión de \(destino.nombre)."
            return
        }
        guard copyrightEntendido else {
            aviso = "Marca «Entendido» en el aviso de copyright antes de emitir."
            return
        }
        aviso = nil
        UserDefaults.standard.set(url,
            forKey: "servidorDirecto-\(m.destinoDirecto)")
        LlavesDirecto.guardar(servicio: m.destinoDirecto, clave: k)
        m.empezarDirecto(urlServidor: url, clave: k)
    }
}

struct MuestraOnda {
    var graves: Float
    var medios: Float
    var agudos: Float
}

// MARK: - Monitor de audio del iPad: espectro, beat sincronizado (PLL) y BPM
//
// Sincronía del efecto Beat, tres capas:
// 1. Onset rápido: el bombo se detecta en el dominio temporal con un
//    paso-bajo de graves y bloques de 256 muestras (~5 ms), con umbral
//    adaptativo sobre el fondo. Antes se esperaba a la FFT de 1024 y a
//    superar 2,2x la media: el flash llegaba tarde.
// 2. PLL de beat: con el periodo y la fase estimados se predice el
//    siguiente golpe y el compositor dispara el efecto justo en él,
//    aunque la detección de ese golpe aún no haya llegado. Si falta un
//    golpe (breakdown), sigue unos compases y luego se apaga solo.
// 3. Compensación de retardo: la imagen llega por wifi con ~100 ms de
//    retardo frente al audio USB, así que el ancla del efecto se retrasa
//    `ajusteSegundos` (deslizador -200..+200 ms en la UI, guardado).

final class MonitorAudio: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    var alRecibirAudio: ((CMSampleBuffer) -> Void)?
    var alAnalizar: (([Float], Int, MuestraOnda) -> Void)?
    // ancla (golpe corregido + ajuste), periodo, válido hasta
    var alBeat: ((Date, Double, Date) -> Void)?
    // nivel RMS dB, pico dB de entrada, saturando, fuente real, es USB
    var alNivelAudio: ((Double, Double, Bool, String, Bool) -> Void)?
    var ajusteSegundos: Double = 0.08
    // Fase A: audio protegido (limitador suave + ganancia prudente)
    var proteccionActiva = true
    private var gananciaAuto: Float = 1
    private var ultimoNivelEmitido = Date.distantPast
    private var saturandoHasta = Date.distantPast
    private var sesion = AVCaptureSession()
    private let cola = DispatchQueue(label: "monitor.audio")
    private let fftSetup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))
    private var ventana = [Float](repeating: 0, count: 1024)
    private var ultimasMuestras = [Float](repeating: 0, count: 1024)
    private var espectroSuave = [Float](repeating: 0, count: 24)

    // Onset de bombo
    private var pasoBajo: Float = 0
    private var energiaFondo: Float = 1e-6
    private var energiaPrevia: Float = 0
    private var ultimoOnset = Date.distantPast

    // PLL
    private var periodo: Double = 0          // segundos por golpe, 0 = sin enganche
    private var proximoGolpe: Date? = nil    // predicción del siguiente golpe
    private var golpesSeguidos = 0
    private var fallosSeguidos = 0

    override init() {
        super.init()
        vDSP_hann_window(&ventana, 1024, Int32(vDSP_HANN_NORM))
    }

    // Qué entrada está usando de verdad el realizador. La UI lo dice
    // tal cual: si no es USB, no es la mesa aunque esté conectada.
    func fuenteActual() -> (String, Bool) {
        let sesionAV = AVAudioSession.sharedInstance()
        if let entrada = sesionAV.currentRoute.inputs.first {
            switch entrada.portType {
            case .usbAudio:
                return ("USB · \(entrada.portName)", true)
            case .builtInMic:
                if let usb = sesionAV.availableInputs?.first(
                    where: { $0.portType == .usbAudio }) {
                    return ("USB conectado pero no en uso · \(usb.portName)", false)
                }
                return ("Micrófono de este dispositivo", false)
            case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE:
                return ("Bluetooth · \(entrada.portName)", false)
            case .headsetMic:
                return ("Micro de auriculares · \(entrada.portName)", false)
            default:
                return (entrada.portName, false)
            }
        }
        return ("Sin entrada de audio", false)
    }

    // Una fuente maestra bloqueada: si hay USB (la mesa), se fuerza esa
    // entrada y se reafirma si la ruta cambia sola a mitad de sesión.
    private func bloquearFuenteUSB() {
        let sesionAV = AVAudioSession.sharedInstance()
        guard let usb = sesionAV.availableInputs?.first(
            where: { $0.portType == .usbAudio }) else { return }
        if sesionAV.currentRoute.inputs.first?.portType != .usbAudio {
            try? sesionAV.setPreferredInput(usb)
        }
    }

    func arrancar(fin: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            guard ok else { fin(false); return }
            self.cola.async { fin(self.configurar()) }
        }
    }

    private func configurar() -> Bool {
        let sesionAV = AVAudioSession.sharedInstance()
        try? sesionAV.setCategory(.playAndRecord, mode: .default,
                                  options: [.defaultToSpeaker, .allowBluetooth])
        // Buffers pequeños: menos retardo entre el golpe y su detección
        try? sesionAV.setPreferredSampleRate(48000)
        try? sesionAV.setPreferredIOBufferDuration(0.005)
        try? sesionAV.setActive(true)
        bloquearFuenteUSB()
        NotificationCenter.default.removeObserver(
            self, name: AVAudioSession.routeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(rutaCambiada),
            name: AVAudioSession.routeChangeNotification, object: nil)
        sesion = AVCaptureSession()
        guard let micro = AVCaptureDevice.default(for: .audio),
              let entrada = try? AVCaptureDeviceInput(device: micro),
              sesion.canAddInput(entrada) else { return false }
        sesion.addInput(entrada)
        let salida = AVCaptureAudioDataOutput()
        salida.setSampleBufferDelegate(self, queue: cola)
        guard sesion.canAddOutput(salida) else { return false }
        sesion.addOutput(salida)
        sesion.startRunning()
        return true
    }

    @objc private func rutaCambiada() {
        cola.async { self.bloquearFuenteUSB() }
    }

    func parar() {
        NotificationCenter.default.removeObserver(
            self, name: AVAudioSession.routeChangeNotification, object: nil)
        cola.async { self.sesion.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        medirYProteger(sampleBuffer)
        alRecibirAudio?(sampleBuffer)
        analizar(sampleBuffer)
    }

    // Mide nivel/pico de entrada y, si la protección está activa,
    // aplica ganancia automática prudente + limitador suave sobre el
    // propio buffer que va a grabación y directo. El pico que se
    // reporta es el de entrada: si la mesa llega saturada, se avisa
    // aunque el limitador salve la grabación.
    private func medirYProteger(_ buffer: CMSampleBuffer) {
        guard let formato = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(
                formato)?.pointee,
              let bloque = CMSampleBufferGetDataBuffer(buffer) else { return }
        var longitud = 0
        var puntero: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(bloque, atOffset: 0,
                                          lengthAtOffsetOut: nil,
                                          totalLengthOut: &longitud,
                                          dataPointerOut: &puntero) == noErr,
              let puntero, longitud > 0,
              CMBlockBufferIsRangeContiguous(bloque, atOffset: 0,
                                             length: longitud) else { return }
        let esFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bytesPorMuestra = esFloat ? 4 : 2
        guard Int(asbd.mBitsPerChannel) == bytesPorMuestra * 8 else { return }
        let total = longitud / bytesPorMuestra
        guard total > 0 else { return }

        // Ganancia automática lenta hacia RMS -20 dB, solo con música
        // presente; nunca persigue silencios ni bombea en los breaks.
        func gananciaPara(rms: Float) -> Float {
            guard proteccionActiva, rms > 0.003 else { return gananciaAuto }
            let objetivo: Float = 0.1   // -20 dBFS RMS
            var deseada = objetivo / rms
            deseada = min(4.0, max(0.25, deseada))
            gananciaAuto += (deseada - gananciaAuto) * 0.02
            return gananciaAuto
        }
        func limitar(_ x: Float, ganancia: Float) -> Float {
            guard proteccionActiva else { return x }
            let y = x * ganancia
            let a = abs(y)
            if a <= 0.8 { return y }
            let suave = 0.8 + 0.18 * Float(tanh(Double((a - 0.8) / 0.18)))
            return y < 0 ? -suave : suave
        }

        var sumaCuadrados: Double = 0
        var pico: Float = 0
        if esFloat {
            puntero.withMemoryRebound(to: Float.self, capacity: total) { p in
                for i in 0..<total {
                    sumaCuadrados += Double(p[i] * p[i])
                    pico = max(pico, abs(p[i]))
                }
                let rms = Float(sqrt(sumaCuadrados / Double(total)))
                let g = gananciaPara(rms: rms)
                if proteccionActiva {
                    for i in 0..<total { p[i] = limitar(p[i], ganancia: g) }
                }
                emitirNivel(rms: rms, pico: pico)
            }
        } else {
            puntero.withMemoryRebound(to: Int16.self, capacity: total) { p in
                for i in 0..<total {
                    let v = Float(p[i]) / 32768
                    sumaCuadrados += Double(v * v)
                    pico = max(pico, abs(v))
                }
                let rms = Float(sqrt(sumaCuadrados / Double(total)))
                let g = gananciaPara(rms: rms)
                if proteccionActiva {
                    for i in 0..<total {
                        let v = limitar(Float(p[i]) / 32768, ganancia: g)
                        p[i] = Int16(max(-32768, min(32767, v * 32767)))
                    }
                }
                emitirNivel(rms: rms, pico: pico)
            }
        }
    }

    private func emitirNivel(rms: Float, pico: Float) {
        let ahora = Date()
        if pico > 0.89 { saturandoHasta = ahora.addingTimeInterval(3) }
        guard ahora.timeIntervalSince(ultimoNivelEmitido) > 0.1 else { return }
        ultimoNivelEmitido = ahora
        let nivelDB = rms > 0 ? 20 * log10(Double(rms)) : -60
        let picoDB = pico > 0 ? 20 * log10(Double(pico)) : -60
        let fuente = fuenteActual()
        alNivelAudio?(max(-60, nivelDB), max(-60, picoDB),
                      ahora < saturandoHasta, fuente.0, fuente.1)
    }

    private func analizar(_ buffer: CMSampleBuffer) {
        guard let formato = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formato)?.pointee,
              let bloque = CMSampleBufferGetDataBuffer(buffer) else { return }
        var longitud = 0
        var puntero: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(bloque, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: &longitud,
                                          dataPointerOut: &puntero) == noErr,
              let puntero, longitud > 0 else { return }
        let canales = max(1, Int(asbd.mChannelsPerFrame))
        let esFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        var muestras: [Float] = []
        if esFloat {
            let total = longitud / 4
            puntero.withMemoryRebound(to: Float.self, capacity: total) { p in
                var i = 0
                while i < total { muestras.append(p[i]); i += canales }
            }
        } else {
            let total = longitud / 2
            puntero.withMemoryRebound(to: Int16.self, capacity: total) { p in
                var i = 0
                while i < total { muestras.append(Float(p[i]) / 32768); i += canales }
            }
        }
        guard !muestras.isEmpty else { return }
        let sr = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000

        // Instante real de la primera muestra según el reloj host de captura,
        // para fechar el onset cuando sonó y no cuando llegó el buffer.
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        let hostAhora = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let inicioBuffer = (pts.isFinite && pts > 0 && hostAhora > pts)
            ? Date().addingTimeInterval(-(hostAhora - pts))
            : Date().addingTimeInterval(-Double(muestras.count) / sr)

        detectarBombo(muestras: muestras, sr: sr, inicio: inicioBuffer)

        // Espectro por FFT (solo visual, su retardo no importa)
        ultimasMuestras.append(contentsOf: muestras)
        if ultimasMuestras.count > 1024 {
            ultimasMuestras.removeFirst(ultimasMuestras.count - 1024)
        }
        guard ultimasMuestras.count == 1024, let fftSetup else { return }
        var real = [Float](repeating: 0, count: 512)
        var imag = [Float](repeating: 0, count: 512)
        var entrada = [Float](repeating: 0, count: 1024)
        vDSP_vmul(ultimasMuestras, 1, ventana, 1, &entrada, 1, 1024)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!,
                                            imagp: ip.baseAddress!)
                entrada.withUnsafeBufferPointer { ep in
                    ep.baseAddress!.withMemoryRebound(to: DSPComplex.self,
                                                      capacity: 512) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, 512)
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, 10, FFTDirection(kFFTDirection_Forward))
                var mags = [Float](repeating: 0, count: 512)
                vDSP_zvmags(&split, 1, &mags, 1, 512)
                procesarEspectro(mags: mags, frecuencia: sr)
            }
        }
    }

    // Bombo en bloques de 256 muestras: paso-bajo ~180 Hz + subida brusca
    // de energía de graves sobre un fondo adaptativo que no se contamina
    // con los propios golpes.
    private func detectarBombo(muestras: [Float], sr: Double, inicio: Date) {
        let alfa = Float(1 - exp(-2 * Double.pi * 180 / sr))
        let bloque = 256
        var i = 0
        while i < muestras.count {
            let fin = min(i + bloque, muestras.count)
            var energia: Float = 0
            for j in i..<fin {
                pasoBajo += alfa * (muestras[j] - pasoBajo)
                energia += pasoBajo * pasoBajo
            }
            energia /= Float(fin - i)
            // El onset se fecha al principio del bloque donde sube la energía
            let tBloque = inicio.addingTimeInterval(Double(i) / sr)
            let refractario = periodo > 0 ? max(0.24, periodo * 0.55) : 0.28
            // Umbral alto y nivel minimo: con microfono, la TV o el ruido
            // de sala no deben disparar el beat sin musica de verdad.
            let esGolpe = energia > energiaFondo * 4.5
                && energia > energiaPrevia * 2.0
                && energia > 1.5e-4
                && tBloque.timeIntervalSince(ultimoOnset) > refractario
            if esGolpe {
                registrarOnset(tBloque)
            } else if energia < energiaFondo * 1.6 {
                // El fondo solo aprende en los valles entre golpes
                energiaFondo = energiaFondo * 0.97 + energia * 0.03
            } else {
                energiaFondo *= 1.0005   // deriva lenta si el nivel general sube
            }
            energiaPrevia = energia
            i = fin
        }
    }

    private func registrarOnset(_ t: Date) {
        let intervalo = t.timeIntervalSince(ultimoOnset)
        ultimoOnset = t

        if periodo <= 0 {
            // Sin enganche: el periodo sale del intervalo entre dos golpes
            if intervalo > 0.33, intervalo < 1.05 {
                periodo = intervalo
                golpesSeguidos = 2
            } else {
                golpesSeguidos = 1
            }
            proximoGolpe = t.addingTimeInterval(periodo > 0 ? periodo : 0.5)
            emitir(ancla: t)
            return
        }

        // Golpe predicho más cercano a este onset
        var predicho = proximoGolpe ?? t
        while predicho.timeIntervalSince(t) < -periodo / 2 {
            predicho = predicho.addingTimeInterval(periodo)
        }
        while predicho.timeIntervalSince(t) > periodo / 2 {
            predicho = predicho.addingTimeInterval(-periodo)
        }
        let error = t.timeIntervalSince(predicho)

        if abs(error) < periodo * 0.22 {
            // Enganchado: corregir fase y periodo poco a poco (PLL)
            fallosSeguidos = 0
            golpesSeguidos += 1
            let golpes = max(1.0, (intervalo / periodo).rounded())
            let periodoMedido = intervalo / golpes
            if periodoMedido > 0.33, periodoMedido < 1.05 {
                periodo = periodo * 0.82 + periodoMedido * 0.18
            }
            periodo = min(1.05, max(0.33, periodo))
            // Ancla suavizada entre predicción y onset real: sin tirones
            let ancla = predicho.addingTimeInterval(error * 0.45)
            proximoGolpe = ancla.addingTimeInterval(periodo)
            emitir(ancla: ancla)
        } else {
            // Fuera de fase: puede ser un redoble, un cambio de tema o un
            // falso positivo. Tres seguidos y se reengancha desde cero.
            fallosSeguidos += 1
            if fallosSeguidos >= 3 {
                periodo = 0
                golpesSeguidos = 1
                fallosSeguidos = 0
                proximoGolpe = nil
                if intervalo > 0.33, intervalo < 1.05 { periodo = intervalo }
                if periodo > 0 { proximoGolpe = t.addingTimeInterval(periodo) }
                emitir(ancla: t)
            }
            // Si es un fallo suelto no se toca la fase: el PLL sigue solo
        }
    }

    private func emitir(ancla: Date) {
        let p = periodo > 0 ? periodo : 0.5
        // Sin periodicidad estable (menos de 4 golpes enganchados) no se
        // dispara: golpes sueltos de TV/ruido no activan el efecto.
        guard golpesSeguidos >= 4 else {
            alBeat?(ancla.addingTimeInterval(ajusteSegundos), p, .distantPast)
            return
        }
        // Valido unos compases tras el ultimo onset: en un breakdown el
        // efecto sigue al tempo un poco y luego se apaga solo.
        let validoHasta = ultimoOnset.addingTimeInterval(p * 6 + 0.3)
        alBeat?(ancla.addingTimeInterval(ajusteSegundos), p, validoHasta)
    }

    private func procesarEspectro(mags: [Float], frecuencia: Double) {
        let sr = frecuencia > 0 ? frecuencia : 48000
        let hzPorBin = sr / 1024
        var barras = [Float](repeating: 0, count: 24)
        for i in 0..<24 {
            let f0 = 40 * pow(12000.0 / 40.0, Double(i) / 24)
            let f1 = 40 * pow(12000.0 / 40.0, Double(i + 1) / 24)
            let b0 = max(1, Int(f0 / hzPorBin)), b1 = max(b0 + 1, Int(f1 / hzPorBin))
            var suma: Float = 0
            for b in b0..<min(b1, 512) { suma += mags[b] }
            let media = suma / Float(max(1, min(b1, 512) - b0))
            let db = 10 * log10(max(media, 1e-12))
            barras[i] = min(1, max(0, (db + 55) / 55))
        }
        for i in 0..<24 {
            espectroSuave[i] = max(barras[i], espectroSuave[i] * 0.82)
        }
        let bpm = (periodo > 0 && golpesSeguidos >= 4)
            ? Int((60 / periodo).rounded()) : 0
        func banda(_ f0: Double, _ f1: Double) -> Float {
            let b0 = max(1, Int(f0 / hzPorBin)), b1 = max(b0 + 1, Int(f1 / hzPorBin))
            var suma: Float = 0
            for b in b0..<min(b1, 512) { suma += mags[b] }
            let media = suma / Float(max(1, min(b1, 512) - b0))
            let db = 10 * log10(max(media, 1e-12))
            return min(1, max(0, (db + 55) / 55))
        }
        let muestra = MuestraOnda(graves: banda(40, 200),
                                  medios: banda(200, 2000),
                                  agudos: banda(2000, 12000))
        alAnalizar?(espectroSuave, bpm, muestra)
    }
}

// MARK: - Grabador: programa compuesto (9:16 o 16:9) + audio del monitor -> Fotos

final class Grabador {
    private var escritor: AVAssetWriter?
    private var entradaVideo: AVAssetWriterInput?
    private var adaptador: AVAssetWriterInputPixelBufferAdaptor?
    private var entradaAudio: AVAssetWriterInput?
    private var urlSalida: URL?
    private var inicioPared = Date()
    private var inicioHost = CMTime.zero
    private var ultimoPTS = CMTime.negativeInfinity
    private let cola = DispatchQueue(label: "grabador")
    private let contextoCI = CIContext(options: [.useSoftwareRenderer: false])
    private(set) var grabando = false

    func arrancar(ancho: Int, alto: Int, fin: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { estado in
            guard estado == .authorized || estado == .limited else {
                fin(false); return
            }
            self.cola.async { fin(self.configurar(ancho: ancho, alto: alto)) }
        }
    }

    private func configurar(ancho: Int, alto: Int) -> Bool {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sesion-\(Int(Date().timeIntervalSince1970)).mp4")
        guard let esc = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let ajustesVideo: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: ancho, AVVideoHeightKey: alto,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000]
        ]
        let ev = AVAssetWriterInput(mediaType: .video, outputSettings: ajustesVideo)
        ev.expectsMediaDataInRealTime = true
        let ad = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: ev,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: ancho,
                kCVPixelBufferHeightKey as String: alto])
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
        grabando = true
        return true
    }

    func anadirFrame(cgImage: CGImage) {
        let pts = CMTime(seconds: Date().timeIntervalSince(inicioPared),
                         preferredTimescale: 600)
        cola.async {
            guard self.grabando, let ev = self.entradaVideo, ev.isReadyForMoreMediaData,
                  let ad = self.adaptador, pts > self.ultimoPTS else { return }
            var buffer: CVPixelBuffer?
            if let pool = ad.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            }
            guard let buffer else { return }
            self.contextoCI.render(CIImage(cgImage: cgImage), to: buffer)
            if ad.append(buffer, withPresentationTime: pts) { self.ultimoPTS = pts }
        }
    }

    func anadirAudio(_ sampleBuffer: CMSampleBuffer) {
        cola.async {
            guard self.grabando, let ea = self.entradaAudio,
                  ea.isReadyForMoreMediaData else { return }
            let ptsOriginal = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let pts = CMTimeSubtract(ptsOriginal, self.inicioHost)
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
    }

    func parar(fin: @escaping (Bool) -> Void) {
        cola.async {
            guard self.grabando, let esc = self.escritor, let url = self.urlSalida else {
                fin(false); return
            }
            self.grabando = false
            self.entradaVideo?.markAsFinished()
            self.entradaAudio?.markAsFinished()
            esc.finishWriting {
                guard esc.status == .completed else { fin(false); return }
                Grabador.guardarEnAlbum(url: url, fin: fin)
            }
        }
    }
}
extension Grabador {
    static let nombreAlbum = "Viper33 Live"
    static let nombreAlbumAnterior = "MultiCam Viper33"

    static func buscarAlbum(_ nombre: String = nombreAlbum) -> PHAssetCollection? {
        let opciones = PHFetchOptions()
        opciones.predicate = NSPredicate(format: "title = %@", nombre)
        return PHAssetCollection.fetchAssetCollections(
            with: .album, subtype: .any, options: opciones).firstObject
    }

    // Albumes a mostrar: el nuevo y, si existe, el anterior (no se pierde nada)
    static func albumesGrabaciones() -> [PHAssetCollection] {
        [buscarAlbum(), buscarAlbum(nombreAlbumAnterior)].compactMap { $0 }
    }

    // Guarda en la fototeca y ademas en el album propio «Viper33 Live»,
    // creandolo la primera vez. Si el album falla, guarda sin album.
    static func guardarEnAlbum(url: URL, fin: @escaping (Bool) -> Void) {
        func guardar(album: PHAssetCollection?) {
            PHPhotoLibrary.shared().performChanges {
                let solicitud = PHAssetChangeRequest
                    .creationRequestForAssetFromVideo(atFileURL: url)
                if let album, let marcador = solicitud?.placeholderForCreatedAsset,
                   let cambioAlbum = PHAssetCollectionChangeRequest(for: album) {
                    cambioAlbum.addAssets([marcador] as NSArray)
                }
            } completionHandler: { ok, _ in
                if ok { fin(true) }
                else if album != nil { guardar(album: nil) }
                else { fin(false) }
            }
        }
        if let album = buscarAlbum() {
            guardar(album: album)
        } else {
            PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest
                    .creationRequestForAssetCollection(withTitle: nombreAlbum)
            } completionHandler: { _, _ in
                guardar(album: buscarAlbum())
            }
        }
    }
}

// MARK: - Ver grabaciones (album propio, reproducir dentro de la app)

final class GrabacionesModelo: ObservableObject {
    @Published var activos: [PHAsset] = []
    @Published var miniaturas: [String: UIImage] = [:]
    @Published var mensaje: String? = nil
    @Published var reproductor: AVPlayer? = nil
    @Published var reproduciendo: String? = nil

    func cargar() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] estado in
            DispatchQueue.main.async {
                guard let self else { return }
                guard estado == .authorized || estado == .limited else {
                    self.mensaje = "Sin permiso de Fotos: activalo en Ajustes para ver las grabaciones."
                    return
                }
                let albumes = Grabador.albumesGrabaciones()
                guard !albumes.isEmpty else {
                    self.mensaje = "Aun no hay grabaciones en el album «Viper33 Live»."
                    return
                }
                let opciones = PHFetchOptions()
                opciones.sortDescriptors = [NSSortDescriptor(
                    key: "creationDate", ascending: false)]
                var lista: [PHAsset] = []
                var vistos = Set<String>()
                for album in albumes {
                    PHAsset.fetchAssets(in: album, options: opciones)
                        .enumerateObjects { activo, _, _ in
                            if activo.mediaType == .video,
                               vistos.insert(activo.localIdentifier).inserted {
                                lista.append(activo)
                            }
                        }
                }
                lista.sort {
                    ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast)
                }
                self.activos = lista
                self.mensaje = lista.isEmpty
                    ? "Aun no hay grabaciones en el album «Viper33 Live»." : nil
                for activo in lista { self.miniatura(activo) }
            }
        }
    }

    private func miniatura(_ activo: PHAsset) {
        let opciones = PHImageRequestOptions()
        opciones.deliveryMode = .opportunistic
        PHImageManager.default().requestImage(
            for: activo, targetSize: CGSize(width: 320, height: 320),
            contentMode: .aspectFill, options: opciones) { [weak self] imagen, _ in
            guard let imagen else { return }
            DispatchQueue.main.async {
                self?.miniaturas[activo.localIdentifier] = imagen
            }
        }
    }

    func reproducir(_ activo: PHAsset) {
        let opciones = PHVideoRequestOptions()
        opciones.deliveryMode = .automatic
        PHImageManager.default().requestAVAsset(
            forVideo: activo, options: opciones) { [weak self] avActivo, _, _ in
            guard let avActivo else { return }
            DispatchQueue.main.async {
                let reproductor = AVPlayer(playerItem: AVPlayerItem(asset: avActivo))
                self?.reproductor = reproductor
                self?.reproduciendo = activo.localIdentifier
                reproductor.play()
            }
        }
    }

    func pararReproduccion() {
        reproductor?.pause()
        reproductor = nil
        reproduciendo = nil
    }
}

struct GrabacionesView: View {
    @StateObject private var m = GrabacionesModelo()
    @Environment(\.dismiss) private var cerrar

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.09).ignoresSafeArea()
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    if let logo = cargarLogoViper() {
                        Image(uiImage: logo).resizable().scaledToFit()
                            .frame(height: 32)
                    }
                    Text("GRABACIONES").font(.headline).negrita()
                        .trackingViper(2).foregroundStyle(.white)
                    Spacer()
                    Button("Cerrar") { m.pararReproduccion(); cerrar() }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Color.white.opacity(0.10))
                        .foregroundStyle(.white).cornerRadius(11)
                }
                if let reproductor = m.reproductor {
                    VideoPlayer(player: reproductor)
                        .frame(maxWidth: .infinity)
                        .frame(height: 420)
                        .cornerRadius(16)
                    Button("Parar") { m.pararReproduccion() }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Color.white.opacity(0.10))
                        .foregroundStyle(.white).cornerRadius(11)
                }
                if let mensaje = m.mensaje {
                    Text(mensaje).foregroundStyle(.gray)
                        .multilineTextAlignment(.center).padding()
                }
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(m.activos, id: \.localIdentifier) { activo in
                            Button { m.reproducir(activo) } label: {
                                HStack(spacing: 14) {
                                    ZStack {
                                        Color.black
                                        if let mini = m.miniaturas[activo.localIdentifier] {
                                            Image(uiImage: mini).resizable()
                                                .scaledToFill()
                                        }
                                        Image(systemName: "play.circle.fill")
                                            .font(.title).foregroundStyle(.white)
                                    }
                                    .frame(width: 96, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(fecha(activo)).font(.subheadline)
                                            .negrita().foregroundStyle(.white)
                                        Text(duracion(activo)).font(.caption)
                                            .foregroundStyle(.gray)
                                    }
                                    Spacer()
                                    if m.reproduciendo == activo.localIdentifier {
                                        Text("Sonando").font(.caption).negrita()
                                            .foregroundStyle(doradoViper)
                                    }
                                }
                                .padding(10)
                                .background(Color(red: 0.13, green: 0.13, blue: 0.16))
                                .cornerRadius(14)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
        .onAppear { m.cargar() }
        .onDisappear { m.pararReproduccion() }
    }

    private func fecha(_ activo: PHAsset) -> String {
        guard let f = activo.creationDate else { return "Grabacion" }
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "es_ES")
        formato.dateFormat = "d MMM yyyy · HH:mm"
        return formato.string(from: f)
    }

    private func duracion(_ activo: PHAsset) -> String {
        let s = Int(activo.duration.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Cámara (iPhone): se anuncia por Bonjour y envía JPEG por wifi, sin audio

final class CamaraModelo: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let sesion = AVCaptureSession()
    @Published var frontal = false
    @Published var horizontal = false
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
    private var orientacionFisica: UIDeviceOrientation = .portrait
    private let controlRemoto = ControlRemotoCamara()
    private var observadorOrientacion: NSObjectProtocol?

    func arrancar() {
        UIApplication.shared.isIdleTimerDisabled = true
        // Ordenes del Apple Watch: llegan a este iPhone y se reenvian
        // al realizador por el canal de control, sin tocar la pantalla.
        controlRemoto.arrancar()
        PuenteReloj.compartido.alRecibirOrden = { [weak self] orden in
            self?.controlRemoto.enviar(orden)
        }
        PuenteReloj.compartido.activar()
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        if UIDevice.current.orientation.isValidInterfaceOrientation {
            orientacionFisica = UIDevice.current.orientation
        }
        observadorOrientacion = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let o = UIDevice.current.orientation
            guard o.isValidInterfaceOrientation, o != self.orientacionFisica
            else { return }
            self.orientacionFisica = o
            self.colaCamara.async {
                self.sesion.beginConfiguration()
                if let salida = self.sesion.outputs.first as? AVCaptureVideoDataOutput {
                    self.ajustarConexion(salida)
                }
                self.sesion.commitConfiguration()
            }
        }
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
        controlRemoto.parar()
        if let observadorOrientacion {
            NotificationCenter.default.removeObserver(observadorOrientacion)
        }
        observadorOrientacion = nil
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

    // Ángulo para que la imagen salga derecha según cómo se sostiene el iPhone,
    // sea cámara delantera o trasera. El formato 9:16 / 16:9 se consigue
    // recortando al enviar si la posición física no coincide con el formato.
    private var anguloDerecho: CGFloat {
        switch orientacionFisica {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        default: return 90
        }
    }

    private func ajustarConexion(_ salida: AVCaptureVideoDataOutput) {
        guard let con = salida.connection(with: .video) else { return }
        con.ponerAnguloVideo(anguloDerecho)
        // OJO: poner isVideoMirrored con automaticallyAdjustsVideoMirroring
        // activado (valor por defecto) lanza una excepción y cierra la app.
        // Pasaba al cambiar a la cámara delantera (en la trasera el espejo
        // no está soportado y no se tocaba).
        if con.isVideoMirroringSupported {
            con.automaticallyAdjustsVideoMirroring = false
            con.isVideoMirrored = frontal
        }
    }

    func cambiarFormato(horizontal nuevo: Bool) {
        guard nuevo != horizontal else { return }
        horizontal = nuevo
        colaCamara.async {
            self.sesion.beginConfiguration()
            if let salida = self.sesion.outputs.first as? AVCaptureVideoDataOutput {
                self.ajustarConexion(salida)
            }
            self.sesion.commitConfiguration()
        }
    }

    // Debe llamarse en colaCamara y entre begin/commitConfiguration.
    // Si la cámara nueva no se puede añadir, se vuelve a poner la anterior:
    // la sesión nunca queda sin entrada ni la app se cierra.
    @discardableResult
    private func ponerCamara(frontal: Bool) -> Bool {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video,
                        position: frontal ? .front : .back),
              let inp = try? AVCaptureDeviceInput(device: dev) else { return false }
        let anterior = entrada
        if let anterior { sesion.removeInput(anterior) }
        guard sesion.canAddInput(inp) else {
            if let anterior, sesion.canAddInput(anterior) {
                sesion.addInput(anterior)
            } else {
                entrada = nil
            }
            return false
        }
        sesion.addInput(inp); entrada = inp
        if let salida = sesion.outputs.first as? AVCaptureVideoDataOutput {
            ajustarConexion(salida)
        }
        return true
    }

    func girar() {
        let destino = !frontal
        frontal = destino
        colaCamara.async {
            self.sesion.beginConfiguration()
            let ok = self.ponerCamara(frontal: destino)
            self.sesion.commitConfiguration()
            if !ok {
                // No se pudo cambiar: se deja el estado como estaba.
                DispatchQueue.main.async { self.frontal = !destino }
            }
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
        var imagen = CIImage(cvPixelBuffer: pixel)
        let ext = imagen.extent
        if horizontal, ext.width < ext.height {
            // Teléfono vertical pero formato horizontal: recorte 16:9 centrado
            let alto = ext.width * 9 / 16
            imagen = imagen.cropped(to: CGRect(x: ext.minX,
                                               y: ext.midY - alto / 2,
                                               width: ext.width, height: alto))
        } else if !horizontal, ext.width > ext.height {
            // Teléfono horizontal pero formato vertical: recorte 9:16 centrado
            let ancho = ext.height * 9 / 16
            imagen = imagen.cropped(to: CGRect(x: ext.midX - ancho / 2,
                                               y: ext.minY,
                                               width: ancho, height: ext.height))
        }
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
    var horizontal: Bool
    var frontal: Bool
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.backgroundColor = .black
        let capa = AVCaptureVideoPreviewLayer(session: sesion)
        capa.videoGravity = .resizeAspectFill
        v.layer.addSublayer(capa)
        DispatchQueue.main.async { capa.frame = v.bounds }
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        guard let capa = v.layer.sublayers?.first as? AVCaptureVideoPreviewLayer
        else { return }
        capa.frame = v.bounds
        if let con = capa.connection {
            let orientacion = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.interfaceOrientation ?? .portrait
            let angulo: CGFloat
            switch orientacion {
            case .portrait: angulo = 90
            case .portraitUpsideDown: angulo = 270
            case .landscapeLeft: angulo = 180
            case .landscapeRight: angulo = 0
            default: angulo = 90
            }
            con.ponerAnguloVideo(angulo)
            // Igual que en la salida: sin desactivar el ajuste automático,
            // poner isVideoMirrored lanza una excepción y cierra la app.
            if con.isVideoMirroringSupported {
                con.automaticallyAdjustsVideoMirroring = false
                con.isVideoMirrored = frontal
            }
        }
    }
}

struct CamaraView: View {
    var volver: () -> Void
    @StateObject private var m = CamaraModelo()
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VistaPrevia(sesion: m.sesion, horizontal: m.horizontal, frontal: m.frontal)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(m.clientes > 0 ? Color.red : Color.gray)
                        .frame(width: 10, height: 10)
                    Text(estado).font(.subheadline).negrita()
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.black.opacity(0.6)).foregroundStyle(.white)
                .cornerRadius(20)
                HStack(spacing: 10) {
                    botonFormato("Vertical 9:16", icono: "rectangle.portrait.fill",
                                 activo: !m.horizontal) { m.cambiarFormato(horizontal: false) }
                    botonFormato("Horizontal 16:9", icono: "rectangle.fill",
                                 activo: m.horizontal) { m.cambiarFormato(horizontal: true) }
                }
                HStack(spacing: 10) {
                    Button { m.parar(); volver() } label: {
                        Label("Volver", systemImage: "chevron.left")
                            .font(.headline).padding(.horizontal, 18).padding(.vertical, 13)
                            .background(.black.opacity(0.6)).foregroundStyle(.white)
                            .cornerRadius(14)
                    }
                    Button { m.girar() } label: {
                        Label("Delante / detrás",
                              systemImage: "arrow.triangle.2.circlepath.camera")
                            .font(.headline).padding(.horizontal, 18).padding(.vertical, 13)
                            .background(doradoViper).foregroundStyle(.black)
                            .cornerRadius(14)
                    }
                }
            }
            .padding(.bottom, 30)
            .padding(.horizontal, 16)
        }
        .preferredColorScheme(.dark)
        .onAppear { m.arrancar() }
        .onDisappear { m.parar() }
    }

    private func botonFormato(_ texto: String, icono: String, activo: Bool,
                              accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Label(texto, systemImage: icono)
                .font(.subheadline).negrita()
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(activo ? doradoViper : Color.black.opacity(0.6))
                .foregroundStyle(activo ? Color.black : Color.white)
                .cornerRadius(14)
        }
    }

    private var estado: String {
        if !m.listo { return "Pidiendo permiso de cámara…" }
        let cual = m.frontal ? "delantera" : "trasera"
        let formato = m.horizontal ? "horizontal 16:9" : "vertical 9:16"
        return m.clientes > 0
            ? "Enviando al iPad · \(cual) · \(formato)"
            : "Cámara \(cual) · \(formato) · esperando al iPad…"
    }
}
