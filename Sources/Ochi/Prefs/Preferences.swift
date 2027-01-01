import AnnotationTools
import Foundation
import OchiEyes
import Observation
import Security

enum SpeechModelChoice: String, CaseIterable, Codable, Identifiable, Sendable {
    /// English-only streaming Parakeet Unified 0.6B (`int8`, 1120 ms tier) with Silero VAD.
    case englishUnified
    /// 25-language Parakeet TDT 0.6B v3.
    case multilingualV3

    var id: String { rawValue }

    var label: String {
        switch self {
        case .englishUnified: "English (Fast, Streaming)"
        case .multilingualV3: "Multilingual (25 languages)"
        }
    }
}

struct IgnoredApp: Codable, Equatable, Identifiable, Sendable {
    var bundleID: String
    var name: String

    var id: String { bundleID }

    static func normalized(_ apps: [IgnoredApp]) -> [IgnoredApp] {
        var seen: Set<String> = []
        return apps
            .map {
                IgnoredApp(
                    bundleID: $0.bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
                    name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            .filter { !$0.bundleID.isEmpty && seen.insert($0.bundleID.lowercased()).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private var pendingFlush: Task<Void, Never>?

    nonisolated static let imageStorageRange = 1...50

    nonisolated static let defaultImageStorageGB = 2

    nonisolated static let vaultExpiryRange = 0...168

    nonisolated static let defaultVaultExpiryHours = 24

    // MARK: Values

    var autoPasteEnabled: Bool { didSet { write(oldValue, autoPasteEnabled, Key.autoPaste) } }

    var hoverSelectsEnabled: Bool {
        didSet { write(oldValue, hoverSelectsEnabled, Key.hoverSelects) }
    }

    var isCapturePaused: Bool {
        didSet { write(oldValue, isCapturePaused, Key.capturePaused) }
    }

    /// Game mode: the double Shift and double Control gestures stop listening.
    var areGesturesMuted: Bool {
        didSet { write(oldValue, areGesturesMuted, Key.gesturesMuted) }
    }

    var linkPreviewsEnabled: Bool {
        didSet { write(oldValue, linkPreviewsEnabled, Key.linkPreviews) }
    }

    var mapPreviewsEnabled: Bool {
        didSet { write(oldValue, mapPreviewsEnabled, Key.mapPreviews) }
    }

    var imageTextEnabled: Bool {
        didSet { write(oldValue, imageTextEnabled, Key.imageText) }
    }

    var cliEnabled: Bool { didSet { write(oldValue, cliEnabled, Key.cliEnabled) } }

    /// Enables mutating CLI verbs (`push`, `paste`, `rm`, `star`). Off by default so turning on
    /// Coding agents exposes read-only history search only.
    var cliWriteEnabled: Bool { didSet { write(oldValue, cliWriteEnabled, Key.cliWriteEnabled) } }

    var meaningSearchEnabled: Bool {
        didSet { write(oldValue, meaningSearchEnabled, Key.meaningSearch) }
    }

    var vaultExpiryHours: Int {
        didSet {
            let clamped = Self.clampVaultExpiry(vaultExpiryHours)
            if clamped != vaultExpiryHours { vaultExpiryHours = clamped; return }
            write(oldValue, vaultExpiryHours, Key.vaultExpiry)
        }
    }

    var requiresAuthToReveal: Bool {
        didSet { write(oldValue, requiresAuthToReveal, Key.requiresAuthToReveal) }
    }

    var bitwardenEnabled: Bool {
        didSet { write(oldValue, bitwardenEnabled, Key.bitwardenEnabled) }
    }

    var imageStorageGB: Int {
        didSet {
            let clamped = Self.clampImageStorage(imageStorageGB)
            if clamped != imageStorageGB { imageStorageGB = clamped; return }
            write(oldValue, imageStorageGB, Key.imageStorage)
        }
    }

    var undoDepth: Int {
        didSet {
            let clamped = Undo.clampDepth(undoDepth)
            if clamped != undoDepth { undoDepth = clamped; return }
            write(oldValue, undoDepth, Key.undoDepth)
        }
    }

    var bottomPaneHeight: CGFloat {
        didSet {
            let clamped = Token.Metric.clampBottomPaneHeight(bottomPaneHeight)
            if clamped != bottomPaneHeight { bottomPaneHeight = clamped; return }
            guard bottomPaneHeight != oldValue else { return }
            defaults.set(bottomPaneHeight, forKey: Key.bottomPaneHeight)
            scheduleFlush()
        }
    }

    var ignoredApps: [IgnoredApp] {
        didSet {
            let normalized = IgnoredApp.normalized(ignoredApps)
            if normalized != ignoredApps { ignoredApps = normalized; return }
            guard normalized != oldValue else { return }
            writeEncoded(normalized, Key.ignoredApps)
            flush()
        }
    }

    var imageOptimizations: [ImageOptimization] {
        didSet {
            let stored = ImageOptimization.clamped(imageOptimizations)
            if stored != imageOptimizations { imageOptimizations = stored; return }
            guard stored != oldValue else { return }
            writeEncoded(stored, Key.imageOptimizations)
            scheduleFlush()
        }
    }

    var annotationToolState: ToolState? {
        didSet {
            guard annotationToolState != oldValue else { return }
            writeEncoded(annotationToolState, Key.annotationToolState)
            flush()
        }
    }

    var hotkey: HotkeyBinding {
        didSet {
            guard hotkey != oldValue else { return }
            writeEncoded(hotkey, Key.hotkey)
            flush()
        }
    }

    var pastePlainHotkey: HotkeyBinding {
        didSet {
            guard pastePlainHotkey != oldValue else { return }
            writeEncoded(pastePlainHotkey, Key.pastePlainHotkey)
            flush()
        }
    }

    var pasteFileHotkey: HotkeyBinding {
        didSet {
            guard pasteFileHotkey != oldValue else { return }
            writeEncoded(pasteFileHotkey, Key.pasteFileHotkey)
            flush()
        }
    }

    var transcribePaneHotkey: HotkeyBinding {
        didSet {
            guard transcribePaneHotkey != oldValue else { return }
            writeEncoded(transcribePaneHotkey, Key.transcribePaneHotkey)
            flush()
        }
    }

    /// A device uid, not an `AudioObjectID`: ids are reassigned when a device is unplugged and returns.
    var transcribeInputDeviceUID: String {
        didSet {
            guard transcribeInputDeviceUID != oldValue else { return }
            defaults.set(transcribeInputDeviceUID, forKey: Key.transcribeInputDeviceUID)
            flush()
        }
    }

    var speechModel: SpeechModelChoice {
        didSet { write(oldValue.rawValue, speechModel.rawValue, Key.speechModel) }
    }

    var cleanFillerWords: Bool {
        didSet { write(oldValue, cleanFillerWords, Key.cleanFillerWords) }
    }

    var glass: GlassSettings {
        didSet {
            let clamped = glass.clamped
            if clamped != glass { glass = clamped; return }
            guard clamped != oldValue else { return }
            writeEncoded(clamped, Key.glass)
            scheduleFlush()
        }
    }

    var eyes: EyesAppearance {
        didSet {
            let clamped = eyes.clamped
            if clamped != eyes { eyes = clamped; return }
            guard clamped != oldValue else { return }
            writeEncoded(clamped, Key.eyes)
            scheduleFlush()
        }
    }

    var notch: NotchMetrics {
        didSet {
            let clamped = notch.clamped
            if clamped != notch { notch = clamped; return }
            guard clamped != oldValue else { return }
            writeEncoded(clamped, Key.notch)
            scheduleFlush()
        }
    }

    var shelf: ShelfSettings {
        didSet {
            let clamped = shelf.clamped
            if clamped != shelf { shelf = clamped; return }
            guard clamped != oldValue else { return }
            writeEncoded(clamped, Key.shelf)
            scheduleFlush()
        }
    }

    var viz: VizSettings {
        didSet {
            let clamped = viz.clamped
            if clamped != viz { viz = clamped; return }
            guard clamped != oldValue else { return }
            writeEncoded(clamped, Key.viz)
            scheduleFlush()
        }
    }

    var code: CodeSettings {
        didSet {
            guard code != oldValue else { return }
            writeEncoded(code, Key.code)
            flush()
        }
    }

    var inputOverlay: InputOverlaySettings {
        didSet {
            guard inputOverlay != oldValue else { return }
            writeEncoded(inputOverlay, Key.inputOverlay)
            flush()
        }
    }

    func isEnabled(_ preference: RefinerPreference) -> Bool {
        switch preference {
        case .linkPreviews: linkPreviewsEnabled
        case .mapPreviews: mapPreviewsEnabled
        case .codeDetection: code.isEnabled
        case .imageText: imageTextEnabled
        case .always: true
        }
    }

    var colorFormat: ColorFormat {
        didSet { write(oldValue.rawValue, colorFormat.rawValue, Key.colorFormat) }
    }

    var isDebugPanelEnabled: Bool {
        didSet { write(oldValue, isDebugPanelEnabled, Key.debugPanel) }
    }

    var debugBlockHeight: CGFloat {
        Token.Metric.debugBlockHeight(enabled: isDebugPanelEnabled)
    }

    var panelHeight: CGFloat { expandedHeight(showingBottomPane: false) }

    var shellHeight: CGFloat {
        Token.Metric.shellHeight(
            shelfHeight: shelf.rowHeight,
            debugHeight: debugBlockHeight,
            paddingTop: glass.paddingTop,
            paddingBottom: glass.paddingBottom,
            toolbarToShelf: glass.toolbarToShelf
        )
    }

    func expandedHeight(showingBottomPane: Bool) -> CGFloat {
        Token.Metric.panelHeight(
            shelfHeight: shelf.rowHeight,
            debugHeight: debugBlockHeight,
            bottomPaneHeight: Token.Metric.bottomPaneBlockHeight(
                open: showingBottomPane, height: bottomPaneHeight
            ),
            paddingTop: glass.paddingTop,
            paddingBottom: glass.paddingBottom,
            toolbarToShelf: glass.toolbarToShelf
        )
    }

    var hasSeenWelcome: Bool { didSet { write(oldValue, hasSeenWelcome, Key.seenWelcome) } }

    /// Set on first dictation so future launches and wakes gently prewarm Parakeet in the background
    /// without adding launch RAM/CPU for users who never dictate.
    var hasUsedDictation: Bool { didSet { write(oldValue, hasUsedDictation, Key.usedDictation) } }

    var launchAtLogin: Bool { didSet { write(oldValue, launchAtLogin, Key.launchAtLogin) } }

    // MARK: Init

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.autoPaste: true,
            Key.hoverSelects: true,
            Key.capturePaused: false,
            Key.gesturesMuted: false,
            Key.linkPreviews: false,
            Key.mapPreviews: false,
            Key.imageText: true,
            Key.imageStorage: Self.defaultImageStorageGB,
            Key.undoDepth: Undo.defaultDepth,
            Key.bottomPaneHeight: Token.Metric.bottomPaneHeight,
            Key.seenWelcome: false,
            Key.usedDictation: false,
            Key.launchAtLogin: false,
            Key.debugPanel: false,
            Key.cliEnabled: false,
            Key.cliWriteEnabled: false,
            Key.meaningSearch: false,
            Key.vaultExpiry: Self.defaultVaultExpiryHours,
            Key.requiresAuthToReveal: false,
            Key.bitwardenEnabled: false,
            Key.cleanFillerWords: true
        ])
        autoPasteEnabled = defaults.bool(forKey: Key.autoPaste)
        hoverSelectsEnabled = defaults.bool(forKey: Key.hoverSelects)
        isCapturePaused = defaults.bool(forKey: Key.capturePaused)
        areGesturesMuted = defaults.bool(forKey: Key.gesturesMuted)
        linkPreviewsEnabled = defaults.bool(forKey: Key.linkPreviews)
        mapPreviewsEnabled = defaults.bool(forKey: Key.mapPreviews)
        imageTextEnabled = defaults.bool(forKey: Key.imageText)
        imageStorageGB = Self.clampImageStorage(defaults.integer(forKey: Key.imageStorage))
        undoDepth = Undo.clampDepth(defaults.integer(forKey: Key.undoDepth))
        bottomPaneHeight = Token.Metric.clampBottomPaneHeight(
            defaults.double(forKey: Key.bottomPaneHeight)
        )
        isDebugPanelEnabled = defaults.bool(forKey: Key.debugPanel)
        cliEnabled = defaults.bool(forKey: Key.cliEnabled)
        cliWriteEnabled = defaults.bool(forKey: Key.cliWriteEnabled)
        meaningSearchEnabled = defaults.bool(forKey: Key.meaningSearch)
        vaultExpiryHours = Self.clampVaultExpiry(defaults.integer(forKey: Key.vaultExpiry))
        requiresAuthToReveal = defaults.bool(forKey: Key.requiresAuthToReveal)
        bitwardenEnabled = defaults.bool(forKey: Key.bitwardenEnabled)
        hasSeenWelcome = defaults.bool(forKey: Key.seenWelcome)
        hasUsedDictation = defaults.bool(forKey: Key.usedDictation)
        launchAtLogin = defaults.bool(forKey: Key.launchAtLogin)
        ignoredApps = IgnoredApp.normalized(Self.decode([IgnoredApp].self, defaults, Key.ignoredApps) ?? [])
        imageOptimizations = ImageOptimization.clamped(
            Self.decode([ImageOptimization].self, defaults, Key.imageOptimizations)
                ?? ImageOptimization.defaults
        )
        annotationToolState = Self.decode(ToolState.self, defaults, Key.annotationToolState)
        hotkey = Self.decode(HotkeyBinding.self, defaults, Key.hotkey) ?? .default
        pastePlainHotkey = Self.decode(HotkeyBinding.self, defaults, Key.pastePlainHotkey)
            ?? .pastePlainDefault
        pasteFileHotkey = Self.decode(HotkeyBinding.self, defaults, Key.pasteFileHotkey)
            ?? .pasteFileDefault
        transcribePaneHotkey = Self.decode(HotkeyBinding.self, defaults, Key.transcribePaneHotkey)
            ?? .transcribePaneDefault
        transcribeInputDeviceUID = defaults.string(forKey: Key.transcribeInputDeviceUID) ?? ""
        speechModel = defaults.string(forKey: Key.speechModel)
            .flatMap(SpeechModelChoice.init(rawValue:)) ?? .englishUnified
        cleanFillerWords = defaults.bool(forKey: Key.cleanFillerWords)
        glass = (Self.decode(GlassSettings.self, defaults, Key.glass) ?? GlassSettings()).clamped
        eyes = (Self.decode(EyesAppearance.self, defaults, Key.eyes) ?? EyesAppearance()).clamped
        notch = (Self.decode(NotchMetrics.self, defaults, Key.notch) ?? NotchMetrics()).clamped
        var storedShelf = (Self.decode(ShelfSettings.self, defaults, Key.shelf) ?? ShelfSettings()).clamped
        if let override = DebugOptions.cardScale { storedShelf.cardScale = override }
        shelf = storedShelf
        code = Self.decode(CodeSettings.self, defaults, Key.code) ?? CodeSettings()
        inputOverlay = Self.decode(InputOverlaySettings.self, defaults, Key.inputOverlay) ?? InputOverlaySettings()
        colorFormat = defaults.string(forKey: Key.colorFormat)
            .flatMap(ColorFormat.init(rawValue:)) ?? .hex
        viz = (Self.decode(VizSettings.self, defaults, Key.viz) ?? VizSettings()).clamped
    }

    // MARK: Pure helpers

    nonisolated static func clampImageStorage(_ value: Int) -> Int {
        min(max(value, imageStorageRange.lowerBound), imageStorageRange.upperBound)
    }

    nonisolated static func clampVaultExpiry(_ value: Int) -> Int {
        min(max(value, vaultExpiryRange.lowerBound), vaultExpiryRange.upperBound)
    }

    static func captureExclusions(_ apps: [IgnoredApp]) -> Set<String> {
        ClipboardService.alwaysIgnoredBundleIDs.union(apps.map(\.bundleID))
    }

    // MARK: Private

    private enum Key {
        static let autoPaste = "autoPasteEnabled"
        static let hoverSelects = "hoverSelectsEnabled"
        static let capturePaused = "capturePaused"
        static let gesturesMuted = "gesturesMuted"
        static let linkPreviews = "linkPreviewsEnabled"
        static let mapPreviews = "mapPreviewsEnabled"
        static let imageText = "imageTextEnabled"
        static let imageStorage = "imageStorageGB"
        static let undoDepth = "undoDepth"
        static let ignoredApps = "ignoredApps"
        static let imageOptimizations = "imageOptimizations"
        static let annotationToolState = "annotationToolState"
        static let hotkey = "hotkeyBinding"
        /// A new key, not a rename of `screenTextHotkeyBinding`: reusing it would turn a returning user's saved chord into the paste chord.
        static let pastePlainHotkey = "pastePlainHotkeyBinding"
        static let pasteFileHotkey = "pasteFileHotkeyBinding"
        static let transcribePaneHotkey = "transcribePaneHotkeyBinding"
        static let transcribeInputDeviceUID = "transcribeInputDeviceUID"
        static let speechModel = "speechModelChoice"
        static let cleanFillerWords = "cleanFillerWords"
        static let seenWelcome = "hasSeenWelcome"
        static let usedDictation = "hasUsedDictation"
        static let launchAtLogin = "launchAtLogin"
        static let glass = "glassSettings"
        static let eyes = "eyesAppearance"
        static let notch = "notchMetrics"
        static let shelf = "shelfSettings"
        static let viz = "vizSettings"
        static let code = "codeSettings"
        static let inputOverlay = "inputOverlaySettings"
        static let colorFormat = "colorFormat"
        static let debugPanel = "debugPanelEnabled"
        static let cliEnabled = "cliEnabled"
        static let cliWriteEnabled = "cliWriteEnabled"
        static let meaningSearch = "meaningSearchEnabled"
        static let vaultExpiry = "vaultExpiryHours"
        static let requiresAuthToReveal = RevealState.requiresAuthDefaultsKey
        static let bitwardenEnabled = "bitwardenEnabled"
        static let bottomPaneHeight = "bottomPaneHeight"
    }

    private func write<T: Equatable>(_ old: T, _ new: T, _ key: String) {
        guard old != new else { return }
        defaults.set(new, forKey: key)
        flush()
    }

    /// `set` only queues, and this app is usually killed rather than quit, so a `SIGTERM` inside the coalescing window drops the write.
    private func flush() {
        pendingFlush?.cancel()
        pendingFlush = nil
        defaults.synchronize()
    }

    func flushPending() {
        guard pendingFlush != nil else { return }
        flush()
    }

    private func scheduleFlush() {
        pendingFlush?.cancel()
        pendingFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// A value that fails to encode leaves the stored one alone: `defaults.set(nil, …)` would erase it.
    private func writeEncoded<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? Self.encoder.encode(value) else {
            NSLog("Preferences: could not encode \(key); the stored value is unchanged")
            return
        }
        defaults.set(data, forKey: key)
    }

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    private static func decode<T: Decodable>(_: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? Self.decoder.decode(T.self, from: data)
    }
}
