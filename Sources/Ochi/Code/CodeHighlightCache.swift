import CryptoKit
import Foundation

@MainActor
enum CodeHighlightCache {
    private static let capacity = 200
    static let byteBudget = 8 * 1024 * 1024
    private static var cache: [Key: [CodeSpan]] = [:]
    private static var heldBytes = 0

    struct Key: Hashable {
        var language: String
        var digest: SHA256.Digest
    }

    /// Synchronous on purpose: a `.task` that awaits before its first paint flashes uncoloured text.
    static func cached(_ source: String, language: String?) -> [CodeSpan]? {
        cache[key(source, language)]
    }

    static func spans(for source: String, language: String?) async -> [CodeSpan] {
        let key = key(source, language)
        if let hit = cache[key] { return hit }
        PerfProbe.shared.count("highlight.miss")
        let spans = await HighlightEngine.shared.spans(source, language: language)
        let bytes = source.utf8.count
        guard bytes <= byteBudget else { return spans }
        if cache[key] == nil {
            if cache.count >= capacity || heldBytes + bytes > byteBudget {
                cache.removeAll()
                heldBytes = 0
            }
            heldBytes += bytes
        }
        cache[key] = spans
        return spans
    }

    private static func key(_ source: String, _ language: String?) -> Key {
        Key(language: language ?? "", digest: SHA256.hash(data: Data(source.utf8)))
    }
}
