import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ShrinkError: Error, LocalizedError, CustomStringConvertible {
    case unsupportedType(URL)
    case unreadable(URL)
    case ffmpegNotFound
    case ffmpegFailed(String)
    case emptyOutput(URL)

    public var description: String {
        switch self {
        case .unsupportedType(let url):
            return "Unsupported file type: \(url.lastPathComponent)"
        case .unreadable(let url):
            return "Cannot read or write \(url.lastPathComponent)"
        case .ffmpegNotFound:
            return "ffmpeg not found (install with: brew install ffmpeg)"
        case .ffmpegFailed(let log):
            let trimmed = log.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "ffmpeg exited with an error" : "ffmpeg failed: \(trimmed.suffix(400))"
        case .emptyOutput(let url):
            return "Output file is empty: \(url.lastPathComponent)"
        }
    }

    public var errorDescription: String? { description }
}

public enum Shrink {
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mkv", "avi", "webm", "wmv", "mpg", "mpeg"]
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tiff"]
    public static let processedXattrName = "com.ochi.processed"

    public static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isSupported(_ url: URL) -> Bool {
        isVideo(url) || isImage(url)
    }

    /// Output path for a shrunk copy of `src` placed in `dir`: videos become `.mp4`, images keep their extension.
    public static func outputURL(for src: URL, in dir: URL) -> URL {
        let ext = isVideo(src) ? "mp4" : src.pathExtension
        return dir
            .appendingPathComponent(src.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(ext)
    }

    /// Non-destructive sibling output path next to `src`, e.g. `demo.mov` -> `demo (shrunk).mp4`.
    public static func shrunkSiblingURL(for src: URL, fileManager: FileManager = .default) -> URL {
        let dir = src.deletingLastPathComponent()
        let stem = src.deletingPathExtension().lastPathComponent
        let ext = isVideo(src) ? "mp4" : src.pathExtension
        let preferred = dir
            .appendingPathComponent("\(stem) (shrunk)")
            .appendingPathExtension(ext)
        return Folders.uniqueURL(for: preferred, fileManager: fileManager)
    }

    /// Reads the primary video track's display dimensions in pixels (accounting for preferred transform).
    public static func videoPixelSize(_ url: URL) -> CGSize? {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        var size: CGSize?
        Task {
            do {
                let tracks = try await asset.load(.tracks)
                if let video = tracks.first(where: { $0.mediaType == .video }) {
                    let (natural, transform) = try await video.load(.naturalSize, .preferredTransform)
                    let rect = CGRect(origin: .zero, size: natural).applying(transform)
                    let w = abs(rect.width)
                    let h = abs(rect.height)
                    if w > 0, h > 0 {
                        size = CGSize(width: w, height: h)
                    }
                }
            } catch {
                size = nil
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        return size
    }

    public static func savingsSummary(before: Int64, after: Int64) -> String {
        let base = "\(formatBytes(before)) -> \(formatBytes(after))"
        guard before > 0 else { return base }
        let pct = Int(((Double(before - after) / Double(before)) * 100.0).rounded())
        if pct > 0 {
            return "\(base) (-\(pct)%)"
        }
        return base
    }

    public static func file(_ src: URL, to dst: URL, preset: Preset, ffmpegPath: String? = nil) throws {
        if isVideo(src) {
            try video(src, to: dst, preset: preset, ffmpegPath: ffmpegPath)
        } else if isImage(src) {
            try image(src, to: dst, preset: preset)
        } else {
            throw ShrinkError.unsupportedType(src)
        }
    }

    /// Reads the image pixel dimensions (in pixels, post-orientation).
    public static func imagePixelSize(_ src: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0
        else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        // Orientations 5..8 transpose width and height.
        if (5...8).contains(orientation) {
            return CGSize(width: h, height: w)
        }
        return CGSize(width: w, height: h)
    }

    /// Returns true once the image on disk is fully written and decodable by ImageIO.
    public static func isImageReadable(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        let status = CGImageSourceGetStatus(source)
        guard status == .statusComplete else { return false }
        return imagePixelSize(url) != nil
    }

    /// Returns true once a video file has a valid container header (`moov` atom) and at least one video track.
    public static func isVideoReadable(_ url: URL) -> Bool {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        var readable = false
        Task {
            do {
                let (isReadable, duration, tracks) = try await asset.load(.isReadable, .duration, .tracks)
                let hasVideo = tracks.contains { $0.mediaType == .video }
                readable = isReadable && hasVideo && duration.isValid && !duration.isIndefinite && duration.seconds > 0
            } catch {
                readable = false
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        return readable
    }

    /// Downscales with ImageIO (never upscaling) and writes 72 dpi so viewers open it at 1:1 pixel size.
    public static func image(_ src: URL, to dst: URL, preset: Preset) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0
        else { throw ShrinkError.unreadable(src) }

        try Folders.ensureDirectory(dst.deletingLastPathComponent())

        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let needsDownscale = max(w, h) > preset.maxLongSide
        let cgImage: CGImage?
        if !needsDownscale && orientation == 1 {
            // Avoid unnecessary resampling when pixels already fit inside the preset cap.
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            let target = preset.fit(CGSize(width: w, height: h), even: false)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(target.width, target.height)),
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }

        guard let cgImage,
              let dest = CGImageDestinationCreateWithURL(dst as CFURL, type, 1, nil)
        else { throw ShrinkError.unreadable(dst) }

        let destProps: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72,
            kCGImagePropertyDPIHeight: 72,
        ]
        CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: dst)
            throw ShrinkError.unreadable(dst)
        }
        guard fileSize(dst) > 0 else {
            try? FileManager.default.removeItem(at: dst)
            throw ShrinkError.emptyOutput(dst)
        }
    }

    /// Locates `ffmpeg` dynamically. GUI apps do not inherit Homebrew's PATH, so common install paths are checked first.
    public static func findFFmpeg(searchPaths: [String]? = nil) -> String? {
        let fm = FileManager.default
        if let searchPaths {
            return searchPaths.first { fm.isExecutableFile(atPath: $0) }
        }
        var candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/ffmpeg"
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public static func video(_ src: URL, to dst: URL, preset: Preset, ffmpegPath: String? = nil) throws {
        guard FileManager.default.isReadableFile(atPath: src.path) else {
            throw ShrinkError.unreadable(src)
        }
        guard let ffmpeg = ffmpegPath ?? findFFmpeg() else {
            throw ShrinkError.ffmpegNotFound
        }

        try Folders.ensureDirectory(dst.deletingLastPathComponent())

        let cap = preset.maxLongSide
        // Drop excess frames before scaling so 60-240 fps recordings don't waste CPU scaling discarded frames.
        let filter = "fps=\(preset.fps),scale='min(\(cap),iw)':'min(\(cap),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
        let kbps = preset.videoKbps

        let commonPrefix = [
            "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-i", src.path,
            // Explicitly map primary video + optional audio, skipping QuickTime timecode/data tracks.
            "-map", "0:v:0", "-map", "0:a?",
            "-vf", filter,
        ]
        let commonSuffix = [
            "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart",
            dst.path,
        ]

        // Prefer Apple Silicon VideoToolbox hardware encoding (~2x lower CPU draw and smaller output
        // on the Media Engine), falling back seamlessly to libx264 if unavailable or if an input fails.
        let hwArgs = commonPrefix + [
            "-c:v", "h264_videotoolbox",
            "-b:v", "\(kbps)k",
            "-maxrate", "\(kbps)k",
            "-bufsize", "\(kbps * 2)k",
            "-allow_sw", "1",
        ] + commonSuffix

        let swArgs = commonPrefix + [
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
            "-maxrate", "\(kbps)k", "-bufsize", "\(kbps * 2)k",
        ] + commonSuffix

        do {
            try runFFmpeg(ffmpeg, arguments: hwArgs, dst: dst)
        } catch let hwError {
            // Only retry with software encoding if the binary itself ran and exited non-zero.
            guard case ShrinkError.ffmpegFailed = hwError else { throw hwError }
            try runFFmpeg(ffmpeg, arguments: swArgs, dst: dst)
        }
    }

    private static func runFFmpeg(_ ffmpeg: String, arguments: [String], dst: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe

        try process.run()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: dst)
            throw ShrinkError.ffmpegFailed(String(decoding: stderrData, as: UTF8.self))
        }
        guard fileSize(dst) > 0 else {
            try? FileManager.default.removeItem(at: dst)
            throw ShrinkError.emptyOutput(dst)
        }
    }

    /// Marks a file with an extended attribute so the watcher never re-shrinks files the capture studio already produced.
    public static func markProcessed(_ url: URL, tag: String) {
        let data = Array(tag.utf8)
        _ = data.withUnsafeBytes { ptr in
            setxattr(url.path, processedXattrName, ptr.baseAddress, ptr.count, 0, 0)
        }
    }

    public static func isProcessed(_ url: URL) -> Bool {
        getxattr(url.path, processedXattrName, nil, 0, 0, 0) >= 0
    }

    public static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1_024 {
            return "\(bytes) B"
        }
        if bytes < 1_048_576 {
            return String(format: "%.0f KB", Double(bytes) / 1_024)
        }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}
