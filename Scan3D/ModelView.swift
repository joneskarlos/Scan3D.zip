import SwiftUI
import SceneKit

/// Cena pronta para exibição e medição. Unidades em metros.
final class ViewerModel: @unchecked Sendable {
    let scene: SCNScene
    var cloud: [SIMD3<Float>] = []   // usado para medir nuvem de pontos
    var summary = ""

    init?(folder: URL) {
        let cloudFile = folder.appendingPathComponent("nuvem.ply")
        let meshFile = folder.appendingPathComponent("modelo.ply")
        if let data = MeshData(plyAt: cloudFile), !data.vertices.isEmpty {
            scene = ViewerModel.build(data)
            cloud = data.vertices
            summary = "\(data.vertices.count) pontos"
        } else if let data = MeshData(plyAt: meshFile), !data.faces.isEmpty {
            scene = ViewerModel.build(data)
            summary = "\(data.vertices.count) vértices  \(data.faces.count) faces"
        } else {
            let files = ScanStore.models(in: folder)
            guard let source = files.first(where: { $0.pathExtension.lowercased() == "usdz" })
                    ?? files.first(where: { $0.pathExtension.lowercased() == "obj" }),
                  let loaded = try? SCNScene(url: source) else { return nil }
            scene = loaded
            let info = ScanStore.info(folder)
            if let v = info.vertices, let f = info.faces { summary = "\(v) vértices  \(f) faces" }
        }
    }

    private static func build(_ mesh: MeshData) -> SCNScene {
        let positions = mesh.vertices.map { SCNVector3($0.x, $0.y, $0.z) }
        var sources = [SCNGeometrySource(vertices: positions)]
        var colors: [Float] = []
        colors.reserveCapacity(mesh.colors.count * 3)
        for c in mesh.colors {
            colors.append(Float(c.x) / 255)
            colors.append(Float(c.y) / 255)
            colors.append(Float(c.z) / 255)
        }
        sources.append(SCNGeometrySource(
            data: colors.withUnsafeBufferPointer { Data(buffer: $0) },
            semantic: .color, vectorCount: mesh.colors.count, usesFloatComponents: true,
            componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))

        let element: SCNGeometryElement
        if mesh.faces.isEmpty {
            let indices = (0..<Int32(mesh.vertices.count)).map { $0 }
            element = SCNGeometryElement(indices: indices, primitiveType: .point)
            element.pointSize = 0.01
            element.minimumPointScreenSpaceRadius = 1.5
            element.maximumPointScreenSpaceRadius = 6
        } else {
            var indices: [Int32] = []
            indices.reserveCapacity(mesh.faces.count * 3)
            for f in mesh.faces {
                indices.append(f.x)
                indices.append(f.y)
                indices.append(f.z)
            }
            element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        }
        let geometry = SCNGeometry(sources: sources, elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.isDoubleSided = true
        geometry.materials = [material]
        let scene = SCNScene()
        scene.rootNode.addChildNode(SCNNode(geometry: geometry))
        return scene
    }
}

struct ModelView: UIViewRepresentable {
    let model: ViewerModel
    let measuring: Bool
    @Binding var points: [SIMD3<Float>]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = model.scene
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.backgroundColor = UIColor.secondarySystemBackground
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.drawMarks(in: model.scene, view: view)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: ModelView
        private let marks = SCNNode()

        init(_ parent: ModelView) { self.parent = parent }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard parent.measuring, let view = gesture.view as? SCNView else { return }
            let location = gesture.location(in: view)
            guard let hit = pick(location, in: view) else { return }
            if parent.points.count >= 2 { parent.points = [] }
            parent.points.append(hit)
        }

        private func pick(_ location: CGPoint, in view: SCNView) -> SIMD3<Float>? {
            if parent.model.cloud.isEmpty {
                let options: [SCNHitTestOption: Any] = [
                    .searchMode: SCNHitTestSearchMode.all.rawValue,
                    .backFaceCulling: false
                ]
                let hits = view.hitTest(location, options: options)
                guard let hit = hits.first(where: { $0.node.name != "marca" }) else { return nil }
                let p = hit.worldCoordinates
                return SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
            }
            // Nuvem: escolhe o ponto mais próximo da linha de visada.
            let near = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 0))
            let far = view.unprojectPoint(SCNVector3(Float(location.x), Float(location.y), 1))
            let origin = SIMD3<Float>(Float(near.x), Float(near.y), Float(near.z))
            let end = SIMD3<Float>(Float(far.x), Float(far.y), Float(far.z))
            let direction = simd_normalize(end - origin)
            var best: SIMD3<Float>?
            var bestScore: Float = 0.02
            for p in parent.model.cloud {
                let v = p - origin
                let along = simd_dot(v, direction)
                if along <= 0 { continue }
                let score = simd_length(v - direction * along) / along + along * 0.00005
                if score < bestScore {
                    bestScore = score
                    best = p
                }
            }
            return best
        }

        func drawMarks(in scene: SCNScene, view: SCNView) {
            if marks.parent == nil { scene.rootNode.addChildNode(marks) }
            marks.childNodes.forEach { $0.removeFromParentNode() }
            let (low, high) = scene.rootNode.boundingBox
            let size = max(Float(high.x - low.x), Float(high.y - low.y), Float(high.z - low.z))
            let radius = CGFloat(max(0.001, size * 0.006))
            for p in parent.points {
                let sphere = SCNSphere(radius: radius)
                sphere.firstMaterial = paint()
                let node = SCNNode(geometry: sphere)
                node.name = "marca"
                node.simdPosition = p
                node.renderingOrder = 100
                marks.addChildNode(node)
            }
            if parent.points.count == 2 {
                let line = SCNGeometry(
                    sources: [SCNGeometrySource(vertices: parent.points.map { SCNVector3($0.x, $0.y, $0.z) })],
                    elements: [SCNGeometryElement(indices: [Int32(0), Int32(1)], primitiveType: .line)])
                line.firstMaterial = paint()
                let node = SCNNode(geometry: line)
                node.name = "marca"
                node.renderingOrder = 100
                marks.addChildNode(node)
            }
        }

        private func paint() -> SCNMaterial {
            let material = SCNMaterial()
            material.diffuse.contents = UIColor.cyan
            material.lightingModel = .constant
            material.readsFromDepthBuffer = false
            return material
        }
    }
}
