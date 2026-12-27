import AVKit
import CaptureCore
import SwiftUI

struct PointerControls: View {
    @Binding var style: CursorAppearance
    var playback = true
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Pointer").font(.headline)
            Picker("Pointer", selection: $style.shape) {
                ForEach(CursorAppearance.Shape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            HStack(spacing: 8) {
                ForEach(CursorAppearance.colors.indices, id: \.self) { n in
                    Button {
                        style.color = n
                    } label: {
                        Image(
                            systemName: style.shape == .dot
                                ? "circle.fill" : style.shape == .arrow ? "location.north.fill" : "cursorarrow"
                        )
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(
                            Color(nsColor: CursorAppearance.colors[n])
                        )
                        .shadow(color: .gray, radius: 1).frame(width: 28, height: 31)
                        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7).stroke(
                                n == style.color ? Color.accentColor : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).accessibilityLabel(
                        ["Black", "Blue", "Pink", "Orange", "Green", "White"][n])
                }
            }
            Slider(value: $style.size, in: 0.5...2.5) { Text("Size") }
            Slider(value: $style.damping, in: 0...1) { Text("Damping") }.disabled(style.original)
            Toggle("Click ring", isOn: $style.ring)
            if playback { Toggle("Original motion", isOn: $style.original) }
        }.toggleStyle(.switch).frame(width: 216)
    }
}

enum VideoPlayback {
    enum Action: Equatable {
        case pause
        case play(seekTo: Double?)
    }

    static func toggle(isPlaying: Bool, currentSeconds: Double, duration: Double) -> Action {
        if isPlaying { return .pause }
        let atEnd =
            !currentSeconds.isFinite || currentSeconds < 0 || (duration > 0 && currentSeconds >= duration - 0.05)
        return .play(seekTo: atEnd ? 0 : nil)
    }
}

final class InteractivePlayerView: AVPlayerView {
    var onTogglePlayback: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        controlsStyle = .inline
        // Live Text overlays the paused frame and intercepts clicks meant to play the preview.
        allowsVideoFrameAnalysis = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Capture Studio runs inside an accessory app, so the first click on an inactive preview window should still play.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return Self.isInlineControl(hit, within: self) ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        onTogglePlayback?()
    }

    static func isInlineControl(_ view: NSView, within root: NSView) -> Bool {
        var cur: NSView? = view
        while let v = cur, v !== root {
            if v is NSControl { return true }
            let name = String(describing: type(of: v))
            if name.contains("TimelineScrubber") || name.contains("Glass") || name.contains("Control") {
                return true
            }
            cur = v.superview
        }
        return false
    }
}

private struct Playback: NSViewRepresentable {
    let player: AVPlayer
    let onToggle: () -> Void
    func makeNSView(context: Context) -> InteractivePlayerView {
        let v = InteractivePlayerView()
        v.player = player
        v.onTogglePlayback = onToggle
        return v
    }
    func updateNSView(_ nsView: InteractivePlayerView, context: Context) {
        nsView.onTogglePlayback = onToggle
    }
}

struct VideoEdit: View {
    let app: CaptureStudio
    let url: URL
    @State private var player = AVPlayer()
    @State private var style = CursorAppearance()
    @State private var samples = [PointerSample]()
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var isPlaying = false
    @State private var mute = false
    @State private var preset = Preset.current.id
    @State private var busy = false
    @State private var updating = false
    @State private var notice = ""

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 20) {
                Playback(player: player, onToggle: togglePlayback).clipShape(RoundedRectangle(cornerRadius: 12))
                if !samples.isEmpty {
                    VStack(alignment: .leading, spacing: 18) {
                        PointerControls(style: $style)
                        Divider()
                        Text(
                            "The original and pointer data stay on this Mac. Export a copy to share your changes."
                        )
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Remove Pointer Track…") { remove() }
                        Spacer()
                    }.frame(width: 216)
                }
            }
            if duration > 0 {
                trimRow("In", value: $start, range: 0...max(0.001, end - 0.04))
                trimRow("Out", value: $end, range: min(duration - 0.001, start + 0.04)...duration)
            }
            HStack {
                Button {
                    togglePlayback()
                } label: {
                    Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(duration <= 0)
                Button("Play Trim") {
                    playTrim()
                }
                .disabled(duration <= 0)
                Toggle("Mute", isOn: $mute).onChange(of: mute) { player.isMuted = mute }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Picker("Size", selection: $preset) {
                    ForEach(Preset.all, id: \.id) { Text($0.id.capitalized).tag($0.id) }
                }.frame(width: 148)
                Button("Export MP4…") { save() }.buttonStyle(.borderedProminent).disabled(
                    updating || duration <= 0)
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
        }.padding(20).frame(minWidth: 730, minHeight: 475)
            .disabled(busy)
            .onReceive(player.publisher(for: \.timeControlStatus)) { status in
                isPlaying = status != .paused
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
                guard let item = note.object as? AVPlayerItem, item === player.currentItem else { return }
                item.forwardPlaybackEndTime = .invalid
            }
            .task {
                do {
                    let asset = AVURLAsset(url: url)
                    let length = try await asset.load(.duration).seconds
                    guard length.isFinite, length > 0 else { throw ShrinkError.unreadable(url) }
                    player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                    end = length
                    duration = length
                    style = app.nextCursor
                    samples = await Task.detached { LocalPath.read(url) }.value
                    await update()
                } catch { notice = error.localizedDescription }
            }.task(id: style) {
                guard !samples.isEmpty else { return }
                updating = true
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                await update()
            }.onDisappear { player.pause() }
    }

    private func togglePlayback() {
        guard duration > 0 else { return }
        let action = VideoPlayback.toggle(
            isPlaying: player.timeControlStatus != .paused,
            currentSeconds: player.currentTime().seconds,
            duration: duration
        )
        switch action {
        case .pause:
            player.pause()
        case .play(let target):
            player.currentItem?.forwardPlaybackEndTime = .invalid
            if let target {
                player.seek(to: time(target), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()
        }
    }

    private func playTrim() {
        guard duration > 0 else { return }
        player.currentItem?.forwardPlaybackEndTime = time(end)
        player.seek(to: time(start), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
    private func trimRow(_ name: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).frame(width: 32, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.2f s", value.wrappedValue)).monospacedDigit().frame(
                width: 80, alignment: .trailing)
        }.onChange(of: value.wrappedValue) {
            player.pause()
            player.currentItem?.forwardPlaybackEndTime = .invalid
            player.seek(to: time(value.wrappedValue), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }
    private func update() async {
        guard let item = player.currentItem else { return }
        updating = true
        do {
            let video = try await Movie.composition(item.asset, samples: samples, style: style)
            guard !Task.isCancelled else { return }
            item.videoComposition = video
            _ = await player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
        } catch { notice = error.localizedDescription }
        updating = false
    }
    private func remove() {
        let prompt = NSAlert()
        prompt.messageText = "Remove the editable pointer track?"
        prompt.informativeText =
            "The clean MP4 stays intact. This removes local pointer data for this take and identical copies."
        prompt.addButton(withTitle: "Cancel")
        prompt.addButton(withTitle: "Remove")
        guard prompt.runModal() == .alertSecondButtonReturn else { return }
        LocalPath.delete(url)
        samples = []
        player.currentItem?.videoComposition = nil
    }
    private func save() {
        player.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "Edited • " + url.lastPathComponent
        panel.directoryURL = Folders.recordings
        guard panel.runModal() == .OK, let target = panel.url, let size = Preset.parse(preset) else { return }
        busy = true
        notice = "Rendering a copy…"
        Task {
            defer { busy = false }
            do {
                let draft = try await Movie.trim(
                    url, from: start, to: end, mute: mute, composition: player.currentItem?.videoComposition)
                var output = draft
                let needsReencode: Bool = {
                    if player.currentItem?.videoComposition != nil { return true }
                    if let dim = Shrink.videoPixelSize(draft), Int(max(dim.width, dim.height)) > size.maxLongSide {
                        return true
                    }
                    let trimmedSec = max(1.0, end - start)
                    let budgetBytes = Int64(Double(size.videoKbps) * 125.0 * trimmedSec * 1.6) + 256_000
                    return Shrink.fileSize(draft) > budgetBytes
                }()
                if needsReencode {
                    let encoded = Movie.temp()
                    if Shrink.findFFmpeg() != nil {
                        do {
                            try await Task.detached { try Shrink.video(draft, to: encoded, preset: size) }.value
                            output = encoded
                            try? FileManager.default.removeItem(at: draft)
                        } catch {
                            app.recover(draft)
                            throw error
                        }
                    } else {
                        app.toast("ffmpeg unavailable. Exported at source resolution.")
                    }
                }
                do {
                    let file = try Output.publish(output, to: target, tag: size.id)
                    app.deliverCapture(file, description: Shrink.formatBytes(Shrink.fileSize(file)))
                    notice = "Saved \(file.lastPathComponent)"
                } catch {
                    app.recover(output)
                    throw error
                }
            } catch { notice = error.localizedDescription }
        }
    }
}
