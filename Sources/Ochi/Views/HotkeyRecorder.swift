import AppKit
import Carbon.HIToolbox
import SwiftUI

struct HotkeyRecorder: View {
    let binding: HotkeyBinding
    var fallback: HotkeyBinding = .default
    let commit: (HotkeyBinding) -> Bool
    var hasProblem = false
    var onRecordingChange: (Bool) -> Void = { _ in }

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var isHovering = false

    var body: some View {
        Button { isRecording ? stop() : start() } label: {
            Text(isRecording ? "Press keys…" : binding.displayString)
                .font(Token.Typo.control)
                .foregroundStyle(isRecording ? Token.Palette.fogLow : Token.Palette.boneWhite)
                .lineLimit(1)
                .frame(
                    minWidth: Token.Metric.hotkeyFieldWidth,
                    minHeight: Token.Metric.settingsRowHeight
                )
                .padding(.horizontal, Token.Metric.base + 2)
                .glassEffect(glass, in: field)
                .overlay(field.strokeBorder(border, lineWidth: strokeWidth))
        }
        .buttonStyle(.plain)
        .help(isRecording ? "Press a shortcut, or Escape to cancel" : "Click to change the shortcut")
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
        .onDisappear(perform: stop)
        // The monitor is local, so once the window resigns key the keystrokes go elsewhere and the next ones back would be eaten.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if isRecording { stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            if isRecording { stop() }
        }
    }

    // MARK: Appearance

    private var field: RoundedRectangle {
        RoundedRectangle(cornerRadius: Token.Metric.hotkeyFieldRadius, style: .continuous)
    }

    private var glass: Glass {
        isHovering && !isRecording ? Token.Surface.controlHover : Token.Surface.control
    }

    private var border: Color {
        if isRecording { return Token.Palette.boneWhite.opacity(0.7) }
        if hasProblem { return Token.Palette.error }
        return .clear
    }

    private var strokeWidth: CGFloat {
        isRecording || hasProblem ? Token.Metric.focusRing : 0
    }

    // MARK: Recording

    private func start() {
        guard monitor == nil else { return }
        HotkeyRecorderSession.stopActive?()
        HotkeyRecorderSession.stopActive = stop
        setRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        HotkeyRecorderSession.stopActive = nil
        setRecording(false)
    }

    private func setRecording(_ recording: Bool) {
        isRecording = recording
        onRecordingChange(recording)
    }

    private func handle(_ event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            stop()
        case kVK_Delete, kVK_ForwardDelete:
            _ = commit(fallback)
            stop()
        default:
            guard let recorded = HotkeyBinding.recorded(from: event) else { return }
            _ = commit(recorded)
            stop()
        }
    }
}

@MainActor
private enum HotkeyRecorderSession {
    static var stopActive: (() -> Void)?
}
