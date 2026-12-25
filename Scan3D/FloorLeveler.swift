import Foundation
import simd

struct FloorResult {
    let mesh: MeshData
    let level: Float      // altura do piso, em metros
    let moved: Int        // pontos trazidos para o nível
    let removed: Int      // pontos abaixo do piso (reflexo)
}

extension MeshData {
    /// Junta as camadas repetidas do piso em um plano nivelado e retira o que ficou abaixo dele.
    /// Apaga caimentos, canaletas e degraus menores que "band"; por isso só é usado em uma cópia.
    func levelledFloor(band: Float = 0.08, spacing: Float) -> FloorResult? {
        if vertices.count < 1_000 { return nil }
        let heights = vertices.map { $0.y }.sorted()
        let bottom = heights[heights.count / 100]

        // O piso é a altura mais povoada perto do fundo.
        let bin: Float = 0.01
        var counts = [Int](repeating: 0, count: 60)
        for y in heights {
            let i = Int(((y - bottom) / bin).rounded(.down)) + 10
            if i >= 0 && i < counts.count { counts[i] += 1 }
        }
        var best = 0
        var index = 0
        for i in 2..<(counts.count - 2) {
            let sum = counts[(i - 2)...(i + 2)].reduce(0, +)
            if sum > best {
                best = sum
                index = i
            }
        }
        // Precisa se destacar do que uma parede sozinha deixaria nessa altura.
        let average = counts.reduce(0, +) * 5 / counts.count
        if best < average * 2 || best < vertices.count / 100 { return nil }
        let level = bottom + (Float(index - 10) + 0.5) * bin

        // Coluna com pontos de 20 a 50 cm acima do piso é parede ou móvel: não se achata.
        let column: Float = 0.03
        func key(_ p: SIMD3<Float>) -> SIMD2<Int32> {
            SIMD2<Int32>(Int32((p.x / column).rounded(.down)), Int32((p.z / column).rounded(.down)))
        }
        var standing = Set<SIMD2<Int32>>()
        for p in vertices where p.y > level + 0.20 && p.y < level + 0.50 { standing.insert(key(p)) }

        var points = vertices
        var keep = [Bool](repeating: true, count: vertices.count)
        var moved = 0
        var removed = 0
        for i in 0..<points.count {
            let off = points[i].y - level
            if off < -band {
                keep[i] = false
                removed += 1
            } else if off < 0 || (off < band && !standing.contains(key(points[i]))) {
                points[i].y = level
                moved += 1
            }
        }

        var out = MeshData()
        if faces.isEmpty {
            var used = Set<SIMD3<Int32>>()
            for i in 0..<points.count where keep[i] {
                if !used.insert(Registration.Grid.key(points[i], spacing)).inserted { continue }
                out.vertices.append(points[i])
                if !colors.isEmpty { out.colors.append(colors[i]) }
            }
        } else {
            var map = [Int32](repeating: -1, count: points.count)
            for i in 0..<points.count where keep[i] {
                map[i] = Int32(out.vertices.count)
                out.vertices.append(points[i])
                if !colors.isEmpty { out.colors.append(colors[i]) }
            }
            for f in faces {
                let g = SIMD3<Int32>(map[Int(f.x)], map[Int(f.y)], map[Int(f.z)])
                if g.x >= 0 && g.y >= 0 && g.z >= 0 { out.faces.append(g) }
            }
        }
        return FloorResult(mesh: out, level: level, moved: moved, removed: removed)
    }
}

/// Grava uma cópia do escaneamento com o piso nivelado. O original não muda.
enum FloorCopy {
    static func make(from source: URL) -> String {
        let pointMode = ScanStore.kind(source) == "Nuvem"
        let file = source.appendingPathComponent(pointMode ? "nuvem.ply" : "modelo.ply")
        guard let mesh = MeshData(plyAt: file) else { return "Não consegui ler o escaneamento." }
        let spacing = pointMode ? Float(Prefs.spacingMM) / 1000 : 0.001
        guard let result = mesh.levelledFloor(spacing: spacing) else {
            return "Não encontrei um piso claro neste escaneamento."
        }
        do {
            let folder = try ScanStore.newFolder(prefix: pointMode ? "Nuvem" : "Ambiente")
            do {
                try ScanSaver.write(result.mesh, in: folder, pointMode: pointMode)
                if let visual = MeshData(plyAt: ScanStore.visualFile(source)),
                   let flat = visual.levelledFloor(spacing: spacing) {
                    try flat.mesh.ply().write(to: ScanStore.visualFile(folder), options: .atomic)
                }
            } catch {
                ScanStore.delete(folder)   // não deixa cópia pela metade
                throw error
            }
            if let image = ScanStore.thumbnail(source) { ScanStore.saveThumbnail(image, in: folder) }
            var info = ScanStore.info(source)
            info.name = "\(ScanStore.title(source)) · piso nivelado"
            info.vertices = result.mesh.vertices.count
            info.faces = result.mesh.faces.count
            info.parts = info.parts ?? 1   // é cópia: não entra na seleção automática das partes
            ScanStore.save(info, in: folder)
        } catch {
            return "Não salvou: \(error.localizedDescription)"
        }
        return """
        Cópia criada na lista. O original não mudou.
        Pontos nivelados: \(result.moved). Retirados abaixo do piso: \(result.removed).
        Caimentos, canaletas e degraus de até 8 cm somem na cópia.
        """
    }
}
