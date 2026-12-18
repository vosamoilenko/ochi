import Foundation
import Testing

@testable import Ochi

@Suite @MainActor struct SurfaceBroadcastTests {
    @Test func everySessionStateMapsToOneRecordingWord() {
        func recording(_ state: TranscribeSession.State?) -> String {
            SurfaceState(panel: false, pill: false, session: state).recording.rawValue
        }
        #expect(recording(nil) == "idle")
        #expect(recording(.idle) == "idle")
        #expect(recording(.recording(live: "hello")) == "recording")
        #expect(recording(.transcribing) == "transcribing")
        #expect(recording(.downloading(what: "Parakeet", fraction: 0.5)) == "transcribing")
        #expect(recording(.failed("no mic")) == "idle")
    }

    @Test func thePayloadCarriesTheThreeKeys() {
        let info = SurfaceState(panel: true, pill: false, recording: .recording).userInfo
        #expect(Set(info.keys) == ["panel", "pill", "recording"])
        #expect(info["panel"] as? Bool == true)
        #expect(info["pill"] as? Bool == false)
        #expect(info["recording"] as? String == "recording")
    }

    @Test func anIdenticalStateIsPostedOnce() {
        var posted: [SurfaceState] = []
        let broadcast = SurfaceBroadcast { posted.append($0) }
        broadcast.publish(SurfaceState(panel: false, pill: true, session: .recording(live: "a")))
        broadcast.publish(SurfaceState(panel: false, pill: true, session: .recording(live: "ab")))
        broadcast.publish(SurfaceState(panel: true, pill: true, session: .recording(live: "ab")))
        #expect(posted == [
            SurfaceState(panel: false, pill: true, recording: .recording),
            SurfaceState(panel: true, pill: true, recording: .recording)
        ])
    }
}
