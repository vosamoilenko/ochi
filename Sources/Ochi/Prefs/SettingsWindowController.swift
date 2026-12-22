import AppKit
import CaptureStudio
import SwiftUI

@MainActor
@Observable
final class SettingsNavigation {
    var tab: SettingsView.Tab = DebugOptions.initialSettingsTab
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let preferences: Preferences
    private let rebindChord: (Chord, HotkeyBinding) -> Bool
    private let storageUsage: () async -> StorageUsage
    private let wipeStorage: () async -> Void
    private let vaultCount: () async -> Int?
    private let eraseVault: () async -> Void
    private let studio: CaptureStudio?
    private let meaning: MeaningSearch?
    private let navigation = SettingsNavigation()

    private var settings: NSWindow?
    private var welcome: NSWindow?

    init(
        preferences: Preferences,
        rebindChord: @escaping (Chord, HotkeyBinding) -> Bool = { _, _ in true },
        storageUsage: @escaping () async -> StorageUsage = { .zero },
        wipeStorage: @escaping () async -> Void = {},
        vaultCount: @escaping () async -> Int? = { nil },
        eraseVault: @escaping () async -> Void = {},
        meaning: MeaningSearch? = nil,
        studio: CaptureStudio? = nil
    ) {
        self.studio = studio
        self.meaning = meaning
        self.storageUsage = storageUsage
        self.wipeStorage = wipeStorage
        self.vaultCount = vaultCount
        self.eraseVault = eraseVault
        self.preferences = preferences
        self.rebindChord = rebindChord
        super.init()
    }

    // MARK: Settings

    func showSettings(tab: SettingsView.Tab? = nil) {
        if let tab { navigation.tab = tab }
        if settings == nil {
            settings = makeWindow(
                title: "Settings",
                autosaveName: "SettingsWindow",
                content: SettingsView(
                    preferences: preferences,
                    navigation: navigation,
                    rebindChord: rebindChord,
                    storageUsage: storageUsage,
                    wipeStorage: wipeStorage,
                    vaultCount: vaultCount,
                    eraseVault: eraseVault,
                    meaning: meaning,
                    studio: studio
                )
            )
        }
        present(settings)
    }

    // MARK: Welcome

    func showWelcomeIfNeeded() {
        guard !preferences.hasSeenWelcome else { return }
        showWelcome()
    }

    func showWelcome() {
        if welcome == nil {
            let window = makeWindow(
                title: "Welcome",
                autosaveName: nil,
                content: WelcomeView(
                    openAccessibility: {
                        Permissions.requestPastingTrust()
                        Permissions.openAccessibilitySettings()
                    },
                    dismiss: { [weak self] in self?.dismissWelcome() }
                )
            )
            window.backgroundColor = .black
            window.delegate = self
            welcome = window
        }
        present(welcome)
    }

    private func dismissWelcome() {
        welcome?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as AnyObject? === welcome else { return }
        preferences.hasSeenWelcome = true
        welcome = nil
    }

    // MARK: Shared

    private func makeWindow(
        title: String,
        autosaveName: String?,
        content: some View
    ) -> NSWindow {
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)
        // Without this the window is ordered front on the Space it was last on, invisible from a fullscreen app.
        window.collectionBehavior = [.moveToActiveSpace]
        window.backgroundColor = NSColor(Token.Palette.slateSink)
        // Reused across openings; without this the second `showSettings()` touches a deallocated window.
        window.isReleasedWhenClosed = false

        if let autosaveName {
            window.setFrameAutosaveName(autosaveName)
        }
        window.setContentSize(hosting.view.fittingSize)
        if window.frame.origin == .zero {
            window.center()
        }
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        // `.accessory` apps are not frontmost by default; without this the window appears behind the current app.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
