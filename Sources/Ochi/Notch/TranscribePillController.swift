import AppKit
import SwiftUI
import Observation

@MainActor
final class TranscribePillController {
    private struct ScreenEntry {
        let displayID: CGDirectDisplayID
        let geometry: NotchGeometry
        let screen: NSScreen
    }

    private let session: TranscribeSession
    private let preferences: Preferences
    private var entries: [ScreenEntry] = []
    private var panels: [CGDirectDisplayID: KeyPanel] = [:]
    private var lastRootProps: [CGDirectDisplayID: (seam: CGFloat, showsDone: Bool)] = [:]

    private var isLatched = false
    private var isAutoShown = false
    private var yieldsToPanel = false
    private var yieldingPanelDisplayID: CGDirectDisplayID?
    private var showsDone = false
    private var doneFlash: Task<Void, Never>?
    var onVisibilityChanged: ((Bool) -> Void)?
    private var reportedVisibility: Bool?

    var stripOwnsRun: (() -> Bool)?

    private var steppedAside = false

    init(session: TranscribeSession, preferences: Preferences = .shared) {
        self.session = session
        self.preferences = preferences
        observeSession()
    }

    var isVisible: Bool {
        if entries.isEmpty {
            return (isLatched || isAutoShown) && !yieldsToPanel
        }
        return entries.contains { isVisible(on: $0.displayID) }
    }

    private func isVisible(on displayID: CGDirectDisplayID) -> Bool {
        guard isLatched || isAutoShown else { return false }
        if yieldsToPanel, yieldingPanelDisplayID == nil || yieldingPanelDisplayID == displayID {
            return false
        }
        return true
    }

    // MARK: Chords

    func toggle() {
        steppedAside = false
        if isLatched || isAutoShown {
            dismiss()
        } else {
            isLatched = true
            apply()
        }
    }

    func toggleRecording() {
        steppedAside = false
        if !isLatched, !isAutoShown, stripOwnsRun?() != true {
            isLatched = true
        }
        session.toggleRecording()
        apply()
    }

    func dismiss() {
        steppedAside = false
        stepAside()
        session.paneClosed()
    }

    private func stepAside() {
        isLatched = false
        isAutoShown = false
        doneFlash?.cancel()
        showsDone = false
        apply()
    }

    // MARK: The main panel

    func panelExpanded(_ expanded: Bool, on displayID: CGDirectDisplayID? = nil) {
        yieldsToPanel = expanded
        yieldingPanelDisplayID = expanded ? displayID : nil
        apply()
    }

    // MARK: Geometry

    func reframe(for screens: [(geometry: NotchGeometry, screen: NSScreen)]) {
        entries = screens.map {
            ScreenEntry(displayID: $0.screen.displayID, geometry: $0.geometry, screen: $0.screen)
        }
        apply()
    }

    func reframe(for geometry: NotchGeometry?, screen: NSScreen?) {
        if let geometry, let screen {
            reframe(for: [(geometry: geometry, screen: screen)])
        } else {
            reframe(for: [])
        }
    }

    private func pillFrame(_ geometry: NotchGeometry, screen: NSScreen) -> CGRect {
        let width = min(
            Token.Metric.pillWidth,
            screen.frame.width - Token.Metric.panelScreenInset
        )
        let height = Token.Metric.pillHeight(
            seam: preferences.glass.seamHeight(measured: geometry.recordingInset)
        )
        return CGRect(
            x: geometry.notchRect.midX - width / 2,
            y: screen.frame.maxY - height,
            width: width,
            height: height
        )
    }

    // MARK: Window

    private func apply() {
        let liveIDs = Set(entries.map(\.displayID))
        for (id, panel) in panels where !liveIDs.contains(id) {
            panel.orderOut(nil)
            panels.removeValue(forKey: id)
            lastRootProps.removeValue(forKey: id)
        }

        var anyShown = false
        for entry in entries {
            if isVisible(on: entry.displayID) {
                show(entry)
                anyShown = true
            } else {
                panels[entry.displayID]?.orderOutFading()
            }
        }
        if reportedVisibility != anyShown {
            reportedVisibility = anyShown
            if anyShown {
                Task(priority: .utility) { await SpeechModels.shared.prewarm() }
            }
            onVisibilityChanged?(anyShown)
        }
    }

    private func show(_ entry: ScreenEntry) {
        let frame = pillFrame(entry.geometry, screen: entry.screen)
        let id = entry.displayID
        let panel: KeyPanel
        if let existing = panels[id] {
            if existing.frame != frame { existing.setFrame(frame, display: true) }
            let last = lastRootProps[id]
            if last?.seam != entry.geometry.recordingInset || last?.showsDone != showsDone {
                (existing.contentView as? NSHostingView<TranscribePill>)?.rootView =
                    rootView(for: entry.geometry)
                lastRootProps[id] = (entry.geometry.recordingInset, showsDone)
            }
            panel = existing
        } else {
            let created = KeyPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = NotchWindowLevel.audio.value
            created.collectionBehavior = [
                .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle
            ]
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = false
            created.hidesOnDeactivate = false
            created.becomesKeyOnlyIfNeeded = true
            created.isMovable = false
            let hosting = NSHostingView(rootView: rootView(for: entry.geometry))
            hosting.frame = CGRect(origin: .zero, size: created.frame.size)
            created.contentView = hosting
            lastRootProps[id] = (entry.geometry.recordingInset, showsDone)
            panels[id] = created
            panel = created
        }
        panel.orderFrontFading()
    }

    private func rootView(for geometry: NotchGeometry) -> TranscribePill {
        TranscribePill(
            session: session,
            preferences: preferences,
            measuredSeamHeight: geometry.recordingInset,
            showsDone: showsDone,
            onClose: { [weak self] in self?.dismiss() }
        )
    }

    // MARK: Session

    private func observeSession() {
        withObservationTracking {
            _ = session.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.sessionChanged()
                self?.observeSession()
            }
        }
    }

    private var lastState: TranscribeSession.State = .idle

    enum Reaction: Equatable {
        case show
        case stepAside
        case flash
        case nothing
    }

    static func reaction(
        from previous: TranscribeSession.State,
        to next: TranscribeSession.State,
        steppedAside: Bool,
        stripOwnsRun: Bool = false
    ) -> Reaction {
        switch (previous, next) {
        case (.recording, .recording):
            stripOwnsRun ? (steppedAside ? .nothing : .stepAside) : (steppedAside ? .show : .nothing)
        case (.downloading, .downloading):
            stripOwnsRun ? .nothing : (steppedAside ? .show : .nothing)
        case (_, .recording) where stripOwnsRun: .stepAside
        case (_, .transcribing) where stripOwnsRun: .nothing
        case (_, .downloading) where stripOwnsRun: .nothing
        case (_, .failed) where stripOwnsRun: .nothing
        case (.recording, .transcribing): .stepAside
        case (.recording, .idle): stripOwnsRun ? .nothing : .stepAside
        case (.transcribing, .idle): steppedAside ? .nothing : .flash
        case (_, .idle): .nothing
        case (_, .transcribing): steppedAside ? .nothing : .show
        case (_, .recording), (_, .downloading), (_, .failed): .show
        }
    }

    private func sessionChanged() {
        let reaction = Self.reaction(
            from: lastState,
            to: session.state,
            steppedAside: steppedAside,
            stripOwnsRun: stripOwnsRun?() ?? false
        )
        defer { lastState = session.state }
        switch reaction {
        case .stepAside:
            steppedAside = true
            stepAside()
        case .flash:
            flashDone()
        case .show:
            steppedAside = false
            doneFlash?.cancel()
            showsDone = false
            if !isLatched { isAutoShown = true }
            apply()
        case .nothing:
            if case .idle = session.state { steppedAside = false }
            apply()
        }
    }

    private func flashDone() {
        showsDone = true
        apply()
        doneFlash?.cancel()
        doneFlash = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, !Task.isCancelled else { return }
            self.showsDone = false
            self.isAutoShown = false
            self.apply()
        }
    }
}
