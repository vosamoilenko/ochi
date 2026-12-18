import CoreGraphics
import Foundation

public struct TargetStep: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var point: CGPoint
    public var pause: Double = 0.65
    public init(point: CGPoint) { self.point = point }

    public func location(in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + point.x * bounds.width, y: bounds.minY + point.y * bounds.height)
    }
}

/// A snapshot of the pixels around a reviewed point. Reject small or uniform patches,
/// where a different control could be mistaken for the original.
public struct TargetPatch: Sendable {
    private let rgb: [UInt8]

    public init?(_ image: CGImage, at point: CGPoint) {
        guard point.x > 0, point.y > 0, point.x < 1, point.y < 1 else { return nil }
        let x = point.x * CGFloat(image.width)
        let y = point.y * CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let patch = CGRect(x: x - 44, y: y - 26, width: 88, height: 52).intersection(bounds).integral
        guard patch.width >= 32, patch.height >= 20, let crop = image.cropping(to: patch) else { return nil }
        var values = [UInt8](repeating: 0, count: 44 * 26 * 4)
        let drawn = values.withUnsafeMutableBytes { bytes in
            guard
                let c = CGContext(
                    data: bytes.baseAddress, width: 44, height: 26, bitsPerComponent: 8, bytesPerRow: 176,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.draw(crop, in: CGRect(x: 0, y: 0, width: 44, height: 26))
            return true
        }
        let red = stride(from: 0, to: values.count, by: 4).map { Int(values[$0]) }
        guard drawn, (red.max() ?? 0) - (red.min() ?? 0) > 20 else { return nil }
        rgb = values
    }

    public func matches(_ other: TargetPatch) -> Bool {
        var changed = 0
        var difference = 0
        for i in rgb.indices {
            let delta = abs(Int(rgb[i]) - Int(other.rgb[i]))
            if delta > 28 { changed += 1 }
            difference += delta
        }
        return changed < rgb.count / 70 && difference < rgb.count * 3
    }
}
