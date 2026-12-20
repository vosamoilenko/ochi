import AppKit
import Carbon.HIToolbox
import Foundation

struct InputModifiers: OptionSet, Hashable, Sendable {
    let rawValue: UInt8

    static let function = InputModifiers(rawValue: 1 << 0)
    static let control = InputModifiers(rawValue: 1 << 1)
    static let option = InputModifiers(rawValue: 1 << 2)
    static let shift = InputModifiers(rawValue: 1 << 3)
    static let command = InputModifiers(rawValue: 1 << 4)

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    init(cgFlags: CGEventFlags) {
        var result: InputModifiers = []
        if cgFlags.contains(.maskSecondaryFn) { result.insert(.function) }
        if cgFlags.contains(.maskControl) { result.insert(.control) }
        if cgFlags.contains(.maskAlternate) { result.insert(.option) }
        if cgFlags.contains(.maskShift) { result.insert(.shift) }
        if cgFlags.contains(.maskCommand) { result.insert(.command) }
        self = result
    }

    var symbols: String {
        var result = ""
        if contains(.function) { result += "fn" }
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

enum InputMouseButton: String, Equatable, Sendable {
    case left
    case right
    case other

    var clickLabel: String {
        switch self {
        case .left: "Click"
        case .right: "Right Click"
        case .other: "Middle Click"
        }
    }
}

enum InputOverlayEvent: Equatable, Sendable {
    case keyDown(
        keyCode: UInt16,
        characters: String?,
        modifiers: InputModifiers,
        isRepeat: Bool,
        isSecure: Bool,
        at: TimeInterval
    )
    case flagsChanged(
        keyCode: UInt16,
        modifiers: InputModifiers,
        capsLock: Bool,
        at: TimeInterval
    )
    case mouseDown(
        button: InputMouseButton,
        location: CGPoint,
        clickCount: Int,
        modifiers: InputModifiers,
        at: TimeInterval
    )
}

struct InputKeyBadge: Equatable, Identifiable, Sendable {
    let id: UInt64
    var label: String
    var count: Int
    var isHeld: Bool
    var updatedAt: TimeInterval
}

struct InputClickRipple: Equatable, Identifiable, Sendable {
    let id: UInt64
    let location: CGPoint
    let button: InputMouseButton
    let clickCount: Int
    let createdAt: TimeInterval
}

enum InputOverlayGeometry {
    /// Converts Quartz global display coordinates (top-left of primary display, Y down)
    /// into AppKit global screen coordinates (bottom-left of primary display, Y up).
    static func cocoaPoint(fromCG point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    static func hudOrigin(
        for visibleFrame: CGRect,
        hudSize: CGSize,
        position: InputOverlayPosition = .bottomRight,
        edgeInset: CGFloat = 24
    ) -> CGPoint {
        let x: CGFloat = switch position {
        case .topLeft, .bottomLeft:
            visibleFrame.minX + edgeInset
        case .bottomCenter:
            visibleFrame.midX - hudSize.width / 2
        case .topRight, .bottomRight:
            visibleFrame.maxX - hudSize.width - edgeInset
        }
        let y: CGFloat = switch position {
        case .topLeft, .topRight:
            visibleFrame.maxY - hudSize.height - edgeInset
        case .bottomLeft, .bottomCenter, .bottomRight:
            visibleFrame.minY + edgeInset
        }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}

enum InputKeyFormatter {
    static func keyLabel(keyCode: UInt16, characters: String?, modifiers: InputModifiers) -> String {
        var displayModifiers = modifiers
        if implicitFunctionKeyCodes.contains(keyCode) {
            displayModifiers.remove(.function)
        }
        let key = keyCap(keyCode: keyCode, characters: characters)
        let prefix = displayModifiers.symbols
        if prefix.isEmpty { return key }
        if displayModifiers == [.function] {
            return "\(prefix) \(key)"
        }
        return prefix + key
    }

    static func modifierClickLabel(modifiers: InputModifiers, button: InputMouseButton) -> String {
        let prefix = modifiers.symbols
        guard !prefix.isEmpty else { return button.clickLabel }
        return "\(prefix) \(button.clickLabel)"
    }

    static func keyCap(keyCode: UInt16, characters: String?) -> String {
        if let named = namedKeys[keyCode] { return named }
        if let characters, let scalar = characters.unicodeScalars.first, characters.count == 1 {
            let isPrivateUse = (0xF700...0xF8FF).contains(Int(scalar.value))
            let isUnprintable = CharacterSet.controlCharacters.union(.illegalCharacters).contains(scalar)
            if !isPrivateUse, !isUnprintable, !scalar.properties.isWhitespace {
                return characters.uppercased()
            }
        }
        if let fallback = ansiKeys[keyCode] { return fallback }
        return "#\(keyCode)"
    }

    /// Navigation and function keys automatically carry `.maskSecondaryFn` in CGEventFlags on macOS.
    private static let implicitFunctionKeyCodes: Set<UInt16> = [
        UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow), UInt16(kVK_UpArrow), UInt16(kVK_DownArrow),
        UInt16(kVK_Home), UInt16(kVK_End), UInt16(kVK_PageUp), UInt16(kVK_PageDown),
        UInt16(kVK_ForwardDelete), UInt16(kVK_Help),
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4),
        UInt16(kVK_F5), UInt16(kVK_F6), UInt16(kVK_F7), UInt16(kVK_F8),
        UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12),
        UInt16(kVK_F13), UInt16(kVK_F14), UInt16(kVK_F15), UInt16(kVK_F16),
        UInt16(kVK_F17), UInt16(kVK_F18), UInt16(kVK_F19), UInt16(kVK_F20)
    ]

    private static let namedKeys: [UInt16: String] = [
        UInt16(kVK_Space): "Space",
        UInt16(kVK_Return): "↩",
        UInt16(kVK_ANSI_KeypadEnter): "⌤",
        UInt16(kVK_Tab): "⇥",
        UInt16(kVK_Escape): "⎋",
        UInt16(kVK_Delete): "⌫",
        UInt16(kVK_ForwardDelete): "⌦",
        UInt16(kVK_LeftArrow): "←",
        UInt16(kVK_RightArrow): "→",
        UInt16(kVK_UpArrow): "↑",
        UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_Home): "↖",
        UInt16(kVK_End): "↘",
        UInt16(kVK_PageUp): "⇞",
        UInt16(kVK_PageDown): "⇟",
        UInt16(kVK_CapsLock): "⇪",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
        UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
        UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
        UInt16(kVK_F13): "F13", UInt16(kVK_F14): "F14", UInt16(kVK_F15): "F15", UInt16(kVK_F16): "F16",
        UInt16(kVK_F17): "F17", UInt16(kVK_F18): "F18", UInt16(kVK_F19): "F19", UInt16(kVK_F20): "F20"
    ]

    private static let ansiKeys: [UInt16: String] = [
        UInt16(kVK_ANSI_A): "A", UInt16(kVK_ANSI_B): "B", UInt16(kVK_ANSI_C): "C",
        UInt16(kVK_ANSI_D): "D", UInt16(kVK_ANSI_E): "E", UInt16(kVK_ANSI_F): "F",
        UInt16(kVK_ANSI_G): "G", UInt16(kVK_ANSI_H): "H", UInt16(kVK_ANSI_I): "I",
        UInt16(kVK_ANSI_J): "J", UInt16(kVK_ANSI_K): "K", UInt16(kVK_ANSI_L): "L",
        UInt16(kVK_ANSI_M): "M", UInt16(kVK_ANSI_N): "N", UInt16(kVK_ANSI_O): "O",
        UInt16(kVK_ANSI_P): "P", UInt16(kVK_ANSI_Q): "Q", UInt16(kVK_ANSI_R): "R",
        UInt16(kVK_ANSI_S): "S", UInt16(kVK_ANSI_T): "T", UInt16(kVK_ANSI_U): "U",
        UInt16(kVK_ANSI_V): "V", UInt16(kVK_ANSI_W): "W", UInt16(kVK_ANSI_X): "X",
        UInt16(kVK_ANSI_Y): "Y", UInt16(kVK_ANSI_Z): "Z",
        UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2",
        UInt16(kVK_ANSI_3): "3", UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5",
        UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7", UInt16(kVK_ANSI_8): "8",
        UInt16(kVK_ANSI_9): "9",
        UInt16(kVK_ANSI_Minus): "-", UInt16(kVK_ANSI_Equal): "=",
        UInt16(kVK_ANSI_LeftBracket): "[", UInt16(kVK_ANSI_RightBracket): "]",
        UInt16(kVK_ANSI_Backslash): "\\", UInt16(kVK_ANSI_Semicolon): ";",
        UInt16(kVK_ANSI_Quote): "'", UInt16(kVK_ANSI_Comma): ",",
        UInt16(kVK_ANSI_Period): ".", UInt16(kVK_ANSI_Slash): "/",
        UInt16(kVK_ANSI_Grave): "`"
    ]
}

struct InputOverlayState: Equatable, Sendable {
    static let maxBadges = 5
    static let coalesceWindow: TimeInterval = 0.8
    static let dwellDuration: TimeInterval = 1.4
    static let heldSafetyTimeout: TimeInterval = 10.0

    private(set) var badges: [InputKeyBadge] = []

    private var heldModifiers: InputModifiers = []
    private var pendingModifierBadgeID: UInt64?
    private var pendingModifierPreviousCount: Int?
    private var chordUsedModifiers = false
    private var lastCapsLock: Bool?
    private var nextID: UInt64 = 1

    mutating func reset() {
        badges.removeAll()
        heldModifiers = []
        pendingModifierBadgeID = nil
        pendingModifierPreviousCount = nil
        chordUsedModifiers = false
        lastCapsLock = nil
    }

    mutating func showTransientPreview(label: String, at now: TimeInterval) {
        badges = [InputKeyBadge(id: allocateID(), label: label, count: 1, isHeld: false, updatedAt: now)]
        pendingModifierBadgeID = nil
        pendingModifierPreviousCount = nil
    }

    @discardableResult
    mutating func handle(
        _ event: InputOverlayEvent,
        showsKeys: Bool = true,
        showsClicks: Bool = true
    ) -> InputClickRipple? {
        switch event {
        case let .flagsChanged(keyCode, modifiers, capsLock, at):
            prune(at: at)
            guard showsKeys else {
                heldModifiers = modifiers
                lastCapsLock = capsLock
                return nil
            }
            handleFlagsChanged(keyCode: keyCode, modifiers: modifiers, capsLock: capsLock, at: at)
            return nil

        case let .keyDown(keyCode, characters, modifiers, isRepeat, isSecure, at):
            prune(at: at)
            guard showsKeys else { return nil }
            if isSecure {
                cancelPendingModifier(at: at)
                chordUsedModifiers = !modifiers.isEmpty
                return nil
            }
            let label = InputKeyFormatter.keyLabel(
                keyCode: keyCode,
                characters: characters,
                modifiers: modifiers
            )
            commitComboOrKey(label: label, modifiers: modifiers, isRepeat: isRepeat, at: at)
            return nil

        case let .mouseDown(button, location, clickCount, modifiers, at):
            prune(at: at)
            if showsKeys, !modifiers.isEmpty {
                let label = InputKeyFormatter.modifierClickLabel(modifiers: modifiers, button: button)
                commitComboOrKey(label: label, modifiers: modifiers, isRepeat: false, at: at)
            } else {
                // A bare click cancels any in-flight modifier state cleanly.
                settleHeldBadges(at: at)
            }
            guard showsClicks else { return nil }
            let id = allocateID()
            return InputClickRipple(
                id: id,
                location: location,
                button: button,
                clickCount: max(1, clickCount),
                createdAt: at
            )
        }
    }

    @discardableResult
    mutating func prune(at now: TimeInterval) -> Bool {
        let before = badges.count
        badges.removeAll { badge in
            let limit = badge.isHeld ? Self.heldSafetyTimeout : Self.dwellDuration
            return now - badge.updatedAt >= limit
        }
        if let pendingID = pendingModifierBadgeID, !badges.contains(where: { $0.id == pendingID }) {
            pendingModifierBadgeID = nil
            pendingModifierPreviousCount = nil
        }
        return badges.count != before
    }

    func nextExpiryDelay(at now: TimeInterval) -> TimeInterval? {
        var soonest: TimeInterval?
        for badge in badges {
            let limit = badge.isHeld ? Self.heldSafetyTimeout : Self.dwellDuration
            let remaining = max(0, (badge.updatedAt + limit) - now)
            soonest = soonest.map { min($0, remaining) } ?? remaining
        }
        return soonest
    }

    // MARK: Private

    private mutating func allocateID() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    private mutating func handleFlagsChanged(
        keyCode: UInt16,
        modifiers: InputModifiers,
        capsLock: Bool,
        at now: TimeInterval
    ) {
        if keyCode == UInt16(kVK_CapsLock), lastCapsLock != capsLock {
            lastCapsLock = capsLock
            pushOrCoalesce(label: "⇪", isHeld: false, at: now)
            return
        }
        lastCapsLock = capsLock

        let added = modifiers.subtracting(heldModifiers)
        heldModifiers = modifiers

        if modifiers.isEmpty {
            settleHeldBadges(at: now)
            pendingModifierBadgeID = nil
            pendingModifierPreviousCount = nil
            chordUsedModifiers = false
            return
        }

        // Ignore trailing release events after a key/click chord already consumed these modifiers.
        if chordUsedModifiers, added.isEmpty {
            return
        }
        if !added.isEmpty {
            chordUsedModifiers = false
        }

        let label = modifiers.symbols
        guard !label.isEmpty else { return }

        if let pendingID = pendingModifierBadgeID,
           let index = badges.firstIndex(where: { $0.id == pendingID })
        {
            if let previousCount = pendingModifierPreviousCount {
                // User tapped e.g. ⌃ once, pressed ⌃ again (coalesced to ⌃×2), then added ⌘ before releasing.
                // Restore the prior ⌃ badge and start a fresh pending modifier chord for ⌃⌘.
                badges[index].count = previousCount
                badges[index].isHeld = false
                pendingModifierPreviousCount = nil
                let id = allocateID()
                appendBadge(InputKeyBadge(id: id, label: label, count: 1, isHeld: true, updatedAt: now))
                pendingModifierBadgeID = id
            } else {
                badges[index].label = label
                badges[index].isHeld = true
                badges[index].updatedAt = now
            }
            return
        }

        // Coalesce consecutive identical modifier taps (e.g. double Control ⌃ ×2, double Shift ⇧ ×2).
        if !added.isEmpty,
           let lastIndex = badges.indices.last,
           !badges[lastIndex].isHeld,
           badges[lastIndex].label == label,
           now - badges[lastIndex].updatedAt <= Self.coalesceWindow
        {
            pendingModifierPreviousCount = badges[lastIndex].count
            badges[lastIndex].count += 1
            badges[lastIndex].isHeld = true
            badges[lastIndex].updatedAt = now
            pendingModifierBadgeID = badges[lastIndex].id
            return
        }

        if !added.isEmpty {
            let id = allocateID()
            appendBadge(InputKeyBadge(id: id, label: label, count: 1, isHeld: true, updatedAt: now))
            pendingModifierBadgeID = id
            pendingModifierPreviousCount = nil
        }
    }

    private mutating func commitComboOrKey(
        label: String,
        modifiers: InputModifiers,
        isRepeat: Bool,
        at now: TimeInterval
    ) {
        let keepHeld = !modifiers.isEmpty
        if keepHeld {
            chordUsedModifiers = true
        }

        if let pendingID = pendingModifierBadgeID,
           let pendingIndex = badges.firstIndex(where: { $0.id == pendingID })
        {
            if let previousCount = pendingModifierPreviousCount {
                // Revert the coalesced modifier tap (e.g. ⌃ followed by ⌃C stays [⌃] [⌃C]).
                badges[pendingIndex].count = previousCount
                badges[pendingIndex].isHeld = false
                pendingModifierBadgeID = nil
                pendingModifierPreviousCount = nil
                pushOrCoalesce(label: label, isHeld: keepHeld, forceCoalesce: isRepeat, at: now)
                return
            }

            // Replace the single pending modifier badge with the completed chord (or coalesce into the badge before it).
            badges.remove(at: pendingIndex)
            pendingModifierBadgeID = nil
            pendingModifierPreviousCount = nil
            pushOrCoalesce(label: label, isHeld: keepHeld, forceCoalesce: isRepeat, at: now)
            return
        }

        pushOrCoalesce(label: label, isHeld: keepHeld, forceCoalesce: isRepeat, at: now)
    }

    private mutating func cancelPendingModifier(at now: TimeInterval) {
        guard let pendingID = pendingModifierBadgeID,
              let index = badges.firstIndex(where: { $0.id == pendingID })
        else {
            pendingModifierBadgeID = nil
            pendingModifierPreviousCount = nil
            return
        }
        if let previousCount = pendingModifierPreviousCount {
            badges[index].count = previousCount
            badges[index].isHeld = false
            badges[index].updatedAt = now
        } else {
            badges.remove(at: index)
        }
        pendingModifierBadgeID = nil
        pendingModifierPreviousCount = nil
    }

    private mutating func settleHeldBadges(at now: TimeInterval) {
        for index in badges.indices where badges[index].isHeld {
            badges[index].isHeld = false
            badges[index].updatedAt = now
        }
    }

    private mutating func pushOrCoalesce(
        label: String,
        isHeld: Bool,
        forceCoalesce: Bool = false,
        at now: TimeInterval
    ) {
        if let lastIndex = badges.indices.last,
           badges[lastIndex].label == label,
           forceCoalesce || (now - badges[lastIndex].updatedAt <= Self.coalesceWindow)
        {
            badges[lastIndex].count += 1
            badges[lastIndex].isHeld = isHeld
            badges[lastIndex].updatedAt = now
            return
        }
        settleHeldBadges(at: now)
        let id = allocateID()
        appendBadge(InputKeyBadge(id: id, label: label, count: 1, isHeld: isHeld, updatedAt: now))
    }

    private mutating func appendBadge(_ badge: InputKeyBadge) {
        badges.append(badge)
        if badges.count > Self.maxBadges {
            badges.removeFirst(badges.count - Self.maxBadges)
        }
    }
}
