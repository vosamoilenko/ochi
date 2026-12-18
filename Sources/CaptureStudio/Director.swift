import AVFoundation
import AVKit
import ApplicationServices
import ScreenCaptureKit
import CaptureCore
import SwiftUI

extension CaptureStudio {
    func presentDirector() {
        show("Director", .init(width: 1020, height: 670), Director(app: self))
    }
}

private enum RunProblem: LocalizedError {
    case lost, stopped, access, ambiguous, escape, busy
    var errorDescription: String? {
        switch self {
        case .lost: return "Window changed or covered. Select it again and review new targets."
        case .stopped: return "Stopped."
        case .access: return "Allow Accessibility for Ochi in System Settings, then review again."
        case .ambiguous:
            return "Couldn’t verify this control. Select the window again and choose a distinct target."
        case .escape: return "Escape is unavailable. The run was cancelled."
        case .busy: return "Another Director run is active. Stop it first."
        }
    }
}

extension SCWindow {
    var label: String {
        [owningApplication?.applicationName, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(
            separator: " · ")
    }
}

@MainActor
private final class GuideSession: ObservableObject {
    @Published var choices = [SCWindow]()
    @Published var selected: CGWindowID = 0
    @Published var target: SCWindow?
    @Published var clip: AVPlayer?
    @Published var frame: CGImage?
    @Published var steps = [TargetStep]()
    @Published var appearance = CursorAppearance()
    @Published var cursor: CGPoint?
    @Published var pressed = false
    @Published var status = "Choose a window or open an image to rehearse."
    @Published var working = false
    @Published var running = false
    private var operation: Task<Void, Never>?
    private var releaseEscape: (() -> Void)?
    private var stopPanel: FloatingPanel?
    private var request = UUID()

    func list() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            choices = content.windows.filter {
                $0.windowLayer == 0 && $0.owningApplication != nil
                    && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
                    && $0.frame.width > 80 && $0.frame.height > 60
            }.sorted { $0.label < $1.label }
        } catch { status = error.localizedDescription }
    }

    private func snapshot(_ window: SCWindow) async throws -> CGImage {
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width)
        config.height = Int(window.frame.height)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
    }

    func choose(_ id: CGWindowID) {
        guard !working else { return }
        request = UUID()
        let key = request
        clip = nil
        frame = nil
        target = nil
        steps = []
        selected = id
        guard let window = choices.first(where: { $0.windowID == id }) else { return }
        status = "Loading \(window.label)…"
        Task {
            do {
                let image = try await snapshot(window)
                guard key == request else { return }
                frame = image
                target = window
                status = "Click to place a target. Drag a number to move it."
            } catch { if key == request { status = error.localizedDescription } }
        }
    }

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        choose(0)
        let key = request
        Task {
            do {
                let image: CGImage
                if Shrink.isVideo(url) {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.appliesPreferredTrackTransform = true
                    image = try await generator.image(at: .zero).image
                } else {
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                        let still = CGImageSourceCreateImageAtIndex(source, 0, nil)
                    else { throw ShrinkError.unreadable(url) }
                    image = still
                }
                guard key == request else { return }
                frame = image
                if Shrink.isVideo(url) {
                    clip = AVPlayer(url: url)
                    clip?.isMuted = true
                }
                status = "Rehearsal only · \(url.lastPathComponent)"
            } catch { status = error.localizedDescription }
        }
    }

    func stop() { operation?.cancel() }

    func rehearse() {
        guard !steps.isEmpty, !working else { return }
        working = true
        operation = Task {
            defer { cleanUp() }
            do {
                if let clip {
                    await clip.seek(to: .zero)
                    clip.play()
                }
                var point = CGPoint(x: 0.14, y: 0.76)
                for (i, step) in steps.enumerated() {
                    status = "Rehearsing \(i+1) of \(steps.count)"
                    try await glide(point, step.point) { self.cursor = $0 }
                    pressed = true
                    try await Task.sleep(for: .milliseconds(125))
                    pressed = false
                    try await Task.sleep(for: .seconds(step.pause))
                    point = step.point
                }
                status = "Rehearsal finished. No clicks sent."
            } catch { status = "Rehearsal stopped." }
        }
    }

    private func glide(_ start: CGPoint, _ end: CGPoint, move: (CGPoint) throws -> Void) async throws {
        let begin = ProcessInfo.processInfo.systemUptime
        let duration = 0.30 + appearance.damping * 0.43
        repeat {
            try Task.checkCancellation()
            let t = (ProcessInfo.processInfo.systemUptime - begin) / duration
            let point = PointerTrack.glide(start, end, fraction: t, damping: appearance.damping)
            try move(point)
            if t >= 1 { return }
            try await Task.sleep(for: .milliseconds(16))
        } while true
    }

    private func cleanUp() {
        clip?.pause()
        stopPanel?.orderOut(nil)
        stopPanel = nil
        releaseEscape?()
        releaseEscape = nil
        cursor = nil
        pressed = false
        working = false
        running = false
        operation = nil
    }

    func run(_ app: CaptureStudio) {
        guard let window = target, let frame, !steps.isEmpty, !working,
            let pid = window.owningApplication?.processID, let owner = NSRunningApplication(processIdentifier: pid)
        else { return }
        let dialog = NSAlert()
        dialog.messageText = "Send \(steps.count) real clicks to \(window.label)?"
        dialog.informativeText =
            "This runs once after a 3-second countdown. Escape stops the run. Each number is a left click. Check the order before continuing."
        dialog.addButton(withTitle: "Cancel")
        dialog.addButton(withTitle: "Run Once")
        guard dialog.runModal() == .alertSecondButtonReturn else { return }
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            _ = CGRequestPostEventAccess()
            status = RunProblem.access.localizedDescription
            return
        }
        guard !app.holdsEscape else {
            status = RunProblem.busy.localizedDescription
            return
        }
        guard app.claimEscape(for: self, { [weak self] in self?.stop() }) else {
            status = RunProblem.escape.localizedDescription
            return
        }
        releaseEscape = { [weak app, unowned self] in app?.releaseEscape(for: self) }
        app.nextCursor = appearance
        working = true
        running = true
        app.windows["Director"]?.orderOut(nil)
        let stop = app.panel(RunHUD(session: self), size: .init(width: 320, height: 54))
        if let screen = app.activeScreen {
            let frame = screen.visibleFrame
            let positions = [frame.maxY - 66, frame.minY + 12].flatMap { y in
                [frame.midX - 160, frame.minX + 12, frame.maxX - 332].map { x in CGPoint(x: x, y: y) }
            }
            let display = CGDisplayBounds(Region(screen: screen, rect: .zero).displayID)
            let points = steps.map { $0.location(in: window.frame) }.map {
                CGPoint(x: screen.frame.minX + $0.x - display.minX, y: screen.frame.maxY - ($0.y - display.minY))
            }
            let origin = positions.first { origin in
                !points.contains {
                    CGRect(origin: origin, size: stop.frame.size).insetBy(dx: -10, dy: -10).contains($0)
                }
            }
            stop.setFrameOrigin(origin ?? positions[0])
        }
        stop.isMovableByWindowBackground = true
        stop.orderFrontRegardless()
        stopPanel = stop
        let plan = steps
        operation = Task {
            defer {
                cleanUp()
                app.windows["Director"]?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            do {
                let patches = try plan.map { step in
                    guard let patch = TargetPatch(frame, at: step.point) else { throw RunProblem.ambiguous }
                    return patch
                }
                guard owner.activate(options: []) else { throw RunProblem.lost }
                for n in (1...3).reversed() {
                    status = "Starting in \(n)…"
                    try await Task.sleep(for: .seconds(1))
                }
                for (i, step) in plan.enumerated() {
                    status = "Click \(i+1) of \(plan.count)"
                    let end = step.location(in: window.frame)
                    try await verify(window, pid, step, patches[i])
                    guard let start = CGEvent(source: nil)?.location else { throw RunProblem.lost }
                    try await glide(start, end) { p in
                        guard owner.isActive, NSEvent.pressedMouseButtons == 0 else { throw RunProblem.lost }
                        CGEvent(
                            mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p,
                            mouseButton: .left)?.post(tap: .cghidEventTap)
                    }
                    try await Task.sleep(for: .milliseconds(70))
                    try await verify(window, pid, step, patches[i])
                    try Task.checkCancellation()
                    guard let now = CGEvent(source: nil)?.location, hypot(now.x - end.x, now.y - end.y) < 2,
                        NSEvent.pressedMouseButtons == 0,
                        NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                        let down = CGEvent(
                            mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: end,
                            mouseButton: .left),
                        let up = CGEvent(
                            mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: end,
                            mouseButton: .left)
                    else { throw RunProblem.ambiguous }
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                    try await Task.sleep(for: .seconds(step.pause))
                }
                status = "Finished one run."
            } catch is CancellationError { status = "Stopped. Review the window before another run." } catch {
                status = error.localizedDescription
            }
            // Consume every real plan, including an interrupted one.
            selected = 0
            target = nil
            steps = []
            self.frame = nil
            await list()
        }
    }

    private func verify(_ window: SCWindow, _ pid: pid_t, _ step: TargetStep, _ patch: TargetPatch) async throws {
        try Task.checkCancellation()
        let point = step.location(in: window.frame)
        let image = try await snapshot(window)
        guard let actual = TargetPatch(image, at: step.point), patch.matches(actual) else {
            throw RunProblem.ambiguous
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { throw RunProblem.lost }
        var reached = false
        for item in list {
            guard let box = item[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: box)
            else { continue }
            if item[kCGWindowNumber as String] as? CGWindowID == window.windowID {
                guard bounds == window.frame, item[kCGWindowOwnerPID as String] as? pid_t == pid else {
                    throw RunProblem.lost
                }
                reached = true
                break
            }
            if bounds.contains(point)
                || (item[kCGWindowOwnerPID as String] as? pid_t == pid
                    && item[kCGWindowLayer as String] as? Int == 0)
            {
                throw RunProblem.lost
            }
        }
        var element: AXUIElement?
        var actualPID: pid_t = 0
        guard reached,
            AXUIElementCopyElementAtPosition(
                AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
            let element, AXUIElementGetPid(element, &actualPID) == .success, actualPID == pid
        else { throw RunProblem.lost }
    }
}

private struct RunHUD: View {
    @ObservedObject var session: GuideSession
    var body: some View {
        HStack {
            Circle().fill(.red).frame(width: 8)
            Text(session.status).monospacedDigit().lineLimit(1)
            Spacer()
            Button("Stop  ⎋", role: .destructive) { session.stop() }.buttonStyle(.borderedProminent)
        }.padding(12).background(.thickMaterial, in: Capsule())
    }
}
private struct Director: View {
    let app: CaptureStudio
    @StateObject private var session = GuideSession()
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                if !CGPreflightScreenCaptureAccess() {
                    Button("Allow Screen Access…") { if app.access() { Task { await session.list() } } }
                }
                Picker("Window", selection: Binding(get: { session.selected }, set: session.choose)) {
                    Text("Choose a window…").tag(CGWindowID(0))
                    ForEach(session.choices, id: \.windowID) { w in Text(w.label).tag(w.windowID) }
                }.frame(maxWidth: 460)
                Button {
                    if app.access() {
                        Task {
                            session.choose(0)
                            await session.list()
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh windows and clear targets")
                Button("Open Still or Clip…") { session.open() }
                Spacer()
            }.disabled(session.working)
            HStack(spacing: 18) {
                ZStack {
                    Color.primary.opacity(0.055)
                    if let image = session.frame {
                        Stage(session: session, image: image)
                            .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                    } else {
                        ContentUnavailableView(
                            "Plan a demonstration", systemImage: "cursorarrow.motionlines",
                            description: Text("Select a window for real clicks or use an image for rehearsal."))
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 14) {
                    PointerControls(style: $session.appearance, playback: false)
                    Divider()
                    HStack {
                        Text("Click order").font(.headline)
                        Spacer()
                        Button("Clear") { session.steps = [] }.disabled(session.steps.isEmpty)
                    }
                    if session.steps.isEmpty {
                        Text("Place a target to adjust the pause after each click.").foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    } else {
                        ScrollView {
                            ForEach(Array(session.steps.enumerated()), id: \.element.id) { index, step in
                                HStack(spacing: 8) {
                                    Text("\(index+1)").monospacedDigit().frame(width: 22, height: 22).background(
                                        .quaternary, in: Circle())
                                    Text(String(format: "%.2f s", step.pause)).monospacedDigit()
                                    Stepper(
                                        "Pause", onIncrement: { adjust(step.id, 0.25) },
                                        onDecrement: { adjust(step.id, -0.25) }
                                    ).labelsHidden()
                                    Spacer()
                                    Button {
                                        session.steps.swapAt(index, index - 1)
                                    } label: {
                                        Image(systemName: "chevron.up")
                                    }.disabled(index == 0).help("Move up")
                                    Button {
                                        session.steps.swapAt(index, index + 1)
                                    } label: {
                                        Image(systemName: "chevron.down")
                                    }.disabled(index == session.steps.count - 1).help("Move down")
                                    Button {
                                        session.steps.removeAll { $0.id == step.id }
                                    } label: {
                                        Image(systemName: "xmark")
                                    }.help("Remove click")
                                }.buttonStyle(.plain).padding(.vertical, 4)
                            }
                        }
                    }
                }.frame(width: 216).disabled(session.working)
            }
            HStack {
                Text(session.status).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if session.working {
                    Button("Stop") { session.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Rehearse") { session.rehearse() }.buttonStyle(.borderedProminent).disabled(
                        session.steps.isEmpty)
                    Button("Run Once…") { session.run(app) }.disabled(
                        session.target == nil || session.steps.isEmpty)
                }
            }
        }.padding(20).frame(minWidth: 820, minHeight: 520)
            .task { if CGPreflightScreenCaptureAccess() { await session.list() } }
            .onDisappear { if !session.running { session.stop() } }
    }
    private func adjust(_ id: UUID, _ amount: Double) {
        guard let i = session.steps.firstIndex(where: { $0.id == id }) else { return }
        session.steps[i].pause = max(0.15, min(30, session.steps[i].pause + amount))
    }
}

private struct Stage: View {
    @ObservedObject var session: GuideSession
    let image: CGImage
    @State private var dragged: Int?
    var body: some View {
        GeometryReader { geo in
            let rect = CGRect(origin: .zero, size: geo.size)
            ZStack(alignment: .topLeading) {
                if let clip = session.clip, session.working {
                    VideoPlayer(player: clip).allowsHitTesting(false).frame(width: rect.width, height: rect.height)
                } else {
                    Image(decorative: image, scale: 1).resizable().frame(width: rect.width, height: rect.height)
                }
                if !session.working {
                    ForEach(Array(session.steps.enumerated()), id: \.element.id) { i, s in
                        Text("\(i+1)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 26, height: 26).background(.indigo, in: Circle()).overlay(
                                Circle().stroke(.white, lineWidth: 2)
                            )
                            .shadow(radius: 4).position(s.location(in: rect))
                    }
                }
                if let p = session.cursor {
                    let style = session.appearance
                    let point = CGPoint(x: p.x * rect.width, y: p.y * rect.height)
                    if style.ring && session.pressed {
                        Circle().stroke(Color(nsColor: style.color == 0 ? .white : style.ink), lineWidth: 2).frame(
                            width: 40, height: 40
                        ).position(point)
                    }
                    Image(
                        systemName: style.shape == .classic
                            ? "cursorarrow" : style.shape == .dot ? "circle.fill" : "location.north.fill"
                    )
                    .font(.system(size: (session.pressed ? 18 : 21) * style.size, weight: .bold))
                    .foregroundStyle(Color(nsColor: style.ink)).shadow(color: .white, radius: 1)
                    .position(
                        x: point.x + (style.shape == .dot ? 0 : 6 * style.size),
                        y: point.y + (style.shape == .dot ? 0 : 10 * style.size))
                }
            }.contentShape(Rectangle()).gesture(
                DragGesture(minimumDistance: 0).onChanged { event in
                    guard !session.working else { return }
                    let point = CGPoint(
                        x: max(0, min(1, event.location.x / rect.width)),
                        y: max(0, min(1, event.location.y / rect.height)))
                    if dragged == nil {
                        dragged = session.steps.lastIndex { step in
                            let p = step.location(in: rect)
                            return hypot(p.x - event.startLocation.x, p.y - event.startLocation.y) < 15
                        }
                        if dragged == nil {
                            dragged = session.steps.count
                            session.steps.append(TargetStep(point: point))
                        }
                    }
                    if let dragged, session.steps.indices.contains(dragged) {
                        session.steps[dragged].point = point
                    }
                }.onEnded { _ in dragged = nil })
        }
    }
}
