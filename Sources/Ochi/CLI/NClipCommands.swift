import AppKit
import OchiWire

@MainActor
enum NClipCommands {
    static let maxLimit = 500

    static func answer(
        _ request: WireRequest,
        model: AppModel,
        preferences: Preferences = .shared
    ) -> WireResponse {
        switch request {
        case .ping:
            return .ok

        case .list(let limit):
            return .clips(wireClips(model.clips, limit: limit))

        case .search(let query, let limit):
            let matches: [Clip] = if let needle = Clip.SearchNeedle(query) {
                model.clips.filter { $0.matchesSearch(needle) }
            } else {
                model.clips
            }
            return .clips(wireClips(matches, limit: limit))

        case .get(let index, let reveal):
            guard let clip = clip(at: index, in: model) else { return .noSuchClip(index) }
            guard let payload = payload(of: clip, model: model) else {
                return .refused("that clip has nothing a terminal can print")
            }
            // A vaulted clip is refused regardless of `--reveal` and the preference.
            if clip.isVaulted {
                _ = reveal
                _ = preferences
                return .error(
                    WireError(
                        code: .secretWithheld,
                        message: "clip \(index) is in the vault — the CLI will not print it"
                    )
                )
            }
            return .text(payload)

        case .push(let text):
            let trimmed = text
            guard !trimmed.isEmpty else { return .refused("nothing to record") }
            // Through the pasteboard, not the store, so the capture loop applies source app, dedupe, retention and refiners.
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(trimmed, forType: .string)
            return .ok

        case .paste(let index):
            guard let clip = clip(at: index, in: model) else { return .noSuchClip(index) }
            if clip.isVaulted {
                return .error(
                    WireError(
                        code: .secretWithheld,
                        message: "clip \(index) is in the vault — the CLI will not paste it"
                    )
                )
            }
            model.pasteFromCLI(clip)
            return .ok

        case .remove(let index):
            guard let clip = clip(at: index, in: model) else { return .noSuchClip(index) }
            guard model.isDeletable(clip) else {
                return .refused("clip \(index) is starred — unstar it first")
            }
            model.delete(clip.id)
            return .ok

        case .star(let index, let on):
            guard let clip = clip(at: index, in: model) else { return .noSuchClip(index) }
            if let on, on == clip.isFavorite { return .ok }
            model.toggleFavorite(clip.id)
            return .ok

        case .watch:
            return .ok
        }
    }

    /// Reads `model.clips`, not `visibleClips`, which is narrowed by the panel's filter and search.
    static func wireClips(_ clips: [Clip], limit: Int) -> [WireClip] {
        clips
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(max(0, min(limit, maxLimit)))
            .enumerated()
            .map { wireClip($1, index: $0 + 1) }
    }

    static func wireClip(_ clip: Clip, index: Int) -> WireClip {
        WireClip(
            id: clip.id.uuidString,
            index: index,
            kind: clip.kind.rawValue,
            preview: WireClip.preview(previewText(of: clip)),
            isFavorite: clip.isFavorite,
            isVaulted: clip.isVaulted,
            byteSize: clip.byteSize.map(Int.init),
            createdAt: clip.createdAt,
            sourceBundleID: clip.sourceBundleID
        )
    }

    static func clip(at index: Int, in model: AppModel) -> Clip? {
        let ordered = model.clips.sorted { $0.createdAt > $1.createdAt }
        guard index >= 1, index <= ordered.count else { return nil }
        return ordered[index - 1]
    }

    private static func previewText(of clip: Clip) -> String {
        if let text = clip.text, !text.isEmpty { return text }
        if let hex = clip.colorHex { return hex }
        if let name = clip.fileName { return name }
        if let paths = clip.filePaths, let first = paths.first { return first }
        if let ocr = clip.imageText, !ocr.isEmpty { return ocr }
        return "[\(clip.kind.rawValue)]"
    }

    private static func payload(of clip: Clip, model: AppModel) -> String? {
        switch clip.kind {
        case .color:
            return model.colorText(for: clip)
        case .file:
            guard let paths = clip.filePaths, !paths.isEmpty else { return nil }
            return paths.joined(separator: "\n")
        case .image:
            guard let text = clip.imageText, !text.isEmpty else { return nil }
            return text
        case .text, .code, .link, .address:
            guard let text = clip.text, !text.isEmpty else { return nil }
            return text
        }
    }
}

private extension WireResponse {
    static func noSuchClip(_ index: Int) -> WireResponse {
        .error(WireError(code: .noSuchClip, message: "no clip at index \(index)"))
    }

    static func refused(_ message: String) -> WireResponse {
        .error(WireError(code: .refused, message: message))
    }
}
