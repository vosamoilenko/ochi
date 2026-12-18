import AppKit
import Foundation
import Testing

@testable import Ochi

/// `Mode.plainCopyOnly`, because `.auto` would post a real ⌘V into the frontmost app when the
/// runner holds Accessibility trust. `.serialized` because the model tests flip the auto-paste
/// preference, which is process-global.
@Suite(.serialized) struct BatchPasteTests {
    /// The auto-paste preference is off for the duration, so `Mode.auto` never posts a synthetic
    /// ⌘V.
    @MainActor
    private func withAutoPasteOff(_ body: () async -> Void) async {
        let previous = Preferences.shared.autoPasteEnabled
        Preferences.shared.autoPasteEnabled = false
        await body()
        Preferences.shared.autoPasteEnabled = previous
    }

    /// Never `.general`: these run alongside a real clipboard.
    private func scratchPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: .init("NotchClipboardTests.batch.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    @MainActor
    private func service(_ pasteboard: NSPasteboard) -> PasteService {
        PasteService(blobs: nil, pasteboard: pasteboard, markOwnWrite: { _ in })
    }

    private func text(_ body: String, at seconds: TimeInterval) -> Clip {
        Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(timeIntervalSince1970: seconds),
            isFavorite: false,
            sourceBundleID: "com.apple.TextEdit",
            text: body
        )
    }

    private func items(_ clips: [Clip]) -> [PasteService.BatchItem] {
        clips.map { PasteService.BatchItem(clip: $0) }
    }

    // MARK: - The blob

    @MainActor
    @Test func aGatheredSetPastesAsOneNewlineSeparatedBlob() async {
        let pasteboard = scratchPasteboard()
        let outcome = await service(pasteboard).deliver(
            batch: items([text("one", at: 10), text("two", at: 20), text("three", at: 30)]),
            mode: .plainCopyOnly,
            to: nil
        )

        #expect(outcome == .copied)
        #expect(pasteboard.string(forType: .string) == "one\ntwo\nthree")
    }

    @MainActor
    @Test func theWholeBatchIsASinglePasteboardWrite() async {
        let pasteboard = scratchPasteboard()
        let before = pasteboard.changeCount
        _ = await service(pasteboard).deliver(
            batch: items([text("a", at: 10), text("b", at: 20)]),
            mode: .plainCopyOnly,
            to: nil
        )
        #expect(pasteboard.changeCount == before + 1)
    }

    @MainActor
    @Test func eachKindContributesItsPlainReading() async {
        let pasteboard = scratchPasteboard()
        let link = Clip(
            id: UUID(),
            kind: .link,
            createdAt: Date(timeIntervalSince1970: 20),
            isFavorite: false,
            sourceBundleID: "com.apple.Safari",
            text: "https://example.com"
        )
        let color = Clip(
            id: UUID(),
            kind: .color,
            createdAt: Date(timeIntervalSince1970: 30),
            isFavorite: false,
            sourceBundleID: "com.apple.dt.Xcode",
            text: "#FF0000",
            colorHex: "#FF0000"
        )

        _ = await service(pasteboard).deliver(
            batch: [
                PasteService.BatchItem(clip: text("plain", at: 10)),
                PasteService.BatchItem(clip: link),
                PasteService.BatchItem(clip: color, colorFormat: .rgb),
            ],
            mode: .plainCopyOnly,
            to: nil
        )

        let lines = (pasteboard.string(forType: .string) ?? "").split(separator: "\n")
        #expect(lines.first == "plain")
        #expect(lines.contains("https://example.com"))
        #expect(
            lines.last?.hasPrefix("rgb(") == true,
            "the lens travels with the card, so a colour pastes in the notation it was showing"
        )
    }

    @MainActor
    @Test func aCardWithNothingReadableIsDroppedNotBlank() async {
        let pasteboard = scratchPasteboard()
        let unreadable = Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 20),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: nil,
            imageText: ""
        )

        let outcome = await service(pasteboard).deliver(
            batch: items([text("before", at: 10)])
                + [PasteService.BatchItem(clip: unreadable)]
                + items([text("after", at: 30)]),
            mode: .plainCopyOnly,
            to: nil
        )

        #expect(outcome == .copied)
        #expect(pasteboard.string(forType: .string) == "before\nafter")
    }

    @MainActor
    @Test func aBatchWithNothingReadableAtAllIsUnavailable() async {
        let pasteboard = scratchPasteboard()
        let gone = Clip(
            id: UUID(),
            kind: .image,
            createdAt: Date(timeIntervalSince1970: 20),
            isFavorite: false,
            sourceBundleID: "com.apple.Preview",
            blobFilename: nil,
            imageText: ""
        )

        let outcome = await service(pasteboard).deliver(
            batch: [PasteService.BatchItem(clip: gone)],
            mode: .plainCopyOnly,
            to: nil
        )

        #expect(outcome == .unavailable)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    // MARK: - What the model hands over

    @MainActor
    @Test func theModelPastesOldestFirst() async {
        await withAutoPasteOff {
            let clips = [text("newest", at: 30), text("middle", at: 20), text("oldest", at: 10)]
            let model = AppModel(clips: clips, startExpanded: true)
            let pasteboard = scratchPasteboard()
            model.attach(paste: service(pasteboard))

            model.send(.selectAll)
            model.copySelected()
            // The delivery is a detached Task; give it a turn of the loop.
            try? await Task.sleep(for: .milliseconds(120))

            #expect(pasteboard.string(forType: .string) == "oldest\nmiddle\nnewest")
        }
    }

    @MainActor
    @Test func theRecencyBumpKeepsTheBatchInOrder() async {
        await withAutoPasteOff {
            let clips = [text("newest", at: 30), text("middle", at: 20), text("oldest", at: 10)]
            let model = AppModel(clips: clips, startExpanded: true)
            let pasteboard = scratchPasteboard()
            model.attach(paste: service(pasteboard))

            model.send(.selectAll)
            model.copySelected()
            try? await Task.sleep(for: .milliseconds(120))

            #expect(model.visibleClips.map(\.text) == ["newest", "middle", "oldest"])
            // Asserted on the timestamps: equal dates leave `sorted(by: >)` free to return any
            // order, and for three elements it happens to return the right one.
            let stamps = model.visibleClips.map(\.createdAt)
            #expect(zip(stamps, stamps.dropFirst()).allSatisfy { $0 > $1 })
        }
    }

    @MainActor
    @Test func returnWithNothingGatheredStillPastesOneCard() async {
        await withAutoPasteOff {
            let model = AppModel(clips: [text("only", at: 10)], startExpanded: true)
            let pasteboard = scratchPasteboard()
            model.attach(paste: service(pasteboard))

            model.send(.hotkey)
            model.send(.hotkey)
            model.copySelected()
            try? await Task.sleep(for: .milliseconds(120))

            #expect(pasteboard.string(forType: .string) == "only")
        }
    }
}
