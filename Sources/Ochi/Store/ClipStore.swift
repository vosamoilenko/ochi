import Foundation
import SwiftData

enum SetTextOutcome: Sendable, Equatable {
    case unchanged
    case updated
    case mergedWith(UUID)
}

enum ClipStoreError: Error, Sendable {
    case cannotEditVaultedClip
}

@ModelActor
actor ClipStore {
    private var vault: any SecretVaulting = SecretVault()

    init(modelContainer: ModelContainer, vault: any SecretVaulting = SecretVault()) {
        let context = ModelContext(modelContainer)
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: context)
        self.modelContainer = modelContainer
        self.vault = vault
    }

    private var imageBudget = Retention.defaultImageBudget

    private(set) var retentionRowReads = 0

    /// Per refiner key, the oldest `lastCopiedAt` that may still need work: without it every copy rescans the whole history.
    private var pendingSince: [String: Date] = [:]

    /// Warm snapshot of `ClipRecord`s populated on first `records()` read and kept in sync on writes,
    /// avoiding O(N) SwiftData row faulting + JSON decoding on every `AppModel.refresh()`.
    private var recordCache: [UUID: ClipRecord]?
    private var orderedRecords: [ClipRecord]?
    /// Tracks whether any row currently carries a `vaultRef`, so `sweepExpiredSecrets` skips SQLite when none exist.
    private var hasVaultedRows: Bool?

    private var vaultExpiryHours = Preferences.defaultVaultExpiryHours

    @discardableResult
    func setImageBudget(_ bytes: Int64) throws -> Set<UUID> {
        guard bytes != imageBudget else { return [] }
        imageBudget = bytes
        return try pruneImages()
    }

    @discardableResult
    func setVaultExpiryHours(_ hours: Int) async throws -> Set<UUID> {
        let clamped = Preferences.clampVaultExpiry(hours)
        guard clamped != vaultExpiryHours else { return [] }
        vaultExpiryHours = clamped
        return try await sweepExpiredSecrets()
    }

    @discardableResult
    func upsert(
        _ payload: ClipPayload,
        source: String,
        blobFilename: String? = nil,
        now: Date = Date()
    ) async throws -> Bool {
        try await capture(payload, source: source, blobFilename: blobFilename, now: now).isNew
    }

    struct Capture: Sendable {
        let id: UUID
        let isNew: Bool
        let pruned: Set<UUID>
    }

    func capture(
        _ payload: ClipPayload,
        source: String,
        blobFilename: String? = nil,
        hash: String? = nil,
        now: Date = Date()
    ) async throws -> Capture {
        try await PerfProbe.shared.measureAsync("store.capture") {
            let hash = hash ?? payload.contentHash
            let expired = try await sweepExpiredSecrets(now: now)
            var descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { $0.contentHash == hash }
            )
            // `contentHash` is unique, but without the limit SwiftData still plans for an unbounded result set.
            descriptor.fetchLimit = 1

            if let existing = try modelContext.fetch(descriptor).first {
                existing.lastCopiedAt = now
                // A recording copied by hand before its thumbnail was ready landed here without one.
                if existing.blobFilename == nil { existing.blobFilename = blobFilename }
                try modelContext.save()
                cacheUpsert(existing)
                return Capture(id: existing.identifier, isNew: false, pruned: expired)
            }

            let item = makeItem(payload, identifier: UUID(), hash: hash, source: source, now: now)
            item.blobFilename = blobFilename
            modelContext.insert(item)
            try modelContext.save()
            cacheUpsert(item)
            return Capture(
                id: item.identifier,
                isNew: true,
                pruned: (payload.kind == .image ? try pruneImages() : []).union(expired)
            )
        }
    }

    func exists(hash: String) throws -> Bool {
        var descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.contentHash == hash })
        descriptor.fetchLimit = 1
        return try !modelContext.fetch(descriptor).isEmpty
    }

    /// Blob names come from the detail, not a hand-written column list: GC deletes every file this does not name.
    func liveBlobFilenames() throws -> Set<String> {
        if let cached = recordCache {
            return cached.values.reduce(into: Set<String>()) { live, record in
                live.formUnion(record.detail?.blobFilenames ?? [])
                if let blob = record.blobFilename { live.insert(blob) }
            }
        }
        var descriptor = FetchDescriptor<ClipItem>()
        // Projection keeps GC from faulting in every row's `previewText`.
        descriptor.propertiesToFetch = [\.detailJSON, \.blobFilename]
        return try modelContext.fetch(descriptor).reduce(into: Set<String>()) { live, item in
            live.formUnion(ClipDetail(item.detailJSON)?.blobFilenames ?? [])
            if let blob = item.blobFilename { live.insert(blob) }
        }
    }

    // MARK: - Refinement

    func pending(
        kinds: Set<ClipKind>,
        key: String,
        blockedBy: [String],
        limit: Int
    ) throws -> [ClipRecord] {
        let since = pendingSince[key] ?? .distantPast
        return try PerfProbe.shared.measure("store.pending") {
            if let cached = recordCache {
                let ordered: [ClipRecord]
                if let existing = orderedRecords {
                    ordered = existing
                } else {
                    let sorted = cached.values.sorted { $0.lastCopiedAt > $1.lastCopiedAt }
                    orderedRecords = sorted
                    ordered = sorted
                }
                var firstMatchingDate: Date?
                var oldestUnstampedDate: Date?
                var eligible: [ClipRecord] = []
                eligible.reserveCapacity(min(limit, 32))
                for record in ordered {
                    if record.lastCopiedAt < since { break }
                    guard kinds.contains(record.kind) else { continue }
                    if firstMatchingDate == nil { firstMatchingDate = record.lastCopiedAt }
                    if record.refinedAt[key] == nil {
                        oldestUnstampedDate = record.lastCopiedAt
                    }
                    if eligible.count < limit, record.isEligible(for: key, kinds: kinds, blockedBy: blockedBy) {
                        eligible.append(record)
                    }
                }
                if let next = oldestUnstampedDate ?? firstMatchingDate {
                    pendingSince[key] = next
                }
                return eligible
            }

            // An array, not a `Set`: `#Predicate` lowers `Array.contains` to an `IN` clause and cannot handle a set.
            let raw = kinds.map(\.rawValue)
            let descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { raw.contains($0.kindRaw) && $0.lastCopiedAt >= since },
                sortBy: [SortDescriptor(\.lastCopiedAt, order: .reverse)]
            )
            let items = try modelContext.fetch(descriptor)
            // Unstamped, not eligible: a row still blocked by another refiner has to stay in range.
            let oldestUnstamped = items.last { $0.refinedAt[key] == nil }
            if let next = oldestUnstamped ?? items.first { pendingSince[key] = next.lastCopiedAt }
            return Array(
                items
                    .lazy
                    .filter { $0.isEligible(for: key, kinds: kinds, blockedBy: blockedBy) }
                    .prefix(limit)
                    .map(ClipRecord.init)
            )
        }
    }

    /// Call when a row can need refining again without having been copied again.
    private func reopen(_ date: Date) {
        pendingSince = pendingSince.mapValues { min($0, date) }
    }

    /// Always writes the stamp, even on decline, or the row stays on the work list forever.
    /// `contentHash` is kept when the kind is rewritten, so re-copying the same text lands on this row.
    @discardableResult
    func apply(
        _ patch: ClipPatch,
        key: String,
        claimed: Set<ClipKind>,
        now: Date = Date()
    ) throws -> Bool {
        guard let item = try item(patch.id) else { return false }
        defer {
            item.refinedAt[key] = now
            cacheUpsert(item)
        }

        guard claimed.contains(item.kind) else {
            try modelContext.save()
            return false
        }

        var changed = false
        if let kind = patch.kind, kind != item.kind {
            item.kindRaw = kind.rawValue
            reopen(item.lastCopiedAt)
            changed = true
        }
        if let detail = patch.detail {
            changed = write(detail, to: item) || changed
        }
        try modelContext.save()
        return changed
    }

    func reset(key: String, produced: Set<ClipKind>, claimed: Set<ClipKind>, slot: ClipDetail.Slot?) throws {
        pendingSince = [:]
        invalidateRecordCache()
        let raw = Array(produced.union(claimed)).map(\.rawValue)
        for item in try modelContext.fetch(
            FetchDescriptor<ClipItem>(predicate: #Predicate { raw.contains($0.kindRaw) })
        ) {
            if produced.contains(item.kind) {
                item.kindRaw = ClipKind.text.rawValue
            }
            if let slot { clear(slot, on: item) }
            item.refinedAt[key] = nil
        }
        try modelContext.save()
    }

    func records() throws -> [ClipRecord] {
        try PerfProbe.shared.measure("store.records") {
            if let ordered = orderedRecords { return ordered }
            if let cached = recordCache {
                let sorted = cached.values.sorted { $0.lastCopiedAt > $1.lastCopiedAt }
                orderedRecords = sorted
                return sorted
            }
            let fetched = try modelContext
                .fetch(FetchDescriptor<ClipItem>(sortBy: [SortDescriptor(\.lastCopiedAt, order: .reverse)]))
                .map(ClipRecord.init)
            var byID: [UUID: ClipRecord] = [:]
            byID.reserveCapacity(fetched.count)
            var anyVaulted = false
            for record in fetched {
                byID[record.id] = record
                if record.vaultRef != nil { anyVaulted = true }
            }
            recordCache = byID
            orderedRecords = fetched
            hasVaultedRows = anyVaulted
            return fetched
        }
    }

    /// Without `propertiesToFetch` SwiftData faults the whole row in, `detailJSON` included.
    private func imageRows() throws -> [Retention.Row] {
        retentionRowReads += 1
        return try PerfProbe.shared.measure("store.retentionRows") {
            let raw = ClipKind.image.rawValue
            var descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { $0.kindRaw == raw && !$0.isFavorite }
            )
            descriptor.propertiesToFetch = [\.identifier, \.isFavorite, \.lastCopiedAt, \.byteSize]
            return try modelContext.fetch(descriptor).map {
                Retention.Row(
                    id: $0.identifier,
                    isFavorite: $0.isFavorite,
                    lastCopiedAt: $0.lastCopiedAt,
                    byteSize: $0.byteSize
                )
            }
        }
    }

    func vaultRef(for id: UUID) throws -> String? {
        if let cached = recordCache {
            return cached[id]?.vaultRef
        }
        var descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.identifier == id })
        descriptor.fetchLimit = 1
        descriptor.propertiesToFetch = [\.vaultRef]
        return try modelContext.fetch(descriptor).first?.vaultRef
    }

    func imageText(for id: UUID) throws -> String? {
        if let cached = recordCache {
            return cached[id]?.imageText
        }
        guard let item = try item(id) else { return nil }
        return ClipRecord(item).imageText
    }

    func setFavorite(_ id: UUID, _ isFavorite: Bool) throws {
        try setFavorite([id], isFavorite)
    }

    func setFavorite(_ ids: [UUID], _ isFavorite: Bool) throws {
        let items = try self.items(ids)
        guard !items.isEmpty else { return }
        for item in items { item.isFavorite = isFavorite }
        try modelContext.save()
        for item in items { cacheUpsert(item) }
        guard !isFavorite else { return }
        if items.contains(where: { $0.kind == .image }) { try pruneImages() }
    }

    func setText(_ id: UUID, _ text: String) throws -> SetTextOutcome {
        guard let item = try item(id) else { return .unchanged }
        guard item.vaultRef == nil else { throw ClipStoreError.cannotEditVaultedClip }
        guard item.previewText != text else { return .unchanged }

        let newHash = ClipPayload.text(text).contentHash
        let collision = try modelContext.fetch(FetchDescriptor<ClipItem>(
            predicate: #Predicate { $0.contentHash == newHash && $0.identifier != id }
        )).first
        let mergedID = collision?.identifier
        if let collision {
            item.isFavorite = item.isFavorite || collision.isFavorite
            modelContext.delete(collision)
        }

        item.previewText = text
        item.contentHash = newHash
        // The kind is kept on edit: resetting it would flash a code clip to a text card in the open editor until `CodeDetectRefiner` re-runs.
        item.detailJSON = nil
        item.refinedAt = [:]
        reopen(item.lastCopiedAt)
        try modelContext.save()
        if let mergedID { cacheRemove(mergedID) }
        cacheUpsert(item)

        return mergedID.map(SetTextOutcome.mergedWith) ?? .updated
    }

    /// No tail of the secret: the last characters of a passphrase are part of the passphrase.
    static let vaultMask = "••••••••"

    @discardableResult
    func vault(_ id: UUID) async throws -> Bool {
        guard let item = try item(id),
              item.kind == .text,
              item.vaultRef == nil,
              let plaintext = item.previewText,
              !plaintext.isEmpty
        else { return false }

        let ref = try await vault.store(plaintext, for: item.identifier)
        item.previewText = Self.vaultMask
        item.vaultRef = ref
        do {
            try modelContext.save()
            hasVaultedRows = true
            cacheUpsert(item)
            return true
        } catch {
            item.previewText = plaintext
            item.vaultRef = nil
            try? modelContext.save()
            try? await vault.remove(ref)
            throw error
        }
    }

    func touch(_ id: UUID, now: Date = Date()) throws {
        guard let item = try item(id) else { return }
        item.lastCopiedAt = now
        try modelContext.save()
        cacheUpsert(item)
    }

    func touch(_ stamps: [UUID: Date]) throws {
        guard !stamps.isEmpty else { return }
        let ids = Set(stamps.keys)
        let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { ids.contains($0.identifier) })
        let touched = try modelContext.fetch(descriptor)
        for item in touched {
            guard let stamp = stamps[item.identifier] else { continue }
            item.lastCopiedAt = stamp
        }
        try modelContext.save()
        for item in touched { cacheUpsert(item) }
    }

    func delete(_ ids: [UUID]) throws {
        let doomed = try items(ids)
        for item in doomed { modelContext.delete(item) }
        try modelContext.save()
        for id in ids { cacheRemove(id) }
    }

    // MARK: - Undo

    struct ClipSnapshot: Sendable, Equatable, Identifiable, UndoableRemoval {
        var id: UUID { identifier }

        var contentHash: String
        var identifier: UUID
        /// The raw string, not `ClipKind`: `ClipItem.kind` coerces unknown kinds to `.text`, so an undo would rewrite a newer build's row.
        var kindRaw: String
        var createdAt: Date
        /// Restored verbatim: the shelf sorts on `lastCopiedAt`, and a re-stamp would put the clip at the front.
        var lastCopiedAt: Date
        var isFavorite: Bool
        var sourceBundleID: String
        var previewText: String?
        var colorHex: String?
        var fileNames: [String]?
        var filePaths: [String]?
        var byteSize: Int64
        var blobFilename: String?
        var detailJSON: Data?
        var refinedAt: [String: Date]
        /// `delete(_:)` leaves the Keychain item, so the reference is still valid when an undo restores the row.
        var vaultRef: String?

        /// Asked of the detail, as `liveBlobFilenames()` does, so a new blob field cannot let GC delete files an undo needs.
        var blobFilenames: Set<String> {
            var names = Set(ClipDetail(detailJSON)?.blobFilenames ?? [])
            if let blobFilename { names.insert(blobFilename) }
            return names
        }

        var heldBytes: Int { blobFilename == nil ? 0 : Int(byteSize) }
    }

    func snapshots(_ ids: [UUID]) throws -> [ClipSnapshot] {
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        let descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate { wanted.contains($0.identifier) },
            sortBy: [SortDescriptor(\.lastCopiedAt, order: .reverse)]
        )
        return try modelContext.fetch(descriptor).map(ClipSnapshot.init)
    }

    /// Not `capture`/`upsert`, which mint a new id and re-stamp `lastCopiedAt`. Hashes are checked first: a unique-index
    /// violation surfaces at `save()` and fails the whole batch. No retention run, or it could delete the restored clip.
    @discardableResult
    func restore(_ snapshots: [ClipSnapshot]) throws -> [UUID] {
        guard !snapshots.isEmpty else { return [] }
        let hashes = snapshots.map(\.contentHash)
        var descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate { hashes.contains($0.contentHash) }
        )
        descriptor.propertiesToFetch = [\.contentHash]
        // Grows during the batch so two snapshots of the same content cannot build a save that fails the unique index.
        var taken = Set(try modelContext.fetch(descriptor).map(\.contentHash))

        var restored: [UUID] = []
        var insertedItems: [ClipItem] = []
        for snapshot in snapshots where !taken.contains(snapshot.contentHash) {
            taken.insert(snapshot.contentHash)
            let item = makeItem(snapshot)
            modelContext.insert(item)
            insertedItems.append(item)
            reopen(snapshot.lastCopiedAt)
            restored.append(snapshot.identifier)
            if snapshot.vaultRef != nil { hasVaultedRows = true }
        }
        guard !restored.isEmpty else { return [] }
        try modelContext.save()
        for item in insertedItems { cacheUpsert(item) }
        return restored
    }

    /// Erases clipboard history. By default preserves vaulted rows and Keychain secrets
    /// (matching Settings > Storage); pass `includeVault: true` to clear everything.
    func wipeAll(includeVault: Bool = false) async throws {
        if includeVault {
            try modelContext.delete(model: ClipItem.self)
            try modelContext.save()
            recordCache = [:]
            orderedRecords = []
            hasVaultedRows = false
            // Rows first, then the Keychain items, as in `eraseVault`.
            try await vault.removeAll()
        } else {
            try modelContext.delete(model: ClipItem.self, where: #Predicate { $0.vaultRef == nil })
            try modelContext.save()
            invalidateRecordCache()
        }
    }

    @discardableResult
    func sweepExpiredSecrets(now: Date = Date()) async throws -> Set<UUID> {
        guard vaultExpiryHours > 0 else { return [] }
        if hasVaultedRows == false { return [] }
        if hasVaultedRows == nil {
            let anyVaulted = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.vaultRef != nil })
            let count = try modelContext.fetchCount(anyVaulted)
            hasVaultedRows = count > 0
            if count == 0 { return [] }
        }
        let cutoff = now.addingTimeInterval(-Double(vaultExpiryHours) * 3600)
        let descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate { $0.vaultRef != nil && $0.lastCopiedAt < cutoff }
        )
        guard try modelContext.fetchCount(descriptor) > 0 else { return [] }

        var swept: Set<UUID> = []
        for item in try modelContext.fetch(descriptor) {
            if let ref = item.vaultRef { try? await vault.remove(ref) }
            swept.insert(item.identifier)
            modelContext.delete(item)
        }
        try modelContext.save()
        for id in swept { cacheRemove(id) }
        hasVaultedRows = nil
        return swept
    }

    func vaultItemCount() async throws -> Int {
        try await vault.count()
    }

    func vaultInventory() async throws -> [VaultInventoryEntry] {
        let items = try await vault.entries()
        guard !items.isEmpty else { return [] }

        let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.vaultRef != nil })
        let rowsByRef = try modelContext.fetch(descriptor).reduce(into: [String: ClipItem]()) {
            rows, item in
            guard let ref = item.vaultRef else { return }
            rows[ref] = item
        }

        return items.map { entry in
            let row = rowsByRef[entry.ref]
            return VaultInventoryEntry(
                entry: entry,
                clipID: row?.identifier,
                mask: row?.previewText,
                sourceBundleID: row?.sourceBundleID
            )
        }
    }

    @discardableResult
    func eraseVault() async throws -> Set<UUID> {
        let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.vaultRef != nil })
        let erased = Set(try modelContext.fetch(descriptor).map(\.identifier))
        try modelContext.delete(model: ClipItem.self, where: #Predicate { $0.vaultRef != nil })
        try modelContext.save()
        for id in erased { cacheRemove(id) }
        hasVaultedRows = false
        // After the rows: a failure here leaves unreferenced items the next erase collects; the other order leaves rows that cannot paste.
        try await vault.removeAll()
        return erased
    }

    /// Rows first, then the item: a Keychain failure leaves an orphan this pane can still remove.
    @discardableResult
    func deleteVaultEntry(ref: String) async throws -> UUID? {
        let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.vaultRef == ref })
        let row = try modelContext.fetch(descriptor).first
        // Read before the delete: a deleted model cannot be read afterwards.
        let deleted = row?.identifier
        if let row {
            modelContext.delete(row)
            try modelContext.save()
            if let deleted { cacheRemove(deleted) }
            hasVaultedRows = nil
        }
        try await vault.remove(ref)
        return deleted
    }

    // MARK: - Private

    private func cacheUpsert(_ item: ClipItem) {
        guard recordCache != nil else { return }
        recordCache?[item.identifier] = ClipRecord(item)
        orderedRecords = nil
    }

    private func cacheRemove(_ id: UUID) {
        guard recordCache != nil else { return }
        recordCache?.removeValue(forKey: id)
        orderedRecords = nil
    }

    private func invalidateRecordCache() {
        recordCache = nil
        orderedRecords = nil
    }

    private func write(_ detail: ClipDetail, to item: ClipItem) -> Bool {
        // `.nothing` leaves the column empty, so another refiner can still write its own detail.
        guard detail != .nothing else { return false }
        guard let data = try? JSONEncoder().encode(detail) else {
            NSLog("ClipStore: could not encode detail for \(item.identifier)")
            return false
        }
        item.detailJSON = data
        if case let .link(preview) = detail { return preview != .empty }
        return true
    }

    private func clear(_ slot: ClipDetail.Slot, on item: ClipItem) {
        guard ClipDetail(item.detailJSON)?.slot == slot else { return }
        item.detailJSON = nil
    }

    private func item(_ id: UUID) throws -> ClipItem? {
        let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.identifier == id })
        return try modelContext.fetch(descriptor).first
    }

    private func items(_ ids: [UUID]) throws -> [ClipItem] {
        guard !ids.isEmpty else { return [] }
        let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { ids.contains($0.identifier) })
        return try modelContext.fetch(descriptor)
    }

    /// Favorites are excluded from the total too: they do not use up the budget, so counting them would evict rolling images.
    @discardableResult
    private func pruneImages() throws -> Set<UUID> {
        try PerfProbe.shared.measure("store.prune") {
            let doomed = Array(Retention.idsToPrune(try imageRows(), budget: imageBudget))
            guard !doomed.isEmpty else { return [] }
            try modelContext.delete(model: ClipItem.self, where: #Predicate { doomed.contains($0.identifier) })
            try modelContext.save()
            for id in doomed { cacheRemove(id) }
            return Set(doomed)
        }
    }

    private func makeItem(
        _ payload: ClipPayload,
        identifier: UUID,
        hash: String,
        source: String,
        now: Date
    ) -> ClipItem {
        let item = ClipItem(
            contentHash: hash,
            identifier: identifier,
            kind: payload.kind,
            createdAt: now,
            lastCopiedAt: now,
            sourceBundleID: source
        )
        switch payload {
        case let .text(text):
            item.previewText = text
        case let .color(hex, source):
            item.colorHex = hex
            item.previewText = source
        case let .link(url):
            item.previewText = url
        case let .file(names, urls, byteSize):
            item.fileNames = names
            item.filePaths = urls.map(\.path)
            item.byteSize = byteSize
        case let .image(data, _):
            item.byteSize = Int64(data.count)
        }
        return item
    }

    /// `kindRaw` is assigned after `init`, which takes a `ClipKind` and cannot carry an unknown raw string.
    private func makeItem(_ snapshot: ClipSnapshot) -> ClipItem {
        let item = ClipItem(
            contentHash: snapshot.contentHash,
            identifier: snapshot.identifier,
            kind: ClipKind(rawValue: snapshot.kindRaw) ?? .text,
            createdAt: snapshot.createdAt,
            lastCopiedAt: snapshot.lastCopiedAt,
            isFavorite: snapshot.isFavorite,
            sourceBundleID: snapshot.sourceBundleID,
            previewText: snapshot.previewText,
            colorHex: snapshot.colorHex,
            fileNames: snapshot.fileNames,
            filePaths: snapshot.filePaths,
            byteSize: snapshot.byteSize,
            blobFilename: snapshot.blobFilename,
            refinedAt: snapshot.refinedAt
        )
        item.kindRaw = snapshot.kindRaw
        item.detailJSON = snapshot.detailJSON
        item.vaultRef = snapshot.vaultRef
        return item
    }
}

extension ClipStore.ClipSnapshot {
    fileprivate init(_ item: ClipItem) {
        self.init(
            contentHash: item.contentHash,
            identifier: item.identifier,
            kindRaw: item.kindRaw,
            createdAt: item.createdAt,
            lastCopiedAt: item.lastCopiedAt,
            isFavorite: item.isFavorite,
            sourceBundleID: item.sourceBundleID,
            previewText: item.previewText,
            colorHex: item.colorHex,
            fileNames: item.fileNames,
            filePaths: item.filePaths,
            byteSize: item.byteSize,
            blobFilename: item.blobFilename,
            detailJSON: item.detailJSON,
            refinedAt: item.refinedAt,
            vaultRef: item.vaultRef
        )
    }
}

// MARK: - Containers

extension ClipStore {
    /// `NOTCH_STORE_DIR` overrides the root; read here only, so the whole app sees either the fixture or the real history.
    static func supportDirectory() throws -> URL {
        if let override = DebugOptions.storeDirectory {
            try FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appending(path: "Ochi", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support
    }

    static func live(vault: any SecretVaulting = SecretVault()) throws -> ClipStore {
        let support = try supportDirectory()
        let container = try ModelContainer(
            for: ClipItem.self,
            configurations: ModelConfiguration(url: support.appending(path: "clips.store"))
        )
        return ClipStore(modelContainer: container, vault: vault)
    }

    static func inMemory(vault: any SecretVaulting = SecretVault()) throws -> ClipStore {
        let container = try ModelContainer(
            for: ClipItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ClipStore(modelContainer: container, vault: vault)
    }
}

private extension ClipItem {
    func isEligible(for key: String, kinds: Set<ClipKind>, blockedBy: [String]) -> Bool {
        kinds.contains(kind) && refinedAt[key] == nil && blockedBy.allSatisfy { refinedAt[$0] != nil }
    }
}

private extension ClipRecord {
    func isEligible(for key: String, kinds: Set<ClipKind>, blockedBy: [String]) -> Bool {
        kinds.contains(kind) && refinedAt[key] == nil && blockedBy.allSatisfy { refinedAt[$0] != nil }
    }
}
