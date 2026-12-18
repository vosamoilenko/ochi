import CoreGraphics
import Foundation

/// Target size for every capture path. Video size is driven by bitrate and frame rate as much as by
/// pixel size (native recordings run at 60-240 fps and 10-37 Mbit/s), so a preset caps all three.
public struct Preset: Equatable, Sendable {
    public let id: String
    public let name: String
    public let maxLongSide: Int
    public let fps: Int
    public let videoKbps: Int

    public init(id: String, name: String, maxLongSide: Int, fps: Int, videoKbps: Int) {
        self.id = id
        self.name = name
        self.maxLongSide = maxLongSide
        self.fps = fps
        self.videoKbps = videoKbps
    }

    public static let small = Preset(id: "small", name: "Small (1280 px, 30 fps)", maxLongSide: 1280, fps: 30, videoKbps: 2_000)
    public static let medium = Preset(id: "medium", name: "Medium (1920 px, 30 fps)", maxLongSide: 1920, fps: 30, videoKbps: 4_000)
    public static let large = Preset(id: "large", name: "Large (2560 px, 60 fps)", maxLongSide: 2560, fps: 60, videoKbps: 8_000)

    public static let all: [Preset] = [small, medium, large]

    public static var current: Preset {
        get {
            guard let stored = UserDefaults.standard.string(forKey: CaptureKey.preset) else { return medium }
            return all.first { $0.id == stored || $0.name == stored } ?? medium
        }
        set {
            UserDefaults.standard.set(newValue.id, forKey: CaptureKey.preset)
        }
    }

    /// Parses a CLI preset argument as either an index (`0`, `1`, `2`) or an id (`small`, `medium`, `large`).
    public static func parse(_ value: String) -> Preset? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let index = Int(trimmed), all.indices.contains(index) {
            return all[index]
        }
        return all.first { $0.id == trimmed || $0.name.lowercased() == trimmed }
    }

    /// Fits `size` inside `maxLongSide` without upscaling.
    /// When `even` is true (required for H.264 video and ScreenCaptureKit), both dimensions are even and >= 2.
    public func fit(_ size: CGSize, even: Bool = true) -> CGSize {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return even ? CGSize(width: 2, height: 2) : CGSize(width: 1, height: 1)
        }
        let longSide = max(size.width, size.height)
        let scale = min(1.0, CGFloat(maxLongSide) / longSide)
        if even {
            let alignEven: (CGFloat) -> Int = { value in
                let rounded = Int((value * scale).rounded())
                return max(2, (rounded / 2) * 2)
            }
            return CGSize(width: alignEven(size.width), height: alignEven(size.height))
        } else {
            let alignPixel: (CGFloat) -> Int = { value in
                max(1, Int((value * scale).rounded()))
            }
            return CGSize(width: alignPixel(size.width), height: alignPixel(size.height))
        }
    }
}
