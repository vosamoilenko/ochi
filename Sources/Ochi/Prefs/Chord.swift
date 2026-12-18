import Carbon.HIToolbox

/// No `default:` clause anywhere in this file: exhaustive switches make a new chord a compile error.
enum Chord: CaseIterable, Sendable {
    case panel, pastePlain, pasteFile, translate
    case transcribePane

    var claim: String {
        switch self {
        case .panel: "opens the panel"
        case .pastePlain: "pastes the last thing you copied"
        case .pasteFile: "pastes the last thing you copied as a file"
        case .translate: "pastes the last thing you copied, translated"
        case .transcribePane: "opens the transcribe pill"
        }
    }

    var fallback: HotkeyBinding {
        switch self {
        case .panel: .default
        case .pastePlain: .pastePlainDefault
        case .pasteFile: .pasteFileDefault
        case .translate: .translateDefault
        case .transcribePane: .transcribePaneDefault
        }
    }

    var hotkeyID: UInt32 {
        switch self {
        case .panel: 1
        case .pastePlain: 2
        case .pasteFile: 3
        case .translate: 4
        case .transcribePane: 6
        }
    }

    @MainActor
    var keyPath: ReferenceWritableKeyPath<Preferences, HotkeyBinding> {
        switch self {
        case .panel: \.hotkey
        case .pastePlain: \.pastePlainHotkey
        case .pasteFile: \.pasteFileHotkey
        case .translate: \.translateHotkey
        case .transcribePane: \.transcribePaneHotkey
        }
    }

    /// Order is load-bearing: worst fallback first, panel last. An array rather than `allCases`, so reordering the cases cannot change it.
    static let installOrder: [Chord] = [
        .pastePlain, .pasteFile, .translate,
        .transcribePane, .panel
    ]
}

struct ChordMap: Equatable, Sendable {
    private var bindings: [Chord: HotkeyBinding]

    init(_ bindings: [Chord: HotkeyBinding]) { self.bindings = bindings }

    static var defaults: ChordMap {
        ChordMap(Dictionary(uniqueKeysWithValues: Chord.allCases.map { ($0, $0.fallback) }))
    }

    subscript(chord: Chord) -> HotkeyBinding {
        get { bindings[chord] ?? chord.fallback }
        set { bindings[chord] = newValue }
    }

    func holder(of binding: HotkeyBinding, ignoring chord: Chord) -> Chord? {
        Chord.allCases.first { $0 != chord && self[$0] == binding }
    }
}

extension ChordMap {
    @MainActor
    init(_ preferences: Preferences) {
        self.init(Dictionary(uniqueKeysWithValues:
            Chord.allCases.map { ($0, preferences[keyPath: $0.keyPath]) }))
    }
}

extension Chord {
    enum Outcome: Equatable, Sendable {
        case claimed(HotkeyBinding)
        case fellBack(HotkeyBinding)
        case unavailable
    }

    static func install(
        saved: HotkeyBinding,
        fallback: HotkeyBinding,
        taken: [HotkeyBinding],
        claim: (HotkeyBinding) -> Bool
    ) -> Outcome {
        if !taken.contains(saved), claim(saved) { return .claimed(saved) }
        guard saved != fallback, !taken.contains(fallback) else { return .unavailable }
        return claim(fallback) ? .fellBack(fallback) : .unavailable
    }
}
