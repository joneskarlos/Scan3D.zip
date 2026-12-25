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
    static func join(_ folders: [URL], rule: OverlapRule = .best, reach: Float = 0.06) throws -> String {
        guard let first = folders.first, folders.count > 1 else { throw JoinError(text: "Escolha 2 ou mais partes.") }
        let pointMode = ScanStore.kind(first) == "Nuvem"
        var parts: [Part] = []
        for folder in folders {
            let file = folder.appendingPathComponent(pointMode ? "nuvem.ply" : "modelo.ply")
            guard var mesh = MeshData(plyAt: file), !mesh.vertices.isEmpty else {
                throw JoinError(text: "Não consegui ler \(ScanStore.title(folder)).")
            }
            mesh.quality = ScanStore.quality(folder, count: mesh.vertices.count)
            parts.append(Part(name: ScanStore.title(folder), mesh: mesh, info: ScanStore.info(folder),
                              visual: pointMode ? nil : MeshData(plyAt: ScanStore.visualFile(folder))))
        }
        let result = try combine(parts, spacing: pointMode ? Float(Prefs.spacingMM) / 1000 : 0, rule: rule, reach: reach)

        let folder = try ScanStore.newFolder(prefix: pointMode ? "Nuvem" : "Ambiente")
        do {
            try ScanSaver.write(result.mesh, in: folder, pointMode: pointMode)
            ScanStore.save(quality: result.mesh.quality, in: folder)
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
    static func combine(_ parts: [Part], spacing: Float,
                        rule: OverlapRule = .best, reach: Float = 0.06) throws -> Result {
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
        let placedParts = parts.enumerated().map { ($0.element, transforms[$0.offset] ?? matrix_identity_float4x4) }
        let positions = placedParts.map { part, t in part.mesh.vertices.map { Registration.apply(t, $0) } }
        let cleaner = OverlapCleaner(positions, quality: parts.map { $0.mesh.quality }, rule: rule, reach: reach)
        let masks = positions.enumerated().map { cleaner.keep($0.element, of: $0.offset) }
        lines += ["", "Área repetida: \(rule.title.lowercased())"]
        if rule == .best && parts.contains(where: { $0.mesh.quality.isEmpty }) {
            lines.append("  ATENÇÃO: há parte feita antes desta versão, sem a nota de qualidade.")
            lines.append("  A escolha foi pela superfície mais lisa. Se não ficar bom, use \"Pela ordem\".")
        }
        if rule != .all {
            for (part, mask) in zip(parts, masks) {
                let gone = mask.filter { !$0 }.count
                lines.append("  \(part.name): retirados \(Int((Float(gone) / Float(max(1, mask.count)) * 100).rounded()))%")
            }
        }
        lines += ["", "Os valores mostram o encaixe das partes, não a precisão da medida total.",
                  "Confira uma medida longa com a trena a laser."]

        let visual = parts.contains { $0.visual != nil }
            ? merge(placedParts.enumerated().map { i, part in
                let mesh = part.0.visual ?? part.0.mesh
                let points = mesh.vertices.map { Registration.apply(part.1, $0) }
                return (mesh, points, cleaner.keep(points, of: i))
            }, spacing: 0) : nil
        let whole = parts.indices.map { (parts[$0].mesh, positions[$0], masks[$0]) }
        return Result(mesh: merge(whole, spacing: spacing), visual: visual,
                      targets: known, report: lines.joined(separator: "\n") + "\n")
    }

    /// Une as partes já posicionadas. O que foi retirado sai com seus triângulos; na divisa
    /// ficam os triângulos que ainda tocam um ponto mantido, para não abrir fresta.
    private static func merge(_ parts: [(mesh: MeshData, points: [SIMD3<Float>], keep: [Bool])],
                              spacing: Float) -> MeshData {
        var out = MeshData()
        var seen = Set<SIMD3<Int32>>()
        let rated = parts.allSatisfy { $0.mesh.quality.count == $0.points.count }
        for (mesh, points, keep) in parts {
            var needed = keep
            var faces: [SIMD3<Int32>] = []
            for f in mesh.faces where keep[Int(f.x)] || keep[Int(f.y)] || keep[Int(f.z)] {
                faces.append(f)
                needed[Int(f.x)] = true
                needed[Int(f.y)] = true
                needed[Int(f.z)] = true
            }
            var map = [Int32](repeating: -1, count: points.count)
            for k in points.indices where needed[k] {
                if spacing > 0 && !seen.insert(Registration.Grid.key(points[k], spacing)).inserted { continue }
                map[k] = Int32(out.vertices.count)
                out.vertices.append(points[k])
                if rated { out.quality.append(mesh.quality[k]) }
                out.colors.append(mesh.colors.isEmpty ? SIMD3<UInt8>(180, 180, 180) : mesh.colors[k])
            }
            if spacing <= 0 {
                for f in faces { out.faces.append(SIMD3<Int32>(map[Int(f.x)], map[Int(f.y)], map[Int(f.z)])) }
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
