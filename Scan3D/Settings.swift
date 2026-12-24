import SwiftUI

/// Nível de detalhe da captura.
enum Quality: String, CaseIterable, Identifiable {
    case hd, fullHD, ultra
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hd: return "HD"
        case .fullHD: return "Full HD"
        case .ultra: return "Ultra"
        }
    }
    var spacingMM: Int { self == .hd ? 10 : (self == .fullHD ? 5 : 3) }
    var photoWidth: Int { self == .hd ? 640 : (self == .fullHD ? 960 : 1920) }
    var maxPhotos: Int { self == .ultra ? 60 : 150 }
    /// Malha usada só para mostrar a cor.
    var colorFaces: Int { self == .hd ? 400_000 : (self == .fullHD ? 1_000_000 : 1_600_000) }
    var colorEdge: Float { self == .hd ? 0.012 : (self == .fullHD ? 0.008 : 0.005) }
}

/// Preferências salvas no aparelho.
enum Prefs {
    static var minConfidence: Int { UserDefaults.standard.object(forKey: "confianca") as? Int ?? 1 }
    static var maxRange: Double {
        let value = UserDefaults.standard.object(forKey: "alcance") as? Double ?? 5
        return value >= 5 ? 100 : value
    }
    static var quality: Quality {
        Quality(rawValue: UserDefaults.standard.string(forKey: "qualidade") ?? "") ?? .fullHD
    }
    /// 0 = o da qualidade escolhida.
    static var spacingMM: Int {
        let chosen = UserDefaults.standard.integer(forKey: "espacamentoFixo")
        return chosen > 0 ? chosen : quality.spacingMM
    }
    static var smooth: Bool { UserDefaults.standard.object(forKey: "suavizar") as? Bool ?? true }
    static var color: Bool { UserDefaults.standard.object(forKey: "cor") as? Bool ?? true }
    static var clean: Bool { UserDefaults.standard.object(forKey: "limpar") as? Bool ?? true }

    static func length(_ meters: Float, unit: String) -> String {
        switch unit {
        case "mm": return String(format: "%.0f mm", meters * 1000)
        case "pol": return String(format: "%.2f pol", meters / 0.0254)
        default: return String(format: "%.3f m", meters)
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("unidade") private var unit = "mm"
    @AppStorage("cor") private var color = true
    @AppStorage("limpar") private var clean = true
    @AppStorage("confianca") private var confidence = 1
    @AppStorage("alcance") private var range = 5.0
    @AppStorage("espacamentoFixo") private var spacing = 0
    @AppStorage("qualidade") private var quality = Quality.fullHD
    @AppStorage("suavizar") private var smooth = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Medição") {
                    Picker("Unidade", selection: $unit) {
                        Text("mm").tag("mm")
                        Text("m").tag("m")
                        Text("pol").tag("pol")
                    }
                    .pickerStyle(.segmented)
                }
                Section("Captura (Ambiente e Nuvem)") {
                    Picker("Qualidade", selection: $quality) {
                        ForEach(Quality.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Capturar cor", isOn: $color)
                    Toggle("Remover pedaços soltos", isOn: $clean)
                    RangeSlider(range: $range)
                }
                Section("Nuvem de pontos") {
                    Picker("Confiança mínima", selection: $confidence) {
                        Text("Baixa").tag(0)
                        Text("Média").tag(1)
                        Text("Alta").tag(2)
                    }
                    Toggle("Reduzir ruído", isOn: $smooth)
                    Picker("Espaçamento", selection: $spacing) {
                        Text("Pela qualidade").tag(0)
                        Text("3 mm").tag(3)
                        Text("5 mm").tag(5)
                        Text("10 mm").tag(10)
                        Text("20 mm").tag(20)
                    }
                }
            }
            .navigationTitle("Ajustes")
            .toolbar { Button("OK") { dismiss() } }
        }
    }
}

/// Distância máxima captada. No fim da escala, vale tudo o que o sensor enxergar.
struct RangeSlider: View {
    @Binding var range: Double

    var body: some View {
        HStack {
            Text(range >= 5 ? "Alcance: máximo" : "Alcance: " + String(format: "%.1f m", range))
                .monospacedDigit()
                .frame(width: 140, alignment: .leading)
            Slider(value: $range, in: 0.5...5, step: 0.1)
        }
    }
}
