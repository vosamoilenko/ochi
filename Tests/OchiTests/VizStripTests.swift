import CoreGraphics
import Foundation
import Metal
import Testing

@testable import CaptureStudio
@testable import Ochi

@MainActor
@Suite("The recording strip") struct VizStripTests {
    // MARK: The tape

    @Test func theTapeAdvancesOnItsOwnTickNotOnFrames() {
        var slow = VizTape()
        for _ in 0..<30 { slow.push(env: 0.5, dt: 1.0 / 30) }

        var fast = VizTape()
        for _ in 0..<120 { fast.push(env: 0.5, dt: 1.0 / 120) }

        #expect(slow.count == 30)
        #expect(fast.count == 30)
        #expect(abs(slow.frac - fast.frac) < 0.001)
    }

    @Test func aPartialTickBecomesSubPixelTravel() {
        var tape = VizTape()
        tape.push(env: 0.8, dt: VizTape.tick / 2)
        #expect(tape.count == 0)
        #expect(abs(tape.frac - 0.5) < 0.001)
    }

    @Test func theNewestSampleIsAtTheFront() {
        var tape = VizTape()
        tape.push(env: 0.2, dt: VizTape.tick)
        tape.push(env: 0.9, dt: VizTape.tick)
        #expect(tape.env[0] == 0.9)
        #expect(tape.env[1] == 0.2)
        #expect(tape.env.count == VizTape.length)
    }

    @Test func aLongGapDoesNotReplayEveryTickItMissed() {
        var tape = VizTape()
        tape.push(env: 0.5, dt: 60)
        #expect(tape.count <= 8)
    }

    @Test func clearingLeavesNoHistory() {
        var tape = VizTape()
        for _ in 0..<40 { tape.push(env: 1, dt: VizTape.tick) }
        tape.clear()
        #expect(tape.count == 0)
        #expect(tape.env.allSatisfy { $0 == 0 })
        #expect(tape.signal.allSatisfy { $0 == 0 })
    }

    // MARK: The envelope

    @Test func theEnvelopeRisesFasterThanItFalls() {
        let model = VizStripWindowController.Model(settings: VizSettings())
        model.step(dt: 1.0 / 60, level: 1)
        let risen = model.env
        model.step(dt: 1.0 / 60, level: 0)
        let fallen = risen - model.env
        #expect(risen > 0.3)
        #expect(fallen < risen)
    }

    @Test func theEnvelopeIsFrameRateIndependent() {
        let slow = VizStripWindowController.Model(settings: VizSettings())
        for _ in 0..<60 { slow.step(dt: 1.0 / 60, level: 0.8) }
        let fast = VizStripWindowController.Model(settings: VizSettings())
        for _ in 0..<120 { fast.step(dt: 1.0 / 120, level: 0.8) }
        #expect(abs(slow.env - fast.env) < 0.01)
    }

    @Test func gainCannotDriveTheEnvelopePastOne() {
        var settings = VizSettings()
        settings.gain = VizSettings.gainRange.upperBound
        let model = VizStripWindowController.Model(settings: settings)
        for _ in 0..<120 { model.step(dt: 1.0 / 60, level: 1) }
        #expect(model.env <= 1.0001)
    }

    // MARK: Which surface takes the recording

    @Test func theStripTakesTheRecordingFromThePill() {
        typealias Pill = TranscribePillController
        #expect(
            Pill.reaction(
                from: .idle, to: .recording(live: ""),
                steppedAside: false, stripOwnsRun: true
            ) == .stepAside
        )
        #expect(
            Pill.reaction(
                from: .idle, to: .recording(live: ""),
                steppedAside: false, stripOwnsRun: false
            ) == .show
        )
    }

    @Test func theStripKeepsTheWholeRunItStarted() {
        typealias Pill = TranscribePillController
        #expect(
            Pill.reaction(
                from: .recording(live: ""), to: .transcribing,
                steppedAside: true, stripOwnsRun: true
            ) == .nothing
        )
        #expect(
            Pill.reaction(
                from: .recording(live: ""),
                to: .downloading(what: "Parakeet", fraction: 0.2),
                steppedAside: true, stripOwnsRun: true
            ) == .nothing
        )
        #expect(
            Pill.reaction(
                from: .recording(live: ""), to: .failed("no microphone"),
                steppedAside: true, stripOwnsRun: true
            ) == .nothing
        )
    }

    @Test func theEyesReactToSpeechAndRespectReducedMotion() {
        let listening = RecordingFace.Mode.listening(level: 0.96, onset: 0.7)
        let loud = RecordingFace.pose(listening, at: 1, reduced: false)
        let rest = RecordingFace.pose(.listening(level: 0, onset: 0), at: 1, reduced: false)
        #expect(loud.offset.y < rest.offset.y)
        #expect(loud.smile > rest.smile)
        #expect(loud.finder == nil)
        let still = RecordingFace.pose(listening, at: 1, reduced: true)
        #expect(still.offset == .zero)
        #expect(still.smile == 0)
    }

    @Test func bothIndicatorsStayVisibleDuringSimultaneousRecordings() {
        let screen = CGRect(x: -2560, y: 55, width: 2560, height: 1440)
        let video = TakeHUD.initialFrame(display: screen, cameraHeight: 0)
        let audio = VizStripWindowController.avoidingVideo(video, video: video, screen: screen)
        #expect(!audio.intersects(video))
        #expect(audio.maxY == screen.maxY)
        #expect(screen.contains(audio))
        #expect(VizStripWindowController.avoidingVideo(video, video: nil, screen: screen) == video)
    }

    @Test func selectingTheWaveformRestoresItsSizeAndPalette() throws {
        var settings = VizSettings()
        settings.height = 43
        settings.palette = .paper
        #expect(VizStrip.size(settings: settings, stripWidth: 180) == ExposureStrip.size)
        settings.indicator = .waveform
        let saved = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(VizSettings.self, from: saved)
        #expect(restored == settings)
        #expect(VizStrip.size(settings: restored, stripWidth: 180) == CGSize(width: 180, height: 43))
    }

    @Test(arguments: VizIndicator.allCases)
    func captionsGrowDownwardOnlyWhileThereAreWords(_ indicator: VizIndicator) {
        var settings = VizSettings()
        settings.indicator = indicator
        let model = VizStripWindowController.Model(settings: settings)
        model.updateCaption(for: .recording(live: ""))
        #expect(model.captionHeight == 0)
        model.updateCaption(for: .recording(live: "one"))
        let height = model.captionHeight
        #expect(height > 0)
        model.updateCaption(for: .recording(live: "one two"))
        #expect(model.caption == "one two")
        #expect(model.captionHeight == height)
        for state in [TranscribeSession.State.idle, .transcribing, .failed("failed"),
                      .downloading(what: "speech model", fraction: 0.1)] {
            model.updateCaption(for: .recording(live: "last word"))
            model.updateCaption(for: state)
            #expect(model.caption.isEmpty)
            #expect(model.captionHeight == 0)
        }
    }

    @Test func promptsAndPrivacyTakePrecedenceOverTheCaption() throws {
        let model = VizStripWindowController.Model(settings: VizSettings())
        let state = TranscribeSession.State.recording(live: "the latest words")
        model.content = .message("Starting microphone…")
        model.updateCaption(for: state)
        #expect(model.caption.isEmpty)
        model.content = .audio
        model.asksCancel = true
        model.updateCaption(for: state)
        #expect(model.caption.isEmpty)
        model.asksCancel = false
        model.updateCaption(for: state)
        #expect(model.caption == "the latest words")
        model.settings.showsLiveTranscript = false
        model.updateCaption(for: state)
        #expect(model.caption.isEmpty)
        let saved = try JSONEncoder().encode(model.settings)
        #expect(try !JSONDecoder().decode(VizSettings.self, from: saved).showsLiveTranscript)
    }

    // MARK: Stored settings

    @Test func settingsSavedWithAStyleStillDecode() throws {
        let json = Data("""
        {"isEnabled":true,"style":"scope","palette":"paper","height":30,"amp":0.6,"grain":0.2}
        """.utf8)
        let settings = try JSONDecoder().decode(VizSettings.self, from: json)
        #expect(settings.isEnabled)
        #expect(settings.showsLiveTranscript)
        #expect(settings.indicator == .exposure)
        #expect(settings.palette == .paper)
        #expect(settings.height == 30)
        #expect(settings.amp == 0.6)
        #expect(settings.grain == 0.2)
    }

    @Test func exposureShaderRendersSeamAndTracePixels() throws {
        let shader = try #require(ExposureShader.shared)
        let width = 528
        let height = 156
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: ExposureShader.pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        let target = try #require(shader.device.makeTexture(descriptor: desc))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        var tape = VizTape()
        for _ in 0..<120 { tape.push(env: 0.9, dt: VizTape.tick) }
        let frame = ExposureShader.Frame(
            size: SIMD2(264, 78),
            scale: 2,
            seam: 38,
            corner: 16,
            count: 16384,
            frac: 0.25,
            time: 1.0,
            presence: 1
        )
        let buffer = try #require(shader.draw(frame, history: tape.env, pass: pass))
        buffer.waitUntilCompleted()
        #expect(buffer.error == nil)

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(
            &pixels,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        // Above the seam (y = 4 < 38 * 2 = 76): flat black (0.02 * 255 ≈ 5) with opaque alpha.
        let seamOffset = (4 * width + width / 2) * 4
        #expect(abs(Int(pixels[seamOffset]) - 5) <= 1)
        #expect(abs(Int(pixels[seamOffset + 1]) - 5) <= 1)
        #expect(abs(Int(pixels[seamOffset + 2]) - 5) <= 1)
        #expect(pixels[seamOffset + 3] == 255)

        // Below the seam inside the trace span (x in [120, 380], y in [84, 148]): non-zero bright trace pixels.
        var peakLuminance: UInt8 = 0
        for y in 84..<148 {
            for x in 120..<380 {
                let off = (y * width + x) * 4
                peakLuminance = max(peakLuminance, pixels[off + 2])
            }
        }
        #expect(peakLuminance > 80)
    }
}
