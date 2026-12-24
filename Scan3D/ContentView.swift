import SwiftUI
import SceneKit

struct ContentView: View {
    @State private var scans: [URL] = []
    @State private var showMesh = false
    @State private var showObject = false

    var body: some View {
        NavigationStack {
            List {
                Section("Novo escaneamento") {
                    Button { showMesh = true } label: {
                        Label("Ambiente (LiDAR)", systemImage: "house")
                    }
                    Button { showObject = true } label: {
                        Label("Objeto (fotos + LiDAR)", systemImage: "cube")
                    }
                }
                Section("Meus escaneamentos") {
                    if scans.isEmpty {
                        Text("Nenhum ainda").foregroundStyle(.secondary)
                    }
                    ForEach(scans, id: \.self) { folder in
                        NavigationLink(folder.lastPathComponent) { DetailView(folder: folder) }
                    }
                    .onDelete { offsets in
                        offsets.map { scans[$0] }.forEach(ScanStore.delete)
                        reload()
                    }
                }
            }
            .navigationTitle("Scan 3D")
            .onAppear(perform: reload)
            .fullScreenCover(isPresented: $showMesh, onDismiss: reload) { MeshScanView() }
            .fullScreenCover(isPresented: $showObject, onDismiss: reload) { ObjectScanView() }
        }
    }

    private func reload() { scans = ScanStore.scans() }
}

struct DetailView: View {
    let folder: URL
    @State private var scene: SCNScene?

    var body: some View {
        VStack {
            if let scene {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            } else {
                ContentUnavailableView("Sem visualização", systemImage: "cube.transparent")
            }
            ForEach(ScanStore.models(in: folder), id: \.self) { file in
                ShareLink(item: file) {
                    Label("Exportar \(file.pathExtension.uppercased())", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal)
            }
        }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let preview = ScanStore.models(in: folder)
                .first { ["obj", "usdz"].contains($0.pathExtension.lowercased()) }
            scene = preview.flatMap { try? SCNScene(url: $0) }
        }
    }
}
