import AppKit
import Observation
import SwiftUI

@MainActor
final class VizStripWindowController {
    @MainActor
    @Observable
    final class Model {
        var tape = VizTape()
        var env: Float = 0
        var settings: VizSettings
        var content: VizStripContent = .audio
        var asksCancel = false
        var seam: CGFloat = 0
        var corner: CGFloat = Token.Metric.notchRadius
        private(set) var caption = ""
        var captionHeight: CGFloat { caption.isEmpty ? 0 : 24 }

        func updateCaption(for state: TranscribeSession.State) {
            guard settings.showsLiveTranscript, !asksCancel, content == .audio,
                  case .recording(let live) = state else {
                caption = ""
                return
            }
            caption = live
        }

        init(settings: VizSettings) { self.settings = settings }

        func step(dt: TimeInterval, level: Float) {
            let raw = min(1, pow(min(1, level * Float(settings.gain)), 0.55))
            // Attack and release are per second, not per frame, so a 120 Hz display is not twitchier than a 60 Hz one.
            let frames = Float(max(0, min(dt, 0.1)) * 60)
            let attack = 1 - pow(1 - 0.34 as Float, frames)
            let release = 1 - pow(1 - 0.09 as Float, frames)
            env += (raw - env) * (raw > env ? attack : release)
            tape.push(env: env, dt: dt, options: VizTape.Options(speed: VizStrip.tapeSpeed(settings)))
        }

        func reset() {
            tape.clear()
            env = 0
        }
    }

    let model: Model

    private struct ScreenEntry {
        let displayID: CGDirectDisplayID
        let geometry: NotchGeometry
        let screen: NSScreen
    }

    private let session: TranscribeSession
    private var settings: VizSettings
    private let clock: FrameClock
    private var entries: [ScreenEntry] = []
    private var panels: [CGDirectDisplayID: KeyPanel] = [:]
    private var yieldsToPanel = false
    private var yieldingPanelDisplayID: CGDirectDisplayID?
    private var showsMessage = false
    private var messageBeat: Task<Void, Never>?
    private var meter: MicMeter?
    var onVisibilityChanged: (() -> Void)?
    private var reportedVisibility = false
    var videoFrames: [CGDirectDisplayID: CGRect] = [:] {
        didSet { if videoFrames != oldValue && isVisible { apply() } }
    }

    init(
        session: TranscribeSession,
        settings: VizSettings,
        clock: FrameClock = FrameClock()
    ) {
        self.session = session
        self.settings = settings
        self.clock = clock
        self.model = Model(settings: settings)
        clock.onStep = { [weak self] dt in self?.step(dt) ?? .park(until: 1) }
        observeSession()
    }

    var ownsRun: Bool {
        settings.isEnabled && session.state != .idle
    }

    var isVisible: Bool {
        entries.contains { isVisible(on: $0.displayID) }
    }

    private func isVisible(on displayID: CGDirectDisplayID) -> Bool {
        guard ownsRun, content != nil else { return false }
        if yieldsToPanel, yieldingPanelDisplayID == nil || yieldingPanelDisplayID == displayID {
            return false
        }
        return true
    }

    private var content: VizStripContent? {
        switch session.state {
        case .recording: session.isWaitingForMic ? .message("Starting microphone…") : .audio
        case .transcribing: .working
        case .downloading(let what, let fraction): .progress(what, fraction)
        case .failed(let message): showsMessage ? .message(message) : nil
        case .idle: nil
        }
    }

    // MARK: Entry points

    func update(settings: VizSettings) {
        self.settings = settings
        model.settings = settings
        if session.isRecording && settings.isEnabled { attachMeter() }
        apply()
    }

    func panelExpanded(_ expanded: Bool, on displayID: CGDirectDisplayID? = nil) {
        yieldsToPanel = expanded
        yieldingPanelDisplayID = expanded ? displayID : nil
        apply()
    }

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

    // MARK: Geometry

    func stripFrame(_ geometry: NotchGeometry, screen: NSScreen) -> CGRect {
        let size = VizStrip.size(settings: settings, stripWidth: geometry.stripWidth)
        let width = min(size.width, screen.frame.width)
        let height = geometry.recordingInset + size.height + model.captionHeight
        let x = geometry.notchRect.midX - width / 2
        let frame = CGRect(
            x: max(screen.frame.minX, min(x, screen.frame.maxX - width)),
            y: screen.frame.maxY - height,
            width: width,
            height: height
        )
        return Self.avoidingVideo(frame, video: videoFrames[screen.displayID], screen: screen.frame)
    }

    static func avoidingVideo(_ frame: CGRect, video: CGRect?, screen: CGRect) -> CGRect {
        guard let video, video.intersects(frame) else { return frame }
        // Keep both recording indicators at the edge, including the camera clearance on a laptop.
        let right = video.maxX + 4
        let left = video.minX - frame.width - 4
        if right + frame.width <= screen.maxX { return CGRect(origin: CGPoint(x: right, y: frame.minY), size: frame.size) }
        if left >= screen.minX { return CGRect(origin: CGPoint(x: left, y: frame.minY), size: frame.size) }
        return frame.offsetBy(dx: 0, dy: video.minY - frame.maxY)
    }

    // MARK: Frames

    private func step(_ dt: TimeInterval) -> FrameActivity {
        guard isVisible, session.isRecording, content == .audio else { return .park(until: 1) }
        model.step(dt: dt, level: meter?.level ?? 0)
        return .running
    }

    // MARK: Window

    private func apply() {
        if let content { model.content = content }
        model.asksCancel = session.isAskingCancel && session.isRecording
        model.updateCaption(for: session.state)

        let liveIDs = Set(entries.map(\.displayID))
        for (id, panel) in panels where !liveIDs.contains(id) {
            panel.orderOut(nil)
            panels.removeValue(forKey: id)
        }

        var clockHost: NSView?
        for entry in entries {
            if isVisible(on: entry.displayID) {
                let panel = show(entry)
                if clockHost == nil { clockHost = panel.contentView }
            } else {
                panels[entry.displayID]?.orderOutFading()
            }
        }

        if let clockHost {
            clock.attach(to: clockHost)
            if session.isRecording && content == .audio {
                clock.start()
            } else {
                clock.stop()
            }
        } else {
            clock.attach(to: nil)
            clock.stop()
            if !ownsRun || content == nil { resetSession() }
        }

        let visibleNow = clockHost != nil
        if reportedVisibility != visibleNow {
            reportedVisibility = visibleNow
            onVisibilityChanged?()
        }
    }

    private func startMessageBeat() {
        guard !showsMessage else { return }
        showsMessage = true
        messageBeat?.cancel()
        messageBeat = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.4))
            guard let self, !Task.isCancelled else { return }
            self.showsMessage = false
            self.apply()
        }
    }

    private func resetSession() {
        model.reset()
        meter = nil
    }

    private func show(_ entry: ScreenEntry) -> KeyPanel {
        let frame = stripFrame(entry.geometry, screen: entry.screen)
        let seam = entry.geometry.recordingInset
        let corner = VizStrip.corner(settings: settings, metrics: entry.geometry.metrics)
        model.seam = seam
        model.corner = corner
        let panel: KeyPanel
        if let existing = panels[entry.displayID] {
            if existing.frame != frame { existing.setFrame(frame, display: true) }
            (existing.contentView as? NSHostingView<VizStripView>)?.rootView = VizStripView(
                model: model,
                seam: seam,
                corner: corner
            )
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
            created.ignoresMouseEvents = true
            let hosting = NSHostingView(rootView: VizStripView(model: model, seam: seam, corner: corner))
            hosting.frame = CGRect(origin: .zero, size: frame.size)
            created.contentView = hosting
            panels[entry.displayID] = created
            panel = created
        }
        panel.orderFrontFading()
        return panel
    }

    // MARK: Session

    private func observeSession() {
        withObservationTracking {
            _ = session.state
            _ = session.isAskingCancel
            _ = session.isWaitingForMic
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.sessionChanged()
                self?.observeSession()
            }
        }
    }

    private func attachMeter() {
        guard let live = session.meter, meter !== live else { return }
        meter = live
        model.reset()
    }

    private func sessionChanged() {
        switch session.state {
        case .failed where ownsRun:
            startMessageBeat()
        case .recording:
            messageBeat?.cancel()
            showsMessage = false
            attachMeter()
        default:
            break
        }
        apply()
    }
}

struct VizStripView: View {
    let model: VizStripWindowController.Model
    var seam: CGFloat? = nil
    var corner: CGFloat? = nil

    private var effectiveSeam: CGFloat { seam ?? model.seam }
    private var effectiveCorner: CGFloat { corner ?? model.corner }

    var body: some View {
        let palette = model.settings.indicator == .waveform ? model.settings.palette.palette : VizPalette.notch
        VStack(spacing: 0) {
            VizStrip(
                tape: model.tape,
                env: model.env,
                settings: model.settings,
                content: model.content,
                seam: effectiveSeam,
                corner: effectiveCorner
            )
            if !model.caption.isEmpty {
                LiveCaption(text: model.caption)
                    .font(Token.Typo.bodyStrong)
                    .foregroundStyle(palette.ink(.ink))
                    .padding(.horizontal, max(12, effectiveCorner))
                    .frame(maxWidth: .infinity)
                    .frame(height: model.captionHeight, alignment: .top)
            }
        }
        .background(palette.ink(.ground))
        .overlay { if model.asksCancel { cancelAsk } }
        .clipShape(
            UnevenRoundedRectangle(
                bottomLeadingRadius: effectiveCorner,
                bottomTrailingRadius: effectiveCorner,
                style: .continuous
            )
        )
        .allowsHitTesting(false)
    }

    private var cancelAsk: some View {
        let palette = model.settings.palette.palette
        return HStack(spacing: Token.Metric.base) {
            Text("Discard recording?")
                .foregroundStyle(palette.ink(.hot, 1))
            Text(verbatim: "⏎ discard · esc keep")
                .foregroundStyle(palette.ink(.dim, 0.95))
        }
        .font(.system(size: 9, weight: .semibold, design: .rounded))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, effectiveCorner)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, effectiveSeam)
        .background { palette.ink(.ground, 0.86).padding(.top, effectiveSeam) }
    }
}

/// Prefer complete words. An unbroken phrase can still truncate at the leading edge.
private struct LiveCaption: View {
    let text: String

    var body: some View {
        let words = text.split(whereSeparator: \.isWhitespace).suffix(12)
        ViewThatFits(in: .horizontal) {
            ForEach(words.indices, id: \.self) { start in
                Text(verbatim: words[start...].joined(separator: " "))
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(verbatim: text).truncationMode(.head)
        }
        .lineLimit(1)
    }
}
