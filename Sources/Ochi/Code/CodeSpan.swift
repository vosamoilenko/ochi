import Foundation

enum CodeScope: String, Sendable, Equatable, CaseIterable {
    case keyword
    case string
    case number
    case comment
    case entity
    case property
    case meta
    case deletion
    case addition
    case plain

    static func named(_ name: String) -> CodeScope {
        let head = name.split(separator: ".").first.map(String.init) ?? name
        switch head {
        case "keyword", "literal", "selector-tag", "operator", "doctag": return .keyword
        case "string", "char", "regexp", "quote", "template-variable", "subst": return .string
        case "number", "bullet": return .number
        case "comment": return .comment
        case "title", "type", "built_in", "class", "function", "name", "tag", "section",
             "selector-class", "selector-id": return .entity
        case "attr", "attribute", "property", "variable", "symbol", "params",
             "selector-attr", "selector-pseudo", "link": return .property
        case "meta", "meta-keyword", "meta-string", "template-tag", "keyword_": return .meta
        case "deletion": return .deletion
        case "addition": return .addition
        default: return .plain
        }
    }
}

struct CodeSpan: Sendable, Equatable {
    var text: String
    var scope: CodeScope
}

extension Array where Element == CodeSpan {
    func splitIntoLines() -> [[CodeSpan]] {
        var lines: [[CodeSpan]] = [[]]
        for span in self {
            let pieces = span.text.split(separator: "\n", omittingEmptySubsequences: false)
            for (offset, piece) in pieces.enumerated() {
                if offset > 0 { lines.append([]) }
                guard !piece.isEmpty else { continue }
                lines[lines.count - 1].append(CodeSpan(text: String(piece), scope: span.scope))
            }
        }
        return lines
    }
}

struct CodeDetection: Sendable, Equatable {
    var language: String
    var relevance: Int
}
