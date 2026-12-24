import ARKit
import Combine
import UIKit

/// Uma foto reduzida, com a posição da câmera e o mapa de profundidade.
struct Keyframe {
    let transform: simd_float4x4
    let inverse: simd_float4x4
    let fx: Float, fy: Float, cx: Float, cy: Float
    let width: Int, height: Int
    let rgb: [UInt8]
    let depth: [Float]
    let confidence: [UInt8]
    let depthWidth: Int, depthHeight: Int

    init?(frame: ARFrame) {
        guard let scene = frame.sceneDepth else { return nil }
        let image = frame.capturedImage
        let fullWidth = CVPixelBufferGetWidth(image)
        let fullHeight = CVPixelBufferGetHeight(image)
        let step = max(1, fullWidth / 640)
        let w = fullWidth / step
        let h = fullHeight / step

        // Converte YCbCr para RGB, já reduzindo.
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(image, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(image, 1) else { return nil }
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let cRow = CVPixelBufferGetBytesPerRowOfPlane(image, 1)
        let yPointer = yBase.assumingMemoryBound(to: UInt8.self)
        let cPointer = cBase.assumingMemoryBound(to: UInt8.self)
        var pixels = [UInt8](repeating: 0, count: w * h * 3)
        for row in 0..<h {
            let sy = row * step
            for column in 0..<w {
                let sx = column * step
                let y = Float(yPointer[sy * yRow + sx])
                let offset = (sy / 2) * cRow + (sx / 2) * 2
                let cb = Float(cPointer[offset]) - 128
                let cr = Float(cPointer[offset + 1]) - 128
                let i = (row * w + column) * 3
                pixels[i] = UInt8(max(0, min(255, y + 1.402 * cr)))
                pixels[i + 1] = UInt8(max(0, min(255, y - 0.344 * cb - 0.714 * cr)))
                pixels[i + 2] = UInt8(max(0, min(255, y + 1.772 * cb)))
            }
        }

        // Profundidade e confiança do LiDAR.
        let map = scene.depthMap
        let dw = CVPixelBufferGetWidth(map)
        let dh = CVPixelBufferGetHeight(map)
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let dBase = CVPixelBufferGetBaseAddress(map) else { return nil }
        let dRow = CVPixelBufferGetBytesPerRow(map)
        var values = [Float](repeating: 0, count: dw * dh)
        for row in 0..<dh {
            let line = dBase.advanced(by: row * dRow).assumingMemoryBound(to: Float32.self)
            for column in 0..<dw { values[row * dw + column] = line[column] }
        }
        var levels = [UInt8](repeating: 2, count: dw * dh)
        if let conf = scene.confidenceMap {
            CVPixelBufferLockBaseAddress(conf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
            if let base = CVPixelBufferGetBaseAddress(conf) {
                let bytes = CVPixelBufferGetBytesPerRow(conf)
                for row in 0..<dh {
                    let line = base.advanced(by: row * bytes).assumingMemoryBound(to: UInt8.self)
                    for column in 0..<dw { levels[row * dw + column] = line[column] }
                }
            }
        }

        let k = frame.camera.intrinsics
        let scale = 1 / Float(step)
        transform = frame.camera.transform
        inverse = frame.camera.transform.inverse
        fx = k.columns.0.x * scale
        fy = k.columns.1.y * scale
        cx = k.columns.2.x * scale
        cy = k.columns.2.y * scale
        width = w
        height = h
        rgb = pixels
        depth = values
        confidence = levels
        depthWidth = dw
        depthHeight = dh
    }

    func color(x: Int, y: Int) -> SIMD3<UInt8> {
        let i = (y * width + x) * 3
        return SIMD3(rgb[i], rgb[i + 1], rgb[i + 2])
    }

    var image: UIImage? {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = rgb[i * 3]
            rgba[i * 4 + 1] = rgb[i * 3 + 1]
            rgba[i * 4 + 2] = rgb[i * 3 + 2]
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true,
                               intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .right)   // sensor deitado, app em pé
    }
}

/// Recebe os quadros da câmera durante o escaneamento.
final class CaptureRecorder: NSObject, ARSessionDelegate, ObservableObject {
    let queue = DispatchQueue(label: "scan3d.captura")
    @Published var count = 0

    // Acessados somente dentro de "queue".
    private var keyframes: [Keyframe] = []
    private var cloud: [SIMD3<Int32>: (SIMD3<Float>, SIMD3<UInt8>)] = [:]
    private var lastTransform: simd_float4x4?
    private var lastTime: TimeInterval = 0
    private var photos = 0
    var pointMode = false

    private let maxFrames = 150
    private let maxPoints = 1_500_000

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let interval: TimeInterval = pointMode ? 0.15 : 0.4
        guard frame.timestamp - lastTime >= interval, case .normal = frame.camera.trackingState else { return }
        if let last = lastTransform, !moved(last, frame.camera.transform) { return }
        guard let key = Keyframe(frame: frame) else { return }
        lastTime = frame.timestamp
        lastTransform = frame.camera.transform
        photos += 1

        if pointMode {
            add(points: key)
            if keyframes.isEmpty { keyframes = [key] }   // para a miniatura
        } else {
            keyframes.append(key)
            // Ao encher, descarta metade para continuar cobrindo o percurso todo.
            if keyframes.count > maxFrames {
                keyframes = keyframes.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element }
            }
        }
        let value = pointMode ? cloud.count : photos
        DispatchQueue.main.async { self.count = value }
    }

    private func moved(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool {
        let p = SIMD3<Float>(a.columns.3.x, a.columns.3.y, a.columns.3.z)
        let q = SIMD3<Float>(b.columns.3.x, b.columns.3.y, b.columns.3.z)
        let f = SIMD3<Float>(a.columns.2.x, a.columns.2.y, a.columns.2.z)
        let g = SIMD3<Float>(b.columns.2.x, b.columns.2.y, b.columns.2.z)
        return simd_distance(p, q) > 0.08 || simd_dot(f, g) < 0.985
    }

    private func add(points key: Keyframe) {
        let minimum = UInt8(Prefs.minConfidence)
        let range = Float(Prefs.maxRange)
        let cell = Float(Prefs.spacingMM) / 1000
        let sx = Float(key.width) / Float(key.depthWidth)
        let sy = Float(key.height) / Float(key.depthHeight)
        for v in 0..<key.depthHeight {
            for u in 0..<key.depthWidth {
                if cloud.count >= maxPoints { return }
                let i = v * key.depthWidth + u
                let d = key.depth[i]
                if !(d > 0.1 && d <= range) || key.confidence[i] < minimum { continue }
                let px = (Float(u) + 0.5) * sx
                let py = (Float(v) + 0.5) * sy
                let local = SIMD4<Float>((px - key.cx) * d / key.fx, -(py - key.cy) * d / key.fy, -d, 1)
                let w = key.transform * local
                let p = SIMD3<Float>(w.x, w.y, w.z)
                let id = SIMD3<Int32>(Int32((p.x / cell).rounded(.down)),
                                      Int32((p.y / cell).rounded(.down)),
                                      Int32((p.z / cell).rounded(.down)))
                if cloud[id] == nil {
                    let color = key.color(x: min(key.width - 1, Int(px)), y: min(key.height - 1, Int(py)))
                    cloud[id] = (p, color)
                }
            }
        }
    }

    func result() -> (frames: [Keyframe], cloud: MeshData, photos: Int) {
        queue.sync {
            var data = MeshData()
            for (_, value) in cloud {
                data.vertices.append(value.0)
                data.colors.append(value.1)
            }
            return (keyframes, data, photos)
        }
    }

    /// Dá a cada vértice a cor da foto em que ele aparece melhor (mais perto e sem obstrução).
    static func colorize(_ mesh: inout MeshData, with frames: [Keyframe]) {
        if frames.isEmpty { return }
        var best = [Float](repeating: .greatestFiniteMagnitude, count: mesh.vertices.count)
        var colors = [SIMD3<UInt8>](repeating: SIMD3(150, 150, 150), count: mesh.vertices.count)
        for key in frames {
            for (i, p) in mesh.vertices.enumerated() {
                let c = key.inverse * SIMD4<Float>(p.x, p.y, p.z, 1)
                let z = -c.z
                if z < 0.1 { continue }
                let x = key.fx * c.x / z + key.cx
                let y = -key.fy * c.y / z + key.cy
                if x < 0 || y < 0 || x >= Float(key.width) || y >= Float(key.height) { continue }
                let du = Int(x * Float(key.depthWidth) / Float(key.width))
                let dv = Int(y * Float(key.depthHeight) / Float(key.height))
                let seen = key.depth[dv * key.depthWidth + du]
                if abs(seen - z) > 0.05 + 0.02 * z { continue }
                let dx = x / Float(key.width) - 0.5
                let dy = y / Float(key.height) - 0.5
                let score = z * (1 + 2 * (dx * dx + dy * dy))
                if score < best[i] {
                    best[i] = score
                    colors[i] = key.color(x: Int(x), y: Int(y))
                }
            }
        }
        mesh.colors = colors
    }
}
