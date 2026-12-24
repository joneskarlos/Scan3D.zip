import ARKit
import SceneKit

/// Malha (ou nuvem de pontos, quando não há faces). Unidades: metros, eixo Y para cima.
struct MeshData {
    var vertices: [SIMD3<Float>] = []
    var colors: [SIMD3<UInt8>] = []   // vazio = sem cor
    var faces: [SIMD3<Int32>] = []

    init() {}

    init(anchors: [ARMeshAnchor]) {
        for anchor in anchors {
            let geometry = anchor.geometry
            let base = Int32(vertices.count)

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
                func index(_ k: Int) -> Int32 {
                    let offset = (f * element.indexCountPerPrimitive + k) * element.bytesPerIndex
                    let value = element.buffer.contents().advanced(by: offset)
                        .assumingMemoryBound(to: UInt32.self).pointee
                    return base + Int32(value)
                }
                faces.append(SIMD3(index(0), index(1), index(2)))
            }
        }
    }

    /// Une vértices repetidos (grade de 2 mm) e, opcionalmente, remove pedaços pequenos.
    mutating func weld(removePiecesUnder minimum: Int) {
        var map: [SIMD3<Int32>: Int32] = [:]
        var newVertices: [SIMD3<Float>] = []
        var remap = [Int32](repeating: 0, count: vertices.count)
        for (i, v) in vertices.enumerated() {
            let key = SIMD3<Int32>(Int32((v.x * 500).rounded()),
                                   Int32((v.y * 500).rounded()),
                                   Int32((v.z * 500).rounded()))
            if let found = map[key] {
                remap[i] = found
            } else {
                let next = Int32(newVertices.count)
                map[key] = next
                remap[i] = next
                newVertices.append(v)
            }
        }
        var newFaces: [SIMD3<Int32>] = []
        for f in faces {
            let n = SIMD3<Int32>(remap[Int(f.x)], remap[Int(f.y)], remap[Int(f.z)])
            if n.x != n.y && n.y != n.z && n.x != n.z { newFaces.append(n) }
        }

        var parent = Array(0..<newVertices.count)
        func root(_ i: Int) -> Int {
            var x = i
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }
        for f in newFaces {
            let a = root(Int(f.x))
            parent[root(Int(f.y))] = a
            parent[root(Int(f.z))] = a
        }
        var size = [Int](repeating: 0, count: newVertices.count)
        for f in newFaces { size[root(Int(f.x))] += 1 }
        let kept = newFaces.filter { size[root(Int($0.x))] >= minimum }
        if !kept.isEmpty { newFaces = kept }

        var used = [Int32](repeating: -1, count: newVertices.count)
        vertices = []
        faces = []
        for f in newFaces {
            var out = SIMD3<Int32>(0, 0, 0)
            for k in 0..<3 {
                let old = Int(f[k])
                if used[old] < 0 {
                    used[old] = Int32(vertices.count)
                    vertices.append(newVertices[old])
                }
                out[k] = used[old]
            }
            faces.append(out)
        }
        colors = []
    }

    // MARK: - PLY (binário, com cor)

    func ply() -> Data {
        var header = "ply\nformat binary_little_endian 1.0\nelement vertex \(vertices.count)\n"
        header += "property float x\nproperty float y\nproperty float z\n"
        header += "property uchar red\nproperty uchar green\nproperty uchar blue\n"
        header += "element face \(faces.count)\nproperty list uchar int vertex_indices\nend_header\n"
        var data = Data(header.utf8)
        for (i, v) in vertices.enumerated() {
            for value in [v.x, v.y, v.z] {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
            let c = colors.isEmpty ? SIMD3<UInt8>(180, 180, 180) : colors[i]
            data.append(contentsOf: [c.x, c.y, c.z])
        }
        for f in faces {
            data.append(3)
            for value in [f.x, f.y, f.z] {
                var bits = value.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }
        return data
    }

    /// Lê apenas os PLY gravados por este app.
    init?(plyAt url: URL) {
        guard let data = try? Data(contentsOf: url),
              let end = data.range(of: Data("end_header\n".utf8)) else { return nil }
        let header = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var vertexCount = 0
        var faceCount = 0
        for line in header.split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 3 && parts[0] == "element" {
                if parts[1] == "vertex" { vertexCount = Int(parts[2]) ?? 0 }
                if parts[1] == "face" { faceCount = Int(parts[2]) ?? 0 }
            }
        }
        var offset = end.upperBound - data.startIndex
        guard data.count >= offset + vertexCount * 15 + faceCount * 13 else { return nil }
        var v: [SIMD3<Float>] = []
        var c: [SIMD3<UInt8>] = []
        var f: [SIMD3<Int32>] = []
        data.withUnsafeBytes { raw in
            for _ in 0..<vertexCount {
                let x = raw.loadUnaligned(fromByteOffset: offset, as: Float.self)
                let y = raw.loadUnaligned(fromByteOffset: offset + 4, as: Float.self)
                let z = raw.loadUnaligned(fromByteOffset: offset + 8, as: Float.self)
                v.append(SIMD3(x, y, z))
                c.append(SIMD3(raw[offset + 12], raw[offset + 13], raw[offset + 14]))
                offset += 15
            }
            for _ in 0..<faceCount {
                let a = raw.loadUnaligned(fromByteOffset: offset + 1, as: Int32.self)
                let b = raw.loadUnaligned(fromByteOffset: offset + 5, as: Int32.self)
                let d = raw.loadUnaligned(fromByteOffset: offset + 9, as: Int32.self)
                f.append(SIMD3(a, b, d))
                offset += 13
            }
        }
        vertices = v
        colors = c
        faces = f
    }

    // MARK: - Exportações

    /// OBJ em metros, Y para cima, com cor por vértice quando houver.
    func obj() -> Data {
        var text = ""
        for (i, v) in vertices.enumerated() {
            if colors.isEmpty {
                text += "v \(v.x) \(v.y) \(v.z)\n"
            } else {
                let c = colors[i]
                text += "v \(v.x) \(v.y) \(v.z) \(Float(c.x) / 255) \(Float(c.y) / 255) \(Float(c.z) / 255)\n"
            }
        }
        for f in faces { text += "f \(f.x + 1) \(f.y + 1) \(f.z + 1)\n" }
        return Data(text.utf8)
    }

    /// Milímetros, Z para cima.
    private func cad(_ i: Int32) -> SIMD3<Float> {
        let v = vertices[Int(i)]
        return SIMD3<Float>(v.x, -v.z, v.y) * 1000
    }

    func stl() -> Data {
        var data = Data(count: 80)
        var count = UInt32(faces.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }

        func append(_ v: SIMD3<Float>) {
            for value in [v.x, v.y, v.z] {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }

        for f in faces {
            let a = cad(f.x), b = cad(f.y), c = cad(f.z)
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            append(length > 0 ? cross / length : SIMD3<Float>(0, 0, 0))
            append(a)
            append(b)
            append(c)
            data.append(contentsOf: [0, 0])
        }
        return data
    }

    /// DXF com faces 3D, unidade declarada em milímetros.
    func dxf() -> Data {
        var text = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n"
        text += "0\nSECTION\n2\nENTITIES\n"
        for f in faces {
            text += "0\n3DFACE\n8\nSCAN\n"
            let points = [cad(f.x), cad(f.y), cad(f.z), cad(f.z)]
            for (k, p) in points.enumerated() {
                text += "1\(k)\n\(p.x)\n2\(k)\n\(p.y)\n3\(k)\n\(p.z)\n"
            }
        }
        text += "0\nENDSEC\n0\nEOF\n"
        return Data(text.utf8)
    }

    /// Nuvem em texto: X Y Z R G B (milímetros, Z para cima).
    func xyz() -> Data {
        var text = ""
        for i in 0..<vertices.count {
            let p = cad(Int32(i))
            let c = colors.isEmpty ? SIMD3<UInt8>(180, 180, 180) : colors[i]
            text += "\(p.x) \(p.y) \(p.z) \(c.x) \(c.y) \(c.z)\n"
        }
        return Data(text.utf8)
    }

    // MARK: - Leitura de USDZ / OBJ (para converter o modo Objeto)

    init?(sceneAt url: URL) {
        guard let scene = try? SCNScene(url: url) else { return nil }
        var v: [SIMD3<Float>] = []
        var f: [SIMD3<Int32>] = []
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry,
                  let source = geometry.sources(for: .vertex).first,
                  source.bytesPerComponent == 4 else { return }
            let base = Int32(v.count)
            let transform = node.simdWorldTransform
            source.data.withUnsafeBytes { raw in
                for i in 0..<source.vectorCount {
                    let o = source.dataOffset + source.dataStride * i
                    let p = SIMD4<Float>(raw.loadUnaligned(fromByteOffset: o, as: Float.self),
                                         raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                         raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self), 1)
                    let w = transform * p
                    v.append(SIMD3(w.x, w.y, w.z))
                }
            }
            for element in geometry.elements where element.primitiveType == .triangles {
                let width = element.bytesPerIndex
                element.data.withUnsafeBytes { raw in
                    func index(_ n: Int) -> Int32 {
                        if width == 2 { return Int32(raw.loadUnaligned(fromByteOffset: n * 2, as: UInt16.self)) }
                        if width == 1 { return Int32(raw[n]) }
                        return Int32(raw.loadUnaligned(fromByteOffset: n * 4, as: UInt32.self))
                    }
                    // Índices intercalados (um por canal) são tratados pelo passo "channels".
                    let total = element.data.count / width
                    let channels = max(1, total / max(1, element.primitiveCount * 3))
                    for t in 0..<element.primitiveCount {
                        let s = t * 3 * channels
                        f.append(SIMD3(base + index(s), base + index(s + channels), base + index(s + 2 * channels)))
                    }
                }
            }
        }
        guard !f.isEmpty else { return nil }
        vertices = v
        faces = f
    }
}
