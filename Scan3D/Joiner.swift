import Foundation
import simd

struct JoinError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Junta vários escaneamentos em um só, nas coordenadas do primeiro.
enum Joiner {
    struct Part {
        let name: String
        let mesh: MeshData
        let info: ScanInfo
        var visual: MeshData? = nil   // versão detalhada, só para ver
    }

    struct Result {
        var mesh: MeshData
        var visual: MeshData?
        var targets: [String: SIMD3<Float>]
        var report: String
    }

    /// Lê as partes, junta, grava uma nova pasta e devolve o relatório das emendas.
    static func join(_ folders: [URL]) throws -> String {
        guard let first = folders.first, folders.count > 1 else { throw JoinError(text: "Escolha 2 ou mais partes.") }
        let pointMode = ScanStore.kind(first) == "Nuvem"
        var parts: [Part] = []
        for folder in folders {
            let file = folder.appendingPathComponent(pointMode ? "nuvem.ply" : "modelo.ply")
            guard let mesh = MeshData(plyAt: file), !mesh.vertices.isEmpty else {
                throw JoinError(text: "Não consegui ler \(ScanStore.title(folder)).")
            }
            parts.append(Part(name: ScanStore.title(folder), mesh: mesh, info: ScanStore.info(folder),
                              visual: pointMode ? nil : MeshData(plyAt: ScanStore.visualFile(folder))))
        }
        let result = try combine(parts, spacing: pointMode ? Float(Prefs.spacingMM) / 1000 : 0)

        let folder = try ScanStore.newFolder(prefix: pointMode ? "Nuvem" : "Ambiente")
        do {
            try ScanSaver.write(result.mesh, in: folder, pointMode: pointMode)
            if let visual = result.visual {
                try visual.ply().write(to: ScanStore.visualFile(folder), options: .atomic)
            }
            try result.mesh.xyz(meters: true)
                .write(to: folder.appendingPathComponent("nuvem_recap_m.xyz"), options: .atomic)
            try Data(result.report.utf8)
                .write(to: folder.appendingPathComponent("relatorio_emendas.txt"), options: .atomic)
        } catch {
            ScanStore.delete(folder)   // não deixa junção pela metade
            throw error
        }
        if let image = ScanStore.thumbnail(first) { ScanStore.saveThumbnail(image, in: folder) }
        var info = ScanInfo()
        info.name = "Junção: \(ScanStore.title(first))"
        info.vertices = result.mesh.vertices.count
        info.faces = result.mesh.faces.count
        info.parts = parts.reduce(0) { $0 + ($1.info.parts ?? 1) }
        info.group = parts[0].info.group
        // Os números marcados à mão valem só para esta junção; ficam livres para a próxima.
        info.set(targets: result.targets.filter { !ScanInfo.isManual($0.key) })
        ScanStore.save(info, in: folder)
        return result.report
    }

    /// Só cálculo, sem arquivos. "spacing" > 0 elimina pontos repetidos na área comum.
    static func combine(_ parts: [Part], spacing: Float) throws -> Result {
        var transforms: [Int: simd_float4x4] = [0: matrix_identity_float4x4]
        var known = parts[0].info.targetPoints
        var placed = Registration.thin(parts[0].mesh.vertices, cell: 0.03)
        var pending = Array(1..<parts.count)
        var lines = ["Emendas do escaneamento", "", "Referência: \(parts[0].name)"]

        while !pending.isEmpty {
            // Primeiro as partes continuadas pelo mapa; depois as com mais alvos em comum.
            func score(_ i: Int) -> Int {
                let shared = parts[i].info.targetPoints.keys.filter { known[$0] != nil }.count
                return (sameMap(i, parts, transforms) != nil ? 1000 : 0) + shared
            }
            let ordered = pending.sorted { (score($0), -$0) > (score($1), -$1) }
            var chosen: (index: Int, transform: simd_float4x4, text: String)?
            for i in ordered {
                if let link = connect(i, parts, transforms, known) {
                    chosen = (i, link.transform, link.text)
                    break
                }
            }
            guard let chosen else {
                let names = pending.map { "• \(parts[$0].name)" }.joined(separator: "\n")
                throw JoinError(text: """
                Não achei ligação para:
                \(names)

                Marque em cada parte os mesmos 3 lugares, com os mesmos números (botão Marcar), \
                ou faça a parte com "Continuar". Se já marcou, confira se cada número está no mesmo lugar nas duas.
                """)
            }

            let part = parts[chosen.index]
            let moved = part.mesh.vertices.map { Registration.apply(chosen.transform, $0) }
            let fine = Registration.refine(source: moved, target: placed)
            let final = simd_mul(fine.transform, chosen.transform)
            transforms[chosen.index] = final
            pending.removeAll { $0 == chosen.index }

            lines.append("")
            lines.append(part.name)
            lines.append("  Ligação: \(chosen.text)")
            let checks = part.info.targetPoints
                .compactMap { name, p in known[name].map { (name, simd_distance(Registration.apply(final, p), $0)) } }
                .sorted { $0.0 < $1.0 }
            if !checks.isEmpty {
                lines.append("  Diferença nos pontos: "
                    + checks.map { "\($0.0) \(millimeters($0.1))" }.joined(separator: ", "))
            }
            lines.append("  Área em comum: \(Int((fine.overlap * 100).rounded()))%")
            if fine.accepted {
                lines.append("  Afastamento entre superfícies: \(millimeters(fine.after)) (antes do ajuste \(millimeters(fine.before)))")
            } else {
                lines.append("  ATENÇÃO: sem ajuste fino. Confira esta emenda.")
            }
            if fine.overlap < 0.15 {
                lines.append("  ATENÇÃO: pouca área em comum. Repita uns 2 m entre as partes.")
            }

            for (name, p) in part.info.targetPoints where known[name] == nil {
                known[name] = Registration.apply(final, p)
            }
            placed = Registration.thin(placed + part.mesh.vertices.map { Registration.apply(final, $0) }, cell: 0.03)
        }
        lines += ["", "Os valores mostram o encaixe das partes, não a precisão da medida total.",
                  "Confira uma medida longa com a trena a laser."]

        let placedParts = parts.enumerated().map { ($0.element, transforms[$0.offset] ?? matrix_identity_float4x4) }
        let visual = parts.contains { $0.visual != nil }
            ? merge(placedParts.map { ($0.0.visual ?? $0.0.mesh, $0.1) }, spacing: 0) : nil
        return Result(mesh: merge(placedParts.map { ($0.0.mesh, $0.1) }, spacing: spacing), visual: visual,
                      targets: known, report: lines.joined(separator: "\n") + "\n")
    }

    private static func merge(_ meshes: [(MeshData, simd_float4x4)], spacing: Float) -> MeshData {
        var out = MeshData()
        var seen = Set<SIMD3<Int32>>()
        for (mesh, t) in meshes {
            let base = Int32(out.vertices.count)
            for (k, v) in mesh.vertices.enumerated() {
                let p = Registration.apply(t, v)
                if spacing > 0 && !seen.insert(Registration.Grid.key(p, spacing)).inserted { continue }
                out.vertices.append(p)
                out.colors.append(mesh.colors.isEmpty ? SIMD3<UInt8>(180, 180, 180) : mesh.colors[k])
            }
            if spacing <= 0 {
                for f in mesh.faces { out.faces.append(SIMD3<Int32>(f.x + base, f.y + base, f.z + base)) }
            }
        }
        return out
    }

    /// Posição de uma parte já colocada que divide o mesmo mapa.
    private static func sameMap(_ i: Int, _ parts: [Part], _ transforms: [Int: simd_float4x4]) -> simd_float4x4? {
        guard let group = parts[i].info.group else { return nil }
        let near = transforms.keys.filter { parts[$0].info.group == group }
            .min { abs($0 - i) < abs($1 - i) }
        return near.flatMap { transforms[$0] }
    }

    private static func connect(_ i: Int, _ parts: [Part], _ transforms: [Int: simd_float4x4],
                                _ known: [String: SIMD3<Float>]) -> (transform: simd_float4x4, text: String)? {
        let own = parts[i].info.targetPoints
        let fit = Registration.fit(source: own, target: known)
        if let map = sameMap(i, parts, transforms) {
            // Se os alvos concordam entre si e desmentem o mapa, valem os alvos.
            let worst = own.compactMap { name, p in
                known[name].map { simd_distance(Registration.apply(map, p), $0) }
            }.max() ?? 0
            if worst <= 0.10 || fit == nil { return (map, "continuação pelo mapa do local") }
        }
        guard let fit else { return nil }
        var text = "pontos " + fit.errors.keys.sorted().joined(separator: ", ")
        if !fit.discarded.isEmpty { text += " (ignorado: \(fit.discarded.sorted().joined(separator: ", ")))" }
        return (fit.transform, text)
    }

    private static func millimeters(_ value: Float) -> String {
        String(format: "%.0f mm", value * 1000)
    }
}
