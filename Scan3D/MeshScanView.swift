import SwiftUI
import RealityKit
import ARKit

/// Escaneamento com LiDAR: malha do ambiente ou nuvem de pontos.
/// Com "previous", reconhece o local do escaneamento anterior e segue nas mesmas coordenadas.
struct MeshScanView: View {
    let pointMode: Bool
    let previous: URL?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = CaptureRecorder()
    @State private var arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @State private var saving = false
    @State private var message: String?
    @State private var coverage = CoverageView()
    @State private var showCoverage = true
    @State private var started = false     // depois da primeira gravação a qualidade não muda
    @AppStorage("alcance") private var range = 5.0
    @AppStorage("qualidade") private var quality = Quality.fullHD
    @State private var linked = false      // usando o mapa do escaneamento anterior

    init(pointMode: Bool, previous: URL? = nil) {
        self.pointMode = pointMode
        self.previous = previous
    }

    private var supported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }
    private var searching: Bool { linked && !recorder.located }

    private var hint: String {
        if let message { return message }
        if searching { return "Aponte para um trecho já escaneado" }
        if let warning = recorder.warning { return warning }
        if !started { return "Ajuste o alcance e toque no botão vermelho" }
        if !recorder.recording { return "Pausado. Toque no botão para seguir gravando" }
        if pointMode { return "Gravando: \(recorder.count) pontos. Mova devagar." }
        return "Gravando: \(recorder.count) fotos. Mova devagar."
    }

    var body: some View {
        ZStack {
            if supported {
                ARContainer(arView: arView).ignoresSafeArea()
            } else {
                ContentUnavailableView("Este aparelho não tem LiDAR", systemImage: "exclamationmark.triangle")
            }
            if supported && !searching { aim }
            VStack(spacing: 8) {
                Text(hint)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                if searching {
                    searchHelp
                } else if supported {
                    connection
                }
                Spacer()
                if supported && !searching { controls }
                HStack {
                    Button("Cancelar") { dismiss() }
                        .buttonStyle(.bordered)
                        .disabled(saving)
                    Spacer()
                    trigger
                    Spacer()
                    Button(saving ? "Processando…" : "Salvar") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(saving || !started || searching)
                }
            }
            .padding()
        }
        .onAppear(perform: begin)
        .onDisappear {
            coverage.stop()
            arView.session.pause()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var reachable: Bool {
        guard let d = recorder.centerDistance else { return false }
        return range >= 5 || Double(d) <= range
    }

    /// Mira: distância do que está no centro; verde quando entra no alcance escolhido.
    private var aim: some View {
        VStack(spacing: 4) {
            Image(systemName: "plus").font(.title2)
            Text(recorder.centerDistance.map { String(format: "%.2f m", $0) } ?? "sem leitura")
                .font(.caption.monospacedDigit().bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.black.opacity(0.5), in: Capsule())
        }
        .foregroundStyle(reachable ? Color.green : Color.red)
        .allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack {
                RangeSlider(range: $range)
                Button {
                    showCoverage.toggle()
                    coverage.visible = showCoverage
                } label: {
                    Image(systemName: showCoverage ? "eye" : "eye.slash")
                }
                .accessibilityLabel("Mostrar o que já foi gravado")
            }
            Picker("Qualidade", selection: $quality) {
                ForEach(Quality.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(started)
        }
        .font(.callout)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .disabled(saving)
    }

    /// Gatilho: grava e pausa.
    private var trigger: some View {
        Button {
            message = nil
            if !started {
                recorder.prepare(pointMode: pointMode)
                started = true
            }
            recorder.setRecording(!recorder.recording)
        } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 68, height: 68)
                if recorder.recording {
                    RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                } else {
                    Circle().fill(.red).frame(width: 56, height: 56)
                }
            }
        }
        .accessibilityLabel(recorder.recording ? "Pausar" : "Gravar")
        .disabled(saving || !supported || searching)
    }

    /// Mostra o que já dá para usar na emenda com a próxima parte.
    private var connection: some View {
        VStack(spacing: 4) {
            Label(recorder.mapReady ? "Pronto para continuar depois" : "Memorizando o local…",
                  systemImage: recorder.mapReady ? "checkmark.circle.fill" : "map")
            if !recorder.targetCounts.isEmpty {
                HStack(spacing: 6) {
                    Text("Alvos:")
                    ForEach(recorder.targetCounts.keys.sorted(), id: \.self) { name in
                        let done = (recorder.targetCounts[name] ?? 0) >= CaptureRecorder.enoughReadings
                        Text(name)
                            .bold()
                            .frame(minWidth: 24, minHeight: 24)
                            .background(done ? Color.green : Color.orange, in: Circle())
                    }
                }
            }
        }
        .font(.caption)
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var searchHelp: some View {
        if let previous, let image = UIImage(contentsOfFile: ScanStore.lastViewFile(previous).path) {
            VStack(spacing: 4) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Text("Última vista da parte anterior").font(.caption)
            }
            .padding(8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
        Button("Não reconheceu? Ligar por pontos depois") {
            recorder.reset()
            coverage.reset()
            started = false
            run(map: nil)
        }
        .font(.callout)
        .buttonStyle(.borderedProminent)
        .tint(.orange)
    }

    private func begin() {
        guard supported else { return }
        coverage.start(arView, recorder)
        arView.session.delegateQueue = recorder.queue
        arView.session.delegate = recorder
        UIApplication.shared.isIdleTimerDisabled = true
        var map: ARWorldMap?
        if let previous, let data = try? Data(contentsOf: ScanStore.mapFile(previous)) {
            map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data)
        }
        run(map: map)
    }

    private func run(map: ARWorldMap?) {
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.sceneReconstruction = .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        config.initialWorldMap = map
        linked = map != nil
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction])
    }

    private func save() {
        guard let frame = arView.session.currentFrame else { return }
        let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
        if (!pointMode && anchors.isEmpty) || recorder.count == 0 {
            message = "Ainda não há dados. Continue escaneando."
            return
        }
        saving = true
        recorder.setRecording(false)
        let lastView = Keyframe(frame: frame, photoWidth: 960)?.image
        // O mapa precisa ser pedido com a sessão ainda ligada.
        arView.session.getCurrentWorldMap { map, _ in
            var data: Data?
            if let map {
                map.anchors = []   // a malha já vai nos arquivos do escaneamento
                data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
            }
            let mapData = data
            DispatchQueue.main.async { finish(anchors: anchors, map: mapData, lastView: lastView) }
        }
    }

    private func finish(anchors: [ARMeshAnchor], map: Data?, lastView: UIImage?) {
        arView.session.pause()
        let recorder = self.recorder
        let points = pointMode
        let origin = linked ? previous : nil
        Task.detached(priority: .userInitiated) {
            do {
                try ScanSaver.save(anchors: anchors, recorder: recorder, pointMode: points,
                                   map: map, lastView: lastView, previous: origin)
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run {
                    message = "Não salvou: \(error.localizedDescription)"
                    saving = false
                    // Volta a acompanhar a posição, para continuar de onde estava.
                    if let config = arView.session.configuration { arView.session.run(config) }
                }
            }
        }
    }
}

enum ScanSaver {
    static func save(anchors: [ARMeshAnchor], recorder: CaptureRecorder, pointMode: Bool,
                     map: Data?, lastView: UIImage?, previous: URL?) throws {
        let result = recorder.result()
        let quality = Prefs.quality
        var mesh: MeshData
        if pointMode {
            mesh = result.cloud
            if Prefs.smooth { mesh = mesh.denoised(spacing: Float(Prefs.spacingMM) / 1000) }
        } else {
            mesh = MeshData(anchors: anchors)
            mesh.weld(removePiecesUnder: 0)
            mesh.keep(seenBy: result.sights)
            mesh.weld(removePiecesUnder: Prefs.clean ? 200 : 0)
        }
        if mesh.vertices.isEmpty {
            throw JoinError(text: "nada ficou dentro do alcance. Aumente o alcance ou chegue mais perto.")
        }
        let folder = try ScanStore.newFolder(prefix: pointMode ? "Nuvem" : "Ambiente")
        if !pointMode {
            if Prefs.color {
                // Os arquivos para CAD ficam leves; a versão detalhada é só para ver as cores.
                var visual = mesh.subdivided(maxFaces: quality.colorFaces, edge: quality.colorEdge)
                CaptureRecorder.colorize(&visual, with: result.frames)
                mesh.colors = Array(visual.colors.prefix(mesh.vertices.count))
                mesh.quality = Array(visual.quality.prefix(mesh.vertices.count))
                try visual.ply().write(to: ScanStore.visualFile(folder), options: .atomic)
            }
        }
        try write(mesh, in: folder, pointMode: pointMode)
        ScanStore.save(quality: mesh.quality, in: folder)
        if !result.frames.isEmpty, let image = result.frames[result.frames.count / 2].image {
            ScanStore.saveThumbnail(image, in: folder)
        }
        if let map { try? map.write(to: ScanStore.mapFile(folder), options: .atomic) }
        if let data = lastView?.jpegData(compressionQuality: 0.8) {
            try? data.write(to: ScanStore.lastViewFile(folder))
        }

        var info = ScanInfo()
        info.vertices = mesh.vertices.count
        info.faces = mesh.faces.count
        info.images = result.photos
        info.set(targets: recorder.targets())
        info.group = folder.lastPathComponent
        if let previous, let group = ScanStore.info(previous).group {
            info.group = group
            let family = ScanStore.scans().filter {
                let other = ScanStore.info($0)
                return other.group == group && other.parts == nil
            }
            let first = family.first { $0.lastPathComponent == group } ?? previous
            info.name = "\(ScanStore.title(first)) · parte \(family.count + 1)"
        }
        ScanStore.save(info, in: folder)
    }

    static func write(_ mesh: MeshData, in folder: URL, pointMode: Bool) throws {
        if pointMode {
            try mesh.ply().write(to: folder.appendingPathComponent("nuvem.ply"), options: .atomic)
            try mesh.xyz().write(to: folder.appendingPathComponent("nuvem_mm.xyz"), options: .atomic)
        } else {
            try mesh.ply().write(to: folder.appendingPathComponent("modelo.ply"), options: .atomic)
            try mesh.obj().write(to: folder.appendingPathComponent("modelo.obj"), options: .atomic)
            try mesh.stl().write(to: folder.appendingPathComponent("modelo_mm.stl"), options: .atomic)
        }
    }
}

struct ARContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}
