import Foundation
import Testing

@testable import Ochi

struct StubTranscriptionProvider: TranscriptionProvider {
    func transcribe(fileURL: URL) async throws -> [TranscriptSegment] { [] }
}

@Suite @MainActor struct TranscribePillLatchTests {
    private func makePill() -> TranscribePillController {
        TranscribePillController(session: TranscribeSession { StubTranscriptionProvider() })
    }

    @Test func theChordShowsThePill() {
        let pill = makePill()
        pill.toggle()
        #expect(pill.isVisible)
    }

    @Test func theSameChordHidesIt() {
        let pill = makePill()
        pill.toggle()
        pill.toggle()
        #expect(!pill.isVisible)
    }


    @Test func aFinishedRecordingStepsThePillAside() {
        typealias Pill = TranscribePillController
        #expect(
            Pill.reaction(from: .recording(live: "…"), to: .transcribing, steppedAside: false)
                == .stepAside
        )
        #expect(Pill.reaction(from: .transcribing, to: .transcribing, steppedAside: true)
            == .nothing)
        #expect(Pill.reaction(from: .transcribing, to: .idle, steppedAside: true) == .nothing)
        #expect(Pill.reaction(from: .transcribing, to: .idle, steppedAside: false) == .flash)
        // Instant Path 1 stop transitions straight from `.recording` to `.idle` and still steps the pill aside.
        #expect(
            Pill.reaction(from: .recording(live: "done"), to: .idle, steppedAside: false, stripOwnsRun: false)
                == .stepAside
        )
        #expect(
            Pill.reaction(from: .recording(live: "done"), to: .idle, steppedAside: false, stripOwnsRun: true)
                == .nothing
        )
    }


    @Test func aDownloadOrAFailureBringsThePillBack() {
        typealias Pill = TranscribePillController
        #expect(
            Pill.reaction(
                from: .transcribing,
                to: .downloading(what: "Parakeet", fraction: 0.1),
                steppedAside: true
            ) == .show
        )
        #expect(
            Pill.reaction(
                from: .downloading(what: "Parakeet", fraction: 0.1),
                to: .downloading(what: "Parakeet", fraction: 0.2),
                steppedAside: false
            ) == .nothing
        )
        #expect(
            Pill.reaction(
                from: .recording(live: "one"),
                to: .recording(live: "one two"),
                steppedAside: false,
                stripOwnsRun: false
            ) == .nothing
        )
        #expect(
            Pill.reaction(
                from: .recording(live: "one"),
                to: .recording(live: "one two"),
                steppedAside: true,
                stripOwnsRun: false
            ) == .show
        )
        #expect(
            Pill.reaction(
                from: .recording(live: "one"),
                to: .recording(live: "one two"),
                steppedAside: true,
                stripOwnsRun: true
            ) == .nothing
        )
        #expect(
            Pill.reaction(
                from: .recording(live: "one"),
                to: .recording(live: "one two"),
                steppedAside: false,
                stripOwnsRun: true
            ) == .stepAside
        )
        #expect(Pill.reaction(from: .transcribing, to: .failed("no"), steppedAside: true) == .show)
    }

    @Test func thePillYieldsToTheExpandedPanel() {
        let pill = makePill()
        pill.toggle()
        pill.panelExpanded(true)
        #expect(!pill.isVisible)
        pill.panelExpanded(false)
        #expect(pill.isVisible)
    }

    /// The microphone refuses in CI; only the visibility half is asserted.
    @Test func theRecordChordShowsThePill() {
        let pill = makePill()
        defer { pill.dismiss() }
        pill.toggleRecording()
        #expect(pill.isVisible)
    }
}
