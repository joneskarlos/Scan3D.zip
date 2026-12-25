import SwiftUI

enum ScanMode: String, Identifiable, CaseIterable {
    case mesh, points, object, room
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mesh: return "Ambiente"
        case .points: return "Nuvem de pontos"
        case .object: return "Objeto"
        case .room: return "Planta"
        }
    }
    var icon: String {
        switch self {
        case .mesh: return "square.grid.3x3"
        case .points: return "circle.grid.3x3.fill"
        case .object: return "cube"
        case .room: return "square.split.bottomrightquarter"
        }
    }
}

struct ContentView: View {
    @State private var scans: [URL] = []
    @State private var mode: ScanMode?
    @State private var search = ""
    @State private var showSettings = false
    @State private var joining = false
    @State private var renaming: URL?
    @State private var newName = ""
    @State private var revision = 0

    private var visible: [URL] {
        let found = search.isEmpty ? scans : scans.filter {
            ScanStore.title($0).localizedCaseInsensitiveContains(search)
        }
        let favorites = found.filter { ScanStore.info($0).favorite }
        return favorites + found.filter { !ScanStore.info($0).favorite }
    }

    var body: some View {
        NavigationStack {
            List {
                if visible.isEmpty {
                    Text("Nenhum escaneamento. Toque em Escanear.").foregroundStyle(.secondary)
                }
                ForEach(visible, id: \.self) { folder in
                    row(folder)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Scan 3D")
            .searchable(text: $search, prompt: "Buscar")
            .toolbar {
                Button("Juntar") { joining = true }
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
            .safeAreaInset(edge: .bottom) { scanButton }
            .onAppear(perform: reload)
            .fullScreenCover(item: $mode, onDismiss: reload) { selected in
                switch selected {
                case .mesh: MeshScanView(pointMode: false)
                case .points: MeshScanView(pointMode: true)
                case .object: ObjectScanView()
                case .room: RoomScanView()
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $joining, onDismiss: reload) { JoinView() }
            .alert("Nome do escaneamento", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } })) {
                TextField("Nome", text: $newName)
                Button("Salvar") { rename() }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }

    private var scanButton: some View {
        Menu {
            ForEach(ScanMode.allCases) { option in
                Button { mode = option } label: { Label(option.title, systemImage: option.icon) }
            }
        } label: {
            Label("Escanear", systemImage: "viewfinder")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.accentColor, in: Capsule())
                .foregroundStyle(.white)
        }
        .padding()
    }

    private func row(_ folder: URL) -> some View {
        NavigationLink {
            DetailView(folder: folder)
        } label: {
            ScanRow(folder: folder, revision: revision)
        }
        .swipeActions(edge: .trailing) {
            Button("Apagar", role: .destructive) {
                ScanStore.delete(folder)
                reload()
            }
            Button("Renomear") {
                newName = ScanStore.title(folder)
                renaming = folder
            }
            .tint(.blue)
        }
        .swipeActions(edge: .leading) {
            Button("Favorito") {
                var info = ScanStore.info(folder)
                info.favorite.toggle()
                ScanStore.save(info, in: folder)
                reload()
            }
            .tint(.orange)
        }
    }

    private func rename() {
        guard let folder = renaming else { return }
        var info = ScanStore.info(folder)
        info.name = newName
        ScanStore.save(info, in: folder)
        renaming = nil
        reload()
    }

    private func reload() {
        scans = ScanStore.scans()
        revision += 1   // força a lista a reler nome e favorito
    }
}

struct ScanRow: View {
    let folder: URL
    let revision: Int

    var body: some View {
        let info = ScanStore.info(folder)
        HStack(spacing: 12) {
            thumbnail
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(ScanStore.title(folder)).font(.headline).lineLimit(1)
                    if info.favorite {
                        Image(systemName: "star.fill").foregroundStyle(.orange)
                    }
                }
                Text(String(folder.lastPathComponent.suffix(19))).font(.caption).foregroundStyle(.secondary)
                Text(details(info)).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    tag(ScanStore.kind(folder).uppercased())
                    if let parts = info.parts, parts > 1 { tag("\(parts) PARTES") }
                    if let names = info.targets?.keys.sorted(), !names.isEmpty {
                        tag("PONTOS " + names.joined(separator: " "))
                    }
                }
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.bold())
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
    }

    @ViewBuilder private var thumbnail: some View {
        if let image = ScanStore.thumbnail(folder) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: "cube.transparent").font(.largeTitle).foregroundStyle(.secondary)
        }
    }

    private func details(_ info: ScanInfo) -> String {
        var parts = [ScanStore.sizeText(folder)]
        if let v = info.vertices { parts.append("\(v) vértices") }
        if let n = info.images { parts.append("\(n) fotos") }
        return parts.joined(separator: " · ")
    }
}
