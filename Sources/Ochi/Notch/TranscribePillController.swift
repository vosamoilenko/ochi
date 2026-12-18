import AppKit
import SwiftUI
import Observation

@MainActor
final class TranscribePillController {
    private let session: TranscribeSession
    private let preferences: Preferences
    private var panel: KeyPanel?
    private var geometry: NotchGeometry?
    private var screen: NSScreen?

    private var isLatched = false
    private var isAutoShown = false
    private var yieldsToPanel = false
    private var showsDone = false
    private var doneFlash: Task<Void, Never>?
    private var lastRootSeamHeight: CGFloat?
    private var lastRootShowsDone: Bool?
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
        (isLatched || isAutoShown) && !yieldsToPanel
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

    func panelExpanded(_ expanded: Bool) {
        yieldsToPanel = expanded
        apply()
    }

    // MARK: Geometry

    func reframe(for geometry: NotchGeometry?, screen: NSScreen?) {
        self.geometry = geometry
        self.screen = geometry == nil ? nil : screen
        apply()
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
        let shown = isVisible && geometry != nil && screen != nil
        if shown {
            show()
        } else {
            panel?.orderOutFading()
        }
        if reportedVisibility != shown {
            reportedVisibility = shown
            onVisibilityChanged?(shown)
        }
    }

    private func show() {
        guard let geometry, let screen else { return }
        let frame = pillFrame(geometry, screen: screen)
        if let panel {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if lastRootSeamHeight != geometry.recordingInset || lastRootShowsDone != showsDone {
                (panel.contentView as? NSHostingView<TranscribePill>)?.rootView =
                    rootView(for: geometry)
                lastRootSeamHeight = geometry.recordingInset
                lastRootShowsDone = showsDone
            }
        } else {
            let panel = KeyPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = NotchWindowLevel.audio.value
            panel.collectionBehavior = [
                .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle
            ]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isMovable = false
            let hosting = NSHostingView(rootView: rootView(for: geometry))
            hosting.frame = CGRect(origin: .zero, size: panel.frame.size)
            panel.contentView = hosting
            lastRootSeamHeight = geometry.recordingInset
            lastRootShowsDone = showsDone
            self.panel = panel
        }
        panel?.orderFrontFading()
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
