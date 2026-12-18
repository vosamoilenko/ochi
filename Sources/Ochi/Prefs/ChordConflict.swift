enum ChordConflict: Sendable, Equatable {
    case ours(Chord)
    case capture(String)
    case system(String)
    case unclaimable(String?)
}

extension ChordConflict {
    func message(for binding: HotkeyBinding) -> String {
        switch self {
        case let .ours(holder):
            "\(binding.displayString) already \(holder.claim)."
        case let .capture(claim):
            "\(binding.displayString) already \(claim)."
        case let .system(name):
            "\(binding.displayString) is already used by \(name)."
        case let .unclaimable(appName):
            "\(binding.displayString) is already used by \(appName ?? "another app")."
        }
    }
}

extension ChordConflict {
    static func resolve(
        _ binding: HotkeyBinding,
        for chord: Chord,
        in map: ChordMap,
        captureClaim: (HotkeyBinding) -> String? = { _ in nil },
        systemName: (HotkeyBinding) -> String?,
        claim: (HotkeyBinding) -> Bool
    ) -> ChordConflict? {
        if let holder = map.holder(of: binding, ignoring: chord) {
            return .ours(holder)
        }
        if let capture = captureClaim(binding) {
            return .capture(capture)
        }
        // Tier 2 before tier 3: `RegisterEventHotKey` can succeed on a chord macOS already claims, leaving a shortcut that never fires.
        if let name = systemName(binding) {
            return .system(name)
        }
        return claim(binding) ? nil : .unclaimable(nil)
    }
}

struct ChordRefusal: Sendable, Equatable {
    let binding: HotkeyBinding
    let conflict: ChordConflict

    var message: String { conflict.message(for: binding) }

    func naming(_ appName: String?) -> ChordRefusal {
        guard case .unclaimable = conflict, let appName, !appName.isEmpty else { return self }
        return ChordRefusal(binding: binding, conflict: .unclaimable(appName))
    }
}
