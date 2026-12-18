import AVFoundation
import AppKit
import ScreenCaptureKit
import CaptureCore

/// Drops raw sample buffers on a background queue; ScreenCaptureKit requires an active screen output
/// alongside `SCRecordingOutput` for frames to flow.
private final class SampleSink: NSObject, SCStreamOutput {
    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {}
}

enum RecordingPicker {
    case shortcut(TakeOptions)
    case windowOrApp(TakeOptions)

    var modes: SCContentSharingPickerMode {
        switch self {
        case .shortcut: return [.singleWindow, .singleApplication, .singleDisplay]
        case .windowOrApp: return [.singleWindow, .singleApplication]
        }
    }

    func options(for style: SCShareableContentStyle) -> TakeOptions? {
        switch self {
        case .shortcut(let options): return options
        case .windowOrApp(let options):
            // A display filter would widen both the video and the sound to the whole Mac.
            guard style == .window || style == .application else { return nil }
            return options
        }
    }
}

extension TakeOptions {
    func configureAudio(_ config: SCStreamConfiguration) {
        config.capturesAudio = sound
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = mic
        if mic { config.microphoneCaptureDeviceID = device }
    }
}

/// Captures screenshots and recordings directly at the selected preset size with ScreenCaptureKit,
/// so no full-size intermediate file is ever written to disk.
@MainActor
final class Recorder: NSObject, ObservableObject, SCRecordingOutputDelegate, SCContentSharingPickerObserver,
    SCStreamDelegate
{
    private struct Session {
        let stream: SCStream
        let output: SCRecordingOutput
        let url: URL
    }

    private var session: Session?
    private var pendingPicker: RecordingPicker?
    private var outline: NSWindow?
    private let sampleSink = SampleSink()
    var onFile: (URL, String, NSScreen?) -> Void = { _, _, _ in }
    var onText: (Data) -> Void = { _ in }
    var onRecovery: (URL) -> Void = { _ in }
    private let onEvent: (String) -> Void
    private let onStateChange: (Bool) -> Void

    init(onEvent: @escaping (String) -> Void, onStateChange: @escaping (Bool) -> Void) {
        self.onEvent = onEvent
        self.onStateChange = onStateChange
    }

    var isRecording: Bool {
        phase != .idle
    }

    // MARK: Content selection

    private func filter(for region: Region) async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw NSError(
                domain: "CaptureStudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Display not found"])
        }
        return Exclusion.filter(display: display, in: content)
    }

    func refreshExclusion() {
        guard isRecording, let source, source.style == .display, let display = source.includedDisplays.first
        else { return }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                self.source === source
            else { return }
            let filter = Exclusion.filter(display: display, in: content)
            self.source = filter
            try? await session?.stream.updateContentFilter(filter)
        }
    }

    private func configuration(source: CGRect?, pointSize: CGSize, scale: CGFloat, preset: Preset)
        -> SCStreamConfiguration
    {
        let fallbackSize = NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080)
        let safePointSize = (pointSize.width > 1 && pointSize.height > 1) ? pointSize : fallbackSize
        let safeScale = max(1, scale)
        let pixels = preset.fit(
            CGSize(width: safePointSize.width * safeScale, height: safePointSize.height * safeScale), even: true)

        let config = SCStreamConfiguration()
        if let source { config.sourceRect = source }
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(preset.fps))
        config.showsCursor = true
        config.captureResolution = .best
        return config
    }

    // MARK: Screenshot

    func screenshot(_ region: Region, text: Bool = false) {
        let preset = Preset.current
        Task {
            do {
                let captureFilter: SCContentFilter
                if let target = region.target {
                    captureFilter = SCContentFilter(desktopIndependentWindow: target)
                } else {
                    captureFilter = try await filter(for: region)
                }
                let size = region.rect.size
                let scale = region.screen.backingScaleFactor
                let config = configuration(
                    source: region.target == nil ? region.rect : nil, pointSize: size, scale: scale, preset: preset
                )
                config.showsCursor = false
                if text {
                    config.width = max(1, Int(size.width * scale))
                    config.height = max(1, Int(size.height * scale))
                }
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: captureFilter, configuration: config)
                if text {
                    onText(try await Self.png(image))
                } else {
                    try await save(image, screen: region.screen)
                }
            } catch { onEvent("Screenshot failed: \(error.localizedDescription)") }
        }
    }

    func publish(_ image: CGImage, screen: NSScreen) {
        Task {
            do { try await save(image, screen: screen) } catch {
                onEvent("Screenshot failed: \(error.localizedDescription)")
            }
        }
    }

    private func save(_ image: CGImage, screen: NSScreen) async throws {
        let data = try await Self.png(image)
        let staging = Output.staging.appendingPathComponent(UUID().uuidString + ".png")
        try Folders.ensureDirectory(Output.staging)
        try data.write(to: staging, options: .atomic)
        do {
            let file = try Output.publish(
                staging,
                to: Folders.output.appendingPathComponent("Capture \(Folders.timestamp()).png"),
                tag: Preset.current.id)
            onFile(file, "\(image.width) × \(image.height) · \(Shrink.formatBytes(Int64(data.count)))", screen)
        } catch { onRecovery(staging) }
    }

    private static func png(_ image: CGImage) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(
                dest, image, [kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
            return bytes as Data
        }.value
    }

    // MARK: Recording

    enum Phase: String {
        case idle = "Ready"
        case starting = "Starting"
        case live = "Recording"
        case paused = "Paused"
        case finishing = "Finishing"
    }
    enum End { case pause, save, discard, restart }
    @Published private(set) var phase = Phase.idle { didSet { onStateChange(isRecording) } }
    @Published private(set) var seconds = 0
    var clock: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    var resolution: String { Self.resolution(height: setup?.height) }

    static func resolution(height: Int?) -> String {
        guard let height, height > 0 else { return "—" }
        return "\(height)p"
    }

    var animationTime: TimeInterval {
        elapsed + (phase == .live ? max(0, ProcessInfo.processInfo.systemUptime - startTime) : 0)
    }
    var onDemo: (URL) -> Void = { _ in }
    private var ending = End.save
    private var source: SCContentFilter?
    private var setup: SCStreamConfiguration?
    private var preset = Preset.current
    private(set) var region: Region?
    private var parts = [URL]()
    private var samples = [PointerSample]()
    private var elapsed = 0.0
    private var tick: Timer?
    private var monitor: Any?
    private var startTime = 0.0
    private var lastDown = false

    func record(_ region: Region, options: TakeOptions) {
        guard !isRecording else { return }
        guard pendingPicker == nil else {
            onEvent("Finish choosing a recording source first.")
            return
        }
        self.region = region
        preset = .current
        Task {
            let resolvedOptions = await resolveAudioForTake(options)
            guard !isRecording else { return }
            phase = .starting
            do {
                source = try await filter(for: region)
                let config = configuration(
                    source: region.rect, pointSize: region.rect.size, scale: region.screen.backingScaleFactor,
                    preset: preset)
                config.showsCursor = !resolvedOptions.demo
                resolvedOptions.configureAudio(config)
                setup = config
                try await start()
            } catch { failed(error) }
        }
    }

    private func resolveAudioForTake(_ options: TakeOptions) async -> TakeOptions {
        guard options.mic else { return options }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        let authorized: Bool
        switch status {
        case .authorized:
            authorized = true
        case .notDetermined:
            authorized = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            authorized = false
        }
        let resolved = TakeOptions.resolveMicrophone(
            requested: true,
            deviceID: options.device,
            authorized: authorized
        )
        if resolved.shouldDisablePreference {
            UserDefaults.standard.set(false, forKey: CaptureKey.recordMic)
        }
        if let warning = resolved.warning {
            onEvent(warning)
        }
        var updated = options
        updated.mic = resolved.capture
        updated.device = resolved.deviceID ?? ""
        return updated
    }

    private func start() async throws {
        guard let source, let setup else { throw CocoaError(.fileNoSuchFile) }
        if setup.captureMicrophone {
            let authorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            let resolved = TakeOptions.resolveMicrophone(
                requested: true,
                deviceID: setup.microphoneCaptureDeviceID,
                authorized: authorized
            )
            setup.captureMicrophone = resolved.capture
            setup.microphoneCaptureDeviceID = resolved.deviceID
            if let warning = resolved.warning {
                onEvent(warning)
            }
        }
        phase = .starting
        ending = .save
        try Folders.ensureDirectory(Output.staging)
        let url = Movie.temp()
        let c = SCRecordingOutputConfiguration()
        c.outputURL = url
        c.outputFileType = .mp4
        c.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: c, delegate: self)
        let stream = SCStream(filter: source, configuration: setup, delegate: self)
        try stream.addStreamOutput(sampleSink, type: .screen, sampleHandlerQueue: .global(qos: .utility))
        try stream.addRecordingOutput(output)
        session = Session(stream: stream, output: output, url: url)
        if let region { showOutline(region) }
        try await stream.startCapture()
    }

    nonisolated func recordingOutputDidStartRecording(_ output: SCRecordingOutput) {
        let start = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            guard self.session?.output === output, self.phase == .starting else { return }
            self.startTime = start
            self.phase = .live
            let demo = self.setup?.showsCursor == false
            if demo {
                self.monitor = NSEvent.addGlobalMonitorForEvents(matching: [
                    .leftMouseDown, .rightMouseDown, .otherMouseDown,
                ]) { [weak owner = self] event in
                    owner?.sample(event)
                }
            }
            self.sample()
            let timer = Timer(timeInterval: demo ? 1 / 60 : 0.25, repeats: true) { [weak owner = self] _ in
                MainActor.assumeIsolated { owner?.sample() }
            }
            self.tick = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func sample(_ event: NSEvent? = nil) {
        guard phase == .live else { return }
        let time = elapsed + max(0, (event?.timestamp ?? ProcessInfo.processInfo.systemUptime) - startTime)
        if seconds != Int(time) {
            seconds = Int(time)
            onStateChange(true)
        }
        guard setup?.showsCursor == false, let region else { return }
        let mouse = event?.locationInWindow ?? NSEvent.mouseLocation
        let frame = region.screen.frame
        let r = region.rect
        let p = CGPoint(
            x: (mouse.x - frame.minX - r.minX) / r.width, y: (frame.maxY - mouse.y - r.minY) / r.height)
        let down = event != nil || NSEvent.pressedMouseButtons != 0
        let inside = (0...1).contains(p.x) && (0...1).contains(p.y)
        let click = down && !lastDown
        lastDown = down
        if !inside && samples.last?.visible == false { return }
        let shape: String?
        if inside, let cursor = NSCursor.currentSystem {
            if cursor == NSCursor.iBeam {
                shape = "text"
            } else if cursor == NSCursor.pointingHand {
                shape = "hand"
            } else if cursor == NSCursor.crosshair {
                shape = "precision"
            } else {
                shape = "arrow"
            }
        } else {
            shape = nil
        }
        samples.append(
            PointerSample(
                time: max(time, samples.last?.time ?? 0), point: inside ? p : .zero, pressed: down, click: click,
                visible: inside, shape: shape))
    }

    private func suspend() {
        tick?.invalidate()
        tick = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        hideOutline()
        lastDown = false
    }

    func pauseOrResume() {
        if phase == .live {
            stop(.pause)
        } else if phase == .paused {
            phase = .starting
            Task { do { try await start() } catch { failed(error) } }
        }
    }

    func stop(_ action: End = .save) {
        guard phase == .live || phase == .paused else { return }
        ending = action
        phase = .finishing
        suspend()
        Task {
            guard let active = session else {
                await finish()
                return
            }
            do { try await active.stream.stopCapture() } catch {
                if session?.output === active.output { failed(error) }
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.session?.stream === stream else { return }
            self.suspend()
            self.phase = .finishing
            // Give ScreenCaptureKit time to flush its final frames after a system stop.
            try? await Task.sleep(for: .seconds(5))
            if self.session?.stream === stream { self.failed(error) }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
        Task { @MainActor in
            guard let active = self.session, active.output === output else { return }
            self.suspend()
            self.session = nil
            self.phase = .finishing
            self.parts.append(active.url)
            let duration = (try? await AVURLAsset(url: active.url).load(.duration)) ?? output.recordedDuration
            if duration.seconds.isFinite { self.elapsed += duration.seconds }
            while let last = self.samples.last, last.time > self.elapsed { self.samples.removeLast() }
            await self.finish()
        }
    }

    private func finish() async {
        switch ending {
        case .pause:
            phase = .paused
        case .restart, .discard:
            for file in parts { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            clearParts()
            if ending == .discard {
                reset()
                return
            }
            do { try await start() } catch { failed(error) }
        case .save:
            do {
                let output = try await Movie.join(parts)
                for file in parts where file != output { try? FileManager.default.removeItem(at: file) }
                let screen = region?.screen
                let demo = setup?.showsCursor == false
                var file = output
                do {
                    file = try Output.publish(
                        output, to: Folders.output.appendingPathComponent("Capture \(Folders.timestamp()).mp4"),
                        tag: preset.id)
                } catch { onRecovery(output) }
                let duration = String(format: "%02d:%02d", Int(elapsed) / 60, Int(elapsed) % 60)
                if demo {
                    let points = samples
                    let finalFile = file
                    do { try await Task.detached { try LocalPath.store(points, for: finalFile) }.value } catch {
                        onEvent("Pointer track failed to save. Your clean recording is safe.")
                    }
                }
                reset()
                if file != output {
                    onFile(file, "\(duration) · \(Shrink.formatBytes(Shrink.fileSize(file)))", screen)
                }
                if demo { onDemo(file) }
            } catch { failed(error) }
        }
    }

    private func clearParts() {
        parts = []
        samples = []
        elapsed = 0
        seconds = 0
    }

    private func reset() {
        suspend()
        session = nil
        source = nil
        setup = nil
        region = nil
        clearParts()
        phase = .idle
    }

    private func failed(_ error: Error) {
        let saved = parts + (session.map { [$0.url] } ?? [])
        if let stream = session?.stream { Task { try? await stream.stopCapture() } }
        reset()
        for file in saved where Shrink.fileSize(file) > 0 { onRecovery(file) }
        onEvent("Recording failed. \(error.localizedDescription)")
    }

    nonisolated func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in if self.session?.output === output { self.failed(error) } }
    }

    func recordWithSystemPicker(_ request: RecordingPicker) {
        guard !isRecording else {
            onEvent("A recording is already active")
            return
        }
        guard pendingPicker == nil else {
            onEvent("Finish choosing a recording source first.")
            return
        }
        pendingPicker = request
        let picker = SCContentSharingPicker.shared
        var pickerConfig = SCContentSharingPickerConfiguration()
        pickerConfig.allowedPickerModes = request.modes
        pickerConfig.allowsChangingSelectedContent = false
        pickerConfig.excludedWindowIDs = Exclusion.windowIDs.map { Int($0) }
        picker.defaultConfiguration = pickerConfig
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    private func finishPicking(_ picker: SCContentSharingPicker) -> RecordingPicker? {
        defer { pendingPicker = nil }
        picker.remove(self)
        picker.isActive = false
        return pendingPicker
    }

    nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
    ) {
        Task { @MainActor in
            guard let request = self.finishPicking(picker), !self.isRecording else { return }
            guard let options = request.options(for: filter.style) else {
                self.onEvent("Choose a window or app to record.")
                return
            }
            let resolvedOptions = await self.resolveAudioForTake(options)
            guard !self.isRecording else { return }
            self.phase = .starting
            let preset = Preset.current
            let config = self.configuration(
                source: nil,
                pointSize: filter.contentRect.size,
                scale: CGFloat(filter.pointPixelScale),
                preset: preset
            )
            resolvedOptions.configureAudio(config)
            do {
                self.source = try await self.excludingStudio(filter)
                self.setup = config
                self.preset = preset
                try await self.start()
            } catch {
                self.failed(error)
            }
        }
    }

    // The picker's display filter would record the studio's own controls, so a display pick is rebuilt with the studio exclusion.
    private func excludingStudio(_ filter: SCContentFilter) async throws -> SCContentFilter {
        guard filter.style == .display, let picked = filter.includedDisplays.first else { return filter }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let current = content.displays.first(where: { $0.displayID == picked.displayID }) else { return filter }
        return Exclusion.filter(display: current, in: content)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            guard self.finishPicking(picker) != nil else { return }
            self.onEvent("Picker cancelled")
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            guard self.finishPicking(.shared) != nil else { return }
            self.onEvent("Picker failed: \(error.localizedDescription)")
        }
    }

    // MARK: Outline around the recorded region, hidden from capture

    private func showOutline(_ region: Region) {
        hideOutline()
        let frame = region.screen.frame
        let cocoa = CGRect(
            x: frame.minX + region.rect.minX - 2,
            y: frame.maxY - region.rect.maxY - 2,
            width: region.rect.width + 4,
            height: region.rect.height + 4
        )
        let window = OutlineWindow(contentRect: cocoa, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView(frame: CGRect(origin: .zero, size: cocoa.size))
        view.wantsLayer = true
        view.layer?.borderColor = NSColor.systemRed.cgColor
        view.layer?.borderWidth = 2
        window.contentView = view
        window.orderFrontRegardless()
        outline = window
    }

    private func hideOutline() {
        outline?.orderOut(nil)
        outline = nil
    }
}

private final class OutlineWindow: NSWindow, StudioOwned {}
