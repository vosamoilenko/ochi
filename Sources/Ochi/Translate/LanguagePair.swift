import Foundation

/// Identity is a UUID, not source→target: a row mid-edit can be empty or a duplicate, and a derived id would make it jump or collide.
struct LanguagePair: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var source: String
    var target: String

    init(id: UUID = UUID(), source: String, target: String) {
        self.id = id
        self.source = source
        self.target = target
    }

    var label: String { short(target) }

    private func short(_ identifier: String) -> String {
        String(identifier.split(separator: "-").first ?? "").uppercased()
    }

    enum Problem: Equatable {
        case selfReferential
        case duplicate
    }

    static func problems(in pairs: [LanguagePair]) -> [UUID: Problem] {
        var seen: Set<String> = []
        var problems: [UUID: Problem] = [:]
        for pair in trimmed(pairs) {
            let source = pair.source.lowercased()
            let target = pair.target.lowercased()
            if source == target {
                problems[pair.id] = .selfReferential
            } else if !seen.insert("\(source)→\(target)").inserted {
                problems[pair.id] = .duplicate
            }
        }
        return problems
    }

    static func trimmed(_ pairs: [LanguagePair]) -> [LanguagePair] {
        pairs.map {
            LanguagePair(
                id: $0.id,
                source: $0.source.trimmingCharacters(in: .whitespacesAndNewlines),
                target: $0.target.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    /// Order is the user's ↑/↓ cycle order; do not sort.
    static func normalized(_ pairs: [LanguagePair]) -> [LanguagePair] {
        var seen: Set<String> = []
        return trimmed(pairs)
            .filter { pair in
                let source = pair.source.lowercased()
                let target = pair.target.lowercased()
                guard !source.isEmpty, !target.isEmpty, source != target else { return false }
                return seen.insert("\(source)→\(target)").inserted
            }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case id, source, target
    }

    /// Every key optional: the synthesized decoder is all-or-nothing, so a later field would empty every stored list.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func stored<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        id = stored(.id, UUID())
        source = stored(.source, "")
        target = stored(.target, "")
    }
}
