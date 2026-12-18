import AppKit
import Observation

struct PasteboardDump: Sendable, Equatable, Identifiable {
    struct Entry: Sendable, Equatable, Identifiable {
        let type: String
        let byteCount: Int
        let preview: String?

        var id: String { type }
    }

    enum Outcome: Sendable, Equatable {
        case stored(ClipKind, isNew: Bool, pendingCode: Bool = false)
        case skipped(String)

        var label: String {
            switch self {
            case let .stored(kind, isNew, pendingCode):
                let base = isNew ? kind.rawValue : "\(kind.rawValue) · deduped"
                return pendingCode ? "\(base) → code pending" : base
            case let .skipped(reason): return reason
            }
        }

        var isSkip: Bool {
            if case .skipped = self { return true }
            return false
        }
    }

    let changeCount: Int
    let sourceBundleID: String
    let capturedAt: Date
    let entries: [Entry]
    var outcome: Outcome = .skipped("reading")

    var id: Int { changeCount }

    var totalBytes: Int { entries.reduce(0) { $0 + $1.byteCount } }

    // MARK: Reading

    private static let previewLimit = 220

    @MainActor
    static func read(from pasteboard: NSPasteboard, sourceBundleID: String) -> PasteboardDump {
        PasteboardDump(
            changeCount: pasteboard.changeCount,
            sourceBundleID: sourceBundleID,
            capturedAt: Date(),
            entries: (pasteboard.types ?? []).map { type in
                let data = pasteboard.data(forType: type)
                return Entry(
                    type: type.rawValue,
                    byteCount: data?.count ?? 0,
                    preview: data.flatMap(preview(of:))
                )
            }
        )
    }

    private static func preview(of data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        // Even length, so a UTF-16 pair is never cut in half by the prefix.
        let head = data.prefix((previewLimit * 4) & ~1)
        let decoded = String(data: head, encoding: .utf8) ?? utf16Text(head)
        guard let decoded, !decoded.isEmpty else { return nil }
        let cleaned = decoded
            .map { $0.isNewline || $0 == "\t" ? " " : $0 }
            .filter { $0 == " " || !$0.unicodeScalars.allSatisfy { $0.value < 32 } }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > previewLimit ? String(trimmed.prefix(previewLimit)) + "…" : trimmed
    }

    /// `String(data:encoding: .utf16LittleEndian)` succeeds on almost any even-length bytes (a PNG header decodes as CJK),
    /// so the bytes must look like UTF-16 first: mostly zero high bytes.
    private static func utf16Text(_ data: Data) -> String? {
        guard data.count >= 2, data.count.isMultiple(of: 2) else { return nil }
        let highBytes = stride(from: 1, to: data.count, by: 2)
        let zeroes = highBytes.count { data[data.startIndex + $0] == 0 }
        guard Double(zeroes) / Double(data.count / 2) > 0.5 else { return nil }
        return String(data: data, encoding: .utf16LittleEndian)
    }
}

@MainActor
@Observable
final class CaptureDebugLog {
    static let shared = CaptureDebugLog()

    private static let depth = 12

    private(set) var readings: [PasteboardDump] = []

    var latest: PasteboardDump? { readings.first }

    func record(_ dump: PasteboardDump) {
        readings.insert(dump, at: 0)
        if readings.count > Self.depth { readings.removeLast(readings.count - Self.depth) }
    }
}
