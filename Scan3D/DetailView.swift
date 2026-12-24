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
                    ModelView(model: model, measuring: measuring, points: $points)
                } else if loading {
                    ProgressView("Abrindo…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Sem visualização", systemImage: "cube.transparent")
                }
                overlay
            }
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
                    Button("DXF (mm)") { convert("dxf") }
                    Button("STL (mm)") { convert("stl") }
                    Button("OBJ (m)") { convert("obj") }
                }
                .buttonStyle(.bordered)
                .disabled(converting || ScanStore.kind(folder) == "Nuvem")
            }
            .padding(.bottom, 8)
        }
        .navigationTitle(ScanStore.title(folder))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    @ViewBuilder private var overlay: some View {
        VStack(spacing: 6) {
            if let model {
                Text(model.summary).font(.caption.monospaced()).foregroundStyle(.secondary)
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
        if mesh == nil, let source = files.first(where: { $0.pathExtension.lowercased() == "usdz" })
            ?? files.first(where: { $0.pathExtension.lowercased() == "obj" }) {
            mesh = MeshData(sceneAt: source)
        }
        guard let mesh else { return }
        let name: String
        let data: Data
        switch format {
        case "dxf": name = "modelo_mm.dxf"; data = mesh.dxf()
        case "stl": name = "modelo_mm.stl"; data = mesh.stl()
        default: name = "modelo.obj"; data = mesh.obj()
        }
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
