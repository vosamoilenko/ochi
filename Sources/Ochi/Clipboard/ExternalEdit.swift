import AppKit
import Foundation

@MainActor
final class ExternalEditSession {
    let url: URL

    /// `let` so the nonisolated `deinit` can reach it: it may touch immutable `Sendable` storage and nothing else.
    private let watch: FileWatch

    private init(url: URL, watch: FileWatch) {
        self.url = url
        self.watch = watch
    }

    static func begin(
        text: String,
        language: String?,
        now: Date = Date(),
        directory: URL = ClipFile.directory,
        open: (URL) -> Bool = { NSWorkspace.shared.open($0) },
        onSave: @escaping @MainActor (String) -> Void
    ) -> ExternalEditSession? {
        let seed = Data(text.utf8)
        let ext = ClipFile.fileExtension(forCodeLanguage: language)
        guard let url = ClipFile.write(seed, extension: ext, at: now, in: directory) else {
            return nil
        }
        guard open(url) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        let watch = FileWatch(url: url, seed: seed) { newText in
            Task { @MainActor in onSave(newText) }
        }
        watch.start()
        return ExternalEditSession(url: url, watch: watch)
    }

    func end() {
        Self.tearDown(url: url, watch: watch)
    }

    deinit {
        Self.tearDown(url: url, watch: watch)
    }

    /// `nonisolated static` because `deinit` is nonisolated and may not call a `@MainActor` method.
    private nonisolated static func tearDown(url: URL, watch: FileWatch) {
        watch.stop()
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - The watch

/// Editors save by atomic replace, so the descriptor stays on the unlinked inode: on .delete/.rename/.link, re-open the path and re-arm.
/// The re-open retries: a delete-then-create save leaves a window in which the path does not exist.
private final class FileWatch: @unchecked Sendable {
    private static let debounce: DispatchTimeInterval = .milliseconds(150)
    private static let reopenDelay: DispatchTimeInterval = .milliseconds(20)
    private static let reopenAttempts = 25

    private let url: URL
    private let queue = DispatchQueue(label: "com.ochi.external-edit", qos: .utility)
    private let deliver: @Sendable (String) -> Void

    private var source: DispatchSourceFileSystemObject?
    private var descriptor: CInt = -1
    private var stopped = false
    private var lastSeen: Data
    private var generation = 0

    init(url: URL, seed: Data, deliver: @escaping @Sendable (String) -> Void) {
        self.url = url
        self.lastSeen = seed
        self.deliver = deliver
    }

    func start() {
        queue.async { [self] in arm(attemptsLeft: Self.reopenAttempts) }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            disarm()
        }
    }

    // MARK: - Arming

    private func arm(attemptsLeft: Int) {
        guard !stopped else { return }
        let fd = Darwin.open((url as NSURL).fileSystemRepresentation, O_EVTONLY)
        guard fd >= 0 else {
            guard attemptsLeft > 1 else { return }
            queue.asyncAfter(deadline: .now() + Self.reopenDelay) { [self] in
                arm(attemptsLeft: attemptsLeft - 1)
            }
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .link],
            queue: queue
        )
        // `[weak self]`: the handler is retained by the source, so a strong capture is a cycle only `cancel` breaks.
        source.setEventHandler { [weak self] in
            guard let self, let events = self.source?.data else { return }
            // Read before re-arming: after an atomic replace the path already holds the new file.
            scheduleRead()
            if !events.intersection([.delete, .rename, .link]).isEmpty {
                disarm()
                arm(attemptsLeft: Self.reopenAttempts)
            }
        }
        // The source owns the descriptor from here; closing it anywhere else would race the handler.
        source.setCancelHandler { close(fd) }
        self.source = source
        self.descriptor = fd
        source.resume()
        // Arming is asynchronous, so a save can land before anything listens; one debounced read on every arm catches it.
        scheduleRead()
    }

    private func disarm() {
        source?.cancel()
        source = nil
        descriptor = -1
    }

    // MARK: - Reading

    private func scheduleRead() {
        generation += 1
        let mine = generation
        queue.asyncAfter(deadline: .now() + Self.debounce) { [self] in
            guard !stopped, mine == generation else { return }
            readIfChanged()
        }
    }

    private func readIfChanged() {
        guard let data = try? Data(contentsOf: url), data != lastSeen else { return }
        lastSeen = data
        guard let text = String(data: data, encoding: .utf8) else { return }
        deliver(text)
    }
}
