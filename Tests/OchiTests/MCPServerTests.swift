import Foundation
import Testing

@testable import Ochi
@testable import OchiCLI
@testable import OchiWire

@MainActor
@Suite("ochi mcp") struct MCPServerTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func clip(_ kind: ClipKind, _ text: String, daysAgo: Double = 0, vaulted: Bool = false) -> Clip {
        var clip = Clip(
            id: UUID(), kind: kind, createdAt: now.addingTimeInterval(-daysAgo * 86_400),
            isFavorite: false, sourceBundleID: "test"
        )
        if kind == .image { clip.imageText = text } else { clip.text = text }
        clip.isVaulted = vaulted
        return clip
    }

    private func call(_ clips: [Clip], _ tool: String, _ arguments: [String: Any]) throws -> (text: String, isError: Bool) {
        let model = AppModel(clips: clips)
        var server = MCPServer(ask: { request in
            MainActor.assumeIsolated { NClipCommands.answer(request, model: model) }
        })
        server.now = { [now] in now }
        let request: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]
        ]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let reply = try #require(server.respond(to: line))
        #expect(!reply.contains("\n"))
        let message = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        let result = try #require(message["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (try #require(content.first?["text"] as? String), result["isError"] as? Bool ?? false)
    }

    @Test func itIntroducesItselfAndIgnoresNotifications() throws {
        let server = MCPServer(ask: { _ in .ok })
        let hello = try #require(server.respond(
            to: #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#
        ))
        #expect(hello.contains(#""protocolVersion":"2025-03-26""#))
        #expect(server.respond(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(server.respond(to: #"{"jsonrpc":"2.0","id":2,"method":"nope"}"#)?.contains("-32601") == true)
        #expect(server.respond(to: "not json")?.contains("-32700") == true)
        let tools = try #require(server.respond(to: #"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#))
        for name in ["search_clips", "recent_clips", "get_clip"] { #expect(tools.contains(name)) }
    }

    @Test func searchFindsScreenshotTextAndGetReadsItById() throws {
        let shot = clip(.image, "Error: card_declined")
        let clips = [clip(.text, "lunch"), shot]
        let found = try call(clips, "search_clips", ["query": "CARD_declined"])
        #expect(found.text.contains(shot.id.uuidString))
        #expect(!found.text.contains("lunch"))
        #expect(try call(clips, "get_clip", ["id": shot.id.uuidString]).text == "Error: card_declined")
        #expect(try call(clips, "get_clip", ["id": "gone"]).isError)
    }

    @Test func recentClipsFilterByKindAndAge() throws {
        let clips = [clip(.text, "today"), clip(.code, "let x = 1"), clip(.text, "old", daysAgo: 9)]
        let text = try call(clips, "recent_clips", ["kind": "text", "days": 7]).text
        #expect(text.contains("today"))
        #expect(!text.contains("let x"))
        #expect(!text.contains("old"))
    }

    @Test func vaultedClipsAreAbsentAndRefused() throws {
        let secret = clip(.text, ClipStore.vaultMask, vaulted: true)
        #expect(try call([secret], "recent_clips", [:]).text == "No clips matched.")
        #expect(try call([secret], "get_clip", ["id": secret.id.uuidString]).isError)
    }

    /// Split, so secret scanners do not flag this file.
    private nonisolated static func credentials() -> [String] {
        var all: [String] = []
        all.append("key " + "sk-" + "proj-abcdefghijklmnop1234")
        all.append("gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789")
        all.append("AK" + "IAABCDEFGHIJKLMNOP")
        all.append("DB_PASS" + "WORD=hunter2hunter2")
        all.append("Authorization: Bearer " + "abcdef123456")
        all.append("postgres://admin:" + "s3cretpw@db.local/app")
        all.append("-----BEGIN RSA PRIVATE" + " KEY-----\nabcd\n-----END RSA PRIVATE" + " KEY-----")
        all.append("xK9" + "mPq2vLw8Z")
        return all
    }

    @Test(arguments: credentials())
    func copiedCredentialsAreMasked(_ text: String) throws {
        let copied = clip(.text, text)
        let read = try call([copied], "get_clip", ["id": copied.id.uuidString]).text
        #expect(read.contains(Redaction.mask))
        for leak in ["abcdef", "hunter2", "s3cret", "mPq2", "ABCDEF", "abcd\n"] { #expect(!read.contains(leak)) }
        #expect(try call([copied], "recent_clips", [:]).text.contains(Redaction.mask))
    }

    @Test(arguments: [
        "Meet at 2pm by the coffee bar", "git rebase -i HEAD~3", "https://example.com/Path1/2",
        "90964cdf0422d67c035ecf48c509854584d0b6df", "ClipboardService"
    ])
    func ordinaryClipsAreLeftAlone(_ text: String) {
        #expect(Redaction.mask(text) == text)
    }

    @Test func aStoppedAppIsExplained() {
        struct Down: Error {}
        let server = MCPServer(ask: { _ in throw Down() })
        let reply = server.respond(
            to: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"recent_clips","arguments":{}}}"#
        )
        #expect(reply?.contains("isError") == true)
        #expect(reply?.contains("Coding agents") == true)
    }

    @Test func relatedClipsFollowWordMatchesInTheAnswer() {
        let clips = [clip(.text, "invoice paid"), clip(.text, "card declined"), clip(.text, "soup")]
        let model = AppModel(clips: clips)
        let hits = [SearchIndex.Hit(id: clips[1].id, score: 0.6), .init(id: clips[2].id, score: 0.1)]
        let response = NClipCommands.answer(.search(query: "paid", limit: 10), model: model, hits: hits)
        guard case .clips(let found) = response else { return #expect(Bool(false)) }
        #expect(found.map(\.preview) == ["invoice paid", "card declined"])
        #expect(found.map(\.index) == [1, 2])
    }
}
