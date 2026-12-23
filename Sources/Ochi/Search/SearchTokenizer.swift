import Foundation

/// The XLM-RoBERTa unigram tokenizer the search model was trained with.
///
/// The vocabulary file is sorted by bytes and memory-mapped, so 250,000 pieces cost no load time and no heap:
/// `count, lowest score, offsets[count + 1], ids[count], scores[count], bytes`, all little-endian.
struct SearchTokenizer: Sendable {
    private static let start: Int32 = 0
    private static let end: Int32 = 2
    private static let unknown: Int32 = 3
    private static let wordMark = Array("▁".utf8)

    private let file: Data
    private let count: Int
    private let unknownScore: Float

    init?(vocabulary url: URL) {
        guard let file = try? Data(contentsOf: url, options: .alwaysMapped), file.count > 8 else { return nil }
        self.file = file
        count = Int(file.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        unknownScore = file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Float.self) } - 10
        guard count > 0, file.count > 12 + count * 12 else { return nil }
    }

    /// Begins with the start token and finishes with the end token, both inside `limit`.
    func tokens(for text: String, limit: Int) -> [Int32] {
        tokenChunks(for: text, limit: limit, maxChunks: 1)[0]
    }

    /// Splits long text into up to `maxChunks` windows (head, middle, tail) so content past the first 128 tokens
    /// stays searchable. Short text produces a single chunk identical to `tokens(for:limit:)`.
    func tokenChunks(for text: String, limit: Int, maxChunks: Int = 3) -> [[Int32]] {
        let payloadCap = max(0, limit - 2)
        guard payloadCap > 0 else { return [[Self.start, Self.end]] }
        let chunkLimit = max(1, maxChunks)
        // Tokenize enough words to sample head, middle, and tail without scanning multi-MB pastes.
        let wordCap = chunkLimit == 1 ? limit : max(limit * chunkLimit * 2, 768)
        let tokenCap = chunkLimit == 1 ? payloadCap : payloadCap * max(chunkLimit * 4, 8)

        var payload: [Int32] = []
        payload.reserveCapacity(min(payloadCap, 128))
        file.withUnsafeBytes { raw in
            let table = Table(raw: raw, count: count)
            let words = text.prefix(wordCap * 16)
                .precomposedStringWithCompatibilityMapping
                .split(maxSplits: wordCap, whereSeparator: \.isWhitespace)
            for word in words.prefix(wordCap) {
                append(Self.wordMark + Array(word.utf8), from: table, to: &payload)
                if payload.count >= tokenCap { break }
            }
        }

        guard chunkLimit > 1, payload.count > payloadCap else {
            return [[Self.start] + payload.prefix(payloadCap) + [Self.end]]
        }

        let total = payload.count
        var ranges: [Range<Int>] = [0..<payloadCap]
        if chunkLimit >= 3, total > payloadCap * 2 {
            let midStart = (total - payloadCap) / 2
            ranges.append(midStart..<(midStart + payloadCap))
        }
        let tailStart = max(0, total - payloadCap)
        if tailStart > 0 {
            ranges.append(tailStart..<total)
        }
        return ranges.map { [Self.start] + payload[$0] + [Self.end] }
    }

    /// The best-scoring way to cut one word into known pieces.
    private func append(_ word: [UInt8], from table: Table, to out: inout [Int32]) {
        struct Step { var score = -Float.infinity; var from = 0; var id: Int32 = 3 }
        var best = [Step](repeating: Step(), count: word.count + 1)
        best[0].score = 0
        var position = 0
        while position < word.count {
            let characterEnd = position + Self.characterLength(word[position])
            var hasCharacter = false
            table.pieces(in: word, at: position) { length, id, score in
                let next = position + length
                if next == characterEnd { hasCharacter = true }
                let total = best[position].score + score
                if total > best[next].score { best[next] = Step(score: total, from: position, id: id) }
            }
            if !hasCharacter, characterEnd <= word.count {
                let total = best[position].score + unknownScore
                if total > best[characterEnd].score {
                    best[characterEnd] = Step(score: total, from: position, id: Self.unknown)
                }
            }
            position = characterEnd
        }

        var ids: [Int32] = []
        var cursor = word.count
        while cursor > 0 {
            let step = best[cursor]
            // A run of unknown characters is one unknown token.
            if step.id != Self.unknown || ids.last != Self.unknown { ids.append(step.id) }
            cursor = step.from
        }
        out.append(contentsOf: ids.reversed())
    }

    private static func characterLength(_ lead: UInt8) -> Int {
        lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
    }

    private struct Table {
        let raw: UnsafeRawBufferPointer
        let count: Int

        private func offset(_ index: Int) -> Int {
            Int(raw.loadUnaligned(fromByteOffset: 8 + index * 4, as: UInt32.self))
        }
        private var ids: Int { 12 + count * 4 }
        private var scores: Int { ids + count * 4 }
        private var bytes: Int { scores + count * 4 }

        /// Every piece that starts at `position`, found by narrowing one sorted range a byte at a time.
        func pieces(in word: [UInt8], at position: Int, _ found: (Int, Int32, Float) -> Void) {
            var low = 0
            var high = count
            var depth = 0
            while position + depth < word.count {
                let byte = Int(word[position + depth])
                low = first(from: low, to: high, depth: depth) { $0 >= byte }
                high = first(from: low, to: high, depth: depth) { $0 > byte }
                guard low < high else { return }
                depth += 1
                // Sorted, so the piece that ends exactly here is the first of the range.
                if offset(low + 1) - offset(low) == depth {
                    found(
                        depth,
                        raw.loadUnaligned(fromByteOffset: ids + low * 4, as: Int32.self),
                        raw.loadUnaligned(fromByteOffset: scores + low * 4, as: Float.self)
                    )
                }
            }
        }

        private func first(from: Int, to: Int, depth: Int, where matches: (Int) -> Bool) -> Int {
            var low = from
            var high = to
            while low < high {
                let middle = (low + high) / 2
                let start = offset(middle)
                let byte = depth < offset(middle + 1) - start ? Int(raw[bytes + start + depth]) : -1
                if matches(byte) { high = middle } else { low = middle + 1 }
            }
            return low
        }
    }
}
