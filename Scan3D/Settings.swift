import SwiftUI

/// Preferências salvas no aparelho.
enum Prefs {
    static var minConfidence: Int { UserDefaults.standard.object(forKey: "confianca") as? Int ?? 1 }
    static var maxRange: Double { UserDefaults.standard.object(forKey: "alcance") as? Double ?? 5 }
    static var spacingMM: Int { UserDefaults.standard.object(forKey: "espacamento") as? Int ?? 10 }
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
    @AppStorage("espacamento") private var spacing = 10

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
                Section("Captura") {
                    Toggle("Capturar cor", isOn: $color)
                    Toggle("Remover pedaços soltos", isOn: $clean)
                    Stepper("Alcance máximo: \(Int(range)) m", value: $range, in: 1...5, step: 1)
                }
                Section("Nuvem de pontos") {
                    Picker("Confiança mínima", selection: $confidence) {
                        Text("Baixa").tag(0)
                        Text("Média").tag(1)
                        Text("Alta").tag(2)
                    }
                    Picker("Espaçamento", selection: $spacing) {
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
