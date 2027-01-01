import AnnotationCore
import AnnotationRender
import CoreGraphics
import Foundation
import ImageIO
import Observation

@MainActor
@Observable
final class AnnotationRenderService: DerivedReading {
    static let shared = AnnotationRenderService()

    enum State: Equatable, Sendable {
        case running
        case done(Data)
        case failed

        var data: Data? {
            if case .done(let data) = self { return data }
            return nil
        }

        var byteCount: Int? { data?.count }
        var isSettled: Bool { self != .running }
    }

    var blobs: BlobStore?
    var annotations: AnnotationStore?

    weak var thumbnails: ThumbnailCache?

    // MARK: Caches

    private(set) var renders = DerivedStore<Int, State>()

    private var settledRenders: [DerivedKey<Int>] = []

    static let renderBudget = 96 * 1_000_000

    private let flattens = FlattenGate(limit: 2)

    /// `Doc?` per clip: the negative answer must be cached too, or every unannotated card re-reads the disk each frame.
    /// The outer optional is "have we looked", the inner is "is there one".
    private var docs: [UUID: Doc?] = [:]

    private var loadingDocs: Set<UUID> = []

    private var hasSeeded = false

    // MARK: The layer

    @discardableResult
    func doc(clip: Clip) -> Doc? {
        guard let name = clip.blobFilename else { return nil }
        return doc(clip: clip.id, blobFilename: name)
    }

    @discardableResult
    func doc(clip clipID: UUID, blobFilename name: String) -> Doc? {
        if let known = docs[clipID] { return known }
        guard let annotations, !loadingDocs.contains(clipID) else { return nil }
        loadingDocs.insert(clipID)
        Task.detached(priority: .utility) {
            let doc: Doc?
            do {
                doc = try await annotations.load(name)
            } catch {
                NSLog("AnnotationRenderService: \(name) would not decode — \(error)")
                doc = nil
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.loadingDocs.remove(clipID)
                // A save that landed while this read was in flight is newer, and must not be overwritten by it.
                guard self.docs[clipID] == nil else { return }
                self.docs[clipID] = .some(doc)
                // Flatten immediately: nothing else triggers a render for a layer read at launch, so the card would show the unmarked picture.
                if let doc, !doc.isEmpty {
                    self.render(clip: clipID, blobFilename: name, doc: doc)
                }
            }
        }
        return nil
    }

    /// Without this seed, a paste before the per-clip read lands offers no annotated variant and delivers the unmarked picture.
    func seed(clips: [Clip]) {
        guard !hasSeeded, let annotations else { return }
        let named = clips.reduce(into: [UUID: String]()) { names, clip in
            guard clip.kind == .image, let name = clip.blobFilename else { return }
            names[clip.id] = name
        }
        guard !named.isEmpty else { return }
        hasSeeded = true
        Task.detached(priority: .utility) {
            let present = await annotations.names(among: Set(named.values))
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (id, name) in named where self.docs[id] == nil {
                    if present.contains(name) {
                        self.doc(clip: id, blobFilename: name)
                    } else {
                        self.docs[id] = .some(nil)
                    }
                }
            }
        }
    }

    func hasAnnotations(clip: Clip) -> Bool {
        guard let doc = doc(clip: clip) else { return false }
        return !doc.isEmpty
    }

    func itemCount(clip: Clip) -> Int? {
        guard let doc = doc(clip: clip), !doc.isEmpty else { return nil }
        return doc.items.count
    }

    /// Called after the disk write, so a failed save cannot leave the shelf believing in markup that is not there.
    func setDoc(_ doc: Doc?, clip: Clip) {
        let settled = (doc?.isEmpty ?? true) ? nil : doc
        docs[clip.id] = .some(settled)
        renders.clear(clip: clip.id)
        if let name = clip.blobFilename {
            thumbnails?.setAnnotated(nil, for: name)
        }
        if let settled { render(clip: clip, doc: settled) }
    }

    // MARK: Rendering

    func state(clip clipID: UUID, revision: Int, stamp: SourceStamp) -> State? {
        renders.value(clip: clipID, facet: revision, stamp: stamp)
    }

    func state(clip: Clip) -> State? {
        guard let doc = doc(clip: clip), !doc.isEmpty else { return nil }
        return state(clip: clip.id, revision: doc.revision, stamp: Self.stamp(for: clip))
    }

    func data(clip: Clip) -> Data? { state(clip: clip)?.data }

    @discardableResult
    func render(clip: Clip, doc: Doc) -> State {
        guard let name = clip.blobFilename else { return .failed }
        return render(clip: clip.id, blobFilename: name, doc: doc)
    }

    @discardableResult
    func render(clip clipID: UUID, blobFilename name: String, doc: Doc) -> State {
        let stamp = SourceStamp(name)
        if let existing = renders.value(clip: clipID, facet: doc.revision, stamp: stamp) {
            return existing
        }
        guard let blobs else {
            renders.set(.failed, clip: clipID, facet: doc.revision, stamp: stamp)
            return .failed
        }
        let annotations = annotations
        let flattens = flattens
        renders.set(.running, clip: clipID, facet: doc.revision, stamp: stamp)
        Task.detached(priority: .utility) {
            await flattens.acquire()
            let flattened = await Self.flatten(doc, name: name, blobs: blobs, annotations: annotations)
            let state: State = flattened.map { .done($0) } ?? .failed
            await flattens.release()
            await MainActor.run { [weak self] in
                guard let self else { return }
                // A render of a superseded revision or a deleted layer is discarded, or it would put old markup back on the card.
                if let current = self.docs[clipID], current?.revision != doc.revision { return }
                self.settle(state, key: DerivedKey(clip: clipID, facet: doc.revision, stamp: stamp))
                if case .done(let data) = state {
                    self.thumbnails?.setAnnotated(data, for: name)
                }
            }
        }
        return .running
    }

    /// The saved markup drawn into its picture, for a thumbnail that was evicted. Always rendered from disk.
    func flattened(blobFilename name: String) async -> Data? {
        guard let blobs, let annotations,
              let doc = try? await annotations.load(name), !doc.isEmpty else { return nil }
        await flattens.acquire()
        let data = await Self.flatten(doc, name: name, blobs: blobs, annotations: annotations)
        await flattens.release()
        return data
    }

    private nonisolated static func flatten(
        _ doc: Doc, name: String, blobs: BlobStore, annotations: AnnotationStore?
    ) async -> Data? {
        var assets: [UUID: CGImage] = [:]
        if let annotations {
            for id in doc.assetIDs {
                guard let data = await annotations.assetData(
                    AssetName.filename(for: id), for: name
                ), let image = bitmap(data) else { return nil }
                assets[id] = image
            }
        }
        guard assets.count == doc.assetIDs.count,
              let source = await blobs.blobData(name),
              let background = bitmap(source) else { return nil }
        return try? AnnotationRenderer.renderPNG(doc, into: background, assets: assets)
    }

    private func settle(_ state: State, key: DerivedKey<Int>) {
        renders.set(state, clip: key.clip, facet: key.facet, stamp: key.stamp)
        settledRenders = settledRenders.filter { $0 != key } + [key]
        var held = renders.values.reduce(0) { $0 + ($1.byteCount ?? 0) }
        while held > Self.renderBudget, settledRenders.count > 1 {
            let evicted = settledRenders.removeFirst()
            held -= renders.value(
                clip: evicted.clip, facet: evicted.facet, stamp: evicted.stamp
            )?.byteCount ?? 0
            renders.clear(clip: evicted.clip, facet: evicted.facet, stamp: evicted.stamp)
        }
    }

    private nonisolated static func bitmap(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Not stamped on the clip's text: OCR text lands after capture and would invalidate every render.
    nonisolated static func stamp(for clip: Clip) -> SourceStamp {
        SourceStamp(clip.blobFilename)
    }

    // MARK: Pruning

    func prune(keeping ids: Set<UUID>) {
        renders.prune(keeping: ids)
        settledRenders = settledRenders.filter { ids.contains($0.clip) }
        docs = docs.filter { ids.contains($0.key) }
        loadingDocs = loadingDocs.filter { ids.contains($0) }
    }

    func removeAll() {
        renders.removeAll()
        settledRenders = []
        docs = [:]
        loadingDocs = []
        hasSeeded = false
    }
}

private actor FlattenGate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        guard running >= limit else {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}
