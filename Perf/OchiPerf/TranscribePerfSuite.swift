import AVFoundation
import FluidAudio
import Foundation
import Testing
@testable import Ochi

@Suite("OchiPerf: Transcribe", .serialized)
struct TranscribePerfSuite {
    private static func loadMono16k(_ url: URL) throws -> [Float] {
        try AudioConverter(resamplerQuality: .balanced).resampleAudioFile(url)
    }

    private static func resample48k(_ samples16k: [Float]) throws -> [AVAudioPCMBuffer] {
        let fmt16 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let fmt48 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let srcBuf = AVAudioPCMBuffer(pcmFormat: fmt16, frameCapacity: AVAudioFrameCount(samples16k.count))!
        srcBuf.frameLength = AVAudioFrameCount(samples16k.count)
        samples16k.withUnsafeBufferPointer { ptr in
            srcBuf.floatChannelData![0].update(from: ptr.baseAddress!, count: samples16k.count)
        }
        let conv = AVAudioConverter(from: fmt16, to: fmt48)!
        let dstCap = AVAudioFrameCount(samples16k.count * 3 + 1024)
        let dstBuf = AVAudioPCMBuffer(pcmFormat: fmt48, frameCapacity: dstCap)!
        var consumed = false
        var err: NSError?
        conv.convert(to: dstBuf, error: &err) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return srcBuf
        }
        let total = Int(dstBuf.frameLength)
        let chunkFrames = 1_920 // 40 ms at 48 kHz (matches MicCapture.chunksPerSecond = 25)
        var chunks: [AVAudioPCMBuffer] = []
        var offset = 0
        while offset < total {
            let n = min(chunkFrames, total - offset)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt48, frameCapacity: AVAudioFrameCount(n))!
            buf.frameLength = AVAudioFrameCount(n)
            buf.floatChannelData![0].update(from: dstBuf.floatChannelData![0] + offset, count: n)
            chunks.append(buf)
            offset += n
        }
        return chunks
    }

    private static func ms(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }

    @Test(.enabled(if: PerfConfig.suiteEnabled("transcribe", defaultOn: false)))
    func endToEndStopToTextLatencyAndParity() async throws {
        guard AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3)) else {
            return
        }
        guard let dir = ProcessInfo.processInfo.environment["OCHI_PARITY_DIR"], !dir.isEmpty else {
            return
        }
        let base = URL(fileURLWithPath: dir)
        let names = ["u1.wav", "u2.wav", "u3.wav", "u4.wav"]
        var clips: [(name: String, samples: [Float])] = []
        for name in names {
            let url = base.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            clips.append((name, try Self.loadMono16k(url)))
        }
        if let u4 = clips.first(where: { $0.name == "u4.wav" }) {
            clips.append(("u4x2_47s", u4.samples + [Float](repeating: 0, count: 4_800) + u4.samples))
        }
        #expect(!clips.isEmpty)

        // Warm Parakeet (including one-time silent ANE warm-up pass)
        let tPrewarm = ContinuousClock.now
        await SpeechModels.shared.prewarm()
        print(String(format: "[prewarm warm-E5RT] %.1f ms", Self.ms(ContinuousClock.now - tPrewarm)))

        let provider = ParakeetTranscriptionProvider()

        for publishCaptions in [true, false] {
            print("\n=== MODE: publishCaptions=\(publishCaptions) ===")
            for clip in clips {
                let roomTone = (0..<6_400).map { sin(Float($0) * 0.13) * 0.001 }
                let fullAudio = clip.samples + roomTone

                let tRef0 = ContinuousClock.now
                let refSegments = try await provider.transcribe(samples: fullAudio, reuse: nil)
                let refMs = Self.ms(ContinuousClock.now - tRef0)
                let refText = TranscriptFormatter.plain(refSegments)

                let accumulator = SampleAccumulator()
                let (updates, cont) = AsyncStream.makeStream(
                    of: SampleAccumulator.AudioProgress.self,
                    bufferingPolicy: .bufferingNewest(1)
                )
                let reuse = BatchWindowReuseContext(maximumEntries: 32)
                let coordinator = LiveResultCoordinator()
                let liveTask = Task.detached(priority: .userInitiated) {
                    try? await LiveTranscription.run(
                        snapshot: { accumulator.snapshot() },
                        updates: updates,
                        reuse: reuse,
                        coordinator: coordinator,
                        publishCaptions: publishCaptions
                    ) { _ in }
                }

                let chunk = 640 // 40 ms at 16 kHz
                var offset = 0
                while offset < fullAudio.count {
                    let end = min(fullAudio.count, offset + chunk)
                    let progress = accumulator.append(samples: Array(fullAudio[offset..<end]))
                    cont.yield(progress)
                    offset = end
                    if fullAudio.count - offset <= 8_000 {
                        try? await Task.sleep(for: .milliseconds(40))
                    } else if offset % (16_000 * 16) < chunk {
                        try? await Task.sleep(for: .milliseconds(120))
                    }
                }

                let tStop0 = ContinuousClock.now
                liveTask.cancel()
                cont.finish()
                let finalSnap = accumulator.takeAll()

                let path: String
                let finalText: String
                if let instant = coordinator.tryInstantResolve(finalSnapshot: finalSnap) {
                    coordinator.cancelAll()
                    path = "PATH1_INSTANT"
                    finalText = instant.text
                } else if let adopted = await coordinator.resolveAtStop(finalSnapshot: finalSnap) {
                    path = "PATH2_ADOPTED"
                    finalText = adopted.text
                } else {
                    let segs = try await provider.transcribe(samples: finalSnap.samples, reuse: reuse)
                    path = "PATH3_REUSE_FALLBACK"
                    finalText = TranscriptFormatter.plain(segs)
                }
                let stopMs = Self.ms(ContinuousClock.now - tStop0)
                let exactMatch = (finalText == refText)

                print(String(
                    format: "[%@] len=%.1fs | %@ stop=%.3f ms vs full=%.1f ms (%.0fx) | exact=%@",
                    clip.name,
                    Double(fullAudio.count) / 16_000.0,
                    path,
                    stopMs,
                    refMs,
                    refMs / max(stopMs, 0.001),
                    exactMatch ? "YES" : "NO"
                ))
                if !exactMatch {
                    print("  REF : \(refText)")
                    print("  GOT : \(finalText)")
                }
                #expect(exactMatch, "Transcript mismatch on \(clip.name) (publishCaptions=\(publishCaptions))")
            }
        }

        // Verify 48 kHz -> 16 kHz 40 ms chunked resampling produces exact transcript parity
        if let u3 = clips.first(where: { $0.name == "u3.wav" }) {
            let refText = TranscriptFormatter.plain(try await provider.transcribe(samples: u3.samples, reuse: nil))
            let chunks48 = try Self.resample48k(u3.samples)
            let acc = SampleAccumulator()
            let tResample0 = ContinuousClock.now
            for b in chunks48 { acc.append(b) }
            let resampleMs = Self.ms(ContinuousClock.now - tResample0)
            let snap = acc.takeAll()
            let gotText = TranscriptFormatter.plain(try await provider.transcribe(samples: snap.samples, reuse: nil))
            print(String(
                format: "\n[48kHz 40ms chunks u3.wav] %d chunks resampled in %.1f ms (%.3f ms/chunk) | exact=%@",
                chunks48.count, resampleMs, resampleMs / Double(chunks48.count), gotText == refText ? "YES" : "NO"
            ))
            if gotText != refText {
                print("  REF: \(refText)")
                print("  GOT: \(gotText)")
            }
            #expect(gotText == refText)
        }

        // Verify Path 3 worst-case (zero trailing silence on 47 s clip, with reuse)
        if let longClip = clips.last {
            let reuse = BatchWindowReuseContext(maximumEntries: 32)
            // Pre-decode up to 35 s as during live recording
            let prefix = Array(longClip.samples.prefix(16_000 * 35))
            _ = try await provider.transcribe(samples: prefix, reuse: reuse)
            let tPath3 = ContinuousClock.now
            let segs = try await provider.transcribe(samples: longClip.samples, reuse: reuse)
            let path3Ms = Self.ms(ContinuousClock.now - tPath3)
            let stats = await reuse.statistics()
            print(String(
                format: "[PATH3 worst-case zero-pause 47s] stop=%.1f ms | reuse hits=%d misses=%d | chars=%d",
                path3Ms, stats.hits, stats.misses, TranscriptFormatter.plain(segs).count
            ))
            #expect(stats.hits >= 2)
        }
    }
}
