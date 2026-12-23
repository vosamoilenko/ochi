import AppKit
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

    @Test func aScreenshotCaptureLandsAsAnImageClipOnTheShelf() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blobs = try BlobStore(root: root)
        let store = try ClipStore.inMemory()
        let model = AppModel(store: store, blobs: blobs)
        var kicked = 0
        model.kickRefiners = { await MainActor.run { kicked += 1 } }

        let url = root.appending(path: "Capture shot.png")
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 60,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)

        await model.addCapture(url)

        let clip = try #require(model.clips.first)
        #expect(clip.kind == .image)
        let name = try #require(clip.blobFilename)
        #expect(await blobs.blobData(name) == png)
        #expect(await blobs.thumbnailData(name) != nil)
        #expect(kicked == 1)

        // Adding the exact same screenshot again deduplicates to one clip.
        await model.addCapture(url)
        #expect(model.clips.count == 1)
    }

    @Test func pendingRecordingShowsThumbnailThenSwapsToClipUsingPreCapturedThumbnail() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blobs = try BlobStore(root: root)
        let store = try ClipStore.inMemory()
        let model = AppModel(store: store, blobs: blobs)

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 60,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let thumbPNG = try #require(rep.representation(using: .png, properties: [:]))
        let pendingID = UUID()

        model.beginPendingRecording(id: pendingID, thumbnailPNG: thumbPNG)
        #expect(model.pendingRecordings.count == 1)
        #expect(model.pendingRecordings.first?.id == pendingID)
        #expect(model.pendingRecordings.first?.thumbnail != nil)

        let url = try await movie(in: root)
        await model.addRecording(url, pendingID: pendingID, thumbnailPNG: thumbPNG)

        #expect(model.pendingRecordings.isEmpty)
        let clip = try #require(model.clips.first)
        let name = try #require(clip.blobFilename)
        #expect(await blobs.thumbnailData(name) == thumbPNG)
    }
}
