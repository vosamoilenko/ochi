import Foundation

/// Watches Apple's screenshot/recording folder and automatically replaces new native captures
/// (`Screenshot …` / `Screen Recording …`) with shrunk copies, moving originals to Trash.
public final class Watcher {
    private let stateQueue = DispatchQueue(label: "com.ochi.capture.watcher.state")
    private let workQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.ochi.capture.watcher.work"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 2
        return q
    }()

    private var source: DispatchSourceFileSystemObject?
    private var watchedFolder: URL?
    private var generation: UInt64 = 0
    private var handled: Set<String> = []
    private var knownExisting: Set<String> = []

    private let folderProvider: () -> URL
    private let presetProvider: () -> Preset
    private let prefixesProvider: () -> [String]
    private let removeOriginal: (URL) throws -> Void
    private let onResult: (URL, Int64) -> Void
    private let onEvent: (String) -> Void
    private let pollInterval: TimeInterval
    private let imageStableChecks: Int
    private let videoStableChecks: Int
    private let maxWaitSeconds: TimeInterval

    public init(
        folderProvider: @escaping () -> URL = { Folders.apple },
        presetProvider: @escaping () -> Preset = { Preset.current },
        prefixesProvider: @escaping () -> [String] = { Folders.capturePrefixes },
        removeOriginal: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        pollInterval: TimeInterval = 0.5,
        imageStableChecks: Int = 2,
        videoStableChecks: Int = 3,
        maxWaitSeconds: TimeInterval = 600,
        onResult: @escaping (URL, Int64) -> Void = { _, _ in },
        onEvent: @escaping (String) -> Void
    ) {
        self.folderProvider = folderProvider
        self.presetProvider = presetProvider
        self.prefixesProvider = prefixesProvider
        self.removeOriginal = removeOriginal
        self.pollInterval = max(0.02, pollInterval)
        self.imageStableChecks = max(1, imageStableChecks)
        self.videoStableChecks = max(1, videoStableChecks)
        self.maxWaitSeconds = max(1, maxWaitSeconds)
        self.onResult = onResult
        self.onEvent = onEvent
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateQueue.sync { source != nil }
    }

    @discardableResult
    public func start() -> Bool {
        stateQueue.sync {
            if source != nil { return true }
            let folder = folderProvider()
            let fd = open(folder.path, O_EVTONLY)
            guard fd >= 0 else {
                onEvent("Cannot watch \(folder.path)")
                return false
            }

            generation &+= 1
            let currentGen = generation
            watchedFolder = folder
            handled.removeAll()
            knownExisting = snapshotFilenames(in: folder)

            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .rename],
                queue: stateQueue
            )
            src.setEventHandler { [weak self] in
                self?.scanLocked(folder, generation: currentGen)
            }
            src.setCancelHandler {
                close(fd)
            }
            src.resume()
            source = src
            onEvent("Watching \(folder.path)")
            return true
        }
    }

    public func stop() {
        stateQueue.sync {
            generation &+= 1
            source?.cancel()
            source = nil
            watchedFolder = nil
        }
        workQueue.cancelAllOperations()
    }

    /// Triggers an immediate scan of the watched folder (useful for tests or manual refresh).
    public func scanNow() {
        stateQueue.async {
            guard let folder = self.watchedFolder, self.source != nil else { return }
            self.scanLocked(folder, generation: self.generation)
        }
    }

    private func snapshotFilenames(in folder: URL) -> Set<String> {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )) ?? []
        return Set(entries.map(\.lastPathComponent))
    }

    private func isActive(generation expected: UInt64) -> Bool {
        stateQueue.sync { source != nil && generation == expected }
    }

    private func scanLocked(_ folder: URL, generation currentGen: UInt64) {
        guard source != nil, generation == currentGen else { return }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: .skipsHiddenFiles
        )) ?? []

        let prefixes = prefixesProvider()
        for file in files {
            let name = file.lastPathComponent
            let path = file.standardizedFileURL.path
            guard !knownExisting.contains(name),
                  !handled.contains(path),
                  matchesCapture(file, prefixes: prefixes),
                  !Shrink.isProcessed(file)
            else { continue }

            handled.insert(path)
            if handled.count > 1000 {
                handled.removeAll()
                handled.insert(path)
            }

            workQueue.addOperation { [weak self] in
                self?.process(file, in: folder, generation: currentGen)
            }
        }
    }

    private func matchesCapture(_ file: URL, prefixes: [String]) -> Bool {
        let name = file.lastPathComponent
        guard !name.hasPrefix(".") else { return false }
        guard prefixes.contains(where: { name.hasPrefix($0) }) else { return false }
        guard Shrink.isSupported(file) else { return false }
        let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? true
        return isRegular
    }

    private func process(_ file: URL, in folder: URL, generation currentGen: UInt64) {
        guard waitUntilReady(file, generation: currentGen) else { return }
        guard isActive(generation: currentGen) else { return }

        let preset = presetProvider()
        let before = Shrink.fileSize(file)
        let isImage = Shrink.isImage(file)
        let originalPixelSize = isImage ? Shrink.imagePixelSize(file) : nil

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let tmp = Shrink.outputURL(for: file, in: tmpDir)
            try Shrink.file(file, to: tmp, preset: preset)
            guard isActive(generation: currentGen) else { return }

            let after = Shrink.fileSize(tmp)

            // If an image already fits within the preset cap and re-encoding made it larger, keep the original.
            if isImage,
               let size = originalPixelSize,
               max(size.width, size.height) <= CGFloat(preset.maxLongSide),
               after >= before
            {
                Shrink.markProcessed(file, tag: preset.id)
                onEvent("\(file.lastPathComponent): kept original (\(Shrink.formatBytes(before)))")
                return
            }

            Shrink.markProcessed(tmp, tag: preset.id)

            let preferredDst = Shrink.outputURL(for: file, in: folder)
            let samePath = file.standardizedFileURL.path == preferredDst.standardizedFileURL.path
            let dst: URL

            if samePath {
                dst = preferredDst
                recordHandled(dst)
                try removeOriginal(file)
                do {
                    try FileManager.default.moveItem(at: tmp, to: dst)
                } catch {
                    let fallback = Folders.uniqueURL(for: dst)
                    recordHandled(fallback)
                    try FileManager.default.moveItem(at: tmp, to: fallback)
                    onResult(fallback, before)
                    onEvent("\(fallback.lastPathComponent): \(Shrink.formatBytes(before)) -> \(Shrink.formatBytes(after))")
                    return
                }
            } else {
                // For .mov -> .mp4, place the shrunk file safely before moving the original to Trash.
                dst = Folders.uniqueURL(for: preferredDst)
                recordHandled(dst)
                try FileManager.default.moveItem(at: tmp, to: dst)
                try removeOriginal(file)
            }

            onResult(dst, before)
            onEvent("\(dst.lastPathComponent): \(Shrink.formatBytes(before)) -> \(Shrink.formatBytes(after))")
        } catch {
            onEvent("\(file.lastPathComponent): \(error)")
        }
    }

    private func recordHandled(_ url: URL) {
        stateQueue.sync {
            _ = handled.insert(url.standardizedFileURL.path)
        }
    }

    /// Waits until the capture stops growing and is readable as a complete image or finalized video container.
    private func waitUntilReady(_ file: URL, generation currentGen: UInt64) -> Bool {
        let isVideo = Shrink.isVideo(file)
        let requiredStable = isVideo ? videoStableChecks : imageStableChecks
        let deadline = Date().addingTimeInterval(maxWaitSeconds)

        var lastSize: Int64 = -1
        var stableCount = 0
        var unreadableAttempts = 0

        while Date() < deadline {
            guard isActive(generation: currentGen) else { return false }
            guard FileManager.default.fileExists(atPath: file.path) else { return false }

            let size = Shrink.fileSize(file)
            if size > 0 && size == lastSize {
                stableCount += 1
                if stableCount >= requiredStable {
                    let ready = isVideo ? Shrink.isVideoReadable(file) : Shrink.isImageReadable(file)
                    if ready {
                        return true
                    }
                    unreadableAttempts += 1
                    // Corrupt images fail fast so Shrink.file can report the error instead of hanging.
                    if !isVideo && unreadableAttempts >= 4 {
                        return true
                    }
                    // Videos may still be recording (no finalized moov atom yet); keep polling.
                    stableCount = requiredStable - 1
                }
            } else {
                lastSize = size
                stableCount = 0
                unreadableAttempts = 0
            }

            Thread.sleep(forTimeInterval: pollInterval)
        }
        return false
    }
}
