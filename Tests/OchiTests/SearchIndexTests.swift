import Foundation
import Testing

@testable import Ochi

@Suite struct SearchIndexTests {
    private actor Counter {
        private(set) var texts: [String] = []
        func add(_ text: String) { texts.append(text) }
    }

    private func file() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).bin")
    }

    private func index(_ file: URL, _ counter: Counter = Counter()) -> SearchIndex {
        SearchIndex(file: file, dimension: 2) { text in
            await counter.add(text)
            return text.hasPrefix("a") ? [1, 0] : [0, 1]
        }
    }

    @Test func theClosestClipComesFirst() async throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let (a, b) = (UUID(), UUID())
        let index = index(url)
        try await index.sync([.init(id: b, text: "bread"), .init(id: a, text: "apple")])
        #expect(try await index.search("apricot").map(\.id) == [a, b])
    }

    @Test func aRelaunchKeepsVectorsAndOnlyEmbedsWhatChanged() async throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let (a, b) = (UUID(), UUID())
        try await index(url).sync([.init(id: a, text: "apple"), .init(id: b, text: "bread")])

        let counter = Counter()
        let reopened = index(url, counter)
        #expect(await reopened.count == 2)
        try await reopened.sync([.init(id: a, text: "apple"), .init(id: b, text: "butter")])
        #expect(await counter.texts == ["butter"])
    }

    @Test func aRemovedClipLeavesNothingOnDisk() async throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let (a, b) = (UUID(), UUID())
        let index = index(url)
        try await index.sync([.init(id: a, text: "apple"), .init(id: b, text: "bread")])
        try await index.sync([.init(id: a, text: "apple")])

        let bytes = try Data(contentsOf: url)
        let removed = withUnsafeBytes(of: b.uuid) { Data($0) }
        #expect(bytes.count == 28)
        #expect(bytes.range(of: removed) == nil)
    }

    @Test func aHalfWrittenFileIsRebuilt() async throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        try await index(url).sync([.init(id: UUID(), text: "apple")])
        try Data(contentsOf: url).dropLast(3).write(to: url)
        let reopened = index(url)
        #expect(await reopened.count == 0)
        try await reopened.sync([.init(id: UUID(), text: "apple")])
        #expect(await index(url).count == 1)
    }

    @Test func relatedClipsNeedAHigherScoreWhenWordsAlreadyMatched() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let hits = [SearchIndex.Hit(id: a, score: 0.33), .init(id: b, score: 0.25), .init(id: c, score: 0.1)]
        #expect(MeaningSearch.related(hits, excluding: []) == [a, b])
        #expect(MeaningSearch.related(hits, excluding: [UUID()]).isEmpty)
        #expect(MeaningSearch.related([], excluding: []).isEmpty)
    }

    @Test func aVaultedClipIsNeverEmbedded() {
        var clip = Clip(
            id: UUID(), kind: .text, createdAt: Date(), isFavorite: false, sourceBundleID: "test", text: "hello"
        )
        #expect(clip.meaningText == "hello")
        clip.isVaulted = true
        #expect(clip.meaningText == nil)
    }

    @Test func theTokenizerPicksTheBestScoringPieces() throws {
        // Sorted by bytes, as the shipped table is.
        let pieces: [(String, Int32, Float)] = [("a", 10, -5), ("ab", 11, -1), ("b", 12, -5), ("▁", 13, -2), ("▁a", 14, -3)]
        let bytes = pieces.map { Array($0.0.utf8) }
        var data = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        put(UInt32(pieces.count))
        put(Float(-5))
        var offset: UInt32 = 0
        put(offset)
        for piece in bytes { offset += UInt32(piece.count); put(offset) }
        for piece in pieces { put(piece.1) }
        for piece in pieces { put(piece.2) }
        for piece in bytes { data.append(contentsOf: piece) }
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)

        let tokenizer = try #require(SearchTokenizer(vocabulary: url))
        #expect(tokenizer.tokens(for: " ab  a ", limit: 16) == [0, 13, 11, 14, 2])
        #expect(tokenizer.tokens(for: "aЇЖ", limit: 16) == [0, 14, 3, 2])
        #expect(tokenizer.tokens(for: "ab ab ab", limit: 4) == [0, 13, 11, 2])
        #expect(tokenizer.tokens(for: "", limit: 4) == [0, 2])
    }
}
