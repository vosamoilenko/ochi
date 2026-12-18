import AppKit

/// Distinct levels per surface: macOS orders windows of equal level by whichever was ordered front last.
/// Every level is above `statusBar`: a notch surface behind the menu bar flickers as the bar redraws.
enum NotchWindowLevel {
    case clip
    case audio

    private var step: Int {
        switch self {
        case .clip: 3
        case .audio: 2
        }
    }

    var value: NSWindow.Level {
        NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + step)
    }
}
