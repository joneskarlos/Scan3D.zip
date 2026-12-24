import SwiftUI
import RealityKit
import ARKit

struct MeshScanView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    @State private var saving = false
    @State private var message: String?

    private var supported: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    var body: some View {
        ZStack {
            if supported {
                ARContainer(arView: arView).ignoresSafeArea()
            } else {
                ContentUnavailableView("Este aparelho não tem LiDAR", systemImage: "exclamationmark.triangle")
            }
            VStack {
                Text(message ?? "Mova o celular devagar ao redor do ambiente")
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                HStack {
                    Button("Cancelar") { dismiss() }.buttonStyle(.bordered)
                    Spacer()
                    Button(saving ? "Salvando…" : "Salvar") { save() }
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
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func save() {
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        guard !anchors.isEmpty else {
            message = "Ainda não há malha. Continue escaneando."
            return
        }
        saving = true
        arView.session.pause()
        Task.detached(priority: .userInitiated) {
            do {
                let folder = try ScanStore.newFolder(prefix: "Ambiente")
                try MeshExporter.export(anchors, to: folder)
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run {
                    message = "Erro ao salvar: \(error.localizedDescription)"
                    saving = false
                    start()
                }
            }
        }
    }
}

struct ARContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}
