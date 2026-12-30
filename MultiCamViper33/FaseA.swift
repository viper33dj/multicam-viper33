import SwiftUI
import UIKit

// MARK: - Fase A (30/12/2026): confianza en cabina
// Semáforo de sesión, medidor de audio gigante, perfiles, checklist,
// foto de encuadre y prueba de audio guiada. Sin efectos nuevos: esto
// es para montar en menos de 5 minutos y fiarse del audio.

enum NivelSemaforo {
    case verde, ambar, rojo
    var color: Color {
        switch self {
        case .verde: return .green
        case .ambar: return .orange
        case .rojo: return .red
        }
    }
}

struct MomentoMarcado: Identifiable, Codable {
    var id = UUID()
    var fecha: Date
    var segundosGrabacion: Int?   // nil si no se estaba grabando
    var plano: String
}

struct PerfilSesion: Identifiable, Codable {
    var id = UUID()
    var nombre: String
    var layout: String
    var partidaVertical: Bool
    var transicionTipo: String
    var filtro: String
    var formatoGrabacion: String
    var logoVisible: Bool
    var marcaVisible: Bool
    var rotuloVisible: Bool
    var beatActivo: Bool
    var espectroVisible: Bool
    var vuVisible: Bool
    var contadorBeatsVisible: Bool
    var corteAutomatico: Bool
    var cuentaAtrasActiva: Bool
    var nombresPlano: [String: String]
    var espejos: [String: Bool]
}

extension RealizadorModelo {
    // Cámaras con imagen fresca (menos de 2,5 s)
    var camarasFrescas: Int {
        let ahora = Date()
        return imagenes.keys.filter {
            ahora.timeIntervalSince(ultimaImagenCamara[$0] ?? .distantPast) < 2.5
        }.count
    }

    var semaforoCamaras: (NivelSemaforo, String) {
        let frescas = camarasFrescas
        if frescas >= 2 { return (.verde, "\(frescas) cámaras") }
        if frescas == 1 {
            return imagenes.count > 1
                ? (.ambar, "1 cámara viva, otra sin imagen")
                : (.ambar, "Solo 1 cámara")
        }
        return (.rojo, "Sin cámaras")
    }

    var semaforoAudio: (NivelSemaforo, String) {
        if clippingAudio { return (.rojo, "Audio SATURANDO") }
        if fuenteAudio.hasPrefix("Buscando") || fuenteAudio.hasPrefix("Sin ") {
            return (.rojo, fuenteAudio)
        }
        if !fuenteEsUSB {
            return (.ambar, "No entra por USB: \(fuenteAudio)")
        }
        if pruebaAudioOK == false {
            return (.ambar, "Prueba de audio no superada")
        }
        if (grabando || enDirecto) && nivelAudioDB < -52 {
            return (.ambar, "USB sin señal de mesa")
        }
        return (.verde, fuenteAudio)
    }

    var semaforoRed: (NivelSemaforo, String) {
        if camarasFrescas > 0 { return (.verde, "Cámaras enlazadas") }
        if redWifiOK { return (.ambar, "Wifi ok, buscando cámaras") }
        return (.rojo, redDescripcion.isEmpty ? "Sin wifi" : redDescripcion)
    }

    var semaforoEspacio: (NivelSemaforo, String) {
        if espacioLibreGB <= 0 { return (.ambar, "Espacio sin medir") }
        let texto = espacioLibreGB >= 10
            ? String(format: "%.0f GB libres", espacioLibreGB)
            : String(format: "%.1f GB libres", espacioLibreGB)
        if espacioLibreGB > 10 { return (.verde, texto) }
        if espacioLibreGB > 3 { return (.ambar, texto) }
        return (.rojo, texto)
    }

    // Nombre de plano del pad: el guardado, o por orden MANOS/CARA/SALA
    func nombrePlano(_ clave: String) -> String {
        if let guardado = nombresPlano[clave], !guardado.isEmpty {
            return guardado
        }
        let claves = imagenes.keys.sorted()
        let i = claves.firstIndex(of: clave) ?? 0
        return ["MANOS", "CARA", "SALA"][min(i, 2)]
    }

    func ciclarNombrePlano(_ clave: String) {
        let opciones = ["MANOS", "CARA", "SALA", "GENERAL"]
        let actual = nombrePlano(clave)
        let i = opciones.firstIndex(of: actual) ?? -1
        nombresPlano[clave] = opciones[(i + 1) % opciones.count]
        mensaje = "Plano \(nombresPlano[clave] ?? "") · \(nombres[clave] ?? clave)"
    }

    // Perfiles de sesión guardados
    var perfiles: [PerfilSesion] {
        get {
            if let datos = UserDefaults.standard.data(forKey: "perfilesViper"),
               let lista = try? JSONDecoder().decode(
                   [PerfilSesion].self, from: datos) { return lista }
            return []
        }
        set {
            if let datos = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(datos, forKey: "perfilesViper")
            }
            objectWillChange.send()
        }
    }

    func guardarPerfil(nombre: String) {
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return }
        var lista = perfiles.filter { $0.nombre != limpio }
        lista.append(PerfilSesion(
            nombre: limpio, layout: layout,
            partidaVertical: partidaVertical,
            transicionTipo: transicionTipo, filtro: filtro,
            formatoGrabacion: formatoGrabacion,
            logoVisible: logoVisible, marcaVisible: marcaVisible,
            rotuloVisible: rotuloVisible, beatActivo: beatActivo,
            espectroVisible: espectroVisible, vuVisible: vuVisible,
            contadorBeatsVisible: contadorBeatsVisible,
            corteAutomatico: corteAutomatico,
            cuentaAtrasActiva: cuentaAtrasActiva,
            nombresPlano: nombresPlano, espejos: espejos))
        perfiles = lista
        mensaje = "Perfil «\(limpio)» guardado"
    }

    func aplicarPerfil(_ p: PerfilSesion) {
        layout = p.layout
        partidaVertical = p.partidaVertical
        transicionTipo = p.transicionTipo
        filtro = p.filtro
        formatoGrabacion = p.formatoGrabacion
        logoVisible = p.logoVisible
        marcaVisible = p.marcaVisible
        rotuloVisible = p.rotuloVisible
        beatActivo = p.beatActivo
        espectroVisible = p.espectroVisible
        vuVisible = p.vuVisible
        contadorBeatsVisible = p.contadorBeatsVisible
        corteAutomatico = p.corteAutomatico
        cuentaAtrasActiva = p.cuentaAtrasActiva
        nombresPlano = p.nombresPlano
        espejos = p.espejos
        mensaje = "Perfil «\(p.nombre)» aplicado"
    }

    func borrarPerfil(_ p: PerfilSesion) {
        perfiles = perfiles.filter { $0.id != p.id }
    }
}

// MARK: - Semáforo de sesión (una línea, de un vistazo)

struct SemaforoSesionView: View {
    @ObservedObject var m: RealizadorModelo

    var body: some View {
        HStack(spacing: 8) {
            pastilla("CÁMARAS", m.semaforoCamaras)
            pastilla("AUDIO", m.semaforoAudio)
            pastilla("RED", m.semaforoRed)
            pastilla("ESPACIO", m.semaforoEspacio)
        }
    }

    private func pastilla(_ titulo: String,
                          _ estado: (NivelSemaforo, String)) -> some View {
        HStack(spacing: 7) {
            Circle().fill(estado.0.color).frame(width: 13, height: 13)
                .overlay(Circle().stroke(Color.white.opacity(0.35),
                                         lineWidth: 1))
            VStack(alignment: .leading, spacing: 0) {
                Text(titulo).font(.caption2).negrita().trackingViper(1.2)
                    .foregroundStyle(.gray)
                Text(estado.1).font(.caption).negrita()
                    .foregroundStyle(.white).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(estado.0.color.opacity(0.55), lineWidth: 1.2))
    }
}

// MARK: - Medidor de audio gigante de cabina

struct MedidorAudioCabina: View {
    @ObservedObject var m: RealizadorModelo

    private func fraccion(_ db: Double) -> CGFloat {
        CGFloat(min(1, max(0, (db + 60) / 60)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: m.fuenteEsUSB
                      ? "hifispeaker.fill" : "mic.fill")
                    .foregroundStyle(m.fuenteEsUSB ? doradoViper : .orange)
                Text(m.fuenteAudio).font(.subheadline).negrita()
                    .foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 4)
                if m.clippingAudio {
                    Text("SATURA").font(.caption).negrita()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.red).foregroundStyle(.white)
                        .cornerRadius(7)
                } else {
                    Text(m.proteccionAudio ? "Audio protegido"
                                           : "Sin protección")
                        .font(.caption)
                        .foregroundStyle(m.proteccionAudio ? .green : .orange)
                }
                Text(String(format: "%.0f dB", m.picoAudioDB))
                    .font(.subheadline).negrita().monospacedDigit()
                    .foregroundStyle(m.picoAudioDB > -3 ? .red : .white)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.white.opacity(0.10))
                    RoundedRectangle(cornerRadius: 7)
                        .fill(LinearGradient(
                            colors: [.green, .green, .yellow, .orange, .red],
                            startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width
                               * fraccion(m.nivelAudioDB))
                    // Marca de pico
                    Rectangle().fill(Color.white)
                        .frame(width: 3)
                        .offset(x: geo.size.width
                                * fraccion(m.picoAudioDB) - 1.5)
                    // Zona segura hasta -6 dB
                    Rectangle().fill(Color.white.opacity(0.45))
                        .frame(width: 1.5)
                        .offset(x: geo.size.width * fraccion(-6))
                }
            }
            .frame(height: 24)
            HStack {
                Text("-60").font(.caption2).foregroundStyle(.gray)
                Spacer()
                Text("zona segura hasta -6").font(.caption2)
                    .foregroundStyle(.gray)
                Spacer()
                Text("0").font(.caption2).foregroundStyle(.gray)
            }
        }
    }
}

// MARK: - Prueba de audio guiada de 10 segundos

struct VistaPruebaAudio: View {
    @ObservedObject var m: RealizadorModelo
    @Environment(\.dismiss) private var cerrar
    private let fondo = Color(red: 0.07, green: 0.07, blue: 0.09)
    private let tarjeta = Color(red: 0.13, green: 0.13, blue: 0.16)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("PRUEBA DE AUDIO · 10 SEGUNDOS")
                    .font(.headline).negrita().trackingViper(1.5)
                    .foregroundStyle(.white)
                Spacer()
                Button("Cerrar") { cerrar() }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Color.white.opacity(0.10))
                    .foregroundStyle(.white).cornerRadius(11)
            }
            Text("1. Conecta la mesa por USB a este dispositivo.\n2. Pon un tema al volumen que usarás en la sesión.\n3. Pulsa empezar y no toques nada durante 10 segundos.")
                .font(.body).foregroundStyle(.gray)
                .fixedSize(horizontal: false, vertical: true)
            MedidorAudioCabina(m: m)
                .padding(14).background(tarjeta).cornerRadius(14)
            if m.pruebaAudioEnCurso {
                VStack(spacing: 10) {
                    Text("\(max(0, 10 - m.segundosPruebaAudio))")
                        .font(.system(size: 64, weight: .black,
                                      design: .rounded))
                        .foregroundStyle(doradoViper)
                    ProgressView(value: Double(m.segundosPruebaAudio),
                                 total: 10)
                        .tint(doradoViper)
                    Text("Escuchando tu mesa…")
                        .font(.subheadline).foregroundStyle(.gray)
                }
                .frame(maxWidth: .infinity)
            } else {
                Button { m.empezarPruebaAudio() } label: {
                    Label("Empezar prueba", systemImage: "waveform")
                        .font(.title3).negrita()
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(doradoViper).foregroundStyle(.black)
                        .cornerRadius(16)
                }
            }
            if let resultado = m.resultadoPruebaAudio {
                Label(resultado,
                      systemImage: m.pruebaAudioOK == true
                        ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.body).negrita()
                    .foregroundStyle(m.pruebaAudioOK == true
                                     ? .green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tarjeta).cornerRadius(14)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(fondo.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

// MARK: - Checklist de montaje de 30 segundos

struct VistaChecklist: View {
    @ObservedObject var m: RealizadorModelo
    @Environment(\.dismiss) private var cerrar
    @State private var encuadreOk = false
    @State private var volumenOk = false
    @State private var noMolestarOk = false
    private let fondo = Color(red: 0.07, green: 0.07, blue: 0.09)
    private let tarjeta = Color(red: 0.13, green: 0.13, blue: 0.16)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("CHECKLIST DE MONTAJE")
                        .font(.headline).negrita().trackingViper(1.5)
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Cerrar") { cerrar() }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Color.white.opacity(0.10))
                        .foregroundStyle(.white).cornerRadius(11)
                }
                SemaforoSesionView(m: m)
                filaAutomatica("Cámaras en programa y previas",
                               m.semaforoCamaras)
                filaAutomatica("Audio de mesa (no micro de sala)",
                               m.semaforoAudio)
                filaAutomatica("Red de cámaras", m.semaforoRed)
                filaAutomatica("Espacio para grabar", m.semaforoEspacio)
                filaManual("Encuadre como la foto guardada", $encuadreOk)
                filaManual("Volumen de mesa probado 10 segundos",
                           $volumenOk)
                filaManual("No molestar activado en todos", $noMolestarOk)
                if let foto = m.fotoEncuadre {
                    Text("TU ENCUADRE GUARDADO")
                        .font(.caption).negrita().trackingViper(1.5)
                        .foregroundStyle(doradoViper)
                    Image(uiImage: foto).resizable().scaledToFit()
                        .frame(maxWidth: .infinity)
                        .cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14)
                            .stroke(doradoViper, lineWidth: 1.5))
                } else {
                    Text("Aún no hay foto de encuadre: en el nivel taller, «Guardar encuadre» con el programa como te gusta.")
                        .font(.subheadline).foregroundStyle(.gray)
                }
            }
            .padding(20)
        }
        .background(fondo.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func filaAutomatica(_ texto: String,
                                _ estado: (NivelSemaforo, String)) -> some View {
        HStack(spacing: 12) {
            Image(systemName: estado.0 == .verde
                  ? "checkmark.circle.fill"
                  : (estado.0 == .ambar
                     ? "exclamationmark.circle.fill" : "xmark.circle.fill"))
                .font(.title3).foregroundStyle(estado.0.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(texto).font(.body).negrita().foregroundStyle(.white)
                Text(estado.1).font(.caption).foregroundStyle(.gray)
            }
            Spacer(minLength: 0)
        }
        .padding(14).background(tarjeta).cornerRadius(14)
    }

    private func filaManual(_ texto: String,
                            _ ok: Binding<Bool>) -> some View {
        Button { ok.wrappedValue.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: ok.wrappedValue
                      ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(ok.wrappedValue ? .green : .gray)
                Text(texto).font(.body).negrita().foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(14).background(tarjeta).cornerRadius(14)
        }
    }
}
