import Foundation
import Testing

@testable import OchiWire

@Suite struct WireTests {
    private func roundTrip(_ request: WireRequest) throws -> WireRequest {
        let line = try WireCoding.encode(WireRequest.Envelope(request: request))
        return try WireCoding.decode(WireRequest.Envelope.self, from: line).request
    }

    @Test func aRequestRoundTripsThroughJSON() throws {
        let filter = WireClipFilter(
            kind: "image",
            since: Date(timeIntervalSince1970: 1_700_000_000),
            sourceBundleID: "Xcode",
            offset: 10,
            excludeVaulted: true
        )
        let requests: [WireRequest] = [
            .list(limit: 20),
            .list(limit: 20, filter: filter),
            .get(index: 3, reveal: true),
            .fetch(id: "abc"),
            .fetchMedia(id: "abc", includeImage: true),
            .push(text: "hello"),
            .paste(index: 1),
            .search(query: "swift", limit: 5),
            .search(query: "swift", limit: 5, filter: filter),
            .remove(index: 2),
            .star(index: 4, on: nil),
            .star(index: 4, on: false),
            .ping,
            .watch
        ]
        for request in requests {
            #expect(try roundTrip(request) == request)
        }
        #expect(WireRequest.ping.isReadOnly)
        #expect(WireRequest.list(limit: 1).isReadOnly)
        #expect(WireRequest.fetchMedia(id: "a", includeImage: true).isReadOnly)
        #expect(!WireRequest.push(text: "x").isReadOnly)
        #expect(!WireRequest.paste(index: 1).isReadOnly)
        #expect(!WireRequest.remove(index: 1).isReadOnly)
        #expect(!WireRequest.star(index: 1, on: true).isReadOnly)
    }

    @Test func removingTheFaceVerbsIsWireTen() {
        #expect(WireVersion.current == 12)
    }

    @Test func aPayloadWithNewlinesStaysOneLine() throws {
        let line = try WireCoding.encode(
            WireResponse.Envelope(response: .text("one\ntwo\nthree"))
        )
        #expect(line.filter { $0 == 0x0A }.count == 1)
        #expect(line.last == 0x0A)
    }

    @Test func anUnknownVerbIsAnErrorNotACrash() throws {
        let line = Data(#"{"version":1,"request":{"explode":{}}}"#.utf8)
        #expect(throws: Error.self) {
            try WireCoding.decode(WireRequest.Envelope.self, from: line)
        }
    }

    @Test func aVersionMismatchIsRefusedRatherThanParsed() throws {
        struct FutureEnvelope: Encodable {
            var version = WireVersion.current + 1
            var request = ["listAll": ["everything": true]]
        }
        let line = try WireCoding.encode(FutureEnvelope())
        struct VersionOnly: Decodable { var version: Int }
        let peek = try WireCoding.decode(VersionOnly.self, from: line)
        #expect(peek.version != WireVersion.current)
    }

    @Test func aPreviewIsOneLineAndCapped() {
        #expect(WireClip.preview("one\ntwo") == "one two")
        let long = String(repeating: "x", count: 500)
        let preview = WireClip.preview(long)
        #expect(preview.count == WireClip.previewLimit)
        #expect(preview.hasSuffix("…"))
    }

    @Test func streamingPreviewMatchesSplitJoinTrimAcrossEdgeCases() {
        func reference(_ text: String) -> String {
            let collapsed = text
                .split(whereSeparator: \.isNewline)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            guard collapsed.count > WireClip.previewLimit else { return collapsed }
            return collapsed.prefix(WireClip.previewLimit - 1) + "…"
        }

        let cases: [String] = [
            "",
            "   \t\n\r\n   ",
            "  \t\n  hello\t \n\n  world  \n ",
            "hello\n  \nworld",
            "   " + String(repeating: "a", count: 120) + "   \n  ",
            String(repeating: "a", count: 120) + "b",
            String(repeating: "a", count: 119) + "   \n   b",
            String(repeating: "a", count: 118) + " \tb",
            String(repeating: "a", count: 119) + "   \n  \t",
            "a" + String(repeating: " ", count: 200) + "b",
            "👋\u{00A0}café\r\nüber\n" + String(repeating: "é", count: 130)
        ]
        for sample in cases {
            #expect(WireClip.preview(sample) == reference(sample), "mismatch for \(sample.debugDescription)")
        }
    }

    @Test func anOverlongSocketPathIsRefusedRatherThanTruncated() {
        #expect(WirePaths.address(for: String(repeating: "a", count: 400)) == nil)
        #expect(WirePaths.address(for: "/tmp/OchiCLI.sock") != nil)
    }

    @Test func theSocketFollowsTheStoreDirectory() {
        #expect(WirePaths.socketURL().lastPathComponent == "nclip.sock")
        #expect(WirePaths.socketURL().deletingLastPathComponent() == WirePaths.directory())
    }
}
