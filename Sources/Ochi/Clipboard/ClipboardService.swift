import AppKit
import Synchronization

/// macOS has no clipboard-change notification, so `changeCount` is polled, adaptively.
actor ClipboardService {
    private enum Interval {
        static let base: Duration = .milliseconds(400)
        static let active: Duration = .milliseconds(250)
        static let idle: Duration = .milliseconds(800)
        static let activeWindow: TimeInterval = 5
        static let idleAfter: TimeInterval = 60
    }

    /// Password managers set a concealed type too, but not all of them reliably. Not shown in Settings: this is a safety floor.
    static let alwaysIgnoredBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.keepassxc.keepassxc",
        "org.keepassx.keepassx",
        "com.lastpass.LastPass"
    ]

    var ignoredBundleIDs: Set<String> = ClipboardService.alwaysIgnoredBundleIDs

    var isPaused = false

    private let store: ClipStore
    private let blobs: BlobStore?
    private let onCapture: @Sendable () async -> Void
    private var task: Task<Void, Never>?
    private var lastChangeCount: Int
    private var lastCaptureAt: Date?
    private let startedAt = Date()
    private nonisolated let ownWriteCounts = Mutex<Set<Int>>([])
    private var codeSettings = CodeSettings()

    init(
        store: ClipStore,
        blobs: BlobStore? = nil,
        initialChangeCount: Int = NSPasteboard.general.changeCount,
        onCapture: @escaping @Sendable () async -> Void = {}
    ) {
        self.store = store
        self.blobs = blobs
        self.onCapture = onCapture
        // Seed from the current value: what is on the pasteboard at launch has no source app to attribute.
        self.lastChangeCount = initialChangeCount
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(for: await self.nextInterval())
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    func setIgnoredBundleIDs(_ ids: Set<String>) {
        ignoredBundleIDs = ids
    }

    func setCodeSettings(_ settings: CodeSettings) {
        codeSettings = settings
    }

    nonisolated func markOwnWriteSync(changeCount: Int) {
        ownWriteCounts.withLock { _ = $0.insert(changeCount) }
    }

    func markOwnWrite(changeCount: Int) {
        markOwnWriteSync(changeCount: changeCount)
    }

    // MARK: - Private

    private func nextInterval() -> Duration {
        let quiet = Date().timeIntervalSince(lastCaptureAt ?? startedAt)
        return switch quiet {
        case ..<Interval.activeWindow: Interval.active
        case Interval.idleAfter...: Interval.idle
        default: Interval.base
        }
    }

    private func tick() async {
        // Gate on the scalar `changeCount` before copying any payload: reading everything every tick copied ~135 MB per 30 s idle.
        guard let reading = await PasteboardReading.current(
            ifChangedFrom: lastChangeCount,
            redactingDumpWhen: { [isPaused, ignoredBundleIDs] source in
                isPaused || ignoredBundleIDs.contains(source)
            }
        )
        else { return }
        await handle(reading)
    }

    @discardableResult
    func handle(_ reading: PasteboardReading) async -> ClipPayload? {
        guard reading.changeCount != lastChangeCount else {
            if PerfProbe.shared.isEnabled {
                PerfProbe.shared.add("pasteboard.discarded", bytes: reading.snapshot.copiedByteCount)
            }
            return nil
        }
        PerfProbe.shared.count("pasteboard.captured")
        lastChangeCount = reading.changeCount
        // Paused still consumes the change, so resuming does not back-fill what was copied while paused.
        guard !isPaused else {
            return await log(reading.redacted, .skipped("capture paused"))
        }

        guard ownWriteCounts.withLock({ $0.remove(reading.changeCount) }) == nil else {
            return await log(reading, .skipped("own paste-back"))
        }
        guard !ignoredBundleIDs.contains(reading.sourceBundleID) else {
            return await log(reading.redacted, .skipped("ignored app"))
        }
        guard let payload = ClipClassifier.classify(reading.snapshot) else {
            guard !reading.snapshot.isConcealed else {
                return await log(reading.redacted, .skipped("concealed type"))
            }
            return await log(reading, .skipped("nothing storable"))
        }
        guard payload.kind != .image || blobs != nil else {
            NSLog("ClipboardService: dropping image clip — no blob store")
            return await log(reading, .skipped("no blob store"))
        }

        lastCaptureAt = Date()
        do {
            // `contentHash` SHA-256s the whole payload; compute it once and thread it through.
            let hash = payload.contentHash
            let capture = try await store.capture(
                payload,
                source: reading.sourceBundleID,
                blobFilename: try await blobFilename(for: payload, hash: hash),
                hash: hash
            )
            let isNew = capture.isNew
            // Sweep only when retention deleted a row: the sweep is a whole-store read plus two directory listings.
            // Swept here, not at launch: a menu-bar app is rarely relaunched.
            if !capture.pruned.isEmpty, payload.kind == .image { await sweepPrunedBlobs() }
            var pendingCode = false
            if reading.dump != nil, codeSettings.isEnabled, case let .text(text) = payload {
                pendingCode = CodeHeuristic.isCode(text, tuning: codeSettings.tuning)
            }
            await log(reading, .stored(payload.kind, isNew: isNew, pendingCode: pendingCode))
            await onCapture()
        } catch {
            NSLog("ClipboardService: failed to store clip — \(error)")
            await log(reading, .skipped("store failed"))
        }
        return payload
    }

    @discardableResult
    private func log(_ reading: PasteboardReading, _ outcome: PasteboardDump.Outcome) async -> ClipPayload? {
        guard var dump = reading.dump else { return nil }
        dump.outcome = outcome
        await MainActor.run { CaptureDebugLog.shared.record(dump) }
        return nil
    }

    private func sweepPrunedBlobs() async {
        guard let blobs else { return }
        do {
            let removed = await blobs.collectGarbage(keeping: try await store.liveBlobFilenames())
            if removed > 0 { NSLog("ClipboardService: collected \(removed) pruned blob file(s)") }
        } catch {
            NSLog("ClipboardService: blob sweep failed — \(error)")
        }
    }

    /// Bytes go to disk before the row that names them, so a row never points at a missing blob.
    private func blobFilename(for payload: ClipPayload, hash: String) async throws -> String? {
        guard case let .image(data, type) = payload, let blobs else { return nil }
        guard try await !store.exists(hash: hash) else { return nil }
        return try await blobs.store(imageData: data, type: type)
    }
}

struct PasteboardReading: Sendable {
    var changeCount: Int
    var snapshot: PasteboardSnapshot
    var sourceBundleID: String
    /// Type names only for a reading that is not recorded: previewing its bytes would keep what the user or a password manager asked not to keep.
    var dump: PasteboardDump?

    var redacted: PasteboardReading {
        var copy = self
        copy.dump = dump.map(Self.redacted)
        return copy
    }

    private static func redacted(_ dump: PasteboardDump) -> PasteboardDump {
        var redacted = PasteboardDump(
            changeCount: dump.changeCount,
            sourceBundleID: dump.sourceBundleID,
            capturedAt: dump.capturedAt,
            entries: dump.entries.map { .init(type: $0.type, byteCount: 0, preview: nil) }
        )
        redacted.outcome = dump.outcome
        return redacted
    }

    @MainActor
    private static func typesOnlyDump(of pasteboard: NSPasteboard, sourceBundleID: String) -> PasteboardDump {
        PasteboardDump(
            changeCount: pasteboard.changeCount,
            sourceBundleID: sourceBundleID,
            capturedAt: Date(),
            entries: (pasteboard.types ?? []).map { .init(type: $0.rawValue, byteCount: 0, preview: nil) }
        )
    }

    /// `changeCount` is re-read after the snapshot: a copy landing mid-read would otherwise be filed under the previous count and never re-read.
    @MainActor
    static func current(
        ifChangedFrom lastChangeCount: Int,
        pasteboard: NSPasteboard = .general,
        debug: Bool = Preferences.shared.isDebugPanelEnabled,
        redactingDumpWhen isRedacted: (String) -> Bool = { _ in false }
    ) -> PasteboardReading? {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else {
            PerfProbe.shared.count("pasteboard.gated")
            return nil
        }
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        let redacted = isRedacted(source)
        // Skip copying pasteboard bytes completely when paused or in an ignored password manager.
        let snapshot: PasteboardSnapshot = if redacted {
            PasteboardSnapshot(types: Set((pasteboard.types ?? []).map(\.rawValue)))
        } else {
            PasteboardSnapshot.read(from: pasteboard)
        }
        let dump: PasteboardDump? = if !debug {
            nil
        } else if redacted || snapshot.isConcealed {
            typesOnlyDump(of: pasteboard, sourceBundleID: source)
        } else {
            PasteboardDump.read(from: pasteboard, sourceBundleID: source)
        }
        guard pasteboard.changeCount == changeCount else {
            PerfProbe.shared.count("pasteboard.torn")
            return nil
        }
        return PasteboardReading(
            changeCount: changeCount,
            snapshot: snapshot,
            sourceBundleID: source,
            dump: dump
        )
    }
}
