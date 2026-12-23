import AppKit
import OchiWire

@MainActor
enum NClipCommands {
    static let maxLimit = 500

    static func answerAsync(
        _ request: WireRequest,
        model: AppModel,
        hits: [SearchIndex.Hit] = [],
        preferences: Preferences = .shared,
        allowMutations: Bool = true
    ) async -> WireResponse {
        if !allowMutations, !request.isReadOnly {
            return .refused("read-only mode is active — enable CLI write commands in Settings to modify history")
        }
        if case .fetchMedia(let id, let includeImage) = request {
            guard let clip = model.clips.first(where: { $0.id.uuidString == id }) else {
                return .error(WireError(code: .noSuchClip, message: "no clip with that id"))
            }
            guard !clip.isVaulted else {
                return .error(
                    WireError(code: .secretWithheld, message: "that clip is in the vault — the CLI will not print it")
                )
            }
            let text = payload(of: clip, model: model)
            let media = await model.clipMediaData(for: clip, includeImage: includeImage)
            guard text != nil || media.filePath != nil || media.imageData != nil else {
                return .refused("that clip has nothing a client can read")
            }
            return .media(
                WireClipMedia(
                    id: clip.id.uuidString,
                    kind: clip.kind.rawValue,
                    createdAt: clip.createdAt,
                    sourceBundleID: clip.sourceBundleID,
                    text: text,
                    filePath: media.filePath,
                    imageData: media.imageData,
                    imageMimeType: media.imageMimeType
                )
            )
        }
        return answer(request, model: model, hits: hits, preferences: preferences, allowMutations: allowMutations)
    }

    static func answer(
        _ request: WireRequest,
        model: AppModel,
        hits: [SearchIndex.Hit] = [],
        preferences: Preferences = .shared,
        allowMutations: Bool = true
    ) -> WireResponse {
        if !allowMutations, !request.isReadOnly {
            return .refused("read-only mode is active — enable CLI write commands in Settings to modify history")
        }
        switch request {
        case .ping:
            return .ok

        case .list(let limit, let filter):
            return .clips(wireClips(model.clips, limit: limit, filter: filter))

        case .search(let query, let limit, let filter):
            let clamped = max(0, min(limit, maxLimit))
            guard clamped > 0 else { return .clips([]) }
            let offset = max(0, filter?.offset ?? 0)
            let needed = offset + clamped

            let needle = Clip.SearchNeedle(query)
            let ordered = orderedNewestFirst(model.clips)
            var literal: [WireClip] = []
            literal.reserveCapacity(min(needed, 64))
            var literalIDs = Set<UUID>()
            for (idx, clip) in ordered.enumerated() {
                guard matchesFilter(clip, filter) else { continue }
                guard needle.map(clip.matchesSearch) ?? true else { continue }
                literal.append(wireClip(clip, index: idx + 1))
                literalIDs.insert(clip.id)
                if literal.count >= needed { break }
            }

            guard needle != nil, !hits.isEmpty, literal.count < needed else {
                return .clips(Array(literal.dropFirst(offset).prefix(clamped)))
            }

            // Filter semantic candidates by `filter` before computing the adaptive threshold so
            // kind/age/app filters never let unrelated clips consume the semantic hit budget.
            let eligibleByID: [UUID: (clip: Clip, index: Int)] = ordered.enumerated().reduce(into: [:]) { map, pair in
                guard matchesFilter(pair.element, filter) else { return }
                map[pair.element.id] = (pair.element, pair.offset + 1)
            }
            let filteredHits = hits.filter { eligibleByID[$0.id] != nil }
            let relatedIDs = MeaningSearch.related(filteredHits, excluding: literalIDs)
            let related = relatedIDs.compactMap { id -> WireClip? in
                guard let pair = eligibleByID[id] else { return nil }
                return wireClip(pair.clip, index: pair.index)
            }
            return .clips(Array((literal + related).dropFirst(offset).prefix(clamped)))

        case .get(let index, let reveal):
            _ = reveal
            _ = preferences
            guard let clip = clip(at: index, in: model) else { return .noSuchClip(index) }
            return print(clip, named: "clip \(index)", model: model)

        case .fetch(let id):
            guard let clip = model.clips.first(where: { $0.id.uuidString == id }) else {
                return .error(WireError(code: .noSuchClip, message: "no clip with that id"))
            }
            return print(clip, named: "that clip", model: model)

        case .fetchMedia(let id, _):
            guard let clip = model.clips.first(where: { $0.id.uuidString == id }) else {
                return .error(WireError(code: .noSuchClip, message: "no clip with that id"))
            }
            guard !clip.isVaulted else {
                return .error(
                    WireError(code: .secretWithheld, message: "that clip is in the vault — the CLI will not print it")
                )
            }
            let text = payload(of: clip, model: model)
            let filePath = clip.filePaths?.first
            guard text != nil || filePath != nil else {
                return .refused("that clip has nothing a client can read")
            }
            return .media(
                WireClipMedia(
                    id: clip.id.uuidString,
                    kind: clip.kind.rawValue,
                    createdAt: clip.createdAt,
                    sourceBundleID: clip.sourceBundleID,
                    text: text,
                    filePath: filePath
                )
            )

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

    static func matchesFilter(_ clip: Clip, _ filter: WireClipFilter?) -> Bool {
        guard let filter else { return true }
        if filter.excludeVaulted, clip.isVaulted { return false }
        if let kind = filter.kind, clip.kind.rawValue != kind { return false }
        if let since = filter.since, clip.createdAt < since { return false }
        if let source = filter.sourceBundleID, !source.isEmpty,
           clip.sourceBundleID.range(of: source, options: [.caseInsensitive, .diacriticInsensitive]) == nil
        {
            return false
        }
        return true
    }

    private static func orderedNewestFirst(_ clips: [Clip]) -> [Clip] {
        guard clips.count > 1 else { return clips }
        var prev = clips[0].createdAt
        for i in 1..<clips.count {
            let cur = clips[i].createdAt
            if cur > prev {
                return clips.sorted { $0.createdAt > $1.createdAt }
            }
            prev = cur
        }
        return clips
    }

    /// Reads `model.clips`, not `visibleClips`, which is narrowed by the panel's filter and search.
    /// Numbered before filtering: `get`, `paste` and `rm` take a position in the whole history, not in the matches.
    static func wireClips(
        _ clips: [Clip],
        limit: Int,
        filter: WireClipFilter? = nil,
        where matches: (Clip) -> Bool = { _ in true }
    ) -> [WireClip] {
        let clamped = max(0, min(limit, maxLimit))
        guard clamped > 0 else { return [] }
        let offset = max(0, filter?.offset ?? 0)
        let ordered = orderedNewestFirst(clips)
        var out: [WireClip] = []
        out.reserveCapacity(min(clamped, ordered.count))
        var skipped = 0
        for (idx, clip) in ordered.enumerated() {
            guard matchesFilter(clip, filter) && matches(clip) else { continue }
            if skipped < offset {
                skipped &+= 1
                continue
            }
            out.append(wireClip(clip, index: idx + 1))
            if out.count >= clamped { break }
        }
        return out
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
        let ordered = orderedNewestFirst(model.clips)
        guard index >= 1, index <= ordered.count else { return nil }
        return ordered[index - 1]
    }

    private static func print(_ clip: Clip, named name: String, model: AppModel) -> WireResponse {
        // Refused regardless of `--reveal` and the preference.
        guard !clip.isVaulted else {
            return .error(
                WireError(code: .secretWithheld, message: "\(name) is in the vault — the CLI will not print it")
            )
        }
        return payload(of: clip, model: model).map(WireResponse.text)
            ?? .refused("that clip has nothing a terminal can print")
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
