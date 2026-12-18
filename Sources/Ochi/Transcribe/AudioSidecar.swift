import AVFoundation

/// Writes go through a serial queue, off the realtime tap thread. The file is created at the first buffer,
/// because a Bluetooth headset changes sample rate (A2DP to HFP) when capture starts.
final class AudioSidecar: @unchecked Sendable {
    let url: URL
    /// `AVAudioFile` has no close and writes the `.m4a` trailer on deallocation, so nothing may keep the writer alive past `close()`.
    private let queue = DispatchQueue(
        label: "NotchClipboard.AudioSidecar",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private var file: AVAudioFile?
    private var closed = false

    init(prefix: String) throws {
        url = try TranscribeScratch.file(prefix: prefix, extension: "m4a")
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        nonisolated(unsafe) let handedOver = buffer
        queue.async { self.append(handedOver) }
    }

    /// `AVAudioEngine`'s tap may reuse the buffer after its callback returns, and the write happens later, so copy the samples.
    func write(copyOf buffer: AVAudioPCMBuffer) {
        guard let copy = Self.copy(buffer) else { return }
        write(copy)
    }

    static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: buffer.audioBufferList)
        )
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, destination) {
            guard let input = from.mData, let output = to.mData else { continue }
            memcpy(output, input, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }

    func close() {
        queue.sync {
            closed = true
            file = nil
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard !closed else { return }
        if file == nil {
            let format = buffer.format
            file = try? AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitRateKey: 64000
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            TranscribeScratch.restrict(url)
        }
        try? file?.write(from: buffer)
    }
}

enum TranscribeScratch {
    static func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notch-transcribe", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // `createDirectory` leaves an existing directory's mode alone.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return directory
    }

    static func file(prefix: String, extension ext: String) throws -> URL {
        try directory()
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
            .appendingPathExtension(ext)
    }

    static func restrict(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
