import AVFoundation
import AppKit
import ScreenCaptureKit
import CaptureCore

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

/// Captures screenshots and recordings directly at the selected preset size and bitrate with ScreenCaptureKit
/// and a hardware VideoToolbox `AVAssetWriter`, so recordings finish in milliseconds with zero re-muxing.
@MainActor
final class Recorder: NSObject, ObservableObject, SCContentSharingPickerObserver, SCStreamDelegate
{
    private var stream: SCStream?
    private var writer: StreamWriter?
    private var pendingPicker: RecordingPicker?
    private var outline: NSWindow?
    var onFinishing: (_ pendingID: UUID, _ thumbnailPNG: Data?) -> Void = { _, _ in }
    var onFinishFailed: (_ pendingID: UUID) -> Void = { _ in }
    var onFile: (_ url: URL, _ detail: String, _ screen: NSScreen?, _ pendingID: UUID?, _ thumbnailPNG: Data?) -> Void = { _, _, _, _, _ in }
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
            try? await stream?.updateContentFilter(filter)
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
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.sampleRate = Int(RealtimeAudioMixer.sampleRate)
        config.channelCount = RealtimeAudioMixer.channelCount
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
            onFile(file, "\(image.width) × \(image.height) · \(Shrink.formatBytes(Int64(data.count)))", screen, nil, nil)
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

    private func start(resuming: Bool = false) async throws {
        guard let source, let setup else { throw CocoaError(.fileNoSuchFile) }
        if !resuming, setup.captureMicrophone {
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

        let activeWriter: StreamWriter
        if resuming, let existing = writer {
            existing.resume()
            activeWriter = existing
        } else {
            try Folders.ensureDirectory(Output.staging)
            let url = Movie.temp()
            let writerConfig = StreamWriter.Configuration(
                url: url,
                width: setup.width,
                height: setup.height,
                fps: preset.fps,
                videoKbps: preset.videoKbps,
                capturesSystemAudio: setup.capturesAudio,
                capturesMicrophone: setup.captureMicrophone
            )
            activeWriter = try StreamWriter(config: writerConfig)
            writer = activeWriter
        }

        let newStream = SCStream(filter: source, configuration: setup, delegate: self)
        try newStream.addStreamOutput(activeWriter, type: .screen, sampleHandlerQueue: activeWriter.queue)
        if setup.capturesAudio {
            try newStream.addStreamOutput(activeWriter, type: .audio, sampleHandlerQueue: activeWriter.queue)
        }
        if setup.captureMicrophone {
            try newStream.addStreamOutput(activeWriter, type: .microphone, sampleHandlerQueue: activeWriter.queue)
        }
        stream = newStream
        if let region { showOutline(region) }
        try await newStream.startCapture()
        beginLiveClock()
    }

    private func beginLiveClock() {
        guard phase == .starting else { return }
        startTime = ProcessInfo.processInfo.systemUptime
        phase = .live
        let demo = setup?.showsCursor == false
        if demo {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [
                .leftMouseDown, .rightMouseDown, .otherMouseDown,
            ]) { [weak owner = self] event in
                owner?.sample(event)
            }
        }
        sample()
        let timer = Timer(timeInterval: demo ? 1 / 60 : 0.25, repeats: true) { [weak owner = self] _ in
            MainActor.assumeIsolated { owner?.sample() }
        }
        tick = timer
        RunLoop.main.add(timer, forMode: .common)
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
            Task { do { try await start(resuming: true) } catch { failed(error) } }
        }
    }

    func stop(_ action: End = .save) {
        guard phase == .live || phase == .paused else { return }
        let wasLive = phase == .live
        if wasLive {
            elapsed += max(0, ProcessInfo.processInfo.systemUptime - startTime)
        }
        ending = action
        phase = .finishing
        suspend()

        let activeStream = stream
        stream = nil

        if action == .pause {
            writer?.pause()
            Task {
                if let activeStream { try? await activeStream.stopCapture() }
                if self.phase == .finishing, self.ending == .pause {
                    self.phase = .paused
                }
            }
            return
        }

        let activeWriter = writer
        writer = nil

        if action == .discard || action == .restart {
            Task {
                if let activeStream { try? await activeStream.stopCapture() }
                activeWriter?.cancel()
                clearRecordingState()
                if action == .discard {
                    reset()
                } else {
                    do { try await start() } catch { failed(error) }
                }
            }
            return
        }

        // .save: show the processing card with its live-captured thumbnail immediately,
        // stop capture, finalize the MP4 (~50-200ms), and publish atomically.
        let pendingID = UUID()
        let initialThumb = activeWriter?.currentThumbnailPNG()
        onFinishing(pendingID, initialThumb)

        let screen = region?.screen
        let demo = setup?.showsCursor == false
        let currentPreset = preset
        let recordedPoints = samples
        let fallbackDuration = elapsed

        Task {
            do {
                if let activeStream {
                    try? await activeStream.stopCapture()
                }
                guard let activeWriter else { throw StreamWriter.WriterError.noFramesCaptured }
                let result = try await activeWriter.finish()
                let totalDuration = result.duration > 0 ? result.duration : fallbackDuration
                let durationLabel = String(format: "%02d:%02d", Int(totalDuration) / 60, Int(totalDuration) % 60)

                var file = result.url
                var published = false
                do {
                    file = try Output.publish(
                        result.url,
                        to: Folders.recordings.appendingPathComponent("Capture \(Folders.timestamp()).mp4"),
                        tag: currentPreset.id)
                    published = true
                } catch {
                    onRecovery(result.url)
                }

                if demo {
                    let finalFile = file
                    let trimmedPoints = recordedPoints.filter { $0.time <= totalDuration }
                    do { try await Task.detached { try LocalPath.store(trimmedPoints, for: finalFile) }.value } catch {
                        onEvent("Pointer track failed to save. Your clean recording is safe.")
                    }
                }

                reset()
                if published {
                    onFile(
                        file,
                        "\(durationLabel) · \(Shrink.formatBytes(Shrink.fileSize(file)))",
                        screen,
                        pendingID,
                        result.thumbnailPNG ?? initialThumb
                    )
                    if demo { onDemo(file) }
                } else {
                    onFinishFailed(pendingID)
                }
            } catch {
                onFinishFailed(pendingID)
                failed(error)
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            if self.phase == .live {
                // System stopped capture (e.g. recorded window closed): save what we captured so far.
                self.stop(.save)
            } else {
                self.failed(error)
            }
        }
    }

    private func clearRecordingState() {
        samples = []
        elapsed = 0
        seconds = 0
    }

    private func reset() {
        suspend()
        stream = nil
        writer = nil
        source = nil
        setup = nil
        region = nil
        clearRecordingState()
        phase = .idle
    }

    private func failed(_ error: Error) {
        let activeStream = stream
        let activeWriter = writer
        stream = nil
        writer = nil
        if let activeStream { Task { try? await activeStream.stopCapture() } }
        if let activeWriter {
            let staging = activeWriter.url
            activeWriter.cancel()
            if Shrink.fileSize(staging) > 0 { onRecovery(staging) }
        }
        reset()
        onEvent("Recording failed. \(error.localizedDescription)")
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
