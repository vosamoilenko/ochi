import CoreGraphics
import Foundation
import Testing

@testable import OchiEyes

@MainActor
@Suite("The eyes' trigger channels") struct EyesChannelTests {
    final class FakeSink: EyesEventSink {
        var events: [EyesEvent] = []
        func send(_ event: EyesEvent) { events.append(event) }
    }

    private let notch = CGRect(x: 656, y: 950, width: 200, height: 32)
    private let field = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func aRecordingRunSendsWhatTheMappingPromises() {
        let sink = FakeSink()
        let channel = EyesAppChannel(sink: sink)

        channel.recordingChanged(from: .idle, to: .recording)
        #expect(sink.events == [.emote(.focused, intensity: 0.8, hold: nil), .attention(0.85)])

        sink.events = []
        channel.recordingChanged(from: .recording, to: .transcribing)
        #expect(sink.events == [.attention(0)])

        sink.events = []
        channel.recordingChanged(from: .transcribing, to: .idle)
        #expect(sink.events == [.emote(.happy, intensity: 0.7, hold: 0.8)])
    }

    @Test func theCutoutIsStraightAheadAndTheScreensEdgesAreTheEdgesOfTheField() {
        let centre = EyesPointerChannel.rawGaze(
            for: CGPoint(x: notch.midX, y: notch.midY),
            notch: notch,
            field: field
        ).clamped
        #expect(centre == .ahead)

        let left = EyesPointerChannel.rawGaze(
            for: CGPoint(x: field.minX, y: notch.midY), notch: notch, field: field
        ).clamped
        #expect(left.x < -0.99)

        let right = EyesPointerChannel.rawGaze(
            for: CGPoint(x: field.maxX, y: notch.midY), notch: notch, field: field
        ).clamped
        #expect(right.x > 0.99)

        let below = EyesPointerChannel.rawGaze(
            for: CGPoint(x: notch.midX, y: notch.midY - 50),
            notch: notch,
            field: field
        )
        #expect(below.y < 0)
    }
}
