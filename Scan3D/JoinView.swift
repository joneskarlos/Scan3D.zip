import SwiftUI

/// Escolha das partes e resultado da junção.
struct JoinView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var scans: [URL] = []
    @State private var chosen: [URL] = []
    @AppStorage("repetidos") private var rule = OverlapRule.best
    @AppStorage("folgaRepetidos") private var reach = 0.06
    @State private var working = false
    @State private var report: String?
    @State private var problem: String?

    private var kind: String? { chosen.first.map { ScanStore.kind($0) } }

    var body: some View {
        NavigationStack {
            Group {
                if let report {
                    ScrollView {
                        Text(report)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                } else if working {
                    ProgressView("Juntando as partes…")
                } else {
                    list
                }
            }
            .navigationTitle(report == nil ? "Juntar partes" : "Junção pronta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if report == nil {
                        Button("Juntar") { join() }.disabled(chosen.count < 2 || working)
                    }
                }
            }
            .alert("Não foi possível juntar", isPresented: Binding(
                get: { problem != nil },
                set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
        .interactiveDismissDisabled(working)
        .onAppear {
            scans = ScanStore.scans().filter { ["Ambiente", "Nuvem"].contains(ScanStore.kind($0)) }
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(scans, id: \.self) { folder in
                    Button { toggle(folder) } label: {
                        HStack {
                            if let place = chosen.firstIndex(of: folder) {
                                Image(systemName: "\(place + 1).circle.fill").font(.title2)
                            } else {
                                Image(systemName: "circle").font(.title2).foregroundStyle(.secondary)
                            }
                            ScanRow(folder: folder, revision: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(kind != nil && kind != ScanStore.kind(folder))
                    .opacity(kind != nil && kind != ScanStore.kind(folder) ? 0.35 : 1)
                }
            } header: {
                Text("A primeira escolhida é a referência")
            } footer: {
                Text("Só dá para juntar partes do mesmo tipo: Ambiente com Ambiente, Nuvem com Nuvem.")
            }
            Section {
                Picker("Na área repetida", selection: $rule) {
                    ForEach(OverlapRule.allCases) { Text($0.title).tag($0) }
                }
                if rule != .all {
                    HStack {
                        Text("Até \(Int((reach * 100).rounded())) cm")
                            .monospacedDigit()
                            .frame(width: 90, alignment: .leading)
                        Slider(value: $reach, in: 0.02...0.15, step: 0.01)
                    }
                }
            } footer: {
                Text("Melhor vista: cada face vem da parte que a viu mais de frente e de perto. Pela ordem: vale a que você escolheu primeiro. Os centímetros são o maior afastamento para tratar as duas como a mesma superfície.")
            }
            if let first = chosen.first, relatives(of: first).count > 1 {
                Button("Selecionar todas as partes ligadas") { chosen = relatives(of: first) }
            }
        }
    }

    /// Partes feitas com "Continuar" a partir do mesmo lugar, na ordem em que foram feitas.
    private func relatives(of folder: URL) -> [URL] {
        guard let group = ScanStore.info(folder).group else { return [] }
        return scans.reversed().filter {
            let info = ScanStore.info($0)
            return info.group == group && info.parts == nil && ScanStore.kind($0) == ScanStore.kind(folder)
        }
    }

    private func toggle(_ folder: URL) {
        if let place = chosen.firstIndex(of: folder) {
            chosen.remove(at: place)
        } else {
            chosen.append(folder)
        }
    }

    private func join() {
        working = true
        let folders = chosen
        let option = rule
        let gap = Float(reach)
        Task.detached(priority: .userInitiated) {
            do {
                let text = try Joiner.join(folders, rule: option, reach: gap)
                await MainActor.run {
                    report = text
                    working = false
                }
            } catch {
                let text = error.localizedDescription
                await MainActor.run {
                    problem = text
                    working = false
                }
            }
        }
    }
}
