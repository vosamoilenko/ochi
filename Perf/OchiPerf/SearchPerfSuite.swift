import Foundation
import Testing
@testable import Ochi

@Suite("OchiPerf: Search", .serialized)
struct SearchPerfSuite {
    @Test(.enabled(if: PerfConfig.suiteEnabled("search")))
    func literalSearchScaling() {
        let clips1k = PerfFixtures.makeClips(count: 1_000)
        let clips10k = PerfFixtures.makeClips(count: 10_000)
        let clips50k = PerfFixtures.makeClips(count: PerfConfig.scale.scaled(50_000, min: 15_000))
        let asciiNeedle = Clip.SearchNeedle("vDSP_mmul")!
        let missNeedle = Clip.SearchNeedle("nonexistent_token_xyz")!
        let unicodeNeedle = Clip.SearchNeedle("café_résumé")!

        _ = PerfMeasure.sync(
            id: "search.literal.ascii.1k",
            suite: "search",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(60, min: 15),
            meta: ["clips": "1000"]
        ) {
            let hits = clips1k.reduce(0) { $0 + ($1.matchesSearch(missNeedle) ? 1 : 0) }
            PerfMeasure.blackHole(hits)
        }

        _ = PerfMeasure.sync(
            id: "search.literal.ascii.10k",
            suite: "search",
            warmup: 3,
            iterations: PerfConfig.scale.scaled(40, min: 10),
            meta: ["clips": "10000"]
        ) {
            let hits = clips10k.reduce(0) { $0 + ($1.matchesSearch(asciiNeedle) ? 1 : 0) }
            PerfMeasure.blackHole(hits)
        }

        _ = PerfMeasure.sync(
            id: "search.literal.unicode.10k",
            suite: "search",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(20, min: 6),
            meta: ["clips": "10000"]
        ) {
            let hits = clips10k.reduce(0) { $0 + ($1.matchesSearch(unicodeNeedle) ? 1 : 0) }
            PerfMeasure.blackHole(hits)
        }

        _ = PerfMeasure.sync(
            id: "search.literal.ascii.50k",
            suite: "search",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(15, min: 5),
            meta: ["clips": "\(clips50k.count)"]
        ) {
            let hits = clips50k.reduce(0) { $0 + ($1.matchesSearch(missNeedle) ? 1 : 0) }
            PerfMeasure.blackHole(hits)
        }
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("search")))
    func semanticVectorIndexPerf() async throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "search-idx")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dim = 384
        var rng = SplitMix64(seed: 0xDEAD_BEEF)
        let n10k = PerfConfig.scale.scaled(10_000, min: 4_000)

        // Pre-generate vectors so the benchmark measures SearchIndex itself, not PRNG overhead.
        var table: [String: [Float]] = [:]
        table.reserveCapacity(n10k + 2)
        var items10k: [SearchIndex.Item] = []
        items10k.reserveCapacity(n10k)
        for i in 0..<n10k {
            let text = "clip-\(i)"
            table[text] = PerfFixtures.normalizedVector(dim: dim, rng: &rng)
            items10k.append(SearchIndex.Item(id: UUID(), text: text))
        }
        let queryVec = PerfFixtures.normalizedVector(dim: dim, rng: &rng)
        let frozenTable = table

        // 1) Measure sync of 1,000 items (exposes per-record FileHandle open/seek/write amplification)
        let syncFile = dir.appending(path: "sync-1k.bin")
        let syncItems = Array(items10k.prefix(PerfConfig.scale.scaled(1_000, min: 300)))
        _ = try await PerfMeasure.async(
            id: "search.index.sync.1k",
            suite: "search",
            warmup: 0,
            iterations: PerfConfig.scale.scaled(3, min: 2),
            meta: ["items": "\(syncItems.count)", "dim": "\(dim)"]
        ) {
            try? FileManager.default.removeItem(at: syncFile)
            let idx = SearchIndex(file: syncFile, dimension: dim) { text in
                frozenTable[text] ?? queryVec
            }
            try await idx.sync(syncItems)
        }

        // 2) Build a full binary vector file directly for fast 10k query & cold-load testing
        let bigFile = dir.appending(path: "vectors-10k.bin")
        let recordSize = 24 + dim * 2
        var raw = Data(capacity: n10k * recordSize)
        for item in items10k {
            withUnsafeBytes(of: item.id.uuid) { raw.append(contentsOf: $0) }
            let stamp = item.text.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
                ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3
            }
            withUnsafeBytes(of: stamp) { raw.append(contentsOf: $0) }
            let vec = frozenTable[item.text]!.map(Float16.init)
            vec.withUnsafeBytes { raw.append(contentsOf: $0) }
        }
        try raw.write(to: bigFile, options: .atomic)

        // 3) Cold load 10k vectors from disk
        _ = PerfMeasure.sync(
            id: "search.index.cold_load.10k",
            suite: "search",
            warmup: 1,
            iterations: PerfConfig.scale.scaled(10, min: 4),
            bytesPerOp: raw.count,
            meta: ["vectors": "\(n10k)", "fileKB": "\(raw.count / 1024)"]
        ) {
            let loaded = SearchIndex(file: bigFile, dimension: dim) { _ in queryVec }
            PerfMeasure.blackHole(loaded)
        }

        // 4) Query 10k vectors
        let index10k = SearchIndex(file: bigFile, dimension: dim) { _ in queryVec }
        _ = try await PerfMeasure.async(
            id: "search.index.query.10k",
            suite: "search",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(40, min: 15),
            meta: ["vectors": "\(n10k)", "dim": "\(dim)"]
        ) {
            let hits = try await index10k.search("query")
            PerfMeasure.blackHole(hits.first?.score ?? 0)
        }

        // 5) Delete 10% + rewrite
        let survivorItems = Array(items10k.prefix(n10k - n10k / 10))
        _ = try await PerfMeasure.async(
            id: "search.index.delete_rewrite",
            suite: "search",
            warmup: 0,
            iterations: PerfConfig.scale.scaled(4, min: 2),
            meta: ["before": "\(n10k)", "after": "\(survivorItems.count)"]
        ) {
            let copyURL = dir.appending(path: "rewrite-\(UUID().uuidString).bin")
            try raw.write(to: copyURL)
            let idx = SearchIndex(file: copyURL, dimension: dim) { _ in queryVec }
            try await idx.sync(survivorItems)
            try? FileManager.default.removeItem(at: copyURL)
        }
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("search")))
    func tokenizerPerf() throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "tok")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Prefer real installed 250k XLM-RoBERTa vocab when available; fall back to synthetic vocab.
        let realVocab = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Ochi/models/multilingual-e5-small/vocab.bin")
        let vocabURL: URL
        let sourceLabel: String
        if FileManager.default.fileExists(atPath: realVocab.path) {
            vocabURL = realVocab
            sourceLabel = "real_250k"
        } else {
            vocabURL = dir.appending(path: "synthetic-vocab.bin")
            try PerfFixtures.writeSyntheticVocab(to: vocabURL, pieceCount: 8_000)
            sourceLabel = "synthetic_8k"
        }

        let tokenizer = try #require(SearchTokenizer(vocabulary: vocabURL))
        let shortText = "Accelerate vDSP_mmul vector search latency benchmark on Apple M3 Pro"
        let longText = String(repeating: shortText + "\n", count: 240)

        _ = PerfMeasure.sync(
            id: "search.tokenizer.short",
            suite: "search",
            warmup: 10,
            iterations: PerfConfig.scale.scaled(200, min: 50),
            bytesPerOp: shortText.utf8.count,
            meta: ["vocab": sourceLabel]
        ) {
            PerfMeasure.blackHole(tokenizer.tokens(for: shortText, limit: 128))
        }

        _ = PerfMeasure.sync(
            id: "search.tokenizer.long_16kb",
            suite: "search",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(40, min: 10),
            bytesPerOp: longText.utf8.count,
            meta: ["vocab": sourceLabel]
        ) {
            PerfMeasure.blackHole(tokenizer.tokens(for: longText, limit: 128))
        }
    }
}
