import Foundation
import simd

/// Vista de projeto: o que se vê a partir de um plano de corte, em linhas retas,
/// contornos com altura, cotas e imagem na mesma escala.
struct DrawingView {
    struct Line {
        var a: SIMD2<Float>
        var b: SIMD2<Float>
        var weight: Float = 0     // o quanto a face se estende na direção da vista
        var main = false
        var length: Float { simd_distance(a, b) }
    }
    struct Shape {
        let outline: [SIMD2<Float>]
        let level: Float          // altura sobre o piso (planta) ou recuo do corte (frente e lado)
        let place: SIMD2<Float>   // onde escrever
        let area: Float
    }

    // Tudo em metros, no plano do papel: u para a direita, v para cima.
    let cell: Float
    let width: Int
    let height: Int
    let origin: SIMD2<Float>
    private(set) var depth: [Float]            // nan = nada visto
    private(set) var pixels: [SIMD3<UInt8>]
    private(set) var faces: [Line] = []
    private(set) var shapes: [Shape] = []
    let plan: Bool

    var size: SIMD2<Float> { SIMD2<Float>(Float(width), Float(height)) * cell }

    /// "axis": 0 = de lado, 1 = planta, 2 = de frente. Mostra o que está do plano para trás.
    init?(_ mesh: MeshData, visual: MeshData?, yaw: Float, axis: Int, position: Float) {
        plan = axis == 1
        let axes = CutBox.axes(yaw)
        func flat(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let q = CutBox.local(p, axes)
            switch axis {
            case 1: return SIMD3<Float>(q.x, -q.z, q.y)
            case 0: return SIMD3<Float>(-q.z, q.y, q.x)
            default: return SIMD3<Float>(q.x, q.y, q.z)
            }
        }
        let points = mesh.vertices.map(flat)
        let behind = points.filter { $0.z < position }
        guard behind.count > 200, var low = behind.first else { return nil }
        var high = low
        for p in behind {
            low = simd_min(low, p)
            high = simd_max(high, p)
        }
        let span = max(high.x - low.x, high.y - low.y)
        cell = max(mesh.faces.isEmpty ? 0.015 : 0.01, span / 1_600)
        width = Int((high.x - low.x) / cell) + 3
        height = Int((high.y - low.y) / cell) + 3
        origin = SIMD2<Float>(low.x - cell, low.y - cell)
        depth = [Float](repeating: .nan, count: width * height)
        pixels = [SIMD3<UInt8>](repeating: SIMD3<UInt8>(255, 255, 255), count: width * height)

        // 1. Imagem: em cada ponto do papel fica a superfície mais próxima do observador.
        if let visual, !visual.faces.isEmpty {
            paint(visual, visual.vertices.map(flat), position)
        } else {
            paint(mesh, points, position)
        }
        fillGaps()

        // 2. Faces vistas de topo (paredes, chapas, perfis): viram linhas retas.
        faces = DrawingView.straight(standing(mesh, points, position, low.z), cell)
        for line in faces.indices { faces[line].a += origin; faces[line].b += origin }
        rank()

        // 3. Contorno do que tem patamar próprio (mesa, máquina, caixa).
        shapes = outlines(position)
    }

    // MARK: - Imagem

    private mutating func put(_ x: Int, _ y: Int, _ z: Float, _ c: SIMD3<UInt8>) {
        if x < 0 || y < 0 || x >= width || y >= height { return }
        let i = y * width + x
        if !(depth[i] >= z) {
            depth[i] = z
            pixels[i] = c
        }
    }

    private mutating func paint(_ mesh: MeshData, _ points: [SIMD3<Float>], _ limit: Float) {
        let grey = SIMD3<UInt8>(180, 180, 180)
        let colored = mesh.colors.count == points.count
        func spot(_ p: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3<Float>((p.x - origin.x) / cell, (p.y - origin.y) / cell, p.z)
        }
        if mesh.faces.isEmpty {
            for (i, p) in points.enumerated() where p.z < limit {
                let q = spot(p)
                put(Int(q.x), Int(q.y), q.z, colored ? mesh.colors[i] : grey)
            }
            return
        }
        for f in mesh.faces {
            let a = spot(points[Int(f.x)]), b = spot(points[Int(f.y)]), c = spot(points[Int(f.z)])
            if max(a.z, b.z, c.z) >= limit { continue }
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            let x0 = Int(min(a.x, b.x, c.x)), x1 = Int(max(a.x, b.x, c.x))
            let y0 = Int(min(a.y, b.y, c.y)), y1 = Int(max(a.y, b.y, c.y))
            let ca = colored ? mesh.colors[Int(f.x)] : grey
            if abs(area) < 0.05 || (x0 == x1 && y0 == y1) {
                put(Int(a.x), Int(a.y), a.z, ca)
                put(Int(b.x), Int(b.y), b.z, colored ? mesh.colors[Int(f.y)] : grey)
                put(Int(c.x), Int(c.y), c.z, colored ? mesh.colors[Int(f.z)] : grey)
                continue
            }
            for y in y0...y1 {
                for x in x0...x1 {
                    let px = Float(x) + 0.5, py = Float(y) + 0.5
                    let w1 = ((px - a.x) * (c.y - a.y) - (py - a.y) * (c.x - a.x)) / area
                    let w2 = ((b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x)) / area
                    let w0 = 1 - w1 - w2
                    if w0 < -0.02 || w1 < -0.02 || w2 < -0.02 { continue }
                    var color = ca
                    if colored {
                        let cb = mesh.colors[Int(f.y)], cc = mesh.colors[Int(f.z)]
                        func mix(_ k: Int) -> UInt8 {
                            UInt8(max(0, min(255, Float(ca[k]) * w0 + Float(cb[k]) * w1 + Float(cc[k]) * w2)))
                        }
                        color = SIMD3<UInt8>(mix(0), mix(1), mix(2))
                    }
                    put(x, y, a.z * w0 + b.z * w1 + c.z * w2, color)
                }
            }
        }
    }

    /// Fecha furos de um ou dois pontos.
    private mutating func fillGaps() {
        for _ in 0..<2 {
            let oldDepth = depth
            let oldPixels = pixels
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) where oldDepth[y * width + x].isNaN {
                    var near: [Int] = []
                    for dy in -1...1 {
                        for dx in -1...1 {
                            let j = (y + dy) * width + x + dx
                            if !oldDepth[j].isNaN { near.append(j) }
                        }
                    }
                    if near.count < 5 { continue }
                    near.sort { oldDepth[$0] < oldDepth[$1] }
                    depth[y * width + x] = oldDepth[near[near.count / 2]]
                    pixels[y * width + x] = oldPixels[near[near.count / 2]]
                }
            }
        }
    }

    // MARK: - Faces de topo

    /// Células onde há superfície seguida na direção da vista, com o quanto ela se estende.
    private func standing(_ mesh: MeshData, _ points: [SIMD3<Float>], _ limit: Float,
                          _ bottom: Float) -> [(p: SIMD2<Float>, weight: Float)] {
        var bins: [SIMD2<Int32>: UInt64] = [:]
        func mark(_ p: SIMD3<Float>) {
            let key = SIMD2<Int32>(Int32((p.x - origin.x) / 0.02), Int32((p.y - origin.y) / 0.02))
            let bit = min(63, max(0, Int((p.z - bottom) / 0.08)))
            bins[key, default: 0] |= UInt64(1) << UInt64(bit)
        }
        if mesh.faces.isEmpty {
            for p in points where p.z < limit { mark(p) }
        } else {
            for f in mesh.faces {
                let a = points[Int(f.x)], b = points[Int(f.y)], c = points[Int(f.z)]
                if max(a.z, b.z, c.z) >= limit { continue }
                let n = simd_cross(b - a, c - a)
                if abs(n.z) > 0.35 * simd_length(n) { continue }
                let ab = (a + b) / 2, bc = (b + c) / 2, ca = (c + a) / 2
                let middle = (ab + c) / 2
                mark(a); mark(b); mark(c)
                mark(ab); mark(bc); mark(ca)
                mark(middle)
            }
        }
        // Soma as vizinhas: a face oscila mais do que uma célula.
        var out: [(p: SIMD2<Float>, weight: Float)] = []
        for (key, own) in bins {
            var all = own
            for x in Int32(-1)...1 {
                for y in Int32(-1)...1 { all |= bins[SIMD2<Int32>(key.x + x, key.y + y)] ?? 0 }
            }
            let count = Float(all.nonzeroBitCount)
            if count >= 5 {
                out.append((SIMD2<Float>(Float(key.x) + 0.5, Float(key.y) + 0.5) * 0.02, count))
            }
        }
        return out.sorted { $0.p.x == $1.p.x ? $0.p.y < $1.p.y : $0.p.x < $1.p.x }
    }

    private static func straight(_ cells: [(p: SIMD2<Float>, weight: Float)], _ cell: Float) -> [Line] {
        var left = cells
        var lines: [Line] = []
        var seed: UInt64 = 11
        func random(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        /// Maior trecho seguido de células sobre a reta.
        func run(_ c: SIMD2<Float>, _ d: SIMD2<Float>, _ reach: Float) -> (from: Float, to: Float, score: Float) {
            var along: [(Float, Float)] = []
            for item in left {
                let v = item.p - c
                if abs(v.x * d.y - v.y * d.x) < reach { along.append((v.x * d.x + v.y * d.y, item.weight)) }
            }
            along.sort { $0.0 < $1.0 }
            var best: (from: Float, to: Float, score: Float) = (0, 0, 0)
            var i = 0
            while i < along.count {
                var j = i
                var steps = Set<Int>()
                while true {
                    steps.insert(Int((along[j].0 / 0.03).rounded(.down)))
                    if j + 1 < along.count && along[j + 1].0 - along[j].0 < 0.12 { j += 1 } else { break }
                }
                let score = Float(steps.count) * 0.03
                if score > best.score { best = (along[i].0, along[j].0, score) }
                i = j + 1
            }
            return best
        }
        for _ in 0..<80 {
            if left.count < 12 { break }
            var best: (c: SIMD2<Float>, d: SIMD2<Float>, score: Float) = (.zero, .zero, 0)
            for t in 0..<260 {
                let a = left[random(left.count)].p
                var d: SIMD2<Float>
                if t < 160 {
                    // A maioria das coisas segue os dois eixos principais.
                    d = t % 2 == 0 ? SIMD2<Float>(1, 0) : SIMD2<Float>(0, 1)
                } else {
                    let v = left[random(left.count)].p - a
                    let size = simd_length(v)
                    if size < 0.2 { continue }
                    d = v / size
                }
                var score = run(a, d, 0.025).score
                if t < 160 { score *= 1.1 }
                if score > best.score { best = (a, d, score) }
            }
            if best.score < 0.25 { break }
            // Ajusta a reta aos pontos do trecho e puxa para o eixo quando está quase nele.
            var c = best.c
            var d = best.d
            for _ in 0..<3 {
                let part = run(c, d, 0.03)
                var sum = SIMD2<Float>(0, 0), total: Float = 0
                var members: [(SIMD2<Float>, Float)] = []
                for item in left {
                    let v = item.p - c
                    let along = v.x * d.x + v.y * d.y
                    if abs(v.x * d.y - v.y * d.x) < 0.03 && along >= part.from && along <= part.to {
                        members.append((item.p, item.weight))
                        sum += item.p * item.weight
                        total += item.weight
                    }
                }
                if total == 0 { break }
                let mean = sum / total
                var xx: Float = 0, yy: Float = 0, xy: Float = 0
                for (p, w) in members {
                    let v = p - mean
                    xx += w * v.x * v.x
                    yy += w * v.y * v.y
                    xy += w * v.x * v.y
                }
                let angle = 0.5 * atan2(2 * xy, xx - yy)
                d = SIMD2<Float>(cos(angle), sin(angle))
                if abs(d.y) < 0.07 { d = SIMD2<Float>(1, 0) }
                if abs(d.x) < 0.07 { d = SIMD2<Float>(0, 1) }
                c = mean
            }
            let part = run(c, d, 0.03)
            if part.score >= 0.25 {
                var weights: [Float] = []
                for item in left {
                    let v = item.p - c
                    let along = v.x * d.x + v.y * d.y
                    if abs(v.x * d.y - v.y * d.x) < 0.03 && along >= part.from && along <= part.to {
                        weights.append(item.weight)
                    }
                }
                weights.sort()
                lines.append(Line(a: c + d * part.from, b: c + d * part.to,
                                  weight: weights.isEmpty ? 0 : weights[weights.count / 2]))
            }
            let before = left.count
            left.removeAll { item in
                let v = item.p - c
                let along = v.x * d.x + v.y * d.y
                return abs(v.x * d.y - v.y * d.x) < 0.06 && along >= part.from - 0.03 && along <= part.to + 0.03
            }
            if left.count == before { break }
        }
        // Fecha os cantos: estica a ponta até a reta vizinha quando falta pouco.
        let base = lines
        for i in lines.indices {
            for end in 0..<2 {
                let p = end == 0 ? base[i].a : base[i].b
                let d = simd_normalize(base[i].b - base[i].a)
                var near: Float = 0.15
                var target: SIMD2<Float>?
                for j in base.indices where j != i {
                    let e = simd_normalize(base[j].b - base[j].a)
                    let cross = d.x * e.y - d.y * e.x
                    if abs(cross) < 0.5 { continue }
                    let v = base[j].a - p
                    let t = (v.x * e.y - v.y * e.x) / cross
                    let hit = p + d * t
                    let along = simd_dot(hit - base[j].a, e)
                    if abs(t) < near && along > -0.15 && along < base[j].length + 0.15 {
                        near = abs(t)
                        target = hit
                    }
                }
                if let target {
                    if end == 0 { lines[i].a = target } else { lines[i].b = target }
                }
            }
        }
        return lines.filter { $0.length > 0.2 }
    }

    /// Separa as faces principais (paredes, tampos, chapas grandes) do que é detalhe ou repetido.
    private mutating func rank() {
        let strongest = faces.filter { $0.length > 0.5 }.map { $0.weight }.max() ?? 0
        let need = max(7, strongest * 0.35)
        let order = faces.indices.sorted { faces[$0].length * faces[$0].weight > faces[$1].length * faces[$1].weight }
        var kept: [Int] = []
        for i in order where faces[i].length >= 0.4 && faces[i].weight >= need {
            let line = faces[i]
            let d = simd_normalize(line.b - line.a)
            // Inclinada só vale como principal quando é bem marcada: costuma ser entulho alinhado por acaso.
            if min(abs(d.x), abs(d.y)) > 0.01 && line.weight < need * 1.7 { continue }
            var repeated = false
            for j in kept {
                let other = faces[j]
                let e = simd_normalize(other.b - other.a)
                if abs(d.x * e.y - d.y * e.x) > 0.17 { continue }
                let v = (line.a + line.b) / 2 - other.a
                if abs(v.x * e.y - v.y * e.x) > 0.09 { continue }
                let p = simd_dot(line.a - other.a, e), q = simd_dot(line.b - other.a, e)
                let shared = min(max(p, q), other.length) - max(min(p, q), 0)
                if shared > 0.4 * line.length { repeated = true }
            }
            if repeated { continue }
            faces[i].main = true
            kept.append(i)
        }
    }

    // MARK: - Contornos

    private func outlines(_ position: Float) -> [Shape] {
        // Regiões onde a superfície muda pouco de um ponto para o outro.
        var region = [Int32](repeating: -1, count: width * height)
        var groups: [[Int]] = []
        var stack: [Int] = []
        for start in depth.indices where region[start] < 0 && !depth[start].isNaN {
            let id = Int32(groups.count)
            var members: [Int] = []
            region[start] = id
            stack.append(start)
            while let i = stack.popLast() {
                members.append(i)
                let x = i % width, y = i / width
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    if nx < 0 || ny < 0 || nx >= width || ny >= height { continue }
                    let j = ny * width + nx
                    if region[j] < 0 && abs(depth[j] - depth[i]) < 0.02 {
                        region[j] = id
                        stack.append(j)
                    }
                }
            }
            groups.append(members)
        }
        let unit = cell * cell
        // Piso: a maior região baixa (planta). Nas outras vistas a referência é o próprio corte.
        var ground = position
        if plan {
            let sorted = depth.filter { !$0.isNaN }.sorted()
            guard !sorted.isEmpty else { return [] }
            let low = sorted[sorted.count / 50]
            let floor = groups.filter { depth[$0[$0.count / 2]] < low + 0.35 }.max { $0.count < $1.count }
            ground = floor.map { g in g.map { depth[$0] }.sorted()[g.count / 2] } ?? low
        }
        var out: [Shape] = []
        for members in groups where Float(members.count) * unit > 0.04 {
            let values = members.map { depth[$0] }.sorted()
            let level = plan ? values[values.count / 2] - ground : ground - values[values.count / 2]
            if plan && level < 0.10 { continue }
            var mask = Set(members)
            mask = grow(shrink(grow(mask, 2), 4), 2)   // fecha furos e tira fiapos
            guard let loop = border(mask), loop.count > 3 else { continue }
            let line = DrawingView.square(DrawingView.closed(loop, 0.05))
            if line.count < 3 { continue }
            // Escreve no ponto da região mais perto do centro dela.
            var center = SIMD2<Float>(0, 0)
            for i in members { center += SIMD2<Float>(Float(i % width), Float(i / width)) }
            center /= Float(members.count)
            let spot = members.min { a, b in
                simd_distance(SIMD2<Float>(Float(a % width), Float(a / width)), center)
                    < simd_distance(SIMD2<Float>(Float(b % width), Float(b / width)), center)
            } ?? members[0]
            out.append(Shape(outline: line, level: level,
                             place: origin + SIMD2<Float>(Float(spot % width), Float(spot / width)) * cell,
                             area: Float(members.count) * unit))
        }
        return out
    }

    private func grow(_ mask: Set<Int>, _ steps: Int) -> Set<Int> {
        var out = mask
        for _ in 0..<steps {
            var next = out
            for i in out {
                let x = i % width, y = i / width
                if x > 0 { next.insert(i - 1) }
                if x < width - 1 { next.insert(i + 1) }
                if y > 0 { next.insert(i - width) }
                if y < height - 1 { next.insert(i + width) }
            }
            out = next
        }
        return out
    }

    private func shrink(_ mask: Set<Int>, _ steps: Int) -> Set<Int> {
        var out = mask
        for _ in 0..<steps {
            let now = out
            out = now.filter { i in
                let x = i % width
                return x > 0 && x < width - 1 && now.contains(i - 1) && now.contains(i + 1)
                    && now.contains(i - width) && now.contains(i + width)
            }
        }
        return out
    }

    /// Maior contorno da região, pelas bordas das células.
    private func border(_ mask: Set<Int>) -> [SIMD2<Float>]? {
        // Cada canto aponta para o próximo, com a região sempre à esquerda.
        var next: [Int: [Int]] = [:]
        let row = width + 1
        for i in mask {
            let x = i % width, y = i / width
            let c = y * row + x
            if !mask.contains(i - width) || y == 0 { next[c, default: []].append(c + 1) }
            if !mask.contains(i + 1) || x == width - 1 { next[c + 1, default: []].append(c + 1 + row) }
            if !mask.contains(i + width) || y == height - 1 { next[c + 1 + row, default: []].append(c + row) }
            if !mask.contains(i - 1) || x == 0 { next[c + row, default: []].append(c) }
        }
        var best: [Int] = []
        for start in next.keys.sorted() {
            while let first = next[start]?.popLast() {
                var loop = [start]
                var current = first
                while current != start {
                    loop.append(current)
                    guard let step = next[current]?.popLast() else { break }
                    current = step
                }
                if loop.count > best.count { best = loop }
            }
        }
        if best.isEmpty { return nil }
        return best.map { origin + SIMD2<Float>(Float($0 % row), Float($0 / row)) * cell }
    }

    private static func closed(_ loop: [SIMD2<Float>], _ tolerance: Float) -> [SIMD2<Float>] {
        // Divide no ponto mais distante do primeiro, para simplificar as duas metades.
        var far = 0
        for i in loop.indices where simd_distance(loop[i], loop[0]) > simd_distance(loop[far], loop[0]) { far = i }
        let first = Section2D.simplify(Array(loop[0...far]), tolerance)
        let second = Section2D.simplify(Array(loop[far...]) + [loop[0]], tolerance)
        return first.dropLast() + second.dropLast()
    }

    /// Lados quase alinhados com os eixos ficam alinhados.
    private static func square(_ polygon: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var p = polygon
        for _ in 0..<2 {
            for i in p.indices {
                let j = (i + 1) % p.count
                let d = p[j] - p[i]
                let size = simd_length(d)
                if size < 0.12 { continue }
                if abs(d.y) < 0.17 * size {
                    let y = (p[i].y + p[j].y) / 2
                    p[i].y = y
                    p[j].y = y
                } else if abs(d.x) < 0.17 * size {
                    let x = (p[i].x + p[j].x) / 2
                    p[i].x = x
                    p[j].x = x
                }
            }
        }
        return p
    }

    // MARK: - Cotas

    /// Cota: linha, posição do texto e valor em mm.
    struct Dimension {
        let a: SIMD2<Float>
        let b: SIMD2<Float>
        let value: Int
        let upright: Bool
    }

    /// Medidas totais e das faces principais, sem uma escrever em cima da outra.
    var dimensions: [Dimension] {
        let strong = faces.filter { $0.main }.sorted { $0.length > $1.length }
        guard let first = strong.first else { return [] }
        var low = simd_min(first.a, first.b), high = simd_max(first.a, first.b)
        for l in strong {
            low = simd_min(low, simd_min(l.a, l.b))
            high = simd_max(high, simd_max(l.a, l.b))
        }
        func mm(_ v: Float) -> Int { Int((v * 1000).rounded()) }
        let edge = simd_min(low, origin), far = simd_max(high, origin + size)
        var out = [
            Dimension(a: SIMD2<Float>(low.x, edge.y - 0.25), b: SIMD2<Float>(high.x, edge.y - 0.25),
                      value: mm(high.x - low.x), upright: false),
            Dimension(a: SIMD2<Float>(edge.x - 0.25, low.y), b: SIMD2<Float>(edge.x - 0.25, high.y),
                      value: mm(high.y - low.y), upright: true)
        ]
        let middle = (edge + far) / 2
        var used: [(low: SIMD2<Float>, high: SIMD2<Float>)] = []
        for l in strong where l.length >= 0.5 {
            let d = simd_normalize(l.b - l.a)
            var n = SIMD2<Float>(-d.y, d.x)
            // Primeiro para dentro do desenho; se não couber, para fora.
            if simd_dot((l.a + l.b) / 2 - middle, n) > 0 { n = -n }
            for step in [Float(0.14), -0.14, 0.32, -0.32] {
                let p = l.a + n * step, q = l.b + n * step
                let pad = SIMD2<Float>(0.09, 0.09)
                let box = (low: simd_min(p, q) - pad, high: simd_max(p, q) + pad)
                var free = true
                for other in used where box.low.x < other.high.x && other.low.x < box.high.x
                    && box.low.y < other.high.y && other.low.y < box.high.y { free = false }
                if !free { continue }
                used.append(box)
                out.append(Dimension(a: p, b: q, value: mm(l.length), upright: abs(d.y) > 0.7))
                break
            }
        }
        return out
    }

    func label(_ shape: Shape) -> String {
        String(format: plan ? "h %.0f" : "prof %.0f", shape.level * 1000)
    }
}

// MARK: - DXF

extension DrawingView {
    /// Cores do CAD (10 a 249: matiz, brilho e saturação; 250 a 255: cinzas).
    private static let palette: [(code: Int, color: SIMD3<Float>)] = {
        var out: [(code: Int, color: SIMD3<Float>)] = []
        let bright: [Float] = [1, 0.74, 0.506, 0.408, 0.31]
        for code in 10..<250 {
            let hue = Float(code / 10 - 1) * 15 / 60
            let value = bright[(code % 10) / 2]
            let pale: Float = code % 2 == 1 ? 0.5 : 1
            func part(_ shift: Float) -> Float {
                let k = (shift + hue).truncatingRemainder(dividingBy: 6)
                return value - value * pale * max(0, min(min(k, 4 - k), 1))
            }
            out.append((code, SIMD3<Float>(part(5), part(3), part(1)) * 255))
        }
        for (i, g) in [Float(51), 91, 132, 173, 214, 255].enumerated() {
            out.append((250 + i, SIMD3<Float>(g, g, g)))
        }
        return out
    }()

    /// A imagem dentro do próprio DXF: retângulos cheios, escurecidos para as linhas aparecerem.
    private func photo() -> String {
        let step = max(2, Int((max(size.x, size.y) / 360 / cell).rounded(.up)))
        let columns = width / step, rows = height / step
        if columns == 0 || rows == 0 { return "" }
        var codes = [Int](repeating: 0, count: columns * rows)
        var cache: [Int: Int] = [:]
        for y in 0..<rows {
            for x in 0..<columns {
                var sum = SIMD3<Float>(0, 0, 0), count: Float = 0
                for dy in 0..<step {
                    for dx in 0..<step {
                        let i = (y * step + dy) * width + x * step + dx
                        if depth[i].isNaN { continue }
                        let c = pixels[i]
                        sum += SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))
                        count += 1
                    }
                }
                if count * 2 < Float(step * step) { continue }
                let mean = sum / count / 255
                // Clareia as sombras e segura os brancos, para sobrar contraste com as linhas.
                let c = SIMD3<Float>(pow(mean.x, 0.7), pow(mean.y, 0.7), pow(mean.z, 0.7)) * 185
                let key = Int(c.x / 8) * 1024 + Int(c.y / 8) * 32 + Int(c.z / 8)
                if let known = cache[key] {
                    codes[y * columns + x] = known
                    continue
                }
                var best = 250
                var near = Float.infinity
                for item in DrawingView.palette {
                    let gap = simd_length_squared(item.color - c)
                    if gap < near {
                        near = gap
                        best = item.code
                    }
                }
                cache[key] = best
                codes[y * columns + x] = best
            }
        }
        // Junta quadradinhos iguais em retângulos.
        var t = ""
        let unit = Float(step) * cell * 1000
        func n(_ v: Float) -> String { String(Int(v.rounded())) }
        for y in 0..<rows {
            for x in 0..<columns {
                let code = codes[y * columns + x]
                if code == 0 { continue }
                var w = 1
                while x + w < columns && codes[y * columns + x + w] == code { w += 1 }
                var h = 1
                grow: while y + h < rows {
                    for k in 0..<w where codes[(y + h) * columns + x + k] != code { break grow }
                    h += 1
                }
                for j in 0..<h {
                    for k in 0..<w { codes[(y + j) * columns + x + k] = 0 }
                }
                let x0 = n(origin.x * 1000 + Float(x) * unit), x1 = n(origin.x * 1000 + Float(x + w) * unit)
                let y0 = n(origin.y * 1000 + Float(y) * unit), y1 = n(origin.y * 1000 + Float(y + h) * unit)
                t += "0\nSOLID\n8\nFOTO\n62\n\(code)\n10\n\(x0)\n20\n\(y0)\n11\n\(x1)\n21\n\(y0)\n"
                t += "12\n\(x0)\n22\n\(y1)\n13\n\(x1)\n23\n\(y1)\n"
            }
        }
        return t
    }

    /// Em milímetros, com uma camada para cada coisa.
    func dxf(section: Section2D) -> Data {
        func n(_ v: Float) -> String { String(format: "%.1f", v) }
        var t = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n"
        // Cor negativa = camada desligada.
        let layers = [("FOTO", 8), ("FACES", 1), ("CONTORNOS", 4), ("ALTURAS", 3), ("COTAS", 2),
                      ("DETALHES", -9), ("CORTE_BRUTO", -8), ("MOLDURA", 8)]
        t += "0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLAYER\n70\n\(layers.count)\n"
        for (name, color) in layers { t += "0\nLAYER\n2\n\(name)\n70\n0\n62\n\(color)\n6\nCONTINUOUS\n" }
        t += "0\nENDTAB\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"

        func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ layer: String) {
            t += "0\nLINE\n8\n\(layer)\n10\n\(n(a.x * 1000))\n20\n\(n(a.y * 1000))\n30\n0.0\n"
            t += "11\n\(n(b.x * 1000))\n21\n\(n(b.y * 1000))\n31\n0.0\n"
        }
        func poly(_ points: [SIMD2<Float>], _ closed: Bool, _ layer: String, _ wide: Float) {
            t += "0\nPOLYLINE\n8\n\(layer)\n66\n1\n10\n0.0\n20\n0.0\n30\n0.0\n70\n\(closed ? 1 : 0)\n40\n\(n(wide))\n41\n\(n(wide))\n"
            for p in points { t += "0\nVERTEX\n8\n\(layer)\n10\n\(n(p.x))\n20\n\(n(p.y))\n30\n0.0\n" }
            t += "0\nSEQEND\n8\n\(layer)\n"
        }
        func text(_ value: String, _ p: SIMD2<Float>, _ size: Float, _ angle: Int, _ layer: String) {
            let x = n(p.x * 1000), y = n(p.y * 1000)
            t += "0\nTEXT\n8\n\(layer)\n10\n\(x)\n20\n\(y)\n30\n0.0\n40\n\(n(size))\n1\n\(value)\n50\n\(angle)\n"
            t += "72\n1\n73\n1\n11\n\(x)\n21\n\(y)\n31\n0.0\n"
        }

        t += photo()   // primeiro, para ficar atrás das linhas
        for f in faces { poly([f.a * 1000, f.b * 1000], false, f.main ? "FACES" : "DETALHES", f.main ? 30 : 0) }
        for s in shapes {
            let big = s.area > 0.15
            poly(s.outline.map { $0 * 1000 }, true, big ? "CONTORNOS" : "DETALHES", 0)
            text(label(s), s.place, 60, 0, big ? "ALTURAS" : "DETALHES")
        }
        for d in dimensions {
            line(d.a, d.b, "COTAS")
            let v = simd_normalize(d.b - d.a)
            let side = SIMD2<Float>(-v.y, v.x)
            let tick = simd_normalize(v + side) * 0.04
            for p in [d.a, d.b] { line(p - tick, p + tick, "COTAS") }
            let up = d.upright ? SIMD2<Float>(-0.03, 0) : SIMD2<Float>(0, 0.03)
            text("\(d.value)", (d.a + d.b) / 2 + up, 70, d.upright ? 90 : 0, "COTAS")
        }
        for l in section.lines { poly(l.points, l.closed, "CORTE_BRUTO", 0) }
        // Mesmo tamanho da imagem PNG, para encaixar no CAD.
        let c = origin, s = size
        poly([c, c + SIMD2<Float>(s.x, 0), c + s, c + SIMD2<Float>(0, s.y)].map { $0 * 1000 }, true, "MOLDURA", 0)
        t += "0\nENDSEC\n0\nEOF\n"
        return Data(t.utf8)
    }
}
