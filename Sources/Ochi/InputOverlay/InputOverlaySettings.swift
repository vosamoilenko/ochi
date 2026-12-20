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

enum InputOverlayPosition: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomCenter
    case bottomRight

    var id: String { rawValue }

    var label: String {
        switch self {
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomCenter: "Bottom center"
        case .bottomRight: "Bottom right"
        }
    }

    var isTop: Bool {
        self == .topLeft || self == .topRight
    }
}

struct InputOverlaySettings: Equatable, Codable, Sendable {
    var mode: InputOverlayMode = .off
    var showsKeys: Bool = true
    var showsClicks: Bool = true
    var position: InputOverlayPosition = .bottomRight

    var hasAnyVisual: Bool {
        showsKeys || showsClicks
    }

    func shouldListen(isScreenRecording: Bool) -> Bool {
        hasAnyVisual && mode.isActive(isScreenRecording: isScreenRecording)
    }

    init(
        mode: InputOverlayMode = .off,
        showsKeys: Bool = true,
        showsClicks: Bool = true,
        position: InputOverlayPosition = .bottomRight
    ) {
        self.mode = mode
        self.showsKeys = showsKeys
        self.showsClicks = showsClicks
        self.position = position
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        mode = try container.decodeIfPresent(InputOverlayMode.self, forKey: .mode) ?? defaults.mode
        showsKeys = try container.decodeIfPresent(Bool.self, forKey: .showsKeys) ?? defaults.showsKeys
        showsClicks = try container.decodeIfPresent(Bool.self, forKey: .showsClicks) ?? defaults.showsClicks
        position = try container.decodeIfPresent(InputOverlayPosition.self, forKey: .position) ?? defaults.position
    }
}
