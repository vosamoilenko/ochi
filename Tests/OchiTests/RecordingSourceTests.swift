import CaptureCore
import Foundation
import ScreenCaptureKit
import Testing

@testable import CaptureStudio

@Suite struct RecordingSourceTests {
    @Test @MainActor func controlsFollowTheDisplayEdgeAndClearTheCamera() {
        let external = CGRect(x: -2560, y: 55, width: 2560, height: 1440)
        let controls = TakeHUD.initialFrame(display: external, cameraHeight: 0)
        #expect(controls.maxY == external.maxY)
        #expect(controls.midX == external.midX)
        #expect(controls.size == CGSize(width: 238, height: 32))

        let laptop = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let belowCamera = TakeHUD.initialFrame(display: laptop, cameraHeight: 32)
        #expect(belowCamera.maxY == laptop.maxY - 32)
        #expect(belowCamera.midX == laptop.midX)
    }

    @Test @MainActor func theBadgeUsesTheConfiguredOutputHeight() {
        #expect(Recorder.resolution(height: nil) == "—")
        #expect(Recorder.resolution(height: 0) == "—")
        #expect(Recorder.resolution(height: 1080) == "1080p")
        #expect(Recorder.resolution(height: 824) == "824p")
    }

    @Test @MainActor func viewfinderLeavesRoomForReadoutsAndContainsTheEyes() throws {
        for step in 0...300 {
            let pose = RecordingFace.pose(.video, at: Double(step) / 30, reduced: false)
            let finder = try #require(pose.finder)
            #expect(finder.minX > 66 && finder.maxX < 181)
            #expect(finder.minY > 0 && finder.maxY < 32)
            #expect(abs(119 + pose.offset.x - finder.midX) + pose.spacing + 4 < finder.width / 2)
        }
        let still = RecordingFace.pose(.video, at: 1.2, reduced: true)
        #expect(still.offset == .zero)
        #expect(still.blink == 0)
    }

    @Test(arguments: [SCShareableContentStyle.window, .application])
    func appSoundAndHeadset(_ style: SCShareableContentStyle) throws {
        let picker = RecordingPicker.windowOrApp(TakeOptions(mic: true, sound: true, device: "headset"))
        let config = SCStreamConfiguration()
        try #require(picker.options(for: style)).configureAudio(config)
        #expect(config.capturesAudio)
        #expect(config.excludesCurrentProcessAudio)
        #expect(config.captureMicrophone)
        #expect(config.microphoneCaptureDeviceID == "headset")
    }

    @Test func appPickerRejectsBroaderSources() {
        let picker = RecordingPicker.windowOrApp(TakeOptions(sound: true))
        #expect(picker.modes == [.singleWindow, .singleApplication])
        #expect(picker.options(for: .display) == nil)
        #expect(picker.options(for: .none) == nil)
    }

    @Test func micAndPlaybackAreIndependent() {
        for mic in [true, false] {
            let config = SCStreamConfiguration()
            TakeOptions(mic: mic, sound: !mic, device: "headset").configureAudio(config)
            #expect(config.capturesAudio == !mic)
            #expect(config.captureMicrophone == mic)
            #expect(config.microphoneCaptureDeviceID == (mic ? "headset" : nil))
        }
    }

    @Test func shortcutOffersDisplayAndCarriesAudioOptions() throws {
        let picker = RecordingPicker.shortcut(TakeOptions(mic: true, sound: true, device: "headset"))
        #expect(picker.modes == [.singleWindow, .singleApplication, .singleDisplay])
        for style in [SCShareableContentStyle.window, .application, .display] {
            let config = SCStreamConfiguration()
            try #require(picker.options(for: style)).configureAudio(config)
            #expect(config.capturesAudio)
            #expect(config.excludesCurrentProcessAudio)
            #expect(config.captureMicrophone)
            #expect(config.microphoneCaptureDeviceID == "headset")
        }
    }

    @Test func shortcutDefaultsRecordSoundAndMicByDefaultAndResolveSavedMic() throws {
        let suiteName = "RecordingSourceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = TakeOptions.shortcutDefaults(
            from: defaults, defaultDevice: { "built-in" }, isConnected: { _ in true })
        #expect(initial == TakeOptions(demo: false, mic: true, sound: true, device: "built-in"))

        TakeOptions(mic: false, sound: true, device: "").saveAudio(to: defaults)
        let micOff = TakeOptions.shortcutDefaults(
            from: defaults, defaultDevice: { "built-in" }, isConnected: { _ in true })
        #expect(micOff == TakeOptions(demo: false, mic: false, sound: true, device: ""))

        TakeOptions(mic: true, sound: false, device: "usb-mic").saveAudio(to: defaults)
        let saved = TakeOptions.shortcutDefaults(
            from: defaults, defaultDevice: { "built-in" }, isConnected: { $0 == "usb-mic" })
        #expect(saved == TakeOptions(demo: false, mic: true, sound: false, device: "usb-mic"))

        let fallback = TakeOptions.shortcutDefaults(
            from: defaults, defaultDevice: { "built-in" }, isConnected: { _ in false })
        #expect(fallback == TakeOptions(demo: false, mic: true, sound: false, device: "built-in"))
    }

    @Test func resolveMicrophoneFallsBackGracefullyWhenDeniedOrDisconnected() {
        let off = TakeOptions.resolveMicrophone(
            requested: false, deviceID: "usb-mic", authorized: true,
            defaultDevice: { "built-in" }, isConnected: { _ in true })
        #expect(off == .init(capture: false, deviceID: nil, warning: nil))

        let denied = TakeOptions.resolveMicrophone(
            requested: true, deviceID: "usb-mic", authorized: false,
            defaultDevice: { "built-in" }, isConnected: { _ in true })
        #expect(denied.capture == false)
        #expect(denied.deviceID == nil)
        #expect(denied.warning != nil)
        #expect(denied.shouldDisablePreference == true)

        let preferred = TakeOptions.resolveMicrophone(
            requested: true, deviceID: "usb-mic", authorized: true,
            defaultDevice: { "built-in" }, isConnected: { $0 == "usb-mic" })
        #expect(preferred == .init(capture: true, deviceID: "usb-mic", warning: nil, shouldDisablePreference: false))

        let fallback = TakeOptions.resolveMicrophone(
            requested: true, deviceID: "usb-mic", authorized: true,
            defaultDevice: { "built-in" }, isConnected: { _ in false })
        #expect(fallback == .init(capture: true, deviceID: "built-in", warning: nil, shouldDisablePreference: false))

        let noneConnected = TakeOptions.resolveMicrophone(
            requested: true, deviceID: "usb-mic", authorized: true,
            defaultDevice: { nil }, isConnected: { _ in false })
        #expect(noneConnected.capture == false)
        #expect(noneConnected.deviceID == nil)
        #expect(noneConnected.warning != nil)
        #expect(noneConnected.shouldDisablePreference == false)
    }
}
