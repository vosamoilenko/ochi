import AppKit
import Carbon.HIToolbox

@MainActor
final class PasteService {
    enum Outcome: Equatable {
        case pasted
        case copied
        case copiedWithoutTrust
        case unavailable
    }

    struct Mode: Equatable, Sendable {
        var plainOnly: Bool
        var autoPaste: Bool
        var restoresPasteboard: Bool = false
        var asFile: Bool = false

        static let auto = Mode(plainOnly: false, autoPaste: true)
        static let plainCopyOnly = Mode(plainOnly: true, autoPaste: false)
        static let plainPaste = Mode(plainOnly: true, autoPaste: true, restoresPasteboard: true)
        static let pasteAsFile = Mode(
            plainOnly: false,
            autoPaste: true,
            restoresPasteboard: true,
            asFile: true
        )
    }

    /// An app that has just been reactivated is not necessarily ready for a key event on the same turn of the loop.
    private static let activationSettle: Duration = .milliseconds(40)

    private static let imageTextDeadline: Duration = .seconds(2.5)

    private static let imageTextPoll: Duration = .milliseconds(100)

    private static let translationDeadline: Duration = .seconds(3.0)

    private static let compressionDeadline: Duration = .seconds(4.0)

    /// No signal says the target read ⌘V: too short pastes the restored clip, too long gives the user's own ⌘V the chord's text.
    /// Measured in docs/learnings/how-long-a-paste-takes-to-be-read.md.
    private static let pasteConsumed: Duration = .milliseconds(250)

    private let store: ClipStore?
    private let blobs: BlobStore?
    private let vault: any SecretVaulting
    /// `NSPasteboard` is not `Sendable` and `ClipType.write` is nonisolated; the class is documented thread-safe, so this box is a compile-time formality.
    private struct Board: @unchecked Sendable {
        let pasteboard: NSPasteboard
    }

    private let board: Board
    private let fileDirectory: URL
    private let markOwnWrite: @MainActor (Int) async -> Void
    private let autoPasteEnabled: @MainActor () -> Bool
    private let annotations: AnnotationRenderService

    init(
        store: ClipStore? = nil,
        blobs: BlobStore?,
        vault: any SecretVaulting = SecretVault(),
        pasteboard: NSPasteboard = .general,
        fileDirectory: URL = ClipFile.directory,
        autoPasteEnabled: @escaping @MainActor () -> Bool = { Preferences.shared.autoPasteEnabled },
        annotations: AnnotationRenderService = .shared,
        markOwnWrite: @escaping @MainActor (Int) async -> Void
    ) {
        self.store = store
        self.blobs = blobs
        self.vault = vault
        self.board = Board(pasteboard: pasteboard)
        self.fileDirectory = fileDirectory
        self.autoPasteEnabled = autoPasteEnabled
        self.annotations = annotations
        self.markOwnWrite = markOwnWrite
    }

    func deliverTranscript(
        _ text: String,
        to target: NSRunningApplication?
    ) async -> Outcome {
        await deliver(mode: .auto, to: target) { board in
            board.clearContents()
            board.setString(text, forType: .string)
            return true
        }
    }

    func copyTranscript(_ text: String) async -> Outcome {
        await deliver(mode: Mode(plainOnly: true, autoPaste: false), to: nil) { board in
            board.clearContents()
            board.setString(text, forType: .string)
            return true
        }
    }

    func deliver(
        _ clip: Clip,
        mode: Mode,
        variant: ClipVariant? = nil,
        colorFormat: ColorFormat = .hex,
        to target: NSRunningApplication?
    ) async -> Outcome {
        // A secret is never written to a file: a plaintext temp file outlives the paste in a directory other processes can list.
        if mode.asFile, clip.isVaulted { return .unavailable }
        return await deliver(
            mode: mode,
            to: target
        ) { board in
            if mode.asFile,
               await self.writeAsFile(clip, variant: variant, colorFormat: colorFormat, to: board) {
                return true
            }
            return await self.writeFallingBackToRich(
                clip,
                mode: mode,
                variant: variant,
                colorFormat: colorFormat,
                to: board
            )
        }
    }

    func deliverTranslation(_ clip: Clip, to target: NSRunningApplication?) async -> Outcome {
        guard let source = await translationSource(for: clip),
              let pair = firstApplicablePair(for: source),
              let resolve = awaitTranslation,
              let translated = await resolve(clip.id, source, pair),
              !translated.isEmpty
        else { return .unavailable }
        return await deliver(mode: .plainPaste, to: target) { board in
            board.clearContents()
            board.setString(translated, forType: .string)
            return true
        }
    }

    private func translationSource(for clip: Clip) async -> String? {
        guard clip.kind == .image else {
            guard let text = clip.text, !text.isEmpty else { return nil }
            return text
        }
        return await imageText(for: clip)
    }

    private func imageText(for clip: Clip) async -> String? {
        guard clip.kind == .image else { return nil }
        if let stamped = clip.imageText { return stamped.isEmpty ? nil : stamped }
        guard let resolve = awaitImageText, let text = await resolve(clip.id), !text.isEmpty else {
            return nil
        }
        return text
    }

    private func firstApplicablePair(for text: String) -> LanguagePair? {
        let language = LanguageDetector.language(of: text)
        return TranslationService.shared.pairs.first { pair in
            guard let language else { return true }
            return TranslationService.matches(language, pair.source)
        }
    }

    /// A restoring write runs on a private board; snapshot of `.general` and transfer happen in one main-actor turn,
    /// because a snapshot taken before the write's awaits could restore a clipboard the user has since replaced.
    private func deliver(
        mode: Mode,
        to target: NSRunningApplication?,
        write: @MainActor (NSPasteboard) async -> Bool
    ) async -> Outcome {
        let general = board.pasteboard
        let snapshot: Snapshot?
        if mode.restoresPasteboard {
            let staged = await Self.withScratch { scratch in
                await write(scratch) ? Snapshot(of: scratch) : nil
            }
            guard let staged else { return .unavailable }
            snapshot = Snapshot(of: general)
            staged.restore(to: general)
        } else {
            snapshot = nil
            guard await write(general) else { return .unavailable }
        }

        // Read the count *after* writing: `clearContents()` is what increments it.
        let written = general.changeCount
        await markOwnWrite(written)

        let outcome = await autoPasted(to: target, autoPaste: mode.autoPaste)
        guard outcome == .pasted else { return outcome }

        if let snapshot {
            try? await Task.sleep(for: Self.pasteConsumed)
            // The user copied something inside the window; restoring over it would destroy their clipboard.
            guard general.changeCount == written else { return .pasted }
            let changeCount = snapshot.restore(to: general)
            // Second mark: the restore is our write too, or the capture loop records the original clip as new.
            await markOwnWrite(changeCount)
        }
        return .pasted
    }

    private func autoPasted(
        to target: NSRunningApplication?,
        autoPaste: Bool
    ) async -> Outcome {
        guard autoPaste, autoPasteEnabled() else {
            return .copied
        }
        // Re-checked, not cached at launch: Accessibility trust can be revoked while the app runs.
        guard Permissions.isTrustedForPasting else {
            return .copiedWithoutTrust
        }

        target?.activate()
        try? await Task.sleep(for: Self.activationSettle)

        await waitForStrayModifiers()
        postCommandV()
        return .pasted
    }

    // MARK: - Several clips at once

    struct BatchItem: Equatable {
        var clip: Clip
        var variant: ClipVariant?
        var colorFormat: ColorFormat = .hex

        init(clip: Clip, variant: ClipVariant? = nil, colorFormat: ColorFormat = .hex) {
            self.clip = clip
            self.variant = variant
            self.colorFormat = colorFormat
        }
    }

    func deliver(
        batch items: [BatchItem],
        mode: Mode = .auto,
        to target: NSRunningApplication?
    ) async -> Outcome {
        guard let blob = await text(batch: items) else { return .unavailable }

        board.pasteboard.clearContents()
        board.pasteboard.setString(blob, forType: .string)
        await markOwnWrite(board.pasteboard.changeCount)

        return await autoPasted(
            to: target,
            autoPaste: mode.autoPaste
        )
    }

    func text(batch items: [BatchItem]) async -> String? {
        var readings: [String] = []
        for item in items {
            if let text = await plainText(of: item) { readings.append(text) }
        }
        guard !readings.isEmpty else { return nil }
        return readings.joined(separator: "\n")
    }

    private func plainText(of item: BatchItem) async -> String? {
        let modes = item.clip.isVaulted ? [true] : [true, false]
        return await Self.withScratch { scratch in
            for plainOnly in modes {
                scratch.clearContents()
                let wrote = await item.clip.kind.type.write(
                    item.clip,
                    to: scratch,
                    PasteOptions(
                        plainOnly: plainOnly,
                        variant: item.variant,
                        colorFormat: item.colorFormat,
                        blobs: blobs,
                        awaitVaulted: awaitVaulted,
                        awaitImageText: awaitImageText
                    )
                )
                if wrote, let text = scratch.string(forType: .string), !text.isEmpty { return text }
            }
            return nil
        }
    }

    // MARK: - Saving the user's clipboard

    /// Each item keeps its types in the order the owner declared: a receiving app reads the first type it understands.
    struct Snapshot {
        private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

        init(of pasteboard: NSPasteboard) {
            items = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
        }

        @discardableResult
        func restore(to pasteboard: NSPasteboard) -> Int {
            let changeCount = pasteboard.clearContents()
            guard !items.isEmpty else { return changeCount }
            pasteboard.writeObjects(items.map { types in
                let item = NSPasteboardItem()
                for entry in types { item.setData(entry.data, forType: entry.type) }
                return item
            })
            return pasteboard.changeCount
        }
    }

    // MARK: - Pasteboard

    private func writeFallingBackToRich(
        _ clip: Clip,
        mode: Mode,
        variant: ClipVariant?,
        colorFormat: ColorFormat,
        to board: NSPasteboard
    ) async -> Bool {
        if await write(
            clip, plainOnly: mode.plainOnly, variant: variant, colorFormat: colorFormat, to: board
        ) {
            return true
        }
        // A vaulted clip's plain and rich readings are the same credential; never retry a declined vault read.
        guard mode.plainOnly, !clip.isVaulted else { return false }
        return await write(clip, plainOnly: false, variant: variant, colorFormat: colorFormat, to: board)
    }

    // MARK: - The file destination

    /// One uniquely named board per call, released after: a named board is readable by any process,
    /// and overlapping calls on a shared board cleared each other's contents.
    private static func withScratch<T>(_ body: @MainActor (NSPasteboard) async -> T) async -> T {
        let scratch = NSPasteboard.withUniqueName()
        defer {
            scratch.clearContents()
            scratch.releaseGlobally()
        }
        return await body(scratch)
    }

    private func writeAsFile(
        _ clip: Clip,
        variant: ClipVariant?,
        colorFormat: ColorFormat,
        to board: NSPasteboard
    ) async -> Bool {
        guard !clip.isVaulted else { return false }
        return await Self.withScratch { scratch in
            await materialize(clip, variant: variant, colorFormat: colorFormat, via: scratch, to: board)
        }
    }

    private func materialize(
        _ clip: Clip,
        variant: ClipVariant?,
        colorFormat: ColorFormat,
        via scratch: NSPasteboard,
        to board: NSPasteboard
    ) async -> Bool {
        guard await clip.kind.type.write(
            clip,
            to: scratch,
            PasteOptions(
                plainOnly: false,
                variant: variant,
                colorFormat: colorFormat,
                blobs: blobs,
                awaitVaulted: awaitVaulted,
                awaitImageText: awaitImageText
            )
        ) else { return false }

        // Keyed on `public.file-url`, not `readObjects(forClasses: [NSURL.self])`: `NSURL` also reads a plain string,
        // so a link clip's URL text would be treated as an existing file.
        if scratch.types?.contains(.fileURL) == true,
           let existing = scratch.readObjects(forClasses: [NSURL.self]) as? [URL],
           !existing.isEmpty {
            board.clearContents()
            board.writeObjects(existing as [NSURL])
            return true
        }

        guard let body = Self.fileBody(from: scratch, clip: clip),
              let url = ClipFile.write(
                  body.data,
                  extension: body.ext,
                  at: Date(),
                  in: fileDirectory
              )
        else { return false }

        board.clearContents()
        board.writeObjects([url as NSURL])
        return true
    }

    /// Image data before string: a kind that sets both wants the richer one on disk.
    private static func fileBody(from board: NSPasteboard, clip: Clip) -> (data: Data, ext: String)? {
        for type in ["public.png", "public.tiff", "public.jpeg", "public.heic"] {
            if let data = board.data(forType: .init(type)), !data.isEmpty {
                return (data, ClipFile.fileExtension(forPasteboardType: type))
            }
        }
        if let text = board.string(forType: .string), !text.isEmpty {
            let ext = clip.kind == .code
                ? ClipFile.fileExtension(forCodeLanguage: clip.codeLanguage)
                : "txt"
            return (Data(text.utf8), ext)
        }
        return nil
    }

    private func write(
        _ clip: Clip,
        plainOnly: Bool,
        variant: ClipVariant?,
        colorFormat: ColorFormat,
        to board: NSPasteboard
    ) async -> Bool {
        await clip.kind.type.write(
            clip,
            to: board,
            PasteOptions(
                plainOnly: plainOnly,
                variant: variant,
                pair: TextClipType.pair(for: variant),
                optimization: clip.kind == .image
                    ? ImageClipType.optimization(for: variant)
                    : nil,
                colorFormat: colorFormat,
                blobs: blobs,
                awaitVaulted: awaitVaulted,
                awaitImageText: awaitImageText,
                awaitTranslation: awaitTranslation,
                awaitCompressed: awaitCompressed,
                awaitAnnotated: awaitAnnotated
            )
        )
    }

    private var awaitVaulted: (@Sendable (UUID) async -> String?)? {
        guard let store else { return nil }
        let vault = self.vault
        return { id in
            guard let ref = try? await store.vaultRef(for: id) else { return nil }
            return try? await vault.read(ref)
        }
    }

    /// `nil` means the vault declined; never send the masked `previewText` instead.
    func vaultedPlaintext(of id: UUID) async -> String? {
        await awaitVaulted?(id)
    }

    private var awaitImageText: (@Sendable (UUID) async -> String?)? {
        guard let store, Preferences.shared.imageTextEnabled else { return nil }
        let deadline = Self.imageTextDeadline
        let poll = Self.imageTextPoll
        return { id in
            let giveUpAt = ContinuousClock.now.advanced(by: deadline)
            while ContinuousClock.now < giveUpAt {
                if let text = try? await store.imageText(for: id) { return text }
                try? await Task.sleep(for: poll)
            }
            // One last read: the drain may have landed inside the final sleep.
            return try? await store.imageText(for: id)
        }
    }

    private var awaitTranslation: (@Sendable (UUID, String, LanguagePair) async -> String?)? {
        let deadline = Self.translationDeadline
        let poll = Self.imageTextPoll
        return { id, text, pair in
            guard !text.isEmpty else { return nil }
            // Stamped once, outside the loop: the poll must ask for the reading of this text, not whatever the clip holds at the deadline.
            let stamp = SourceStamp(text)
            let giveUpAt = ContinuousClock.now.advanced(by: deadline)
            var state = await MainActor.run {
                TranslationService.shared.translate(clip: id, text: text, pair: pair)
            }
            while ContinuousClock.now < giveUpAt {
                switch state {
                case .done(let translated): return translated
                case .failed, .needsDownload: return nil
                case .running: try? await Task.sleep(for: poll)
                }
                state = await MainActor.run {
                    TranslationService.shared.state(clip: id, pair: pair, stamp: stamp)
                } ?? .running
            }
            return state.text
        }
    }

    private var awaitCompressed: (@Sendable (UUID, String, ImageOptimization) async -> Data?)? {
        let deadline = Self.compressionDeadline
        let poll = Self.imageTextPoll
        return { id, name, optimization in
            let stamp = SourceStamp(name)
            let giveUpAt = ContinuousClock.now.advanced(by: deadline)
            var state = await MainActor.run {
                ImageCompressionService.shared.compress(
                    clip: id, blobFilename: name, optimization: optimization
                )
            }
            while ContinuousClock.now < giveUpAt {
                switch state {
                case .done(let data): return data
                case .failed: return nil
                case .running: try? await Task.sleep(for: poll)
                }
                state = await MainActor.run {
                    ImageCompressionService.shared.state(
                        clip: id, optimization: optimization, stamp: stamp
                    )
                } ?? .running
            }
            return state.data
        }
    }

    private var awaitAnnotated: (@Sendable (UUID, String) async -> Data?)? {
        let deadline = Self.compressionDeadline
        let poll = Self.imageTextPoll
        let service = annotations
        return { id, name in
            let stamp = SourceStamp(name)
            let giveUpAt = ContinuousClock.now.advanced(by: deadline)
            var revision: Int?
            var state: AnnotationRenderService.State?
            while ContinuousClock.now < giveUpAt {
                if let revision {
                    state = await MainActor.run {
                        service.state(
                            clip: id, revision: revision, stamp: stamp
                        )
                    }
                } else {
                    let started: (Int, AnnotationRenderService.State)? = await MainActor.run {
                        guard let doc = service.doc(clip: id, blobFilename: name), !doc.isEmpty
                        else { return nil }
                        return (doc.revision, service.render(clip: id, blobFilename: name, doc: doc))
                    }
                    guard let started else {
                        try? await Task.sleep(for: poll)
                        continue
                    }
                    revision = started.0
                    state = started.1
                }
                switch state {
                case .done(let data): return data
                case .failed: return nil
                case .running, .none: try? await Task.sleep(for: poll)
                }
            }
            return state?.data
        }
    }

    // MARK: - Synthetic keystroke

    /// ⌘ is absent on purpose: the event carries `.maskCommand` anyway.
    private static let strayModifiers: CGEventFlags = [
        .maskAlternate, .maskShift, .maskControl,
    ]

    private static let modifierRelease: Duration = .milliseconds(300)
    private static let modifierPoll: Duration = .milliseconds(15)

    /// `RegisterEventHotKey` fires on key down, and `.cghidEventTap` merges the physical modifier state,
    /// so a held ⌥ turns the synthetic ⌘V into ⌥⌘V. See docs/learnings/the-modifier-merge-at-the-hid-tap.md.
    private func waitForStrayModifiers() async {
        let giveUpAt = ContinuousClock.now.advanced(by: Self.modifierRelease)
        while ContinuousClock.now < giveUpAt {
            if CGEventSource.flagsState(.combinedSessionState)
                .isDisjoint(with: Self.strayModifiers) { return }
            try? await Task.sleep(for: Self.modifierPoll)
        }
    }

    /// `kVK_ANSI_V` is a physical key position, so this is correct on any layout.
    /// An explicit ⌥-up `.flagsChanged` brackets the V for a user still holding ⌥.
    private func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_V)

        // Re-read rather than trust the wait: the wait has a ceiling.
        let held = CGEventSource.flagsState(.combinedSessionState)
        let strays = held.intersection(Self.strayModifiers)

        // Keyed to ⌥'s keycode so it is a well-formed modifier transition, not a bare flag assignment.
        if !strays.isEmpty { postFlags(.maskCommand, source: source) }

        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown)
            else { continue }
            event.flags = .maskCommand
            event.post(tap: .cghidEventTap)
        }

        // Put back what the fingers still hold, so releasing ⌥ afterwards is a transition the system expects.
        if !strays.isEmpty { postFlags(held, source: source) }
    }

    private func postFlags(_ flags: CGEventFlags, source: CGEventSource?) {
        guard let event = CGEvent(
            keyboardEventSource: source,
            virtualKey: CGKeyCode(kVK_Option),
            keyDown: true
        ) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}
