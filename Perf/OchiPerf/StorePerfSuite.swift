import Foundation
import SwiftData
import Testing
@testable import Ochi

@Suite("OchiPerf: Store", .serialized)
struct StorePerfSuite {
    private static func makeDiskStore(at url: URL) throws -> ClipStore {
        let container = try ModelContainer(
            for: ClipItem.self,
            configurations: ModelConfiguration(url: url)
        )
        return ClipStore(modelContainer: container, vault: PerfNoOpVault())
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("store")))
    func sqliteUpsertAndHydrationPerf() async throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "store")
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appending(path: "clips.store")
        let store = try Self.makeDiskStore(at: storeURL)
        let now = Date()

        // 1) Unique upserts (real disk SQLite + SwiftData save + sweepExpiredSecrets)
        let uniqueCount = PerfConfig.scale.scaled(400, min: 150)
        var cursor = 0
        _ = try await PerfMeasure.async(
            id: "store.upsert.unique_disk",
            suite: "store",
            warmup: 5,
            iterations: uniqueCount,
            meta: ["backend": "sqlite-disk"]
        ) {
            cursor += 1
            _ = try await store.capture(
                .text("Clipboard entry #\(cursor) — SwiftData SQLite write path latency check"),
                source: "com.apple.Notes",
                now: now.addingTimeInterval(Double(cursor))
            )
        }

        // 2) Duplicate dedup upserts (contentHash predicate lookup + timestamp update)
        let dedupPayload = ClipPayload.text("Clipboard entry #10 — SwiftData SQLite write path latency check")
        _ = try await PerfMeasure.async(
            id: "store.upsert.dedup_disk",
            suite: "store",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(200, min: 80),
            meta: ["backend": "sqlite-disk"]
        ) {
            cursor += 1
            _ = try await store.capture(
                dedupPayload,
                source: "com.apple.Notes",
                now: now.addingTimeInterval(Double(cursor))
            )
        }

        // Seed up to 2,000 rows for realistic read/scan benchmarks
        let targetRows = PerfConfig.scale.scaled(2_000, min: 800)
        for i in cursor..<targetRows {
            let payload: ClipPayload = (i % 5 == 0)
                ? .link(url: "https://example.com/article/\(i)")
                : .text("Seeded clip #\(i) with enough realistic body text to represent user history.")
            _ = try await store.capture(
                payload,
                source: "com.apple.Safari",
                blobFilename: i % 5 == 0 ? "thumb-\(i).png" : nil,
                now: now.addingTimeInterval(Double(i))
            )
        }

        // 3) Full records() hydration
        _ = try await PerfMeasure.async(
            id: "store.records.2k",
            suite: "store",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(15, min: 6),
            meta: ["rows": "\(targetRows)"]
        ) {
            let rows = try await store.records()
            PerfMeasure.blackHole(rows.count)
        }

        // 4) Refiner pending() scan
        _ = try await PerfMeasure.async(
            id: "store.pending.2k",
            suite: "store",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(20, min: 8),
            meta: ["rows": "\(targetRows)"]
        ) {
            let pending = try await store.pending(kinds: [.text, .link], key: "perf.refiner", blockedBy: [], limit: 20)
            PerfMeasure.blackHole(pending.count)
        }

        // 5) Projected liveBlobFilenames() GC scan
        _ = try await PerfMeasure.async(
            id: "store.live_blobs.2k",
            suite: "store",
            warmup: 2,
            iterations: PerfConfig.scale.scaled(20, min: 8),
            meta: ["rows": "\(targetRows)"]
        ) {
            let live = try await store.liveBlobFilenames()
            PerfMeasure.blackHole(live.count)
        }

        // 6) Retention algorithm on 10k image rows
        var retRows: [Retention.Row] = []
        retRows.reserveCapacity(10_000)
        for i in 0..<10_000 {
            let byteSize: Int64 = 250_000 + Int64(i % 40) * 30_000
            retRows.append(Retention.Row(
                id: UUID(),
                isFavorite: i % 25 == 0,
                lastCopiedAt: now.addingTimeInterval(-Double(i) * 60.0),
                byteSize: byteSize
            ))
        }
        _ = PerfMeasure.sync(
            id: "store.retention.ids_to_prune.10k",
            suite: "store",
            warmup: 5,
            iterations: PerfConfig.scale.scaled(40, min: 15),
            meta: ["rows": "10000"]
        ) {
            let doomed = Retention.idsToPrune(retRows, budget: 200_000_000)
            PerfMeasure.blackHole(doomed.count)
        }
    }
}
