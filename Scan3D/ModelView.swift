import SwiftUI
import SceneKit

/// Cena pronta para exibição e medição. Unidades em metros.
final class ViewerModel: @unchecked Sendable {
    let scene: SCNScene
    var cloud: [SIMD3<Float>] = []   // usado para medir nuvem de pontos
    var surface: [SIMD3<Float>] = []   // pontos usados para medir entre objetos
    var summary = ""

    init?(folder: URL) {
        let cloudFile = folder.appendingPathComponent("nuvem.ply")
        let meshFile = folder.appendingPathComponent("modelo.ply")
        let detailed = MeshData(plyAt: ScanStore.visualFile(folder))
        if let data = MeshData(plyAt: cloudFile), !data.vertices.isEmpty {
            scene = ViewerModel.build(data)
            cloud = data.vertices
            surface = data.vertices
            summary = "\(data.vertices.count) pontos"
        } else if let data = detailed ?? MeshData(plyAt: meshFile), !data.faces.isEmpty {
            scene = ViewerModel.build(data)
            surface = data.vertices
            summary = "\(data.vertices.count) vértices  \(data.faces.count) faces"
        } else {
            let files = ScanStore.models(in: folder)
            guard let source = files.first(where: { $0.pathExtension.lowercased() == "usdz" })
                    ?? files.first(where: { $0.pathExtension.lowercased() == "obj" }),
                  let loaded = try? SCNScene(url: source) else { return nil }
            scene = loaded
            surface = MeshData(sceneAt: source)?.vertices ?? []
            let info = ScanStore.info(folder)
            if let v = info.vertices, let f = info.faces { summary = "\(v) vértices  \(f) faces" }
        }
    }

    private static func build(_ mesh: MeshData) -> SCNScene {
        let positions = mesh.vertices.map { SCNVector3($0.x, $0.y, $0.z) }
        var sources = [SCNGeometrySource(vertices: positions)]
        var colors: [Float] = []
        colors.reserveCapacity(mesh.colors.count * 3)
        // O SceneKit espera cor linear; sem esta conversão a imagem sai lavada.
        let linear: [Float] = (0..<256).map { value in
            let c = Float(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        for c in mesh.colors {
            colors.append(linear[Int(c.x)])
            colors.append(linear[Int(c.y)])
            colors.append(linear[Int(c.z)])
        }
        sources.append(SCNGeometrySource(
            data: colors.withUnsafeBufferPointer { Data(buffer: $0) },
            semantic: .color, vectorCount: mesh.colors.count, usesFloatComponents: true,
            componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))

        let element: SCNGeometryElement
        if mesh.faces.isEmpty {
            let indices = (0..<Int32(mesh.vertices.count)).map { $0 }
            element = SCNGeometryElement(indices: indices, primitiveType: .point)
            element.pointSize = mesh.vertices.count > 400_000 ? 0.007 : 0.012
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
    var area: Float = 0                             // raio analisado em volta de cada toque
    var labels: [String: SIMD3<Float>] = [:]        // pontos de ligação, com o nome ao lado
    var box: CutBox? = nil                          // caixa de recorte ou plano de corte
    var view: ViewRequest? = nil                    // vista pedida pelo menu
    var onMark: ((SIMD3<Float>) -> Void)? = nil     // preenchido durante a marcação

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = model.scene
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.backgroundColor = UIColor(white: 0.12, alpha: 1)
        view.antialiasingMode = .multisampling4X
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        if view.scene !== model.scene { view.scene = model.scene }
        context.coordinator.apply(self.view, to: view)
        context.coordinator.drawMarks(in: model.scene, view: view)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: ModelView
        private let marks = SCNNode()
        private var lastView: UUID?
        private var lastCamera: SCNNode?

        init(_ parent: ModelView) { self.parent = parent }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard parent.measuring || parent.onMark != nil, let view = gesture.view as? SCNView else { return }
            let location = gesture.location(in: view)
            guard let hit = pick(location, in: view) else { return }
            if let onMark = parent.onMark {
                onMark(hit)
                return
            }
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

        /// Posiciona a câmera sem perspectiva, para as linhas paralelas ficarem paralelas.
        func apply(_ request: ViewRequest?, to view: SCNView) {
            guard let request, request.id != lastView else { return }
            lastView = request.id
            let box = request.box
            let axes = CutBox.axes(box.yaw)
            let up = SIMD3<Float>(0, 1, 0)
            let from: SIMD3<Float>
            var head = up
            switch request.kind {
            case .isometric: from = simd_normalize(axes.x + axes.z + up)
            case .top:
                from = up
                head = -axes.z
            case .front: from = axes.z
            case .side: from = axes.x
            }
            let size = max(0.1, simd_length(box.high - box.low))
            let camera = SCNCamera()
            camera.usesOrthographicProjection = true
            camera.orthographicScale = Double(size * 0.55)
            camera.automaticallyAdjustsZRange = true
            let node = SCNNode()
            node.camera = camera
            node.simdPosition = box.center + from * size * 1.5
            node.simdLook(at: box.center, up: head, localFront: SIMD3<Float>(0, 0, -1))
            lastCamera?.removeFromParentNode()
            view.scene?.rootNode.addChildNode(node)
            lastCamera = node
            view.pointOfView = node
            let c = box.center
            view.defaultCameraController.target = SCNVector3(c.x, c.y, c.z)
        }

        private func draw(_ box: CutBox) {
            let size = box.high - box.low
            let shape = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0)
            let glass = paint()
            glass.transparency = 0.15
            glass.isDoubleSided = true
            shape.firstMaterial = glass
            let node = SCNNode(geometry: shape)
            node.name = "marca"
            node.simdPosition = box.center
            node.simdOrientation = simd_quatf(angle: box.yaw, axis: SIMD3<Float>(0, 1, 0))
            node.renderingOrder = 98

            let h = size / 2
            let corners = (0..<8).map { i in
                SCNVector3(i & 1 == 0 ? -h.x : h.x, i & 2 == 0 ? -h.y : h.y, i & 4 == 0 ? -h.z : h.z)
            }
            let pairs: [Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 0, 2, 1, 3, 4, 6, 5, 7, 0, 4, 1, 5, 2, 6, 3, 7]
            let edges = SCNGeometry(sources: [SCNGeometrySource(vertices: corners)],
                                    elements: [SCNGeometryElement(indices: pairs, primitiveType: .line)])
            edges.firstMaterial = paint()
            let frame = SCNNode(geometry: edges)
            frame.name = "marca"
            frame.renderingOrder = 99
            node.addChildNode(frame)
            marks.addChildNode(node)
        }

        func drawMarks(in scene: SCNScene, view: SCNView) {
            if marks.parent !== scene.rootNode {
                marks.removeFromParentNode()
                scene.rootNode.addChildNode(marks)
            }
            marks.childNodes.forEach { $0.removeFromParentNode() }
            if let box = parent.box { draw(box) }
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
            if parent.area > 0 {
                for p in parent.points {
                    let ball = SCNSphere(radius: CGFloat(parent.area))
                    let glass = paint()
                    glass.transparency = 0.25
                    ball.firstMaterial = glass
                    let node = SCNNode(geometry: ball)
                    node.name = "marca"
                    node.simdPosition = p
                    node.renderingOrder = 99
                    marks.addChildNode(node)
                }
            }
            for (name, p) in parent.labels {
                let sphere = SCNSphere(radius: radius)
                sphere.firstMaterial = paint()
                let dot = SCNNode(geometry: sphere)
                dot.name = "marca"
                dot.simdPosition = p
                dot.renderingOrder = 100
                marks.addChildNode(dot)

                let text = SCNText(string: name, extrusionDepth: 0)
                text.font = UIFont.boldSystemFont(ofSize: 10)
                text.flatness = 0.3
                text.firstMaterial = paint()
                let label = SCNNode(geometry: text)
                label.name = "marca"
                let scale = size * 0.004
                label.simdScale = SIMD3<Float>(scale, scale, scale)
                label.simdPosition = p + SIMD3<Float>(0, Float(radius) * 1.5, 0)
                label.constraints = [SCNBillboardConstraint()]
                label.renderingOrder = 100
                marks.addChildNode(label)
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

/// Vista pronta. Cada pedido tem um id, para a câmera só mudar quando se toca no menu.
struct ViewRequest {
    enum Kind { case isometric, top, front, side }
    let id = UUID()
    let kind: Kind
    let box: CutBox
}
