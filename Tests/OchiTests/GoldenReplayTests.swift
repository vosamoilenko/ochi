import AnnotationCore
import AnnotationRender
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Ochi

/// Gated on `NC_GOLDENS` naming the capture directory, so it is skipped anywhere else.
@Suite(.enabled(if: GoldenReplay.root != nil), .serialized)
@MainActor
struct GoldenReplayTests {
    @Test func realCorpus() async throws {
        let root = try #require(GoldenReplay.root)
        try await GoldenReplay.run(
            input: root.appending(path: "input"),
            goldens: root,
            names: GoldenReplay.manifestNames(root.appending(path: "manifest.json")),
            legacy: true,
            label: "real"
        )
    }

    @Test func syntheticCorpus() async throws {
        let root = try #require(GoldenReplay.root).appending(path: "synthetic")
        try await GoldenReplay.run(
            input: root.appending(path: "input"),
            goldens: root,
            names: GoldenReplay.manifestNames(root.appending(path: "manifest.json")),
            legacy: true,
            label: "synthetic"
        )
    }
}

@MainActor
enum GoldenReplay {
    nonisolated static var root: URL? {
        ProcessInfo.processInfo.environment["NC_GOLDENS"].map {
            URL(filePath: $0, directoryHint: .isDirectory)
        }
    }

    static func manifestNames(_ url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return rows.compactMap { $0["blob"] as? String }
    }

    struct Diff {
        var name: String
        var goldenSize: (Int, Int)
        var replaySize: (Int, Int)
        var maxDelta: Int
        var differing: Double
        var visible: Double
    }

    static func run(
        input: URL, goldens: URL, names: [String], legacy: Bool, label: String
    ) async throws {
        let fileManager = FileManager.default
        var rows: [Diff] = []
        for name in names {
            let isReal = fileManager.fileExists(atPath: input.appending(path: name).path)
            let documentJSON = input.appending(path: "\(name).json")
            let backdropURL = isReal
                ? input.appending(path: name)
                : input.appending(path: "\(name).backdrop.png")
            let assetsDirectory = input.appending(path: "\(name).assets", directoryHint: .isDirectory)
            let goldenURL = goldens.appending(path: "\(name).png")

            let sandbox = URL(fileURLWithPath: NSTemporaryDirectory())
                .appending(path: "golden-replay-\(UUID().uuidString)")
            defer { try? fileManager.removeItem(at: sandbox) }
            try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: true)

            let blobs = try BlobStore(root: sandbox)
            let annotations = try AnnotationStore(root: sandbox)
            let backdrop = try Data(contentsOf: backdropURL)
            let blobName = try await blobs.store(imageData: backdrop, type: "public.png")

            let annotationsDirectory = sandbox.appending(path: "annotations", directoryHint: .isDirectory)
            try Data(contentsOf: documentJSON)
                .write(to: annotationsDirectory.appending(path: "\(blobName).json"))
            if fileManager.fileExists(atPath: assetsDirectory.path) {
                try fileManager.copyItem(
                    at: assetsDirectory,
                    to: annotationsDirectory.appending(path: "\(blobName).assets")
                )
            }

            let doc = try #require(try await annotations.load(blobName), "\(name): no document")
            let service = AnnotationRenderService()
            service.blobs = blobs
            service.annotations = annotations
            let clipID = UUID()
            _ = service.render(clip: clipID, blobFilename: blobName, doc: doc)
            var state: AnnotationRenderService.State?
            for _ in 0..<400 {
                try await Task.sleep(for: .milliseconds(10))
                state = service.state(clip: clipID, revision: doc.revision, stamp: SourceStamp(blobName))
                if state?.isSettled == true { break }
            }
            guard case .done(let replayed) = state else {
                Issue.record("\(name): the replay did not finish (\(String(describing: state)))")
                continue
            }

            let golden = try #require(raster(try Data(contentsOf: goldenURL)))
            let replay = try #require(raster(replayed))
            rows.append(compare(name: name, golden: golden, replay: replay))
            if let dumps = ProcessInfo.processInfo.environment["NC_GOLDEN_DIFFS"] {
                let directory = URL(filePath: dumps, directoryHint: .isDirectory)
                try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                try? replayed.write(to: directory.appending(path: "\(name).replay.png"))
                if let picture = difference(golden: golden, replay: replay),
                   let bytes = try? AnnotationRenderer.png(picture) {
                    try? bytes.write(to: directory.appending(path: "\(name).diff.png"))
                }
            }
        }

        print("=== \(label) ===")
        print("document | golden | replay | max Δ | % pixels differing | % differing > 8")
        for row in rows {
            print(
                "\(row.name) | \(row.goldenSize.0)x\(row.goldenSize.1) | "
                + "\(row.replaySize.0)x\(row.replaySize.1) | \(row.maxDelta) | "
                + String(format: "%.3f%% | %.3f%%", row.differing * 100, row.visible * 100)
            )
        }
        #expect(!rows.isEmpty)
    }

    static func difference(golden: Raster, replay: Raster) -> CGImage? {
        guard golden.width == replay.width, golden.height == replay.height,
              let context = AnnotationRenderer.bitmap(
                  CGSize(width: golden.width, height: golden.height)
              )
        else { return nil }
        let count = golden.width * golden.height
        var pixels = [UInt8](repeating: 255, count: count * 4)
        for index in 0..<count {
            var worst = 0
            for channel in 0..<4 {
                let offset = index * 4 + channel
                worst = max(worst, abs(Int(golden.pixels[offset]) - Int(replay.pixels[offset])))
            }
            let value = UInt8(min(255, worst * 8))
            pixels[index * 4] = value
            pixels[index * 4 + 1] = value
            pixels[index * 4 + 2] = value
        }
        guard let data = CFDataCreate(nil, pixels, pixels.count),
              let provider = CGDataProvider(data: data)
        else { return nil }
        _ = context
        return CGImage(
            width: golden.width, height: golden.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: golden.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    struct Raster {
        var width: Int
        var height: Int
        var pixels: [UInt8]
    }

    static func raster(_ data: Data) -> Raster? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = pixels.withUnsafeMutableBytes({ bytes in
            CGContext(
                data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Raster(width: width, height: height, pixels: pixels)
    }

    static func compare(name: String, golden: Raster, replay: Raster) -> Diff {
        guard golden.width == replay.width, golden.height == replay.height else {
            return Diff(
                name: name, goldenSize: (golden.width, golden.height),
                replaySize: (replay.width, replay.height),
                maxDelta: 255, differing: 1, visible: 1
            )
        }
        var maxDelta = 0
        var differing = 0
        var visible = 0
        let count = golden.width * golden.height
        for index in 0..<count {
            var worst = 0
            for channel in 0..<4 {
                let offset = index * 4 + channel
                let delta = abs(Int(golden.pixels[offset]) - Int(replay.pixels[offset]))
                worst = max(worst, delta)
            }
            if worst > 0 { differing += 1 }
            if worst > 8 { visible += 1 }
            maxDelta = max(maxDelta, worst)
        }
        return Diff(
            name: name, goldenSize: (golden.width, golden.height),
            replaySize: (replay.width, replay.height),
            maxDelta: maxDelta,
            differing: Double(differing) / Double(count),
            visible: Double(visible) / Double(count)
        )
    }
}
