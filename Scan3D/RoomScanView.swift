import SwiftUI
import RoomPlan

/// Planta do ambiente (paredes, portas, janelas e móveis) com o RoomPlan da Apple.
struct RoomScanView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var controller = RoomController()
    @State private var status = "Aponte para as paredes e ande pelo ambiente"
    @State private var processing = false

    var body: some View {
        ZStack {
            if RoomCaptureSession.isSupported {
                RoomContainer(controller: controller).ignoresSafeArea()
            } else {
                ContentUnavailableView("RoomPlan não disponível", systemImage: "exclamationmark.triangle")
            }
            VStack {
                Text(status)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                HStack {
                    Button("Fechar") {
                        controller.onFinish = nil
                        controller.stop()
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button("Concluir") {
                        processing = true
                        status = "Processando a planta…"
                        controller.stop()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(processing || !RoomCaptureSession.isSupported)
                }
            }
            .padding()
        }
        .onAppear {
            controller.onFinish = { error in
                if let error {
                    status = "Erro: \(error)"
                } else {
                    status = "Planta salva. Toque em Fechar."
                }
            }
        }
    }
}

final class RoomController: UIViewController, RoomCaptureViewDelegate {
    var onFinish: ((String?) -> Void)?
    private var captureView: RoomCaptureView?

    override func viewDidLoad() {
        super.viewDidLoad()
        let capture = RoomCaptureView(frame: view.bounds)
        capture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        capture.delegate = self
        view.addSubview(capture)
        captureView = capture
        if RoomCaptureSession.isSupported {
            capture.captureSession.run(configuration: RoomCaptureSession.Configuration())
        }
    }

    func stop() { captureView?.captureSession.stop() }

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        onFinish != nil
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        guard let finish = onFinish else { return }
        do {
            let folder = try ScanStore.newFolder(prefix: "Planta")
            try processedResult.export(to: folder.appendingPathComponent("planta.usdz"))
            finish(error?.localizedDescription)
        } catch {
            finish(error.localizedDescription)
        }
    }
}

struct RoomContainer: UIViewControllerRepresentable {
    let controller: RoomController
    func makeUIViewController(context: Context) -> RoomController { controller }
    func updateUIViewController(_ uiViewController: RoomController, context: Context) {}
}
