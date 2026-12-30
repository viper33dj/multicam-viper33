//
//  DirectoRTMP.swift
//  Viper33 Live
//
//  Emisor de directo RTMP/RTMPS escrito a mano, sin dependencias:
//  red con NWConnection, vídeo H.264 con VideoToolbox y audio AAC
//  con AVAudioConverter. Pensado para YouTube, Twitch, Facebook,
//  Instagram y cualquier servidor RTMP estándar (nginx-rtmp, Wowza…).
//
//  Compatible con iOS 15+ (Mac Catalyst incluido): no se usa ninguna
//  API posterior. Las claves de directo se guardan solo en el Keychain
//  y nunca se escriben en logs.
//

import Foundation
import Network
import AVFoundation
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreGraphics
import Security

// MARK: - Claves de directo en el Keychain

/// Guarda las claves de publicación (YouTube, Twitch…) en el Keychain.
/// Nunca en UserDefaults: son credenciales.
enum LlavesDirecto {

    private static let servicioKeychain = "es.viper33.multicam.directo"

    static func guardar(servicio: String, clave: String) {
        let claveLimpia = clave.trimmingCharacters(in: .whitespacesAndNewlines)
        if claveLimpia.isEmpty {
            borrar(servicio: servicio)
            return
        }
        let consulta: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicioKeychain,
            kSecAttrAccount as String: servicio
        ]
        // Se borra la anterior y se añade la nueva; si el borrado no
        // encuentra nada no pasa nada.
        SecItemDelete(consulta as CFDictionary)
        var atributos = consulta
        atributos[kSecValueData as String] = Data(claveLimpia.utf8)
        // Accesible tras el primer desbloqueo del dispositivo: así el
        // directo puede arrancar sin pedir el código cada vez, pero la
        // clave no sale del Keychain.
        atributos[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let estado = SecItemAdd(atributos as CFDictionary, nil)
        if estado == errSecDuplicateItem {
            let cambios: [String: Any] = [
                kSecValueData as String: Data(claveLimpia.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
            ]
            SecItemUpdate(consulta as CFDictionary, cambios as CFDictionary)
        }
    }

    static func leer(servicio: String) -> String? {
        let consulta: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicioKeychain,
            kSecAttrAccount as String: servicio,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var resultado: CFTypeRef?
        let estado = SecItemCopyMatching(consulta as CFDictionary, &resultado)
        guard estado == errSecSuccess, let datos = resultado as? Data else {
            return nil
        }
        return String(data: datos, encoding: .utf8)
    }

    static func borrar(servicio: String) {
        let consulta: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicioKeychain,
            kSecAttrAccount as String: servicio
        ]
        SecItemDelete(consulta as CFDictionary)
    }
}

// MARK: - AMF0 (codificar comandos y leer respuestas)

/// Valor AMF0 ya leído de un mensaje del servidor.
private indirect enum ValorAMF {
    case numero(Double)
    case texto(String)
    case booleano(Bool)
    case nulo
    case objeto([String: ValorAMF])
    case lista([ValorAMF])

    var comoTexto: String? {
        if case .texto(let texto) = self { return texto }
        return nil
    }
    var comoNumero: Double? {
        if case .numero(let numero) = self { return numero }
        return nil
    }
    var comoObjeto: [String: ValorAMF]? {
        if case .objeto(let objeto) = self { return objeto }
        return nil
    }
}

/// Lector AMF0 mínimo: lo justo para _result, _error y onStatus.
private struct LectorAMF {
    let bytes: [UInt8]
    var posicion = 0

    mutating func leerByte() -> UInt8? {
        guard posicion < bytes.count else { return nil }
        defer { posicion += 1 }
        return bytes[posicion]
    }

    mutating func leerBytes(_ cantidad: Int) -> [UInt8]? {
        guard cantidad >= 0, posicion + cantidad <= bytes.count else { return nil }
        defer { posicion += cantidad }
        return Array(bytes[posicion..<(posicion + cantidad)])
    }

    mutating func leerU16() -> Int? {
        guard let b = leerBytes(2) else { return nil }
        return (Int(b[0]) << 8) | Int(b[1])
    }

    mutating func leerU32() -> Int? {
        guard let b = leerBytes(4) else { return nil }
        return (Int(b[0]) << 24) | (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
    }

    mutating func leerTextoCorto() -> String? {
        guard let longitud = leerU16(), let b = leerBytes(longitud) else { return nil }
        return String(bytes: b, encoding: .utf8) ?? ""
    }

    /// Pares clave/valor de un objeto AMF0, hasta el marcador de fin.
    mutating func leerPares(profundidad: Int) -> [String: ValorAMF]? {
        var objeto: [String: ValorAMF] = [:]
        while true {
            guard let longitud = leerU16() else { return nil }
            if longitud == 0 {
                // Fin de objeto: 0x00 0x00 0x09.
                guard leerByte() == 0x09 else { return nil }
                return objeto
            }
            guard let claveBytes = leerBytes(longitud),
                  let valor = leerValor(profundidad: profundidad + 1) else {
                return nil
            }
            let clave = String(bytes: claveBytes, encoding: .utf8) ?? ""
            objeto[clave] = valor
        }
    }

    mutating func leerValor(profundidad: Int = 0) -> ValorAMF? {
        guard profundidad < 24, let tipo = leerByte() else { return nil }
        switch tipo {
        case 0x00: // Número (Double big-endian)
            guard let b = leerBytes(8) else { return nil }
            var bits: UInt64 = 0
            for byte in b { bits = (bits << 8) | UInt64(byte) }
            return .numero(Double(bitPattern: bits))
        case 0x01: // Booleano
            guard let b = leerByte() else { return nil }
            return .booleano(b != 0)
        case 0x02: // Cadena
            guard let texto = leerTextoCorto() else { return nil }
            return .texto(texto)
        case 0x03: // Objeto
            guard let objeto = leerPares(profundidad: profundidad) else { return nil }
            return .objeto(objeto)
        case 0x05, 0x06: // Nulo / no definido
            return .nulo
        case 0x07: // Referencia: no la resolvemos, vale como nulo
            guard leerBytes(2) != nil else { return nil }
            return .nulo
        case 0x08: // Matriz ECMA: cuenta y luego pares como un objeto
            guard leerU32() != nil,
                  let objeto = leerPares(profundidad: profundidad) else { return nil }
            return .objeto(objeto)
        case 0x0A: // Matriz estricta
            guard let cuenta = leerU32(), cuenta >= 0, cuenta < 100000 else { return nil }
            var lista: [ValorAMF] = []
            for _ in 0..<cuenta {
                guard let valor = leerValor(profundidad: profundidad + 1) else { return nil }
                lista.append(valor)
            }
            return .lista(lista)
        case 0x0B: // Fecha: Double + zona horaria (2 bytes)
            guard leerBytes(10) != nil else { return nil }
            return .nulo
        case 0x0C: // Cadena larga
            guard let longitud = leerU32(), let b = leerBytes(longitud) else { return nil }
            return .texto(String(bytes: b, encoding: .utf8) ?? "")
        case 0x10: // Objeto con clase: nombre y luego pares
            guard leerTextoCorto() != nil,
                  let objeto = leerPares(profundidad: profundidad) else { return nil }
            return .objeto(objeto)
        default:
            return nil
        }
    }

    /// Lee todos los valores seguidos de un mensaje de comando.
    static func leerTodos(_ datos: Data) -> [ValorAMF] {
        var lector = LectorAMF(bytes: [UInt8](datos))
        var valores: [ValorAMF] = []
        while lector.posicion < lector.bytes.count {
            guard let valor = lector.leerValor() else { break }
            valores.append(valor)
        }
        return valores
    }
}

/// Codificadores AMF0: cada uno devuelve el valor ya en bytes.
private func amfCadena(_ texto: String) -> Data {
    var datos = Data()
    let bytes = [UInt8](texto.utf8)
    if bytes.count <= 0xFFFF {
        datos.append(0x02)
        datos.anadirU16BE(UInt16(bytes.count))
    } else {
        datos.append(0x0C)
        datos.anadirU32BE(UInt32(bytes.count))
    }
    datos.append(contentsOf: bytes)
    return datos
}

private func amfNumero(_ numero: Double) -> Data {
    var datos = Data([0x00])
    datos.anadirDobleBE(numero)
    return datos
}

private func amfBooleano(_ valor: Bool) -> Data {
    return Data([0x01, valor ? 0x01 : 0x00])
}

private func amfNulo() -> Data {
    return Data([0x05])
}

private func amfObjeto(_ pares: [(String, Data)]) -> Data {
    var datos = Data([0x03])
    for (clave, valor) in pares {
        let bytesClave = [UInt8](clave.utf8)
        datos.anadirU16BE(UInt16(min(bytesClave.count, 0xFFFF)))
        datos.append(contentsOf: bytesClave.prefix(0xFFFF))
        datos.append(valor)
    }
    datos.append(contentsOf: [0x00, 0x00, 0x09])
    return datos
}

private func amfMatrizECMA(_ pares: [(String, Data)]) -> Data {
    var datos = Data([0x08])
    datos.anadirU32BE(UInt32(pares.count))
    for (clave, valor) in pares {
        let bytesClave = [UInt8](clave.utf8)
        datos.anadirU16BE(UInt16(min(bytesClave.count, 0xFFFF)))
        datos.append(contentsOf: bytesClave.prefix(0xFFFF))
        datos.append(valor)
    }
    datos.append(contentsOf: [0x00, 0x00, 0x09])
    return datos
}

// MARK: - Ayudas para construir bytes

private extension Data {
    mutating func anadirU16BE(_ valor: UInt16) {
        append(UInt8((valor >> 8) & 0xFF))
        append(UInt8(valor & 0xFF))
    }
    mutating func anadirU24BE(_ valor: UInt32) {
        append(UInt8((valor >> 16) & 0xFF))
        append(UInt8((valor >> 8) & 0xFF))
        append(UInt8(valor & 0xFF))
    }
    mutating func anadirU32BE(_ valor: UInt32) {
        append(UInt8((valor >> 24) & 0xFF))
        append(UInt8((valor >> 16) & 0xFF))
        append(UInt8((valor >> 8) & 0xFF))
        append(UInt8(valor & 0xFF))
    }
    mutating func anadirU32LE(_ valor: UInt32) {
        append(UInt8(valor & 0xFF))
        append(UInt8((valor >> 8) & 0xFF))
        append(UInt8((valor >> 16) & 0xFF))
        append(UInt8((valor >> 24) & 0xFF))
    }
    mutating func anadirDobleBE(_ valor: Double) {
        let bits = valor.bitPattern
        for desplazamiento in stride(from: 56, through: 0, by: -8) {
            append(UInt8((bits >> UInt64(desplazamiento)) & 0xFF))
        }
    }
}

// MARK: - Emisor RTMP

/// Publica el programa compuesto (vídeo) y el audio del monitor en un
/// servidor RTMP/RTMPS.
///
/// Uso: `arrancar(urlServidor:clave:ancho:alto:)`, luego alimentar con
/// `anadirFrame(cgImage:)` y `anadirAudio(_:)` desde cualquier hilo, y
/// `parar()` al terminar. El estado llega por `alCambiarEstado` en el
/// hilo principal, con mensaje en español y si ya está en directo.
///
/// Todo el estado interno vive en una cola serie propia. Si la red va
/// lenta se descartan frames en vez de acumular retardo.
final class EmisorRTMP {

    /// (mensaje en español, enDirecto). Se llama en el hilo principal.
    var alCambiarEstado: ((String, Bool) -> Void)?

    // MARK: Estado interno (solo se toca en `cola`)

    private enum Fase {
        case parado
        case handshake
        case esperandoConnect
        case esperandoStream
        case publicando
    }

    /// Estado de reensamblado de un chunk stream entrante.
    private struct EstadoChunk {
        var marcaTiempo: UInt32 = 0
        var delta: UInt32 = 0
        var longitud: Int = 0
        var tipo: UInt8 = 0
        var idStream: UInt32 = 0
        var datos = Data()
        var restante: Int = 0
        var enCurso = false
    }

    private let cola = DispatchQueue(label: "es.viper33.multicam.directo.rtmp")

    /// Contadores de trabajos en espera, para descartar sin bloquear.
    private let candado = NSLock()
    private var framesEnEspera = 0
    private var audiosEnEspera = 0

    private var fase: Fase = .parado
    /// Sube en cada arranque/parada/fallo: invalida cierres antiguos.
    private var generacion = 0
    private var enDirecto = false
    private var listoParaEnviar = false

    private var conexion: NWConnection?
    private var temporizador: DispatchWorkItem?
    private var avisoEsperandoRed = false

    // Datos del destino y del formato, fijados al arrancar.
    private var esSeguro = false
    private var anfitrion = ""
    private var puerto = 1935
    private var aplicacion = ""
    private var tcUrl = ""
    private var clavePublicacion = ""
    private var ancho = 720
    private var alto = 1280
    private var bitrateVideo = 2_500_000

    // Handshake y chunks entrantes.
    private var bufferEntrada: [UInt8] = []
    private var c0c1Enviado = false
    private var c2Enviado = false
    private var tamanoChunkEntrada = 128 // el de partida en RTMP
    private let tamanoChunkSalida = 4096
    private var chunks: [Int: EstadoChunk] = [:]
    private var idStream: UInt32 = 0

    // Confirmaciones de ventana (window acknowledgement).
    private var ventanaAck: UInt32 = 0
    private var bytesRecibidos: UInt64 = 0
    private var bytesDesdeAck: UInt64 = 0

    // Bytes enviados aún sin confirmar por la red: si crece mucho, la
    // red no da abasto y se descartan frames.
    private var bytesPendientes = 0

    /// Instante (reloj monótono) en que empezó la publicación: base
    /// común de las marcas de tiempo de audio y vídeo.
    private var inicioPublicacionNs: UInt64 = 0

    // Vídeo.
    private var sesionVideo: VTCompressionSession?
    private var piscinaPixeles: CVPixelBufferPool?
    private var cabeceraVideoEnviada = false
    private var forzarKeyframe = true
    private var ultimaMarcaVideoMs: Int64 = -1

    // Audio.
    private var convertidorAudio: AVAudioConverter?
    private var formatoEntradaAudio: AVAudioFormat?
    private var formatoSalidaAudio: AVAudioFormat?
    private var firmaFormatoAudio = ""
    private var frecuenciaEntrada: Double = 44100
    /// PCM estéreo Float32 entrelazado a la frecuencia de entrada,
    /// esperando a juntar un paquete AAC (1024 frames a 44,1 kHz).
    private var pcmAcumulado: [Float] = []
    private var cabeceraAudioEnviada = false
    /// Marca de tiempo (ms) del próximo paquete AAC. Avanza por
    /// conteo de muestras para que no baile con la llegada de buffers.
    private var proximaMarcaAudioMs: Double?

    deinit {
        conexion?.cancel()
        if let sesion = sesionVideo {
            VTCompressionSessionInvalidate(sesion)
        }
    }

    // MARK: Interfaz pública

    func arrancar(urlServidor: String, clave: String, ancho: Int, alto: Int) {
        cola.async { [weak self] in
            self?.arrancarEnCola(urlServidor: urlServidor, clave: clave,
                                 ancho: ancho, alto: alto)
        }
    }

    func parar() {
        cola.async { [weak self] in
            self?.pararEnCola()
        }
    }

    /// Frame del programa compuesto. Seguro desde cualquier hilo; si
    /// ya hay frames esperando, este se descarta (mejor perder un
    /// frame que acumular retardo).
    func anadirFrame(cgImage: CGImage) {
        candado.lock()
        if framesEnEspera >= 3 {
            candado.unlock()
            return
        }
        framesEnEspera += 1
        candado.unlock()
        cola.async { [weak self] in
            guard let self = self else { return }
            self.candado.lock()
            self.framesEnEspera -= 1
            self.candado.unlock()
            self.procesarFrame(cgImage)
        }
    }

    /// Audio PCM del monitor. Seguro desde cualquier hilo.
    func anadirAudio(_ sampleBuffer: CMSampleBuffer) {
        candado.lock()
        if audiosEnEspera >= 40 {
            candado.unlock()
            return
        }
        audiosEnEspera += 1
        candado.unlock()
        cola.async { [weak self] in
            guard let self = self else { return }
            self.candado.lock()
            self.audiosEnEspera -= 1
            self.candado.unlock()
            self.procesarAudio(sampleBuffer)
        }
    }

    // MARK: Arranque y parada (en cola)

    private func arrancarEnCola(urlServidor: String, clave: String,
                                ancho anchoPedido: Int, alto altoPedido: Int) {
        // Si había un directo en marcha, se cierra en silencio y se
        // empieza de cero con los datos nuevos.
        limpiar()

        let claveLimpia = clave.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !claveLimpia.isEmpty else {
            notificar("Falta la clave de directo", false)
            return
        }
        guard anchoPedido > 0, altoPedido > 0 else {
            notificar("Tamaño de vídeo no válido para el directo", false)
            return
        }
        guard let destino = analizarURL(urlServidor) else {
            notificar("URL del servidor no válida. Debe ser tipo rtmp://servidor/app o rtmps://servidor/app", false)
            return
        }

        esSeguro = destino.seguro
        anfitrion = destino.anfitrion
        puerto = destino.puerto
        aplicacion = destino.aplicacion
        tcUrl = destino.tcUrl
        clavePublicacion = claveLimpia
        // H.264 quiere dimensiones pares.
        ancho = max(16, anchoPedido - (anchoPedido % 2))
        alto = max(16, altoPedido - (altoPedido % 2))
        bitrateVideo = Self.bitratePara(ancho: ancho, alto: alto)

        guard prepararCodificadorVideo() else {
            limpiar()
            notificar("No se ha podido preparar el codificador de vídeo H.264", false)
            return
        }

        generacion += 1
        let gen = generacion
        fase = .handshake
        avisoEsperandoRed = false
        notificar("Conectando con el servidor…", false)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parametros: NWParameters
        if esSeguro {
            parametros = NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp)
        } else {
            parametros = NWParameters(tls: nil, tcp: tcp)
        }
        guard let puertoRed = NWEndpoint.Port(rawValue: UInt16(puerto)) else {
            limpiar()
            notificar("Puerto del servidor no válido", false)
            return
        }
        let nuevaConexion = NWConnection(
            to: .hostPort(host: NWEndpoint.Host(anfitrion), port: puertoRed),
            using: parametros)
        conexion = nuevaConexion

        nuevaConexion.stateUpdateHandler = { [weak self] estado in
            guard let self = self, gen == self.generacion else { return }
            switch estado {
            case .ready:
                self.enviarHandshake()
            case .waiting:
                if !self.enDirecto && !self.avisoEsperandoRed {
                    self.avisoEsperandoRed = true
                    self.notificar("Esperando conexión de red…", false)
                }
            case .failed(let error):
                self.fallo("No se ha podido conectar con el servidor: \(error.localizedDescription)")
            case .cancelled:
                break
            default:
                break
            }
        }
        nuevaConexion.start(queue: cola)
        recibirMas(generacion: gen)

        // Si en 15 segundos no estamos publicando, algo va mal
        // (URL, clave o servidor) y no dejamos el estado colgado.
        let trabajo = DispatchWorkItem { [weak self] in
            guard let self = self, gen == self.generacion, !self.enDirecto else { return }
            self.fallo("El servidor no responde. Revisa la URL y la clave de directo")
        }
        temporizador = trabajo
        cola.asyncAfter(deadline: .now() + 15, execute: trabajo)
    }

    private func pararEnCola() {
        guard fase != .parado else { return }
        // Despedida limpia si ya estábamos publicando; el cierre de la
        // conexión espera a que salgan esos bytes.
        if fase == .publicando, let conexionActual = conexion {
            var despedida = Data()
            despedida.append(crearMensaje(tipo: 20, idChunk: 8, idStream: idStream,
                                          marcaMs: 0,
                                          carga: amfCadena("FCUnpublish") + amfNumero(0)
                                              + amfNulo() + amfCadena(clavePublicacion)))
            despedida.append(crearMensaje(tipo: 20, idChunk: 3, idStream: 0,
                                          marcaMs: 0,
                                          carga: amfCadena("deleteStream") + amfNumero(0)
                                              + amfNulo() + amfNumero(Double(idStream))))
            conexionActual.send(content: despedida,
                                completion: .contentProcessed { _ in
                                    conexionActual.cancel()
                                })
            // Por si la despedida nunca sale (red caída), cierre a
            // los 2 segundos como muy tarde.
            cola.asyncAfter(deadline: .now() + 2) {
                conexionActual.cancel()
            }
            conexion = nil
        }
        limpiar()
        notificar("Directo detenido", false)
    }

    /// Cierra conexión y codificadores y deja todo como al principio.
    private func limpiar() {
        generacion += 1
        temporizador?.cancel()
        temporizador = nil
        if let conexionActual = conexion {
            conexionActual.stateUpdateHandler = nil
            conexionActual.cancel()
            conexion = nil
        }
        if let sesion = sesionVideo {
            VTCompressionSessionInvalidate(sesion)
            sesionVideo = nil
        }
        piscinaPixeles = nil
        convertidorAudio = nil
        formatoEntradaAudio = nil
        formatoSalidaAudio = nil
        firmaFormatoAudio = ""
        pcmAcumulado.removeAll()
        bufferEntrada.removeAll()
        chunks.removeAll()
        c0c1Enviado = false
        c2Enviado = false
        tamanoChunkEntrada = 128
        idStream = 0
        ventanaAck = 0
        bytesRecibidos = 0
        bytesDesdeAck = 0
        bytesPendientes = 0
        cabeceraVideoEnviada = false
        cabeceraAudioEnviada = false
        forzarKeyframe = true
        ultimaMarcaVideoMs = -1
        proximaMarcaAudioMs = nil
        listoParaEnviar = false
        enDirecto = false
        fase = .parado
    }

    private func fallo(_ mensaje: String) {
        guard fase != .parado else { return }
        limpiar()
        notificar(mensaje, false)
    }

    private func notificar(_ mensaje: String, _ enDirecto: Bool) {
        guard let aviso = alCambiarEstado else { return }
        DispatchQueue.main.async {
            aviso(mensaje, enDirecto)
        }
    }

    /// Bitrate orientativo según tamaño y orientación.
    private static func bitratePara(ancho: Int, alto: Int) -> Int {
        let pixeles = ancho * alto
        if pixeles <= 640 * 360 { return 1_200_000 }
        if pixeles <= 720 * 1280 {
            // Vertical 720x1280 ≈ 2,5 Mbps; apaisado 1280x720 ≈ 4 Mbps.
            return alto > ancho ? 2_500_000 : 4_000_000
        }
        if pixeles <= 1920 * 1080 { return 6_000_000 }
        return 8_000_000
    }

    // MARK: Análisis de la URL del servidor

    private struct Destino {
        var seguro: Bool
        var anfitrion: String
        var puerto: Int
        var aplicacion: String
        var tcUrl: String
    }

    /// Acepta rtmp://host[:puerto]/app[/instancia] y lo mismo con
    /// rtmps. La clave va aparte y puede contener barras: se publica
    /// tal cual, no forma parte de esta URL.
    private func analizarURL(_ texto: String) -> Destino? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separador = limpio.range(of: "://") else { return nil }
        let esquema = limpio[..<separador.lowerBound].lowercased()
        guard esquema == "rtmp" || esquema == "rtmps" else { return nil }
        let seguro = (esquema == "rtmps")
        let resto = String(limpio[separador.upperBound...])
        guard !resto.isEmpty else { return nil }

        let autoridad: String
        var ruta = ""
        if let barra = resto.firstIndex(of: "/") {
            autoridad = String(resto[..<barra])
            ruta = String(resto[resto.index(after: barra)...])
        } else {
            autoridad = resto
        }
        // Fuera posible usuario@ del principio de la autoridad.
        var hostYPuerto = autoridad
        if let arroba = hostYPuerto.lastIndex(of: "@") {
            hostYPuerto = String(hostYPuerto[hostYPuerto.index(after: arroba)...])
        }
        guard !hostYPuerto.isEmpty else { return nil }

        var anfitrion = hostYPuerto
        var puerto = seguro ? 443 : 1935
        if hostYPuerto.hasPrefix("[") {
            // IPv6 entre corchetes, con puerto opcional detrás.
            guard let cierre = hostYPuerto.firstIndex(of: "]") else { return nil }
            anfitrion = String(hostYPuerto[hostYPuerto.index(after: hostYPuerto.startIndex)..<cierre])
            let despues = hostYPuerto[hostYPuerto.index(after: cierre)...]
            if despues.hasPrefix(":") {
                guard let numero = Int(despues.dropFirst()),
                      (1...65535).contains(numero) else { return nil }
                puerto = numero
            } else if !despues.isEmpty {
                return nil
            }
        } else if let dosPuntos = hostYPuerto.lastIndex(of: ":") {
            anfitrion = String(hostYPuerto[..<dosPuntos])
            let textoPuerto = hostYPuerto[hostYPuerto.index(after: dosPuntos)...]
            guard let numero = Int(textoPuerto),
                  (1...65535).contains(numero) else { return nil }
            puerto = numero
        }
        anfitrion = anfitrion.trimmingCharacters(in: .whitespaces)
        guard !anfitrion.isEmpty, !anfitrion.contains(" ") else { return nil }

        // La aplicación es la ruta sin barras sobrantes al final.
        var aplicacion = ruta
        while aplicacion.hasSuffix("/") { aplicacion.removeLast() }
        guard !aplicacion.isEmpty else { return nil }

        let tcUrl = "\(esquema)://\(hostYPuerto)/\(aplicacion)"
        return Destino(seguro: seguro, anfitrion: anfitrion, puerto: puerto,
                       aplicacion: aplicacion, tcUrl: tcUrl)
    }

    // MARK: Envío de bytes y mensajes RTMP

    /// Envía bytes tal cual y vigila cuántos quedan sin confirmar.
    private func enviarDatos(_ datos: Data) {
        guard let conexionActual = conexion, fase != .parado else { return }
        let gen = generacion
        bytesPendientes += datos.count
        conexionActual.send(content: datos,
                            completion: .contentProcessed { [weak self] error in
            guard let self = self, gen == self.generacion else { return }
            self.bytesPendientes = max(0, self.bytesPendientes - datos.count)
            if let error = error {
                self.fallo("Se ha cortado la conexión con el servidor: \(error.localizedDescription)")
            }
        })
    }

    /// Construye un mensaje RTMP partido en chunks (cabecera fmt 0 y
    /// continuaciones fmt 3). Simple y válido para cualquier servidor.
    private func crearMensaje(tipo: UInt8, idChunk: Int, idStream: UInt32,
                              marcaMs: UInt32, carga: Data) -> Data {
        let bytes = [UInt8](carga)
        var datos = Data()
        datos.reserveCapacity(bytes.count + 16 + bytes.count / tamanoChunkSalida)
        // Cabecera básica + de mensaje (fmt 0, idChunk < 64 siempre).
        datos.append(UInt8(idChunk & 0x3F))
        if marcaMs >= 0xFF_FFFF {
            datos.anadirU24BE(0xFF_FFFF)
        } else {
            datos.anadirU24BE(marcaMs)
        }
        datos.anadirU24BE(UInt32(bytes.count))
        datos.append(tipo)
        datos.anadirU32LE(idStream)
        if marcaMs >= 0xFF_FFFF {
            datos.anadirU32BE(marcaMs) // marca extendida
        }
        var posicion = 0
        var primerTrozo = true
        repeat {
            if !primerTrozo {
                datos.append(0xC0 | UInt8(idChunk & 0x3F)) // fmt 3
            }
            primerTrozo = false
            let trozo = min(tamanoChunkSalida, bytes.count - posicion)
            if trozo > 0 {
                datos.append(contentsOf: bytes[posicion..<(posicion + trozo)])
                posicion += trozo
            }
        } while posicion < bytes.count
        return datos
    }

    private func enviarMensaje(tipo: UInt8, idChunk: Int, idStream: UInt32,
                               marcaMs: UInt32, carga: Data) {
        enviarDatos(crearMensaje(tipo: tipo, idChunk: idChunk, idStream: idStream,
                                 marcaMs: marcaMs, carga: carga))
    }

    /// Comando AMF0 (tipo 20).
    private func enviarComando(idChunk: Int, idStream: UInt32, carga: Data) {
        enviarMensaje(tipo: 20, idChunk: idChunk, idStream: idStream,
                      marcaMs: 0, carga: carga)
    }

    // MARK: Handshake y recepción

    /// C0 + C1: versión 3 y 1536 bytes (hora, ceros y aleatorio).
    private func enviarHandshake() {
        guard fase == .handshake, !c0c1Enviado else { return }
        c0c1Enviado = true
        var datos = Data([0x03])
        var c1 = [UInt8](repeating: 0, count: 1536)
        let hora = UInt32(Date().timeIntervalSince1970)
        c1[0] = UInt8((hora >> 24) & 0xFF)
        c1[1] = UInt8((hora >> 16) & 0xFF)
        c1[2] = UInt8((hora >> 8) & 0xFF)
        c1[3] = UInt8(hora & 0xFF)
        // Bytes 4-7 a cero; el resto, aleatorio.
        c1.withUnsafeMutableBufferPointer { bufer in
            if let base = bufer.baseAddress {
                arc4random_buf(base.advanced(by: 8), 1536 - 8)
            }
        }
        datos.append(contentsOf: c1)
        enviarDatos(datos)
        // Si S0/S1 ya habían llegado antes de estar listos, ahora sí
        // se puede responder con C2.
        if !bufferEntrada.isEmpty {
            procesarEntrada()
        }
    }

    private func recibirMas(generacion gen: Int) {
        guard let conexionActual = conexion else { return }
        conexionActual.receive(minimumIncompleteLength: 1,
                               maximumLength: 65536) { [weak self] datos, _, fin, error in
            guard let self = self, gen == self.generacion, self.fase != .parado else { return }
            if let error = error {
                self.fallo("Se ha cortado la conexión con el servidor: \(error.localizedDescription)")
                return
            }
            if let datos = datos, !datos.isEmpty {
                self.bufferEntrada.append(contentsOf: datos)
                self.bytesRecibidos += UInt64(datos.count)
                self.bytesDesdeAck += UInt64(datos.count)
                self.comprobarAck()
                self.procesarEntrada()
                guard gen == self.generacion, self.fase != .parado else { return }
            }
            if fin {
                self.fallo("El servidor ha cerrado la conexión")
                return
            }
            self.recibirMas(generacion: gen)
        }
    }

    /// Si el servidor pidió confirmaciones de ventana, se le manda el
    /// total de bytes recibidos al llegar a ese tamaño.
    private func comprobarAck() {
        guard ventanaAck > 0, bytesDesdeAck >= UInt64(ventanaAck),
              fase != .handshake else { return }
        bytesDesdeAck = 0
        var carga = Data()
        carga.anadirU32BE(UInt32(truncatingIfNeeded: bytesRecibidos))
        enviarMensaje(tipo: 3, idChunk: 2, idStream: 0, marcaMs: 0, carga: carga)
    }

    private func procesarEntrada() {
        if fase == .handshake {
            guard !bufferEntrada.isEmpty else { return }
            guard bufferEntrada[0] == 0x03 else {
                fallo("El servidor no habla RTMP (respuesta inesperada al conectar)")
                return
            }
            // Con S0+S1 ya se puede mandar C2 (eco de S1). Algunos
            // servidores esperan C2 antes de mandar S2.
            if bufferEntrada.count >= 1 + 1536, c0c1Enviado, !c2Enviado {
                c2Enviado = true
                enviarDatos(Data(bufferEntrada[1..<(1 + 1536)]))
            }
            guard c0c1Enviado, c2Enviado,
                  bufferEntrada.count >= 1 + 1536 + 1536 else { return }
            bufferEntrada.removeFirst(1 + 1536 + 1536)
            fase = .esperandoConnect
            enviarInicioRTMP()
            guard fase != .parado else { return }
        }
        procesarChunks()
    }

    /// Tras el handshake: tamaño de chunk, ventana de confirmación y
    /// el comando connect.
    private func enviarInicioRTMP() {
        var cargaChunk = Data()
        cargaChunk.anadirU32BE(UInt32(tamanoChunkSalida))
        enviarMensaje(tipo: 1, idChunk: 2, idStream: 0, marcaMs: 0, carga: cargaChunk)

        var cargaVentana = Data()
        cargaVentana.anadirU32BE(2_500_000)
        enviarMensaje(tipo: 5, idChunk: 2, idStream: 0, marcaMs: 0, carga: cargaVentana)

        let objetoConexion = amfObjeto([
            ("app", amfCadena(aplicacion)),
            ("flashVer", amfCadena("FMLE/3.0 (compatible; Viper33 Live)")),
            ("tcUrl", amfCadena(tcUrl)),
            ("fpad", amfBooleano(false)),
            ("capabilities", amfNumero(31)),
            ("audioCodecs", amfNumero(3191)),
            ("videoCodecs", amfNumero(252)),
            ("videoFunction", amfNumero(1)),
            ("objectEncoding", amfNumero(0))
        ])
        enviarComando(idChunk: 3, idStream: 0,
                      carga: amfCadena("connect") + amfNumero(1) + objetoConexion)
    }

    // MARK: Lectura de chunks entrantes

    private func procesarChunks() {
        // Del servidor solo esperamos comandos pequeños; si manda
        // megabytes sin completar mensajes, algo va muy mal.
        if bufferEntrada.count > 16_000_000 {
            fallo("Respuesta del servidor demasiado grande; se corta la conexión")
            return
        }
        while fase != .parado {
            guard bufferEntrada.count >= 1 else { return }
            let primerByte = bufferEntrada[0]
            let formato = Int(primerByte >> 6)
            let indicador = Int(primerByte & 0x3F)
            var longitudBasica = 1
            var idChunk = indicador
            if indicador == 0 {
                longitudBasica = 2
                guard bufferEntrada.count >= longitudBasica else { return }
                idChunk = 64 + Int(bufferEntrada[1])
            } else if indicador == 1 {
                longitudBasica = 3
                guard bufferEntrada.count >= longitudBasica else { return }
                idChunk = 64 + Int(bufferEntrada[1]) + 256 * Int(bufferEntrada[2])
            }
            let longitudCabecera = [11, 7, 3, 0][formato]
            guard bufferEntrada.count >= longitudBasica + longitudCabecera else { return }
            let cabecera = Array(bufferEntrada[longitudBasica..<(longitudBasica + longitudCabecera)])

            func u24(_ desplazamiento: Int) -> UInt32 {
                return (UInt32(cabecera[desplazamiento]) << 16)
                    | (UInt32(cabecera[desplazamiento + 1]) << 8)
                    | UInt32(cabecera[desplazamiento + 2])
            }

            var estado = chunks[idChunk] ?? EstadoChunk()
            var marcaExtendida = false
            var campoTiempo: UInt32 = 0
            if formato < 3 {
                campoTiempo = u24(0)
                marcaExtendida = (campoTiempo == 0xFF_FFFF)
            }
            let longitudExtendida = marcaExtendida ? 4 : 0
            guard bufferEntrada.count >= longitudBasica + longitudCabecera + longitudExtendida else {
                return
            }
            var tiempoExtendido: UInt32 = 0
            if marcaExtendida {
                let inicio = longitudBasica + longitudCabecera
                tiempoExtendido = (UInt32(bufferEntrada[inicio]) << 24)
                    | (UInt32(bufferEntrada[inicio + 1]) << 16)
                    | (UInt32(bufferEntrada[inicio + 2]) << 8)
                    | UInt32(bufferEntrada[inicio + 3])
            }

            // Cuánto payload trae este trozo: lo que falte del mensaje
            // o el tamaño de chunk vigente, lo que sea menor.
            let esContinuacion = (formato == 3 && estado.enCurso)
            let longitudMensaje: Int
            if esContinuacion {
                longitudMensaje = estado.longitud
            } else if formato == 0 || formato == 1 {
                longitudMensaje = Int(u24(3))
            } else {
                longitudMensaje = estado.longitud
            }
            let restanteAntes = esContinuacion ? estado.restante : longitudMensaje
            let trozo = min(restanteAntes, tamanoChunkEntrada)
            let total = longitudBasica + longitudCabecera + longitudExtendida + trozo
            guard bufferEntrada.count >= total else { return }

            let inicioPayload = longitudBasica + longitudCabecera + longitudExtendida
            let payload = Data(bufferEntrada[inicioPayload..<(inicioPayload + trozo)])
            bufferEntrada.removeFirst(total)

            // Actualizar el estado del chunk stream.
            if !esContinuacion {
                switch formato {
                case 0:
                    estado.marcaTiempo = marcaExtendida ? tiempoExtendido : campoTiempo
                    estado.delta = 0
                    estado.longitud = longitudMensaje
                    estado.tipo = cabecera[6]
                    estado.idStream = UInt32(cabecera[7])
                        | (UInt32(cabecera[8]) << 8)
                        | (UInt32(cabecera[9]) << 16)
                        | (UInt32(cabecera[10]) << 24)
                case 1:
                    estado.delta = marcaExtendida ? tiempoExtendido : campoTiempo
                    estado.marcaTiempo &+= estado.delta
                    estado.longitud = longitudMensaje
                    estado.tipo = cabecera[6]
                case 2:
                    estado.delta = marcaExtendida ? tiempoExtendido : campoTiempo
                    estado.marcaTiempo &+= estado.delta
                default: // fmt 3: mensaje nuevo con la cabecera anterior
                    estado.marcaTiempo &+= estado.delta
                }
                estado.datos = Data()
                estado.restante = longitudMensaje
            }
            estado.datos.append(payload)
            estado.restante -= trozo
            estado.enCurso = estado.restante > 0
            chunks[idChunk] = estado

            if estado.restante == 0 {
                let mensaje = estado
                var limpio = estado
                limpio.datos = Data()
                limpio.enCurso = false
                chunks[idChunk] = limpio
                procesarMensaje(tipo: mensaje.tipo, idStream: mensaje.idStream,
                                carga: mensaje.datos)
            }
        }
    }

    private func procesarMensaje(tipo: UInt8, idStream: UInt32, carga: Data) {
        switch tipo {
        case 1: // Set Chunk Size
            if carga.count >= 4 {
                let valor = leerU32BE(carga) & 0x7FFF_FFFF
                if valor > 0 { tamanoChunkEntrada = Int(valor) }
            }
        case 2: // Abort: descartar el mensaje a medias de ese chunk
            if carga.count >= 4 {
                let idAbortado = Int(leerU32BE(carga))
                if var estado = chunks[idAbortado] {
                    estado.datos = Data()
                    estado.restante = 0
                    estado.enCurso = false
                    chunks[idAbortado] = estado
                }
            }
        case 4: // Control de usuario: responder a los ping
            if carga.count >= 6 {
                let evento = (UInt16(carga[carga.startIndex]) << 8)
                    | UInt16(carga[carga.startIndex + 1])
                if evento == 6 { // Ping Request -> Ping Response (7)
                    var respuesta = Data()
                    respuesta.anadirU16BE(7)
                    respuesta.append(carga.subdata(in: (carga.startIndex + 2)..<(carga.startIndex + 6)))
                    enviarMensaje(tipo: 4, idChunk: 2, idStream: 0,
                                  marcaMs: 0, carga: respuesta)
                }
            }
        case 5: // Window Acknowledgement Size
            if carga.count >= 4 {
                ventanaAck = leerU32BE(carga)
            }
        case 6: // Set Peer Bandwidth: se confirma con Window Ack Size
            if carga.count >= 4 {
                var respuesta = Data()
                respuesta.anadirU32BE(leerU32BE(carga))
                enviarMensaje(tipo: 5, idChunk: 2, idStream: 0,
                              marcaMs: 0, carga: respuesta)
            }
        case 18, 20: // Datos / comandos AMF0
            procesarComando(LectorAMF.leerTodos(carga))
        default:
            // Audio/vídeo entrante, ack, etc.: no nos hace falta.
            break
        }
        _ = idStream
    }

    private func leerU32BE(_ datos: Data) -> UInt32 {
        let i = datos.startIndex
        return (UInt32(datos[i]) << 24) | (UInt32(datos[i + 1]) << 16)
            | (UInt32(datos[i + 2]) << 8) | UInt32(datos[i + 3])
    }

    // MARK: Comandos del servidor y publicación

    private func procesarComando(_ valores: [ValorAMF]) {
        guard let nombre = valores.first?.comoTexto else { return }
        switch nombre {
        case "_result":
            let transaccion = valores.count > 1 ? (valores[1].comoNumero ?? -1) : -1
            if transaccion == 1, fase == .esperandoConnect {
                if let problema = descripcionDeError(valores) {
                    fallo("El servidor ha rechazado la conexión: \(problema)")
                    return
                }
                pedirStream()
            } else if transaccion == 4, fase == .esperandoStream {
                guard valores.count > 3, let numero = valores[3].comoNumero,
                      numero > 0 else {
                    fallo("El servidor no ha dado un stream para publicar")
                    return
                }
                idStream = UInt32(numero)
                publicar()
            }
            // Otros _result (releaseStream, FCPublish…) no importan.
        case "_error":
            // Un _error de releaseStream/FCPublish (transacciones 2 y
            // 3) no es grave: hay servidores que no los conocen y aun
            // así aceptan la publicación.
            let transaccion = valores.count > 1 ? (valores[1].comoNumero ?? -1) : -1
            if transaccion == 2 || transaccion == 3 { return }
            let detalle = descripcionDeError(valores) ?? "error sin detalle"
            fallo("El servidor ha rechazado la conexión: \(detalle)")
        case "onStatus":
            guard let objeto = buscarObjeto(valores) else { return }
            let codigo = objeto["code"]?.comoTexto ?? ""
            let nivel = objeto["level"]?.comoTexto ?? ""
            if nivel == "error" || codigo.contains("Failed")
                || codigo.contains("Rejected") || codigo.contains("BadName") {
                let descripcion = objeto["description"]?.comoTexto ?? ""
                let detalle = descripcion.isEmpty ? codigo : descripcion
                fallo("El servidor ha rechazado la publicación: \(detalle)")
            } else if codigo == "NetStream.Publish.Start", !enDirecto {
                enDirecto = true
                notificar("En directo", true)
            }
        case "close":
            fallo("El servidor ha cerrado la conexión")
        default:
            // onBWDone, |RtmpSampleAccess y demás: se ignoran.
            break
        }
    }

    /// Primer objeto AMF0 de los valores (ahí van code/level/description).
    private func buscarObjeto(_ valores: [ValorAMF]) -> [String: ValorAMF]? {
        for valor in valores {
            if let objeto = valor.comoObjeto, objeto["code"] != nil {
                return objeto
            }
        }
        return nil
    }

    /// Texto de error si algún objeto trae código de rechazo.
    private func descripcionDeError(_ valores: [ValorAMF]) -> String? {
        guard let objeto = buscarObjeto(valores) else { return nil }
        let codigo = objeto["code"]?.comoTexto ?? ""
        let nivel = objeto["level"]?.comoTexto ?? ""
        guard nivel == "error" || codigo.contains("Rejected")
            || codigo.contains("Failed") else {
            return nil
        }
        let descripcion = objeto["description"]?.comoTexto ?? ""
        return descripcion.isEmpty ? codigo : descripcion
    }

    /// Tras el connect: releaseStream + FCPublish (los piden algunos
    /// servidores tipo FMS/Wowza) y createStream, sin esperar respuesta
    /// de los dos primeros.
    private func pedirStream() {
        fase = .esperandoStream
        enviarComando(idChunk: 3, idStream: 0,
                      carga: amfCadena("releaseStream") + amfNumero(2)
                          + amfNulo() + amfCadena(clavePublicacion))
        enviarComando(idChunk: 3, idStream: 0,
                      carga: amfCadena("FCPublish") + amfNumero(3)
                          + amfNulo() + amfCadena(clavePublicacion))
        enviarComando(idChunk: 3, idStream: 0,
                      carga: amfCadena("createStream") + amfNumero(4) + amfNulo())
    }

    private func publicar() {
        fase = .publicando
        inicioPublicacionNs = DispatchTime.now().uptimeNanoseconds
        listoParaEnviar = true
        forzarKeyframe = true
        cabeceraVideoEnviada = false
        cabeceraAudioEnviada = false
        proximaMarcaAudioMs = nil
        ultimaMarcaVideoMs = -1

        // La clave es el nombre de publicación, tal cual (puede llevar
        // barras o parámetros, según el servicio).
        enviarComando(idChunk: 8, idStream: idStream,
                      carga: amfCadena("publish") + amfNumero(0) + amfNulo()
                          + amfCadena(clavePublicacion) + amfCadena("live"))

        let metadatos = amfMatrizECMA([
            ("width", amfNumero(Double(ancho))),
            ("height", amfNumero(Double(alto))),
            ("videocodecid", amfNumero(7)),   // AVC
            ("audiocodecid", amfNumero(10)),  // AAC
            ("framerate", amfNumero(30)),
            ("videodatarate", amfNumero(Double(bitrateVideo / 1000))),
            ("audiodatarate", amfNumero(128)),
            ("audiosamplerate", amfNumero(44100)),
            ("audiosamplesize", amfNumero(16)),
            ("stereo", amfBooleano(true)),
            ("encoder", amfCadena("Viper33 Live"))
        ])
        enviarMensaje(tipo: 18, idChunk: 9, idStream: idStream, marcaMs: 0,
                      carga: amfCadena("@setDataFrame") + amfCadena("onMetaData") + metadatos)

        temporizador?.cancel()
        temporizador = nil
        enDirecto = true
        notificar("En directo", true)
    }

    /// Milisegundos desde que empezó la publicación.
    private func ahoraMs() -> Int64 {
        guard inicioPublicacionNs > 0 else { return 0 }
        let diferencia = DispatchTime.now().uptimeNanoseconds - inicioPublicacionNs
        return Int64(diferencia / 1_000_000)
    }

    // MARK: Vídeo H.264

    private func prepararCodificadorVideo() -> Bool {
        var sesion: VTCompressionSession?
        let estado = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(ancho),
            height: Int32(alto),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &sesion)
        guard estado == 0, let sesionCreada = sesion else { return false }
        sesionVideo = sesionCreada

        func propiedad(_ clave: CFString, _ valor: CFTypeRef) {
            _ = VTSessionSetProperty(sesionCreada, key: clave, value: valor)
        }
        // Tiempo real, sin B-frames (así la marca de composición es 0
        // y no hay retardo de reordenación), keyframe cada 2 segundos.
        propiedad(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        propiedad(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        if VTSessionSetProperty(sesionCreada,
                                key: kVTCompressionPropertyKey_ProfileLevel,
                                value: kVTProfileLevel_H264_High_AutoLevel) != 0 {
            propiedad(kVTCompressionPropertyKey_ProfileLevel,
                      kVTProfileLevel_H264_Main_AutoLevel)
        }
        propiedad(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrateVideo))
        propiedad(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: 30))
        propiedad(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: 60))
        propiedad(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 2.0))
        propiedad(kVTCompressionPropertyKey_ColorPrimaries,
                  kCVImageBufferColorPrimaries_ITU_R_709_2)
        propiedad(kVTCompressionPropertyKey_TransferFunction,
                  kCVImageBufferTransferFunction_ITU_R_709_2)
        propiedad(kVTCompressionPropertyKey_YCbCrMatrix,
                  kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(sesionCreada)

        // Piscina de buffers BGRA reutilizables para dibujar cada frame.
        let atributos: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: NSNumber(value: ancho),
            kCVPixelBufferHeightKey as String: NSNumber(value: alto)
        ]
        var piscina: CVPixelBufferPool?
        _ = CVPixelBufferPoolCreate(nil, nil, atributos as CFDictionary, &piscina)
        piscinaPixeles = piscina
        return true
    }

    private func procesarFrame(_ cgImage: CGImage) {
        guard fase == .publicando, listoParaEnviar, let sesion = sesionVideo else {
            return
        }
        // Si la red lleva más de ~1,8 MB sin confirmar, este frame se
        // descarta antes de codificar: la cadena de referencias queda
        // intacta y no se acumula retardo.
        guard bytesPendientes < 1_800_000 else { return }
        guard let buffer = dibujarEnBuffer(cgImage) else { return }

        var marcaMs = ahoraMs()
        if marcaMs <= ultimaMarcaVideoMs { marcaMs = ultimaMarcaVideoMs + 1 }
        ultimaMarcaVideoMs = marcaMs

        var propiedades: CFDictionary?
        if forzarKeyframe || !cabeceraVideoEnviada {
            propiedades = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
            forzarKeyframe = false
        }
        let gen = generacion
        let estado = VTCompressionSessionEncodeFrame(
            sesion,
            imageBuffer: buffer,
            presentationTimeStamp: CMTime(value: marcaMs, timescale: 1000),
            duration: CMTime(value: 1, timescale: 30),
            frameProperties: propiedades,
            infoFlagsOut: nil
        ) { [weak self] estadoCodificacion, _, sampleBuffer in
            guard estadoCodificacion == 0, let sampleBuffer = sampleBuffer else { return }
            self?.cola.async { [weak self] in
                guard let self = self, gen == self.generacion,
                      self.fase == .publicando, self.listoParaEnviar else { return }
                self.enviarFrameCodificado(sampleBuffer, marcaMs: marcaMs)
            }
        }
        if estado != 0 {
            forzarKeyframe = true
        }
    }

    /// Dibuja el CGImage (escalando si hace falta) en un CVPixelBuffer
    /// BGRA del tamaño fijado al arrancar.
    private func dibujarEnBuffer(_ cgImage: CGImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let piscina = piscinaPixeles {
            _ = CVPixelBufferPoolCreatePixelBuffer(nil, piscina, &buffer)
        }
        if buffer == nil {
            _ = CVPixelBufferCreate(nil, ancho, alto,
                                    kCVPixelFormatType_32BGRA, nil, &buffer)
        }
        guard let bufferPixel = buffer else { return nil }
        CVPixelBufferLockBaseAddress(bufferPixel, [])
        defer { CVPixelBufferUnlockBaseAddress(bufferPixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(bufferPixel),
              let espacio = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let infoBitmap = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let contexto = CGContext(
            data: base,
            width: ancho,
            height: alto,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(bufferPixel),
            space: espacio,
            bitmapInfo: infoBitmap) else {
            return nil
        }
        contexto.interpolationQuality = .high
        contexto.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        contexto.draw(cgImage, in: CGRect(x: 0, y: 0, width: ancho, height: alto))
        return bufferPixel
    }

    private func enviarFrameCodificado(_ sampleBuffer: CMSampleBuffer, marcaMs: Int64) {
        let esKeyframe = esKeyframe(sampleBuffer)
        // Última red de seguridad: si la cola de red está saturada se
        // tira el frame codificado y se fuerza keyframe en el siguiente
        // para que el reproductor se recupere enseguida.
        if bytesPendientes > 4_000_000 && !esKeyframe {
            forzarKeyframe = true
            return
        }
        let marca = UInt32(max(0, marcaMs))

        if !cabeceraVideoEnviada {
            guard let cabecera = cabeceraSecuenciaAVC(sampleBuffer) else {
                forzarKeyframe = true
                return
            }
            enviarMensaje(tipo: 9, idChunk: 6, idStream: idStream,
                          marcaMs: marca, carga: cabecera)
            cabeceraVideoEnviada = true
        }

        guard let bloque = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let longitud = CMBlockBufferGetDataLength(bloque)
        guard longitud > 0 else { return }
        var datosNAL = Data(count: longitud)
        let estadoCopia = datosNAL.withUnsafeMutableBytes { destino -> OSStatus in
            guard let base = destino.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(bloque, atOffset: 0,
                                              dataLength: longitud,
                                              destination: base)
        }
        guard estadoCopia == 0 else { return }

        // Tag de vídeo FLV: tipo de frame + códec AVC, paquete NALU,
        // tiempo de composición 0 (sin B-frames) y datos AVCC tal cual.
        var carga = Data([esKeyframe ? 0x17 : 0x27, 0x01, 0x00, 0x00, 0x00])
        carga.append(datosNAL)
        enviarMensaje(tipo: 9, idChunk: 6, idStream: idStream,
                      marcaMs: marca, carga: carga)
    }

    private func esKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let anexos = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false) as? [[String: Any]],
              let primero = anexos.first,
              let noSincronizado = primero[kCMSampleAttachmentKey_NotSync as String] as? Bool
        else {
            return true
        }
        return !noSincronizado
    }

    /// Cabecera de secuencia AVC (SPS/PPS) como tag de vídeo.
    private func cabeceraSecuenciaAVC(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let descripcion = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return nil
        }
        var numeroConjuntos = 0
        let estado = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            descripcion, parameterSetIndex: 0,
            parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &numeroConjuntos, nalUnitHeaderLengthOut: nil)
        guard estado == 0, numeroConjuntos > 0 else { return nil }

        var sps: [Data] = []
        var pps: [Data] = []
        for indice in 0..<numeroConjuntos {
            var puntero: UnsafePointer<UInt8>?
            var tamano = 0
            let estadoConjunto = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                descripcion, parameterSetIndex: indice,
                parameterSetPointerOut: &puntero, parameterSetSizeOut: &tamano,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            guard estadoConjunto == 0, let punteroValido = puntero, tamano > 0 else {
                continue
            }
            let conjunto = Data(bytes: punteroValido, count: tamano)
            switch conjunto[conjunto.startIndex] & 0x1F {
            case 7: sps.append(conjunto)
            case 8: pps.append(conjunto)
            default: break
            }
        }
        guard let primerSPS = sps.first, primerSPS.count >= 4, !pps.isEmpty else {
            return nil
        }

        var carga = Data([0x17, 0x00, 0x00, 0x00, 0x00]) // keyframe, cabecera AVC
        // AVCDecoderConfigurationRecord.
        carga.append(1) // versión
        carga.append(primerSPS[primerSPS.startIndex + 1]) // perfil
        carga.append(primerSPS[primerSPS.startIndex + 2]) // compatibilidad
        carga.append(primerSPS[primerSPS.startIndex + 3]) // nivel
        carga.append(0xFF) // reservado + longitud NAL de 4 bytes
        carga.append(0xE0 | UInt8(min(sps.count, 31)))
        for conjunto in sps {
            carga.anadirU16BE(UInt16(conjunto.count))
            carga.append(conjunto)
        }
        carga.append(UInt8(min(pps.count, 255)))
        for conjunto in pps {
            carga.anadirU16BE(UInt16(conjunto.count))
            carga.append(conjunto)
        }
        return carga
    }

    // MARK: Audio AAC

    /// Resto fraccionario al pasar de 1024 frames a 44,1 kHz a frames
    /// de la frecuencia de entrada (p. ej. 48 kHz), para no derivar.
    private var restoFraccionAudio: Double = 0

    private func procesarAudio(_ sampleBuffer: CMSampleBuffer) {
        guard fase == .publicando, listoParaEnviar else { return }
        guard let descripcion = CMSampleBufferGetFormatDescription(sampleBuffer),
              let punteroASBD = CMAudioFormatDescriptionGetStreamBasicDescription(descripcion)
        else { return }
        let asbd = punteroASBD.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mSampleRate > 0, asbd.mChannelsPerFrame >= 1 else { return }
        let esFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let bits = Int(asbd.mBitsPerChannel)
        guard (esFloat && bits == 32) || (!esFloat && (bits == 16 || bits == 32)) else {
            return
        }

        // Si el formato de entrada cambia a mitad de directo, se
        // reinicia el conversor y se tira lo acumulado.
        let firma = "\(asbd.mSampleRate)|\(asbd.mChannelsPerFrame)|\(bits)|\(asbd.mFormatFlags)"
        if firma != firmaFormatoAudio {
            firmaFormatoAudio = firma
            pcmAcumulado.removeAll()
            guard prepararConvertidorAudio(frecuenciaEntrada: asbd.mSampleRate) else {
                firmaFormatoAudio = ""
                return
            }
        }

        guard let estereo = decodificarPCM(sampleBuffer, asbd: asbd, esFloat: esFloat) else {
            return
        }
        pcmAcumulado.append(contentsOf: estereo)

        // Tope de 2 segundos acumulados: si el conversor o la red se
        // atascan, se tira lo viejo y se resincroniza la marca.
        let maximoFrames = Int(frecuenciaEntrada * 2)
        if pcmAcumulado.count / 2 > maximoFrames {
            pcmAcumulado.removeFirst(pcmAcumulado.count - maximoFrames * 2)
            proximaMarcaAudioMs = nil
        }

        var intentos = 0
        while intentos < 20 {
            let exacto = 1024.0 * frecuenciaEntrada / 44100.0 + restoFraccionAudio
            let necesarios = Int(exacto)
            guard necesarios > 0, pcmAcumulado.count >= necesarios * 2 else { break }
            restoFraccionAudio = exacto - Double(necesarios)
            intentos += 1
            if !convertirUnPaqueteAAC(framesEntrada: necesarios) { break }
        }
    }

    private func prepararConvertidorAudio(frecuenciaEntrada frecuencia: Double) -> Bool {
        guard let entrada = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                          sampleRate: frecuencia,
                                          channels: 2,
                                          interleaved: true),
              let salida = AVAudioFormat(settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128000
              ]),
              let convertidor = AVAudioConverter(from: entrada, to: salida)
        else {
            convertidorAudio = nil
            return false
        }
        convertidor.bitRate = 128000
        convertidor.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        formatoEntradaAudio = entrada
        formatoSalidaAudio = salida
        convertidorAudio = convertidor
        frecuenciaEntrada = frecuencia
        restoFraccionAudio = 0
        return true
    }

    /// Pasa el PCM de entrada (Float32 o Int16/Int32, mono o estéreo,
    /// entrelazado o por canales) a Float32 estéreo entrelazado.
    private func decodificarPCM(_ sampleBuffer: CMSampleBuffer,
                                asbd: AudioStreamBasicDescription,
                                esFloat: Bool) -> [Float]? {
        guard let bloque = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let longitud = CMBlockBufferGetDataLength(bloque)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard longitud > 0, frames > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: longitud)
        let estadoCopia = bytes.withUnsafeMutableBytes { destino -> OSStatus in
            guard let base = destino.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(bloque, atOffset: 0,
                                              dataLength: longitud,
                                              destination: base)
        }
        guard estadoCopia == 0 else { return nil }

        let canales = Int(asbd.mChannelsPerFrame)
        let bytesMuestra = Int(asbd.mBitsPerChannel) / 8
        let noEntrelazado = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        let pasoFrame = asbd.mBytesPerFrame > 0
            ? Int(asbd.mBytesPerFrame) : canales * bytesMuestra

        func entero(desplazamiento: Int, cantidad: Int) -> UInt32 {
            var valor: UInt32 = 0
            if bigEndian {
                for i in 0..<cantidad {
                    valor = (valor << 8) | UInt32(bytes[desplazamiento + i])
                }
            } else {
                for i in 0..<cantidad {
                    valor |= UInt32(bytes[desplazamiento + i]) << UInt32(8 * i)
                }
            }
            return valor
        }

        func muestra(canal: Int, frame: Int) -> Float {
            let desplazamiento: Int
            if noEntrelazado {
                desplazamiento = canal * frames * bytesMuestra + frame * bytesMuestra
            } else {
                desplazamiento = frame * pasoFrame + canal * bytesMuestra
            }
            guard desplazamiento >= 0,
                  desplazamiento + bytesMuestra <= bytes.count else { return 0 }
            let bruto = entero(desplazamiento: desplazamiento, cantidad: bytesMuestra)
            let valor: Float
            if esFloat {
                valor = Float(bitPattern: bruto)
            } else if bytesMuestra == 2 {
                valor = Float(Int16(bitPattern: UInt16(bruto))) / 32768.0
            } else {
                valor = Float(Int32(bitPattern: bruto)) / 2147483648.0
            }
            if valor.isNaN { return 0 }
            return max(-1.0, min(1.0, valor))
        }

        var estereo: [Float] = []
        estereo.reserveCapacity(frames * 2)
        for frame in 0..<frames {
            let izquierdo = muestra(canal: 0, frame: frame)
            let derecho = canales >= 2 ? muestra(canal: 1, frame: frame) : izquierdo
            estereo.append(izquierdo)
            estereo.append(derecho)
        }
        return estereo
    }

    /// Convierte un paquete AAC (1024 frames a 44,1 kHz) y lo envía.
    /// Devuelve false si hay que parar de intentarlo por ahora.
    private func convertirUnPaqueteAAC(framesEntrada: Int) -> Bool {
        guard let convertidor = convertidorAudio,
              let formatoEntrada = formatoEntradaAudio,
              let formatoSalida = formatoSalidaAudio else {
            return false
        }
        let cuentaFloats = framesEntrada * 2
        guard pcmAcumulado.count >= cuentaFloats else { return false }
        let trozo = Array(pcmAcumulado.prefix(cuentaFloats))
        pcmAcumulado.removeFirst(cuentaFloats)

        guard let bufferEntrada = AVAudioPCMBuffer(
                pcmFormat: formatoEntrada,
                frameCapacity: AVAudioFrameCount(framesEntrada)),
              let canalDatos = bufferEntrada.floatChannelData else {
            return false
        }
        bufferEntrada.frameLength = AVAudioFrameCount(framesEntrada)
        trozo.withUnsafeBufferPointer { origen in
            if let base = origen.baseAddress {
                canalDatos[0].update(from: base, count: cuentaFloats)
            }
        }

        let bufferSalida = AVAudioCompressedBuffer(
            format: formatoSalida, packetCapacity: 1, maximumPacketSize: 4096)
        var entregado = false
        var error: NSError?
        let estado = convertidor.convert(to: bufferSalida, error: &error) { _, estadoEntrada in
            if entregado {
                estadoEntrada.pointee = .noDataNow
                return nil
            }
            entregado = true
            estadoEntrada.pointee = .haveData
            return bufferEntrada
        }
        if error != nil || estado == .error {
            // Audio roto no debe tumbar el directo: se reinicia el
            // conversor con el próximo buffer que llegue.
            convertidorAudio = nil
            firmaFormatoAudio = ""
            pcmAcumulado.removeAll()
            return false
        }
        guard bufferSalida.packetCount > 0 else {
            // El conversor aún está cebándose (retardo del AAC): ha
            // consumido la entrada y dará el paquete en la próxima.
            return true
        }
        var tamanoPaquete = Int(bufferSalida.byteLength)
        if let descripciones = bufferSalida.packetDescriptions {
            tamanoPaquete = min(tamanoPaquete, Int(descripciones.pointee.mDataByteSize))
        }
        guard tamanoPaquete > 0 else { return true }
        let datosAAC = Data(bytes: bufferSalida.data, count: tamanoPaquete)

        // Marca de tiempo por conteo de paquetes, resincronizada con
        // el reloj si el audio se ha quedado atrás o se ha adelantado
        // más de un segundo (pausa del monitor, cambio de formato…).
        let ahora = Double(ahoraMs())
        if proximaMarcaAudioMs == nil
            || proximaMarcaAudioMs! < ahora - 1000
            || proximaMarcaAudioMs! > ahora + 1000 {
            proximaMarcaAudioMs = max(0, ahora - 23)
        }
        let marca = UInt32(max(0, proximaMarcaAudioMs!))
        proximaMarcaAudioMs! += 1024.0 * 1000.0 / 44100.0

        if !cabeceraAudioEnviada {
            // AudioSpecificConfig AAC-LC, 44,1 kHz, estéreo: 0x12 0x10.
            let cabecera = Data([0xAF, 0x00, 0x12, 0x10])
            enviarMensaje(tipo: 8, idChunk: 7, idStream: idStream,
                          marcaMs: marca, carga: cabecera)
            cabeceraAudioEnviada = true
        }
        var carga = Data([0xAF, 0x01]) // AAC, datos crudos
        carga.append(datosAAC)
        enviarMensaje(tipo: 8, idChunk: 7, idStream: idStream,
                      marcaMs: marca, carga: carga)
        return true
    }
}
