import Foundation

enum InputOverlayMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case off
    case recording
    case always

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .recording: "Recording"
        case .always: "Always"
        }
    }

    var menuLabel: String {
        switch self {
        case .off: "Off"
        case .recording: "While Recording"
        case .always: "Always"
        }
    }

    var detail: String {
        switch self {
        case .off:
            "Off. Nothing listens for clicks or key presses."
        case .recording:
            "Shows clicks and key presses on screen only during screen recordings."
        case .always:
            "Shows clicks and key presses whenever Ochi is running."
        }
    }

    func isActive(isScreenRecording: Bool) -> Bool {
        switch self {
        case .off: false
        case .recording: isScreenRecording
        case .always: true
        }
    }
}

struct InputOverlaySettings: Equatable, Codable, Sendable {
    var mode: InputOverlayMode = .off
    var showsKeys: Bool = true
    var showsClicks: Bool = true

    var hasAnyVisual: Bool {
        showsKeys || showsClicks
    }

    func shouldListen(isScreenRecording: Bool) -> Bool {
        hasAnyVisual && mode.isActive(isScreenRecording: isScreenRecording)
    }

    init(
        mode: InputOverlayMode = .off,
        showsKeys: Bool = true,
        showsClicks: Bool = true
    ) {
        self.mode = mode
        self.showsKeys = showsKeys
        self.showsClicks = showsClicks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        mode = try container.decodeIfPresent(InputOverlayMode.self, forKey: .mode) ?? defaults.mode
        showsKeys = try container.decodeIfPresent(Bool.self, forKey: .showsKeys) ?? defaults.showsKeys
        showsClicks = try container.decodeIfPresent(Bool.self, forKey: .showsClicks) ?? defaults.showsClicks
    }
}
