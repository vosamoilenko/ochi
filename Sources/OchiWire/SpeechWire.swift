import Darwin
import Foundation

/// Speech model backend selected by Ochi and executed inside `OchiSpeechWorker`.
public enum SpeechWorkerModel: String, Codable, Sendable, Equatable {
    case englishUnified
    case multilingualV3
}

/// Parent → worker control request sent as a JSON frame (`kind == 0x01`).
public enum SpeechWorkerRequest: Codable, Sendable, Equatable {
    case ping(id: String)
    case prewarm(model: SpeechWorkerModel)
    case begin(sessionID: String, model: SpeechWorkerModel, useVAD: Bool)
    case finish(sessionID: String)
    case cancel(sessionID: String)
    case transcribeFile(id: String, path: String, model: SpeechWorkerModel, useVAD: Bool)
    /// Followed by as many PCM frames as it takes to carry `sampleCount` samples.
    case transcribeSamples(id: String, model: SpeechWorkerModel, useVAD: Bool, sampleCount: Int)
    case shutdown
}

/// Worker → parent event sent as a JSON frame (`kind == 0x01`).
public enum SpeechWorkerEvent: Codable, Sendable, Equatable {
    case pong(id: String)
    case ready(sessionID: String)
    case partial(sessionID: String, text: String)
    case progress(what: String, fraction: Double?)
    case result(id: String, text: String)
    case error(id: String, message: String)
}

/// Binary length-prefixed framing over stdin/stdout pipes:
/// `[4-byte big-endian payload length][1-byte kind][payload bytes]`
/// - `kind == 0x01`: UTF-8 JSON (`SpeechWorkerRequest` or `SpeechWorkerEvent`)
/// - `kind == 0x02`: Raw little-endian `Float32` 16 kHz mono PCM samples
public enum SpeechWireFrame: Sendable {
    case json(Data)
    case pcm([Float])

    public static let kindJSON: UInt8 = 0x01
    public static let kindPCM: UInt8 = 0x02
    /// Guard against corrupt frames (64 MB max payload = >16 minutes of raw 16 kHz Float32 audio).
    public static let maxPayloadBytes: UInt32 = 64 * 1024 * 1024
    /// One minute per frame: a recording of any length is sent as several frames that all stay under the cap.
    public static let samplesPerFrame = 16_000 * 60

    public static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let payload = try JSONEncoder().encode(value)
        return wrap(kind: kindJSON, payload: payload)
    }

    public static func encodePCM(_ samples: [Float]) -> Data {
        let byteCount = samples.count * MemoryLayout<Float>.size
        var data = Data(capacity: 5 + byteCount)
        var length = UInt32(byteCount).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(kindPCM)
        samples.withUnsafeBytes { raw in
            if let base = raw.baseAddress, byteCount > 0 {
                data.append(base.assumingMemoryBound(to: UInt8.self), count: byteCount)
            }
        }
        return data
    }

    public static func wrap(kind: UInt8, payload: Data) -> Data {
        var out = Data(capacity: 5 + payload.count)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(kind)
        out.append(payload)
        return out
    }

    public static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// Blocking read of one complete frame from a POSIX file descriptor; returns `nil` on clean EOF or broken pipe.
    public static func readNext(from fd: Int32) -> SpeechWireFrame? {
        var header = [UInt8](repeating: 0, count: 5)
        guard readExact(into: &header, count: 5, from: fd) else { return nil }
        let length = (UInt32(header[0]) << 24)
            | (UInt32(header[1]) << 16)
            | (UInt32(header[2]) << 8)
            | UInt32(header[3])
        let kind = header[4]
        guard length <= maxPayloadBytes else { return nil }

        let byteCount = Int(length)
        var payload = Data(count: byteCount)
        if byteCount > 0 {
            let ok = payload.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                return readExact(into: base, count: byteCount, from: fd)
            }
            guard ok else { return nil }
        }

        switch kind {
        case kindJSON:
            return .json(payload)
        case kindPCM:
            let sampleCount = byteCount / MemoryLayout<Float>.size
            var samples = [Float](repeating: 0, count: sampleCount)
            if sampleCount > 0 {
                samples.withUnsafeMutableBytes { dst in
                    _ = payload.copyBytes(to: dst, count: sampleCount * MemoryLayout<Float>.size)
                }
            }
            return .pcm(samples)
        default:
            return nil
        }
    }

    private static func readExact(into buffer: UnsafeMutableRawPointer, count: Int, from fd: Int32) -> Bool {
        var offset = 0
        while offset < count {
            let n = Darwin.read(fd, buffer.advanced(by: offset), count - offset)
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

/// Collects the PCM frames that follow a `transcribeSamples` request until the announced count has arrived.
public struct SpeechSampleBatch: Sendable {
    public let expectedCount: Int
    public private(set) var samples: [Float] = []

    public init(expectedCount: Int) {
        self.expectedCount = expectedCount
    }

    public var isComplete: Bool { samples.count >= expectedCount }

    public mutating func append(_ frame: [Float]) {
        samples.append(contentsOf: frame)
    }
}

/// Streaming speech-activity gate with pre-speech ring buffering and trailing silence hold.
///
/// Shared between `Ochi` and `OchiSpeechWorker` with zero CoreML/FluidAudio dependency so `OchiCLI` stays lean.
/// - Evaluates incoming 16 kHz mono audio in 4096-sample (256 ms) chunks matching Silero VAD.
/// - Retains ~448 ms of pre-speech audio so onset consonants are never clipped when VAD triggers.
/// - Holds the gate open for ~1.5 s after speech drops below the negative threshold so natural
///   mid-sentence pauses stay continuous while extended silence/hiss is excluded from ASR encoding.
public struct VadSpeechGate: Sendable {
    public static let chunkSize = 4_096
    public static let defaultPrePadSamples = 7_168       // ~448 ms at 16 kHz
    public static let defaultSilenceHoldChunks = 6       // ~1.536 s at 256 ms/chunk
    public static let defaultSpeechThreshold: Float = 0.5
    public static let defaultNegativeThreshold: Float = 0.35

    public let prePadSamples: Int
    public let silenceHoldChunks: Int
    public let speechThreshold: Float
    public let negativeThreshold: Float

    private var pending: [Float] = []
    private var prePad: [Float] = []
    private var isSpeaking = false
    private var silentChunks = 0

    public private(set) var didDetectSpeech = false
    public private(set) var emittedSampleCount = 0

    public init(
        prePadSamples: Int = VadSpeechGate.defaultPrePadSamples,
        silenceHoldChunks: Int = VadSpeechGate.defaultSilenceHoldChunks,
        speechThreshold: Float = VadSpeechGate.defaultSpeechThreshold,
        negativeThreshold: Float = VadSpeechGate.defaultNegativeThreshold
    ) {
        self.prePadSamples = max(0, prePadSamples)
        self.silenceHoldChunks = max(1, silenceHoldChunks)
        self.speechThreshold = speechThreshold
        self.negativeThreshold = min(negativeThreshold, speechThreshold)
    }

    public mutating func reset() {
        pending.removeAll(keepingCapacity: true)
        prePad.removeAll(keepingCapacity: true)
        isSpeaking = false
        silentChunks = 0
        didDetectSpeech = false
        emittedSampleCount = 0
    }

    public mutating func push(_ samples: [Float], evaluateChunk: ([Float]) -> Float) -> [Float] {
        guard !samples.isEmpty else { return [] }
        pending.append(contentsOf: samples)
        var emitted: [Float] = []

        while pending.count >= Self.chunkSize {
            let chunk = Array(pending.prefix(Self.chunkSize))
            pending.removeFirst(Self.chunkSize)
            let prob = evaluateChunk(chunk)
            apply(chunk: chunk, probability: prob, into: &emitted)
        }
        return emitted
    }

    public mutating func pushAsync(
        _ samples: [Float],
        evaluateChunk: ([Float]) async throws -> Float
    ) async throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        pending.append(contentsOf: samples)
        var emitted: [Float] = []

        while pending.count >= Self.chunkSize {
            let chunk = Array(pending.prefix(Self.chunkSize))
            pending.removeFirst(Self.chunkSize)
            let prob = try await evaluateChunk(chunk)
            apply(chunk: chunk, probability: prob, into: &emitted)
        }
        return emitted
    }

    public mutating func flush() -> [Float] {
        defer {
            pending.removeAll(keepingCapacity: false)
            prePad.removeAll(keepingCapacity: false)
            isSpeaking = false
            silentChunks = 0
        }
        guard isSpeaking, !pending.isEmpty else { return [] }
        emittedSampleCount += pending.count
        return pending
    }

    /// Ends the stream like `flush()`, but first asks about audio too short to have been evaluated yet:
    /// a last word spoken after a long pause sits entirely in that remainder while the gate is closed.
    public mutating func flushAsync(evaluateChunk: ([Float]) async throws -> Float) async throws -> [Float] {
        guard !isSpeaking, !pending.isEmpty else { return flush() }
        guard try await evaluateChunk(pending) >= speechThreshold else { return flush() }
        didDetectSpeech = true
        return releaseHeldAudio()
    }

    /// Hands over everything received but not emitted, for when speech detection fails mid-stream
    /// and the audio has to continue without a gate.
    public mutating func releaseHeldAudio() -> [Float] {
        let held = prePad + pending
        prePad.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        emittedSampleCount += held.count
        return held
    }

    private mutating func apply(chunk: [Float], probability: Float, into emitted: inout [Float]) {
        if probability >= speechThreshold {
            didDetectSpeech = true
            silentChunks = 0
            if !isSpeaking {
                isSpeaking = true
                if !prePad.isEmpty {
                    emitted.append(contentsOf: prePad)
                    emittedSampleCount += prePad.count
                    prePad.removeAll(keepingCapacity: true)
                }
            }
            emitted.append(contentsOf: chunk)
            emittedSampleCount += chunk.count
        } else if isSpeaking {
            emitted.append(contentsOf: chunk)
            emittedSampleCount += chunk.count
            if probability < negativeThreshold {
                silentChunks += 1
                if silentChunks >= silenceHoldChunks {
                    isSpeaking = false
                    silentChunks = 0
                    prePad.removeAll(keepingCapacity: true)
                }
            }
        } else {
            guard prePadSamples > 0 else { return }
            prePad.append(contentsOf: chunk)
            if prePad.count > prePadSamples {
                prePad.removeFirst(prePad.count - prePadSamples)
            }
        }
    }
}
