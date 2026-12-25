import UIKit

struct ScanInfo: Codable {
    var name: String?
    var favorite: Bool = false
    var vertices: Int?
    var faces: Int?
    var images: Int?
    var group: String?               // escaneamentos com o mesmo grupo têm as mesmas coordenadas
    var targets: [String: [Float]]?  // alvos e pontos marcados: nome -> posição em metros
    var parts: Int?                  // preenchido quando é o resultado de uma junção

    var targetPoints: [String: SIMD3<Float>] {
        (targets ?? [:]).compactMapValues { $0.count == 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil }
    }

    /// "P1", "P2"… marcados com o dedo; as letras dos alvos impressos não têm número.
    static func isManual(_ name: String) -> Bool { name.hasPrefix("P") && Int(name.dropFirst()) != nil }

    mutating func set(targets points: [String: SIMD3<Float>]) {
        targets = points.isEmpty ? nil : points.mapValues { [$0.x, $0.y, $0.z] }
    }
}

/// Cada escaneamento é uma pasta dentro de Documentos.
enum ScanStore {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func newFolder(prefix: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let url = root.appendingPathComponent("\(prefix) \(formatter.string(from: Date()))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func scans() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return items
            .filter { $0.hasDirectoryPath && !models(in: $0).isEmpty }
            .sorted { $0.lastPathComponent.suffix(19) > $1.lastPathComponent.suffix(19) }
    }

    static func models(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { ["obj", "stl", "usdz", "ply", "dxf", "xyz", "txt", "pdf"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func delete(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Dados extras (nome, favorito, contagens, miniatura)

    static func info(_ folder: URL) -> ScanInfo {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
              let info = try? JSONDecoder().decode(ScanInfo.self, from: data) else { return ScanInfo() }
        return info
    }

    static func save(_ info: ScanInfo, in folder: URL) {
        if let data = try? JSONEncoder().encode(info) {
            try? data.write(to: folder.appendingPathComponent("info.json"), options: .atomic)
        }
    }

    static func title(_ folder: URL) -> String {
        if let name = info(folder).name, !name.isEmpty { return name }
        return folder.lastPathComponent
    }

    /// Malha dividida em triângulos menores, com cor nítida.
    static func visualFile(_ folder: URL) -> URL { folder.appendingPathComponent("visual_cor.ply") }

    /// Nota de cada vértice (menor é melhor): distância da câmera, pior quando vista de lado.
    private static func qualityFile(_ folder: URL) -> URL { folder.appendingPathComponent("qualidade.dat") }

    static func save(quality: [Float], in folder: URL) {
        if quality.isEmpty { return }
        try? quality.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: qualityFile(folder), options: .atomic)
    }

    static func quality(_ folder: URL, count: Int) -> [Float] {
        guard let data = try? Data(contentsOf: qualityFile(folder)), data.count == count * 4 else { return [] }
        var values = [Float](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }

    /// Mapa do local, usado para continuar o escaneamento depois.
    static func mapFile(_ folder: URL) -> URL { folder.appendingPathComponent("local.mapa") }
    static func hasMap(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: mapFile(folder).path) }

    /// Última vista do escaneamento, para achar o ponto onde continuar.
    static func lastViewFile(_ folder: URL) -> URL { folder.appendingPathComponent("fim.jpg") }

    static func kind(_ folder: URL) -> String {
        String(folder.lastPathComponent.split(separator: " ").first ?? "Scan")
    }

    static func saveThumbnail(_ image: UIImage, in folder: URL) {
        let small = image.preparingThumbnail(of: fit(image.size, 300)) ?? image
        if let data = small.jpegData(compressionQuality: 0.8) {
            try? data.write(to: folder.appendingPathComponent("miniatura.jpg"))
        }
    }

    static func thumbnail(_ folder: URL) -> UIImage? {
        UIImage(contentsOfFile: folder.appendingPathComponent("miniatura.jpg").path)
    }

    private static func fit(_ size: CGSize, _ maximum: CGFloat) -> CGSize {
        let scale = maximum / max(size.width, size.height, 1)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    static func sizeText(_ folder: URL) -> String {
        var total = 0
        if let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let file as URL in walker {
                total += (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
        }
        return ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
    }
}
