import Foundation
import Observation

/// Search by meaning, off until the user turns it on because it starts with a download.
@MainActor
@Observable
final class MeaningSearch {
    enum Status: Equatable {
        case off
        case downloading(Double)
        case ready
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var hasDownloadedModel: Bool = false

    @ObservationIgnored private let model: SearchModel
    @ObservationIgnored private let index: SearchIndex
    @ObservationIgnored private var latest: [Clip]?
    @ObservationIgnored private var setup: Task<Void, Never>?
    @ObservationIgnored private var indexing: Task<Void, Never>?

    init(root: URL) {
        let model = SearchModel(root: root)
        self.model = model
        index = SearchIndex(
            file: root.appending(path: SearchIndex.fileName),
            dimension: SearchModel.dimension,
            embed: { try await model.vector(for: $0) }
        )
        Task { [weak self, model] in
            let installed = await model.isInstalled
            self?.hasDownloadedModel = installed
        }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard setup == nil, status != .ready else { return }
            setup = Task { [weak self] in
                await self?.install()
                self?.setup = nil
            }
        } else {
            setup?.cancel()
            setup = nil
            indexing?.cancel()
            status = .off
            Task { await index.erase() }
        }
    }

    /// Cancels in-flight indexing and erases `search-vectors.bin` synchronously (awaited by `wipeAllData`).
    func eraseIndex() async {
        indexing?.cancel()
        await indexing?.value
        indexing = nil
        latest = []
        await index.erase()
    }

    /// Deletes the downloaded ~112 MB sentence model from disk while Meaning Search is off.
    func removeModel() async {
        setup?.cancel()
        setup = nil
        await eraseIndex()
        await model.uninstall()
        hasDownloadedModel = false
        if status != .off { status = .off }
    }

    private func install() async {
        if await !model.isInstalled { status = .downloading(0) }
        do {
            try await model.install { [weak self] fraction in
                let shown = (fraction * 100).rounded() / 100
                Task { @MainActor in self?.report(shown) }
            }
            guard !Task.isCancelled else { return }
            hasDownloadedModel = true
            status = .ready
            if let latest { clipsChanged(latest) }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            status = .failed((error as? SearchModel.Failure)?.description ?? error.localizedDescription)
        }
    }

    private func report(_ fraction: Double) {
        guard case .downloading(let shown) = status, fraction > shown else { return }
        status = .downloading(fraction)
    }

    // MARK: Index

    /// Waits a moment, so a burst of changes is one pass.
    func clipsChanged(_ clips: [Clip]) {
        latest = clips
        guard status == .ready else { return }
        let previous = indexing
        previous?.cancel()
        indexing = Task(priority: .utility) { [index] in
            await previous?.value
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let items = clips.compactMap { clip in
                clip.meaningText.map { SearchIndex.Item(id: clip.id, text: $0) }
            }
            do { try await index.sync(items) } catch is CancellationError {} catch {
                NSLog("MeaningSearch: could not index the history — \(error)")
            }
        }
    }

    // MARK: Search

    nonisolated static let minimumQueryLength = 3
    nonisolated static let resultLimit = 8

    func hits(for query: String) async -> [SearchIndex.Hit] {
        guard status == .ready, query.trimmingCharacters(in: .whitespaces).count >= Self.minimumQueryLength
        else { return [] }
        return (try? await index.search(query)) ?? []
    }

    /// Clips to show after the literal matches. The bar is higher when words already matched something:
    /// a loose guess is welcome on an empty shelf and noise on a full one.
    nonisolated static func related(_ hits: [SearchIndex.Hit], excluding literal: Set<UUID>) -> [UUID] {
        guard let best = hits.first?.score else { return [] }
        let bar = max(literal.isEmpty ? 0.2 : 0.35, best * 0.7)
        return hits.lazy
            .filter { $0.score >= bar && !literal.contains($0.id) }
            .prefix(resultLimit)
            .map(\.id)
    }
}

extension Clip {
    /// Vaulted clips have none: a vector would be derived from the secret.
    var meaningText: String? {
        guard !isVaulted else { return nil }
        let text: String? = switch kind {
        case .image: imageText
        case .link: [linkTitle, linkSiteName, text].compactMap(\.self).joined(separator: " ")
        case .file: fileName
        case .address: [addressTitle, text].compactMap(\.self).joined(separator: " ")
        case .text, .code: text
        case .color: nil
        }
        // Multi-chunk embedding samples head, middle, and tail across up to 8,000 characters.
        let trimmed = text?.prefix(8_000).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.flatMap { $0.isEmpty ? nil : $0 }
    }
}
