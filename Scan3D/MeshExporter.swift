import ARKit

/// Gera OBJ (metros, eixo Y para cima) e STL binário (milímetros, eixo Z para cima).
enum MeshExporter {
    static func export(_ anchors: [ARMeshAnchor], to folder: URL) throws {
        var vertices: [SIMD3<Float>] = []
        var faces: [SIMD3<Int>] = []

        for anchor in anchors {
            let geometry = anchor.geometry
            let base = vertices.count

            let source = geometry.vertices
            for i in 0..<source.count {
                let p = source.buffer.contents()
                    .advanced(by: source.offset + source.stride * i)
                    .assumingMemoryBound(to: (Float, Float, Float).self).pointee
                let world = anchor.transform * SIMD4<Float>(p.0, p.1, p.2, 1)
                vertices.append(SIMD3(world.x, world.y, world.z))
            }

            let element = geometry.faces
            for f in 0..<element.count {
                func index(_ k: Int) -> Int {
                    let offset = (f * element.indexCountPerPrimitive + k) * element.bytesPerIndex
                    let value = element.buffer.contents().advanced(by: offset)
                        .assumingMemoryBound(to: UInt32.self).pointee
                    return base + Int(value)
                }
                faces.append(SIMD3(index(0), index(1), index(2)))
            }
        }

        var obj = ""
        for v in vertices { obj += "v \(v.x) \(v.y) \(v.z)\n" }
        for f in faces { obj += "f \(f.x + 1) \(f.y + 1) \(f.z + 1)\n" }
        try obj.write(to: folder.appendingPathComponent("modelo.obj"), atomically: true, encoding: .utf8)

        try stl(vertices, faces).write(to: folder.appendingPathComponent("modelo_mm.stl"), options: .atomic)
    }

    private static func stl(_ vertices: [SIMD3<Float>], _ faces: [SIMD3<Int>]) -> Data {
        var data = Data(count: 80)
        var count = UInt32(faces.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }

        func append(_ v: SIMD3<Float>) {
            for value in [v.x, v.y, v.z] {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }
        func convert(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, -v.z, v.y) * 1000 }

        for f in faces {
            let a = convert(vertices[f.x]), b = convert(vertices[f.y]), c = convert(vertices[f.z])
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            append(length > 0 ? cross / length : .zero)
            append(a); append(b); append(c)
            data.append(contentsOf: [0, 0])
        }
        return data
    }
}
