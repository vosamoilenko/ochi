import Foundation

actor RefinementDrain {
    private var refiner: any ClipRefiner
    private let store: ClipStore
    private var isEnabled: Bool
    private var blockedBy: [String]

    private let onUpdate: @Sendable () async -> Void

    private var task: Task<Void, Never>?

    init(
        refiner: any ClipRefiner,
        store: ClipStore,
        isEnabled: Bool = false,
        blockedBy: [String] = [],
        onUpdate: @escaping @Sendable () async -> Void = {}
    ) {
        self.refiner = refiner
        self.store = store
        self.isEnabled = isEnabled
        self.blockedBy = blockedBy
        self.onUpdate = onUpdate
    }

    func update(refiner: any ClipRefiner, isEnabled: Bool, blockedBy: [String] = []) {
        self.refiner = refiner
        self.blockedBy = blockedBy
        let wasEnabled = self.isEnabled
        self.isEnabled = isEnabled
        if isEnabled {
            if !wasEnabled { kick() }
        } else {
            task?.cancel()
            task = nil
        }
    }

    func kick() {
        guard isEnabled, task == nil else { return }
        // Snapshot before the Task: its body runs after a later hop, and a preference change could land in between.
        let refiner = self.refiner
        let blockedBy = self.blockedBy
        task = Task { [weak self] in
            await self?.work(refiner, blockedBy: blockedBy)
            await self?.finish()
        }
    }

    func reset() async {
        task?.cancel()
        _ = await task?.value
        task = nil
        do {
            try await store.reset(
                key: refiner.key,
                produced: refiner.producedKinds,
                claimed: refiner.claimedKinds,
                slot: refiner.detailSlot
            )
        } catch {
            NSLog("RefinementDrain(\(refiner.key)): could not reset — \(error)")
            return
        }
        await onUpdate()
        kick()
    }

    func settle() async {
        _ = await task?.value
    }

    // MARK: - Private

    private func finish() {
        task = nil
    }

    private func work(_ refiner: any ClipRefiner, blockedBy: [String]) async {
        while isEnabled, !Task.isCancelled {
            let pending: [ClipRecord]
            do {
                pending = try await store.pending(
                    kinds: refiner.claimedKinds,
                    key: refiner.key,
                    blockedBy: blockedBy,
                    limit: refiner.batchLimit
                )
            } catch {
                NSLog("RefinementDrain(\(refiner.key)): could not read pending clips — \(error)")
                return
            }
            guard !pending.isEmpty else { return }

            // Read once per batch: a value that changed mid-batch would refresh neither per item nor at the end.
            let perItem = refiner.refreshCadence == .perItem
            var didChange = false
            for record in pending {
                guard isEnabled, !Task.isCancelled else { return }
                // A refiner must never receive credential plaintext, so vaulted rows are stamped here without being refined.
                let patch: ClipPatch
                if record.vaultRef == nil {
                    patch = await refiner.refine(record)
                } else {
                    patch = .stamped(record.id)
                }
                let changed: Bool
                do {
                    changed = try await store.apply(patch, key: refiner.key, claimed: refiner.claimedKinds)
                } catch {
                    NSLog("RefinementDrain(\(refiner.key)): could not apply patch — \(error)")
                    continue
                }
                if perItem, changed { await onUpdate() }
                didChange = didChange || changed
            }
            if !perItem, didChange { await onUpdate() }
        }
    }
}
