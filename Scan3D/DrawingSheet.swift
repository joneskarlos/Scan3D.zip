import UIKit

/// Prancha A3 em PDF, em escala: imagem, linhas, alturas e cotas.
extension DrawingView {
    func sheet(title: String) -> Data {
        let page = CGSize(width: 420, height: 297)      // mm
        let margin: CGFloat = 12
        let footer: CGFloat = 16
        let mm: CGFloat = 72 / 25.4                     // pontos por mm
        let low = CGPoint(x: CGFloat(origin.x) - 0.45, y: CGFloat(origin.y) - 0.45)
        let wide = CGFloat(size.x) + 0.6
        let tall = CGFloat(size.y) + 0.6
        let roomX = page.width - 2 * margin
        let roomY = page.height - 2 * margin - footer
        let need = max(wide * 1000 / roomX, tall * 1000 / roomY)
        let usual: [CGFloat] = [2, 5, 10, 20, 25, 30, 40, 50, 75, 100, 125, 150, 200, 250, 500, 1000, 2000]
        let scale = usual.first { $0 >= need } ?? need.rounded(.up)
        let k = 1000 / scale * mm                       // pontos por metro do modelo
        let left = (page.width * mm - wide * k) / 2
        let bottom = (margin + roomY) * mm - (roomY * mm - tall * k) / 2

        func place(_ p: SIMD2<Float>) -> CGPoint {
            CGPoint(x: left + (CGFloat(p.x) - low.x) * k, y: bottom - (CGFloat(p.y) - low.y) * k)
        }

        let bounds = CGRect(x: 0, y: 0, width: page.width * mm, height: page.height * mm)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            let g = context.cgContext

            func stroke(_ points: [CGPoint], closed: Bool, _ color: UIColor, _ width: CGFloat) {
                guard points.count > 1 else { return }
                g.setStrokeColor(color.cgColor)
                g.setLineWidth(width * mm)
                g.setLineCap(.round)
                g.beginPath()
                g.addLines(between: points)
                if closed { g.closePath() }
                g.strokePath()
            }
            func write(_ value: String, at p: CGPoint, height: CGFloat, _ color: UIColor, upright: Bool) {
                let font = UIFont.systemFont(ofSize: height * mm, weight: .medium)
                let text = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
                let box = text.size()
                g.saveGState()
                g.translateBy(x: p.x, y: p.y)
                if upright { g.rotate(by: -.pi / 2) }
                let area = CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height)
                g.setFillColor(UIColor.white.withAlphaComponent(0.8).cgColor)
                g.fill(area.insetBy(dx: -0.4 * mm, dy: 0.2 * mm))
                text.draw(at: area.origin)
                g.restoreGState()
            }

            if let image = picture() {
                let a = place(origin)
                let b = place(origin + size)
                UIImage(cgImage: image).draw(in: CGRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y),
                                             blendMode: .normal, alpha: 0.75)
            }
            let blue = UIColor(red: 0, green: 0.35, blue: 0.75, alpha: 1)
            for s in shapes where s.area > 0.15 { stroke(s.outline.map(place), closed: true, blue, 0.25) }
            for f in faces where f.main { stroke([place(f.a), place(f.b)], closed: false, .red, 0.7) }
            for s in shapes where s.area > 0.15 {
                write(label(s), at: place(s.place), height: 2.6, blue, upright: false)
            }
            for d in dimensions {
                let a = place(d.a), b = place(d.b)
                stroke([a, b], closed: false, .black, 0.18)
                for p in [a, b] {
                    let t = 0.9 * mm
                    stroke([CGPoint(x: p.x - t, y: p.y + t), CGPoint(x: p.x + t, y: p.y - t)], closed: false, .black, 0.35)
                }
                write("\(d.value)", at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2),
                      height: 3, .black, upright: d.upright)
            }

            // Rodapé: título, escala e barra de 1 m.
            let base = (page.height - margin) * mm
            let info = "\(title)    ESC. 1:\(Int(scale))    A3    medidas em mm, tiradas do escaneamento"
            let font = UIFont.systemFont(ofSize: 4 * mm, weight: .semibold)
            NSAttributedString(string: info, attributes: [.font: font, .foregroundColor: UIColor.black])
                .draw(at: CGPoint(x: margin * mm, y: base - 6 * mm))
            let end = (page.width - margin) * mm
            stroke([CGPoint(x: end - k, y: base - 3 * mm), CGPoint(x: end, y: base - 3 * mm)],
                   closed: false, .black, 0.8)
            write("1 m", at: CGPoint(x: end - k / 2, y: base - 6.5 * mm), height: 3, .black, upright: false)
        }
    }

    /// Imagem com a primeira linha em cima.
    private func picture() -> CGImage? {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in 0..<width {
                let c = pixels[y * width + x]
                bytes.append(c.x)
                bytes.append(c.y)
                bytes.append(c.z)
                bytes.append(255)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
