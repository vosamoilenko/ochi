import Foundation

struct CodeDetectRefiner: ClipRefiner {
    static let stampKey = "code.detect"

    private static let detectionPrefix = 4_000

    private let engine: HighlightEngine
    private let tuning: CodeHeuristic.Tuning

    let enabledPreference = RefinerPreference.codeDetection
    /// Claims `.code` too: an in-place edit keeps the row's kind and clears its stamps,
    /// so a refiner claiming only `.text` would never re-judge an edited code row.
    let claimedKinds: Set<ClipKind> = [.text, .code]
    let producedKinds: Set<ClipKind> = [.code]
    let detailSlot: ClipDetail.Slot? = .code
    let refreshCadence: RefreshCadence = .perBatch
    let batchLimit = 64

    init(engine: HighlightEngine = .shared, tuning: CodeHeuristic.Tuning = CodeSettings().tuning) {
        self.engine = engine
        self.tuning = tuning
    }

    func refine(_ record: ClipRecord) async -> ClipPatch {
        guard let source = record.previewText else { return declining(record) }

        // The heuristic alone decides: highlight.js relevance does not separate code from prose.
        guard CodeHeuristic.isCode(source, tuning: tuning) else { return declining(record) }

        let language: String?
        if let declared = CodeHeuristic.declaredLanguage(source) {
            language = declared
        } else {
            language = await engine.detect(String(source.prefix(Self.detectionPrefix)))?.language
        }

        guard let language, !language.isEmpty else { return declining(record) }
        return ClipPatch(id: record.id, kind: .code, detail: .code(language: language))
    }

    /// A `.code` row reaches here only after an edit cleared its stamps; a plain stamp would leave
    /// it a code card with no language, so the decline rewrites the kind to `.text`.
    private func declining(_ record: ClipRecord) -> ClipPatch {
        guard record.kind == .code else { return .stamped(record.id) }
        return ClipPatch(id: record.id, kind: .text, detail: .nothing)
    }
}
