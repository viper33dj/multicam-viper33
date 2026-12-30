import Foundation
import Network
#if canImport(WatchConnectivity) && !targetEnvironment(macCatalyst)
import WatchConnectivity
#endif

// MARK: - Control desde el Apple Watch
//
// Cadena completa: reloj -> WatchConnectivity -> iPhone cámara ->
// canal de control Bonjour (_viper33ctl._tcp) -> realizador (iPad/Mac).
//
// Órdenes de texto, una por línea terminada en "\n":
// CAM1, CAM2, CAM3, SIGUIENTE, TRANSICION, GRABAR (alterna grabar/parar).
//
// OJO al integrar: "_viper33ctl._tcp" debe estar en NSBonjourServices
// del Info.plist (junto a "_multicam._tcp"); si no, iOS bloquea el
// anuncio y la búsqueda en silencio.

private let tipoServicioControl = "_viper33ctl._tcp"
private let nombreServicioControl = "Viper33 Live"

// MARK: - Lado realizador: escucha órdenes por Bonjour

/// Servidor TCP que se anuncia por Bonjour y entrega cada orden recibida.
/// Acepta varias conexiones a la vez (varias cámaras pueden reenviar).
final class ControlRemotoRealizador {
    /// Se llama en el hilo principal con cada orden (p. ej. "CAM2").
    var alRecibirOrden: ((String) -> Void)?

    // Todo el estado de red vive en esta cola; arrancar/parar se pueden
    // llamar desde cualquier hilo.
    private let cola = DispatchQueue(label: "es.viper33.control.realizador")
    private var activo = false
    private var escucha: NWListener?
    private var conexiones: [ObjectIdentifier: NWConnection] = [:]
    private var restos: [ObjectIdentifier: Data] = [:] // línea a medias por conexión

    func arrancar() {
        cola.async { [weak self] in
            guard let self = self, !self.activo else { return }
            self.activo = true
            self.crearEscucha()
        }
    }

    func parar() {
        cola.async { [weak self] in
            guard let self = self else { return }
            self.activo = false
            self.escucha?.cancel()
            self.escucha = nil
            for conexion in self.conexiones.values { conexion.cancel() }
            self.conexiones.removeAll()
            self.restos.removeAll()
        }
    }

    // Solo se llama desde `cola`.
    private func crearEscucha() {
        guard activo, escucha == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        params.allowLocalEndpointReuse = true
        guard let nueva = try? NWListener(using: params) else {
            programarRearranque()
            return
        }
        nueva.service = NWListener.Service(name: nombreServicioControl,
                                           type: tipoServicioControl)
        escucha = nueva
        nueva.newConnectionHandler = { [weak self] conexion in
            self?.aceptar(conexion)
        }
        nueva.stateUpdateHandler = { [weak self] estado in
            guard let self = self else { return }
            if case .failed = estado {
                // Solo si es la escucha actual; una antigua ya cancelada
                // no debe tumbar a la nueva.
                if self.escucha === nueva {
                    self.escucha = nil
                    self.programarRearranque()
                }
            }
        }
        nueva.start(queue: cola)
    }

    // Rearranque automático tras un fallo (p. ej. cambio de wifi).
    // Solo se llama desde `cola`; si se llamó a parar(), no hace nada.
    private func programarRearranque() {
        cola.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.crearEscucha()
        }
    }

    // Solo se llama desde `cola` (handler de la escucha).
    private func aceptar(_ conexion: NWConnection) {
        guard activo else {
            conexion.cancel()
            return
        }
        let id = ObjectIdentifier(conexion)
        conexiones[id] = conexion
        restos[id] = Data()
        conexion.stateUpdateHandler = { [weak self] estado in
            switch estado {
            case .failed, .cancelled:
                self?.quitar(id)
            default:
                break
            }
        }
        conexion.start(queue: cola)
        recibir(conexion, id: id)
    }

    private func recibir(_ conexion: NWConnection, id: ObjectIdentifier) {
        conexion.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
            [weak self] datos, _, esFin, error in
            guard let self = self else { return }
            if let datos = datos, !datos.isEmpty {
                self.procesar(datos, id: id)
            }
            if error != nil || esFin {
                self.quitar(id)
                return
            }
            // La conexión pudo cerrarse en parar() mientras tanto.
            if self.conexiones[id] != nil {
                self.recibir(conexion, id: id)
            }
        }
    }

    // Acumula bytes y entrega cada línea completa terminada en "\n".
    // Solo se llama desde `cola`.
    private func procesar(_ datos: Data, id: ObjectIdentifier) {
        var bufer = restos[id] ?? Data()
        bufer.append(datos)
        while let corte = bufer.firstIndex(of: 0x0A) { // "\n"
            let linea = bufer[bufer.startIndex..<corte]
            bufer.removeSubrange(bufer.startIndex...corte)
            entregar(linea)
        }
        // Protección: si llega basura sin saltos de línea, no acumular sin fin.
        if bufer.count > 4096 { bufer.removeAll() }
        if conexiones[id] != nil { restos[id] = bufer }
    }

    private func entregar(_ linea: Data) {
        guard let texto = String(data: linea, encoding: .utf8) else { return }
        let orden = texto
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard !orden.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.alRecibirOrden?(orden)
        }
    }

    // Solo se llama desde `cola`.
    private func quitar(_ id: ObjectIdentifier) {
        conexiones[id]?.cancel()
        conexiones[id] = nil
        restos[id] = nil
    }
}

// MARK: - Lado cámara: busca al realizador y le reenvía las órdenes

/// Cliente TCP: busca por Bonjour el primer realizador que vea, se
/// conecta y reconecta solo si la conexión se cae.
final class ControlRemotoCamara {
    // Todo el estado de red vive en esta cola; arrancar/parar/enviar se
    // pueden llamar desde cualquier hilo sin bloquear.
    private let cola = DispatchQueue(label: "es.viper33.control.camara")
    private var activo = false
    private var navegador: NWBrowser?
    private var conexion: NWConnection?
    private var listaParaEnviar = false
    private var ultimoExtremo: NWEndpoint?

    func arrancar() {
        cola.async { [weak self] in
            guard let self = self, !self.activo else { return }
            self.activo = true
            self.crearNavegador()
        }
    }

    func parar() {
        cola.async { [weak self] in
            guard let self = self else { return }
            self.activo = false
            self.navegador?.cancel()
            self.navegador = nil
            self.conexion?.cancel()
            self.conexion = nil
            self.listaParaEnviar = false
            self.ultimoExtremo = nil
        }
    }

    /// Manda la orden al realizador si hay conexión lista; si no la hay,
    /// la descarta sin bloquear (una orden de directo caducada no sirve).
    func enviar(_ orden: String) {
        let limpia = orden.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty else { return }
        cola.async { [weak self] in
            guard let self = self, self.activo,
                  self.listaParaEnviar, let conexion = self.conexion else { return }
            let datos = Data((limpia + "\n").utf8)
            conexion.send(content: datos,
                          completion: .contentProcessed { _ in
                              // Si falla, el stateUpdateHandler reconecta.
                          })
        }
    }

    // Solo se llama desde `cola`.
    private func crearNavegador() {
        guard activo, navegador == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let nuevo = NWBrowser(for: .bonjour(type: tipoServicioControl, domain: nil),
                              using: params)
        navegador = nuevo
        nuevo.browseResultsChangedHandler = { [weak self] resultados, _ in
            guard let self = self, self.activo else { return }
            // Primer realizador que se vea; si ya hay conexión, se queda.
            if let primero = resultados.first {
                self.ultimoExtremo = primero.endpoint
                if self.conexion == nil {
                    self.conectar(a: primero.endpoint)
                }
            }
        }
        nuevo.stateUpdateHandler = { [weak self] estado in
            guard let self = self else { return }
            if case .failed = estado, self.navegador === nuevo {
                self.navegador = nil
                self.cola.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.crearNavegador()
                }
            }
        }
        nuevo.start(queue: cola)
    }

    // Solo se llama desde `cola`.
    private func conectar(a extremo: NWEndpoint) {
        guard activo, conexion == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let nueva = NWConnection(to: extremo, using: params)
        conexion = nueva
        listaParaEnviar = false
        nueva.stateUpdateHandler = { [weak self] estado in
            guard let self = self, self.conexion === nueva else { return }
            switch estado {
            case .ready:
                self.listaParaEnviar = true
            case .waiting, .preparing, .setup:
                // .waiting: el sistema reintenta solo (p. ej. el
                // realizador aún no está); mientras tanto no se envía.
                self.listaParaEnviar = false
            case .failed, .cancelled:
                self.conexion = nil
                self.listaParaEnviar = false
                self.programarReconexion()
            @unknown default:
                self.listaParaEnviar = false
            }
        }
        nueva.start(queue: cola)
    }

    // Solo se llama desde `cola`. El navegador también puede disparar la
    // reconexión al reaparecer el servicio; el guard de conectar() evita
    // conexiones duplicadas.
    private func programarReconexion() {
        cola.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, self.activo, self.conexion == nil,
                  let extremo = self.ultimoExtremo else { return }
            self.conectar(a: extremo)
        }
    }
}

// MARK: - Puente reloj -> iPhone (WatchConnectivity)

/// Recibe las órdenes del Apple Watch emparejado con este iPhone.
/// En Mac Catalyst no hace nada (WatchConnectivity no existe allí):
/// el realizador en Mac recibe las órdenes por el canal Bonjour.
final class PuenteReloj: NSObject {
    static let compartido = PuenteReloj()

    /// Se llama en el hilo principal con cada orden (p. ej. "GRABAR").
    var alRecibirOrden: ((String) -> Void)?

    private var activado = false
    private let cerrojo = NSLock()

    private override init() {
        super.init()
    }

    /// Pone el delegado y activa la sesión una sola vez. Llamar al
    /// arrancar el modo cámara; llamadas extra no hacen nada.
    func activar() {
        #if canImport(WatchConnectivity) && !targetEnvironment(macCatalyst)
        guard WCSession.isSupported() else { return }
        cerrojo.lock()
        let yaEstaba = activado
        activado = true
        cerrojo.unlock()
        guard !yaEstaba else { return }
        let sesion = WCSession.default
        sesion.delegate = self
        sesion.activate()
        #endif
    }

    private func entregar(_ mensaje: [String: Any]) {
        guard let texto = mensaje["orden"] as? String else { return }
        let orden = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !orden.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.alRecibirOrden?(orden)
        }
    }
}

#if canImport(WatchConnectivity) && !targetEnvironment(macCatalyst)
extension PuenteReloj: WCSessionDelegate {
    func session(_ session: WCSession,
                 activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        // Nada que hacer: si falla, el reloj cae a transferUserInfo.
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // Patrón estándar en iPhone: reactivar para el reloj que venga
        // (cambio de reloj emparejado) sin reiniciar la app.
        session.activate()
    }

    // Envío inmediato del reloj (sendMessage sin replyHandler).
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        entregar(message)
    }

    // Por si algún día el reloj pide respuesta: se contesta vacío.
    func session(_ session: WCSession,
                 didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        entregar(message)
        replyHandler([:])
    }

    // Envío encolado del reloj (transferUserInfo, cuando el iPhone no
    // estaba alcanzable en el momento de tocar).
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        entregar(userInfo)
    }
}
#endif
