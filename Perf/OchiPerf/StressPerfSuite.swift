import Foundation
import SwiftData
import Testing
@testable import Ochi
@testable import OchiCLI
@testable import OchiWire

@Suite("OchiPerf: Stress & Scale Cliffs", .serialized)
struct StressPerfSuite {
    @Test(.enabled(if: PerfConfig.suiteEnabled("stress", defaultOn: false)))
    func storeScaleCliff() async throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "stress-store")
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appending(path: "scale.store")
        let container = try ModelContainer(
            for: ClipItem.self,
            configurations: ModelConfiguration(url: storeURL)
        )
        let store = ClipStore(modelContainer: container, vault: PerfNoOpVault())
        let now = Date()
        let tiers = PerfConfig.scale == .quick ? [500, 2_000, 5_000] : [500, 2_000, 5_000, 10_000]

        var inserted = 0
        for target in tiers {
            while inserted < target {
                inserted += 1
                _ = try await store.capture(
                    .text("Scale test clip #\(inserted) payload text for measuring SwiftData SQLite scaling."),
                    source: "com.apple.Terminal",
                    now: now.addingTimeInterval(Double(inserted))
                )
            }

            _ = try await PerfMeasure.async(
                id: "stress.store.records.\(target)",
                suite: "stress",
                warmup: 1,
                iterations: 5,
                meta: ["rows": "\(target)"]
            ) {
                let all = try await store.records()
                PerfMeasure.blackHole(all.count)
            }

            _ = try await PerfMeasure.async(
                id: "stress.store.upsert_at.\(target)",
                suite: "stress",
                warmup: 2,
                iterations: 20,
                meta: ["rows": "\(target)"]
            ) {
                inserted += 1
                _ = try await store.capture(
                    .text("Burst clip at tier \(target) #\(inserted)"),
                    source: "com.apple.Terminal",
                    now: now.addingTimeInterval(Double(inserted))
                )
            }
        }
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("stress", defaultOn: false)))
    func searchScaleCliff() async throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "stress-search")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dim = 384
        var rng = SplitMix64(seed: 0xC0FFEE)
        let queryVec = PerfFixtures.normalizedVector(dim: dim, rng: &rng)
        let tiers = PerfConfig.scale == .quick ? [1_000, 5_000, 10_000, 25_000] : [1_000, 5_000, 10_000, 25_000, 50_000]
        let maxN = tiers.last!

        let recordSize = 24 + dim * 2
        var raw = Data(capacity: maxN * recordSize)
        var built = 0

        for n in tiers {
            while built < n {
                built += 1
                let id = UUID()
                withUnsafeBytes(of: id.uuid) { raw.append(contentsOf: $0) }
                let stamp = UInt64(built)
                withUnsafeBytes(of: stamp) { raw.append(contentsOf: $0) }
                let vec = PerfFixtures.normalizedVector(dim: dim, rng: &rng).map(Float16.init)
                vec.withUnsafeBytes { raw.append(contentsOf: $0) }
            }
            let file = dir.appending(path: "vec-\(n).bin")
            try raw.write(to: file)
            let index = SearchIndex(file: file, dimension: dim) { _ in queryVec }
            _ = try await PerfMeasure.async(
                id: "stress.search.query.\(n)",
                suite: "stress",
                warmup: 3,
                iterations: n >= 25_000 ? 10 : 25,
                meta: ["vectors": "\(n)", "dim": "\(dim)"]
            ) {
                let hits = try await index.search("q")
                PerfMeasure.blackHole(hits.first?.score ?? 0)
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    @MainActor
    @Test(.enabled(if: PerfConfig.suiteEnabled("stress", defaultOn: false)))
    func memorySoakAndThumbnailCacheGrowth() async throws {
        let dir = try PerfFixtures.tempDirectory(prefix: "stress-mem")
        defer { try? FileManager.default.removeItem(at: dir) }

        let blobs = try BlobStore(root: dir)
        let cache = ThumbnailCache(blobs: blobs)
        let samplePNG = PerfFixtures.makeTextScreenshotPNG(width: 1280, height: 720)
        let count = PerfConfig.scale == .quick ? 100 : 250

        var names: [String] = []
        names.reserveCapacity(count)
        for _ in 0..<count {
            names.append(try await blobs.store(imageData: samplePNG, type: "public.png"))
        }

        // Load all thumbnails into ThumbnailCache without pruning to measure unbounded RAM growth!
        let snapBefore = PerfProcessSnapshot.capture()
        _ = await PerfMeasure.async(
            id: "stress.memory.thumbnail_cache_\(count)",
            suite: "stress",
            warmup: 0,
            iterations: 1,
            meta: ["images": "\(count)"]
        ) {
            for name in names {
                let img = await cache.load(name)
                PerfMeasure.blackHole(img != nil)
            }
        }
        let snapAfter = PerfProcessSnapshot.capture()
        let retainedMB = Double(Int64(snapAfter.physFootprintBytes) - Int64(snapBefore.physFootprintBytes)) / 1_048_576.0
        print(String(format: "  ↳ ThumbnailCache retained delta after %d thumbs: %.2f MB", count, retainedMB))
        cache.removeAll()
    }

    @MainActor
    @Test(.enabled(if: PerfConfig.suiteEnabled("stress", defaultOn: false)))
    func socketThreadChurnTorture() async throws {
        let clips = PerfFixtures.makeClips(count: 1_000)
        let model = AppModel(clips: clips)
        let dir = try PerfFixtures.tempDirectory(prefix: "stress-sock")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockURL = dir.appending(path: "churn.sock")

        let server = NClipServer { req in
            await MainActor.run { NClipCommands.answer(req, model: model) }
        }
        #expect(await server.start(at: sockURL))
        defer { Task { await server.stop() } }

        let sockPath = sockURL.path
        let cycles = PerfConfig.scale == .quick ? 100 : 300
        _ = try PerfMeasure.sync(
            id: "stress.ipc.connect_ping_close_\(cycles)",
            suite: "stress",
            warmup: 5,
            iterations: cycles,
            meta: ["note": "new OS thread per connection"]
        ) {
            let c = try Client(path: sockPath)
            try c.send(.ping)
            PerfMeasure.blackHole(try c.receive())
        }

        await server.stop()
    }
}
