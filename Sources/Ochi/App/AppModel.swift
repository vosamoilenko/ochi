import AnnotationCore
import AnnotationEditor
import CaptureCore
import SwiftUI
import Observation
import ImageIO

@MainActor
@Observable
final class AppModel {
    private(set) var state = PanelState() {
        didSet {
            syncHotFields()
            guard state.filter != oldValue.filter || state.searchQuery != oldValue.searchQuery
            else { return }
            refreshVisibleClips()
            if state.searchQuery != oldValue.searchQuery { searchByMeaning(state.searchQuery) }
        }
    }

    /// Mirrored out of `state` because Observation invalidates per stored property;
    /// hover then invalidates only the readers of this field.
    private(set) var cursorClipID: UUID?
    private(set) var gatheredIDs: Set<UUID> = []

    private(set) var isExpanded = false

    private(set) var lastInput: PanelState.InputSource = .pointer

    private(set) var activeFilter: ClipFilter = .recent

    private(set) var bottomPane: PanelState.BottomPane?

    // MARK: The open edit

    /// Its own property because Observation invalidates per stored property;
    /// a draft inside `state` would re-render every tile on each keystroke.
    private(set) var editSession: EditSession?

    private(set) var annotationCanvas: CanvasModel?

    private(set) var annotationClipID: UUID?

    private(set) var externalEdit: ExternalEditSession?
    private(set) var externalEditClipID: UUID?

    /// Writes are guarded on inequality: assigning an observable property its current value still invalidates its readers.
    private func syncHotFields() {
        if isExpanded != state.isExpanded {
            isExpanded = state.isExpanded
            if isExpanded {
                renderAnnotations()
            }
        }
        if cursorClipID != state.cursorClipID { cursorClipID = state.cursorClipID }
        if lastInput != state.lastInput { lastInput = state.lastInput }
        if activeFilter != state.filter { activeFilter = state.filter }
        if gatheredIDs != state.selection { gatheredIDs = state.selection }
        if bottomPane != state.bottomPane { bottomPane = state.bottomPane }
    }

    private(set) var clips: [Clip] {
        didSet {
            filterCache.removeAll(keepingCapacity: true)
            lastLiteralSearch = nil
            refreshVisibleClips()
            meaning?.clipsChanged(clips)
        }
    }

    struct PendingRecording: Identifiable, Equatable {
        let id: UUID
        let createdAt: Date
        let thumbnail: NSImage?

        static func == (lhs: PendingRecording, rhs: PendingRecording) -> Bool {
            lhs.id == rhs.id && lhs.createdAt == rhs.createdAt && (lhs.thumbnail != nil) == (rhs.thumbnail != nil)
        }
    }

    private(set) var pendingRecordings: [PendingRecording] = []

    var flashingClipIDs: Set<UUID> = []

    var failedClipIDs: Set<UUID> = []

    private var variantOverrides: [UUID: String] = [:]

    private(set) var hint: PasteHint?

    private(set) var pendingDelete: PendingDelete?

    struct PendingDelete: Equatable {
        let ids: [UUID]
        let members: Set<UUID>

        init(ids: [UUID]) {
            self.ids = ids
            self.members = Set(ids)
        }
    }

    private var pendingDeleteExpiryTask: Task<Void, Never>?

    var pendingDeleteExpiry: Duration = DeleteConfirm.expiry

    var openSettings: (() -> Void)?
    var editVideoClip: ((URL) -> Void)?
    var fitVideoClip: ((URL) -> Void)?
    var saveFileAs: ((URL) -> Void)?
    var shareURL: ((URL, NSView?) -> Void)?
    var pinImageURL: ((URL) -> Void)?

    @ObservationIgnored var isClipMenuOpen = false

    var kickRefiners: (@Sendable () async -> Void)?

    private var paste: PasteService?
    private var pasteTarget: NSRunningApplication?

    private let store: ClipStore?
    private let blobs: BlobStore?
    private let annotationStore: AnnotationStore?
    let thumbnails: ThumbnailCache?
    var modifierFlags: @MainActor () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }

    let derived: DerivedReadings

    var reveals: RevealState { derived.reveals }
    var compressions: ImageCompressionService { derived.compressions }
    var annotations: AnnotationRenderService { derived.annotations }

    private let bitwarden: BitwardenBridge

    init(
        clips: [Clip] = [],
        store: ClipStore? = nil,
        blobs: BlobStore? = nil,
        annotationStore: AnnotationStore? = nil,
        bitwarden: BitwardenBridge = BitwardenBridge(),
        derived: DerivedReadings = .shared,
        initialFilter: ClipFilter = .recent,
        startExpanded: Bool = false
    ) {
        self.clips = clips.sorted { $0.createdAt > $1.createdAt }
        self.store = store
        self.blobs = blobs
        self.annotationStore = annotationStore
        self.bitwarden = bitwarden
        self.derived = derived
        self.thumbnails = blobs.map(ThumbnailCache.init(blobs:))
        self.state.filter = initialFilter
        if startExpanded {
            self.state.presentation = .expanded
            self.state.isPinned = true
        }
        // `didSet` does not fire for assignments in init, so seed the shelf here.
        refreshVisibleClips()
        syncHotFields()
    }

    private(set) var visibleClips: [Clip] = []

    private struct FilterBucket {
        let clips: [Clip]
        let ids: [UUID]
        let idSet: Set<UUID>
    }

    @ObservationIgnored private(set) var visibleClipIDs: [UUID] = []
    @ObservationIgnored private(set) var visibleClipIDSet: Set<UUID> = []
    @ObservationIgnored private var filterCache: [ClipFilter: FilterBucket] = [:]
    @ObservationIgnored private var lastLiteralSearch: (filter: ClipFilter, query: String, matches: [Clip])?

    private func cachedBucket(for filter: ClipFilter) -> FilterBucket {
        if let hit = filterCache[filter] { return hit }
        let matched = filter == .recent ? clips : clips.filter { filter.matches($0) }
        let ids = matched.map(\.id)
        let bucket = FilterBucket(clips: matched, ids: ids, idSet: Set(ids))
        filterCache[filter] = bucket
        return bucket
    }

    private func refreshVisibleClips() {
        PerfProbe.shared.measure("visibleClips.refresh") {
            // `clips` is maintained sorted descending by `createdAt`, so filtering preserves order with no O(N log N) re-sort.
            let filter = state.filter
            if let needle = Clip.SearchNeedle(state.searchQuery) {
                let literal = PerfProbe.shared.measure("search.literal") { () -> [Clip] in
                    let source: [Clip]
                    if let prev = lastLiteralSearch,
                       prev.filter == filter,
                       needle.lowered.hasPrefix(prev.query)
                    {
                        source = prev.matches
                    } else {
                        source = cachedBucket(for: filter).clips
                    }
                    let result = source.filter { $0.matchesSearch(needle) }
                    lastLiteralSearch = (filter, needle.lowered, result)
                    return result
                }
                visibleClips = literal + relatedClips(excluding: literal, filter: filter)
                visibleClipIDs = visibleClips.map(\.id)
                visibleClipIDSet = Set(visibleClipIDs)
            } else {
                lastLiteralSearch = nil
                let bucket = cachedBucket(for: filter)
                visibleClips = bucket.clips
                visibleClipIDs = bucket.ids
                visibleClipIDSet = bucket.idSet
            }
            // `clips`, not `visibleClips`: a filtered-out row still exists, and its external edit must survive.
            if let id = externalEditClipID, !clips.contains(where: { $0.id == id }) {
                endExternalEdit()
            }
        }
    }

    // MARK: Search by meaning

    @ObservationIgnored var meaning: MeaningSearch?
    @ObservationIgnored private var meaningTask: Task<Void, Never>?
    @ObservationIgnored private var meaningHits: (query: String, hits: [SearchIndex.Hit]) = ("", [])

    /// Word matches show at once; related clips join after them when the model answers, so nothing moves under the cursor.
    private func searchByMeaning(_ query: String) {
        meaningTask?.cancel()
        guard let meaning, !query.isEmpty else { return }
        meaningTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let hits = await PerfProbe.shared.measureAsync("search.meaning") {
                await meaning.hits(for: query)
            }
            guard !Task.isCancelled, let self, state.searchQuery == query, !hits.isEmpty else { return }
            meaningHits = (query, hits)
            refreshVisibleClips()
            realignSelection()
        }
    }

    func settleMeaningSearch() async {
        await meaningTask?.value
    }

    private func relatedClips(excluding literal: [Clip], filter: ClipFilter) -> [Clip] {
        guard meaningHits.query == state.searchQuery, !meaningHits.hits.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: clips.lazy.filter(filter.matches).map { ($0.id, $0) })
        let hits = meaningHits.hits.filter { byID[$0.id] != nil }
        return MeaningSearch.related(hits, excluding: Set(literal.map(\.id))).compactMap { byID[$0] }
    }

    var newestClip: Clip? {
        clips.first
    }

    var selectedClip: Clip? {
        state.cursorClipID.flatMap { id in visibleClips.first { $0.id == id } }
    }

    var selectedClips: [Clip] {
        visibleClips.filter { state.selection.contains($0.id) }
    }

    var hasSelection: Bool { !state.selection.isEmpty }

    var selectionHasUnfavorited: Bool {
        visibleClips.contains { state.selection.contains($0.id) && !$0.isFavorite }
    }

    func targets(of clip: Clip) -> [Clip] {
        state.selection.contains(clip.id) ? selectedClips : [clip]
    }

    func attach(paste: PasteService) {
        self.paste = paste
    }

    func send(_ action: PanelAction) {
        if case .hover = action, !Preferences.shared.hoverSelectsEnabled { return }
        let next = reduce(state, action, visible: visibleClipIDs)
        guard next != state else { return }

        if selectionNotice != nil { selectionNotice = nil }

        if case .hover = action { PerfProbe.shared.count("state.hoverChange") }

        if next.presentation == .expanded, state.presentation != .expanded {
            pasteTarget = NSWorkspace.shared.frontmostApplication
            if hint != nil { hint = nil }
        }

        if !next.isExpanded || next.selection != state.selection {
            cancelPendingDelete()
        }

        if state.isShowingVault, !next.isShowingVault {
            closeVault()
        }

        if state.isEditing, !next.isEditing {
            releaseEditing()
        }

        // No animation when the pane changes: the window re-frames in one step, and animating across it makes the panel drop and recover.
        let animation = next.bottomPane == state.bottomPane ? action.animation : nil
        withAnimation(animation) { state = next }
        realignSelection()
        // Re-frame in this turn: the height observation hops a turn, leaving one frame where shell and window heights disagree.
        onStateSettled?()
    }

    var onStateSettled: (@MainActor () -> Void)?

    private func realignSelection() {
        let clamped = clampSelection(state, visible: visibleClipIDs, live: visibleClipIDSet)
        guard clamped != state else { return }
        let endsEditing = state.isEditing && !clamped.isEditing
        state = clamped
        if endsEditing { releaseEditing() }
    }

    private func releaseEditing() {
        clearEditSession()
        endAnnotationSession()
    }

    // MARK: Keyboard commands

    func openSearchFromToolbar() {
        if state.isSearching {
            send(.endSearch)
            return
        }
        send(.beginSearch(""))
    }

    var isShowingFavorites: Bool { state.filter == .favorites }

    func toggleFavoritesFilter() {
        send(.select(isShowingFavorites ? .recent : .favorites))
    }

    var isShowingImages: Bool { state.filter == .images }

    func toggleImagesFilter() {
        send(.select(isShowingImages ? .recent : .images))
    }

    func showSettings() {
        if !state.isPinned { send(.dismiss) }
        openSettings?()
    }

    func copySelected() {
        if confirmPendingDelete() { return }
        if hasSelection {
            copy(selectedClips)
            return
        }
        guard let selectedClip else { return }
        copy(selectedClip)
    }

    func copyFromCard(_ clip: Clip) {
        cancelPendingDelete()
        let targets = targets(of: clip)
        if targets.count > 1 {
            copy(targets)
        } else {
            copy(clip)
        }
    }

    func toggleFavoriteSelected() {
        if hasSelection {
            toggleFavorite(selectedClips)
            return
        }
        guard let id = state.cursorClipID else { return }
        toggleFavorite(id)
    }

    func deleteSelected() {
        if hasSelection {
            requestDelete(selectedClips, undoAvailable: undoIsReachable)
            return
        }
        guard let id = state.cursorClipID else { return }
        guard isDeletable(id) else { return }
        // Move first, so the selection lands on the neighbour instead of the front of the shelf when the clamp runs.
        let visible = visibleClipIDs
        if let index = visible.firstIndex(of: id) {
            let neighbour = index + 1 < visible.count ? visible[index + 1] : visible[safe: index - 1]
            state.cursorClipID = neighbour
        }
        delete(id)
    }

    // MARK: Card gestures

    @discardableResult
    func deleteFromCard(_ clip: Clip) -> Bool {
        requestDelete(targets(of: clip), undoAvailable: undoIsReachable)
    }

    func favoriteFromCard(_ clip: Clip) {
        toggleFavorite(targets(of: clip))
    }

    func variant(for clip: Clip) -> ClipVariant? {
        let type = clip.kind.type
        let available = type.variants(for: clip)
        if let id = variantOverrides[clip.id], let chosen = available.first(where: { $0.id == id }) {
            return chosen
        }
        return type.defaultVariant(for: clip)
    }

    func cycleVariant(_ clip: Clip, _ move: VariantMove) {
        let available = clip.kind.type.variants(for: clip)
        guard available.count > 1, let current = variant(for: clip) else { return }
        let index = available.firstIndex(of: current) ?? 0
        let step = move == .next ? 1 : -1
        let target = available[(index + step + available.count) % available.count]
        withAnimation(Motion.contentFade) {
            variantOverrides[clip.id] = target.id
        }
        startCompression(clip, variant: target)
        startAnnotationRender(clip)
    }

    private func startCompression(_ clip: Clip, variant: ClipVariant?) {
        guard clip.kind == .image,
              let optimization = ImageClipType.optimization(for: variant)
        else { return }
        compressions.compress(clip: clip, optimization: optimization)
    }

    func compression(for clip: Clip) -> ImageCompressionService.State? {
        guard clip.kind == .image,
              let optimization = ImageClipType.optimization(for: variant(for: clip))
        else { return nil }
        return compressions.state(clip: clip, optimization: optimization)
    }

    func startAnnotationRender(_ clip: Clip) {
        guard clip.kind == .image, let doc = annotations.doc(clip: clip), !doc.isEmpty else {
            return
        }
        annotations.render(clip: clip, doc: doc)
    }

    func renderAnnotations() {
        for clip in visibleClips where clip.kind == .image {
            startAnnotationRender(clip)
        }
    }

    func annotationCount(for clip: Clip) -> Int? {
        guard clip.kind == .image else { return nil }
        return annotations.itemCount(clip: clip)
    }

    func cycleVariantSelected(_ move: VariantMove) {
        guard let clip = selectedClip else { return }
        cycleVariant(clip, move)
    }

    // MARK: Reveal

    func revealSelected() {
        guard let clip = selectedClip, clip.isVaulted else { return }
        guard !reveals.isRevealed(clip.id) else { return reveals.hide(clip: clip) }
        Task { await reveals.reveal(clip: clip) }
    }

    func revealFromCard(_ clip: Clip) {
        guard clip.isVaulted else { return }
        Task { await reveals.reveal(clip: clip) }
    }

    // MARK: Send to Bitwarden

    func sendToBitwarden(_ clip: Clip) {
        guard clip.isVaulted, Preferences.shared.bitwardenEnabled, let paste else { return }
        let bitwarden = self.bitwarden
        let notes = Self.bitwardenItemNotes(for: clip)
        Task {
            guard let secret = await paste.vaultedPlaintext(of: clip.id), !secret.isEmpty else {
                return flashFailure(clip.id)
            }
            do {
                try await bitwarden.createLogin(name: "Secret", notes: notes, password: secret)
                flashSuccess(clip.id)
            } catch {
                NSLog("AppModel: send to Bitwarden failed — \(error)")
                flashFailure(clip.id)
            }
        }
    }

    private static func bitwardenItemNotes(for clip: Clip) -> String {
        let when = clip.createdAt.formatted(date: .abbreviated, time: .shortened)
        return "Copied from \(clip.sourceBundleID) on \(when). Sent from Ochi."
    }

    private func flashSuccess(_ id: UUID) {
        flashingClipIDs.insert(id)
        Task {
            try? await Task.sleep(for: .milliseconds(220))
            flashingClipIDs.remove(id)
        }
    }

    private func flashFailure(_ id: UUID) {
        failedClipIDs.insert(id)
        Task {
            try? await Task.sleep(for: .milliseconds(220))
            failedClipIDs.remove(id)
        }
    }

    func colorFormat(for clip: Clip) -> ColorFormat {
        variant(for: clip).flatMap { ColorFormat(rawValue: $0.id) } ?? Preferences.shared.colorFormat
    }

    func colorText(for clip: Clip) -> String {
        clip.colorString(in: colorFormat(for: clip))
    }

    // MARK: Merge

    private(set) var selectionNotice: String?

    static let mergeNoticeText = "Select two or more clips to merge"

    func mergeSelected(keepingSources: Bool = false) {
        guard mergeWork == nil else { return }
        let clips = selectedClips
        guard clips.count > 1 else {
            selectionNotice = Self.mergeNoticeText
            return
        }
        let items = clips.reversed().map { clip in
            PasteService.BatchItem(
                clip: clip,
                variant: variant(for: clip),
                colorFormat: colorFormat(for: clip)
            )
        }
        mergeWork = Task { [weak self] in
            guard let self else { return }
            defer { self.mergeWork = nil }
            // Read the sources before deleting them, in one task: a consuming merge must not delete rows it has not read.
            guard let paste, let store, let text = await paste.text(batch: items) else {
                selectionNotice = Self.mergeNoticeText
                return
            }
            do {
                let merged = try await store.capture(.text(text), source: Self.mergeSource)
                if !keepingSources {
                    // A dedupe can return one of the sources as the merged row, so it is excluded from the delete.
                    delete(clips.map(\.id).filter { $0 != merged.id })
                    // `delete` queues its store write behind `undoWork`; without settling, the refresh can land first and restore the sources.
                    await settleUndoWork()
                }
                await refresh()
                send(.clearSelection)
                await kickRefiners?()
            } catch {
                NSLog("AppModel: merge write failed — \(error)")
                selectionNotice = Self.mergeNoticeText
            }
        }
    }

    private var mergeWork: Task<Void, Never>?

    func settleMergeWork() async {
        await mergeWork?.value
    }

    static let mergeSource = "merge"

    func extendSelection(to clip: Clip) {
        send(.extendSelection(clip.id))
    }

    func toggleSelection(of clip: Clip) {
        send(.toggleSelection(clip.id))
    }

    func deleteFromPointer() {
        if hasSelection {
            requestDelete(selectedClips, undoAvailable: false)
            return
        }
        guard let id = state.cursorClipID else { return }
        delete(id)
    }

    // MARK: The favorite lock

    func isDeletable(_ clip: Clip) -> Bool { !clip.isFavorite }

    func isDeletable(_ id: UUID) -> Bool {
        clips.first { $0.id == id }.map(isDeletable) ?? false
    }

    private func deletable(_ ids: [UUID]) -> [UUID] {
        let locked = Set(clips.lazy.filter(\.isFavorite).map(\.id))
        return ids.filter { !locked.contains($0) }
    }

    func refresh() async {
        PerfProbe.shared.count("model.refresh")
        guard let store else { return }
        do {
            let records = try await store.records()
            clips = records.map(Clip.init)
            derived.annotations.seed(clips: clips)
            reveals.adopt(references: records.reduce(into: [UUID: String]()) { references, record in
                references[record.id] = record.vaultRef
            })
            realignSelection()
        } catch {
            NSLog("AppModel: failed to load clips — \(error)")
        }
    }

    func toggleFavorite(_ id: UUID) {
        guard let current = clips.first(where: { $0.id == id }) else { return }
        let isFavorite = !current.isFavorite
        withAnimation(Motion.contentFade) {
            clips = Self.updating(clips, id) { $0.isFavorite = isFavorite }
        }
        persist { try await $0.setFavorite(id, isFavorite) }
    }

    // MARK: Editing in place

    static func isEditable(_ clip: Clip) -> Bool {
        EditSession.isEditable(clip)
    }

    func isEditing(_ clip: Clip) -> Bool {
        state.isEditing && editSession?.clipID == clip.id
    }

    func beginEditing(_ clip: Clip? = nil) {
        guard let clip = clip ?? selectedClip else { return }
        if clip.isVideoFile, !clip.isMissing, let url = clip.fileURL {
            openVideoEditor(for: url)
            return
        }
        if state.cursorClipID != clip.id {
            state.cursorClipID = clip.id
        }
        if Self.isAnnotatable(clip) {
            beginAnnotating(clip)
            return
        }
        guard let session = EditSession.begin(clip) else { return }
        editSession = session
        send(.beginEditing)
        if !state.isEditing { clearEditSession() }
    }

    func openVideoEditor(for url: URL) {
        if !state.isPinned { send(.dismiss) }
        editVideoClip?(url)
    }

    func revealInFinder(_ clip: Clip) {
        guard let url = clip.fileURL, FileManager.default.fileExists(atPath: url.path) else {
            flashFailure(clip.id)
            return
        }
        if !state.isPinned { send(.dismiss) }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func fitVideo(_ clip: Clip) {
        guard clip.isVideoFile, let url = clip.fileURL, FileManager.default.fileExists(atPath: url.path) else {
            flashFailure(clip.id)
            return
        }
        if !state.isPinned { send(.dismiss) }
        fitVideoClip?(url)
    }

    func saveClipAs(_ clip: Clip) {
        if let url = clip.fileURL, FileManager.default.fileExists(atPath: url.path) {
            if !state.isPinned { send(.dismiss) }
            saveFileAs?(url)
            return
        }
        guard clip.kind == .image else { return }
        Task { [weak self] in
            guard let self, let url = await self.materializeImageURL(for: clip) else {
                self?.flashFailure(clip.id)
                return
            }
            if !self.state.isPinned { self.send(.dismiss) }
            self.saveFileAs?(url)
        }
    }

    func pinImage(_ clip: Clip) {
        guard clip.kind == .image else { return }
        Task { [weak self] in
            guard let self, let url = await self.materializeImageURL(for: clip) else {
                self?.flashFailure(clip.id)
                return
            }
            if !self.state.isPinned { self.send(.dismiss) }
            self.pinImageURL?(url)
        }
    }

    func shareClip(_ clip: Clip, from anchorView: NSView?) {
        if let url = clip.fileURL, FileManager.default.fileExists(atPath: url.path) {
            shareURL?(url, anchorView)
            return
        }
        guard clip.kind == .image else { return }
        Task { [weak self] in
            guard let self, let url = await self.materializeImageURL(for: clip) else {
                self?.flashFailure(clip.id)
                return
            }
            self.shareURL?(url, anchorView)
        }
    }

    private func materializeImageURL(for clip: Clip) async -> URL? {
        guard let name = clip.blobFilename, let blobs else { return nil }
        if variant(for: clip)?.id == ImageClipType.annotatedVariantID,
           let data = derived.annotations.data(clip: clip) {
            return ClipFile.write(data, extension: "png", at: Date(), in: ClipFile.directory)
        }
        let url = await blobs.blobURL(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func typed(_ text: String) {
        guard state.isEditing, let session = editSession else { return }
        let next = session.typed(text)
        editSession = next
        send(.editDirtyChanged(next.isDirty))
    }

    /// Commit before `send`: a closing session drops its draft there.
    func saveEdit() {
        if let commit = editSession?.commit {
            commitEdit(commit.id, text: commit.text)
        }
        send(.saveEdit)
    }

    private func clearEditSession() {
        editSession = nil
    }

    // MARK: Annotating in place

    static func isAnnotatable(_ clip: Clip) -> Bool {
        guard !clip.isVaulted, clip.kind == .image else { return false }
        return clip.blobFilename != nil
    }

    func isAnnotating(_ clip: Clip) -> Bool {
        state.isEditing && annotationClipID == clip.id
    }

    func beginAnnotating(_ clip: Clip? = nil) {
        guard let clip = clip ?? selectedClip, Self.isAnnotatable(clip),
              let name = clip.blobFilename, let blobs
        else { return }
        let canvas = annotationCanvas ?? makeAnnotationCanvas()
        annotationCanvas = canvas
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                await blobs.blobData(name).flatMap(Self.bitmap)
            }.value
            guard let image, let self, self.selectedClip?.id == clip.id else { return }
            self.saveAnnotationIfDirty()
            canvas.setBackdrop(image)
            await canvas.open(name, discardingChanges: true)
            guard self.selectedClip?.id == clip.id, self.state.isExpanded else {
                if self.annotationClipID == nil {
                    canvas.setBackdrop(nil, adoptingSize: false)
                } else {
                    self.send(.cancelEdit)
                }
                return
            }
            self.annotationClipID = clip.id
            self.send(.beginEditing)
            if !self.state.isEditing { self.endAnnotationSession() }
        }
    }

    private func makeAnnotationCanvas() -> CanvasModel {
        let storage = annotationStore.map { store in
            AnnotationSaves(store: store) { [weak self] doc, name in
                self?.publishAnnotation(doc, blobFilename: name)
            }
        }
        let canvas = CanvasModel(
            profile: .annotation,
            storage: storage,
            toolStates: AnnotationToolStateStore()
        )
        watchAnnotationEdits(canvas)
        return canvas
    }

    var annotationAutosaveDelay: Duration = .milliseconds(750)
    private var annotationAutosave: Task<Void, Never>?

    /// `withObservationTracking` fires once per registration, so each change registers the next one.
    private func watchAnnotationEdits(_ canvas: CanvasModel) {
        withObservationTracking {
            _ = canvas.doc
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.annotationEdited(canvas) }
        }
    }

    private func annotationEdited(_ canvas: CanvasModel) {
        watchAnnotationEdits(canvas)
        guard annotationClipID != nil, canvas.isDirty else { return }
        annotationAutosave?.cancel()
        let delay = annotationAutosaveDelay
        annotationAutosave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.saveAnnotationIfDirty()
        }
    }

    private func saveAnnotationIfDirty() {
        guard let canvas = annotationCanvas, canvas.isDirty else { return }
        canvas.saveDocument()
    }

    func publishAnnotation(_ doc: Doc, blobFilename name: String) {
        guard let clip = clips.first(where: { $0.blobFilename == name }) else { return }
        let settled = doc.isEmpty ? nil : doc
        if !Self.sameAnnotation(derived.annotations.doc(clip: clip), settled) {
            derived.annotations.setDoc(settled, clip: clip)
            if variantOverrides[clip.id] != nil { variantOverrides[clip.id] = nil }
            if clip.id == newestClip?.id { undeliveredAnnotation = clip.id }
        }
        deliverSavedAnnotation()
    }

    private var undeliveredAnnotation: UUID?
    private var annotationDelivery: Task<Void, Never>?

    private func deliverSavedAnnotation() {
        guard let id = undeliveredAnnotation, annotationClipID != id else { return }
        undeliveredAnnotation = nil
        guard let clip = newestClip, clip.id == id, let paste else { return }
        let variant = derived.annotations.doc(clip: clip).map { _ in
            ClipVariant(id: ImageClipType.annotatedVariantID, label: "Annotated")
        }
        let previous = annotationDelivery
        previous?.cancel()
        annotationDelivery = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            _ = await paste.deliver(
                clip,
                mode: PasteService.Mode(plainOnly: false, autoPaste: false),
                variant: variant,
                to: nil
            )
        }
    }

    /// Ignores `revision`: it moves on every mutation, including ones that undo each other.
    private static func sameAnnotation(_ one: Doc?, _ other: Doc?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        return one.canvasSize == other.canvasSize && one.crop == other.crop
            && one.items == other.items
    }

    private nonisolated static func bitmap(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func handleAnnotationKey(_ stroke: KeyStroke) -> Bool {
        guard let canvas = annotationCanvas else { return false }
        return canvas.handle(stroke.editorStroke)
    }

    func toggleAnnotationChrome() {
        annotationCanvas?.perform(.toggleChrome)
    }

    func saveAnnotation() {
        send(.saveEdit)
    }

    private func endAnnotationSession() {
        annotationAutosave?.cancel()
        annotationAutosave = nil
        saveAnnotationIfDirty()
        annotationClipID = nil
        annotationCanvas?.setBackdrop(nil, adoptingSize: false)
        deliverSavedAnnotation()
    }

    // MARK: Editing somewhere else

    func openInExternalEditor(
        _ clip: Clip,
        directory: URL = ClipFile.directory,
        open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        guard Self.isEditable(clip) else { return }
        endExternalEdit()
        let id = clip.id
        let session = ExternalEditSession.begin(
            text: clip.text ?? "",
            language: clip.codeLanguage,
            directory: directory,
            open: open
        ) { [weak self] text in
            self?.commitEdit(id, text: text)
        }
        guard let session else {
            flashFailure(id)
            return
        }
        externalEdit = session
        externalEditClipID = id
    }

    func endExternalEdit() {
        externalEdit?.end()
        externalEdit = nil
        externalEditClipID = nil
    }

    func commitEdit(_ id: UUID, text: String) {
        guard let current = clips.first(where: { $0.id == id }), current.text != text else { return }
        withAnimation(Motion.contentFade) {
            clips = Self.updating(clips, id) { $0.text = text }
        }

        if let store {
            Task {
                do {
                    let outcome = try await store.setText(id, text)
                    if case let .mergedWith(mergedID) = outcome {
                        if clips.first(where: { $0.id == mergedID })?.isFavorite == true {
                            clips = Self.updating(clips, id) { $0.isFavorite = true }
                        }
                        clips = clips.filter { $0.id != mergedID }
                        if variantOverrides[mergedID] != nil { variantOverrides[mergedID] = nil }
                        let surviving = Set(clips.map(\.id))
                        derived.prune(keeping: surviving)
                        realignSelection()
                    }
                    collectBlobGarbage()
                    await kickRefiners?()
                } catch {
                    NSLog("AppModel: store write failed — \(error)")
                }
            }
        }
        realignSelection()
    }

    func toggleFavorite(_ batch: [Clip]) {
        let ids = Set(batch.map(\.id))
        let live = clips.filter { ids.contains($0.id) }
        guard !live.isEmpty else { return }
        let isFavorite = live.contains { !$0.isFavorite }
        withAnimation(Motion.contentFade) {
            clips = Self.updating(clips, ids) { $0.isFavorite = isFavorite }
        }
        let batch = Array(ids)
        persist { try await $0.setFavorite(batch, isFavorite) }
    }

    private static func updating(
        _ clips: [Clip],
        _ id: UUID,
        _ transform: (inout Clip) -> Void
    ) -> [Clip] {
        updating(clips, [id], transform)
    }

    private static func updating(
        _ clips: [Clip],
        _ ids: Set<UUID>,
        _ transform: (inout Clip) -> Void
    ) -> [Clip] {
        clips.map { clip in
            guard ids.contains(clip.id) else { return clip }
            var updated = clip
            transform(&updated)
            return updated
        }
    }

    // MARK: Confirmed deletes

    var undoIsReachable: Bool { state.holdsKeyWindow }

    @discardableResult
    func requestDelete(_ clips: [Clip], undoAvailable: Bool = false) -> Bool {
        // By id against the live list: a tile's `Clip` can carry a stale favorite flag.
        let ids = deletable(clips.map(\.id))
        guard !ids.isEmpty else { return false }
        guard DeleteConfirm.required(forTargetCount: ids.count, undoAvailable: undoAvailable) else {
            cancelPendingDelete()
            delete(ids)
            return true
        }
        beginPendingDelete(ids)
        return false
    }

    private func beginPendingDelete(_ ids: [UUID]) {
        // Idempotent for the same set: a held key repeats every ~30ms and would keep pushing the expiry out.
        guard pendingDelete?.ids != ids else { return }
        cancelPendingVaultDelete()
        pendingDeleteExpiryTask?.cancel()
        pendingDelete = PendingDelete(ids: ids)
        pendingDeleteExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.pendingDeleteExpiry ?? DeleteConfirm.expiry)
            guard !Task.isCancelled, let self else { return }
            withAnimation(Motion.contentFade) { self.cancelPendingDelete() }
        }
    }

    @discardableResult
    func confirmPendingDelete() -> Bool {
        if let entry = pendingVaultDelete {
            cancelPendingVaultDelete()
            Task { await deleteVaultEntry(entry) }
            return true
        }
        guard let pending = pendingDelete else { return false }
        cancelPendingDelete()
        withAnimation(Motion.contentFade) { delete(pending.ids) }
        return true
    }

    func cancelPendingDelete() {
        cancelPendingVaultDelete()
        guard pendingDelete != nil || pendingDeleteExpiryTask != nil else { return }
        pendingDeleteExpiryTask?.cancel()
        pendingDeleteExpiryTask = nil
        pendingDelete = nil
    }

    var isConfirmingDelete: Bool { pendingDelete != nil || pendingVaultDelete != nil }

    var pendingDeleteCount: Int? { pendingDelete?.ids.count }

    var pendingDeleteQuestion: String? {
        if let entry = pendingVaultDelete {
            return entry.isOrphan ? "Delete this orphaned secret?" : "Delete this secret and its clip?"
        }
        if let count = pendingDeleteCount { return "Delete \(count) clips?" }
        return nil
    }

    func isPendingDelete(_ clip: Clip) -> Bool {
        pendingDelete?.members.contains(clip.id) ?? false
    }

    func settlePendingDeleteExpiry() async {
        await pendingDeleteExpiryTask?.value
    }

    func delete(_ id: UUID) {
        delete([id])
    }

    func delete(_ ids: [UUID]) {
        let order = deletable(ids)
        let doomed = Set(order)
        guard !doomed.isEmpty else { return }
        clips = clips.filter { !doomed.contains($0.id) }
        if !variantOverrides.isEmpty, variantOverrides.keys.contains(where: doomed.contains) {
            variantOverrides = variantOverrides.filter { !doomed.contains($0.key) }
        }
        derived.prune(keeping: Set(clips.map(\.id)))
        thumbnails?.prune(keeping: Self.blobFilenames(of: clips))
        captureThenDelete(order)
        realignSelection()
    }

    private static func blobFilenames(of clips: [Clip]) -> Set<String> {
        clips.reduce(into: Set<String>()) { names, clip in
            for name in [clip.blobFilename, clip.linkImageFilename, clip.linkIconFilename] {
                if let name { names.insert(name) }
            }
        }
    }

    // MARK: ⌘Z

    struct ClipRemoval: UndoableRemoval {
        let snapshots: [ClipStore.ClipSnapshot]

        var blobFilenames: Set<String> {
            snapshots.reduce(into: Set<String>()) { $0.formUnion($1.blobFilenames) }
        }

        var heldBytes: Int { snapshots.reduce(0) { $0 + $1.heldBytes } }
    }

    private(set) var undoStack = UndoStack<ClipRemoval>()

    /// Serialises capture/delete/restore store writes; `persist` starts unordered Tasks and cannot order them.
    private var undoWork: Task<Void, Never>?

    func settleUndoWork() async {
        await undoWork?.value
    }

    /// Snapshot, then delete, in one task: `snapshots(_:)` on an already-deleted id returns nothing.
    private func captureThenDelete(_ ids: [UUID]) {
        guard let store else { return }
        enqueueUndoWork {
            do {
                let snapshots = try await store.snapshots(ids)
                if !snapshots.isEmpty { self.push(ClipRemoval(snapshots: snapshots)) }
            } catch {
                NSLog("AppModel: could not capture clips for undo — \(error)")
            }
            do { try await store.delete(ids) } catch {
                NSLog("AppModel: store write failed — \(error)")
            }
            self.collectBlobGarbage()
        }
    }

    /// The pop runs inside the `undoWork` chain so it cannot overtake a pending delete's push.
    func undo() {
        guard let store else { return }
        enqueueUndoWork {
            let (rest, entry) = self.undoStack.popped()
            guard let entry else { return }
            self.undoStack = rest
            do {
                try await store.restore(entry.snapshots)
            } catch {
                NSLog("AppModel: undo failed — \(error)")
            }
            await self.refresh()
        }
    }

    private func push(_ removal: ClipRemoval) {
        undoStack = UndoStack(depth: Preferences.shared.undoDepth, entries: undoStack.entries)
            .pushing(removal)
    }

    private func enqueueUndoWork(_ work: @escaping @MainActor () async -> Void) {
        let previous = undoWork
        undoWork = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    func wipeAllData() async {
        // Let queued delete/undo writes land first, or they write rows back after the wipe.
        await undoWork?.value
        endExternalEdit()
        endAnnotationSession()
        clips = clips.filter(\.isVaulted)
        variantOverrides = [:]
        // Through the canceller: the expiry task holds its own reference and would still fire.
        cancelPendingDelete()
        undoStack = UndoStack(depth: Preferences.shared.undoDepth)
        derived.removeAll()
        thumbnails?.removeAll()
        do {
            try await store?.wipeAll(includeVault: false)
        } catch {
            NSLog("AppModel: wipe failed — \(error)")
        }
        _ = await blobs?.collectGarbage(keeping: [])
        _ = await annotationStore?.collectGarbage(keeping: [])
        await meaning?.eraseIndex()
        realignSelection()
    }

    func vaultItemCount() async -> Int? {
        guard let store else { return nil }
        return try? await store.vaultItemCount()
    }

    /// Loads optional read-only media (local blob path and resized JPEG preview) for multimodal clients such as `ochi mcp`.
    func clipMediaData(
        for clip: Clip,
        includeImage: Bool,
        maxPixel: Int = 1280
    ) async -> (filePath: String?, imageData: Data?, imageMimeType: String?) {
        guard !clip.isVaulted else { return (nil, nil, nil) }
        guard let name = clip.blobFilename, let blobs else {
            return (clip.filePaths?.first, nil, nil)
        }
        let diskURL = await blobs.blobURL(name)
        let blobExists = FileManager.default.fileExists(atPath: diskURL.path)
        let filePath = clip.filePaths?.first ?? (blobExists ? diskURL.path : nil)
        guard includeImage else { return (filePath, nil, nil) }

        let raw: Data? = if clip.kind == .image {
            await blobs.blobData(name)
        } else {
            await blobs.thumbnailData(name)
        }
        guard let raw, let jpeg = Thumbnailer.jpeg(from: raw, maxPixel: maxPixel, quality: 0.8) else {
            return (filePath, nil, nil)
        }
        return (filePath, jpeg, "image/jpeg")
    }

    // MARK: The vault pane

    private(set) var vaultEntries: [VaultInventoryEntry] = []

    private(set) var isReadingVault = false

    private(set) var vaultNotice: String?

    var isShowingVault: Bool { state.isShowingVault }

    func toggleVault() {
        send(.toggleVault)
        if state.isShowingVault {
            Task { await loadVaultInventory() }
        } else {
            closeVault()
        }
    }

    func closeVault() {
        cancelPendingVaultDelete()
        reveals.clearVaultReferences()
        if !vaultEntries.isEmpty { vaultEntries = [] }
        if vaultNotice != nil { vaultNotice = nil }
        if isReadingVault { isReadingVault = false }
    }

    func loadVaultInventory() async {
        guard let store else { return }
        isReadingVault = true
        defer { isReadingVault = false }
        do {
            let entries = try await store.vaultInventory()
            guard state.isShowingVault else { return }
            vaultEntries = entries
            vaultNotice = entries.isEmpty ? "The vault is empty." : nil
            reveals.adopt(
                vaultReferences: entries.reduce(into: [UUID: String]()) { references, entry in
                    guard let id = RevealState.revealID(forVaultRef: entry.entry.ref) else {
                        return
                    }
                    references[id] = entry.entry.ref
                }
            )
        } catch {
            NSLog("AppModel: could not read the vault — \(error)")
            guard state.isShowingVault else { return }
            vaultEntries = []
            vaultNotice = "The Keychain would not open the vault."
        }
    }

    func toggleVaultReveal(_ entry: VaultInventoryEntry) {
        guard let id = RevealState.revealID(forVaultRef: entry.entry.ref) else { return }
        guard !reveals.isRevealed(id) else { return reveals.hide(clipID: id) }
        Task { await reveals.reveal(clipID: id) }
    }

    func vaultReveal(_ entry: VaultInventoryEntry) -> String? {
        RevealState.revealID(forVaultRef: entry.entry.ref).flatMap(reveals.text(for:))
    }

    private(set) var pendingVaultDelete: VaultInventoryEntry?
    private var pendingVaultDeleteExpiryTask: Task<Void, Never>?

    func requestVaultDelete(_ entry: VaultInventoryEntry) {
        guard pendingVaultDelete != entry else { return }
        cancelPendingDelete()
        withAnimation(Motion.contentFade) { pendingVaultDelete = entry }
        pendingVaultDeleteExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.pendingDeleteExpiry ?? DeleteConfirm.expiry)
            guard !Task.isCancelled, let self else { return }
            withAnimation(Motion.contentFade) { self.cancelPendingVaultDelete() }
        }
    }

    func cancelPendingVaultDelete() {
        guard pendingVaultDelete != nil || pendingVaultDeleteExpiryTask != nil else { return }
        pendingVaultDeleteExpiryTask?.cancel()
        pendingVaultDeleteExpiryTask = nil
        pendingVaultDelete = nil
    }

    func isPendingVaultDelete(_ entry: VaultInventoryEntry) -> Bool {
        pendingVaultDelete?.id == entry.id
    }

    func deleteVaultEntry(_ entry: VaultInventoryEntry) async {
        if let id = RevealState.revealID(forVaultRef: entry.entry.ref) { reveals.hide(clipID: id) }
        do {
            try await store?.deleteVaultEntry(ref: entry.entry.ref)
        } catch {
            NSLog("AppModel: could not delete the vault item — \(error)")
        }
        await refresh()
        if state.isShowingVault { await loadVaultInventory() }
    }

    func eraseVault() async {
        // Before the store call, so a racing reveal cannot resolve a reference to an item already gone.
        reveals.removeAll()
        do {
            try await store?.eraseVault()
        } catch {
            NSLog("AppModel: could not erase the vault — \(error)")
        }
        await refresh()
        if state.isShowingVault { await loadVaultInventory() }
    }

    /// The keep set includes the undo stack, or an undone image clip would point at a deleted blob.
    func collectBlobGarbage() {
        guard let store, let blobs else { return }
        let held = undoStack.blobFilenames
        let annotationStore = self.annotationStore
        Task {
            do {
                let live = try await store.liveBlobFilenames()
                let keep = live.union(held)
                let removed = await blobs.collectGarbage(keeping: keep)
                if removed > 0 { NSLog("AppModel: collected \(removed) orphaned blob file(s)") }
                if let annotationStore {
                    let layers = await annotationStore.collectGarbage(keeping: keep)
                    if layers > 0 {
                        NSLog("AppModel: collected \(layers) orphaned annotation file(s)")
                    }
                }
            } catch {
                NSLog("AppModel: blob GC failed — \(error)")
            }
        }
    }

    func copyOnly(_ clip: Clip) {
        deliver([clip]) { [weak self] in
            guard let self else { return nil }
            return await paste?.deliver(
                clip,
                mode: PasteService.Mode(plainOnly: false, autoPaste: false),
                variant: variant(for: clip),
                colorFormat: colorFormat(for: clip),
                to: nil
            )
        }
    }

    func copyPlainOnly(_ clip: Clip) {
        deliver([clip]) { [weak self] in
            guard let self else { return nil }
            return await paste?.deliver(
                clip,
                mode: .plainCopyOnly,
                variant: variant(for: clip),
                colorFormat: colorFormat(for: clip),
                to: nil
            )
        }
    }

    func copy(_ clip: Clip) {
        let mode: PasteService.Mode =
            modifierFlags().contains(.option) ? .plainCopyOnly : .auto

        deliver([clip]) { [weak self] in
            guard let self else { return nil }
            return await paste?.deliver(
                clip,
                mode: mode,
                variant: variant(for: clip),
                colorFormat: colorFormat(for: clip),
                to: pasteTarget
            )
        }
    }

    func copy(_ batch: [Clip]) {
        guard batch.count > 1 else {
            if let single = batch.first { copy(single) }
            return
        }
        let mode: PasteService.Mode =
            modifierFlags().contains(.option) ? .plainCopyOnly : .auto
        let items = batch.reversed().map { clip in
            PasteService.BatchItem(
                clip: clip,
                variant: variant(for: clip),
                colorFormat: colorFormat(for: clip)
            )
        }
        deliver(batch) { [weak self] in
            await self?.paste?.deliver(batch: items, mode: mode, to: self?.pasteTarget)
        }
    }

    func deliver(
        _ clips: [Clip],
        _ work: @escaping () async -> PasteService.Outcome?
    ) {
        let ids = Set(clips.map(\.id))
        flashingClipIDs = ids
        // Spaced 1ms apart in shelf order: identical timestamps leave the sort nothing to order the batch by.
        let now = Date()
        // First-wins on a repeat: `uniqueKeysWithValues` traps.
        let stamps = Dictionary(
            clips.enumerated().map { ($1.id, now.addingTimeInterval(-0.001 * Double($0))) },
            uniquingKeysWith: { first, _ in first }
        )
        self.clips = Self.updating(self.clips, ids) { $0.createdAt = stamps[$0.id] ?? now }
            .sorted { $0.createdAt > $1.createdAt }
        persist { try await $0.touch(stamps) }

        Task {
            apply(await work())
            try? await Task.sleep(for: .milliseconds(220))
            // Subtracted, not cleared: a paste landing inside the 220ms owns the flash.
            flashingClipIDs.subtract(ids)
            if !state.isPinned { send(.dismiss) }
        }
    }

    func pastePlainFront() {
        pasteFront(mode: .plainPaste)
    }

    func pasteFileFront() {
        pasteFront(mode: .pasteAsFile)
    }

    private func bumpRecency(of clip: Clip) {
        let now = Date()
        clips = Self.updating(clips, clip.id) { $0.createdAt = now }
            .sorted { $0.createdAt > $1.createdAt }
        persist { try await $0.touch(clip.id, now: now) }
    }

    func pasteFromCLI(_ clip: Clip) {
        pasteFront(mode: .plainPaste, clip: clip)
    }

    private func pasteFront(mode: PasteService.Mode, clip: Clip? = nil) {
        guard let clip = clip ?? newestClip else {
            NSSound.beep()
            return
        }
        let target = NSWorkspace.shared.frontmostApplication
        bumpRecency(of: clip)

        Task {
            let outcome = await paste?.deliver(
                clip,
                mode: mode,
                variant: variant(for: clip),
                colorFormat: colorFormat(for: clip),
                to: target
            )
            reportChord(outcome)
        }
    }

    private func reportChord(_ outcome: PasteService.Outcome?) {
        switch outcome {
        case .unavailable, .copiedWithoutTrust, .none: NSSound.beep()
        case .pasted, .copied: break
        }
        apply(outcome)

        guard outcome == .copiedWithoutTrust, !state.isExpanded, !hasOfferedAccessibility else {
            return
        }
        hasOfferedAccessibility = true
        grantAccessibility()
    }

    private var hasOfferedAccessibility = false

    private func apply(_ outcome: PasteService.Outcome?) {
        let next: PasteHint? = switch outcome {
        case .copiedWithoutTrust: .needsAccessibility
        case .unavailable: .contentGone
        case .pasted, .copied, .none: nil
        }
        if hint != next { hint = next }
    }

    func dismissHint() {
        if hint != nil { hint = nil }
    }

    func restoreFocusToPasteTarget() {
        pasteTarget?.activate()
    }

    func grantAccessibility() {
        Permissions.requestPastingTrust()
        Permissions.openAccessibilitySettings()
    }

    // MARK: Transcription

    var transcribe: TranscribeSession?

    func insertTranscript(_ text: String, into target: NSRunningApplication?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let paste {
            if let outcome = paste.deliverTranscriptFast(trimmed, to: target) {
                apply(outcome)
            } else {
                Task {
                    let outcome = await paste.deliverTranscript(trimmed, to: target)
                    apply(outcome)
                }
            }
        }
        guard let store else { return }
        Task {
            do {
                _ = try await store.capture(.text(trimmed), source: "transcription")
                await refresh()
                await kickRefiners?()
            } catch {
                NSLog("AppModel: could not store a transcript — \(error)")
            }
        }
    }

    func copyTranscript(_ text: String) {
        guard let paste else { return }
        Task { apply(await paste.copyTranscript(text)) }
    }

    // MARK: Captures

    func beginPendingRecording(id: UUID, thumbnailPNG: Data?) {
        let image = thumbnailPNG.flatMap(NSImage.init(data:))
        withAnimation(Motion.contentFade) {
            pendingRecordings.removeAll { $0.id == id }
            pendingRecordings.insert(PendingRecording(id: id, createdAt: Date(), thumbnail: image), at: 0)
        }
    }

    func cancelPendingRecording(id: UUID) {
        withAnimation(Motion.contentFade) {
            pendingRecordings.removeAll { $0.id == id }
        }
    }

    func addCapture(_ url: URL, pendingID: UUID? = nil, thumbnailPNG: Data? = nil) async {
        if Shrink.isVideo(url) {
            await addRecording(url, pendingID: pendingID, thumbnailPNG: thumbnailPNG)
        } else {
            if let pendingID { cancelPendingRecording(id: pendingID) }
            await addScreenshot(url)
        }
    }

    /// Screenshots from Capture Studio (including Draw on Screen ⌘E) land directly as image clips on the shelf.
    func addScreenshot(_ url: URL) async {
        guard let store, let blobs else { return }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url)
            }.value
            guard !data.isEmpty else { return }
            let type = Self.imagePasteboardType(for: url)
            let payload = ClipPayload.image(data: data, type: type)
            let hash = payload.contentHash
            let blobFilename: String? = if try await !store.exists(hash: hash) {
                try await blobs.store(imageData: data, type: type)
            } else {
                nil
            }
            let capture = try await store.capture(
                payload,
                source: Bundle.main.bundleIdentifier ?? "com.ochi.app",
                blobFilename: blobFilename,
                hash: hash
            )
            await refresh()
            if !capture.pruned.isEmpty { collectBlobGarbage() }
            await kickRefiners?()
        } catch {
            NSLog("AppModel: could not add a screenshot to the shelf — \(error)")
        }
    }

    private static func imagePasteboardType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "public.jpeg"
        case "heic": "public.heic"
        case "tif", "tiff": "public.tiff"
        default: "public.png"
        }
    }

    /// The shelf keeps a still and the path; the movie itself stays where it was saved.
    func addRecording(_ url: URL, pendingID: UUID? = nil, thumbnailPNG: Data? = nil) async {
        defer {
            if let pendingID { cancelPendingRecording(id: pendingID) }
        }
        guard let store else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            var still: String?
            if let blobs {
                let png: Data? = if let thumbnailPNG {
                    thumbnailPNG
                } else {
                    await Thumbnailer.png(fromVideo: url, maxPixel: BlobStore.thumbnailMaxPixel)
                }
                if let png {
                    still = try await blobs.store(thumbnail: png)
                }
            }
            _ = try await store.capture(
                .file(names: [url.lastPathComponent], urls: [url], byteSize: Int64(size)),
                source: Bundle.main.bundleIdentifier ?? "com.ochi.app",
                blobFilename: still
            )
            await refresh()
        } catch {
            NSLog("AppModel: could not add a recording to the shelf — \(error)")
        }
    }

    private func persist(_ work: @escaping @Sendable (ClipStore) async throws -> Void) {
        guard let store else { return }
        Task {
            do { try await work(store) } catch { NSLog("AppModel: store write failed — \(error)") }
        }
    }
}

private extension PanelAction {
    @MainActor
    var animation: Animation? {
        switch self {
        case .pointerEnteredNotch, .pointerLeftPanel, .hotkey, .dismiss, .togglePin,
             .resignedKey, .escape:
            Motion.unfold
        // No transaction: animating the state write opens an animation over every tile on each key repeat.
        case .hover, .moveSelection, .jumpSelection:
            nil
        case .select, .beginSearch, .searchChanged,
             .endSearch, .extendSelection, .extendSelectionBy, .extendSelectionToEdge,
             .toggleSelection, .selectAll, .clearSelection,
             .beginEditing, .saveEdit, .cancelEdit:
            Motion.contentFade
        case .editDirtyChanged:
            nil
        // No transaction: the window re-frames in one step, and animating across it makes the panel drop and recover.
        case .toggleVault:
            nil
        }
    }
}
