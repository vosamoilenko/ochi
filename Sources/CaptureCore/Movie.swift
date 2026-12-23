import AVFoundation
import AppKit
import CoreImage

public struct CursorAppearance: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        case classic = "Classic"
        case arrow = "Arrow"
        case dot = "Dot"
    }
    public var shape = Shape.classic
    public var color = 0
    public var size = 1.0
    public var damping = 0.65
    public var ring = true
    public var original = false
    public init() {}
    public static let colors: [NSColor] = [.black, .systemBlue, .systemPink, .systemOrange, .systemGreen, .white]
    public var ink: NSColor { Self.colors[color] }

    // The local origin is the hot spot, in Core Image's bottom-left coordinate space.
    public func sprite(ripple: Bool = false) -> CIImage {
        let c = CGContext(
            data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 128, y: 128)
        c.scaleBy(x: 4, y: -4)
        c.setFillColor(ink.cgColor)
        c.setLineJoin(.round)
        c.setStrokeColor((color == 5 ? NSColor.black : NSColor.white).cgColor)
        c.setLineWidth(1.7)
        if ripple {
            c.setStrokeColor((color == 0 ? NSColor.white : ink).cgColor)
            c.strokeEllipse(in: .init(x: -25, y: -25, width: 50, height: 50))
        } else {
            switch shape {
            case .dot: c.addEllipse(in: .init(x: -7, y: -7, width: 14, height: 14))
            case .arrow:
                c.addLines(between: [.zero, CGPoint(x: 21, y: 14), CGPoint(x: 10, y: 15), CGPoint(x: 4, y: 23)])
            case .classic:
                c.addLines(between: [
                    .zero, CGPoint(x: 0, y: 22), CGPoint(x: 6, y: 16), CGPoint(x: 11, y: 26),
                    CGPoint(x: 15, y: 24), CGPoint(x: 10, y: 14), CGPoint(x: 18, y: 14),
                ])
            }
            c.closePath()
            c.drawPath(using: .fillStroke)
        }
        return CIImage(cgImage: c.makeImage()!).transformed(by: .init(translationX: -128, y: -128))
    }
}

public enum Movie {
    public static func temp() -> URL { Output.staging.appendingPathComponent(UUID().uuidString + ".mp4") }

    public static func join(_ parts: [URL]) async throws -> URL {
        guard let first = parts.first else { throw CocoaError(.fileNoSuchFile) }
        if parts.count == 1 { return first }
        let movie = AVMutableComposition()
        var cursor = CMTime.zero
        var lanes = [AVMutableCompositionTrack]()
        for url in parts {
            let item = AVURLAsset(url: url)
            let tracks = try await item.loadTracks(withMediaType: .video)
            let audio = try await item.loadTracks(withMediaType: .audio)
            let duration = try await item.load(.duration)
            guard !tracks.isEmpty, duration.seconds > 0 else { throw ShrinkError.unreadable(url) }
            for (i, t) in (tracks + audio).enumerated() {
                if i == lanes.count {
                    guard
                        let lane = movie.addMutableTrack(
                            withMediaType: t.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
                    else { throw CocoaError(.fileWriteUnknown) }
                    lanes.append(lane)
                }
                try lanes[i].insertTimeRange(.init(start: .zero, duration: duration), of: t, at: cursor)
            }
            cursor = cursor + duration
        }
        let output = temp()
        guard let export = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)
        else { throw CocoaError(.fileWriteUnknown) }
        try await export.export(to: output, as: .mp4)
        return output
    }

    public static func composition(_ asset: AVAsset, samples: [PointerSample], style: CursorAppearance)
        async throws -> AVVideoComposition?
    {
        guard !samples.isEmpty else { return nil }
        let path = PointerTrack(samples, damping: style.original ? 0 : style.damping)
        let icon = style.sprite()
        let ring = style.sprite(ripple: true)
        return try await AVVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                var image = request.sourceImage
                let bounds = image.extent
                let scale = style.size * max(0.65, bounds.height / 800) / 4
                let time = request.compositionTime.seconds
                let frame = path.frame(at: time)
                func overlay(_ sprite: CIImage, point: CGPoint, size: Double) {
                    let x = point.x * bounds.width
                    let y = (1 - point.y) * bounds.height
                    let t = CGAffineTransform(translationX: x, y: y).scaledBy(x: scale * size, y: scale * size)
                    image = sprite.transformed(by: t).composited(over: image).cropped(to: bounds)
                }
                if style.ring, let pulse = frame.pulse {
                    let progress = (time - pulse.time) / 0.32
                    let fade = ring.applyingFilter(
                        "CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1 - progress)])
                    overlay(fade, point: pulse.point, size: 0.35 + progress)
                }
                if let p = frame.pointer { overlay(icon, point: p.point, size: p.pressed ? 0.88 : 1) }
                request.finish(with: image, context: nil)
            })
    }

    public static func trim(_ url: URL, from: Double, to: Double, mute: Bool, composition: AVVideoComposition?)
        async throws -> URL
    {
        let asset = AVURLAsset(url: url)
        let presetName = (composition == nil && !mute)
            ? AVAssetExportPresetPassthrough
            : AVAssetExportPresetHighestQuality
        guard from >= 0, to > from,
            let exporter = AVAssetExportSession(asset: asset, presetName: presetName)
        else { throw ShrinkError.unreadable(url) }
        exporter.timeRange = .init(
            start: .init(seconds: from, preferredTimescale: 600), end: .init(seconds: to, preferredTimescale: 600))
        exporter.videoComposition = composition
        if mute {
            let mix = AVMutableAudioMix()
            mix.inputParameters = try await asset.loadTracks(withMediaType: .audio).map {
                let input = AVMutableAudioMixInputParameters(track: $0)
                input.setVolume(0, at: .zero)
                return input
            }
            exporter.audioMix = mix
        }
        let out = temp()
        try Folders.ensureDirectory(Output.staging)
        try await exporter.export(to: out, as: .mp4)
        return out
    }
}
