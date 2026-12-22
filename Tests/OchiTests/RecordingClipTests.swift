import AVFoundation
import Foundation
import Testing

@testable import Ochi

@MainActor
@Suite struct RecordingClipTests {
    private func movie(in directory: URL) async throws -> URL {
        let url = directory.appending(path: "Capture test.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = try #require(buffer)
        for index in 0..<4 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 4))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    @Test func aRecordingLandsAsAFileClipWithOnlyAThumbnailStored() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let blobs = try BlobStore(root: root)
        let store = try ClipStore.inMemory()
        let model = AppModel(store: store, blobs: blobs)
        let url = try await movie(in: root)

        await model.addRecording(url)

        let clip = try #require(model.clips.first)
        #expect(clip.kind == .file)
        #expect(clip.filePaths == [url.path])
        #expect(!clip.isMissing)
        let name = try #require(clip.blobFilename)
        #expect(await blobs.thumbnailData(name) != nil)
        #expect(await blobs.blobData(name) == nil)
        #expect(try await store.liveBlobFilenames() == [name])

        // Copying the same movie by hand bumps this clip rather than adding a second one without a picture.
        let size = try #require(clip.byteSize)
        try await store.upsert(.file(names: [url.lastPathComponent], urls: [url], byteSize: size), source: "test")
        let records = try await store.records()
        #expect(records.count == 1)
        #expect(records.first?.blobFilename == name)
    }
}
