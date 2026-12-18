import Foundation

final class MicMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var rms: Float = 0

    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return rms
    }

    /// Called on the realtime audio thread: no allocation, no logging, nothing that can block.
    func write(rms: Float) {
        lock.lock()
        defer { lock.unlock() }
        self.rms = rms
    }

    func reset() {
        write(rms: 0)
    }
}
