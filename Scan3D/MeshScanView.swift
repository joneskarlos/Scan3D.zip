import SwiftUI
import RealityKit
import ARKit

/// Escaneamento com LiDAR: malha do ambiente ou nuvem de pontos.
struct MeshScanView: View {
    let pointMode: Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = CaptureRecorder()
    @State private var arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @State private var saving = false
    @State private var message: String?

    init(pointMode: Bool) {
        self.pointMode = pointMode
    }

    private var supported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    private var hint: String {
        if let message { return message }
        if pointMode { return "\(recorder.count) pontos. Mova devagar." }
        return "Mova o celular devagar. Fotos: \(recorder.count)"
    }

    var body: some View {
        ZStack {
            if supported {
                ARContainer(arView: arView).ignoresSafeArea()
            } else {
                ContentUnavailableView("Este aparelho não tem LiDAR", systemImage: "exclamationmark.triangle")
            }
            VStack {
                Text(hint)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                HStack {
                    Button("Cancelar") { dismiss() }.buttonStyle(.bordered)
                    Spacer()
                    Button(saving ? "Processando…" : "Salvar") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(saving || !supported)
                }
            }
            .padding()
        }
        .onAppear(perform: start)
        .onDisappear {
            arView.session.pause()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func start() {
        guard supported else { return }
        recorder.pointMode = pointMode
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.session.delegateQueue = recorder.queue
        arView.session.delegate = recorder
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func save() {
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        if (!pointMode && anchors.isEmpty) || (pointMode && recorder.count == 0) {
            message = "Ainda não há dados. Continue escaneando."
            return
        }
        saving = true
        arView.session.pause()
        let recorder = self.recorder
        let points = pointMode
        Task.detached(priority: .userInitiated) {
            do {
                try ScanSaver.save(anchors: anchors, recorder: recorder, pointMode: points)
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run {
                    message = "Erro ao salvar: \(error.localizedDescription)"
                    saving = false
                }
            }
        }
    }
}

enum ScanSaver {
    static func save(anchors: [ARMeshAnchor], recorder: CaptureRecorder, pointMode: Bool) throws {
        let result = recorder.result()
        let folder = try ScanStore.newFolder(prefix: pointMode ? "Nuvem" : "Ambiente")
        var mesh: MeshData
        if pointMode {
            mesh = result.cloud
            try mesh.ply().write(to: folder.appendingPathComponent("nuvem.ply"), options: .atomic)
            try mesh.xyz().write(to: folder.appendingPathComponent("nuvem_mm.xyz"), options: .atomic)
        } else {
            mesh = MeshData(anchors: anchors)
            mesh.weld(removePiecesUnder: Prefs.clean ? 200 : 0)
            if Prefs.color { CaptureRecorder.colorize(&mesh, with: result.frames) }
            try mesh.ply().write(to: folder.appendingPathComponent("modelo.ply"), options: .atomic)
            try mesh.obj().write(to: folder.appendingPathComponent("modelo.obj"), options: .atomic)
            try mesh.stl().write(to: folder.appendingPathComponent("modelo_mm.stl"), options: .atomic)
        }
        if !result.frames.isEmpty, let image = result.frames[result.frames.count / 2].image {
            ScanStore.saveThumbnail(image, in: folder)
        }
        var info = ScanInfo()
        info.vertices = mesh.vertices.count
        info.faces = mesh.faces.count
        info.images = result.photos
        ScanStore.save(info, in: folder)
    }
}

struct ARContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}
