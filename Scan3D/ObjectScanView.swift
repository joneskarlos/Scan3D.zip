import SwiftUI
import RealityKit

/// Captura guiada de objetos (Object Capture) e reconstrução no próprio iPhone.
struct ObjectScanView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var session: ObjectCaptureSession?
    @State private var folder: URL?
    @State private var progress: Double?
    @State private var errorText: String?
    @State private var work: Task<Void, Never>?
    @State private var finished = false

    var body: some View {
        ZStack {
            if let session {
                ObjectCaptureView(session: session).ignoresSafeArea()
            }
            VStack {
                if let errorText {
                    Text(errorText)
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                Spacer()
                if let progress {
                    ProgressView("Gerando modelo 3D… mantenha o app aberto", value: progress)
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    Spacer()
                }
                controls
                Button("Cancelar") { cancel() }.buttonStyle(.bordered)
            }
            .padding()
        }
        .onAppear(perform: start)
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: session?.state) { _, state in handle(state) }
    }

    @ViewBuilder private var controls: some View {
        if let session {
            switch session.state {
            case .ready:
                Button("Detectar objeto") { _ = session.startDetecting() }
                    .buttonStyle(.borderedProminent)
            case .detecting:
                Button("Iniciar captura") { session.startCapturing() }
                    .buttonStyle(.borderedProminent)
            case .capturing:
                Text("\(session.numberOfShotsTaken) fotos. Dê a volta completa no objeto.")
                    .padding(8)
                    .background(.ultraThinMaterial, in: Capsule())
                Button("Concluir") { session.finish() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.numberOfShotsTaken < 20)
            default:
                EmptyView()
            }
        }
    }

    private func start() {
        guard ObjectCaptureSession.isSupported else {
            errorText = "Este aparelho não suporta Object Capture."
            return
        }
        do {
            let scan = try ScanStore.newFolder(prefix: "Objeto")
            let images = scan.appendingPathComponent("fotos", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            folder = scan
            let capture = ObjectCaptureSession()
            capture.start(imagesDirectory: images)
            session = capture
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func handle(_ state: ObjectCaptureSession.CaptureState?) {
        switch state {
        case .completed:
            session = nil   // libera a câmera antes de reconstruir
            work = Task { await reconstruct() }
        case .failed(let error):
            session = nil
            errorText = error.localizedDescription
        default:
            break
        }
    }

    private func reconstruct() async {
        guard let folder else { return }
        progress = 0
        do {
            let photogrammetry = try PhotogrammetrySession(
                input: folder.appendingPathComponent("fotos", isDirectory: true))
            let output = folder.appendingPathComponent("modelo.usdz")
            try photogrammetry.process(requests: [.modelFile(url: output)])
            for try await event in photogrammetry.outputs {
                switch event {
                case .requestProgress(_, fractionComplete: let fraction):
                    progress = fraction
                case .requestError(_, let error):
                    throw error
                case .processingComplete:
                    saveDetails(folder)
                    finished = true
                    dismiss()
                    return
                case .processingCancelled:
                    return
                default:
                    break
                }
            }
        } catch {
            progress = nil
            errorText = "Falha na reconstrução: \(error.localizedDescription)"
        }
    }

    /// Miniatura e número de fotos para a lista.
    private func saveDetails(_ scan: URL) {
        let images = scan.appendingPathComponent("fotos", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: images, includingPropertiesForKeys: nil)) ?? []
        let photos = files.filter { ["heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let first = photos.first, let image = UIImage(contentsOfFile: first.path) {
            ScanStore.saveThumbnail(image, in: scan)
        }
        var info = ScanStore.info(scan)
        info.images = photos.count
        if let mesh = MeshData(sceneAt: scan.appendingPathComponent("modelo.usdz")) {
            info.vertices = mesh.vertices.count
            info.faces = mesh.faces.count
        }
        ScanStore.save(info, in: scan)
    }

    private func cancel() {
        work?.cancel()
        session?.cancel()
        session = nil
        if let folder, !finished { ScanStore.delete(folder) }
        dismiss()
    }
}
