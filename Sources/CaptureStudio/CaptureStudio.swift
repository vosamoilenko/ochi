import AppKit
import Carbon
import CaptureCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class CaptureStudio: NSObject, NSWindowDelegate, ObservableObject {
    @Published public private(set) var shortcutConflict = ""
    public struct Hotkeys {
        public var register: (_ id: UInt32, _ keyCode: UInt32, _ modifiers: UInt32, _ action: @escaping @MainActor () -> Void) -> Bool
        public var release: (_ id: UInt32) -> Void
        public var conflict: (_ keyCode: UInt32, _ modifiers: UInt32) -> String?

        public init(
            register: @escaping (UInt32, UInt32, UInt32, @escaping @MainActor () -> Void) -> Bool,
            release: @escaping (UInt32) -> Void,
            conflict: @escaping (UInt32, UInt32) -> String?
        ) {
            self.register = register
            self.release = release
            self.conflict = conflict
        }
    }

    public static let hotkeyIDs: ClosedRange<UInt32> = 101...106
    private static let chordIDs = hotkeyIDs.lowerBound...(hotkeyIDs.upperBound - 1)
    private static let escapeID = hotkeyIDs.upperBound

    let defaults = UserDefaults.standard
    let library = Library()
    var windows = [String: NSWindow]()
    var pins = [NSWindow]()
    var nextCursor = CursorAppearance()
    var huds = [CGDirectDisplayID: FloatingPanel]()
    var draw: DrawOverlay?
    public var recordingControlsFrames: [CGDirectDisplayID: CGRect] { huds.mapValues(\.frame) }
    public var recordingControlsFrame: CGRect? { huds.values.first?.frame }
    public var isRecordingLive: Bool { recorder.phase == .live }
    var toastPanel: FloatingPanel?
    var sharing: NSSharingServicePicker?
    private let picker = RegionPicker()
    private var directorRun: ObjectIdentifier?
    private var registeredDigits = Set<Int>()
    private var windowObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private let hotkeys: Hotkeys
    let openSettings: () -> Void
    let anchor: () -> NSView?
    let onRecordingFinishing: (_ id: UUID, _ thumbnailPNG: Data?) -> Void
    let onRecordingFailed: (_ id: UUID) -> Void
    let onCapture: (_ url: URL, _ pendingID: UUID?, _ thumbnailPNG: Data?) -> Void
    private let onStatus: (_ recording: Bool, _ detail: String) -> Void
    var activeScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    public init(
        storage: URL,
        hotkeys: Hotkeys,
        openSettings: @escaping () -> Void,
        anchor: @escaping () -> NSView?,
        onRecordingFinishing: @escaping (_ id: UUID, _ thumbnailPNG: Data?) -> Void = { _, _ in },
        onRecordingFailed: @escaping (_ id: UUID) -> Void = { _ in },
        onCapture: @escaping (_ url: URL, _ pendingID: UUID?, _ thumbnailPNG: Data?) -> Void,
        onStatus: @escaping (_ recording: Bool, _ detail: String) -> Void
    ) {
        Output.root = storage
        self.hotkeys = hotkeys
        self.openSettings = openSettings
        self.anchor = anchor
        self.onRecordingFinishing = onRecordingFinishing
        self.onRecordingFailed = onRecordingFailed
        self.onCapture = onCapture
        self.onStatus = onStatus
        super.init()
    }

    // Save the actual URL macOS assigned in Trash, including any collision suffix.
    private lazy var trash: (URL) throws -> Void = { [weak self] url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        guard let original = result as URL? else { return }
        Task { @MainActor in
            self?.library.remember(
                RecentFile(
                    url: original, description: "Original in Trash", original: original,
                    originalIdentity: RecentFile.identity(original)))
        }
    }

    lazy var watcher = Watcher(
        removeOriginal: trash,
        onResult: { [weak self] url, before in
            Task { @MainActor in
                let detail = "\(Shrink.formatBytes(before)) → \(Shrink.formatBytes(Shrink.fileSize(url)))"
                self?.ready(RecentFile(url: url, description: detail), preview: false)
            }
        }, onEvent: { [weak self] line in Task { @MainActor in self?.library.report(line) } })

    private lazy var queue = ShrinkQueue(
        removeOriginal: trash,
        onComplete: { [weak self] job in
            Task { @MainActor in self?.completed(job) }
        })

    lazy var recorder: Recorder = {
        let recorder = Recorder(
            onEvent: { [weak self] line in self?.toast(line) },
            onStateChange: { [weak self] _ in self?.updateHUD() })
        recorder.onFinishing = { [weak self] id, thumb in
            self?.onRecordingFinishing(id, thumb)
        }
        recorder.onFinishFailed = { [weak self] id in
            self?.onRecordingFailed(id)
        }
        recorder.onFile = { [weak self] url, detail, screen, pendingID, thumb in
            self?.deliverCapture(url, description: detail, screen: screen, pendingID: pendingID, thumbnailPNG: thumb)
        }
        recorder.onDemo = { [weak self] url in self?.editVideo(url) }
        recorder.onText = { [weak self] data in self?.readText(data: data) }
        recorder.onRecovery = { [weak self] file in self?.recover(file) }
        return recorder
    }()

    // MARK: Lifecycle

    public func start() {
        registerKeys(family: family)
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? StudioOwned, window.occlusionState.contains(.visible) else { return }
            MainActor.assumeIsolated { self?.recorder.refreshExclusion() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.recorder.isRecording else { return }
                self.updateHUD()
            }
        }
        let files =
            (try? FileManager.default.contentsOfDirectory(at: Output.staging, includingPropertiesForKeys: nil))
            ?? []
        for url in files where Shrink.isSupported(url) && Shrink.fileSize(url) > 0 {
            library.remember(RecentFile(url: url, description: "Unfinished · Save a copy", recovery: true))
        }
        if !files.isEmpty { history() }
        if defaults.bool(forKey: CaptureKey.watch) && !watcher.start() {
            defaults.set(false, forKey: CaptureKey.watch)
            toast("Can’t watch the screenshot folder. Check access in Settings.")
        }
    }

    public func canQuit() -> Bool {
        if recorder.isRecording {
            toast("Stop recording before quitting.")
            return false
        }
        if library.jobs > 0 {
            toast("Files are still being processed.")
            return false
        }
        return true
    }

    public func shutdown() {
        windowObserver.map(NotificationCenter.default.removeObserver)
        screenObserver.map(NotificationCenter.default.removeObserver)
        screenObserver = nil
        picker.cancel()
        closeDraw()
        watcher.stop()
        if recorder.isRecording { recorder.stop() }
    }

    // MARK: Shrinking

    public func shrink(urls: [URL]) {
        let items = urls.filter(\.isFileURL)
        guard !items.isEmpty else { return }
        library.begin(items.count)
        refresh()
        queue.enqueue(items)
    }

    func completed(_ job: ShrinkJobResult) {
        library.complete(job)
        if let url = job.output, !job.isError {
            let text =
                job.skipped
                ? "Already optimal · \(Shrink.formatBytes(job.outputBytes))"
                : "\(Shrink.formatBytes(job.sourceBytes)) → \(Shrink.formatBytes(job.outputBytes))"
            ready(RecentFile(url: url, description: text), preview: library.count == 1)
        }
        refresh()
        if library.jobs == 0 && (library.count > 1 || library.errors > 0) {
            let message =
                "\(library.count-library.errors-library.skipped) done · \(library.skipped) skipped · \(library.errors) failed"
            toast(message + "\n\(Shrink.formatBytes(library.before)) → \(Shrink.formatBytes(library.after))")
            if library.errors > 0 { history(activity: true) }
        }
    }

    func recover(_ file: URL) {
        library.remember(RecentFile(url: file, description: "Save failed · recover this file", recovery: true))
        toast("Couldn’t save. Choose a new destination in Recent.")
        history()
    }

    // MARK: Shortcuts

    static func modifiers(family: Int) -> Int {
        family == 1 ? cmdKey | shiftKey | optionKey : controlKey | shiftKey | optionKey
    }

    static func chordLabel(family: Int, _ digit: Int) -> String {
        (family == 1 ? "⌘⌥⇧" : "⌃⌥⇧") + String(digit)
    }

    var family: Int { defaults.integer(forKey: CaptureKey.shortcutFamily) }

    private var chords: [(digit: Int, keyCode: Int, shortLabel: String, claim: String, action: @MainActor () -> Void)] {
        [
            (4, kVK_ANSI_4, "screenshot", "takes a screenshot", { [weak self] in self?.capture(.shot) }),
            (5, kVK_ANSI_5, "record area/display", "records a region or stops recording", { [weak self] in self?.capture(.record) }),
            (6, kVK_ANSI_6, "window/app", "records a window, app or display", { [weak self] in self?.systemPicker() }),
            (7, kVK_ANSI_7, "copy text", "copies text from the screen", { [weak self] in self?.capture(.text) }),
            (8, kVK_ANSI_8, "repeat", "repeats the last screenshot region", { [weak self] in
                self?.capture(.shot, repeatLast: true)
            }),
        ]
    }

    public func shortcutSummary(forFamily family: Int) -> String {
        chords
            .map { "\(Self.chordLabel(family: family, $0.digit)) \($0.shortLabel)" }
            .joined(separator: " · ")
    }

    public func recoverHotkeys(forceReregister: Bool = true) {
        guard forceReregister || !shortcutConflict.isEmpty else { return }
        _ = registerKeys(family: family)
    }

    @discardableResult
    func registerKeys(family: Int) -> [String] {
        let modifiers = UInt32(Self.modifiers(family: family))
        var failed = [String]()
        registeredDigits = []
        for (id, chord) in zip(Self.chordIDs, chords) {
            if hotkeys.register(id, UInt32(chord.keyCode), modifiers, chord.action) {
                registeredDigits.insert(chord.digit)
            } else {
                failed.append(Self.chordLabel(family: family, chord.digit))
            }
        }
        setShortcutStatus(failed.isEmpty ? "" : "\(failed.joined(separator: ", ")) held by another app.")
        return failed
    }

    private func setShortcutStatus(_ status: String) {
        library.status = status
        shortcutConflict = status
    }

    func switchFamily(to new: Int) {
        let old = family
        if new == old {
            if !shortcutConflict.isEmpty {
                _ = registerKeys(family: old)
            }
            return
        }
        let modifiers = UInt32(Self.modifiers(family: new))
        if let clash = chords.lazy.compactMap({ chord in
            self.hotkeys.conflict(UInt32(chord.keyCode), modifiers).map {
                "\(Self.chordLabel(family: new, chord.digit)) \($0)."
            }
        }).first {
            setShortcutStatus(clash)
            return
        }
        let failed = registerKeys(family: new)
        guard failed.isEmpty else {
            registerKeys(family: old)
            setShortcutStatus("\(failed.joined(separator: ", ")) held by another app.")
            return
        }
        defaults.set(new, forKey: CaptureKey.shortcutFamily)
    }

    func registeredChord(_ digit: Int) -> Int? {
        registeredDigits.contains(digit) ? digit : nil
    }

    @discardableResult
    public func setShortcutFamily(_ new: Int) -> String {
        switchFamily(to: new)
        return shortcutConflict
    }

    public func setWatchFolderEnabled(_ enabled: Bool) -> Bool {
        if enabled {
            if watcher.start() {
                defaults.set(true, forKey: CaptureKey.watch)
                return true
            }
            defaults.set(false, forKey: CaptureKey.watch)
            toast("Can’t watch this folder")
            return false
        } else {
            watcher.stop()
            defaults.set(false, forKey: CaptureKey.watch)
            return false
        }
    }

    public var videoRecordGestureEnabled: Bool {
        defaults.object(forKey: CaptureKey.videoRecordGesture) as? Bool ?? true
    }

    public func toggleVideoRecord() {
        capture(.record)
    }

    public func claim(ofKeyCode keyCode: UInt32, modifiers: UInt32) -> String? {
        guard modifiers == UInt32(Self.modifiers(family: family)) else { return nil }
        return chords.first { UInt32($0.keyCode) == keyCode && registeredDigits.contains($0.digit) }?.claim
    }

    public var holdsEscape: Bool { directorRun != nil }

    func claimEscape(for run: AnyObject, _ action: @escaping @MainActor () -> Void) -> Bool {
        guard directorRun == nil, hotkeys.register(Self.escapeID, UInt32(kVK_Escape), 0, action) else { return false }
        directorRun = ObjectIdentifier(run)
        return true
    }

    func releaseEscape(for run: AnyObject) {
        guard directorRun == ObjectIdentifier(run) else { return }
        hotkeys.release(Self.escapeID)
        directorRun = nil
    }

    // MARK: Capture

    func refresh() {
        onStatus(
            recorder.isRecording,
            recorder.isRecording ? recorder.clock : (library.jobs > 0 ? "\(library.jobs)" : ""))
    }

    func history(activity: Bool = false) {
        show("Captures", .init(width: 720, height: 460), HistoryView(app: self, library: library, activity: activity))
    }

    func access() -> Bool {
        if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() { return true }
        openSettings()
        toast("Allow Ochi to record the screen, then retry.")
        return false
    }

    func capture(_ intent: Intent, repeatLast: Bool = false, options: TakeOptions? = nil) {
        if recorder.isRecording && intent == .record {
            stop()
            return
        }
        if recorder.isRecording && intent == .demo {
            toast("Finish the current take first.")
            return
        }
        guard access() else { return }
        if repeatLast, let screen = activeScreen, let region = Region.last(on: screen) {
            recorder.screenshot(region)
            return
        }
        let resolvedOptions = options ?? TakeOptions.shortcutDefaults(from: defaults)
        let obscuring = pins + [toastPanel].compactMap { $0 }
        let visible = obscuring.filter { $0.isVisible }
        visible.forEach { $0.orderOut(nil) }
        picker.pick(intent) { [weak self] region in
            guard let self else { return }
            for w in visible where self.pins.contains(w) {
                w.orderFrontRegardless()
            }
            guard let region else { return }
            if intent == .record || intent == .demo {
                self.recorder.record(region, options: resolvedOptions)
            } else {
                self.recorder.screenshot(region, text: intent == .text)
            }
        }
    }

    func stop() {
        recorder.stop()
    }

    func systemPicker(_ request: RecordingPicker? = nil) {
        if recorder.isRecording {
            stop()
            return
        }
        if access() {
            pins.forEach { $0.orderOut(nil) }
            toastPanel?.orderOut(nil)
            let resolved = request ?? .shortcut(TakeOptions.shortcutDefaults(from: defaults))
            recorder.recordWithSystemPicker(resolved)
        }
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .image]
        panel.prompt = "Shrink"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { shrink(urls: panel.urls) }
    }

    public func fit(_ file: URL) {
        let prompt = NSAlert()
        prompt.messageText = "Fit under a file size"
        prompt.informativeText = "Limit in MB. The original stays untouched."
        let field = EditingField(string: "8")
        field.frame.size = .init(width: 200, height: 24)
        prompt.accessoryView = field
        prompt.addButton(withTitle: "Fit Under")
        prompt.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        guard let mb = Double(field.stringValue), (0.01...100000).contains(mb) else {
            toast("Enter a size from 0.01 to 100000 MB")
            return
        }
        toast("Fitting \(file.lastPathComponent)…")
        Task {
            do {
                let output = try await Output.fit(
                    file, bytes: Int64(mb * 1_000_000), into: file.deletingLastPathComponent(), preset: .current)
                deliverCapture(output, description: Shrink.formatBytes(Shrink.fileSize(output)))
            } catch { toast(error.localizedDescription) }
        }
    }

    public func editVideo(_ url: URL) {
        show("Edit • " + url.lastPathComponent, .init(width: 900, height: 620), VideoEdit(app: self, url: url))
    }

    func deliverCapture(
        _ url: URL,
        description: String,
        screen: NSScreen? = nil,
        pendingID: UUID? = nil,
        thumbnailPNG: Data? = nil
    ) {
        let item = RecentFile(url: url, description: description)
        onCapture(url, pendingID, thumbnailPNG)
        ready(item, screen: screen)
    }
}
