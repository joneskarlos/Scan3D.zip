import Foundation

/// Edições gravadas no próprio escaneamento. O original fica guardado até "Redefinir".
enum ScanEditor {
    private static let sources = ["modelo.ply", "nuvem.ply", "visual_cor.ply", "qualidade.dat"]
    private static let derived = ["modelo_mm.dxf": "dxf", "modelo_navisworks_cm.obj": "navis", "nuvem_recap_m.xyz": "recap"]
    private static func backup(_ folder: URL) -> URL { folder.appendingPathComponent("original", isDirectory: true) }

    static func isEdited(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: backup(folder).path)
    }

    /// Devolve uma mensagem de erro, ou nil quando deu certo.
    static func crop(_ folder: URL, box: CutBox, keepInside: Bool) -> String? {
        let pointMode = ScanStore.kind(folder) == "Nuvem"
        guard var mesh = MeshData(plyAt: folder.appendingPathComponent(pointMode ? "nuvem.ply" : "modelo.ply"))
        else { return "Não consegui ler o escaneamento." }
        mesh.quality = ScanStore.quality(folder, count: mesh.vertices.count)
        let result = mesh.cropped(by: box, keepInside: keepInside)
        if result.vertices.isEmpty || (!pointMode && result.faces.isEmpty) {
            return "Isso apagaria tudo. Ajuste a caixa."
        }
        do {
            try saveOriginal(folder)
            if let visual = MeshData(plyAt: ScanStore.visualFile(folder)) {
                try visual.cropped(by: box, keepInside: keepInside).ply()
                    .write(to: ScanStore.visualFile(folder), options: .atomic)
            }
            try store(result, in: folder, pointMode: pointMode)
            return nil
        } catch {
            return "Não salvou: \(error.localizedDescription)"
        }
    }

    static func reset(_ folder: URL) -> String? {
        let manager = FileManager.default
        let saved = backup(folder)
        let pointMode = ScanStore.kind(folder) == "Nuvem"
        guard var mesh = MeshData(plyAt: saved.appendingPathComponent(pointMode ? "nuvem.ply" : "modelo.ply"))
        else { return "Não encontrei o original." }
        do {
            for name in sources {
                let copy = saved.appendingPathComponent(name)
                guard manager.fileExists(atPath: copy.path) else { continue }
                try Data(contentsOf: copy).write(to: folder.appendingPathComponent(name), options: .atomic)
            }
            mesh.quality = ScanStore.quality(folder, count: mesh.vertices.count)
            try store(mesh, in: folder, pointMode: pointMode)
            try manager.removeItem(at: saved)
            return nil
        } catch {
            return "Não consegui redefinir: \(error.localizedDescription)"
        }
    }

    private static func saveOriginal(_ folder: URL) throws {
        if isEdited(folder) { return }
        let manager = FileManager.default
        // Monta em uma pasta provisória: a cópia só vale depois de completa.
        let draft = folder.appendingPathComponent("original.tmp", isDirectory: true)
        try? manager.removeItem(at: draft)
        try manager.createDirectory(at: draft, withIntermediateDirectories: true)
        for name in sources {
            let file = folder.appendingPathComponent(name)
            if manager.fileExists(atPath: file.path) {
                try manager.copyItem(at: file, to: draft.appendingPathComponent(name))
            }
        }
        try manager.moveItem(at: draft, to: backup(folder))
    }

    private static func store(_ mesh: MeshData, in folder: URL, pointMode: Bool) throws {
        try ScanSaver.write(mesh, in: folder, pointMode: pointMode)
        ScanStore.save(quality: mesh.quality, in: folder)
        // Arquivos já convertidos precisam acompanhar a edição.
        for (name, format) in derived
        where FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            Converter.convert(folder, to: format)
        }
        var info = ScanStore.info(folder)
        info.vertices = mesh.vertices.count
        info.faces = mesh.faces.count
        ScanStore.save(info, in: folder)
    }

    /// Grava a vista de projeto em DXF e em PDF. Devolve o nome dos arquivos, ou nil se não há nada atrás do plano.
    static func section(_ folder: URL, yaw: Float, axis: Int, position: Float, label: String) -> String? {
        guard let mesh = Converter.source(folder) else { return nil }
        let visual = MeshData(plyAt: ScanStore.visualFile(folder))
        guard let view = DrawingView(mesh, visual: visual, yaw: yaw, axis: axis, position: position) else { return nil }
        let cut = Section2D(mesh, yaw: yaw, axis: axis, position: position)
        let name = "vista_\(label)"
        do {
            try view.dxf(section: cut).write(to: folder.appendingPathComponent("\(name)_mm.dxf"), options: .atomic)
            try view.sheet(title: name.replacingOccurrences(of: "_", with: " ").uppercased())
                .write(to: folder.appendingPathComponent("\(name).pdf"), options: .atomic)
            return "\(name)_mm.dxf e \(name).pdf"
        } catch { return nil }
    }
}
