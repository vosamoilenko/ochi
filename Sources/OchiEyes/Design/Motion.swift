import AppKit
import SwiftUI

/// The system's Reduce Motion setting, cached and invalidated when it changes. Read once per
/// frame by the face, so the workspace query is not paid on every step.
@MainActor
enum Motion {
    static var reduceMotion: Bool {
        if let cachedReduceMotion { return cachedReduceMotion }
        let value = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        cachedReduceMotion = value
        startWatchingReduceMotion()
        return value
    }

    private static var cachedReduceMotion: Bool?
    private static var reduceMotionObserver: (any NSObjectProtocol)?

    private static func startWatchingReduceMotion() {
        guard reduceMotionObserver == nil else { return }
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { cachedReduceMotion = nil }
        }
    }

    /// Hover glaze on a settings control.
    static var hoverOverlay: Animation {
        reduceMotion ? .linear(duration: 0) : .easeOut(duration: 0.12)
    }
}
