import Accelerate
import CoreML
import CryptoKit
import Foundation
import os

/// The sentence model behind search by meaning. Everything after the one download runs on this Mac.
actor SearchModel {
    enum Failure: Error, CustomStringConvertible {
        case download(String)
        case damaged
        case unreadable

        var description: String {
            switch self {
            case .download(let reason): "The download did not finish. \(reason)"
            case .damaged: "The download was damaged. Try again."
            case .unreadable: "The search model could not be opened."
            }
        }
    }

    static let archive = URL(
        string: "https://github.com/vosamoilenko/ochi/releases/download/search-model-1/ochi-search-model-1.zip"
    )!
    static let checksum = "ea3d93a952e9137632aa965a3ade6eadb846a9ad6ca23d57a351f2cff400d67e"
    static let folderName = "search-model"
    static let dimension = 384
    private static let tokenLimit = 128
    private static let padding: Int32 = 1
    private static let idleLimit: Duration = .seconds(60)

    private let root: URL
    private var loaded: (model: MLModel, tokenizer: SearchTokenizer)?
    private var eviction: Task<Void, Never>?

    init(root: URL) {
        self.root = root
    }

    private var folder: URL { root.appending(path: Self.folderName, directoryHint: .isDirectory) }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: "vocabulary.bin").path)
    }

    // MARK: Install

    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard !isInstalled else { return }
        let files = FileManager.default
        let work = root.appending(path: "search-model-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        let zip = work.appending(path: "model.zip")
        try await Download(to: zip, progress: progress).run(Self.archive)
        try Task.checkCancellation()
        guard try Self.sha256(of: zip) == Self.checksum else { throw Failure.damaged }

        let status = try await Self.runUnzip(zip: zip, into: work)
        guard status == 0 else { throw Failure.damaged }

        // Moved last and in one step, so a half-finished install never looks installed.
        try? files.removeItem(at: folder)
        try files.moveItem(at: work.appending(path: Self.folderName), to: folder)
    }

    func uninstall() {
        eviction?.cancel()
        eviction = nil
        loaded = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private static func runUnzip(zip: URL, into work: URL) async throws -> Int32 {
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, work.path]
        let state = OSAllocatedUnfairLock<CheckedContinuation<Int32, any Error>?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0 = continuation }
                unzip.terminationHandler = { process in
                    let cont = state.withLock { slot -> CheckedContinuation<Int32, any Error>? in
                        defer { slot = nil }
                        return slot
                    }
                    cont?.resume(returning: process.terminationStatus)
                }
                do {
                    try unzip.run()
                } catch {
                    let cont = state.withLock { slot -> CheckedContinuation<Int32, any Error>? in
                        defer { slot = nil }
                        return slot
                    }
                    cont?.resume(throwing: error)
                }
            }
        } onCancel: {
            if unzip.isRunning { unzip.terminate() }
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Vectors

    /// Unit length, so a dot product is the similarity. Long clips are pooled across up to 3 windows
    /// (head, middle, tail) and re-normalized so text past token 128 stays searchable.
    func vector(for text: String) throws -> [Float] {
        let (model, tokenizer) = try load()
        let chunks = tokenizer.tokenChunks(for: text, limit: Self.tokenLimit, maxChunks: 3)
        var vectors: [[Float]] = []
        vectors.reserveCapacity(chunks.count)
        for tokens in chunks {
            vectors.append(try predict(tokens: tokens, model: model))
        }
        return Self.meanNormalized(vectors)
    }

    private func predict(tokens: [Int32], model: MLModel) throws -> [Float] {
        let shape = [1, Self.tokenLimit]
        let ids = MLShapedArray<Int32>(
            scalars: tokens + Array(repeating: Self.padding, count: Self.tokenLimit - tokens.count),
            shape: shape
        )
        let mask = MLShapedArray<Int32>(
            scalars: (0..<Self.tokenLimit).map { $0 < tokens.count ? 1 : 0 },
            shape: shape
        )
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "ids": MLMultiArray(ids), "mask": MLMultiArray(mask)
        ])
        guard let output = try model.prediction(from: input).featureValue(for: "vector")?.multiArrayValue
        else { throw Failure.unreadable }
        return MLShapedArray<Float>(output).scalars.map { $0 }
    }

    /// Averages multiple chunk embeddings and L2-normalizes the result to unit length.
    nonisolated static func meanNormalized(_ vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        if vectors.count == 1 { return first }
        let dim = first.count
        var sum = first
        for vector in vectors.dropFirst() where vector.count == dim {
            vDSP.add(sum, vector, result: &sum)
        }
        let norm = sqrt(vDSP.sumOfSquares(sum))
        guard norm > 1e-12 else { return first }
        return vDSP.multiply(1 / norm, sum)
    }

    private func load() throws -> (model: MLModel, tokenizer: SearchTokenizer) {
        evictWhenIdle()
        if let loaded { return loaded }
        guard let tokenizer = SearchTokenizer(vocabulary: folder.appending(path: "vocabulary.bin"))
        else { throw Failure.unreadable }
        let configuration = MLModelConfiguration()
        // The CPU answers in about 4 ms and opens in 0.2 s; the Neural Engine takes 8 s to prepare this model.
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: folder.appending(path: "model.mlmodelc"), configuration: configuration)
        loaded = (model, tokenizer)
        return (model, tokenizer)
    }

    private func evictWhenIdle() {
        eviction?.cancel()
        eviction = Task { [weak self] in
            try? await Task.sleep(for: Self.idleLimit)
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    private func unload() {
        loaded = nil
    }
}

private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<Void, any Error>?
        var moveError: (any Error)?
    }

    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(to destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: url)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is gone once this returns, so it is moved here.
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
                throw SearchModel.Failure.download("The server did not have the file.")
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            state.withLock { $0.moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, moveError) = state.withLock { s -> (CheckedContinuation<Void, any Error>?, (any Error)?) in
            let pair = (s.continuation, s.moveError)
            s.continuation = nil
            return pair
        }
        guard let continuation else { return }
        if let error {
            let isCancelled = (error as? URLError)?.code == .cancelled
            continuation.resume(
                throwing: isCancelled ? CancellationError() : SearchModel.Failure.download(error.localizedDescription)
            )
        } else if let moveError {
            continuation.resume(throwing: moveError)
        } else {
            continuation.resume()
        }
    }
}
