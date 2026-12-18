import CoreGraphics
import Foundation

public struct ShrinkJobResult: Sendable {
    public let source: URL
    public let output: URL?
    public let sourceBytes: Int64
    public let outputBytes: Int64
    public let skipped: Bool
    public let message: String
    public let isError: Bool

    public init(
        source: URL,
        output: URL?,
        sourceBytes: Int64,
        outputBytes: Int64,
        skipped: Bool,
        message: String,
        isError: Bool
    ) {
        self.source = source
        self.output = output
        self.sourceBytes = sourceBytes
        self.outputBytes = outputBytes
        self.skipped = skipped
        self.message = message
        self.isError = isError
    }
}

/// Bounded background queue for on-demand shrinking (Finder Quick Actions, Services, Open With, drag-and-drop).
public final class ShrinkQueue {
    private let stateQueue = DispatchQueue(label: "com.ochi.capture.queue.state")
    private let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.ochi.capture.queue.work"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    private var _activeCount = 0
    private let presetProvider: () -> Preset
    private let replaceOriginalProvider: () -> Bool
    private let removeOriginal: (URL) throws -> Void
    private let onActiveCountChange: (Int) -> Void
    private let onComplete: (ShrinkJobResult) -> Void

    public init(
        presetProvider: @escaping () -> Preset = { Preset.current },
        replaceOriginalProvider: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: CaptureKey.replacesOriginal) },
        removeOriginal: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        onActiveCountChange: @escaping (Int) -> Void = { _ in },
        onComplete: @escaping (ShrinkJobResult) -> Void
    ) {
        self.presetProvider = presetProvider
        self.replaceOriginalProvider = replaceOriginalProvider
        self.removeOriginal = removeOriginal
        self.onActiveCountChange = onActiveCountChange
        self.onComplete = onComplete
    }

    public var activeCount: Int {
        stateQueue.sync { _activeCount }
    }

    public func enqueue(_ urls: [URL]) {
        let preset = presetProvider()
        let replaceOriginal = replaceOriginalProvider()
        for url in urls {
            let normalized = url.standardizedFileURL
            incrementActive(+1)
            workQueue.addOperation { [weak self] in
                guard let self else { return }
                let result = self.runJob(normalized, preset: preset, replaceOriginal: replaceOriginal)
                self.incrementActive(-1)
                self.onComplete(result)
            }
        }
    }

    public func waitUntilFinished() {
        workQueue.waitUntilAllOperationsAreFinished()
    }

    private func incrementActive(_ delta: Int) {
        let count: Int = stateQueue.sync {
            _activeCount = max(0, _activeCount + delta)
            return _activeCount
        }
        onActiveCountChange(count)
    }

    private func runJob(_ file: URL, preset: Preset, replaceOriginal: Bool) -> ShrinkJobResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir) else {
            return ShrinkJobResult(
                source: file,
                output: nil,
                sourceBytes: 0,
                outputBytes: 0,
                skipped: false,
                message: "\(file.lastPathComponent): file not found",
                isError: true
            )
        }
        if isDir.boolValue {
            return ShrinkJobResult(
                source: file,
                output: nil,
                sourceBytes: 0,
                outputBytes: 0,
                skipped: true,
                message: "\(file.lastPathComponent): skipped folder",
                isError: false
            )
        }
        guard Shrink.isSupported(file) else {
            return ShrinkJobResult(
                source: file,
                output: nil,
                sourceBytes: 0,
                outputBytes: 0,
                skipped: true,
                message: "\(file.lastPathComponent): unsupported file type",
                isError: true
            )
        }

        let before = Shrink.fileSize(file)
        let originalSize = Shrink.isVideo(file) ? Shrink.videoPixelSize(file) : Shrink.imagePixelSize(file)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-manual-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let tmp = Shrink.outputURL(for: file, in: tmpDir)
            try Shrink.file(file, to: tmp, preset: preset)
            let after = Shrink.fileSize(tmp)

            // If dimensions already fit within preset and re-encoding did not shrink the file, keep original.
            if let size = originalSize,
               max(size.width, size.height) <= CGFloat(preset.maxLongSide),
               after >= before
            {
                return ShrinkJobResult(
                    source: file,
                    output: file,
                    sourceBytes: before,
                    outputBytes: before,
                    skipped: true,
                    message: "\(file.lastPathComponent): already optimal (\(Shrink.formatBytes(before)))",
                    isError: false
                )
            }

            Shrink.markProcessed(tmp, tag: preset.id)

            let dst: URL
            if replaceOriginal {
                let preferred = Shrink.outputURL(for: file, in: file.deletingLastPathComponent())
                let samePath = file.standardizedFileURL.path == preferred.standardizedFileURL.path
                if samePath {
                    dst = preferred
                    try removeOriginal(file)
                    do {
                        try FileManager.default.moveItem(at: tmp, to: dst)
                    } catch {
                        let fallback = Folders.uniqueURL(for: dst)
                        try FileManager.default.moveItem(at: tmp, to: fallback)
                        return ShrinkJobResult(
                            source: file,
                            output: fallback,
                            sourceBytes: before,
                            outputBytes: after,
                            skipped: false,
                            message: "\(fallback.lastPathComponent): \(Shrink.savingsSummary(before: before, after: after))",
                            isError: false
                        )
                    }
                } else {
                    dst = Folders.uniqueURL(for: preferred)
                    try FileManager.default.moveItem(at: tmp, to: dst)
                    try removeOriginal(file)
                }
            } else {
                dst = Shrink.shrunkSiblingURL(for: file)
                try FileManager.default.moveItem(at: tmp, to: dst)
            }

            return ShrinkJobResult(
                source: file,
                output: dst,
                sourceBytes: before,
                outputBytes: after,
                skipped: false,
                message: "\(dst.lastPathComponent): \(Shrink.savingsSummary(before: before, after: after))",
                isError: false
            )
        } catch {
            return ShrinkJobResult(
                source: file,
                output: nil,
                sourceBytes: before,
                outputBytes: 0,
                skipped: false,
                message: "\(file.lastPathComponent): \(error)",
                isError: true
            )
        }
    }
}
