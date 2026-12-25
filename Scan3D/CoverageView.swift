import ARKit
import RealityKit
import UIKit

/// Mostra ao vivo o que já foi gravado: imagem normal com a malha branca por cima.
/// O que ainda falta, ou está fora do alcance, fica azulado.
@MainActor final class CoverageView {
    private struct Piece {
        let anchor: ARMeshAnchor
        let version: Int     // quanto já se tinha gravado quando foi desenhada
        let turn: Int        // vez em que foi desenhada
        let holder: Entity
    }

    private weak var arView: ARView?
    private weak var recorder: CaptureRecorder?
    private let world = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
    private let eye = AnchorEntity(.camera)
    private var pieces: [UUID: Piece] = [:]
    private var timer: Timer?
    private var working = false
    private var turn = 0
    private var round = 0          // descarta resultados de antes de um recomeço

    var visible = true {
        didSet { refresh() }
    }

    func start(_ arView: ARView, _ recorder: CaptureRecorder) {
        self.arView = arView
        self.recorder = recorder
        arView.scene.addAnchor(world)
        arView.scene.addAnchor(eye)
        eye.addChild(CoverageView.veil())
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func reset() {
        round += 1
        pieces.values.forEach { $0.holder.removeFromParent() }
        pieces = [:]
    }

    /// Esfera azul em volta da câmera. A malha já gravada fica na frente dela e a esconde.
    private static func veil() -> Entity {
        var material = UnlitMaterial(color: UIColor(red: 0.18, green: 0.25, blue: 0.75, alpha: 1))
        material.blending = .transparent(opacity: .init(floatLiteral: 0.45))
        let ball = ModelEntity(mesh: .generateSphere(radius: 30), materials: [material])
        ball.scale = SIMD3<Float>(-1, 1, 1)   // vira as faces para dentro
        return ball
    }

    private func refresh() {
        let on = visible && (recorder?.located ?? false)
        eye.isEnabled = on
        world.isEnabled = on
    }

    private func step() {
        refresh()
        guard visible, !working, let recorder, recorder.located,
              let frame = arView?.session.currentFrame else { return }
        let t = frame.camera.transform.columns.3
        let position = SIMD3<Float>(t.x, t.y, t.z)
        let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }

        // Peças que o ARKit retirou.
        let alive = Set(anchors.map { $0.identifier })
        for id in pieces.keys where !alive.contains(id) {
            pieces[id]?.holder.removeFromParent()
            pieces[id] = nil
        }

        let version = recorder.count
        if version == 0 { return }
        func distance(_ a: ARMeshAnchor) -> Float {
            let c = a.transform.columns.3
            return simd_distance(SIMD3<Float>(c.x, c.y, c.z), position)
        }
        // Só o que mudou, começando pelo que espera há mais tempo e está mais perto.
        let pending = anchors.filter { a in
            guard let old = pieces[a.identifier] else { return true }
            return old.anchor !== a || (old.version != version && distance(a) < 6)
        }
        .sorted { a, b in
            let first = pieces[a.identifier]?.turn ?? -1
            let second = pieces[b.identifier]?.turn ?? -1
            return first == second ? distance(a) < distance(b) : first < second
        }
        .prefix(8)
        if pending.isEmpty { return }

        working = true
        turn += 1
        let batch = Array(pending)
        let current = round
        Task.detached(priority: .utility) {
            let sights = recorder.sightList()
            let shapes = batch.map { anchor -> (ARMeshAnchor, MeshDescriptor, MeshDescriptor)? in
                var mesh = MeshData(anchors: [anchor])
                mesh.keep(seenBy: sights)
                if mesh.faces.isEmpty { return nil }
                let normals = mesh.normals()
                let indices = mesh.faces.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }
                var solid = MeshDescriptor()
                solid.positions = MeshBuffers.Positions(mesh.vertices)
                solid.primitives = .triangles(indices)
                // Linhas um pouco à frente, para não piscar contra a própria superfície.
                var wire = MeshDescriptor()
                wire.positions = MeshBuffers.Positions(zip(mesh.vertices, normals).map { $0 + $1 * 0.004 })
                wire.primitives = .triangles(indices)
                return (anchor, solid, wire)
            }
            await MainActor.run {
                if current == self.round {
                    for (anchor, shape) in zip(batch, shapes) {
                        self.show(anchor, shape.map { ($0.1, $0.2) }, version)
                    }
                }
                self.working = false
            }
        }
    }

    private func show(_ anchor: ARMeshAnchor, _ shape: (MeshDescriptor, MeshDescriptor)?, _ count: Int) {
        let holder = Entity()
        if let shape, let solid = try? MeshResource.generate(from: [shape.0]) {
            holder.addChild(ModelEntity(mesh: solid, materials: [OcclusionMaterial()]))
            if #available(iOS 18.0, *), let wire = try? MeshResource.generate(from: [shape.1]) {
                var lines = UnlitMaterial(color: .white)
                lines.triangleFillMode = .lines
                lines.blending = .transparent(opacity: .init(floatLiteral: 0.6))
                holder.addChild(ModelEntity(mesh: wire, materials: [lines]))
            }
        }
        pieces[anchor.identifier]?.holder.removeFromParent()
        world.addChild(holder)
        pieces[anchor.identifier] = Piece(anchor: anchor, version: count, turn: turn, holder: holder)
    }
}
