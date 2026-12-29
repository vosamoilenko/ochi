import AVFoundation
import AppKit
import CaptureCore
import CaptureStudio
import OchiEyes
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general
        case appearance
        case shortcuts
        case capture
        case dictation

        var id: String { rawValue }

        var label: String {
            switch self {
            case .general: "General"
            case .appearance: "Appearance"
            case .shortcuts: "Shortcuts"
            case .capture: "Capture"
            case .dictation: "Dictation"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "circle.lefthalf.filled"
            case .shortcuts: "command"
            case .capture: "camera.viewfinder"
            case .dictation: "waveform"
            }
        }
    }

    enum ShortcutFamily: Int, CaseIterable, Hashable, Identifiable {
        case control = 0
        case command = 1

        var id: Int { rawValue }

        var label: String {
            switch self {
            case .control: "⌃⌥⇧4–8"
            case .command: "⌘⌥⇧4–8"
            }
        }
    }

    enum CaptureSizeOption: String, CaseIterable, Hashable, Identifiable {
        case small
        case medium
        case large

        var id: String { rawValue }

        var label: String { rawValue.capitalized }

        var preset: Preset {
            switch self {
            case .small: .small
            case .medium: .medium
            case .large: .large
            }
        }
    }

    struct ShortcutRow: Identifiable, Sendable {
        let chord: Chord
        let label: String
        let detail: String

        var id: Chord { chord }

        init(_ chord: Chord) {
            self.chord = chord
            label = chord.claim.prefix(1).uppercased() + chord.claim.dropFirst()
            detail = switch chord {
            case .panel:
                "Opens or closes the clipboard shelf from any app."
            case .pastePlain:
                "Pastes plain text — OCR text for images, path for files, URL for links."
            case .pasteFile:
                "Writes the clip to a temporary file (PNG, .txt or source) and pastes it."
            case .transcribePane:
                "Opens the dictation pill at the notch and pastes the transcript."
            }
        }

        static let all: [ShortcutRow] = Chord.allCases.map(ShortcutRow.init)
    }

    @Bindable var preferences: Preferences
    @Bindable var navigation: SettingsNavigation
    var rebindChord: (Chord, HotkeyBinding) -> Bool = { _, _ in true }
    var storageUsage: () async -> StorageUsage = { .zero }
    var wipeStorage: () async -> Void = {}
    var vaultCount: () async -> Int? = { nil }
    var eraseVault: () async -> Void = {}
    var meaning: MeaningSearch?
    var studio: CaptureStudio?

    // Capture studio preferences stored in UserDefaults.standard
    @AppStorage(CaptureKey.preset) private var capturePreset = "medium"
    @AppStorage(CaptureKey.shortcutFamily) private var captureShortcutFamily = 0
    @AppStorage(CaptureKey.folder) private var captureFolder = ""
    @AppStorage(CaptureKey.accurateOCR) private var accurateOCR = false
    @AppStorage(CaptureKey.drawGesture) private var drawGesture = true
    @AppStorage(CaptureKey.videoRecordGesture) private var videoRecordGesture = true
    @AppStorage(CaptureKey.watch) private var watchScreenshots = false
    @AppStorage(CaptureKey.replacesOriginal) private var replaceOriginals = false
    @AppStorage(CaptureKey.recordSound) private var recordSound = CaptureKey.recordSoundDefault
    @AppStorage(CaptureKey.recordMic) private var recordMic = CaptureKey.recordMicDefault
    @AppStorage(CaptureKey.recordMicDevice) private var recordMicDevice = ""

    @State private var refusals: [Chord: ChordRefusal] = [:]
    private let scanner = MenuBarScanner()
    @State private var recordingChord: Chord?
    @State private var hoveredChord: Chord?

    @State private var isTrusted = Permissions.isTrustedForPasting
    @State private var secureInputActive = Permissions.isSecureInputEnabled
    @State private var screenCaptureAllowed = CGPreflightScreenCaptureAccess()
    @State private var micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    @State private var usage: StorageUsage?
    @State private var isWipeArmed = false
    @State private var copiedSetup: AgentSetup?
    @State private var vaultItems: Int?
    @State private var isVaultEraseArmed = false
    @State private var dictationDevices: [AudioObjects.InputDevice] = []
    @State private var recordingMicDevices: [AVCaptureDevice] = []
    @State private var appearanceSurface: AppearanceSurface = .eyes
    @State private var showGlassFineControls = false
    @State private var showDictationFineControls = false

    var body: some View {
        SettingsShell {
            GlassSidebar(
                options: Tab.allCases,
                title: { $0.label },
                symbol: { $0.symbol },
                selection: $navigation.tab
            )
        } head: {
            if navigation.tab == .shortcuts {
                keyboard
            } else if navigation.tab == .appearance {
                AppearanceFocusHead(
                    preferences: preferences,
                    surface: $appearanceSurface
                )
            }
        } content: {
            VStack(alignment: .leading, spacing: Token.Metric.settingsGroupGap) {
                switch navigation.tab {
                case .general:
                    permissions
                    behavior
                    search
                    codingAgents
                    inputOverlay
                    privacyAndSecrets
                    storage
                    about
                case .appearance:
                    appearanceContent
                case .shortcuts:
                    if secureInputActive {
                        secureInputWarning
                    }
                    clipboardShortcuts
                    captureShortcuts
                case .capture:
                    captureAudio
                    captureOutput
                    captureShrinking
                case .dictation:
                    voiceDictation
                }
            }
        }
        .onAppear {
            refreshPermissions()
            refreshAudioDevices()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            refreshPermissions()
            refreshAudioDevices()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
        ) { _ in
            refreshAudioDevices()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
        ) { _ in
            refreshAudioDevices()
        }
    }

    // MARK: General

    private var allPermissionsGranted: Bool {
        isTrusted && screenCaptureAllowed && micAuthStatus == .authorized
    }

    private var permissions: some View {
        SettingsSection(title: "Permissions") {
            if allPermissionsGranted {
                SettingsRow(
                    label: "All permissions granted",
                    detail: "Accessibility, Screen recording and Microphone are active."
                ) {
                    grantedBadge
                }
            } else {
                SettingsRow(
                    label: "Accessibility",
                    detail: isTrusted
                        ? "Auto-paste, dictation, drawing gestures and input overlay are active."
                        : "Needed to paste automatically, tap ⌃⌃ to dictate, ⇧⇧ to draw or show clicks and keys."
                ) {
                    if isTrusted {
                        grantedBadge
                    } else {
                        ChipButton(title: "Open Settings", isPrimary: true) {
                            Permissions.requestPastingTrust()
                            Permissions.openAccessibilitySettings()
                        }
                    }
                }

                RowDivider()

                SettingsRow(
                    label: "Screen recording",
                    detail: screenCaptureAllowed
                        ? "Screenshots, recordings and Mac/app sound are active."
                        : "Needed for screenshots, recordings and Mac/app sound."
                ) {
                    if screenCaptureAllowed {
                        grantedBadge
                    } else {
                        ChipButton(title: "Open Settings") {
                            _ = CGRequestScreenCaptureAccess()
                            openPrivacyPane("Privacy_ScreenCapture")
                        }
                    }
                }

                RowDivider()

                SettingsRow(
                    label: "Microphone",
                    detail: micAuthStatus == .authorized
                        ? "Active for dictation and screen recordings."
                        : "Needed for voice dictation and recording with your mic."
                ) {
                    microphonePermissionControl
                }
            }
        }
    }

    private var behavior: some View {
        SettingsSection(title: "Behavior") {
            SettingsRow(
                label: "Open at login",
                detail: LoginItem.isSupported
                    ? nil
                    : "Unavailable — not running from an app bundle."
            ) {
                Toggle("", isOn: launchAtLoginBinding)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
                    .disabled(!LoginItem.isSupported)
            }

            RowDivider()

            SettingsRow(
                label: "Paste into the app you were in",
                detail: "Off places picked clips on the clipboard without pasting."
            ) {
                Toggle("", isOn: $preferences.autoPasteEnabled)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Read text in images",
                detail: "Reads copied screenshots on-device for ⌥⌘V plain paste."
            ) {
                Toggle("", isOn: $preferences.imageTextEnabled)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Pause clipboard capture",
                detail: "Skips recording copies while paused."
            ) {
                Toggle("", isOn: $preferences.isCapturePaused)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }
        }
    }

    private var search: some View {
        SettingsSection(title: "Search") {
            SettingsRow(
                label: "Search by meaning",
                detail: meaningDetail,
                problem: meaningProblem
            ) {
                HStack(spacing: Token.Metric.base) {
                    if meaningProblem != nil {
                        ChipButton(title: "Try again") { meaning?.setEnabled(true) }
                    } else if !preferences.meaningSearchEnabled, meaning?.hasDownloadedModel == true {
                        ChipButton(title: "Remove model") {
                            Task {
                                await meaning?.removeModel()
                                usage = await storageUsage()
                            }
                        }
                    }
                    Toggle("", isOn: $preferences.meaningSearchEnabled)
                        .labelsHidden()
                        .toggleStyle(NotchSwitchStyle())
                }
            }
        }
    }

    private var meaningDetail: String {
        switch meaning?.status {
        case .downloading(let fraction): "Downloading the search model, \(Int(fraction * 100))%."
        case .ready: "Finds related clips in any language. Runs on this Mac."
        default: "Finds related clips in any language. Runs on this Mac after one 112 MB download."
        }
    }

    private var meaningProblem: String? {
        if case .failed(let reason) = meaning?.status { reason } else { nil }
    }

    private var codingAgents: some View {
        SettingsSection(title: "Coding agents") {
            SettingsRow(
                label: "Let agents search your history",
                detail: "Read-only, for agents you connect. What they read goes to their AI provider. "
                    + "Vault secrets are never shared."
            ) {
                Toggle("", isOn: $preferences.cliEnabled)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            if preferences.cliEnabled {
                RowDivider()

                SettingsRow(
                    label: "Allow CLI write commands",
                    detail: "Permits nclip push, paste, rm and star over the local socket. Off keeps access strictly read-only."
                ) {
                    Toggle("", isOn: $preferences.cliWriteEnabled)
                        .labelsHidden()
                        .toggleStyle(NotchSwitchStyle())
                }

                RowDivider()

                SettingsRow(
                    label: "Connect an agent",
                    detail: "Copy the command and run it once in Terminal."
                ) {
                    HStack(spacing: Token.Metric.base) {
                        ForEach(AgentSetup.allCases, id: \.self) { agent in
                            ChipButton(title: copiedSetup == agent ? "Copied" : agent.label) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(agent.command, forType: .string)
                                copiedSetup = agent
                            }
                        }
                    }
                }
            }
        }
    }

    private var inputOverlay: some View {
        SettingsSection(title: "Input Overlay") {
            SettingsRow(
                label: "Show on screen",
                detail: preferences.inputOverlay.mode.detail,
                problem: preferences.inputOverlay.mode != .off && !isTrusted
                    ? "Grant Accessibility permission above to show clicks and key presses."
                    : nil
            ) {
                GlassSegmented(
                    options: InputOverlayMode.allCases,
                    title: { $0.label },
                    selection: $preferences.inputOverlay.mode
                )
            }

            if preferences.inputOverlay.mode != .off {
                RowDivider()

                SettingsRow(
                    label: "Keyboard presses",
                    detail: "Shows keys, shortcuts and modifier taps like ⌃⌃ on screen."
                ) {
                    Toggle("", isOn: $preferences.inputOverlay.showsKeys)
                        .labelsHidden()
                        .toggleStyle(NotchSwitchStyle())
                }

                if preferences.inputOverlay.showsKeys {
                    RowDivider()

                    HStack(alignment: .center, spacing: Token.Metric.settingsSectionGap) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Key overlay position")
                                .font(Token.Typo.control)
                                .foregroundStyle(Token.Palette.boneWhite)
                            Text("\(preferences.inputOverlay.position.label) of the active display.")
                                .font(Token.Typo.detail)
                                .foregroundStyle(Token.Palette.fogLow)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: Token.Metric.settingsSectionGap)

                        InputOverlayPositionPicker(selection: $preferences.inputOverlay.position)
                    }
                    .padding(.vertical, Token.Metric.base)
                }

                RowDivider()

                SettingsRow(
                    label: "Mouse clicks",
                    detail: "Draws a ring at each click (amber for right-click, double ring for double-click)."
                ) {
                    Toggle("", isOn: $preferences.inputOverlay.showsClicks)
                        .labelsHidden()
                        .toggleStyle(NotchSwitchStyle())
                }
            }
        }
    }

    private var privacyAndSecrets: some View {
        SettingsSection(title: "Privacy & Secrets") {
            SettingsRow(
                label: "Ignored apps",
                detail: "Password managers are already skipped."
            ) {
                ChipButton(title: "Add App…", action: addIgnoredApp)
            }

            if !preferences.ignoredApps.isEmpty {
                VStack(spacing: 0) {
                    ForEach(preferences.ignoredApps) { app in
                        IgnoredAppRow(app: app) { remove(app) }
                    }
                }
                .padding(.top, Token.Metric.base)
            }

            RowDivider()

            SettingsRow(
                label: "Forget secrets after",
                detail: vaultExpiryDetail
            ) {
                HStack(spacing: Token.Metric.base + 2) {
                    Text(vaultExpiryValue)
                        .font(Token.Typo.meta)
                        .foregroundStyle(Token.Palette.boneWhite)
                        .frame(minWidth: 32, alignment: .trailing)
                    Stepper(
                        "",
                        value: $preferences.vaultExpiryHours,
                        in: Preferences.vaultExpiryRange,
                        step: 1
                    )
                    .labelsHidden()
                }
            }

            RowDivider()

            SettingsRow(
                label: "Require Touch ID to reveal",
                detail: "Unblurring a secret card asks for Touch ID. Pasting never prompts."
            ) {
                Toggle("", isOn: $preferences.requiresAuthToReveal)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Erase secrets vault",
                detail: isVaultEraseArmed
                    ? "Cannot be undone. Deletes all Keychain secrets and their cards."
                    : vaultCountSummary
            ) {
                if isVaultEraseArmed {
                    HStack(spacing: Token.Metric.base) {
                        ChipButton(title: "Cancel") { isVaultEraseArmed = false }
                        ChipButton(title: "Erase", isDestructive: true) {
                            isVaultEraseArmed = false
                            Task {
                                await eraseVault()
                                vaultItems = await vaultCount()
                            }
                        }
                    }
                } else {
                    ChipButton(title: "Erase…", isDestructive: true) { isVaultEraseArmed = true }
                }
            }
        }
        .task { vaultItems = await vaultCount() }
    }

    private var storage: some View {
        SettingsSection(title: "Storage") {
            SettingsRow(
                label: "Image storage",
                detail: "Oldest images go first. Favorites stay. Everything else is kept."
            ) {
                HStack(spacing: Token.Metric.base + 2) {
                    Text("\(preferences.imageStorageGB) GB")
                        .font(Token.Typo.meta)
                        .foregroundStyle(Token.Palette.boneWhite)
                        .frame(minWidth: 42, alignment: .trailing)
                    Stepper(
                        "",
                        value: $preferences.imageStorageGB,
                        in: Preferences.imageStorageRange
                    )
                    .labelsHidden()
                }
            }

            RowDivider()

            SettingsRow(label: "Space used", detail: usageBreakdown) {
                Text(usage.map { StorageUsage.formatted($0.total) } ?? "—")
                    .font(Token.Typo.meta)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .monospacedDigit()
            }

            RowDivider()

            SettingsRow(
                label: "Erase clipboard history",
                detail: isWipeArmed
                    ? "Cannot be undone. Favorites go too. Saved captures and vault secrets stay."
                    : "Deletes every clip and stored image, including favorites."
            ) {
                if isWipeArmed {
                    HStack(spacing: Token.Metric.base) {
                        ChipButton(title: "Cancel") { isWipeArmed = false }
                        ChipButton(title: "Erase", isDestructive: true) {
                            isWipeArmed = false
                            Task {
                                await wipeStorage()
                                usage = await storageUsage()
                            }
                        }
                    }
                } else {
                    ChipButton(title: "Erase…", isDestructive: true) { isWipeArmed = true }
                }
            }
        }
        .task { usage = await storageUsage() }
    }

    private var about: some View {
        SettingsSection(title: "About") {
            SettingsRow(
                label: "Version",
                detail: AppVersion.displayString == nil
                    ? "Running the binary directly, so there is no bundle version."
                    : nil
            ) {
                Text(AppVersion.displayString ?? "Unbundled build")
                    .font(Token.Typo.control)
                    .foregroundStyle(
                        AppVersion.displayString == nil
                            ? Token.Palette.fogLow
                            : Token.Palette.boneWhite
                    )
                    .textSelection(.enabled)
            }
        }
    }

    // MARK: Appearance

    private var appearanceContent: some View {
        VStack(alignment: .leading, spacing: Token.Metric.base * 3) {
            switch appearanceSurface {
            case .eyes:
                appearanceEyes
            case .shelf:
                appearanceShelf
            case .glass:
                appearanceGlass
            case .dictation:
                appearanceDictationIndicator
            }

            Text(appearanceSurface.hint)
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.fogLow)
                .padding(.horizontal, Token.Metric.settingsGroupInset)
        }
    }

    private var appearanceEyes: some View {
        SettingsSection(title: "Notch Eyes") {
            SettingsRow(
                label: "Show notch eyes",
                detail: "Draws the animated face beside the notch when the shelf is closed."
            ) {
                Toggle("", isOn: $preferences.eyes.isEnabled)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Placement",
                detail: "Single wing beside the cutout, or split one eye per side."
            ) {
                GlassSegmented(
                    options: WingSide.allCases,
                    title: { $0.label },
                    selection: $preferences.eyes.wingSide
                )
            }
            .disabled(!preferences.eyes.isEnabled)

            RowDivider()

            SettingsSlider(
                label: "Eye size",
                detail: "Height of the eyes inside the notch band.",
                value: $preferences.eyes.eyeSize,
                range: EyesAppearance.eyeSizeRange,
                format: "%.2f",
                step: 0.02
            )
            .disabled(!preferences.eyes.isEnabled)

            RowDivider()

            SettingsRow(
                label: "Follow pointer",
                detail: "Eyes track the cursor across your displays."
            ) {
                Toggle("", isOn: $preferences.eyes.followsPointer)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }
            .disabled(!preferences.eyes.isEnabled)

            RowDivider()

            SettingsRow(
                label: "Sleep when idle",
                detail: "Closes and dims the eyes when the Mac sits quiet."
            ) {
                Toggle("", isOn: $preferences.eyes.sleepEnabled)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }
            .disabled(!preferences.eyes.isEnabled)
        }
    }

    private var appearanceShelf: some View {
        SettingsSection(title: "Shelf & Cards") {
            SettingsSlider(
                label: "Card size",
                detail: "Scales clip cards and the expanded shelf height.",
                value: $preferences.shelf.cardScale,
                range: ShelfSettings.cardScaleRange,
                format: "%.2f",
                step: 0.02
            )

            RowDivider()

            SettingsRow(
                label: "Frame style",
                detail: "Print places the app badge on a bright mat under each card."
            ) {
                GlassSegmented(
                    options: ShelfSettings.FrameStyle.allCases,
                    title: { $0.label },
                    selection: $preferences.shelf.frameStyle
                )
            }

            RowDivider()

            SettingsRow(
                label: "Image fit",
                detail: "How screenshots and copied images fill their card."
            ) {
                GlassSegmented(
                    options: ShelfSettings.ImageFit.allCases,
                    title: { $0.label },
                    selection: $preferences.shelf.imageFit
                )
            }

            RowDivider()

            SettingsRow(
                label: "Code theme",
                detail: "Syntax highlight palette for detected code clips."
            ) {
                GlassSegmented(
                    options: ShelfSettings.CodeTheme.allCases,
                    title: { $0.label },
                    selection: $preferences.shelf.codeTheme
                )
            }
        }
    }

    private var appearanceGlass: some View {
        SettingsSection(title: "Shell Glass") {
            SettingsRow(
                label: "Material",
                detail: "Liquid Glass translucency behind the clipboard shelf."
            ) {
                GlassSegmented(
                    options: GlassSettings.Material.allCases,
                    title: { $0.label },
                    selection: $preferences.glass.material
                )
            }

            RowDivider()

            SettingsRow(
                label: "Tint",
                detail: "Subtle color wash applied over the glass material."
            ) {
                GlassSegmented(
                    options: GlassSettings.Tint.allCases,
                    title: { $0.label },
                    selection: $preferences.glass.tint
                )
            }
            .disabled(preferences.glass.material == .off)

            RowDivider()

            fineControlsToggle(isExpanded: $showGlassFineControls)

            if showGlassFineControls {
                RowDivider()

                SettingsSlider(
                    label: "Corner radius",
                    detail: "Roundness of the expanded clipboard shelf.",
                    value: $preferences.glass.cornerRadius,
                    range: GlassSettings.radiusRange,
                    format: "%.0f pt",
                    step: 1
                )

                RowDivider()

                SettingsSlider(
                    label: "Rim highlight",
                    detail: "Brightness of the glass edge stroke.",
                    value: $preferences.glass.rimStrength,
                    range: GlassSettings.rimRange,
                    format: "%.2f",
                    step: 0.02
                )
                .disabled(preferences.glass.material == .off)
            }
        }
    }

    private var appearanceDictationIndicator: some View {
        SettingsSection(title: "Dictation Indicator") {
            SettingsRow(
                label: "Style",
                detail: "Visual shown at the notch while recording speech."
            ) {
                GlassSegmented(
                    options: VizIndicator.allCases,
                    title: { $0.title },
                    selection: $preferences.viz.indicator
                )
            }

            RowDivider()

            VizPaletteChooser(selection: $preferences.viz.palette)

            RowDivider()

            fineControlsToggle(isExpanded: $showDictationFineControls)

            if showDictationFineControls {
                RowDivider()

                SettingsSlider(
                    label: "Wave height",
                    detail: "Vertical travel of the dictation visualizer.",
                    value: $preferences.viz.height,
                    range: VizSettings.heightRange,
                    format: "%.0f pt",
                    step: 2
                )
            }
        }
    }

    private func fineControlsToggle(isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(Motion.hoverOverlay) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: Token.Metric.base * 1.5) {
                Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Token.Palette.amberPin)
                    .frame(width: 12)
                Text("Fine controls")
                    .font(Token.Typo.control)
                    .foregroundStyle(Token.Palette.ashMid)
                Spacer()
            }
            .padding(.vertical, Token.Metric.base)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Shortcuts

    private var keyboard: some View {
        KeyboardMapView(lit: KeyboardLayout.lit(by: preferences[keyPath: litChord.keyPath]))
            .frame(maxWidth: .infinity, alignment: .center)
            .animation(Motion.hoverOverlay, value: litChord)
    }

    private var litChord: Chord {
        recordingChord ?? hoveredChord ?? .panel
    }

    private var secureInputWarning: some View {
        SettingsSection(title: "Shortcut Status") {
            SettingsRow(
                label: "Secure Keyboard Entry is active",
                detail: "Another app (such as a password field or Terminal) has Secure Input enabled.",
                problem: "macOS blocks global shortcuts and double-tap gestures until that app releases Secure Input."
            ) {
                ChipButton(title: "Recheck") {
                    refreshPermissions()
                }
            }
        }
    }

    private var clipboardShortcuts: some View {
        SettingsSection(title: "Clipboard & Dictation") {
            ForEach(Array(ShortcutRow.all.enumerated()), id: \.element.id) { index, row in
                if index > 0 { RowDivider() }
                shortcutRow(row)
            }
            RowDivider()
            SettingsRow(
                label: "Dictate with the microphone",
                detail: "Tap ⌃ twice to start or stop and paste the transcript."
            ) {
                shortcutBadge("⌃⌃")
            }
        }
    }

    @ViewBuilder private var captureShortcuts: some View {
        if let studio {
            CaptureShortcutSection(
                studio: studio,
                captureShortcutFamily: $captureShortcutFamily,
                drawGesture: $drawGesture,
                videoRecordGesture: $videoRecordGesture
            )
        } else {
            SettingsSection(title: "Capture & Drawing") {
                SettingsRow(
                    label: "Capture shortcut keys",
                    detail: "Switch between ⌃⌥⇧4–8 and ⌘⌥⇧4–8."
                ) {
                    GlassSegmented(
                        options: ShortcutFamily.allCases,
                        title: { $0.label },
                        selection: Binding(
                            get: { ShortcutFamily(rawValue: captureShortcutFamily) ?? .control },
                            set: { captureShortcutFamily = $0.rawValue }
                        )
                    )
                }

                RowDivider()

                SettingsRow(
                    label: "Double-tap ⌃⇧ to record video",
                    detail: "Tap Control + Shift twice to pick an area (or click for full screen), or to stop."
                ) {
                    Toggle("", isOn: $videoRecordGesture)
                        .labelsHidden()
                        .toggleStyle(NotchSwitchStyle())
                }

                RowDivider()

                SettingsRow(
                    label: "Double-tap Shift to draw on screen",
                    detail: "Tap ⇧ twice to draw over any window. Press Esc to close."
                ) {
                    Toggle("", isOn: $drawGesture)
                        .labelsHidden()
                        .toggleStyle(NotchSwitchStyle())
                }
            }
        }
    }

    // MARK: Capture

    private var captureAudio: some View {
        SettingsSection(title: "Recording Audio") {
            SettingsRow(
                label: "Record Mac or app sound",
                detail: "Captures game or app audio in region and full-screen recordings."
            ) {
                Toggle("", isOn: $recordSound)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Record microphone",
                detail: "Adds your voice to Mac/app sound in the saved MP4."
            ) {
                Toggle("", isOn: $recordMic)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            if recordMic {
                RowDivider()

                SettingsRow(
                    label: "Input device",
                    detail: micAuthStatus == .authorized
                        ? "Microphone used for screen recordings."
                        : "Allow Microphone access to pick a device."
                ) {
                    if micAuthStatus == .authorized {
                        Picker("", selection: $recordMicDevice) {
                            Text("System default").tag("")
                            if !recordMicDevice.isEmpty,
                                !recordingMicDevices.contains(where: { $0.uniqueID == recordMicDevice })
                            {
                                Text("Saved device (disconnected)").tag(recordMicDevice)
                            }
                            ForEach(recordingMicDevices, id: \.uniqueID) { device in
                                Text(device.localizedName).tag(device.uniqueID)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 190)
                    } else {
                        microphonePermissionControl
                    }
                }
            }
        }
    }

    private var captureOutput: some View {
        let selectedOption = CaptureSizeOption(rawValue: capturePreset) ?? .medium
        let selectedPreset = selectedOption.preset
        return SettingsSection(title: "Output") {
            SettingsRow(
                label: "Output size",
                detail: "\(selectedPreset.maxLongSide) px max · \(selectedPreset.fps) fps"
            ) {
                GlassSegmented(
                    options: CaptureSizeOption.allCases,
                    title: { $0.label },
                    selection: captureSizeBinding
                )
            }

            RowDivider()

            SettingsRow(
                label: "Save captures to",
                detail: captureFolder.isEmpty
                    ? "Recordings: \(abbreviatedPath(Folders.recordings.path)) · Screenshots: \(abbreviatedPath(Folders.output.path))"
                    : abbreviatedPath(Folders.output.path)
            ) {
                HStack(spacing: Token.Metric.base) {
                    if !captureFolder.isEmpty {
                        ChipButton(title: "Reset") { captureFolder = "" }
                    }
                    ChipButton(
                        title: captureFolder.isEmpty
                            ? "Choose…"
                            : (captureFolder as NSString).lastPathComponent
                    ) {
                        chooseCaptureFolder()
                    }
                }
            }

            RowDivider()

            SettingsRow(
                label: "Accurate text recognition",
                detail: "Slower OCR for Copy Text; better on small or noisy fonts."
            ) {
                Toggle("", isOn: $accurateOCR)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }
        }
    }

    private var captureShrinking: some View {
        SettingsSection(title: "Shrinking") {
            SettingsRow(
                label: "Watch \(Folders.apple.lastPathComponent) for macOS captures",
                detail: "Shrinks new macOS screenshots automatically and moves originals to Trash."
            ) {
                Toggle("", isOn: watchScreenshotsBinding)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Replace originals from Finder",
                detail: "Replaces the file instead of saving a copy when using Finder Quick Actions."
            ) {
                Toggle("", isOn: $replaceOriginals)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            if Shrink.findFFmpeg() == nil {
                RowDivider()

                SettingsRow(
                    label: "Video shrinking",
                    detail: "Install ffmpeg to shrink videos (images shrink natively)."
                ) {
                    Text(verbatim: "brew install ffmpeg")
                        .font(Token.Typo.meta)
                        .foregroundStyle(Token.Palette.ashMid)
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: Dictation

    private var voiceDictation: some View {
        SettingsSection(title: "Voice Dictation") {
            SettingsRow(
                label: "Input device",
                detail: "Microphone used when tapping ⌃⌃ or the transcribe shortcut."
            ) {
                Picker("", selection: $preferences.transcribeInputDeviceUID) {
                    Text("System default").tag("")
                    if !preferences.transcribeInputDeviceUID.isEmpty,
                        !dictationDevices.contains(where: { $0.uid == preferences.transcribeInputDeviceUID })
                    {
                        Text("Saved device (disconnected)").tag(preferences.transcribeInputDeviceUID)
                    }
                    ForEach(dictationDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }

            RowDivider()

            SettingsRow(
                label: "Speech model",
                detail: "English streaming uses Parakeet Unified + Silero VAD; switch to Multilingual for 25 languages."
            ) {
                Picker("", selection: $preferences.speechModel) {
                    ForEach(SpeechModelChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }

            RowDivider()

            SettingsRow(
                label: "Clean filler words",
                detail: "Strips spoken fillers like \"um\" / \"uh\" and immediate word stutters."
            ) {
                Toggle("", isOn: $preferences.cleanFillerWords)
                    .accessibilityLabel("Clean filler words")
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Show live transcript",
                detail: "Previews speech while speaking (~565 MB download on first use)."
            ) {
                Toggle("", isOn: $preferences.viz.showsLiveTranscript)
                    .accessibilityLabel("Show live transcript")
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "On-device models",
                detail: "Downloaded once on first dictation. Speech never leaves this Mac."
            ) {
                EmptyView()
            }
        }
    }

    // MARK: Shared views & bindings

    private var grantedBadge: some View {
        Label("Granted", systemImage: "checkmark")
            .font(Token.Typo.control)
            .foregroundStyle(Token.Palette.success)
    }

    @ViewBuilder private var microphonePermissionControl: some View {
        switch micAuthStatus {
        case .authorized:
            grantedBadge
        case .notDetermined:
            ChipButton(title: "Allow") {
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                    refreshPermissions()
                    refreshAudioDevices()
                }
            }
        default:
            ChipButton(title: "Open Settings") {
                openPrivacyPane("Privacy_Microphone")
            }
        }
    }

    private func shortcutBadge(_ text: String) -> some View {
        Text(text)
            .font(Token.Typo.control)
            .foregroundStyle(Token.Palette.fogLow)
            .frame(
                minWidth: Token.Metric.hotkeyFieldWidth,
                minHeight: Token.Metric.settingsRowHeight
            )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { preferences.launchAtLogin },
            set: { preferences.launchAtLogin = LoginItem.setEnabled($0) }
        )
    }

    private var captureSizeBinding: Binding<CaptureSizeOption> {
        Binding(
            get: { CaptureSizeOption(rawValue: capturePreset) ?? .medium },
            set: { capturePreset = $0.rawValue }
        )
    }

    private var watchScreenshotsBinding: Binding<Bool> {
        Binding(
            get: { watchScreenshots },
            set: { enabled in
                if let studio {
                    watchScreenshots = studio.setWatchFolderEnabled(enabled)
                } else {
                    watchScreenshots = enabled
                }
            }
        )
    }

    private var vaultExpiryValue: String {
        preferences.vaultExpiryHours == 0 ? "Never" : "\(preferences.vaultExpiryHours)h"
    }

    private var vaultExpiryDetail: String {
        let hours = preferences.vaultExpiryHours
        if hours == 0 {
            return "Detected keys and tokens stay in Keychain until you delete them."
        }
        let unit = hours == 1 ? "hour" : "hours"
        return "Detected keys and tokens expire \(hours) \(unit) after being copied."
    }

    private var vaultCountSummary: String {
        guard let vaultItems else { return "Deletes every stored Keychain secret and its card." }
        let unit = vaultItems == 1 ? "secret" : "secrets"
        return "\(vaultItems) \(unit) currently held in Keychain."
    }

    private var usageBreakdown: String {
        guard let usage else { return "Clips and images on this Mac." }
        return "Images \(StorageUsage.formatted(usage.blobs)) · "
            + "Thumbs \(StorageUsage.formatted(usage.thumbnails)) · "
            + "DB \(StorageUsage.formatted(usage.database)) · "
            + "Captures \(StorageUsage.formatted(usage.capture))"
            + (usage.search > 0 ? " · Search \(StorageUsage.formatted(usage.search))" : "")
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    // MARK: Actions

    private func refreshPermissions() {
        isTrusted = Permissions.isTrustedForPasting
        secureInputActive = Permissions.isSecureInputEnabled
        screenCaptureAllowed = CGPreflightScreenCaptureAccess()
        micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    private func refreshAudioDevices() {
        dictationDevices = AudioObjects.inputDevices()
        if micAuthStatus == .authorized {
            recordingMicDevices = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external],
                mediaType: .audio,
                position: .unspecified
            ).devices
        } else {
            recordingMicDevices = []
        }
    }

    private func openPrivacyPane(_ pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func chooseCaptureFolder() {
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.canCreateDirectories = true
        if dialog.runModal() == .OK, let url = dialog.url {
            captureFolder = url.path
        }
    }

    private func shortcutRow(_ row: ShortcutRow) -> some View {
        let chord = row.chord
        let binding = preferences[keyPath: chord.keyPath]
        return SettingsRow(
            label: row.label,
            detail: row.detail,
            problem: refusals[chord]?.message
        ) {
            HStack(spacing: Token.Metric.base) {
                if binding != chord.fallback {
                    ChipButton(title: "Reset") { _ = commit(chord.fallback, to: chord) }
                }
                HotkeyRecorder(
                    binding: binding,
                    fallback: chord.fallback,
                    commit: { commit($0, to: chord) },
                    hasProblem: refusals[chord] != nil,
                    onRecordingChange: { setRecording($0, for: chord) }
                )
            }
        }
        .onHover { hoveredChord = $0 ? chord : (hoveredChord == chord ? nil : hoveredChord) }
    }

    private func setRecording(_ isRecording: Bool, for chord: Chord) {
        if isRecording {
            recordingChord = chord
        } else if recordingChord == chord {
            recordingChord = nil
        }
    }

    private func commit(_ binding: HotkeyBinding, to chord: Chord) -> Bool {
        guard let conflict = ChordConflict.resolve(
            binding,
            for: chord,
            in: ChordMap(preferences),
            captureClaim: { studio?.claim(ofKeyCode: $0.keyCode, modifiers: $0.modifiers) },
            systemName: SystemHotkeys.name(matching:),
            claim: { rebindChord(chord, $0) }
        ) else {
            refusals[chord] = nil
            preferences[keyPath: chord.keyPath] = binding
            return true
        }
        let refusal = ChordRefusal(binding: binding, conflict: conflict)
        refusals[chord] = refusal
        if case .unclaimable = conflict { name(refusal, on: chord) }
        return false
    }

    private func name(_ refusal: ChordRefusal, on chord: Chord) {
        Task { @MainActor in
            let match = await scanner.appHolding(refusal.binding)
            guard refusals[chord] == refusal else { return }
            refusals[chord] = refusal.naming(match?.appName)
        }
    }

    private func addIgnoredApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Ignore"
        panel.message = "Clips copied from these apps are never recorded."
        guard panel.runModal() == .OK else { return }
        preferences.ignoredApps = IgnoredApp.normalized(
            preferences.ignoredApps + panel.urls.compactMap(IgnoredApp.init(appAt:))
        )
    }

    private func remove(_ app: IgnoredApp) {
        preferences.ignoredApps = preferences.ignoredApps.filter { $0.id != app.id }
    }
}

private struct InputOverlayPositionPicker: View {
    @Binding var selection: InputOverlayPosition
    @State private var hovered: InputOverlayPosition?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Token.Palette.slateSink)
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Token.Palette.hairlineHover, lineWidth: 1)

            // Hardware notch cue at top center
            VStack {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 3,
                    bottomTrailingRadius: 3,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Token.Palette.hairlineHover)
                .frame(width: 22, height: 5)
                Spacer()
            }

            VStack {
                HStack {
                    slot(.topLeft)
                    Spacer()
                    slot(.topRight)
                }
                Spacer()
                HStack {
                    slot(.bottomLeft)
                    Spacer()
                    slot(.bottomCenter)
                    Spacer()
                    slot(.bottomRight)
                }
            }
            .padding(7)
        }
        .frame(width: 108, height: 64)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Key overlay position")
    }

    private func slot(_ position: InputOverlayPosition) -> some View {
        let isSelected = selection == position
        let isHovered = hovered == position
        return Button {
            withAnimation(Motion.hoverOverlay) { selection = position }
        } label: {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(
                    isSelected
                        ? Token.Palette.amberPin
                        : isHovered
                            ? Token.Palette.boneWhite.opacity(0.45)
                            : Token.Palette.hairlineHover
                )
                .frame(width: 22, height: 9)
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(position.label)
        .accessibilityLabel(position.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) {
                hovered = hovering ? position : (hovered == position ? nil : hovered)
            }
        }
    }
}

private struct CaptureShortcutSection: View {
    @ObservedObject var studio: CaptureStudio
    @Binding var captureShortcutFamily: Int
    @Binding var drawGesture: Bool
    @Binding var videoRecordGesture: Bool

    var body: some View {
        SettingsSection(title: "Capture & Drawing") {
            SettingsRow(
                label: "Capture shortcut keys",
                detail: studio.shortcutSummary(forFamily: captureShortcutFamily),
                problem: studio.shortcutConflict.isEmpty ? nil : studio.shortcutConflict
            ) {
                GlassSegmented(
                    options: SettingsView.ShortcutFamily.allCases,
                    title: { $0.label },
                    selection: Binding(
                        get: { SettingsView.ShortcutFamily(rawValue: captureShortcutFamily) ?? .control },
                        set: { _ = studio.setShortcutFamily($0.rawValue) }
                    )
                )
            }

            RowDivider()

            SettingsRow(
                label: "Double-tap ⌃⇧ to record video",
                detail: "Tap Control + Shift twice to pick an area (or click for full screen), or to stop."
            ) {
                Toggle("", isOn: $videoRecordGesture)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }

            RowDivider()

            SettingsRow(
                label: "Double-tap Shift to draw on screen",
                detail: "Tap ⇧ twice to draw over any window. Press Esc to close."
            ) {
                Toggle("", isOn: $drawGesture)
                    .labelsHidden()
                    .toggleStyle(NotchSwitchStyle())
            }
        }
    }
}

private struct IgnoredAppRow: View {
    let app: IgnoredApp
    let remove: () -> Void

    var body: some View {
        HStack(spacing: Token.Metric.base + 2) {
            icon
                .frame(width: Token.Metric.appIconSize, height: Token.Metric.appIconSize)

            VStack(alignment: .leading, spacing: 0) {
                Text(app.name)
                    .font(Token.Typo.control)
                    .foregroundStyle(Token.Palette.boneWhite)
                Text(app.bundleID)
                    .font(Token.Typo.detail)
                    .foregroundStyle(Token.Palette.fogLow)
            }
            .lineLimit(1)

            Spacer(minLength: Token.Metric.base)

            IconButton(
                symbol: "xmark",
                help: "Stop ignoring \(app.name)",
                tint: Token.Palette.error,
                action: remove
            )
        }
        .frame(minHeight: Token.Metric.settingsRowHeight)
    }

    @ViewBuilder private var icon: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "questionmark.app.dashed")
                .font(.system(size: Token.Metric.sourceIconSize))
                .foregroundStyle(Token.Palette.fogLow)
        }
    }
}

extension IgnoredApp {
    init?(appAt url: URL) {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        // Not `FileManager.displayName`: it honours "show all filename extensions" and would append `.app`.
        let declared = ["CFBundleDisplayName", "CFBundleName"]
            .compactMap { bundle.object(forInfoDictionaryKey: $0) as? String }
            .first { !$0.isEmpty }
        let fallback = url.deletingPathExtension().lastPathComponent
        self.init(bundleID: id, name: declared ?? fallback)
    }
}
