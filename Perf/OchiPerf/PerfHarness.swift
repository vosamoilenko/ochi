import AppKit
import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Ochi

// MARK: - Configuration

enum PerfScale: String, Sendable {
    case quick
    case standard
    case hard

    var multiplier: Double {
        switch self {
        case .quick: 0.4
        case .standard: 1.0
        case .hard: 2.0
        }
    }

    func scaled(_ base: Int, min floor: Int = 1) -> Int {
        max(floor, Int((Double(base) * multiplier).rounded()))
    }
}

enum PerfConfig {
    static let isActive: Bool = ProcessInfo.processInfo.environment["OCHI_PERF"] == "1"

    static let scale: PerfScale = {
        let raw = ProcessInfo.processInfo.environment["OCHI_PERF_SCALE"]?.lowercased() ?? "standard"
        return PerfScale(rawValue: raw) ?? .standard
    }()

    static let outputPath: String? = {
        let raw = ProcessInfo.processInfo.environment["OCHI_PERF_OUT"]
        return (raw?.isEmpty == false) ? raw : nil
    }()

    static let requestedSuites: Set<String> = {
        guard let raw = ProcessInfo.processInfo.environment["OCHI_PERF_SUITES"], !raw.isEmpty else {
            return []
        }
        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }()

    static func suiteEnabled(_ name: String, defaultOn: Bool = true) -> Bool {
        guard isActive else { return false }
        if requestedSuites.isEmpty { return defaultOn }
        if requestedSuites.contains("all") { return true }
        return requestedSuites.contains(name.lowercased())
    }
}

// MARK: - Result Schema

struct PerfBenchmarkResult: Codable, Sendable {
    let id: String
    let suite: String
    let iterations: Int
    let warmup: Int
    let minMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let p99Ms: Double
    let maxMs: Double
    let meanMs: Double
    let stddevMs: Double
    let totalMs: Double
    let opsPerSec: Double
    let throughputMBs: Double?
    let cpuUserMs: Double
    let cpuSysMs: Double
    let footprintBeforeBytes: UInt64
    let footprintAfterBytes: UInt64
    let footprintDeltaBytes: Int64
    let footprintPeakBytes: UInt64
    let meta: [String: String]
}

struct PerfHostInfo: Codable, Sendable {
    let cpuBrand: String
    let cpuCores: Int
    let memoryBytes: UInt64
    let osVersion: String
    let buildConfig: String
    let scale: String
    let timestamp: String

    static func current() -> PerfHostInfo {
        let formatter = ISO8601DateFormatter()
        #if DEBUG
        let config = "debug"
        #else
        let config = "release"
        #endif
        return PerfHostInfo(
            cpuBrand: sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon",
            cpuCores: ProcessInfo.processInfo.processorCount,
            memoryBytes: ProcessInfo.processInfo.physicalMemory,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            buildConfig: config,
            scale: PerfConfig.scale.rawValue,
            timestamp: formatter.string(from: Date())
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Recorder (JSONL append + live console scorecard)

final class PerfRecorder: @unchecked Sendable {
    static let shared = PerfRecorder()
    private let lock = NSLock()
    private var wroteHeader = false

    private init() {
        setvbuf(stdout, nil, _IONBF, 0)
    }

    func record(_ result: PerfBenchmarkResult) {
        lock.withLock {
            if !wroteHeader {
                wroteHeader = true
                let host = PerfHostInfo.current()
                let line = String(
                    format: "PERF [%@] %@ (%d cores, %.0f GB) scale=%@",
                    host.buildConfig,
                    host.cpuBrand,
                    host.cpuCores,
                    Double(host.memoryBytes) / 1_073_741_824.0,
                    host.scale
                )
                print(line)
                print(
                    String(
                        format: "%-38@ %6@ %9@ %9@ %9@ %10@ %9@",
                        "benchmark" as NSString,
                        "iters" as NSString,
                        "p50 ms" as NSString,
                        "p95 ms" as NSString,
                        "max ms" as NSString,
                        "ops/s" as NSString,
                        "mem MB" as NSString
                    )
                )
                if let path = PerfConfig.outputPath {
                    let metaObj: [String: Any] = [
                        "type": "host",
                        "host": [
                            "cpuBrand": host.cpuBrand,
                            "cpuCores": host.cpuCores,
                            "memoryBytes": host.memoryBytes,
                            "osVersion": host.osVersion,
                            "buildConfig": host.buildConfig,
                            "scale": host.scale,
                            "timestamp": host.timestamp,
                        ],
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: metaObj, options: [.sortedKeys]),
                       var str = String(data: data, encoding: .utf8)
                    {
                        str.append("\n")
                        appendLine(str, to: path)
                    }
                }
            }

            let memMB = Double(result.footprintAfterBytes) / 1_048_576.0
            let row = String(
                format: "%-38@ %6d %9.3f %9.3f %9.3f %10.1f %9.1f",
                result.id as NSString,
                result.iterations,
                result.p50Ms,
                result.p95Ms,
                result.maxMs,
                result.opsPerSec,
                memMB
            )
            print(row)

            if let path = PerfConfig.outputPath {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let payload = try? encoder.encode(result),
                   let raw = String(data: payload, encoding: .utf8)
                {
                    appendLine("{\"type\":\"result\",\"result\":\(raw)}\n", to: path)
                }
            }
        }
    }

    private func appendLine(_ text: String, to path: String) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = Data(text.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - Measurement Engine

enum PerfMeasure {
    @inline(never)
    static func blackHole<T>(_ value: T) {
        withUnsafePointer(to: value) { _ in }
    }

    static func sync(
        id: String,
        suite: String,
        warmup: Int = 3,
        iterations: Int = 30,
        bytesPerOp: Int? = nil,
        meta: [String: String] = [:],
        _ body: () throws -> Void
    ) rethrows -> PerfBenchmarkResult {
        for _ in 0..<warmup { try body() }

        let procBefore = PerfProcessSnapshot.capture()
        var samples = [Double]()
        samples.reserveCapacity(iterations)
        let clock = ContinuousClock()
        let wallStart = clock.now
        for _ in 0..<iterations {
            let t0 = clock.now
            try body()
            let elapsed = clock.now - t0
            samples.append(durationMs(elapsed))
        }
        let totalWallMs = durationMs(clock.now - wallStart)
        let procAfter = PerfProcessSnapshot.capture()

        let result = buildResult(
            id: id,
            suite: suite,
            warmup: warmup,
            samples: samples,
            totalWallMs: totalWallMs,
            bytesPerOp: bytesPerOp,
            before: procBefore,
            after: procAfter,
            meta: meta
        )
        PerfRecorder.shared.record(result)
        return result
    }

    static func async(
        id: String,
        suite: String,
        warmup: Int = 2,
        iterations: Int = 20,
        bytesPerOp: Int? = nil,
        meta: [String: String] = [:],
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> Void
    ) async rethrows -> PerfBenchmarkResult {
        for _ in 0..<warmup { try await body() }

        let procBefore = PerfProcessSnapshot.capture()
        var samples = [Double]()
        samples.reserveCapacity(iterations)
        let clock = ContinuousClock()
        let wallStart = clock.now
        for _ in 0..<iterations {
            let t0 = clock.now
            try await body()
            let elapsed = clock.now - t0
            samples.append(durationMs(elapsed))
        }
        let totalWallMs = durationMs(clock.now - wallStart)
        let procAfter = PerfProcessSnapshot.capture()

        let result = buildResult(
            id: id,
            suite: suite,
            warmup: warmup,
            samples: samples,
            totalWallMs: totalWallMs,
            bytesPerOp: bytesPerOp,
            before: procBefore,
            after: procAfter,
            meta: meta
        )
        PerfRecorder.shared.record(result)
        return result
    }

    static func durationMs(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1_000.0 + Double(c.attoseconds) / 1_000_000_000_000_000.0
    }

    private static func buildResult(
        id: String,
        suite: String,
        warmup: Int,
        samples: [Double],
        totalWallMs: Double,
        bytesPerOp: Int?,
        before: PerfProcessSnapshot,
        after: PerfProcessSnapshot,
        meta: [String: String]
    ) -> PerfBenchmarkResult {
        let sorted = samples.sorted()
        let n = max(1, sorted.count)
        let sum = sorted.reduce(0, +)
        let mean = sum / Double(n)
        let variance = sorted.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n)
        let stddev = variance.squareRoot()
        let p50 = percentile(0.50, in: sorted)
        let p95 = percentile(0.95, in: sorted)
        let p99 = percentile(0.99, in: sorted)
        let ops = p50 > 0 ? 1000.0 / p50 : (mean > 0 ? 1000.0 / mean : 0)
        let mbPerSec: Double? = bytesPerOp.flatMap { bytes in
            guard p50 > 0 else { return nil }
            return (Double(bytes) / 1_048_576.0) / (p50 / 1000.0)
        }
        let delta = Int64(after.physFootprintBytes) - Int64(before.physFootprintBytes)

        return PerfBenchmarkResult(
            id: id,
            suite: suite,
            iterations: sorted.count,
            warmup: warmup,
            minMs: sorted.first ?? 0,
            p50Ms: p50,
            p95Ms: p95,
            p99Ms: p99,
            maxMs: sorted.last ?? 0,
            meanMs: mean,
            stddevMs: stddev,
            totalMs: totalWallMs,
            opsPerSec: ops,
            throughputMBs: mbPerSec,
            cpuUserMs: max(0, after.cpuUserMs - before.cpuUserMs),
            cpuSysMs: max(0, after.cpuSystemMs - before.cpuSystemMs),
            footprintBeforeBytes: before.physFootprintBytes,
            footprintAfterBytes: after.physFootprintBytes,
            footprintDeltaBytes: delta,
            footprintPeakBytes: after.physFootprintPeakBytes,
            meta: meta
        )
    }

    private static func percentile(_ p: Double, in sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let rank = p * Double(sorted.count - 1)
        let lo = Int(rank.rounded(.down))
        let hi = min(lo + 1, sorted.count - 1)
        let frac = rank - Double(lo)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }
}

// MARK: - Deterministic Fixtures

final class PerfNoOpVault: SecretVaulting, @unchecked Sendable {
    func store(_ plaintext: String, for id: UUID) async throws -> String { id.uuidString }
    func read(_ ref: String) async throws -> String? { nil }
    func remove(_ ref: String) async throws {}
    func removeAll() async throws {}
    func count() async throws -> Int { 0 }
    func entries() async throws -> [VaultEntry] { [] }
}

struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64 = 0x0C41_9E8F_1234_5678) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    mutating func nextFloat() -> Float {
        Float(next() >> 40) / Float(1 << 24)
    }
}

enum PerfFixtures {
    static func shortTempDirectory(prefix: String) throws -> URL {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let dir = URL(fileURLWithPath: "/tmp/op-\(prefix)-\(shortID)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func tempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ochi-perf-\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func normalizedVector(dim: Int, rng: inout SplitMix64) -> [Float] {
        var v = [Float](repeating: 0, count: dim)
        var normSq: Float = 0
        for i in 0..<dim {
            let x = rng.nextFloat() * 2 - 1
            v[i] = x
            normSq += x * x
        }
        let inv = 1.0 / max(normSq.squareRoot(), 1e-6)
        for i in 0..<dim { v[i] *= inv }
        return v
    }

    static func makeClips(count: Int, seed: UInt64 = 42) -> [Clip] {
        var rng = SplitMix64(seed: seed)
        let now = Date()
        let apps = ["com.apple.Safari", "com.microsoft.VSCode", "com.apple.Terminal", "com.figma.Desktop", "com.apple.Notes"]
        var out: [Clip] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let kindIndex = i % 6
            let created = now.addingTimeInterval(-Double(i) * 17.0)
            let app = apps[i % apps.count]
            switch kindIndex {
            case 0:
                out.append(Clip(
                    id: UUID(),
                    kind: .text,
                    createdAt: created,
                    isFavorite: i % 19 == 0,
                    sourceBundleID: app,
                    text: "Performance audit note #\(i): latency p99 target is under 4ms on M3 Pro for clipboard item \(rng.next() % 9999)."
                ))
            case 1:
                out.append(Clip(
                    id: UUID(),
                    kind: .code,
                    createdAt: created,
                    isFavorite: i % 23 == 0,
                    sourceBundleID: "com.microsoft.VSCode",
                    text: "func computeScore_\(i)(_ a: [Float], _ b: [Float]) -> Float {\n    return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }\n}",
                    codeLanguage: "swift"
                ))
            case 2:
                out.append(Clip(
                    id: UUID(),
                    kind: .link,
                    createdAt: created,
                    isFavorite: false,
                    sourceBundleID: "com.apple.Safari",
                    text: "https://developer.apple.com/documentation/accelerate/vdsp/item-\(i)",
                    linkTitle: "Accelerate vDSP Reference #\(i)",
                    linkSiteName: "developer.apple.com"
                ))
            case 3:
                out.append(Clip(
                    id: UUID(),
                    kind: .color,
                    createdAt: created,
                    isFavorite: false,
                    sourceBundleID: "com.figma.Desktop",
                    text: String(format: "#%02X%02X%02X", (i * 17) % 256, (i * 31) % 256, (i * 53) % 256),
                    colorHex: String(format: "#%02X%02X%02X", (i * 17) % 256, (i * 31) % 256, (i * 53) % 256)
                ))
            case 4:
                out.append(Clip(
                    id: UUID(),
                    kind: .image,
                    createdAt: created,
                    isFavorite: i % 37 == 0,
                    sourceBundleID: "com.apple.Preview",
                    blobFilename: "blob-\(i).png",
                    byteSize: Int64(180_000 + (i % 50) * 12_000),
                    imageText: "Screenshot \(i): Build Succeeded in 1.42s — Instruments Time Profiler CPU 0.8%"
                ))
            default:
                out.append(Clip(
                    id: UUID(),
                    kind: .file,
                    createdAt: created,
                    isFavorite: false,
                    sourceBundleID: "com.apple.finder",
                    fileName: "report-\(i).pdf",
                    filePaths: ["/tmp/ochi-fixture/report-\(i).pdf"],
                    byteSize: Int64(42_000 + i * 100)
                ))
            }
        }
        return out
    }

    /// Generates a synthetic screenshot PNG containing high-contrast rendered text lines for OCR & image benchmarks.
    static func makeTextScreenshotPNG(width: Int, height: Int, lines: [String]? = nil) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Data() }

        // Dark background with subtle horizontal gradient bands so PNG compression is realistic (not a flat 5KB block).
        ctx.setFillColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        var rng = SplitMix64(seed: UInt64(width ^ (height << 16)))
        for idx in 0..<24 {
            let y = CGFloat(idx) * CGFloat(height) / 24.0
            let shade = 0.10 + CGFloat(rng.nextFloat()) * 0.06
            ctx.setFillColor(red: shade, green: shade * 1.04, blue: shade * 1.12, alpha: 1.0)
            ctx.fill(CGRect(x: 32, y: y + 6, width: CGFloat(width - 64), height: CGFloat(height) / 36.0))
        }

        let textLines = lines ?? [
            "Ochi Performance Suite — Screenshot OCR & Image Pipeline",
            "Target: Apple Silicon macOS 26 / Swift 6.2 Release Build",
            "Accelerate vDSP_mmul latency: 0.14 ms for 10,000 x 384 vectors",
            "SwiftData ClipStore records() hydration vs incremental pagination",
            "Vision VNRecognizeTextRequest fast vs accurate recognition benchmark",
            "Metal ExposureShader 60Hz offscreen render pass throughput",
            "func search(_ query: String, limit: Int = 50) async -> [SearchHit]",
            "https://github.com/vosamoilenko/ochi — Build 2026.12.22",
        ]

        let fontSize = max(18.0, CGFloat(height) / 34.0)
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: CGColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0),
        ]

        for (i, text) in textLines.enumerated() {
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            let y = CGFloat(height) - CGFloat(i + 2) * (fontSize * 1.75)
            guard y > fontSize else { break }
            ctx.textPosition = CGPoint(x: 64, y: y)
            CTLineDraw(line, ctx)
        }

        guard let cgImage = ctx.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return Data() }
        return out as Data
    }

    static func makeLargeSwiftCode(targetBytes: Int) -> String {
        let block = """
        @MainActor
        final class BenchmarkWorker_BLOCK {
            private var items: [UUID: String] = [:]
            func process(_ input: String, multiplier: Int) -> Int {
                guard !input.isEmpty, multiplier > 0 else { return 0 }
                let tokens = input.split(whereSeparator: \\.isWhitespace)
                return tokens.reduce(0) { acc, word in
                    acc &+ word.utf8.count &* multiplier
                }
            }
        }

        """
        var out = "import Foundation\n\n"
        out.reserveCapacity(targetBytes + 512)
        var n = 0
        while out.utf8.count < targetBytes {
            out += block.replacingOccurrences(of: "BLOCK", with: "\(n)")
            n += 1
        }
        return out
    }

    static func makeLargeHTML(targetBytes: Int) -> String {
        var html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Ochi Performance Audit &amp; Deep Profiling Guide</title>
          <meta property="og:title" content="Ochi Performance Engineering">
          <meta property="og:site_name" content="Ochi Labs">
          <meta property="og:description" content="End-to-end latency, memory footprint, and energy profiling across macOS and Windows.">
          <meta property="og:image" content="https://example.com/assets/perf-card.png">
          <link rel="apple-touch-icon" href="/icons/apple-touch.png">
        </head>
        <body>
        """
        let chunk = "<article class=\"entry\"><p>Clipboard latency, GPU surfaces, SQLite indexing, and CoreML embeddings measured on Apple Silicon.</p></article>\n"
        while html.utf8.count < targetBytes {
            html += chunk
        }
        html += "</body></html>"
        return html
    }

    /// Writes a synthetic XLM-RoBERTa binary vocab matching `SearchTokenizer`'s exact on-disk layout.
    static func writeSyntheticVocab(to url: URL, pieceCount: Int = 8_000) throws {
        var pieces: [(bytes: [UInt8], id: Int32, score: Float)] = []
        pieces.reserveCapacity(pieceCount)
        let wordMark = Array("▁".utf8)
        let baseWords = [
            "the", "and", "clip", "search", "swift", "memory", "vector", "cache",
            "metal", "gpu", "sqlite", "index", "perf", "frame", "copy", "paste",
            "code", "link", "image", "ocr", "audio", "vault", "secret", "notch",
            "eyes", "shelf", "window", "render", "latency", "throughput", "apple",
        ]
        var nextID: Int32 = 10
        for w in baseWords {
            pieces.append((wordMark + Array(w.utf8), nextID, -2.5))
            nextID += 1
            pieces.append((Array(w.utf8), nextID, -3.5))
            nextID += 1
        }
        for c in 33..<127 {
            let b = UInt8(c)
            pieces.append(([b], nextID, -6.0))
            nextID += 1
            pieces.append((wordMark + [b], nextID, -5.5))
            nextID += 1
        }
        var idx = 0
        while pieces.count < pieceCount {
            let s = "tok\(idx)"
            pieces.append((wordMark + Array(s.utf8), nextID, -7.0 - Float(idx % 50) * 0.1))
            nextID += 1
            idx += 1
        }

        // Deduplicate & sort lexicographically by UTF-8 bytes as required by SearchTokenizer binary search.
        var unique: [[UInt8]: (Int32, Float)] = [:]
        for p in pieces { unique[p.bytes] = (p.id, p.score) }
        let sorted = unique.sorted { lhs, rhs in
            lhs.key.lexicographicallyPrecedes(rhs.key)
        }

        let count = UInt32(sorted.count)
        let lowestScore: Float = -15.0
        var data = Data()
        withUnsafeBytes(of: count.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: lowestScore.bitPattern.littleEndian) { data.append(contentsOf: $0) }

        var offsets: [UInt32] = []
        offsets.reserveCapacity(sorted.count + 1)
        var cursor: UInt32 = 0
        for (bytes, _) in sorted {
            offsets.append(cursor)
            cursor += UInt32(bytes.count)
        }
        offsets.append(cursor)

        for off in offsets {
            withUnsafeBytes(of: off.littleEndian) { data.append(contentsOf: $0) }
        }
        for (_, pair) in sorted {
            withUnsafeBytes(of: pair.0.littleEndian) { data.append(contentsOf: $0) }
        }
        for (_, pair) in sorted {
            withUnsafeBytes(of: pair.1.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        for (bytes, _) in sorted {
            data.append(contentsOf: bytes)
        }
        try data.write(to: url, options: .atomic)
    }
}
