import AppKit
import CaptureCore
import OchiEyes
import SwiftUI
import Observation

@MainActor
final class NotchWindowController {
    private let model: AppModel
    private let preferences: Preferences
    private let hover = HoverMonitor()
    private lazy var slots: [Chord: HotkeySlot] = Dictionary(
        uniqueKeysWithValues: Chord.allCases.map { chord in
            (chord, HotkeySlot(chord) { [weak self] in
                guard let self else { return }
                switch chord {
                case .panel: self.toggle()
                case .pastePlain: self.model.pastePlainFront()
                case .pasteFile: self.model.pasteFileFront()
                case .transcribePane: self.pill?.toggle()
                }
            })
        }
    )
    private var pill: TranscribePillController?
    private var viz: VizStripWindowController?
    private let eyes: OchiEyesHost
    private var pillVisible = false
    private let hoverKeys = HoverKeyTap()
    private let gestures = ModifierGestureTap()

    private var isPointerInPanel = false
    private let keyboard = KeyboardOwner()
    private var panel: KeyPanel?
    private var panelOrderOutTask: Task<Void, Never>?
    private var geometry: NotchGeometry?
    private var framedHeight: CGFloat?
    private var currentScreen: NSScreen?
    private var isKey = false
    private var isRunning = false
    private var screenObserver: NSObjectProtocol?
    private var hotkeyObservers: [NSObjectProtocol] = []
    private var hotkeyWakeTask: Task<Void, Never>?
    var recordingControlsFrames: () -> [CGDirectDisplayID: CGRect] = { [:] }
    var passesEscape: () -> Bool = { false }
    var onDrawGesture: () -> Void = {}
    var onVideoRecordGesture: () -> Void = {}
    var onHotkeysWake: ((_ forceReregister: Bool) -> Void)?

    init(model: AppModel, preferences: Preferences = .shared) {
        self.model = model
        self.preferences = preferences
        self.eyes = OchiEyesHost(appearance: preferences.eyes)
    }

    // MARK: Lifecycle

    func start() {
        isRunning = true
        // Before the first `rebuildForScreen`, which hands the pill its geometry.
        if let session = model.transcribe {
            pill = TranscribePillController(session: session, preferences: preferences)
            pill?.onVisibilityChanged = { [weak self] visible in
                guard let self else { return }
                self.pillVisible = visible
                self.publishSurface()
            }
            pill?.stripOwnsRun = { [weak self] in self?.preferences.viz.isEnabled ?? false }
            viz = VizStripWindowController(session: session, settings: preferences.viz)
            viz?.onVisibilityChanged = { [weak self] in self?.publishSurface() }
        }
        rebuildNotchSurfaces()
        rebuildShelfForScreen(NSScreen.underPointer)
        observePresentation()
        observeShelfHeight()
        observeNotchMetrics()
        observeEyesSettings()
        observeVizSettings()
        observeTranscribeState()
        publishSurface()
        observeRecordingKeys()
        model.onStateSettled = { [weak self] in
            guard let self, self.framedHeight != self.panelHeight else { return }
            self.reframePanelHeight()
        }

        hover.onMove = { [weak self] location in
            self?.pointerMoved(to: location)
        }
        hover.onClickOutside = { [weak self] location in
            self?.clickedAway(at: location)
        }
        hover.start()

        hoverKeys.onKeyDown = { [weak self] stroke in
            self?.handleHoverKey(stroke) ?? false
        }

        installChords()
        installHotkeyRecoveryObservers()
        gestures.onRecord = { [weak self] in self?.pill?.toggleRecording() }
        gestures.onDraw = { [weak self] in self?.onDrawGesture() }
        gestures.onVideoRecord = { [weak self] in self?.onVideoRecordGesture() }
        observeGestureMute()
        eyes.start(installPointerMonitors: false)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuildNotchSurfaces()
                self?.rebuildShelfForScreen(NSScreen.underPointer)
            }
        }
    }

    func stop() {
        isRunning = false
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        hotkeyWakeTask?.cancel()
        hotkeyWakeTask = nil
        panelOrderOutTask?.cancel()
        panelOrderOutTask = nil
        removeHotkeyRecoveryObservers()
        model.onStateSettled = nil
        hover.stop()
        hoverKeys.stop()
        gestures.stop()
        eyes.stop()
        for slot in slots.values { slot.unregister() }
        pill?.reframe(for: [])
        viz?.reframe(for: [])
        panel?.orderOut(nil)
        panel = nil
        eyes.updateSurface(OchiEyes.SurfaceState(panel: false, pill: false, recording: .idle))
    }

    func toggle() {
        if !model.state.isExpanded { PerfProbe.shared.beginEach("panel.toFirstFrame") }
        model.send(.hotkey)
    }

    @discardableResult
    func rebind(_ chord: Chord, _ binding: HotkeyBinding) -> Bool {
        slots[chord]?.rebind(binding) ?? false
    }

    private func installChords() {
        var taken: [HotkeyBinding] = []
        for chord in Chord.installOrder {
            guard let slot = slots[chord] else { continue }
            switch Chord.install(
                saved: preferences[keyPath: chord.keyPath],
                fallback: chord.fallback,
                taken: taken,
                claim: { slot.rebind($0) }
            ) {
            case let .claimed(binding):
                taken.append(binding)
            case let .fellBack(binding):
                NSLog("NotchWindowController: saved \(chord) hotkey unavailable — falling back to the default")
                preferences[keyPath: chord.keyPath] = binding
                taken.append(binding)
            case .unavailable:
                NSLog("NotchWindowController: no chord available for the \(chord) hotkey")
            }
        }
    }

    private func installHotkeyRecoveryObservers() {
        guard hotkeyObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in wakeNames {
            hotkeyObservers.append(
                ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.recoverHotkeysAfterWake() }
                }
            )
        }
        hotkeyObservers.append(
            ws.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.recoverUnclaimedHotkeys() }
            }
        )
    }

    private func removeHotkeyRecoveryObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        for observer in hotkeyObservers {
            ws.removeObserver(observer)
        }
        hotkeyObservers.removeAll()
    }

    private func recoverHotkeysAfterWake() {
        guard isRunning else { return }
        recoverChords(forceReregister: true)
        hotkeyWakeTask?.cancel()
        hotkeyWakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.recoverUnclaimedHotkeys()
        }
    }

    private func recoverUnclaimedHotkeys() {
        guard isRunning else { return }
        if slots.values.contains(where: { !$0.isRegistered }) {
            recoverChords(forceReregister: false)
        } else {
            onHotkeysWake?(false)
        }
    }

    private func recoverChords(forceReregister: Bool) {
        for chord in Chord.installOrder {
            _ = slots[chord]?.recover(forceReregister: forceReregister)
        }
        onHotkeysWake?(forceReregister)
    }

    // MARK: Window

    private func reframePanelHeight() {
        guard let screen = currentScreen else { return }
        let targetHeight = panelHeight
        let geometry = NotchGeometry.resolve(
            for: screen,
            panelHeight: targetHeight,
            metrics: preferences.notch
        )
        guard framedHeight != targetHeight || panel?.frame != geometry.panelFrame else { return }
        self.geometry = geometry
        self.framedHeight = targetHeight
        panel?.setFrame(geometry.panelFrame, display: true)
    }

    private func rebuildNotchSurfaces() {
        let resolved: [(geometry: NotchGeometry, screen: NSScreen)] = NSScreen.screens.map { screen in
            (NotchGeometry.resolve(for: screen, panelHeight: panelHeight, metrics: preferences.notch), screen)
        }
        pill?.reframe(for: resolved)
        viz?.reframe(for: resolved)
    }

    private func rebuildShelfForScreen(_ screen: NSScreen?) {
        guard let screen else { return }
        let geometry = NotchGeometry.resolve(
            for: screen,
            panelHeight: panelHeight,
            metrics: preferences.notch
        )
        self.geometry = geometry
        self.framedHeight = panelHeight
        self.currentScreen = screen

        if let panel {
            panel.setFrame(geometry.panelFrame, display: model.state.isExpanded)
            (panel.contentView as? NSHostingView<NotchRootView>)?.rootView = rootView(for: geometry)
            return
        }
        guard model.state.isExpanded else { return }
        installPanel(for: geometry)
    }

    private func installPanel(for geometry: NotchGeometry) {
        guard panel == nil else { return }
        let panel = KeyPanel(
            contentRect: geometry.panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.onKeyDown = { [weak self] event in
            self?.handle(event) ?? false
        }
        panel.onKeyEquivalent = { [weak self] event in
            self?.forwardEditingChord(event) ?? false
        }
        panel.onBecomeKey = { [weak self] in
            MainActor.assumeIsolated {
                self?.keyboard.panelKeyChanged(true)
            }
        }
        panel.onResignKey = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Reported before the early return below: a claimant left believing it holds the keyboard would never be handed it again.
                self.keyboard.panelKeyChanged(false)
                guard self.isKey, !self.model.isClipMenuOpen else { return }
                self.isKey = false
                self.model.send(.resignedKey)
            }
        }
        panel.isFloatingPanel = true
        panel.level = NotchWindowLevel.clip.value
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        panel.ignoresMouseEvents = true

        let hosting = NSHostingView(rootView: rootView(for: geometry))
        hosting.frame = CGRect(origin: .zero, size: geometry.panelFrame.size)
        panel.contentView = hosting

        self.panel = panel
        if model.state.isExpanded {
            panel.orderFrontRegardless()
        }
        applyMouseHandling()
    }

    private func rootView(for geometry: NotchGeometry) -> NotchRootView {
        NotchRootView(
            model: model,
            preferences: preferences,
            keyboard: keyboard,
            measuredSeamHeight: geometry.seamHeight,
            measuredNotchWidth: geometry.notchBandWidth,
            hasHardwareNotch: geometry.isHardware
        )
    }

    private func applyMouseHandling() {
        panel?.ignoresMouseEvents = !model.state.acceptsMouse
    }

    private func observePresentation() {
        withObservationTracking {
            _ = model.state.presentation
            _ = model.state.keyboardEnabled
            _ = model.state.holdsKeyWindow
            _ = model.state.isSearching
            _ = model.state.isEditing
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                let expanded = self.model.state.isExpanded
                if expanded, self.panel == nil, let geometry = self.geometry {
                    self.installPanel(for: geometry)
                }
                self.applyMouseHandling()
                self.applyKeyState()
                self.applyHoverKeys()
                let panelDisplayID = expanded ? self.currentScreen?.displayID : nil
                self.applyPanelVisibility(expanded: expanded)
                self.pill?.panelExpanded(expanded, on: panelDisplayID)
                self.viz?.panelExpanded(expanded, on: panelDisplayID)
                self.publishSurface()
                self.observePresentation()
            }
        }
    }

    private func applyPanelVisibility(expanded: Bool) {
        panelOrderOutTask?.cancel()
        panelOrderOutTask = nil
        if expanded {
            panel?.orderFrontRegardless()
        } else {
            panelOrderOutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                guard let self, !Task.isCancelled, !self.model.state.isExpanded else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    /// Never on while the panel is key: `KeyPanel.sendEvent` already sees every keystroke, so `⌫` would be handled twice.
    private func applyHoverKeys() {
        let forPanel = model.state.isExpanded && !wantsKeyWindow
        let forRecording = !model.state.isExpanded && model.transcribe?.isRecording == true
        hoverKeys.setEnabled(forPanel || forRecording)
    }

    private func observeRecordingKeys() {
        guard let session = model.transcribe else { return }
        withObservationTracking {
            _ = session.state
            _ = session.isAskingCancel
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.applyHoverKeys()
                self.observeRecordingKeys()
            }
        }
    }

    private var wantsKeyWindow: Bool {
        model.state.holdsKeyWindow || model.state.isSearching || model.state.isEditing
    }

    private var panelHeight: CGFloat {
        preferences.expandedHeight(showingBottomPane: model.bottomPane != nil)
    }

    private func observeShelfHeight() {
        withObservationTracking {
            _ = panelHeight
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.reframePanelHeight()
                self.observeShelfHeight()
            }
        }
    }

    private func observeNotchMetrics() {
        withObservationTracking {
            _ = preferences.notch
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.rebuildNotchSurfaces()
                self.rebuildShelfForScreen(self.currentScreen)
                self.observeNotchMetrics()
            }
        }
    }

    private func observeEyesSettings() {
        withObservationTracking {
            _ = preferences.eyes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.eyes.updateAppearance(self.preferences.eyes)
                self.observeEyesSettings()
            }
        }
    }

    private func observeGestureMute() {
        withObservationTracking {
            if preferences.areGesturesMuted { gestures.stop() } else { gestures.start() }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.observeGestureMute()
            }
        }
    }

    private func observeVizSettings() {
        withObservationTracking {
            _ = preferences.viz
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.viz?.update(settings: self.preferences.viz)
                self.observeVizSettings()
            }
        }
    }

    private func observeTranscribeState() {
        guard let session = model.transcribe else { return }
        withObservationTracking {
            _ = session.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.publishSurface()
                self.observeTranscribeState()
            }
        }
    }

    func recordingControlsChanged() {
        guard isRunning else { return }
        viz?.videoFrames = recordingControlsFrames()
        publishSurface()
    }

    private func publishSurface() {
        let expanded = model.state.isExpanded
        let next = SurfaceState(
            panel: expanded,
            pill: pillVisible || viz?.isVisible == true || !recordingControlsFrames().isEmpty,
            session: model.transcribe?.state
        )
        let eyesRecording: OchiEyes.SurfaceState.Recording = switch next.recording {
        case .idle: .idle
        case .recording: .recording
        case .transcribing: .transcribing
        }
        eyes.updateSurface(OchiEyes.SurfaceState(
            panel: next.panel,
            panelDisplayID: expanded ? currentScreen?.displayID : nil,
            pill: next.pill,
            recording: eyesRecording
        ))
    }

    // MARK: Key

    private func applyKeyState() {
        guard let panel else { return }
        let wantsKey = wantsKeyWindow

        if wantsKey, !isKey {
            isKey = true
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else if !wantsKey, isKey {
            // Cleared first so the `resignKey` callback does not read this as the user switching away and collapse the panel again.
            isKey = false
            model.restoreFocusToPasteTarget()
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard model.state.keyboardEnabled || model.state.isEditing else { return false }
        let stroke = KeyStroke(event)
        if model.annotationCanvas != nil, stroke.modifiers == [.command], stroke.characters == "\\" {
            model.toggleAnnotationChrome()
            return true
        }
        if model.annotationCanvas?.isEnteringText == true { return false }
        guard let command = command(for: stroke) else { return false }
        return perform(command)
    }

    private func forwardEditingChord(_ event: NSEvent) -> Bool {
        guard model.state.keyboardEnabled || model.state.isEditing else { return false }
        guard case .forwardToEditor = command(for: KeyStroke(event)) else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let selector = EditingChord.selector(
            for: event.charactersIgnoringModifiers, flags: flags
        ) else { return false }
        return NSApp.sendAction(selector, to: nil, from: self)
    }

    private func command(for stroke: KeyStroke) -> KeyCommand? {
        keyCommand(
            for: stroke,
            isSearching: model.state.isSearching,
            isConfirmingDelete: model.isConfirmingDelete,
            isEditing: model.state.isEditing,
            isAnnotating: model.annotationCanvas.map { !$0.isEnteringText } ?? false
        )
    }

    private func perform(_ command: KeyCommand) -> Bool {
        switch command {
        case .action(.beginEditing): model.beginEditing()
        case .action(.saveEdit): model.saveEdit()
        case .action(let action): model.send(action)
        case .copySelected: model.copySelected()
        case .favoriteSelected: model.toggleFavoriteSelected()
        case .toggleFavoritesFilter: model.toggleFavoritesFilter()
        case .toggleImagesFilter: model.toggleImagesFilter()
        case .mergeSelected(let keeping): model.mergeSelected(keepingSources: keeping)
        case .revealSelected: model.revealSelected()
        case .deleteSelected: model.deleteSelected()
        case .confirmDelete: model.confirmPendingDelete()
        case .cancelDelete: model.cancelPendingDelete()
        case .cycleVariant(let move): model.cycleVariantSelected(move)
        case .undo: model.undo()
        case .forwardToSearchField: return false
        case .forwardToEditor: return false
        case .saveAndExitEditing:
            if model.annotationClipID != nil { model.saveAnnotation() } else { model.saveEdit() }
        case .annotationKey(let stroke):
            if model.handleAnnotationKey(stroke) { return true }
            guard stroke.keyCode == KeyCode.escape else { return false }
            model.send(.escape)
        }
        return true
    }

    private func handleHoverKey(_ stroke: KeyStroke) -> Bool {
        if stroke.keyCode == KeyCode.escape, stroke.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
           passesEscape() {
            return false
        }
        if !model.state.isExpanded, let session = model.transcribe, session.isRecording {
            if let command = recordingKeyCommand(
                for: stroke,
                isRecording: true,
                isAskingCancel: session.isAskingCancel
            ) {
                switch command {
                case .askCancel: session.askCancel()
                case .keepRecording: session.keepRecording()
                case .cancelRecording: session.cancelRecording()
                }
                return true
            }
            if session.isAskingCancel {
                // Any other key means the user went back to working in their app; disarm the cancel prompt
                // so a later Return does not discard the dictation.
                session.keepRecording()
            }
        }
        guard model.state.isExpanded, !wantsKeyWindow else { return false }
        guard !model.state.isPinned || isPointerInPanel else { return false }
        let command = command(for: stroke)
        switch command {
        case .none, .forwardToSearchField, .forwardToEditor:
            break
        case .deleteSelected:
            model.deleteFromPointer()
        case .some(let command):
            _ = perform(command)
        }
        return panelClaimsFromTap(stroke, mappedTo: command)
    }

    private func clickedAway(at location: CGPoint) {
        guard model.state.isExpanded, !model.isClipMenuOpen else { return }
        guard clickIsOutsidePanel(
            location,
            exitRect: geometry?.exitRect,
            panelFrame: panel?.frame
        ) else { return }
        // Do not depend on `resignKey`: a hotkey-opened non-activating panel can stay key while the click is delivered globally.
        hover.cancelPending()
        isPointerInPanel = false
        model.send(.resignedKey)
    }

    // MARK: Pointer

    private func pointerMoved(to location: CGPoint) {
        PerfProbe.shared.count("pointer.moved")
        if !model.state.isExpanded { PerfProbe.shared.count("pointer.collapsed") }
        eyes.handlePointerMove(to: location)

        if !model.state.isExpanded,
           let screen = PerfProbe.shared.measure("pointer.screenLookup", {
               screenContaining(location)
           }),
           screen !== currentScreen {
            rebuildShelfForScreen(screen)
        }

        guard let geometry else { return }
        pointerMovedTail(location, geometry)
    }

    private func screenContaining(_ location: CGPoint) -> NSScreen? {
        if let currentScreen, currentScreen.frame.contains(location) { return currentScreen }
        return NSScreen.screens.first(where: { $0.frame.contains(location) })
    }

    private func pointerMovedTail(_ location: CGPoint, _ geometry: NotchGeometry) {
        if model.state.isExpanded {
            isPointerInPanel = geometry.exitRect.contains(location)
            if model.isClipMenuOpen {
                hover.cancelPending()
            } else if !geometry.exitRect.contains(location) {
                hover.scheduleClose { [weak self] in
                    self?.model.send(.pointerLeftPanel)
                }
            } else {
                hover.cancelPending()
            }
        } else if geometry.hoverRect.contains(location), pill?.isVisible != true,
                  !isPointInRecordingControls(location) {
            hover.scheduleOpen { [weak self] in
                guard let self, !self.isPointInRecordingControls(NSEvent.mouseLocation) else { return }
                self.model.send(.pointerEnteredNotch)
            }
        } else {
            hover.cancelPending()
        }
    }

    private func isPointInRecordingControls(_ location: CGPoint) -> Bool {
        recordingControlsFrames().values.contains { $0.contains(location) }
    }
}

func clickIsOutsidePanel(
    _ location: CGPoint,
    exitRect: CGRect?,
    panelFrame: CGRect?
) -> Bool {
    if exitRect?.contains(location) == true { return false }
    if panelFrame?.contains(location) == true { return false }
    return true
}
