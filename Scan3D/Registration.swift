import Foundation
import simd

/// Cálculo das emendas entre escaneamentos. Unidades: metros, eixo Y para cima (gravidade).
enum Registration {

    // MARK: - Alinhamento por alvos

    struct TargetFit {
        var transform: simd_float4x4
        var errors: [String: Float]   // distância restante em cada alvo usado
        var discarded: [String]       // alvos que não batiam com os outros
        var worst: Float { errors.values.max() ?? 0 }
    }

    /// Os dois escaneamentos já estão nivelados pela gravidade, então faltam só
    /// o giro em planta e o deslocamento. Bastam 2 alvos; com 3 ou mais há conferência.
    static func fit(source: [String: SIMD3<Float>], target: [String: SIMD3<Float>],
                    tolerance: Float = 0.10) -> TargetFit? {
        var names = source.keys.filter { target[$0] != nil }.sorted()
        var discarded: [String] = []
        while names.count >= 2 {
            guard let transform = solve(names.map { source[$0]! }, names.map { target[$0]! }) else { return nil }
            var errors: [String: Float] = [:]
            for name in names { errors[name] = simd_distance(apply(transform, source[name]!), target[name]!) }
            let result = TargetFit(transform: transform, errors: errors, discarded: discarded)
            if result.worst <= tolerance { return result }
            // Só dá para saber qual alvo está errado quando sobram pelo menos 3 coerentes.
            if names.count < 4 { return nil }
            var best: (name: String, worst: Float)?
            for name in names {
                let rest = names.filter { $0 != name }
                guard let t = solve(rest.map { source[$0]! }, rest.map { target[$0]! }) else { continue }
                let worst = rest.map { simd_distance(apply(t, source[$0]!), target[$0]!) }.max() ?? 0
                if best == nil || worst < best!.worst { best = (name, worst) }
            }
            guard let best else { return nil }
            discarded.append(best.name)
            names.removeAll { $0 == best.name }
        }
        return nil
    }

    private static func solve(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> simd_float4x4? {
        let n = Float(a.count)
        let ca = a.reduce(SIMD3<Float>(0, 0, 0), +) / n
        let cb = b.reduce(SIMD3<Float>(0, 0, 0), +) / n
        var s: Float = 0
        var c: Float = 0
        var spread: Float = 0
        for i in 0..<a.count {
            let p = a[i] - ca
            let q = b[i] - cb
            c += p.x * q.x + p.z * q.z
            s += p.z * q.x - p.x * q.z
            spread = max(spread, (p.x * p.x + p.z * p.z).squareRoot())
        }
        // Alvos na mesma vertical não definem o giro.
        if spread < 0.25 { return nil }
        let angle = atan2(s, c)
        let r = rotation(SIMD3<Float>(0, angle, 0))
        return compose(r, cb - multiply(r, ca))
    }

    // MARK: - Ajuste fino pela sobreposição (ICP ponto-plano)

    struct Refinement {
        var transform: simd_float4x4   // correção a aplicar no escaneamento já posicionado
        var overlap: Float             // fração do escaneamento que encontra o outro
        var before: Float              // afastamento mediano antes, em metros
        var after: Float               // afastamento mediano depois
        var accepted: Bool
    }

    static func refine(source: [SIMD3<Float>], target: [SIMD3<Float>]) -> Refinement {
        let identity = matrix_identity_float4x4
        let cell: Float = 0.03
        let moving = thin(source, cell: cell)
        let fixed = thin(target, cell: cell)
        let none = Refinement(transform: identity, overlap: 0, before: 0, after: 0, accepted: false)
        if moving.count < 300 || fixed.count < 300 { return none }

        let search: Float = 0.15
        let grid = Grid(fixed, cell: search)
        // Só interessa a região comum.
        let fixedLow = fixed.reduce(fixed[0]) { simd_min($0, $1) } - search
        let fixedHigh = fixed.reduce(fixed[0]) { simd_max($0, $1) } + search
        var sample = moving.filter {
            $0.x > fixedLow.x && $0.y > fixedLow.y && $0.z > fixedLow.z &&
            $0.x < fixedHigh.x && $0.y < fixedHigh.y && $0.z < fixedHigh.z
        }
        let common = Float(sample.count) / Float(moving.count)
        if sample.count > 12_000 {
            let step = Double(sample.count) / 12_000
            sample = (0..<12_000).map { sample[Int(Double($0) * step)] }
        }
        if sample.count < 300 { return none }

        var normals = [SIMD3<Float>?](repeating: nil, count: fixed.count)
        var known = [Bool](repeating: false, count: fixed.count)
        func normal(_ i: Int) -> SIMD3<Float>? {
            if !known[i] {
                known[i] = true
                normals[i] = planeNormal(grid.neighbors(of: fixed[i], within: 0.09).map { fixed[$0] })
            }
            return normals[i]
        }

        // Direção da superfície em cada ponto da parte que se move.
        let own = Grid(moving, cell: search)
        let facing = sample.map { p in planeNormal(own.neighbors(of: p, within: 0.09).map { moving[$0] }) }

        /// Par mais próximo, só entre superfícies viradas para o mesmo lado.
        func match(_ i: Int, _ t: simd_float4x4, _ reach: Float)
            -> (q: SIMD3<Float>, f: SIMD3<Float>, n: SIMD3<Float>)? {
            guard let m = facing[i] else { return nil }
            let q = apply(t, sample[i])
            guard let j = grid.nearest(to: q, within: reach), let n = normal(j) else { return nil }
            let turned = simd_mul(t, SIMD4<Float>(m.x, m.y, m.z, 0))
            if abs(simd_dot(SIMD3<Float>(turned.x, turned.y, turned.z), n)) < 0.9 { return nil }
            return (q, fixed[j], n)
        }

        func residuals(_ t: simd_float4x4, _ reach: Float) -> [Float] {
            var values: [Float] = []
            for i in 0..<sample.count {
                if let pair = match(i, t, reach) { values.append(abs(simd_dot(pair.q - pair.f, pair.n))) }
            }
            return values.sorted()
        }

        // Caixa da área em comum, sem os extremos.
        let shared = sample.filter { grid.nearest(to: $0, within: 0.10) != nil }
        if shared.count < 300 { return none }
        func edge(_ axis: Int, _ part: Float) -> Float {
            let values = shared.map { $0[axis] }.sorted()
            return values[Int(Float(values.count - 1) * part)]
        }
        let low = SIMD3<Float>(edge(0, 0.05), edge(1, 0.05), edge(2, 0.05))
        let high = SIMD3<Float>(edge(0, 0.95), edge(1, 0.95), edge(2, 0.95))
        let corners = (0..<8).map { i in
            SIMD3<Float>(i & 1 == 0 ? low.x : high.x, i & 2 == 0 ? low.y : high.y, i & 4 == 0 ? low.z : high.z)
        }
        let hold = 0.01

        let start = residuals(identity, search)
        if start.count < 300 { return none }
        var total = identity
        let schedule: [(Float, Int)] = [(0.15, 15), (0.08, 12), (0.05, 10)]
        for (reach, steps) in schedule {
            for _ in 0..<steps {
                var pairs: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
                for i in 0..<sample.count {
                    if let pair = match(i, total, reach) { pairs.append(pair) }
                }
                if pairs.count < 200 { return none }
                let center = pairs.reduce(SIMD3<Float>(0, 0, 0)) { $0 + $1.0 } / Float(pairs.count)
                var h = [Double](repeating: 0, count: 36)
                var g = [Double](repeating: 0, count: 6)
                for (q, f, n) in pairs {
                    let r = Double(simd_dot(q - f, n))
                    let w = 1 / (1 + (r / 0.02) * (r / 0.02))   // pontos discrepantes pesam pouco
                    let m = simd_cross(q - center, n)
                    let j = [Double(m.x), Double(m.y), Double(m.z), Double(n.x), Double(n.y), Double(n.z)]
                    for a in 0..<6 {
                        g[a] -= w * j[a] * r
                        for b in 0..<6 { h[a * 6 + b] += w * j[a] * j[b] }
                    }
                }
                // Os cantos da área em comum seguram a posição inicial. Pesam pouco onde a
                // sobreposição define bem a posição e muito onde ela não define
                // (ex.: só uma parede lisa, ou uma faixa estreita em comum).
                let w = hold * Double(pairs.count) / Double(corners.count)
                for corner in corners {
                    let q = apply(total, corner)
                    let e = q - corner
                    let d = q - center
                    // Derivada do ponto: giro x d + deslocamento.
                    let rows: [([Double], Double)] = [
                        ([0, Double(d.z), -Double(d.y), 1, 0, 0], Double(e.x)),
                        ([-Double(d.z), 0, Double(d.x), 0, 1, 0], Double(e.y)),
                        ([Double(d.y), -Double(d.x), 0, 0, 0, 1], Double(e.z))
                    ]
                    for (j, r) in rows {
                        for a in 0..<6 {
                            g[a] -= w * j[a] * r
                            for b in 0..<6 { h[a * 6 + b] += w * j[a] * j[b] }
                        }
                    }
                }
                // A gravidade já nivelou as duas partes: corrige só o giro em planta e a posição.
                for axis in [0, 2] {
                    g[axis] = 0
                    h[axis * 6 + axis] += 1e9 * Double(pairs.count)
                }
                guard let x = cholesky(h, g) else { return none }
                let r = rotation(SIMD3<Float>(Float(x[0]), Float(x[1]), Float(x[2])))
                let t = SIMD3<Float>(Float(x[3]), Float(x[4]), Float(x[5]))
                total = simd_mul(compose(r, center + t - multiply(r, center)), total)
                let size = x.map { abs($0) }.max() ?? 0
                if size < 0.00002 { break }
            }
        }
        let end = residuals(total, search)
        let touching = sample.filter { grid.nearest(to: apply(total, $0), within: 0.10) != nil }.count
        let overlap = common * Float(touching) / Float(sample.count)
        let before = start[start.count / 2]
        let after = end.isEmpty ? before : end[end.count / 2]

        // Correção grande demais = provável encaixe no lugar errado.
        let middle = sample.reduce(SIMD3<Float>(0, 0, 0), +) / Float(sample.count)
        let shift = simd_distance(apply(total, middle), middle)
        let trace = total.columns.0.x + total.columns.1.y + total.columns.2.z
        let turn = acos(max(-1, min(1, (trace - 1) / 2)))
        let good = shift < 0.20 && turn < 0.07 && after <= before + 0.001 && end.count >= start.count * 9 / 10
        return Refinement(transform: good ? total : identity, overlap: overlap, before: before,
                          after: good ? after : before, accepted: good)
    }

    // MARK: - Apoio

    static func apply(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let w = simd_mul(m, SIMD4<Float>(p.x, p.y, p.z, 1))
        return SIMD3<Float>(w.x, w.y, w.z)
    }

    private static func multiply(_ r: [SIMD3<Float>], _ p: SIMD3<Float>) -> SIMD3<Float> {
        r[0] * p.x + r[1] * p.y + r[2] * p.z
    }

    private static func compose(_ r: [SIMD3<Float>], _ t: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(SIMD4<Float>(r[0].x, r[0].y, r[0].z, 0),
                      SIMD4<Float>(r[1].x, r[1].y, r[1].z, 0),
                      SIMD4<Float>(r[2].x, r[2].y, r[2].z, 0),
                      SIMD4<Float>(t.x, t.y, t.z, 1))
    }

    /// Colunas da rotação de um vetor eixo-ângulo.
    private static func rotation(_ v: SIMD3<Float>) -> [SIMD3<Float>] {
        let angle = simd_length(v)
        if angle < 1e-9 { return [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)] }
        let k = v / angle
        let s = sin(angle)
        let c = cos(angle)
        return [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)].map { e in
            e * c + simd_cross(k, e) * s + k * (simd_dot(k, e) * (1 - c))
        }
    }

    static func thin(_ points: [SIMD3<Float>], cell: Float) -> [SIMD3<Float>] {
        var sums: [SIMD3<Int32>: SIMD4<Float>] = [:]
        for p in points {
            sums[Grid.key(p, cell), default: SIMD4<Float>(0, 0, 0, 0)] += SIMD4<Float>(p.x, p.y, p.z, 1)
        }
        // Ordem fixa: o resultado não muda de uma execução para outra.
        return sums.sorted { a, b in
            if a.key.x != b.key.x { return a.key.x < b.key.x }
            if a.key.y != b.key.y { return a.key.y < b.key.y }
            return a.key.z < b.key.z
        }.map { SIMD3<Float>($0.value.x, $0.value.y, $0.value.z) / $0.value.w }
    }

    struct Grid {
        let points: [SIMD3<Float>]
        let cell: Float
        private var cells: [SIMD3<Int32>: [Int32]] = [:]

        init(_ points: [SIMD3<Float>], cell: Float) {
            self.points = points
            self.cell = cell
            for (i, p) in points.enumerated() { cells[Grid.key(p, cell), default: []].append(Int32(i)) }
        }

        static func key(_ p: SIMD3<Float>, _ cell: Float) -> SIMD3<Int32> {
            SIMD3<Int32>(Int32((p.x / cell).rounded(.down)),
                         Int32((p.y / cell).rounded(.down)),
                         Int32((p.z / cell).rounded(.down)))
        }

        private func visit(_ p: SIMD3<Float>, _ reach: Float, _ body: (Int, Float) -> Void) {
            let low = Grid.key(p - reach, cell)
            let high = Grid.key(p + reach, cell)
            for x in low.x...high.x {
                for y in low.y...high.y {
                    for z in low.z...high.z {
                        guard let list = cells[SIMD3<Int32>(x, y, z)] else { continue }
                        for i in list { body(Int(i), simd_distance_squared(points[Int(i)], p)) }
                    }
                }
            }
        }

        func nearest(to p: SIMD3<Float>, within reach: Float) -> Int? {
            var best = reach * reach
            var found: Int?
            visit(p, reach) { i, d in
                if d < best {
                    best = d
                    found = i
                }
            }
            return found
        }

        func neighbors(of p: SIMD3<Float>, within reach: Float) -> [Int] {
            var list: [Int] = []
            visit(p, reach) { i, d in if d <= reach * reach { list.append(i) } }
            return list
        }
    }

    /// Normal do plano que melhor passa pelos pontos; nil quando a região não é plana.
    private static func planeNormal(_ points: [SIMD3<Float>]) -> SIMD3<Float>? {
        if points.count < 6 { return nil }
        let center = points.reduce(SIMD3<Float>(0, 0, 0), +) / Float(points.count)
        var xx: Float = 0, xy: Float = 0, xz: Float = 0, yy: Float = 0, yz: Float = 0, zz: Float = 0
        for p in points {
            let d = p - center
            xx += d.x * d.x; xy += d.x * d.y; xz += d.x * d.z
            yy += d.y * d.y; yz += d.y * d.z; zz += d.z * d.z
        }
        return flatNormal(xx: xx, xy: xy, xz: xz, yy: yy, yz: yz, zz: zz, limit: 0.12)
    }

    /// Direção da superfície e quanto os pontos se afastam dela, em metros.
    static func surface(_ points: [SIMD3<Float>]) -> (normal: SIMD3<Float>?, thickness: Float) {
        if points.count < 6 { return (nil, 0.03) }
        let center = points.reduce(SIMD3<Float>(0, 0, 0), +) / Float(points.count)
        var xx: Float = 0, xy: Float = 0, xz: Float = 0, yy: Float = 0, yz: Float = 0, zz: Float = 0
        for p in points {
            let d = p - center
            xx += d.x * d.x; xy += d.x * d.y; xz += d.x * d.z
            yy += d.y * d.y; yz += d.y * d.z; zz += d.z * d.z
        }
        guard let any = flatNormal(xx: xx, xy: xy, xz: xz, yy: yy, yz: yz, zz: zz, limit: 1) else { return (nil, 0.03) }
        let square = points.reduce(Float(0)) { sum, p in
            let e = simd_dot(p - center, any)
            return sum + e * e
        }
        return (square / (xx + yy + zz) < 0.12 ? any : nil, (square / Float(points.count)).squareRoot())
    }

    /// Menor direção da matriz de covariância; nil se a espessura passar de "limit" do total.
    static func flatNormal(xx: Float, xy: Float, xz: Float, yy: Float, yz: Float, zz: Float,
                           limit: Float) -> SIMD3<Float>? {
        // Potência sobre (traço·I − C): converge para a menor direção de C.
        let trace = xx + yy + zz
        if trace <= 0 { return nil }
        let a = SIMD3<Float>(trace - xx, -xy, -xz)
        let b = SIMD3<Float>(-xy, trace - yy, -yz)
        let c = SIMD3<Float>(-xz, -yz, trace - zz)
        var v = simd_length(a) > simd_length(b) ? a : b
        if simd_length(c) > simd_length(v) { v = c }
        for _ in 0..<40 {
            v = SIMD3<Float>(simd_dot(a, v), simd_dot(b, v), simd_dot(c, v))
            v = v / max(simd_length(v), 1e-20)
        }
        let cv = SIMD3<Float>(xx * v.x + xy * v.y + xz * v.z,
                              xy * v.x + yy * v.y + yz * v.z,
                              xz * v.x + yz * v.y + zz * v.z)
        return simd_dot(v, cv) / trace < limit ? v : nil
    }

    private static func cholesky(_ h: [Double], _ g: [Double]) -> [Double]? {
        var l = [Double](repeating: 0, count: 36)
        for i in 0..<6 {
            for j in 0...i {
                var sum = h[i * 6 + j]
                for k in 0..<j { sum -= l[i * 6 + k] * l[j * 6 + k] }
                if i == j {
                    if sum <= 0 { return nil }
                    l[i * 6 + i] = sum.squareRoot()
                } else {
                    l[i * 6 + j] = sum / l[j * 6 + j]
                }
            }
        }
        var y = [Double](repeating: 0, count: 6)
        for i in 0..<6 {
            var sum = g[i]
            for k in 0..<i { sum -= l[i * 6 + k] * y[k] }
            y[i] = sum / l[i * 6 + i]
        }
        var x = [Double](repeating: 0, count: 6)
        for i in stride(from: 5, through: 0, by: -1) {
            var sum = y[i]
            for k in (i + 1)..<6 { sum -= l[k * 6 + i] * x[k] }
            x[i] = sum / l[i * 6 + i]
        }
        return x
    }
}
