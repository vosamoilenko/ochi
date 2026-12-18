import CoreGraphics
import SwiftUI

enum VizGrain {
    private static let tile = 128

    private static let image: Image? = {
        let side = tile
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt32 = 0x1234_5678
        func next() -> Double {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Double(seed >> 8) / Double(1 << 24)
        }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let v = 128 + (next() + next() - 1) * 128
            let byte = UInt8(max(0, min(255, v)))
            pixels[i] = byte
            pixels[i + 1] = byte
            pixels[i + 2] = byte
            pixels[i + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { return nil }
        return Image(decorative: cg, scale: 1)
    }()

    static func apply(
        _ amount: Double, in rect: CGRect, step: Int, context: inout GraphicsContext
    ) {
        guard amount > 0.01, let image, rect.width > 1, rect.height > 1 else { return }
        let ox = CGFloat((step * 37) % tile)
        let oy = CGFloat((step * 61) % tile)
        let side = CGFloat(tile)

        context.drawLayer { layer in
            layer.clip(to: Path(rect))
            layer.blendMode = .overlay
            layer.opacity = 0.75 * amount
            var y = rect.minY - oy
            while y < rect.maxY {
                var x = rect.minX - ox
                while x < rect.maxX {
                    layer.draw(image, in: CGRect(x: x, y: y, width: side, height: side))
                    x += side
                }
                y += side
            }
        }
    }
}
