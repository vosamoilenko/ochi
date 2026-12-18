import SwiftUI
import AppKit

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

    static var unfold: Animation {
        reduceMotion
            ? .linear(duration: 0)
            : .interpolatingSpring(stiffness: 240, damping: 26)
    }

    static var contentFade: Animation {
        reduceMotion ? .linear(duration: 0) : .easeOut(duration: 0.14)
    }

    static let windowFade: TimeInterval = 0.14

    static var hoverOverlay: Animation {
        reduceMotion ? .linear(duration: 0) : .easeOut(duration: 0.12)
    }

    static let staggerStep: Double = 0.024
    static let staggerCap = 10

    static func tileDelay(index: Int) -> Double {
        reduceMotion ? 0 : Double(min(index, staggerCap)) * staggerStep
    }

    static var shimmer: Animation {
        reduceMotion
            ? .linear(duration: 0)
            : .linear(duration: 1.1).repeatForever(autoreverses: false)
    }

    static let contentLeadIn: Double = 0.06

    static let longPress: Duration = .milliseconds(420)

    static var pullRelease: Animation {
        reduceMotion ? .linear(duration: 0) : .interpolatingSpring(stiffness: 320, damping: 20)
    }

    static let stampRefreshInterval: TimeInterval = 5
}
