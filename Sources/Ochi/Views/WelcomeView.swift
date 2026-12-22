import AVFoundation
import AppKit
import SwiftUI

enum WelcomeStep: Int, CaseIterable, Identifiable, Sendable {
    case shelf
    case voice
    case draw
    case ready

    var id: Int { rawValue }

    var eyebrow: String {
        switch self {
        case .shelf: "Clipboard"
        case .voice: "Dictation"
        case .draw: "Draw & Capture"
        case .ready: "Setup"
        }
    }

    var title: String {
        switch self {
        case .shelf: "Your clipboard lives in the eyes."
        case .voice: "Double-tap Control to dictate."
        case .draw: "Draw on screen or record a clip."
        case .ready: "Turn on what you use."
        }
    }

    var subtitle: String {
        switch self {
        case .shelf:
            "Hover the eyes or press ⌥⌘K to open recent clips. Click any card to paste it back."
        case .voice:
            "Speak naturally, then tap Control twice again. Ochi transcribes locally and pastes where you were typing."
        case .draw:
            "Tap Shift twice to draw over any window. Tap Control+Shift twice to record with Mac audio and mic."
        case .ready:
            "Everything stays on your Mac. You can change any of these later in Settings."
        }
    }
}

struct WelcomeView: View {
    let openAccessibility: () -> Void
    let dismiss: () -> Void

    @Environment(\.appearsActive) private var appearsActive
    @State private var isWindowVisible = true
    @State private var eyes = BloomEyesModel()
    @State private var step: WelcomeStep = .shelf
    @State private var copiedCardID: String?
    @State private var drawnStrokes: [[CGPoint]] = []
    @State private var activeStroke: [CGPoint] = []
    @State private var revealedWordCount = 0

    @State private var isTrusted = Permissions.isTrustedForPasting
    @State private var screenCaptureAllowed = CGPreflightScreenCaptureAccess()
    @State private var micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

    private static let sampleWords = "Hey, send me the new build when it finishes.".split(separator: " ").map(String.init)

    /// The wake-up always plays through; after that the eyes only move in the window being used.
    private var isPaused: Bool {
        !isWindowVisible || (eyes.isAwake && !appearsActive)
    }

    var body: some View {
        ZStack {
            BloomEyesCanvas(model: eyes, isPaused: isPaused)
                .ignoresSafeArea()

            // Subtle top-right replay button
            VStack {
                HStack {
                    Spacer()
                    Button {
                        step = .shelf
                        drawnStrokes = []
                        activeStroke = []
                        eyes.replayWakeUp()
                    } label: {
                        Text("Replay")
                            .font(Token.Typo.meta)
                            .foregroundStyle(Token.Palette.fogLow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .strokeBorder(Token.Palette.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .opacity(eyes.isUIRevealed ? 1 : 0)
                    .animation(.easeOut(duration: 0.4), value: eyes.isUIRevealed)
                }
                .padding(.top, 14)
                .padding(.trailing, 18)
                Spacer()
            }

            // Step content & navigation
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    Text(step.eyebrow.uppercased())
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .tracking(1.7)
                        .foregroundStyle(Token.Palette.amberPin)
                        .padding(.bottom, 10)

                    Text(step.title)
                        .font(.system(size: 27, weight: .regular))
                        .tracking(-0.5)
                        .foregroundStyle(Token.Palette.boneWhite)
                        .multilineTextAlignment(.center)

                    Text(step.subtitle)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Token.Palette.ashMid)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .frame(maxWidth: 460)
                        .padding(.top, 8)
                }

                keyCluster
                    .padding(.top, step == .ready ? 8 : 18)

                Spacer(minLength: 10)

                demoArea
                    .frame(maxWidth: 584)

                Spacer(minLength: 12)

                navigationBar
            }
            .padding(.top, 184)
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
            .opacity(eyes.isUIRevealed ? 1 : 0)
            .offset(y: eyes.isUIRevealed ? 0 : 10)
            .animation(.easeOut(duration: 0.5), value: eyes.isUIRevealed)
            .allowsHitTesting(eyes.isUIRevealed)
        }
        .frame(width: BloomEyesModel.stageWidth, height: BloomEyesModel.stageHeight)
        .background(Color.black)
        .onContinuousHover { phase in
            switch phase {
            case .active(let pt):
                eyes.updatePointer(pt, in: CGSize(
                    width: BloomEyesModel.stageWidth,
                    height: BloomEyesModel.stageHeight
                ))
            case .ended:
                eyes.updatePointer(nil, in: CGSize(
                    width: BloomEyesModel.stageWidth,
                    height: BloomEyesModel.stageHeight
                ))
            }
        }
        .simultaneousGesture(
            SpatialTapGesture().onEnded { value in
                eyes.handleTap(
                    at: value.location,
                    in: CGSize(width: BloomEyesModel.stageWidth, height: BloomEyesModel.stageHeight)
                )
            }
        )
        .background(WindowVisibility { isWindowVisible = $0 })
        .onChange(of: isPaused) { _, paused in
            if paused { eyes.rest() }
        }
        .onAppear { refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .task(id: step) {
            if step == .voice {
                await runTranscriptLoop()
            } else {
                revealedWordCount = 0
            }
        }
    }

    // MARK: Shortcuts row

    @ViewBuilder
    private var keyCluster: some View {
        switch step {
        case .shelf:
            HStack(spacing: 18) {
                keyGroup(["⌥", "⌘", "K"], label: "open shelf", active: true)
                keyGroup(["⌥", "⌘", "V"], label: "paste plain text", active: false)
            }
        case .voice:
            keyGroup(["⌃", "⌃"], label: "start / stop", active: true)
        case .draw:
            HStack(spacing: 16) {
                keyGroup(["⇧", "⇧"], label: "draw", active: true)
                keyGroup(["⌃⇧"], suffix: "× 2", label: "record", active: false)
                keyGroup(["⌃⌥⇧", "4–8"], label: "snap / ocr", active: false)
            }
        case .ready:
            EmptyView()
        }
    }

    private func keyGroup(
        _ caps: [String],
        suffix: String? = nil,
        label: String,
        active: Bool
    ) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                    Text(cap)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Token.Palette.boneWhite)
                        .frame(minWidth: 30, minHeight: 30)
                        .padding(.horizontal, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.11), Color.white.opacity(0.025)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    active
                                        ? Color(hex: 0xFFE0A0).opacity(0.65)
                                        : Color.white.opacity(0.14),
                                    lineWidth: 1
                                )
                        )
                        .shadow(
                            color: active ? Token.Palette.amberPin.opacity(0.42) : .clear,
                            radius: 10
                        )
                }
                if let suffix {
                    Text(suffix)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Token.Palette.fogLow)
                        .padding(.leading, 2)
                }
            }
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(active ? Color(hex: 0xFFE0A0).opacity(0.88) : Token.Palette.fogLow)
        }
    }

    // MARK: Step demos

    @ViewBuilder
    private var demoArea: some View {
        switch step {
        case .shelf:
            shelfDemo
        case .voice:
            voiceDemo
        case .draw:
            drawDemo
        case .ready:
            readyDemo
        }
    }

    private var shelfDemo: some View {
        HStack(spacing: 11) {
            demoCard(id: "note", kind: "NOTE", age: "2m") {
                Text("Meet at 2pm by the coffee bar — bring the new build.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.86))
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(9)
                    .background(Color(hex: 0x101014))
            }
            demoCard(id: "color", kind: "COLOR", age: "8m") {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [Color(hex: 0x6366F1), Color(hex: 0x4338CA)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text("#4F46E5")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(9)
                }
            }
            demoCard(id: "code", kind: "SWIFT", age: "14m") {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("func").foregroundStyle(Token.Syntax.keyword)
                        Text("wake() {").foregroundStyle(Token.Syntax.entity)
                    }
                    HStack(spacing: 0) {
                        Text("  eyes.").foregroundStyle(Token.Syntax.plain)
                        Text("open()").foregroundStyle(Token.Syntax.entity)
                    }
                    HStack(spacing: 4) {
                        Text("  return").foregroundStyle(Token.Syntax.keyword)
                        Text(".ok").foregroundStyle(Token.Syntax.string)
                    }
                    Text("}").foregroundStyle(Token.Syntax.plain)
                }
                .font(.system(size: 10, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(9)
                .background(Color(hex: 0x0E0F14))
            }
            demoCard(id: "image", kind: "IMAGE", age: "1h") {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [Color(hex: 0x2B3054), Color(hex: 0x5B3E69), Color(hex: 0xC47A58)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Circle()
                        .fill(Color(hex: 0xFFDE94).opacity(0.9))
                        .frame(width: 24, height: 24)
                        .blur(radius: 3)
                        .offset(x: 82, y: -56)
                    Text("OCR TEXT")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.58)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                        .padding(8)
                }
            }
        }
        .frame(height: 134)
    }

    private func demoCard<Content: View>(
        id: String,
        kind: String,
        age: String,
        @ViewBuilder face: () -> Content
    ) -> some View {
        let isHit = copiedCardID == id
        return Button {
            copiedCardID = id
            eyes.triggerHappy(duration: 0.85)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                if copiedCardID == id { copiedCardID = nil }
            }
        } label: {
            VStack(spacing: 0) {
                face()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack {
                    Text(kind)
                    Spacer()
                    Text(age)
                }
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.46))
                .padding(.horizontal, 7)
                .frame(height: 23)
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0xFFF8EC).opacity(0.10), Color.white.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isHit ? Token.Palette.amberPin.opacity(0.8) : Color.white.opacity(0.11),
                        lineWidth: 1
                    )
            )
            .overlay {
                if isHit {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.black.opacity(0.84))
                        .overlay(
                            Text("Pasted ✓")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                        )
                        .transition(.opacity)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var voiceDemo: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: isPaused)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let env = 0.35 + 0.65 * abs(sin(t * 1.7) * sin(t * 0.63 + 1))

            VStack(spacing: 16) {
                HStack(spacing: 4) {
                    ForEach(0..<30, id: \.self) { i in
                        let u = Double(i) / 29.0
                        let bell = pow(sin(u * .pi), 0.8)
                        let v = 0.5 + 0.5 * sin(t * 9 + Double(i) * 1.3) * sin(t * 5.3 + Double(i) * 0.7)
                        let scaleY = 0.10 + 0.90 * v * env * bell
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.white, Color(hex: 0xFFD591)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 3, height: max(4, 38 * scaleY))
                            .shadow(color: Token.Palette.amberPin.opacity(0.8), radius: 5)
                    }
                }
                .padding(.horizontal, 24)
                .frame(height: 56)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.6))
                        .shadow(color: Token.Palette.amberPin.opacity(0.25 + 0.35 * env), radius: 22)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Token.Palette.hairline, lineWidth: 1)
                )

                Text(Self.sampleWords.prefix(revealedWordCount).joined(separator: " "))
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(.white)
                    .frame(minHeight: 24)
                    .animation(.easeOut(duration: 0.2), value: revealedWordCount)

                Text("100% ON-DEVICE")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(Token.Palette.fogLow)
            }
        }
    }

    private var drawDemo: some View {
        ZStack {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Release checklist")
                        .font(.system(size: 19, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text("Drag anywhere here to test drawing")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Token.Palette.fogLow)
                }
                .padding(.leading, 22)

                Spacer()

                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 5])
                        )
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Token.Palette.error)
                            .frame(width: 7, height: 7)
                            .shadow(color: Token.Palette.error, radius: 5)
                        Text("REC 00:04 · AUDIO ON")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .tracking(0.8)
                            .foregroundStyle(Token.Palette.ashMid)
                    }
                    .padding(12)
                }
                .frame(width: 200, height: 112)
                .padding(.trailing, 18)
            }

            // Sample amber circle + user's freehand strokes
            Canvas { ctx, _ in
                var demoPath = Path()
                demoPath.move(to: CGPoint(x: 16, y: 74))
                demoPath.addCurve(
                    to: CGPoint(x: 205, y: 84),
                    control1: CGPoint(x: 16, y: 36),
                    control2: CGPoint(x: 222, y: 42)
                )
                demoPath.addCurve(
                    to: CGPoint(x: 42, y: 50),
                    control1: CGPoint(x: 185, y: 114),
                    control2: CGPoint(x: 12, y: 104)
                )
                let style = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
                ctx.stroke(demoPath, with: .color(Token.Palette.amberPin.opacity(0.95)), style: style)

                for points in drawnStrokes + (activeStroke.isEmpty ? [] : [activeStroke]) {
                    guard points.count > 1 else { continue }
                    var p = Path()
                    p.addLines(points)
                    ctx.stroke(p, with: .color(Token.Palette.amberPin), style: style)
                }
            }
            .shadow(color: Token.Palette.amberPin.opacity(0.75), radius: 8)
            .allowsHitTesting(false)
        }
        .frame(height: 156)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    activeStroke.append(value.location)
                }
                .onEnded { _ in
                    if activeStroke.count > 1 {
                        drawnStrokes.append(activeStroke)
                        eyes.triggerHappy(duration: 0.8)
                    }
                    activeStroke = []
                }
        )
    }

    private var readyDemo: some View {
        VStack(spacing: 0) {
            permissionRow(
                title: "Accessibility",
                detail: "Auto-paste picked clips and listen for double-tap gestures",
                isGranted: isTrusted
            ) {
                openAccessibility()
                refreshPermissions()
            }
            Divider().overlay(Token.Palette.hairline)
            permissionRow(
                title: "Screen Recording",
                detail: "Screenshots, region video with Mac audio, and image OCR",
                isGranted: screenCaptureAllowed
            ) {
                _ = CGRequestScreenCaptureAccess()
                openPrivacyPane("Privacy_ScreenCapture")
                refreshPermissions()
            }
            Divider().overlay(Token.Palette.hairline)
            permissionRow(
                title: "Microphone",
                detail: "Voice dictation and microphone track in recordings",
                isGranted: micAuthorized
            ) {
                let status = AVCaptureDevice.authorizationStatus(for: .audio)
                if status == .notDetermined {
                    AVCaptureDevice.requestAccess(for: .audio) { granted in
                        Task { @MainActor in
                            micAuthorized = granted
                            if granted { eyes.triggerHappy(duration: 1.0) }
                        }
                    }
                } else {
                    openPrivacyPane("Privacy_Microphone")
                }
            }
        }
        .frame(maxWidth: 490)
    }

    private func permissionRow(
        title: String,
        detail: String,
        isGranted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if !isGranted {
                action()
            } else {
                eyes.triggerHappy(duration: 0.7)
            }
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .fill(isGranted ? Color.white : Color.white.opacity(0.22))
                    .frame(width: 6, height: 6)
                    .shadow(color: isGranted ? Token.Palette.amberPin : .clear, radius: 7)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Token.Palette.fogLow)
                }

                Spacer()

                ZStack(alignment: isGranted ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(isGranted ? Token.Palette.amberPin.opacity(0.32) : Color.clear)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    isGranted
                                        ? Color(hex: 0xFFD68C).opacity(0.7)
                                        : Token.Palette.hairlineHover,
                                    lineWidth: 1
                                )
                        )
                        .shadow(color: isGranted ? Token.Palette.amberPin.opacity(0.45) : .clear, radius: 10)
                    Circle()
                        .fill(isGranted ? Color.white : Color.white.opacity(0.5))
                        .frame(width: 14, height: 14)
                        .padding(4)
                }
                .frame(width: 38, height: 22)
            }
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Navigation

    private var navigationBar: some View {
        HStack {
            HStack(spacing: 12) {
                if step.rawValue > 0 {
                    Button("Back") {
                        advance(to: WelcomeStep(rawValue: step.rawValue - 1) ?? .shelf)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Token.Palette.fogLow)
                }
                if step != .ready {
                    Button("Skip") {
                        advance(to: .ready)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Token.Palette.fogLow)
                }
            }
            .frame(width: 150, alignment: .leading)

            Spacer()

            HStack(spacing: 8) {
                ForEach(WelcomeStep.allCases) { item in
                    Button {
                        advance(to: item)
                    } label: {
                        Capsule(style: .continuous)
                            .fill(item == step ? Color.white : Color.white.opacity(0.22))
                            .frame(width: item == step ? 24 : 7, height: 7)
                            .shadow(
                                color: item == step ? Token.Palette.amberPin.opacity(0.75) : .clear,
                                radius: 8
                            )
                            .animation(.spring(response: 0.35, dampingFraction: 0.78), value: step)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.eyebrow)
                }
            }

            Spacer()

            HStack {
                Spacer()
                Button {
                    if step == .ready {
                        dismiss()
                    } else {
                        advance(to: WelcomeStep(rawValue: step.rawValue + 1) ?? .ready)
                    }
                } label: {
                    let isFinish = step == .ready
                    Text(isFinish ? "Start using Ochi" : "Continue")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isFinish ? Color.black : Color.white)
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isFinish ? Color.white : Color.clear)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    isFinish ? Color.white : Token.Palette.hairlineHover,
                                    lineWidth: 1
                                )
                        )
                        .shadow(
                            color: isFinish ? Token.Palette.amberPin.opacity(0.45) : .clear,
                            radius: 18
                        )
                }
                .buttonStyle(.plain)
            }
            .frame(width: 150, alignment: .trailing)
        }
    }

    // MARK: Helpers

    private func advance(to next: WelcomeStep) {
        withAnimation(.easeOut(duration: 0.25)) {
            step = next
        }
        eyes.triggerBlink()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            eyes.triggerHappy(duration: 0.85)
        }
    }

    private func refreshPermissions() {
        let wasAll = isTrusted && screenCaptureAllowed && micAuthorized
        isTrusted = Permissions.isTrustedForPasting
        screenCaptureAllowed = CGPreflightScreenCaptureAccess()
        micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if !wasAll && isTrusted && screenCaptureAllowed && micAuthorized {
            eyes.triggerHappy(duration: 1.4)
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func runTranscriptLoop() async {
        revealedWordCount = 0
        while !Task.isCancelled && step == .voice {
            for idx in 1...Self.sampleWords.count {
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled && step == .voice else { return }
                revealedWordCount = idx
            }
            try? await Task.sleep(for: .milliseconds(2100))
            guard !Task.isCancelled && step == .voice else { return }
            revealedWordCount = 0
            try? await Task.sleep(for: .milliseconds(600))
        }
    }
}
