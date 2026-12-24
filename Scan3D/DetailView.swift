import SwiftUI
import SceneKit

struct DetailView: View {
    let folder: URL
    @AppStorage("unidade") private var unit = "mm"
    @State private var model: ViewerModel?
    @State private var loading = true
    @State private var measuring = false
    @State private var points: [SIMD3<Float>] = []
    @State private var files: [URL] = []
    @State private var converting = false
    @State private var continuing = false
    @State private var marking = false
    @State private var marks: [String: SIMD3<Float>] = [:]
    @State private var number = 1

    init(folder: URL) {
        self.folder = folder
    }

    private var distance: String? {
        guard points.count == 2 else { return nil }
        return Prefs.length(simd_distance(points[0], points[1]), unit: unit)
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                if let model {
                    ModelView(model: model, measuring: measuring, points: $points,
                              labels: marks, onMark: marking ? { (p: SIMD3<Float>) in mark(p) } : nil)
                } else if loading {
                    ProgressView("Abrindo…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Sem visualização", systemImage: "cube.transparent")
                }
                overlay
            }
            if marking {
                markingBar
            } else {
                actions
            }
        }
        .navigationTitle(ScanStore.title(folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model != nil && canJoin {
                Button(marking ? "Pronto" : "Marcar") {
                    marking.toggle()
                    measuring = false
                    points = []
                }
            }
            if ScanStore.hasMap(folder) && !marking {
                Button("Continuar") { continuing = true }
            }
        }
        .fullScreenCover(isPresented: $continuing) {
            MeshScanView(pointMode: ScanStore.kind(folder) == "Nuvem", previous: folder)
        }
        .task { await load() }
    }

    private var canJoin: Bool { ["Ambiente", "Nuvem"].contains(ScanStore.kind(folder)) }

    /// Pontos de ligação: o mesmo lugar físico recebe o mesmo número em cada parte.
    private var markingBar: some View {
        HStack {
            Stepper("Ponto P\(number)", value: $number, in: 1...30).font(.headline)
            Button("Apagar P\(number)", role: .destructive) {
                marks["P\(number)"] = nil
                saveMarks()
            }
            .buttonStyle(.bordered)
            .disabled(marks["P\(number)"] == nil)
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func mark(_ point: SIMD3<Float>) {
        marks["P\(number)"] = point
        saveMarks()
        if number < 30 { number += 1 }
    }

    private func saveMarks() {
        var info = ScanStore.info(folder)
        var all = info.targetPoints.filter { !ScanInfo.isManual($0.key) }
        all.merge(marks) { _, new in new }
        info.set(targets: all)
        ScanStore.save(info, in: folder)
    }

    private var actions: some View {
            HStack {
                Button(measuring ? "Parar medição" : "Medir") {
                    measuring.toggle()
                    points = []
                }
                .buttonStyle(.borderedProminent)
                .tint(measuring ? .orange : .accentColor)
                .disabled(model == nil)

                Menu("Compartilhar") {
                    ForEach(files, id: \.self) { file in
                        ShareLink(item: file) { Text(file.lastPathComponent) }
                    }
                }
                .buttonStyle(.bordered)

                Menu(converting ? "Gerando…" : "Converter") {
                    if ScanStore.kind(folder) != "Nuvem" {
                        Button("DXF (mm)") { convert("dxf") }
                        Button("STL (mm)") { convert("stl") }
                        Button("OBJ (m)") { convert("obj") }
                    }
                    Button("XYZ para ReCap (m)") { convert("recap") }
                }
                .buttonStyle(.bordered)
                .disabled(converting)
            }
            .padding(.bottom, 8)
    }

    @ViewBuilder private var overlay: some View {
        VStack(spacing: 6) {
            if let model {
                Text(model.summary).font(.caption.monospaced()).foregroundStyle(.white.opacity(0.7))
            }
            if marking {
                Text("Toque no lugar do ponto P\(number)")
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
            }
            if let distance {
                Text(distance)
                    .font(.title2.bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
            } else if measuring {
                Text(points.isEmpty ? "Toque no primeiro ponto" : "Toque no segundo ponto")
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .padding(.top, 8)
        .allowsHitTesting(false)
    }

    private func load() async {
        files = ScanStore.models(in: folder)
        marks = ScanStore.info(folder).targetPoints.filter { ScanInfo.isManual($0.key) }
        number = (1...30).first { marks["P\($0)"] == nil } ?? 1
        let target = folder
        let loaded = await Task.detached { ViewerModel(folder: target) }.value
        model = loaded
        loading = false
    }

    private func convert(_ format: String) {
        converting = true
        let target = folder
        Task.detached {
            Converter.convert(target, to: format)
            let updated = ScanStore.models(in: target)
            await MainActor.run {
                files = updated
                converting = false
            }
        }
    }
}

enum Converter {
    static func convert(_ folder: URL, to format: String) {
        let files = ScanStore.models(in: folder)
        var mesh = MeshData(plyAt: folder.appendingPathComponent("modelo.ply"))
            ?? MeshData(plyAt: folder.appendingPathComponent("nuvem.ply"))
        if mesh == nil, let source = files.first(where: { $0.pathExtension.lowercased() == "usdz" })
            ?? files.first(where: { $0.pathExtension.lowercased() == "obj" }) {
            mesh = MeshData(sceneAt: source)
        }
        guard let mesh else { return }
        let name: String
        let data: Data
        switch format {
        case "dxf": name = "modelo_mm.dxf"; data = mesh.dxf()
        case "recap": name = "nuvem_recap_m.xyz"; data = mesh.xyz(meters: true)
        case "stl": name = "modelo_mm.stl"; data = mesh.stl()
        default: name = "modelo.obj"; data = mesh.obj()
        }
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
