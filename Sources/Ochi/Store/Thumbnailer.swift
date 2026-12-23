import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `CGImageSourceCreateThumbnailAtIndex` decodes straight to the target size; `NSImage(data:)` would allocate the full bitmap first.
enum Thumbnailer {
    static func png(from data: Data, maxPixel: Int) -> Data? {
        PerfProbe.shared.measure("thumbnail.generate") {
            guard let thumbnail = scaledImage(from: data, maxPixel: maxPixel) else { return nil }
            return pngData(from: thumbnail)
        }
    }

    static func jpeg(from data: Data, maxPixel: Int, quality: Double = 0.8) -> Data? {
        guard let thumbnail = scaledImage(from: data, maxPixel: maxPixel) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, thumbnail, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private static func scaledImage(from data: Data, maxPixel: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Without this an image with EXIF orientation comes back rotated.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        // Hardware JPEG/HEIC subsampling avoids decoding full 4K DCT blocks when targeting small thumbnails.
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int
        {
            let ratio = max(w, h) / max(1, maxPixel)
            if ratio >= 8 {
                options[kCGImageSourceSubsampleFactor] = 8
            } else if ratio >= 4 {
                options[kCGImageSourceSubsampleFactor] = 4
            } else if ratio >= 2 {
                options[kCGImageSourceSubsampleFactor] = 2
            }
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A moment in, not the first frame: a recording often opens on the picker still fading out.
    static func png(fromVideo url: URL, maxPixel: Int) async -> Data? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        // Keyframe-snapped decode is orders of magnitude faster on long H.264 recordings.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let moment = CMTime(seconds: min(1, duration.seconds / 2), preferredTimescale: 600)
        guard let frame = try? await generator.image(at: moment).image else { return nil }
        return pngData(from: frame)
    }

    static func pngData(from image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
