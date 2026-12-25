import Foundation
import simd

/// Medida entre dois objetos quaisquer, a partir da área tocada em cada um.
/// Unidades em metros, Y para cima. Serve para parede, máquina, tubo, viga ou piso.
struct SurfaceMeasure {
    enum Kind {
        case faceToFace      // duas superfícies planas e paralelas
        case faceToObject    // uma plana; no outro lado, o ponto mais próximo dela
        case direct          // nenhuma superfície plana que sirva de referência
    }

    let kind: Kind
    let value: Float         // a medida principal
    let low: Float           // variação dentro da área tocada
    let high: Float
    let direct: Float        // de um toque ao outro
    let horizontal: Float
    let vertical: Float
    let angle: Float?        // entre as duas superfícies, em graus

    private struct Patch {
        let points: [SIMD3<Float>]
        let center: SIMD3<Float>
        let normal: SIMD3<Float>?   // só quando a área é plana
    }

    /// "radius" é o raio da área analisada em volta de cada toque.
    init(from a: SIMD3<Float>, to b: SIMD3<Float>, in points: [SIMD3<Float>], radius: Float) {
        let d = b - a
        direct = simd_length(d)
        vertical = abs(d.y)
        horizontal = (d.x * d.x + d.z * d.z).squareRoot()

        // As duas áreas não podem se misturar.
        let reach = min(radius, direct * 0.45)
        let one = SurfaceMeasure.patch(a, points, reach)
        let two = SurfaceMeasure.patch(b, points, reach)

        if let n = one.normal, let m = two.normal {
            let turn = acos(min(1, abs(simd_dot(n, m)))) * 180 / .pi
            // Lado a lado no mesmo plano não é distância entre faces.
            if turn <= 10, abs(simd_dot(simd_normalize(d), n)) > 0.35 {
                // Distância de cada ponto ao plano da outra superfície, nos dois sentidos.
                let far = two.points.map { abs(simd_dot($0 - one.center, n)) }.sorted()
                let near = one.points.map { abs(simd_dot($0 - two.center, m)) }.sorted()
                kind = .faceToFace
                value = (SurfaceMeasure.part(far, 0.5) + SurfaceMeasure.part(near, 0.5)) / 2
                low = min(SurfaceMeasure.part(far, 0.1), SurfaceMeasure.part(near, 0.1))
                high = max(SurfaceMeasure.part(far, 0.9), SurfaceMeasure.part(near, 0.9))
                angle = turn
                return
            }
        }
        // Uma face plana de referência: a que está mais de frente para o outro objeto.
        let along = simd_normalize(d)
        let options = [(one, two), (two, one)].compactMap { pair -> (Patch, Patch, Float)? in
            guard let n = pair.0.normal else { return nil }
            return (pair.0, pair.1, abs(simd_dot(n, along)))
        }
        if let best = options.max(by: { $0.2 < $1.2 }), best.2 > 0.7, let n = best.0.normal, best.1.points.count >= 20 {
            let gaps = best.1.points.map { abs(simd_dot($0 - best.0.center, n)) }.sorted()
            kind = .faceToObject
            // 3% em vez do mínimo, para um ponto solto não mandar na medida.
            value = SurfaceMeasure.part(gaps, 0.03)
            low = gaps[0]
            high = SurfaceMeasure.part(gaps, 0.10)
            angle = nil
            return
        }
        kind = .direct
        value = direct
        low = direct
        high = direct
        angle = nil
    }

    private static func part(_ sorted: [Float], _ f: Float) -> Float {
        sorted[Int((Float(sorted.count - 1) * f).rounded())]
    }

    private static func patch(_ p: SIMD3<Float>, _ points: [SIMD3<Float>], _ reach: Float) -> Patch {
        let limit = reach * reach
        let all = points.filter { simd_distance_squared($0, p) <= limit }
        let whole = Patch(points: all, center: p, normal: nil)
        if all.count < 20 { return whole }

        // Começa perto do toque e cresce, ficando só com o que segue o mesmo plano.
        let ordered = all.sorted { simd_distance_squared($0, p) < simd_distance_squared($1, p) }
        var chosen = Array(ordered.prefix(max(12, ordered.count / 4)))
        var center = p
        var normal = SIMD3<Float>(0, 1, 0)
        for _ in 0..<6 {
            guard let fit = plane(chosen) else { return whole }
            center = fit.center
            normal = fit.normal
            chosen = all.filter { abs(simd_dot($0 - center, normal)) < 0.015 }
            if chosen.count < 12 { return whole }
        }
        // Plana de verdade: a maior parte da área segue o plano e ele se estende para os dois lados.
        let share = Float(chosen.count) / Float(all.count)
        if share < 0.6 { return whole }
        let away = chosen.map { $0 - center }.map { simd_length($0 - normal * simd_dot($0, normal)) }.sorted()
        if part(away, 0.9) < reach * 0.4 { return whole }
        // Curva (tubo, tanque): o afastamento cresce para um lado só, do meio para as bordas.
        let inner = chosen.filter { simd_distance($0, center) < reach * 0.4 }.map { simd_dot($0 - center, normal) }.sorted()
        let outer = chosen.filter { simd_distance($0, center) > reach * 0.7 }.map { simd_dot($0 - center, normal) }.sorted()
        if inner.count > 10, outer.count > 10, abs(part(inner, 0.5) - part(outer, 0.5)) > max(0.004, reach * 0.06) {
            return whole
        }
        return Patch(points: chosen, center: center, normal: normal)
    }

    private static func plane(_ points: [SIMD3<Float>]) -> (center: SIMD3<Float>, normal: SIMD3<Float>)? {
        let center = points.reduce(SIMD3<Float>(0, 0, 0), +) / Float(points.count)
        var xx: Float = 0, xy: Float = 0, xz: Float = 0, yy: Float = 0, yz: Float = 0, zz: Float = 0
        for p in points {
            let d = p - center
            xx += d.x * d.x; xy += d.x * d.y; xz += d.x * d.z
            yy += d.y * d.y; yz += d.y * d.z; zz += d.z * d.z
        }
        guard let normal = Registration.flatNormal(xx: xx, xy: xy, xz: xz, yy: yy, yz: yz, zz: zz, limit: 0.15)
        else { return nil }
        return (center, normal)
    }
}
