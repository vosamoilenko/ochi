import AVFoundation

/// Bails on a non-float or interleaved buffer: there `floatChannelData[0]` is one packed pointer over every channel.
enum AudioLevels {
    static func measure(
        _ buffer: AVAudioPCMBuffer, into meter: MicMeter
    ) {
        guard !buffer.format.isInterleaved, let channel = buffer.floatChannelData?[0] else {
            return
        }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sumOfSquares: Float = 0
        for i in 0..<count {
            let sample = channel[i]
            sumOfSquares += sample * sample
        }
        let rms = (sumOfSquares / Float(count)).squareRoot()
        meter.write(rms: tanh(rms * 4))
    }
}
