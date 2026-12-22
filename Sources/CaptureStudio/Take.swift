import AVFoundation
import CryptoKit
import CaptureCore
import SwiftUI

struct TakeOptions: Equatable {
    var demo = false
    var mic = false
    var sound = false
    var device = ""

    static func defaultAudioDeviceID() -> String? {
        guard let device = AVCaptureDevice.default(for: .audio), device.isConnected else { return nil }
        return device.uniqueID
    }

    static func isAudioDeviceConnected(_ id: String) -> Bool {
        AVCaptureDevice(uniqueID: id)?.isConnected == true
    }

    static func shortcutDefaults(
        from defaults: UserDefaults = .standard,
        defaultDevice: () -> String = { defaultAudioDeviceID() ?? "" },
        isConnected: (String) -> Bool = isAudioDeviceConnected
    ) -> TakeOptions {
        let sound = defaults.object(forKey: CaptureKey.recordSound) as? Bool ?? CaptureKey.recordSoundDefault
        let mic = defaults.object(forKey: CaptureKey.recordMic) as? Bool ?? CaptureKey.recordMicDefault
        let saved = defaults.string(forKey: CaptureKey.recordMicDevice) ?? ""
        let device: String
        if !mic {
            device = ""
        } else if !saved.isEmpty, isConnected(saved) {
            device = saved
        } else {
            device = defaultDevice()
        }
        return TakeOptions(demo: false, mic: mic, sound: sound, device: device)
    }

    struct ResolvedMicrophone: Equatable {
        var capture: Bool
        var deviceID: String?
        var warning: String?
        var shouldDisablePreference: Bool = false
    }

    static func resolveMicrophone(
        requested: Bool,
        deviceID: String?,
        authorized: Bool,
        defaultDevice: () -> String? = defaultAudioDeviceID,
        isConnected: (String) -> Bool = isAudioDeviceConnected
    ) -> ResolvedMicrophone {
        guard requested else {
            return ResolvedMicrophone(capture: false, deviceID: nil, warning: nil)
        }
        guard authorized else {
            return ResolvedMicrophone(
                capture: false,
                deviceID: nil,
                warning: "Microphone access not granted — recording without mic.",
                shouldDisablePreference: true
            )
        }
        if let deviceID, !deviceID.isEmpty, isConnected(deviceID) {
            return ResolvedMicrophone(capture: true, deviceID: deviceID, warning: nil)
        }
        if let fallback = defaultDevice(), !fallback.isEmpty {
            return ResolvedMicrophone(capture: true, deviceID: fallback, warning: nil)
        }
        return ResolvedMicrophone(
            capture: false,
            deviceID: nil,
            warning: "No microphone connected — recording without mic."
        )
    }

    func saveAudio(to defaults: UserDefaults = .standard) {
        defaults.set(sound, forKey: CaptureKey.recordSound)
        defaults.set(mic, forKey: CaptureKey.recordMic)
        if !device.isEmpty {
            defaults.set(device, forKey: CaptureKey.recordMicDevice)
        }
    }
}

enum LocalPath {
    private static func path(_ file: URL) throws -> URL {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        hash.update(data: try handle.read(upToCount: 65536) ?? Data())
        let length = try handle.seekToEnd()
        try handle.seek(toOffset: length - min(length, 65536))
        hash.update(data: try handle.read(upToCount: 65536) ?? Data())
        let name = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return Output.pointers.appendingPathComponent("\(name).json")
    }
    static func store(_ samples: [PointerSample], for file: URL) throws {
        let url = try path(file)
        try Folders.ensureDirectory(url.deletingLastPathComponent())
        try JSONEncoder().encode(samples).write(to: url, options: .atomic)
    }
    static func read(_ file: URL) -> [PointerSample] {
        (try? JSONDecoder().decode([PointerSample].self, from: Data(contentsOf: path(file)))) ?? []
    }
    static func delete(_ file: URL) { try? FileManager.default.removeItem(at: path(file)) }
}

private final class Meter: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "com.ochi.capture.mic")
    private var current: AVCaptureSession?
    @Published var value = 0.0
    @Published var error = ""
    func monitor(_ device: AVCaptureDevice?) {
        value = 0
        error = ""
        queue.async { [self] in
            current?.stopRunning()
            current = nil
            guard let device else { return }
            let session = AVCaptureSession()
            let output = AVCaptureAudioDataOutput()
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input),
                session.canAddOutput(output)
            else {
                DispatchQueue.main.async { self.error = "Microphone unavailable" }
                return
            }
            session.addInput(input)
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: queue)
            current = session
            session.startRunning()
        }
    }
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        let db = connection.audioChannels.first?.averagePowerLevel ?? -80
        DispatchQueue.main.async { self.value = min(1, max(0, Double(db + 55) / 55)) }
    }
}

struct RecordingSetup: View {
    let app: CaptureStudio
    @State private var options: TakeOptions
    @State private var windowOrApp = false
    @State private var appSound: Bool
    @State private var devices = [AVCaptureDevice]()
    @StateObject private var meter = Meter()
    @State private var permitted = false

    init(app: CaptureStudio) {
        self.app = app
        let saved = TakeOptions.shortcutDefaults(from: app.defaults)
        _options = State(initialValue: saved)
        _appSound = State(initialValue: saved.sound)
    }

    private var pickingApp: Bool { windowOrApp && !options.demo }

    private var actionTitle: String {
        if pickingApp { return "Choose Window or App…" }
        return options.demo ? "Select Demo Area" : "Select Recording Area"
    }

    private func selectSource() {
        guard !app.recorder.isRecording else {
            app.toast("Finish the current take first.")
            return
        }
        let usePicker = pickingApp
        var take = options
        if usePicker { take.sound = appSound }
        take.saveAudio(to: app.defaults)
        app.windows["Recording Options"]?.close()
        if usePicker {
            app.systemPicker(.windowOrApp(take))
        } else {
            app.capture(take.demo ? .demo : .record, options: take)
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Picker("Recording mode", selection: $options.demo) {
                Text("Quick").tag(false)
                Text("Demo").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            Text(
                options.demo
                    ? "Save a clean video and an editable pointer track on this Mac."
                    : "Record with your cursor directly in the MP4."
            )
            .frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
            Divider()
            if !options.demo {
                HStack {
                    Text("Video")
                    Spacer()
                    Picker("Video", selection: $windowOrApp) {
                        Text("Area or Display").tag(false)
                        Text("Window or App").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: pickingApp ? $appSound : $options.sound) {
                    Text(pickingApp ? "App sound" : "Mac sound").frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(pickingApp
                    ? "Includes sound from all windows of the selected app."
                    : "Includes sound from other apps, even outside the area.")
                    .font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle(isOn: $options.mic) {
                Text("Microphone").frame(maxWidth: .infinity, alignment: .leading)
            }
            if options.mic {
                if permitted {
                    Picker("Input", selection: $options.device) {
                        ForEach(devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                    ProgressView(value: meter.value).accessibilityLabel("Microphone level")
                    if !meter.error.isEmpty { Text(meter.error).foregroundStyle(.red) }
                } else {
                    Button("Allow microphone in System Settings") {
                        NSWorkspace.shared.open(
                            URL(
                                string:
                                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
            }
            Spacer()
            Label(
                pickingApp ? "Recording starts when you choose a window or app."
                    : "Drag for an area. Click for the whole display.",
                systemImage: pickingApp ? "macwindow" : "viewfinder"
            ).font(.callout).foregroundStyle(.secondary)
            Button(actionTitle, action: selectSource)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(options.mic && (!permitted || options.device.isEmpty || !meter.error.isEmpty))
        }.toggleStyle(.switch).padding(22).frame(minWidth: 400, minHeight: 400)
            .task(id: options.mic) {
                if !options.mic {
                    meter.monitor(nil)
                    return
                }
                permitted = await AVCaptureDevice.requestAccess(for: .audio)
                guard !Task.isCancelled, permitted else { return }
                devices =
                    AVCaptureDevice.DiscoverySession(
                        deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
                    ).devices
                if !devices.contains(where: { $0.uniqueID == options.device }) {
                    options.device = AVCaptureDevice.default(for: .audio)?.uniqueID ?? devices.first?.uniqueID ?? ""
                }
                monitor()
            }.onChange(of: options.device) { monitor() }.onDisappear { meter.monitor(nil) }
    }
    private func monitor() {
        meter.monitor(devices.first { $0.uniqueID == options.device })
    }
}

struct TakeHUD: View {
    let app: CaptureStudio
    @ObservedObject var recorder: Recorder
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func initialFrame(display: CGRect, cameraHeight: CGFloat) -> CGRect {
        let size = RecordingFace.size
        return CGRect(
            x: display.midX - size.width / 2, y: display.maxY - cameraHeight - size.height,
            width: size.width, height: size.height)
    }

    var body: some View {
        let live = recorder.phase == .live
        let paused = recorder.phase == .paused
        let controls = paused || (live && hovering)
        ZStack {
            if live && !controls {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { _ in
                    RecordingFace(.video, time: recorder.animationTime)
                }
            }
            HStack(spacing: 6) {
                Circle().fill(live ? Color.red : Color.orange).frame(width: 8, height: 8)
                Text(recorder.clock)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(width: 38, alignment: .leading)
                Spacer()
                if !controls {
                    HStack(spacing: 4) {
                        if recorder.phase == .finishing {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                        }
                        Text(live ? recorder.resolution : (recorder.phase == .finishing ? "Saving…" : recorder.phase.rawValue))
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(minWidth: 35)
                    .padding(.horizontal, 4)
                    .frame(height: 16)
                    .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .padding(.horizontal, 14)
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            buttons
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 10)
                .opacity(controls ? 1 : 0)
                .allowsHitTesting(controls)
                .disabled(!live && !paused)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14))
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button {
                recorder.pauseOrResume()
            } label: {
                Image(systemName: recorder.phase == .paused ? "play.fill" : "pause.fill")
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .help(recorder.phase == .paused ? "Resume" : "Pause")
            Button {
                app.stop()
            } label: {
                Image(systemName: "stop.circle.fill").font(.title2).foregroundStyle(.red)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }.help("Stop and save")
            Menu {
                Button("Restart…") { confirm(.restart) }
                Button("Discard…") { confirm(.discard) }
            } label: {
                Image(systemName: "ellipsis")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func confirm(_ end: Recorder.End) {
        let dialog = NSAlert()
        dialog.messageText = end == .restart ? "Restart this recording?" : "Discard this recording?"
        dialog.informativeText = "The current take will move to Trash."
        dialog.addButton(withTitle: "Cancel")
        dialog.addButton(withTitle: end == .restart ? "Restart" : "Discard")
        if dialog.runModal() == .alertSecondButtonReturn { recorder.stop(end) }
    }
}

extension CaptureStudio {
    func recordingSetup() { show("Recording Options", .init(width: 430, height: 420), RecordingSetup(app: self)) }
    func updateHUD() {
        defer { refresh() }
        guard recorder.isRecording else {
            for window in huds.values { window.orderOut(nil) }
            huds.removeAll()
            return
        }
        let screens = NSScreen.screens
        let liveIDs = Set(screens.map { Region(screen: $0, rect: .zero).displayID })
        for (id, window) in huds where !liveIDs.contains(id) {
            window.orderOut(nil)
            huds.removeValue(forKey: id)
        }
        var added = false
        for screen in screens {
            let id = Region(screen: screen, rect: .zero).displayID
            let frame = TakeHUD.initialFrame(display: screen.frame, cameraHeight: screen.safeAreaInsets.top)
            if let existing = huds[id] {
                if !existing.isVisible {
                    existing.setFrameOrigin(frame.origin)
                    existing.orderFrontRegardless()
                }
                continue
            }
            let window = panel(TakeHUD(app: self, recorder: recorder), size: frame.size)
            window.hasShadow = false
            window.isMovableByWindowBackground = true
            window.setFrameOrigin(frame.origin)
            window.orderFrontRegardless()
            huds[id] = window
            added = true
        }
        if added { recorder.refreshExclusion() }
    }
}
