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
    @AppStorage("areaToque") private var area = 0.10
    @State private var result: SurfaceMeasure?
    @State private var converting = false
    @State private var notice: String?
    @State private var continuing = false
    @State private var tool = Tool.none
    @State private var whole: CutBox?                       // caixa que envolve tudo
    @State private var from = SIMD3<Float>(0, 0, 0)         // recorte, em frações da caixa
    @State private var to = SIMD3<Float>(1, 1, 1)
    @State private var axis = 1
    @State private var level: Float = 0.8                   // posição do corte 2D
    @State private var opposite = false                     // frente e lado vistos por trás
    @State private var turn = 0.0                           // giro extra, em graus
    @State private var straight: Float = 0                  // giro achado pelas faces do modelo
    @State private var request: ViewRequest?
    @State private var edited = false

    private enum Tool { case none, crop, section }
    @State private var marking = false
    @State private var marks: [String: SIMD3<Float>] = [:]
    @State private var number = 1

    init(folder: URL) {
        self.folder = folder
    }

    private func measure() {
        guard points.count == 2, let model else {
            result = nil
            return
        }
        result = SurfaceMeasure(from: points[0], to: points[1], in: model.surface, radius: Float(area))
    }

    private func text(_ meters: Float) -> String { Prefs.length(meters, unit: unit) }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                if let model {
                    ModelView(model: model, measuring: measuring, points: $points,
                              area: measuring ? Float(area) : 0, labels: marks,
                              box: shownBox, view: request, onMark: marking ? { (p: SIMD3<Float>) in mark(p) } : nil)
                } else if loading {
                    ProgressView("Abrindo…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Sem visualização", systemImage: "cube.transparent")
                }
                overlay
            }
            if marking {
                markingBar
            } else if tool == .crop {
                cropBar
            } else if tool == .section {
                sectionBar
            } else {
                if measuring { areaBar }
                tools
                actions
            }
        }
        .onChange(of: points) { measure() }
        .onChange(of: area) { measure() }
        .onChange(of: turn) { fitBox() }
        .navigationTitle(ScanStore.title(folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model != nil && canJoin && tool == .none {
                Button(marking ? "Pronto" : "Marcar") {
                    marking.toggle()
                    measuring = false
                    points = []
                }
            }
            if ScanStore.hasMap(folder) && !marking && tool == .none {
                Button("Continuar") { continuing = true }
            }
        }
        .fullScreenCover(isPresented: $continuing) {
            MeshScanView(pointMode: ScanStore.kind(folder) == "Nuvem", previous: folder)
        }
        .alert("Edição", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
        .task { await load() }
    }

    // MARK: - Vistas, recorte e corte 2D

    private var shownBox: CutBox? {
        guard let whole else { return nil }
        switch tool {
        case .none: return nil
        case .crop: return whole.part(from: from, to: to)
        case .section: return whole.slice(axis: axis, at: position(in: whole))
        }
    }

    private func position(in box: CutBox) -> Float {
        box.low[axis] + (box.high[axis] - box.low[axis]) * level
    }

    private func fitBox() {
        guard let model else { return }
        whole = CutBox(around: model.surface, yaw: straight + Float(turn) * .pi / 180)
    }

    private func look(_ kind: ViewRequest.Kind) {
        if let whole { request = ViewRequest(kind: kind, box: whole) }
    }

    private func open(_ next: Tool) {
        measuring = false
        points = []
        from = SIMD3<Float>(0, 0, 0)
        to = SIMD3<Float>(1, 1, 1)
        tool = next
        look(.isometric)
    }

    private var tools: some View {
        HStack {
            Menu("Vista") {
                Button("Isométrica") { look(.isometric) }
                Button("De cima") { look(.top) }
                Button("De frente") { look(.front) }
                Button("De lado") { look(.side) }
            }
            if canJoin { Button("Recortar") { open(.crop) } }
            Button("Vista 2D") { open(.section) }
        }
        .buttonStyle(.bordered)
        .disabled(whole == nil || converting)
    }

    private var axisPicker: some View {
        Picker("Eixo", selection: $axis) {
            Text(tool == .crop ? "Largura" : "De lado").tag(0)
            Text(tool == .crop ? "Altura" : "Planta").tag(1)
            Text(tool == .crop ? "Fundo" : "De frente").tag(2)
        }
        .pickerStyle(.segmented)
    }

    private var turnSlider: some View {
        HStack {
            Text(String(format: "Girar %.0f°", turn)).font(.caption.monospacedDigit()).frame(width: 80, alignment: .leading)
            Slider(value: $turn, in: -45...45, step: 1)
        }
    }

    private var cropBar: some View {
        VStack(spacing: 6) {
            axisPicker
            HStack {
                Text("Início").font(.caption).frame(width: 80, alignment: .leading)
                Slider(value: Binding(get: { from[axis] }, set: { from[axis] = min($0, to[axis] - 0.01) }), in: 0...1)
            }
            HStack {
                Text("Fim").font(.caption).frame(width: 80, alignment: .leading)
                Slider(value: Binding(get: { to[axis] }, set: { to[axis] = max($0, from[axis] + 0.01) }), in: 0...1)
            }
            turnSlider
            HStack {
                Button("Manter dentro") { crop(keepInside: true) }
                Button("Apagar dentro", role: .destructive) { crop(keepInside: false) }
            }
            .buttonStyle(.bordered)
            HStack {
                Button("Redefinir") { run { ScanEditor.reset($0) } }.disabled(!edited)
                Button(converting ? "Gravando…" : "Pronto") { tool = .none }
            }
            .buttonStyle(.bordered)
        }
        .disabled(converting)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var sectionBar: some View {
        VStack(spacing: 6) {
            axisPicker
            HStack {
                Text(whole.map { text(position(in: $0) - $0.low[axis]) } ?? "")
                    .font(.caption.monospacedDigit())
                    .frame(width: 80, alignment: .leading)
                Slider(value: $level, in: 0...1)
            }
            turnSlider
            if axis != 1 { Toggle("Ver do lado oposto", isOn: $opposite).font(.caption) }
            HStack {
                Button(converting ? "Gerando…" : "Gerar DXF e PDF") { cutSection() }.buttonStyle(.borderedProminent)
                Button("Pronto") { tool = .none }.buttonStyle(.bordered)
            }
        }
        .disabled(converting)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func crop(keepInside: Bool) {
        guard let box = shownBox else { return }
        run { ScanEditor.crop($0, box: box, keepInside: keepInside) }
    }

    /// Faz a edição fora da tela e abre o modelo de novo.
    private func run(_ work: @escaping @Sendable (URL) -> String?) {
        converting = true
        let target = folder
        Task {
            let problem = await Task.detached { work(target) }.value
            if let problem {
                notice = problem
            } else {
                from = SIMD3<Float>(0, 0, 0)
                to = SIMD3<Float>(1, 1, 1)
                await load()
            }
            converting = false
        }
    }

    private func cutSection() {
        guard let whole else { return }
        converting = true
        let target = folder
        let side = axis
        // Do lado oposto é a mesma conta com os eixos girados meia volta.
        let back = opposite && side != 1
        let yaw = whole.yaw + (back ? .pi : 0)
        let place = position(in: whole) * (back ? -1 : 1)
        let label = ["lado", "planta", "frente"][side] + (back ? "_oposto" : "")
        Task {
            let name = await Task.detached {
                ScanEditor.section(target, yaw: yaw, axis: side, position: place, label: label)
            }.value
            files = ScanStore.models(in: target)
            notice = name.map { "Pronto: \($0). Estão em Compartilhar." } ?? "Não há nada para mostrar a partir desse plano."
            converting = false
        }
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

    /// Tamanho da área analisada: pequena para tubo e perfil, grande para chapa e parede.
    private var areaBar: some View {
        HStack {
            Text("Área do toque: \(Int((area * 100).rounded())) cm")
                .font(.callout.monospacedDigit())
                .frame(width: 170, alignment: .leading)
            Slider(value: $area, in: 0.03...0.30, step: 0.01)
        }
        .padding(.horizontal)
    }

    private func card(_ m: SurfaceMeasure) -> some View {
        let title: String
        switch m.kind {
        case .faceToFace: title = "Face a face"
        case .faceToObject: title = "Da face até o ponto mais próximo"
        case .direct: title = "Direta, de um toque ao outro"
        }
        let uneven = m.kind != .direct && (m.high - m.low > max(0.03, m.value * 0.02) || (m.angle ?? 0) > 5)
        return VStack(spacing: 2) {
            Text(title).font(.caption)
            Text(text(m.value)).font(.title2.bold())
            if m.kind == .faceToFace {
                Text("varia de \(text(m.low)) a \(text(m.high))").font(.caption)
            }
            Text("Direta \(text(m.direct)) · Horizontal \(text(m.horizontal)) · Vertical \(text(m.vertical))")
                .font(.caption2)
            if uneven {
                Text("Superfície irregular ou torta: confira com a trena")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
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
                        Button("OBJ para Navisworks (cm)") { convert("navis") }
                    }
                    Button("XYZ para ReCap (m)") { convert("recap") }
                    if canJoin {
                        Button("Nivelar piso (cria cópia)") { levelFloor() }
                    }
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
            if let result {
                card(result)
            } else if measuring {
                Text(points.isEmpty ? "Toque no primeiro objeto" : "Toque no segundo objeto")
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
        edited = ScanEditor.isEdited(folder)
        if let loaded {
            if whole == nil {
                straight = await Task.detached { CutBox.mainYaw(loaded.surface) }.value
            }
            fitBox()
        }
    }

    private func levelFloor() {
        converting = true
        let target = folder
        Task.detached {
            let text = FloorCopy.make(from: target)
            await MainActor.run {
                notice = text
                converting = false
            }
        }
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
    static func source(_ folder: URL) -> MeshData? {
        let files = ScanStore.models(in: folder)
        var mesh = MeshData(plyAt: folder.appendingPathComponent("modelo.ply"))
            ?? MeshData(plyAt: folder.appendingPathComponent("nuvem.ply"))
        if mesh == nil, let source = files.first(where: { $0.pathExtension.lowercased() == "usdz" })
            ?? files.first(where: { $0.pathExtension.lowercased() == "obj" }) {
            mesh = MeshData(sceneAt: source)
        }
        return mesh
    }

    static func convert(_ folder: URL, to format: String) {
        guard let mesh = source(folder) else { return }
        let name: String
        let data: Data
        switch format {
        case "dxf": name = "modelo_mm.dxf"; data = mesh.dxf()
        case "recap": name = "nuvem_recap_m.xyz"; data = mesh.xyz(meters: true)
        case "navis": name = "modelo_navisworks_cm.obj"; data = mesh.obj(navisworks: true)
        case "stl": name = "modelo_mm.stl"; data = mesh.stl()
        default: name = "modelo.obj"; data = mesh.obj()
        }
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
