import SwiftUI

struct TranscribePill: View {
    let session: TranscribeSession
    var preferences: Preferences = .shared
    var measuredSeamHeight: CGFloat
    var showsDone = false
    var onClose: () -> Void = {}

    private static let noRecording = Date(timeIntervalSinceReferenceDate: 0)

    var body: some View {
        let glass = preferences.glass
        content
            .frame(maxWidth: .infinity)
            .frame(height: Token.Metric.pillHeight(seam: seam))
            .background(alignment: .top) {
                Token.Palette.notchVoid.frame(height: seam)
            }
            .background { shape.fill(glass.scrim) }
            .glassEffect(Token.Surface.shell, in: shape)
            .overlay {
                NotchShape(
                    flare: CGFloat(glass.flare),
                    bottomRadius: Token.Metric.pillRadius,
                    isClosed: false
                )
                .stroke(glass.rim, lineWidth: 1)
                .mask(glass.rimMask)
            }
            .clipShape(shape)
    }

    private var seam: CGFloat {
        preferences.glass.seamHeight(measured: measuredSeamHeight)
    }

    private var shape: NotchShape {
        NotchShape(
            flare: CGFloat(preferences.glass.flare),
            bottomRadius: Token.Metric.pillRadius
        )
    }

    // MARK: Content

    private var content: some View {
        HStack(spacing: Token.Metric.base * 2) {
            leading
            middle
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, Token.Metric.pillPaddingH)
        .frame(maxWidth: .infinity)
        .frame(height: Token.Metric.pillContentHeight)
        .padding(.top, seam)
        .animation(Motion.contentFade, value: phase)
    }

    /// Not `session.state` as the animation value: it carries the live text and would fade the row on every word.
    private enum Phase: Equatable {
        case idle, done, recording, working, failed
    }

    private var phase: Phase {
        switch session.state {
        case .idle: showsDone ? .done : .idle
        case .recording: .recording
        case .transcribing, .downloading: .working
        case .failed: .failed
        }
    }

    @ViewBuilder
    private var leading: some View {
        switch session.state {
        case .recording:
            Button { session.toggleRecording() } label: {
                HStack(spacing: Token.Metric.base + 2) {
                    RecordingDot(isLive: session.recordingStartedAt != nil)
                    elapsed
                }
            }
            .buttonStyle(.plain)
            .help("Stop and transcribe")
            .transition(.opacity)
        case .transcribing, .downloading:
            ProgressView()
                .controlSize(.small)
                .transition(.opacity)
        default:
            Button { session.toggleRecording() } label: {
                Image(systemName: "microphone.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Token.Palette.boneWhite)
                    .frame(
                        width: Token.Metric.iconButtonSize,
                        height: Token.Metric.iconButtonSize
                    )
            }
            .buttonStyle(.plain)
            .help("Record the microphone")
            .transition(.opacity)
        }
    }

    /// Anchored on the session's start date, never `.now`: `.now` is re-read on every body evaluation and restarts the schedule.
    private var elapsed: some View {
        TimelineView(.periodic(from: session.recordingStartedAt ?? Self.noRecording, by: 1)) { context in
            let seconds = Int(
                context.date.timeIntervalSince(session.recordingStartedAt ?? context.date)
            )
            Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                .font(Token.Typo.meta)
                .foregroundStyle(Token.Palette.error)
        }
    }

    @ViewBuilder
    private var middle: some View {
        switch session.state {
        case .idle:
            if showsDone {
                HStack(spacing: Token.Metric.base + 2) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Token.Palette.success)
                    Text("Added to your shelf")
                        .font(Token.Typo.detail)
                        .foregroundStyle(Token.Palette.ashMid)
                    Button("Copy") { session.copyLastTranscript() }
                        .buttonStyle(.plain)
                        .font(Token.Typo.meta)
                        .foregroundStyle(Token.Palette.boneWhite)
                        .help("Put the transcript on the clipboard")
                }
                .transition(.opacity)
            } else {
                Text("Record to dictate")
                    .font(Token.Typo.detail)
                    .foregroundStyle(Token.Palette.fogLow)
            }
        case .recording(let live):
            if session.isAskingCancel {
                HStack(spacing: Token.Metric.base + 2) {
                    Text("Discard recording?")
                        .font(Token.Typo.detail)
                        .foregroundStyle(Token.Palette.error)
                    Text(verbatim: "⏎ discard · esc keep")
                        .font(Token.Typo.meta)
                        .foregroundStyle(Token.Palette.ashMid)
                }
                .lineLimit(1)
            } else {
                ticker(preferences.viz.showsLiveTranscript ? live : "")
            }
        case .transcribing:
            Text("Transcribing…")
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.fogLow)
        case .downloading(let what, let fraction):
            Text("Downloading \(what) — \(Int(fraction * 100))%")
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.fogLow)
                .lineLimit(1)
        case .failed(let message):
            Text(message)
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.error)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func ticker(_ live: String) -> some View {
        let waiting = session.isWaitingForMic ? "Starting microphone…" : "Listening…"
        return Text(live.isEmpty ? waiting : live)
            .font(Token.Typo.detail)
            .foregroundStyle(live.isEmpty ? Token.Palette.fogLow : Token.Palette.boneWhite)
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.96),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .animation(Motion.contentFade, value: live)
            .animation(Motion.contentFade, value: session.isWaitingForMic)
    }

    private var trailing: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Token.Palette.fogLow)
                .frame(
                    width: Token.Metric.iconButtonSize,
                    height: Token.Metric.iconButtonSize
                )
        }
        .buttonStyle(.plain)
        .help(session.isRecording ? "Discard the recording" : "Close")
    }
}

private struct RecordingDot: View {
    var isLive: Bool
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(Token.Palette.error)
            .frame(width: 8, height: 8)
            .opacity(isLive ? (dimmed ? 0.45 : 1) : 0.3)
            .animation(Motion.contentFade, value: isLive)
            .onChange(of: isLive, initial: true) {
                guard isLive, !Motion.reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}
