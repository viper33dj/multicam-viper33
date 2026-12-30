import SwiftUI
import WatchConnectivity
import WatchKit

// Viper33 Live para Apple Watch (watchOS 10).
//
// Control discreto del realizador sin que se vea la mano: el reloj manda
// la orden al iPhone emparejado (que hace de cámara) por
// WatchConnectivity, y el iPhone la reenvía al realizador por Bonjour.
// Órdenes: CAM1, CAM2, CAM3, SIGUIENTE, TRANSICION, GRABAR (alterna).
//
// Identidad: dorado sobre negro, sin serpientes.

private let dorado = Color(red: 0.85, green: 0.65, blue: 0.25)

@main
struct Viper33WatchApp: App {
    var body: some Scene {
        WindowGroup {
            VistaControl()
        }
    }
}

// MARK: - Envío de órdenes al iPhone

final class EnviadorReloj: NSObject, ObservableObject, WCSessionDelegate {
    /// Texto breve de estado que se ve bajo el título.
    @Published var estado = "Listo"
    @Published var alcanzable = false

    override init() {
        super.init()
        if WCSession.isSupported() {
            let sesion = WCSession.default
            sesion.delegate = self
            sesion.activate()
        }
    }

    /// Manda la orden al iPhone. Si está alcanzable va al instante
    /// (sendMessage); si no, queda encolada (transferUserInfo) y llegará
    /// cuando el iPhone despierte la app.
    func enviar(orden: String, nombre: String) {
        // Confirmación al tacto, para no tener que mirar la pantalla.
        // Grabar/parar vibra distinto que cambiar de cámara.
        WKInterfaceDevice.current().play(orden == "GRABAR" ? .start : .click)

        let sesion = WCSession.default
        let mensaje = ["orden": orden]
        if sesion.isReachable {
            sesion.sendMessage(mensaje, replyHandler: nil) { [weak self] _ in
                // Falló el envío inmediato: encolar para que no se pierda.
                sesion.transferUserInfo(mensaje)
                self?.publicar(estado: "Sin conexión con el iPhone",
                               alcanzable: false)
            }
            publicar(estado: "Enviado: \(nombre)", alcanzable: true)
        } else {
            sesion.transferUserInfo(mensaje)
            publicar(estado: "Sin conexión con el iPhone", alcanzable: false)
        }
    }

    // Los callbacks de WCSession llegan en segundo plano; el estado que
    // pinta SwiftUI se toca siempre en el hilo principal.
    private func publicar(estado: String, alcanzable: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.estado = estado
            self?.alcanzable = alcanzable
        }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession,
                 activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        let ok = activationState == .activated && session.isReachable
        publicar(estado: ok ? "Listo" : "Sin conexión con el iPhone",
                 alcanzable: ok)
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let ok = session.isReachable
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.alcanzable = ok
            if !ok {
                self.estado = "Sin conexión con el iPhone"
            } else if self.estado == "Sin conexión con el iPhone" {
                self.estado = "Listo"
            }
            // Si el estado era "Enviado: ...", se respeta.
        }
    }
}

// MARK: - Pantalla de control

struct VistaControl: View {
    @StateObject private var enviador = EnviadorReloj()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 8) {
                    Text("Viper33 Live")
                        .font(.headline)
                        .foregroundColor(dorado)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(enviador.alcanzable ? dorado : Color.gray)
                            .frame(width: 7, height: 7)
                        Text(enviador.estado)
                            .font(.footnote)
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.bottom, 2)

                    // Grabar/parar primero y destacado: es lo que más se
                    // toca sin mirar. El realizador alterna al recibirlo.
                    boton("● Grabar / Parar", orden: "GRABAR",
                          nombre: "Grabar / Parar", destacado: true)
                    boton("Cámara 1", orden: "CAM1", nombre: "Cámara 1")
                    boton("Cámara 2", orden: "CAM2", nombre: "Cámara 2")
                    boton("Cámara 3", orden: "CAM3", nombre: "Cámara 3")
                    boton("Siguiente cámara", orden: "SIGUIENTE",
                          nombre: "Siguiente cámara")
                    boton("Transición", orden: "TRANSICION",
                          nombre: "Transición")
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 8)
            }
        }
    }

    private func boton(_ titulo: String, orden: String, nombre: String,
                       destacado: Bool = false) -> some View {
        Button {
            enviador.enviar(orden: orden, nombre: nombre)
        } label: {
            Text(titulo)
                .font(.headline)
                .foregroundColor(destacado ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(destacado ? dorado : Color(white: 0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(dorado, lineWidth: destacado ? 0 : 1)
                )
                .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }
}
