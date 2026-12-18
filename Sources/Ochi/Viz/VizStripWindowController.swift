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

    private let session: TranscribeSession
    private var settings: VizSettings
    private let clock: FrameClock
    private var panel: KeyPanel?
    private var geometry: NotchGeometry?
    private var screen: NSScreen?
    private var yieldsToPanel = false
    private var showsMessage = false
    private var messageBeat: Task<Void, Never>?
    private var meter: MicMeter?
    var onVisibilityChanged: (() -> Void)?
    private var reportedVisibility = false
    var videoFrame: CGRect? {
        didSet { if videoFrame != oldValue && isVisible { show() } }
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
        ownsRun && content != nil && !yieldsToPanel && geometry != nil && screen != nil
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

    func panelExpanded(_ expanded: Bool) {
        yieldsToPanel = expanded
        apply()
    }

    func reframe(for geometry: NotchGeometry?, screen: NSScreen?) {
        self.geometry = geometry
        self.screen = geometry == nil ? nil : screen
        apply()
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
        return Self.avoidingVideo(frame, video: videoFrame, screen: screen.frame)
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
        if isVisible {
            show()
        } else {
            hide()
        }
        if reportedVisibility != isVisible {
            reportedVisibility = isVisible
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

    private func hide() {
        panel?.orderOutFading()
        clock.stop()
        if !ownsRun || content == nil { resetSession() }
    }

    private func resetSession() {
        model.reset()
        meter = nil
    }

    private func show() {
        guard let geometry, let screen else { return }
        let frame = stripFrame(geometry, screen: screen)
        model.seam = geometry.recordingInset
        model.corner = VizStrip.corner(settings: settings, metrics: geometry.metrics)
        if panel == nil {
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
            panel.ignoresMouseEvents = true
            let hosting = NSHostingView(rootView: VizStripView(model: model))
            hosting.frame = CGRect(origin: .zero, size: frame.size)
            panel.contentView = hosting
            self.panel = panel
            // A `CADisplayLink` comes from a view, so the clock only gets a real one once there is a window.
            clock.attach(to: hosting)
        }
        if let panel {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            panel.orderFrontFading()
        }
        if session.isRecording && content == .audio {
            clock.start()
        } else {
            clock.stop()
        }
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

    var body: some View {
        let palette = model.settings.indicator == .waveform ? model.settings.palette.palette : VizPalette.notch
        VStack(spacing: 0) {
            VizStrip(
                tape: model.tape,
                env: model.env,
                settings: model.settings,
                content: model.content,
                seam: model.seam,
                corner: model.corner
            )
            if !model.caption.isEmpty {
                LiveCaption(text: model.caption)
                    .font(Token.Typo.bodyStrong)
                    .foregroundStyle(palette.ink(.ink))
                    .padding(.horizontal, max(12, model.corner))
                    .frame(maxWidth: .infinity)
                    .frame(height: model.captionHeight, alignment: .top)
            }
        }
        .background(palette.ink(.ground))
        .overlay { if model.asksCancel { cancelAsk } }
        .clipShape(
            UnevenRoundedRectangle(
                bottomLeadingRadius: model.corner,
                bottomTrailingRadius: model.corner,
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
        .padding(.horizontal, model.corner)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, model.seam)
        .background { palette.ink(.ground, 0.86).padding(.top, model.seam) }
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
