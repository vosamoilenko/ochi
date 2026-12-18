import CoreGraphics
import Foundation

/// How long the machine has been quiet.
///
/// One call, no permission prompt, no event tap and no timer of its own. `.combinedSessionState`
/// counts keyboard and mouse from every process in the login session, which is the number the
/// face actually wants — a person reading in a browser the notch never hears about is not idle,
/// and a face that only watched this app would fall asleep while they worked.
///
/// The alternative was an `IOKit` `HIDIdleTime` read or a `CGEventTap`. The first is three more
/// lines and a service handle for the same number; the second asks for Accessibility, which is a
/// permission dialog spent on making eyes droop.
enum IdleSensor {
    /// `kCGAnyInputEventType`. Not `.null`: that asks how long since the last *null* event, which
    /// nothing ever posts, so the answer is seconds-since-login and the face never wakes again.
    private static let anyInput = CGEventType(rawValue: ~0)!

    static func seconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}
