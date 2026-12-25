import Foundation
import simd

/// Monta a nuvem somando todas as leituras que caem em cada célula, com mais peso para as próximas.
struct CloudBuilder {
    private struct Cell {
        var sum = SIMD3<Float>(0, 0, 0)
        var weight: Float = 0
        var distance = Float.greatestFiniteMagnitude
        var color = SIMD3<UInt8>(180, 180, 180)
        var readings: Int32 = 0
    }

    let spacing: Float
    private let parts: Int
    private let limit = 3_000_000
    private var cells: [SIMD3<Int32>: Cell] = [:]
    var count: Int { cells.count }

    init(spacingMM: Int) {
        spacing = Float(spacingMM) / 1000
        // No espaçamento fino, calcula também os pontos entre as leituras do LiDAR.
        parts = spacingMM <= 3 ? 3 : (spacingMM <= 5 ? 2 : 1)
    }

    mutating func add(_ key: Keyframe, range: Float, minimum: UInt8) {
        let sx = Float(key.width) / Float(key.depthWidth)
        let sy = Float(key.height) / Float(key.depthHeight)
        let w = key.depthWidth
        for row in 0..<((key.depthHeight - 1) * parts) {
            for column in 0..<((w - 1) * parts) {
                let u = column / parts
                let v = row / parts
                let i = v * w + u
                var d = key.depth[i]
                if !(d > 0.1 && d <= range) || key.confidence[i] < minimum { continue }
                let fu = Float(column % parts) / Float(parts)
                let fv = Float(row % parts) / Float(parts)
                if fu > 0 || fv > 0 {
                    let a = key.depth[i + 1], b = key.depth[i + w], c = key.depth[i + w + 1]
                    // Na borda de um objeto não se inventa ponto entre ele e o fundo.
                    if max(abs(a - d), abs(b - d), abs(c - d)) > 0.02 * d { continue }
                    if min(key.confidence[i + 1], key.confidence[i + w], key.confidence[i + w + 1]) < minimum { continue }
                    d = (d * (1 - fu) + a * fu) * (1 - fv) + (b * (1 - fu) + c * fu) * fv
                }
                let px = (Float(u) + fu + 0.5) * sx
                let py = (Float(v) + fv + 0.5) * sy
                let local = SIMD4<Float>((px - key.cx) * d / key.fx, -(py - key.cy) * d / key.fy, -d, 1)
                let world = simd_mul(key.transform, local)
                let p = SIMD3<Float>(world.x, world.y, world.z)
                let id = Registration.Grid.key(p, spacing)
                var cell: Cell
                if let old = cells[id] {
                    cell = old
                } else {
                    if cells.count >= limit { continue }
                    cell = Cell()
                }
                let weight = 1 / (d * d)
                cell.sum += p * weight
                cell.weight += weight
                cell.readings += 1
                // A cor vem da foto tirada mais de perto.
                if d < cell.distance * 0.95 {
                    cell.distance = d
                    cell.color = key.color(x: min(key.width - 1, Int(px)), y: min(key.height - 1, Int(py)))
                }
                cells[id] = cell
            }
        }
    }

    func mesh() -> MeshData {
        var data = MeshData()
        let total = cells.values.reduce(0) { $0 + Int($1.readings) }
        // Com bastante repetição, ponto visto uma vez só é quase sempre ruído.
        let needed: Int32 = total >= cells.count * 4 ? 2 : 1
        for cell in cells.values where cell.readings >= needed {
            data.vertices.append(cell.sum / cell.weight)
            data.colors.append(cell.color)
            data.quality.append(cell.distance)
        }
        return data
    }
}

/// Vista só de profundidade: diz o que estava ao alcance enquanto se gravava.
struct Sight {
    let inverse: simd_float4x4
    let fx: Float, fy: Float, cx: Float, cy: Float   // em pixels do mapa reduzido
    let width: Int, height: Int
    let depth: [Float]
    let range: Float

    init(_ key: Keyframe, range: Float) {
        let w = key.depthWidth / 2
        let h = key.depthHeight / 2
        let scale = Float(w) / Float(key.width)
        inverse = key.inverse
        fx = key.fx * scale
        fy = key.fy * scale
        cx = key.cx * scale
        cy = key.cy * scale
        width = w
        height = h
        self.range = range
        var values = [Float](repeating: 0, count: w * h)
        for v in 0..<h {
            for u in 0..<w { values[v * w + u] = key.depth[v * 2 * key.depthWidth + u * 2] }
        }
        depth = values
    }

    func covers(_ p: SIMD3<Float>) -> Bool {
        let c = simd_mul(inverse, SIMD4<Float>(p.x, p.y, p.z, 1))
        let z = -c.z
        if z < 0.05 || z > range { return false }
        let x = fx * c.x / z + cx
        let y = -fy * c.y / z + cy
        if x < 0 || y < 0 || x >= Float(width) || y >= Float(height) { return false }
        return abs(depth[Int(y) * width + Int(x)] - z) < 0.08 + 0.03 * z
    }
}

extension MeshData {
    /// Mantém só a parte da malha que foi vista ao alcance durante a gravação.
    mutating func keep(seenBy sights: [Sight]) {
        let total = vertices.count
        let points = vertices
        var seen = [Bool](repeating: false, count: total)
        let block = 4_096
        seen.withUnsafeMutableBufferPointer { output in
            let out = UnsafeSendable(output)
            DispatchQueue.concurrentPerform(iterations: (total + block - 1) / block) { part in
                for i in (part * block)..<min(total, (part + 1) * block) {
                    out.value[i] = sights.contains { $0.covers(points[i]) }
                }
            }
        }
        faces = faces.filter { f in
            (seen[Int(f.x)] ? 1 : 0) + (seen[Int(f.y)] ? 1 : 0) + (seen[Int(f.z)] ? 1 : 0) >= 2
        }
        var map = [Int32](repeating: -1, count: total)
        var kept: [SIMD3<Float>] = []
        for i in 0..<faces.count {
            for k in 0..<3 {
                let old = Int(faces[i][k])
                if map[old] < 0 {
                    map[old] = Int32(kept.count)
                    kept.append(points[old])
                }
                faces[i][k] = map[old]
            }
        }
        vertices = kept
        colors = []
    }

    /// Nuvem: encosta cada ponto na superfície plana à sua volta. Quinas e detalhes ficam como estão.
    func denoised(spacing: Float) -> MeshData {
        struct Sums {
            var n: Float = 0
            var p = SIMD3<Float>(0, 0, 0)
            var squares = SIMD3<Float>(0, 0, 0)   // xx yy zz
            var cross = SIMD3<Float>(0, 0, 0)     // xy xz yz
        }
        let cell: Float = 0.025
        var sums: [SIMD3<Int32>: Sums] = [:]
        for p in vertices {
            let id = Registration.Grid.key(p, cell)
            // Somas a partir do canto da célula, para não perder precisão longe da origem.
            let q = p - SIMD3<Float>(Float(id.x), Float(id.y), Float(id.z)) * cell
            var s = sums[id] ?? Sums()
            s.n += 1
            s.p += q
            s.squares += q * q
            s.cross += SIMD3<Float>(q.x * q.y, q.x * q.z, q.y * q.z)
            sums[id] = s
        }
        var planes: [SIMD3<Int32>: (center: SIMD3<Float>, normal: SIMD3<Float>)] = [:]
        for id in sums.keys {
            var t = Sums()
            for x in Int32(-1)...1 {
                for y in Int32(-1)...1 {
                    for z in Int32(-1)...1 {
                        guard let s = sums[SIMD3<Int32>(id.x + x, id.y + y, id.z + z)] else { continue }
                        // Leva as somas da célula vizinha para a origem desta.
                        let o = SIMD3<Float>(Float(x), Float(y), Float(z)) * cell
                        t.n += s.n
                        t.p += s.p + o * s.n
                        t.squares += s.squares + o * s.p * 2 + o * o * s.n
                        t.cross += SIMD3<Float>(
                            s.cross.x + o.x * s.p.y + o.y * s.p.x + o.x * o.y * s.n,
                            s.cross.y + o.x * s.p.z + o.z * s.p.x + o.x * o.z * s.n,
                            s.cross.z + o.y * s.p.z + o.z * s.p.y + o.y * o.z * s.n)
                    }
                }
            }
            if t.n < 12 { continue }
            let m = t.p / t.n
            let d = t.squares / t.n - m * m
            let c = SIMD3<Float>(t.cross.x / t.n - m.x * m.y, t.cross.y / t.n - m.x * m.z, t.cross.z / t.n - m.y * m.z)
            guard let normal = Registration.flatNormal(xx: d.x, xy: c.x, xz: c.y, yy: d.y, yz: c.z, zz: d.z,
                                                       limit: 0.15) else { continue }
            planes[id] = (m, normal)
        }
        var out = MeshData()
        var used = Set<SIMD3<Int32>>()
        for (i, p) in vertices.enumerated() {
            let id = Registration.Grid.key(p, cell)
            var q = p
            if let plane = planes[id] {
                let origin = SIMD3<Float>(Float(id.x), Float(id.y), Float(id.z)) * cell
                let off = simd_dot(p - origin - plane.center, plane.normal)
                if abs(off) < 0.02 { q = p - plane.normal * off }
            }
            // As camadas repetidas agora coincidem; fica um ponto por célula.
            if !used.insert(Registration.Grid.key(q, spacing)).inserted { continue }
            out.vertices.append(q)
            if !colors.isEmpty { out.colors.append(colors[i]) }
            if !quality.isEmpty { out.quality.append(quality[i]) }
        }
        return out
    }
}
