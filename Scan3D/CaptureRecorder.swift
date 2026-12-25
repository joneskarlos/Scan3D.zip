import ARKit
import Combine
import Vision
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

    init?(frame: ARFrame, photoWidth: Int) {
        guard let scene = frame.sceneDepth else { return nil }
        let image = frame.capturedImage
        let fullWidth = CVPixelBufferGetWidth(image)
        let fullHeight = CVPixelBufferGetHeight(image)
        let step = max(1, fullWidth / photoWidth)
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

    /// Cor entre os quatro pixels vizinhos.
    func smoothColor(_ x: Float, _ y: Float) -> SIMD3<UInt8> {
        let px = max(0, min(Float(width - 1), x - 0.5))
        let py = max(0, min(Float(height - 1), y - 0.5))
        let x0 = Int(px), y0 = Int(py)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let fx = px - Float(x0), fy = py - Float(y0)
        func at(_ u: Int, _ v: Int) -> SIMD3<Float> {
            let i = (v * width + u) * 3
            return SIMD3<Float>(Float(rgb[i]), Float(rgb[i + 1]), Float(rgb[i + 2]))
        }
        let top = at(x0, y0) * (1 - fx) + at(x1, y0) * fx
        let bottom = at(x0, y1) * (1 - fx) + at(x1, y1) * fx
        let mix = top * (1 - fy) + bottom * fy
        return SIMD3<UInt8>(UInt8(mix.x), UInt8(mix.y), UInt8(mix.z))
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
    @Published var located = false                 // posição reconhecida; já está gravando
    @Published var mapReady = false                // o local já pode ser reconhecido depois
    @Published var warning: String?
    @Published var recording = false               // gatilho
    @Published var centerDistance: Float?
    @Published var targetCounts: [String: Int] = [:]   // leituras de cada alvo
    static let enoughReadings = 5

    // Acessados somente dentro de "queue".
    private var keyframes: [Keyframe] = []
    private var sights: [Sight] = []
    private var active = false
    private var busy = false
    private var lastCenterTime: TimeInterval = 0
    private var quality = Quality.fullHD
    private var previousPose: (transform: simd_float4x4, time: TimeInterval)?
    private var lastTransform: simd_float4x4?
    private var lastTime: TimeInterval = 0
    private var photos = 0
    private var readings: [String: [SIMD3<Float>]] = [:]
    private var lastTargetTime: TimeInterval = 0
    private var wasLocated = false
    private var wasMapReady = false
    var pointMode = false

    // A nuvem é montada à parte, para não segurar os quadros da câmera.
    private let cloudQueue = DispatchQueue(label: "scan3d.nuvem", qos: .userInitiated)
    private var cloud = CloudBuilder(spacingMM: 10)

    /// Liga ou pausa a gravação. A câmera continua acompanhando a posição na pausa.
    func setRecording(_ on: Bool) {
        recording = on
        queue.async { self.active = on }
    }

    /// Fixa a qualidade antes da primeira gravação.
    func prepare(pointMode: Bool) {
        let chosen = Prefs.quality
        let spacing = Prefs.spacingMM
        queue.sync {
            self.pointMode = pointMode
            quality = chosen
        }
        cloudQueue.sync { cloud = CloudBuilder(spacingMM: spacing) }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard case .normal = frame.camera.trackingState else { return }
        if !wasLocated {
            wasLocated = true
            DispatchQueue.main.async { self.located = true }
        }
        let ready = frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
        if ready != wasMapReady {
            wasMapReady = ready
            DispatchQueue.main.async { self.mapReady = ready }
        }
        if frame.timestamp - lastTargetTime >= 0.3 {
            lastTargetTime = frame.timestamp
            readTargets(frame)
        }
        if frame.timestamp - lastCenterTime >= 0.2, let scene = frame.sceneDepth {
            lastCenterTime = frame.timestamp
            let d = CaptureRecorder.depth(scene, u: 0.5, v: 0.5)
            DispatchQueue.main.async { self.centerDistance = d }
        }
        let steady = isSteady(frame)
        guard active, steady, !busy else { return }
        let elapsed = frame.timestamp - lastTime
        let still = lastTransform.map { !moved($0, frame.camera.transform) } ?? false
        // Nuvem: até 10 leituras por segundo em movimento; parado, repete para tirar a média.
        if pointMode {
            if elapsed < (still ? 0.3 : 0.1) { return }
        } else if elapsed < 0.3 || still {
            return
        }
        guard let key = Keyframe(frame: frame, photoWidth: pointMode ? min(960, quality.photoWidth) : quality.photoWidth)
        else { return }
        lastTime = frame.timestamp
        lastTransform = frame.camera.transform
        photos += 1

        let range = Float(Prefs.maxRange)
        if pointMode {
            if keyframes.isEmpty { keyframes = [key] }   // para a miniatura
            let minimum = UInt8(Prefs.minConfidence)
            if !still || sights.isEmpty { addSight(key, range) }
            busy = true
            cloudQueue.async {
                self.cloud.add(key, range: range, minimum: minimum)
                let value = self.cloud.count
                self.queue.async { self.busy = false }
                DispatchQueue.main.async { self.count = value }
            }
        } else {
            keyframes.append(key)
            // Ao encher, descarta metade para continuar cobrindo o percurso todo.
            if keyframes.count > quality.maxPhotos { keyframes = CaptureRecorder.half(keyframes) }
            addSight(key, range)
            let value = photos
            DispatchQueue.main.async { self.count = value }
        }
    }

    private func addSight(_ key: Keyframe, _ range: Float) {
        sights.append(Sight(key, range: range))
        if sights.count > 1_000 { sights = CaptureRecorder.half(sights) }
    }

    /// Vistas gravadas até agora, para mostrar a cobertura.
    func sightList() -> [Sight] { queue.sync { sights } }

    private static func half<T>(_ list: [T]) -> [T] {
        list.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        var text: String?
        if case .limited(let reason) = camera.trackingState {
            switch reason {
            case .excessiveMotion: text = "Muito rápido. Mova mais devagar."
            case .insufficientFeatures: text = "Pouca luz ou parede lisa. Aponte para algo com detalhes."
            default: text = nil
            }
        }
        DispatchQueue.main.async { self.warning = text }
    }

    /// Recomeça do zero (usado quando o local não é reconhecido).
    func reset() {
        queue.sync {
            keyframes = []
            sights = []
            active = false
            lastTransform = nil
            photos = 0
            readings = [:]
            wasLocated = false
            wasMapReady = false
            previousPose = nil
        }
        cloudQueue.sync { cloud = CloudBuilder(spacingMM: Prefs.spacingMM) }
        count = 0
        recording = false
        located = false
        mapReady = false
        targetCounts = [:]
    }

    // MARK: - Alvos impressos (QR "SCAN3D-A", "SCAN3D-B"…)

    private func readTargets(_ frame: ARFrame) {
        guard let scene = frame.sceneDepth else { return }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.capturedImage, options: [:])
        guard (try? handler.perform([request])) != nil, let found = request.results, !found.isEmpty else { return }

        let size = frame.camera.imageResolution
        let k = frame.camera.intrinsics
        var changed = false
        for code in found {
            guard let text = code.payloadStringValue, text.hasPrefix("SCAN3D-") else { continue }
            let name = String(text.dropFirst(7))
            guard !name.isEmpty, let middle = CaptureRecorder.crossing(
                code.topLeft, code.bottomRight, code.topRight, code.bottomLeft) else { continue }
            // O Vision mede a partir do canto inferior; a câmera, do superior.
            let u = Float(middle.x)
            let v = 1 - Float(middle.y)
            guard let d = CaptureRecorder.depth(scene, u: u, v: v), d > 0.2, d < 3.5 else { continue }
            let px = u * Float(size.width)
            let py = v * Float(size.height)
            let local = SIMD4<Float>((px - k.columns.2.x) * d / k.columns.0.x,
                                     -(py - k.columns.2.y) * d / k.columns.1.y, -d, 1)
            let w = frame.camera.transform * local
            readings[name, default: []].append(SIMD3<Float>(w.x, w.y, w.z))
            changed = true
        }
        if changed {
            let counts = readings.mapValues { $0.count }
            DispatchQueue.main.async { self.targetCounts = counts }
        }
    }

    /// Cruzamento das diagonais: o centro verdadeiro do alvo, mesmo visto de lado.
    private static func crossing(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint? {
        let r = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let s = CGPoint(x: d.x - c.x, y: d.y - c.y)
        let cross = r.x * s.y - r.y * s.x
        if abs(cross) < 1e-9 { return nil }
        let t = ((c.x - a.x) * s.y - (c.y - a.y) * s.x) / cross
        return CGPoint(x: a.x + t * r.x, y: a.y + t * r.y)
    }

    /// Distância mediana do LiDAR em volta do ponto, só com leituras confiáveis.
    private static func depth(_ scene: ARDepthData, u: Float, v: Float) -> Float? {
        guard let conf = scene.confidenceMap else { return nil }
        let map = scene.depthMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        CVPixelBufferLockBaseAddress(conf, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(map, .readOnly)
            CVPixelBufferUnlockBaseAddress(conf, .readOnly)
        }
        guard let base = CVPixelBufferGetBaseAddress(map),
              let confBase = CVPixelBufferGetBaseAddress(conf) else { return nil }
        let w = CVPixelBufferGetWidth(map)
        let h = CVPixelBufferGetHeight(map)
        let row = CVPixelBufferGetBytesPerRow(map)
        let confRow = CVPixelBufferGetBytesPerRow(conf)
        let x = Int(u * Float(w))
        let y = Int(v * Float(h))
        var values: [Float] = []
        for j in (y - 2)...(y + 2) {
            for i in (x - 2)...(x + 2) {
                if i < 0 || j < 0 || i >= w || j >= h { continue }
                let level = confBase.advanced(by: j * confRow + i).assumingMemoryBound(to: UInt8.self).pointee
                if level < 2 { continue }
                values.append(base.advanced(by: j * row + i * 4).assumingMemoryBound(to: Float32.self).pointee)
            }
        }
        if values.count < 13 { return nil }
        values.sort()
        return values[values.count / 2]
    }

    /// Posição de cada alvo: mediana das leituras. Alvo que "mudou de lugar" fica de fora.
    func targets() -> [String: SIMD3<Float>] {
        queue.sync {
            var result: [String: SIMD3<Float>] = [:]
            for (name, list) in readings where list.count >= CaptureRecorder.enoughReadings {
                let half = list.count / 2
                let p = SIMD3<Float>(list.map { $0.x }.sorted()[half],
                                     list.map { $0.y }.sorted()[half],
                                     list.map { $0.z }.sorted()[half])
                let spread = list.map { simd_distance($0, p) }.sorted()[half]
                if spread < 0.08 { result[name] = p }
            }
            return result
        }
    }

    /// Foto tirada com o celular girando ou andando rápido sai tremida; melhor esperar a próxima.
    private func isSteady(_ frame: ARFrame) -> Bool {
        let now = frame.camera.transform
        defer { previousPose = (now, frame.timestamp) }
        guard let last = previousPose, frame.timestamp > last.time else { return true }
        let seconds = Float(frame.timestamp - last.time)
        let a = last.transform
        let turn = acos(max(-1, min(1, simd_dot(
            SIMD3<Float>(a.columns.2.x, a.columns.2.y, a.columns.2.z),
            SIMD3<Float>(now.columns.2.x, now.columns.2.y, now.columns.2.z))))) / seconds
        let speed = simd_distance(SIMD3<Float>(a.columns.3.x, a.columns.3.y, a.columns.3.z),
                                  SIMD3<Float>(now.columns.3.x, now.columns.3.y, now.columns.3.z)) / seconds
        return turn < 0.8 && speed < 0.8
    }

    private func moved(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool {
        let p = SIMD3<Float>(a.columns.3.x, a.columns.3.y, a.columns.3.z)
        let q = SIMD3<Float>(b.columns.3.x, b.columns.3.y, b.columns.3.z)
        let f = SIMD3<Float>(a.columns.2.x, a.columns.2.y, a.columns.2.z)
        let g = SIMD3<Float>(b.columns.2.x, b.columns.2.y, b.columns.2.z)
        return simd_distance(p, q) > 0.08 || simd_dot(f, g) < 0.985
    }

    func result() -> (frames: [Keyframe], cloud: MeshData, photos: Int, sights: [Sight]) {
        let data = cloudQueue.sync { cloud.mesh() }
        return queue.sync { (keyframes, data, photos, sights) }
    }

    /// Dá a cada vértice a cor da foto em que ele aparece melhor: de perto, de frente e sem obstrução.
    static func colorize(_ mesh: inout MeshData, with frames: [Keyframe]) {
        if frames.isEmpty { return }
        let vertices = mesh.vertices
        let normals = mesh.normals()
        let gains = exposure(vertices, normals, frames)
        let total = vertices.count
        var colors = [SIMD3<UInt8>](repeating: SIMD3(150, 150, 150), count: total)
        var quality = [Float](repeating: 10, count: total)   // 10 = não visto
        let block = 8_192
        colors.withUnsafeMutableBufferPointer { output in
            quality.withUnsafeMutableBufferPointer { rating in
            let out = UnsafeSendable(output)
            let notes = UnsafeSendable(rating)
            DispatchQueue.concurrentPerform(iterations: (total + block - 1) / block) { part in
                for i in (part * block)..<min(total, (part + 1) * block) {
                    let p = vertices[i]
                    let n = normals[i]
                    // As duas melhores fotos, para a troca de uma para outra ser gradual.
                    var best = Float.greatestFiniteMagnitude
                    var second = Float.greatestFiniteMagnitude
                    var chosen = -1
                    var other = -1
                    var spot = SIMD2<Float>(0, 0)
                    var spare = SIMD2<Float>(0, 0)
                    for f in 0..<frames.count {
                        guard let hit = project(p, n, frames[f]) else { continue }
                        if hit.score < best {
                            second = best
                            other = chosen
                            spare = spot
                            best = hit.score
                            chosen = f
                            spot = hit.spot
                        } else if hit.score < second {
                            second = hit.score
                            other = f
                            spare = hit.spot
                        }
                    }
                    if chosen >= 0 {
                        var color = shade(frames[chosen].smoothColor(spot.x, spot.y), gains[chosen])
                        // Meio a meio no empate; só a melhor quando a outra é 10% pior.
                        let share = max(0, 0.5 - (second / best - 1) * 5)
                        if other >= 0 && share > 0 {
                            color = color * (1 - share) + shade(frames[other].smoothColor(spare.x, spare.y), gains[other]) * share
                        }
                        let c = simd_clamp(color, SIMD3<Float>(0, 0, 0), SIMD3<Float>(255, 255, 255))
                        out.value[i] = SIMD3<UInt8>(UInt8(c.x), UInt8(c.y), UInt8(c.z))
                        notes.value[i] = min(best, 10)
                    }
                }
            }
            }
        }
        mesh.colors = colors
        mesh.quality = quality
    }

    private static func shade(_ c: SIMD3<UInt8>, _ gain: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z)) * gain
    }

    /// Correção de brilho e tom de cada foto, para o mesmo lugar ter a mesma cor em todas.
    static func exposure(_ vertices: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ frames: [Keyframe]) -> [SIMD3<Float>] {
        var gain = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: frames.count)   // em logaritmo
        var seen: [[(frame: Int, color: SIMD3<Float>)]] = []
        for i in stride(from: 0, to: vertices.count, by: max(1, vertices.count / 5_000)) {
            var list: [(frame: Int, color: SIMD3<Float>)] = []
            for f in frames.indices {
                guard let hit = project(vertices[i], normals[i], frames[f]), hit.score < 8 else { continue }
                let c = frames[f].smoothColor(hit.spot.x, hit.spot.y)
                // Estourado ou preto não diz nada sobre a exposição.
                if min(c.x, c.y, c.z) < 12 || max(c.x, c.y, c.z) > 245 { continue }
                list.append((f, SIMD3<Float>(log(Float(c.x)), log(Float(c.y)), log(Float(c.z)))))
            }
            if list.count > 1 { seen.append(list) }
        }
        if seen.isEmpty { return gain.map { _ in SIMD3<Float>(1, 1, 1) } }
        for _ in 0..<60 {
            var sum = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: frames.count)
            var weight = [Float](repeating: 3, count: frames.count)   // puxa de leve para "sem correção"
            for list in seen {
                let mean = list.reduce(SIMD3<Float>(0, 0, 0)) { $0 + $1.color + gain[$1.frame] } / Float(list.count)
                for item in list {
                    let e = mean - item.color - gain[item.frame]
                    // Reflexo e sombra que se move pesam pouco.
                    let w = 1 / (1 + simd_length_squared(e) / 0.04)
                    sum[item.frame] += (mean - item.color) * w
                    weight[item.frame] += w
                }
            }
            for f in frames.indices { gain[f] = sum[f] / weight[f] }
        }
        let middle = gain.reduce(SIMD3<Float>(0, 0, 0), +) / Float(frames.count)
        return gain.map { g in
            let v = simd_clamp(g - middle, SIMD3<Float>(-0.7, -0.7, -0.7), SIMD3<Float>(0.7, 0.7, 0.7))
            return SIMD3<Float>(exp(v.x), exp(v.y), exp(v.z))
        }
    }

    private static func project(_ p: SIMD3<Float>, _ n: SIMD3<Float>,
                                _ key: Keyframe) -> (score: Float, spot: SIMD2<Float>)? {
        let c = key.inverse * SIMD4<Float>(p.x, p.y, p.z, 1)
        let z = -c.z
        if z < 0.1 { return nil }
        let x = key.fx * c.x / z + key.cx
        let y = -key.fy * c.y / z + key.cy
        if x < 0 || y < 0 || x >= Float(key.width) || y >= Float(key.height) { return nil }
        let du = min(key.depthWidth - 1, Int(x * Float(key.depthWidth) / Float(key.width)))
        let dv = min(key.depthHeight - 1, Int(y * Float(key.depthHeight) / Float(key.height)))
        if abs(key.depth[dv * key.depthWidth + du] - z) > 0.05 + 0.02 * z { return nil }
        let dx = x / Float(key.width) - 0.5
        let dy = y / Float(key.height) - 0.5
        let eye = SIMD3<Float>(key.transform.columns.3.x, key.transform.columns.3.y, key.transform.columns.3.z) - p
        let facing = abs(simd_dot(eye, n)) / max(simd_length(eye), 0.001)
        let score = z * (1 + 2 * (dx * dx + dy * dy)) / max(0.2, facing)
        return (score, SIMD2<Float>(x, y))
    }
}

/// Cada bloco escreve em posições diferentes, por isso pode ser usado em paralelo.
struct UnsafeSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
