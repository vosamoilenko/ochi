import AVFoundation
import Foundation

/// Only return an existing file after its final move. A failed move keeps the recoverable source.
public enum Output {
    public static var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Ochi/Capture", isDirectory: true)

    public static var staging: URL { root.appendingPathComponent("Unfinished", isDirectory: true) }

    public static var pointers: URL { root.appendingPathComponent("Pointers", isDirectory: true) }

    public static func publish(_ source: URL, to proposed: URL, tag: String, copy: Bool = false) throws -> URL {
        guard Shrink.fileSize(source) > 0 else { throw ShrinkError.emptyOutput(source) }
        try Folders.ensureDirectory(proposed.deletingLastPathComponent())
        let destination = Folders.uniqueURL(for: proposed)
        if copy {
            try FileManager.default.copyItem(at: source, to: destination)
        } else {
            Shrink.markProcessed(source, tag: tag)
            try FileManager.default.moveItem(at: source, to: destination)
        }
        Shrink.markProcessed(destination, tag: tag)
        return destination
    }

    public static func fit(_ source: URL, bytes: Int64, into folder: URL, preset: Preset) async throws -> URL {
        guard Shrink.isSupported(source), Shrink.fileSize(source) > 0 else { throw ShrinkError.unreadable(source) }
        guard Shrink.fileSize(source) > bytes else { return source }
        let isVideo = Shrink.isVideo(source)
        let length = isVideo ? try await AVURLAsset(url: source).load(.duration).seconds : 0
        guard length.isFinite, length >= 0 else { throw ShrinkError.unreadable(source) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Folders.ensureDirectory(tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = Shrink.outputURL(for: source, in: tmp)
        let output = folder.appendingPathComponent("Fit • " + file.lastPathComponent)
        var side = preset.maxLongSide
        var rate = min(Double(preset.videoKbps), Double(bytes) * 0.0075 / max(0.01, length) - 128)
        for _ in 0..<8 {
            try Task.checkCancellation()
            if isVideo && rate < 96 { break }
            let target = Preset(
                id: "fit", name: "Fit", maxLongSide: side, fps: preset.fps,
                videoKbps: isVideo ? Int(rate) : preset.videoKbps)
            try await Task.detached(priority: .userInitiated) {
                try Shrink.file(source, to: file, preset: target)
            }.value
            let size = Shrink.fileSize(file)
            if size > 0 && size <= bytes { return try publish(file, to: output, tag: "fit") }
            try FileManager.default.removeItem(at: file)
            let ratio = min(0.85, Double(bytes) / Double(max(1, size)) * 0.9)
            side = max(96, Int(Double(side) * sqrt(ratio)))
            rate *= ratio
        }
        throw NSError(
            domain: "CaptureCore", code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: "Couldn’t fit this file. Try a larger size limit or a shorter clip."
            ])
    }
}
