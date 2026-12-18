import Foundation

/// NotchClipboard's recording, told to the face.
///
/// `recordingStopped` sends attention back to zero and nothing else, which is what lets the
/// reducer fire the rebound blink a suppressed blink owes — anything expressive there would land
/// on top of it.
@MainActor
final class EyesAppChannel {
    private let sink: EyesEventSink

    init(sink: EyesEventSink) {
        self.sink = sink
    }

    /// The events one recording transition sends, in order. Pure, so the table is testable
    /// without a face. A repeat of the same state sends nothing: the publisher posts on every
    /// surface change, not only on recording changes.
    static func events(
        from old: SurfaceState.Recording,
        to new: SurfaceState.Recording
    ) -> [EyesEvent] {
        guard old != new else { return [] }
        switch (old, new) {
        case (_, .recording):
            return [.emote(.focused, intensity: 0.8, hold: nil), .attention(0.85)]
        case (.recording, _):
            return [.attention(0)]
        case (.transcribing, .idle):
            return [.emote(.happy, intensity: 0.7, hold: 0.8)]
        default:
            return []
        }
    }

    func recordingChanged(from old: SurfaceState.Recording, to new: SurfaceState.Recording) {
        for event in Self.events(from: old, to: new) { sink.send(event) }
    }
}
