import Foundation
import simd

/// O que fazer onde duas partes mostram a mesma superfície.
enum OverlapRule: String, CaseIterable, Identifiable {
    case best, first, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .best: return "Melhor vista"
        case .first: return "Pela ordem"
        case .all: return "Manter tudo"
        }
    }
}

/// Decide, na área em comum, qual parte fica. Trabalha com as partes já posicionadas.
final class OverlapCleaner: @unchecked Sendable {
    private struct Side {
        let points: [SIMD3<Float>]
        let normals: [SIMD3<Float>?]
        let grid: Registration.Grid
        let score: [SIMD4<Int32>: SIMD2<Float>]   // soma e contagem por região e direção; menor é melhor
        var alive: [Bool]
    }

    private static let region: Float = 0.15
    private let rule: OverlapRule
    private let reach: Float
    private var sides: [Side]

    /// "quality" vem do escaneamento: distância da câmera, pior quando vista de lado.
    /// Se alguma parte não tiver, compara a irregularidade da superfície.
    init(_ parts: [[SIMD3<Float>]], quality: [[Float]], rule: OverlapRule, reach: Float) {
        let known = zip(parts, quality).allSatisfy { !$0.isEmpty && $0.count == $1.count }
        self.rule = rule
        self.reach = reach
        sides = parts.indices.map { OverlapCleaner.prepare(parts[$0], known ? quality[$0] : nil, reach: reach) }
        if rule == .all { return }
        for k in sides.indices {
            // As partes anteriores já foram decididas; das seguintes vale a superfície inteira.
            let mask = keep(sides[k].points, of: k, settling: true)
            sides[k].alive = mask
        }
    }

    /// Diz quais pontos da parte "k" ficam. Serve também para a versão detalhada da mesma parte.
    func keep(_ points: [SIMD3<Float>], of k: Int) -> [Bool] { keep(points, of: k, settling: false) }

    private func keep(_ points: [SIMD3<Float>], of k: Int, settling: Bool) -> [Bool] {
        var result = [Bool](repeating: true, count: points.count)
        if rule == .all || points.isEmpty { return result }
        let sides = self.sides
        let block = 4_096
        result.withUnsafeMutableBufferPointer { output in
            let out = UnsafeSendable(output)
            DispatchQueue.concurrentPerform(iterations: (points.count + block - 1) / block) { part in
                for i in (part * block)..<min(points.count, (part + 1) * block) {
                    out.value[i] = !sides.indices.contains { other in
                        other != k && self.replaced(points[i], k, other, sides)
                    }
                }
            }
        }
        return result
    }

    /// A parte "other" mostra esta mesma superfície e tem preferência aqui?
    private func replaced(_ p: SIMD3<Float>, _ k: Int, _ other: Int, _ sides: [Side]) -> Bool {
        if rule == .first && other > k { return false }
        let side = sides[other]
        guard let j = side.grid.nearest(to: p, within: reach) else { return false }
        let i = sides[k].grid.nearest(to: p, within: 0.05)
        if rule == .best {
            // Mesmo lugar e mesma direção para as duas partes; assim a decisão é igual dos dois lados.
            let mine = i.flatMap { sides[k].normals[$0] }
            let shared = other < k ? (side.normals[j] ?? mine) : (mine ?? side.normals[j])
            if !prefers(other, over: k, at: (p + side.points[j]) / 2, facing: shared, sides) { return false }
        }
        // Uma parte anterior só substitui onde ela mesma ficou; assim não se abre buraco.
        if other < k && !side.alive[j] { return false }
        let gap = simd_distance(side.points[j], p)
        if gap < 0.025 { return true }
        // Mais afastada: só se for a mesma superfície deslocada, e não outro objeto ao lado.
        guard let n = side.normals[j] else { return false }
        if let i, let m = sides[k].normals[i] {
            if abs(simd_dot(n, m)) < 0.85 { return false }
        } else {
            return false
        }
        // O vizinho precisa estar de frente, não na beirada da superfície.
        return abs(simd_dot(side.points[j] - p, n)) > gap * 0.7
    }

    private func prefers(_ other: Int, over k: Int, at p: SIMD3<Float>, facing n: SIMD3<Float>?,
                         _ sides: [Side]) -> Bool {
        let axis = OverlapCleaner.axis(n)
        let mine = OverlapCleaner.value(sides[k], p, axis)
        let theirs = OverlapCleaner.value(sides[other], p, axis)
        // Empate técnico fica com a que foi escolhida antes, para não virar uma colcha de retalhos.
        if abs(mine - theirs) <= 0.10 * min(mine, theirs) { return other < k }
        return theirs < mine
    }

    /// Para que lado a superfície olha, em 5 grupos: deitada ou em pé em 4 direções.
    private static func axis(_ n: SIMD3<Float>?) -> Int32 {
        guard let n else { return -1 }
        if abs(n.y) > 0.7 { return 0 }
        let angle = atan2(n.z, n.x) + .pi          // sentido não importa: volta a cada 180 graus
        return 1 + Int32((angle / (.pi / 4)).rounded()) % 4
    }

    /// Nota da região, interpolada entre as células vizinhas.
    private static func value(_ side: Side, _ p: SIMD3<Float>, _ axis: Int32) -> Float {
        let q = p / region - 0.5
        let base = SIMD3<Float>(q.x.rounded(.down), q.y.rounded(.down), q.z.rounded(.down))
        let f = q - base
        var total = SIMD2<Float>(0, 0)
        for i in 0..<8 {
            let o = SIMD3<Int32>(Int32(i & 1), Int32((i >> 1) & 1), Int32((i >> 2) & 1))
            let w = (o.x == 0 ? 1 - f.x : f.x) * (o.y == 0 ? 1 - f.y : f.y) * (o.z == 0 ? 1 - f.z : f.z)
            let key = SIMD4<Int32>(Int32(base.x) + o.x, Int32(base.y) + o.y, Int32(base.z) + o.z, axis)
            if let cell = side.score[key] { total += cell * (w + 0.001) }
        }
        return total.y > 0 ? total.x / total.y : 1_000
    }

    private static func prepare(_ all: [SIMD3<Float>], _ quality: [Float]?, reach: Float) -> Side {
        let points = Registration.thin(all, cell: 0.02)
        let grid = Registration.Grid(points, cell: max(0.05, reach))
        var normals = [SIMD3<Float>?](repeating: nil, count: points.count)
        var rough = [Float](repeating: 0, count: points.count)
        let block = 1_024
        normals.withUnsafeMutableBufferPointer { first in
            rough.withUnsafeMutableBufferPointer { second in
                let n = UnsafeSendable(first)
                let r = UnsafeSendable(second)
                DispatchQueue.concurrentPerform(iterations: (points.count + block - 1) / block) { part in
                    for i in (part * block)..<min(points.count, (part + 1) * block) {
                        let near = grid.neighbors(of: points[i], within: 0.09).map { points[$0] }
                        let fit = Registration.surface(near)
                        n.value[i] = fit.normal
                        r.value[i] = fit.thickness
                    }
                }
            }
        }
        var score: [SIMD4<Int32>: SIMD2<Float>] = [:]
        func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>?, _ value: Float) {
            let c = Registration.Grid.key(p, region)
            score[SIMD4<Int32>(c.x, c.y, c.z, axis(n)), default: SIMD2<Float>(0, 0)] += SIMD2<Float>(value, 1)
        }
        if let quality {
            for (p, value) in zip(all, quality) {
                let i = grid.nearest(to: p, within: 0.05)
                add(p, i.flatMap { normals[$0] }, min(value, 10))
            }
        } else {
            for i in points.indices { add(points[i], normals[i], rough[i]) }
        }
        return Side(points: points, normals: normals, grid: grid, score: score,
                    alive: [Bool](repeating: true, count: points.count))
    }
}
