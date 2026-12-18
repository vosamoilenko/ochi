import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class ImageCompressionService: DerivedReading {
    static let shared = ImageCompressionService()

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

    struct OriginalInfo: Equatable, Sendable {
        var pixelSize: CGSize
        var byteCount: Int
    }

    /// A property, not an init parameter: the shared instance is built before the store exists.
    var blobs: BlobStore?

    // MARK: Caches

    private(set) var compressions = DerivedStore<UUID, State>()

    private var settledCompressions: [DerivedKey<UUID>] = []

    static let compressionBudget = 64 * 1_000_000

    /// A miss is cached too, as `.some(nil)`, or every frame would start another disk read.
    private(set) var originals = DerivedStore<SingleFacet, OriginalInfo?>()

    /// An `originalInfo` read files nothing until it lands and the render path asks every frame, so in-flight reads are tracked.
    private var loadingOriginals: Set<DerivedKey<SingleFacet>> = []

    nonisolated var isWebPAvailable: Bool { CwebpLocator.url != nil }

    // MARK: Compressing

    func state(clip clipID: UUID, optimization: ImageOptimization, stamp: SourceStamp) -> State? {
        compressions.value(clip: clipID, facet: optimization.id, stamp: stamp)
    }

    func state(clip: Clip, optimization: ImageOptimization) -> State? {
        state(clip: clip.id, optimization: optimization, stamp: Self.stamp(for: clip))
    }

    func data(clip: Clip, optimization: ImageOptimization) -> Data? {
        state(clip: clip, optimization: optimization)?.data
    }

    @discardableResult
    func compress(clip: Clip, optimization: ImageOptimization) -> State {
        guard let name = clip.blobFilename else {
            let stamp = Self.stamp(for: clip)
            compressions.set(.failed, clip: clip.id, facet: optimization.id, stamp: stamp)
            return .failed
        }
        return compress(clip: clip.id, blobFilename: name, optimization: optimization)
    }

    @discardableResult
    func compress(
        clip clipID: UUID, blobFilename name: String, optimization: ImageOptimization
    ) -> State {
        let stamp = SourceStamp(name)
        if let existing = compressions.value(clip: clipID, facet: optimization.id, stamp: stamp) {
            return existing
        }
        guard let blobs else {
            compressions.set(.failed, clip: clipID, facet: optimization.id, stamp: stamp)
            return .failed
        }
        compressions.set(.running, clip: clipID, facet: optimization.id, stamp: stamp)
        Task.detached(priority: .utility) {
            let state: State
            if let source = await blobs.blobData(name),
               let encoded = try? await Self.encode(source, as: optimization) {
                state = .done(encoded)
            } else {
                state = .failed
            }
            await MainActor.run { [weak self] in
                self?.settle(state, key: DerivedKey(clip: clipID, facet: optimization.id, stamp: stamp))
            }
        }
        return .running
    }

    private func settle(_ state: State, key: DerivedKey<UUID>) {
        compressions.set(state, clip: key.clip, facet: key.facet, stamp: key.stamp)
        settledCompressions = settledCompressions.filter { $0 != key } + [key]
        var held = compressions.values.reduce(0) { $0 + ($1.byteCount ?? 0) }
        while held > Self.compressionBudget, settledCompressions.count > 1 {
            let evicted = settledCompressions.removeFirst()
            held -= compressions.value(
                clip: evicted.clip, facet: evicted.facet, stamp: evicted.stamp
            )?.byteCount ?? 0
            compressions.clear(clip: evicted.clip, facet: evicted.facet, stamp: evicted.stamp)
        }
    }

    // MARK: The original

    @discardableResult
    func originalInfo(clip: Clip) -> OriginalInfo? {
        let stamp = Self.stamp(for: clip)
        if let cached = originals.value(clip: clip.id, stamp: stamp) { return cached }
        guard let name = clip.blobFilename, let blobs else { return nil }
        let key = DerivedKey(clip: clip.id, facet: SingleFacet(), stamp: stamp)
        guard !loadingOriginals.contains(key) else { return nil }
        loadingOriginals.insert(key)
        let clipID = clip.id
        Task.detached(priority: .utility) {
            let info = Self.info(at: await blobs.blobURL(name))
            await MainActor.run { [weak self] in
                self?.originals.set(info, clip: clipID, stamp: stamp)
                self?.loadingOriginals.remove(key)
            }
        }
        return nil
    }

    /// `CGImageSourceCopyPropertiesAtIndex` reads the header without decoding the bitmap.
    nonisolated static func info(of data: Data) -> OriginalInfo? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = pixelSize(of: source)
        else { return nil }
        return OriginalInfo(pixelSize: size, byteCount: data.count)
    }

    nonisolated static func info(at url: URL) -> OriginalInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = pixelSize(of: source),
              let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        else { return nil }
        return OriginalInfo(pixelSize: size, byteCount: bytes)
    }

    private nonisolated static func pixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    // MARK: Encoding

    /// Stamp on the blob name, not `Clip.text`: OCR text lands after capture and would invalidate every compression.
    nonisolated static func stamp(for clip: Clip) -> SourceStamp {
        SourceStamp(clip.blobFilename)
    }

    enum CompressionError: Error {
        case decodeFailed
        case encodeFailed
        case cwebpMissing
        case cwebpFailed
        case cwebpTimedOut
    }

    static let cwebpTimeout: Duration = .seconds(30)

    nonisolated static func encode(
        _ data: Data, as optimization: ImageOptimization
    ) async throws -> Data {
        let quality = min(
            max(optimization.quality, ImageOptimization.qualityRange.lowerBound),
            ImageOptimization.qualityRange.upperBound
        )
        return switch optimization.format {
        case .jpeg: try encode(data, to: .jpeg, quality: quality)
        case .heic: try encode(data, to: .heic, quality: quality)
        case .webp: try await encodeWebP(data, quality: quality)
        }
    }

    /// Decoded whole, not through `CGImageSourceCreateThumbnailAtIndex`: this re-encodes at full size and never resizes.
    private nonisolated static func encode(
        _ data: Data, to type: UTType, quality: Double
    ) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CompressionError.decodeFailed }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, type.identifier as CFString, 1, nil
        ) else { throw CompressionError.encodeFailed }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw CompressionError.encodeFailed }
        return output as Data
    }

    /// ImageIO cannot write WebP. `cwebp` gets a PNG, not the blob: a Homebrew `cwebp` reads TIFF only when built against libtiff.
    private nonisolated static func encodeWebP(
        _ data: Data, quality: Double
    ) async throws -> Data {
        guard let cwebp = CwebpLocator.url else { throw CompressionError.cwebpMissing }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let png = Thumbnailer.pngData(from: image)
        else { throw CompressionError.decodeFailed }

        let directory = try scratchDirectory()
        let input = directory.appending(path: "in.png")
        let output = directory.appending(path: "out.webp")
        defer { try? FileManager.default.removeItem(at: directory) }

        try png.write(to: input, options: .atomic)
        let process = Process()
        process.executableURL = cwebp
        process.arguments = [
            "-quiet", "-q", String(Int((quality * 100).rounded())), input.path, "-o", output.path
        ]
        // Inherited pipes would fill and deadlock a long encode.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Awaited, not `waitUntilExit`, which parks a cooperative thread. Set before `run()` so a fast exit cannot be missed.
        let (exits, exited) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        process.terminationHandler = { finished in
            exited.yield(finished.terminationStatus)
            exited.finish()
        }
        try process.run()
        let status = await withTaskGroup(of: Int32?.self) { group in
            group.addTask {
                for await code in exits { return code }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: cwebpTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let status else {
            process.terminate()
            throw CompressionError.cwebpTimedOut
        }
        guard status == 0, let encoded = try? Data(contentsOf: output)
        else { throw CompressionError.cwebpFailed }
        return encoded
    }

    /// One owner-only directory per encode: concurrent encodes would overwrite each other's `in.png`, and the intermediate is a full copy of the picture.
    private nonisolated static func scratchDirectory() throws -> URL {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = caches
            .appending(path: "Ochi", directoryHint: .isDirectory)
            .appending(path: "compress", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    // MARK: Pruning

    func prune(keeping ids: Set<UUID>) {
        compressions.prune(keeping: ids)
        settledCompressions = settledCompressions.filter { ids.contains($0.clip) }
        originals.prune(keeping: ids)
        loadingOriginals = loadingOriginals.filter { ids.contains($0.clip) }
    }

    func removeAll() {
        compressions.removeAll()
        settledCompressions = []
        originals.removeAll()
        loadingOriginals = []
    }
}

// MARK: - cwebp

enum CwebpLocator {
    static let homebrewPaths = ["/opt/homebrew/bin/cwebp", "/usr/local/bin/cwebp"]

    static let url: URL? = locate()

    static var isAvailable: Bool { url != nil }

    private static func locate() -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = homebrewPaths + path.split(separator: ":").map { "\($0)/cwebp" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
