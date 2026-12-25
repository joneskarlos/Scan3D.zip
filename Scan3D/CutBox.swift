import Foundation
import simd

/// Caixa girada em planta, usada para recortar, e referência dos eixos para vistas e cortes.
struct CutBox: Equatable {
    var yaw: Float            // giro em torno do prumo, em radianos
    var low: SIMD3<Float>     // limites nos eixos da caixa: largura, altura, profundidade
    var high: SIMD3<Float>

    static func axes(_ yaw: Float) -> (x: SIMD3<Float>, z: SIMD3<Float>) {
        (SIMD3<Float>(cos(yaw), 0, -sin(yaw)), SIMD3<Float>(sin(yaw), 0, cos(yaw)))
    }

    static func local(_ p: SIMD3<Float>, _ axes: (x: SIMD3<Float>, z: SIMD3<Float>)) -> SIMD3<Float> {
        SIMD3<Float>(simd_dot(p, axes.x), p.y, simd_dot(p, axes.z))
    }

    /// Menor caixa, com este giro, que contém tudo.
    init?(around points: [SIMD3<Float>], yaw: Float) {
        guard let first = points.first else { return nil }
        let axes = CutBox.axes(yaw)
        var low = CutBox.local(first, axes)
        var high = low
        for p in points {
            let q = CutBox.local(p, axes)
            low = simd_min(low, q)
            high = simd_max(high, q)
        }
        self.yaw = yaw
        self.low = low
        self.high = high
    }

    var center: SIMD3<Float> {
        let axes = CutBox.axes(yaw)
        let c = (low + high) / 2
        return axes.x * c.x + axes.z * c.z + SIMD3<Float>(0, c.y, 0)
    }

    /// Parte da caixa entre duas frações (0 a 1) de cada eixo.
    func part(from a: SIMD3<Float>, to b: SIMD3<Float>) -> CutBox {
        var box = self
        box.low = low + (high - low) * a
        box.high = low + (high - low) * b
        return box
    }

    /// Fatia fina da caixa, para mostrar o plano de corte.
    func slice(axis: Int, at position: Float) -> CutBox {
        var box = self
        box.low[axis] = position - 0.002
        box.high[axis] = position + 0.002
        return box
    }

    /// Giro que deixa as faces verticais mais comuns alinhadas com a caixa.
    static func mainYaw(_ points: [SIMD3<Float>]) -> Float {
        let thin = Registration.thin(points, cell: 0.05)
        if thin.count < 50 { return 0 }
        let grid = Registration.Grid(thin, cell: 0.12)
        var votes = [Float](repeating: 0, count: 90)
        let step = max(1, thin.count / 6_000)
        for i in stride(from: 0, to: thin.count, by: step) {
            let near = grid.neighbors(of: thin[i], within: 0.12).map { thin[$0] }
            guard let n = Registration.surface(near).normal, abs(n.y) < 0.25 else { continue }
            var angle = atan2(-n.z, n.x) * 180 / .pi
            angle -= (angle / 90).rounded(.down) * 90
            votes[min(89, Int(angle))] += 1
        }
        var best = 0
        var most: Float = 0
        for i in 0..<90 {
            let sum = votes[i] * 2 + votes[(i + 1) % 90] + votes[(i + 89) % 90]
            if sum > most {
                most = sum
                best = i
            }
        }
        if most == 0 { return 0 }
        // Centro de massa em volta do pico, para chegar a frações de grau.
        var total: Float = 0
        var shift: Float = 0
        for d in -3...3 {
            let w = votes[(best + d + 90) % 90]
            total += w
            shift += w * Float(d)
        }
        var angle = Float(best) + 0.5 + shift / max(total, 1)
        if angle > 45 { angle -= 90 }
        return angle * .pi / 180
    }
}

extension MeshData {
    /// Mantém só o que está dentro da caixa, ou só o que está fora.
    func cropped(by box: CutBox, keepInside: Bool) -> MeshData {
        let axes = CutBox.axes(box.yaw)
        var map = [Int32](repeating: -1, count: vertices.count)
        var out = MeshData()
        for i in vertices.indices {
            let q = CutBox.local(vertices[i], axes)
            let inside = q.x >= box.low.x && q.y >= box.low.y && q.z >= box.low.z
                && q.x <= box.high.x && q.y <= box.high.y && q.z <= box.high.z
            if inside != keepInside { continue }
            map[i] = Int32(out.vertices.count)
            out.vertices.append(vertices[i])
            if !colors.isEmpty { out.colors.append(colors[i]) }
            if quality.count == vertices.count { out.quality.append(quality[i]) }
        }
        for f in faces {
            let g = SIMD3<Int32>(map[Int(f.x)], map[Int(f.y)], map[Int(f.z)])
            if g.x >= 0 && g.y >= 0 && g.z >= 0 { out.faces.append(g) }
        }
        return out
    }
}

/// Corte 2D: linhas (malha) ou pontos (nuvem) no plano escolhido, em milímetros.
struct Section2D {
    var lines: [(points: [SIMD2<Float>], closed: Bool)] = []
    var points: [SIMD2<Float>] = []
    var isEmpty: Bool { lines.isEmpty && points.isEmpty }

    /// "axis": 0 = vista de lado, 1 = planta, 2 = vista de frente. "position" nos eixos da caixa.
    init(_ mesh: MeshData, yaw: Float, axis: Int, position: Float, tolerance: Float = 0.004) {
        let axes = CutBox.axes(yaw)
        let local = mesh.vertices.map { CutBox.local($0, axes) }
        func flat(_ p: SIMD3<Float>) -> SIMD2<Float> {
            switch axis {
            case 1: return SIMD2<Float>(p.x, -p.z) * 1000
            case 0: return SIMD2<Float>(-p.z, p.y) * 1000
            default: return SIMD2<Float>(p.x, p.y) * 1000
            }
        }

        if mesh.faces.isEmpty {
            var used = Set<SIMD2<Int32>>()
            for p in local where abs(p[axis] - position) < 0.01 {
                let q = flat(p)
                if used.insert(SIMD2<Int32>(Int32((q.x / 5).rounded()), Int32((q.y / 5).rounded()))).inserted {
                    points.append(q)
                }
            }
            return
        }

        // Cada aresta cruzada pelo plano vira um nó; triângulos vizinhos dividem o mesmo nó.
        var nodes: [SIMD2<Int32>: Int] = [:]
        var places: [SIMD2<Float>] = []
        var links: [[Int]] = []
        func side(_ i: Int32) -> Float {
            let d = local[Int(i)][axis] - position
            return d == 0 ? 1e-7 : d
        }
        func node(_ a: Int32, _ b: Int32) -> Int {
            let key = SIMD2<Int32>(min(a, b), max(a, b))
            if let found = nodes[key] { return found }
            let sa = side(key.x), sb = side(key.y)
            let p = local[Int(key.x)] + (local[Int(key.y)] - local[Int(key.x)]) * (sa / (sa - sb))
            nodes[key] = places.count
            places.append(flat(p))
            links.append([])
            return places.count - 1
        }
        for f in mesh.faces {
            var ends: [Int] = []
            for (a, b) in [(f.x, f.y), (f.y, f.z), (f.z, f.x)] where (side(a) > 0) != (side(b) > 0) {
                ends.append(node(a, b))
            }
            if ends.count == 2 && ends[0] != ends[1] {
                links[ends[0]].append(ends[1])
                links[ends[1]].append(ends[0])
            }
        }

        var done = [Bool](repeating: false, count: places.count)
        func walk(from start: Int) -> (path: [Int], closed: Bool) {
            var path = [start]
            done[start] = true
            var current = start
            while let next = links[current].first(where: { !done[$0] }) {
                done[next] = true
                path.append(next)
                current = next
            }
            return (path, path.count > 2 && links[current].contains(start))
        }
        // Primeiro as linhas abertas, a partir das pontas; depois os contornos fechados.
        let order = places.indices.filter { links[$0].count != 2 } + places.indices.filter { links[$0].count == 2 }
        for start in order where !done[start] {
            let (path, closed) = walk(from: start)
            let line = path.map { places[$0] }
            var length: Float = 0
            for i in line.indices.dropFirst() { length += simd_distance(line[i], line[i - 1]) }
            if length < 40 { continue }   // migalhas
            lines.append((Section2D.simplify(line, tolerance * 1000), closed))
        }
    }

    /// Tira os pontos que não mudam o traçado além da tolerância.
    static func simplify(_ line: [SIMD2<Float>], _ tolerance: Float) -> [SIMD2<Float>] {
        if line.count < 3 { return line }
        var keep = [Bool](repeating: false, count: line.count)
        keep[0] = true
        keep[line.count - 1] = true
        var stack = [(0, line.count - 1)]
        while let (a, b) = stack.popLast() {
            if b - a < 2 { continue }
            let d = line[b] - line[a]
            let size = simd_length(d)
            var far: Float = 0
            var index = a
            for i in (a + 1)..<b {
                let v = line[i] - line[a]
                let gap = size < 1e-3 ? simd_length(v) : abs(d.x * v.y - d.y * v.x) / size
                if gap > far {
                    far = gap
                    index = i
                }
            }
            if far > tolerance {
                keep[index] = true
                stack.append((a, index))
                stack.append((index, b))
            }
        }
        return line.indices.filter { keep[$0] }.map { line[$0] }
    }

    func dxf() -> Data {
        func n(_ v: Float) -> String { String(format: "%.1f", v) }
        var text = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n"
        text += "0\nSECTION\n2\nENTITIES\n"
        for line in lines {
            text += "0\nPOLYLINE\n8\nCORTE\n66\n1\n70\n\(line.closed ? 1 : 0)\n10\n0.0\n20\n0.0\n30\n0.0\n"
            for p in line.points { text += "0\nVERTEX\n8\nCORTE\n10\n\(n(p.x))\n20\n\(n(p.y))\n30\n0.0\n" }
            text += "0\nSEQEND\n8\nCORTE\n"
        }
        for p in points { text += "0\nPOINT\n8\nCORTE\n10\n\(n(p.x))\n20\n\(n(p.y))\n30\n0.0\n" }
        text += "0\nENDSEC\n0\nEOF\n"
        return Data(text.utf8)
    }
}
